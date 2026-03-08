import Foundation
import ArgumentParser
import PackLib
import XKit
import Dependencies
import XUtils
import SwiftyMobileDevice
import libimobiledevice
import ConcurrencyExtras
import Darwin

struct PackOperation {
    struct BuildOptions: ParsableArguments {
        @Option(
            name: .shortAndLong,
            help: "Build with configuration"
        ) var configuration: BuildConfiguration = .debug

        init() {}

        init(configuration: BuildConfiguration) {
            self.configuration = configuration
        }
    }

    static let defaultTriple = "arm64-apple-ios"

    var triple: String?
    var buildOptions = BuildOptions(configuration: .debug)
    var xcode = false

    @discardableResult
    func run() async throws -> URL {
        print("Planning...")

        let schema: PackSchema
        let configPath = URL(fileURLWithPath: "xtool.yml")
        if FileManager.default.fileExists(atPath: configPath.path) {
            schema = try await PackSchema(url: configPath)
        } else {
            schema = .default
            print("""
            warning: Could not locate configuration file '\(configPath.path)'. Using default \
            configuration with 'com.example' organization ID.
            """)
        }

        let buildSettings = try await BuildSettings(
            configuration: buildOptions.configuration,
            triple: triple ?? Self.defaultTriple,
            options: []
        )

        let planner = Planner(
            buildSettings: buildSettings,
            schema: schema
        )
        let plan = try await planner.createPlan()

        #if os(macOS)
        if xcode {
            return try await XcodePacker(plan: plan).createProject()
        }
        #endif

        let packer = Packer(
            buildSettings: buildSettings,
            plan: plan
        )
        let bundle = try await packer.pack()

        let productsWithEntitlements = plan
            .allProducts
            .compactMap { p in p.entitlementsPath.map { (p, $0) } }
        if !productsWithEntitlements.isEmpty {
            let mapping = try await withThrowingTaskGroup(of: (URL, Entitlements).self) { group in
                for (product, path) in productsWithEntitlements {
                    group.addTask {
                        let data = try await Data(reading: URL(fileURLWithPath: path))
                        let decoder = PropertyListDecoder()
                        let entitlements = try decoder.decode(Entitlements.self, from: data)
                        return (product.directory(inApp: bundle), entitlements)
                    }
                }
                return try await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
            }
            print("Pseudo-signing...")
            try await Signer.first().sign(
                app: bundle,
                identity: .adhoc,
                entitlementMapping: mapping,
                progress: { _ in }
            )
        }

        return bundle
    }
}

struct DevXcodeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "generate-xcode-project",
        abstract: "Generate Xcode project",
        discussion: "This option does nothing on Linux"
    )

    func run() async throws {
        try await PackOperation(xcode: true).run()
    }
}

struct DevBuildCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "build",
        abstract: "Build app with SwiftPM",
        discussion: """
        This command builds the SwiftPM-based iOS app in the current directory
        """
    )

    @OptionGroup var packOptions: PackOperation.BuildOptions

    @Flag(
        help: "Output a .ipa file instead of a .app"
    ) var ipa = false

    @Option(
        help: ArgumentHelp(
            "Custom target triple to build for",
            discussion: "Defaults to '\(PackOperation.defaultTriple)'"
        )
    ) var triple: String?

    func run() async throws {
        let url = try await PackOperation(
            triple: triple,
            buildOptions: packOptions
        ).run()

        let finalURL: URL
        if ipa {
            @Dependency(\.zipCompressor) var compressor
            finalURL = url.deletingPathExtension().appendingPathExtension("ipa")
            let tmpDir = try TemporaryDirectory(name: "Payload")
            let payloadDir = tmpDir.url
            try FileManager.default.moveItem(at: url, to: payloadDir.appendingPathComponent(url.lastPathComponent))
            let ipaURL = try await compressor.compress(directory: payloadDir) { progress in
                if let progress {
                    let percent = Int(progress * 100)
                    print("\rPackaging... \(percent)%", terminator: "")
                } else {
                    print("\rPackaging...", terminator: "")
                }
            }
            print()
            try? FileManager.default.removeItem(at: finalURL)
            try FileManager.default.moveItem(at: ipaURL, to: finalURL)
        } else {
            finalURL = url
        }

        print("Wrote to \(finalURL.path)")
    }
}

struct DevRunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Build and run app with SwiftPM",
        discussion: """
        This command deploys the SwiftPM-based iOS app in the current directory
        """
    )

    @OptionGroup var packOptions: PackOperation.BuildOptions

    #if os(macOS)
    @Flag(
        name: .shortAndLong,
        help: "Target the iOS Simulator"
    ) var simulator = false

    var triple: String? {
        if simulator {
            #if arch(arm64)
            return "arm64-apple-ios-simulator"
            #elseif arch(x86_64)
            return "x86_64-apple-ios-simulator"
            #else
            #error("Unsupported architecture")
            #endif
        }
        return nil
    }
    #else
    var triple: String? { nil }
    #endif

    @OptionGroup var connectionOptions: ConnectionOptions

    @Flag(
        inversion: .prefixedNo,
        help: "Attach debugger to the launched app process"
    ) var attach = true

    @Flag(
        inversion: .prefixedNo,
        help: "Stream filtered device logs after launch"
    ) var logs = true

    @Flag(
        name: .short,
        help: "Increase log verbosity (-v, -vv, -vvv)"
    ) var verbose: Int

    @Option(
        name: .customLong("launch-timeout"),
        help: "Install+launch timeout in seconds (includes verifying)"
    ) var launchTimeout = 180

    @Option(
        name: .customLong("attach-timeout"),
        help: "Attach phase timeout in seconds"
    ) var attachTimeout = 60

    private func withTimeout<T: Sendable>(
        seconds: Int,
        operationName: String,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard seconds > 0 else {
            return try await operation()
        }

        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }

            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                throw Console.Error("\(operationName) timed out after \(seconds)s")
            }

            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private struct LaunchResult {
        let deviceIdentifier: String
        let processIdentifier: Int
        let executable: URL
    }

    private final class ConsoleLaunchSession: @unchecked Sendable {
        let process: Process
        let outputPipe: Pipe

        init(process: Process, outputPipe: Pipe) {
            self.process = process
            self.outputPipe = outputPipe
        }
    }

    private func expectedExecutableName(app: URL) throws -> String {
        let infoPlist = app.appendingPathComponent("Info.plist")
        guard let data = FileManager.default.contents(atPath: infoPlist.path) else {
            return app.deletingPathExtension().lastPathComponent
        }
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = plist as? [String: Any],
              let executable = dict["CFBundleExecutable"] as? String,
              !executable.isEmpty
        else {
            return app.deletingPathExtension().lastPathComponent
        }
        return executable
    }

    private func runXcrun(_ args: [String]) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = args

        let temp = try TemporaryDirectory(name: "xtool-xcrun")
        let outputURL = temp.url.appendingPathComponent("output.log")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        let outputHandle = try FileHandle(forWritingTo: outputURL)
        defer {
            try? outputHandle.close()
        }

        process.standardOutput = outputHandle
        process.standardError = outputHandle

        func capturedOutput() -> String {
            guard let data = try? Data(contentsOf: outputURL) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }

        do {
            try await process.runUntilExit()
        } catch {
            let output = capturedOutput()
            throw Console.Error(output.isEmpty ? "xcrun failed: \(error)" : output)
        }

        return capturedOutput()
    }

    private func runningProcessIDs(on client: ClientDevice, executableName: String, appName: String) async throws -> [Int] {
        try await runningProcessIDs(on: client) { executablePath in
            let appPathToken = "/\(appName).app/"
            let isExecutableMatch = executablePath.hasSuffix("/\(executableName)")
            let isBundleMatch = executablePath.contains(appPathToken)
            return isExecutableMatch || isBundleMatch
        }
    }

    private func runningProcessIDs(
        on client: ClientDevice,
        where matches: @escaping (String) -> Bool
    ) async throws -> [Int] {
        try await runningProcesses(on: client, where: matches).map(\.pid)
    }

    private func runningProcesses(
        on client: ClientDevice,
        where matches: @escaping (String) -> Bool
    ) async throws -> [(pid: Int, executable: String)] {
        let temp = try TemporaryDirectory(name: "xtool-dev-procs")
        let jsonURL = temp.url.appendingPathComponent("processes.json")

        _ = try await runXcrun([
            "devicectl", "device", "info", "processes",
            "--device", client.udid,
            "--json-output", jsonURL.path,
            "--quiet",
        ])

        struct ProcessesJSON: Decodable {
            struct ResultNode: Decodable {
                struct ProcessNode: Decodable {
                    let executable: String
                    let processIdentifier: Int
                }

                let runningProcesses: [ProcessNode]
            }

            let result: ResultNode
        }

        let data = try Data(contentsOf: jsonURL)
        let decoded = try JSONDecoder().decode(ProcessesJSON.self, from: data)
        return decoded.result.runningProcesses.compactMap { process in
            let executablePath = process.executable
            guard matches(executablePath) else { return nil }
            return (pid: process.processIdentifier, executable: executablePath)
        }
    }

    private func terminateStaleInstallProcesses(on client: ClientDevice) async throws {
        let pids = try await runningProcessIDs(on: client) { executablePath in
            executablePath.hasSuffix("/mobile_installation_proxy") || executablePath.hasSuffix("/installcoordination_proxy")
        }
        guard !pids.isEmpty else { return }

        for pid in pids {
            print("Terminating stale install helper (pid: \(pid))...")
            try await terminateProcess(on: client, pid: pid)
        }
    }

    private func terminateProcess(on client: ClientDevice, pid: Int) async throws {
        _ = try await runXcrun([
            "devicectl", "device", "process", "signal",
            "--device", client.udid,
            "--pid", "\(pid)",
            "--signal", "15",
            "--quiet",
        ])
    }

    private func terminateExistingProcessIfNeeded(on client: ClientDevice, expectedExecutable: String, appName: String) async throws {
        let pids = try await runningProcessIDs(on: client, executableName: expectedExecutable, appName: appName)
        guard !pids.isEmpty else { return }

        for pid in pids {
            print("Terminating existing app process (pid: \(pid))...")
            try await terminateProcess(on: client, pid: pid)
        }
    }

    private func resolveAttachProcessID(
        on client: ClientDevice,
        initialPID: Int,
        executableName: String,
        appName: String,
        timeoutSeconds: Int
    ) async throws -> Int {
        let start = Date()
        while Date().timeIntervalSince(start) < Double(timeoutSeconds) {
            let pids = try await runningProcessIDs(on: client, executableName: executableName, appName: appName)
            if pids.contains(initialPID) {
                return initialPID
            }
            if let first = pids.first {
                return first
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        throw Console.Error("Attach target process not running after \(timeoutSeconds)s")
    }

    private func launch(bundleID: String, on client: ClientDevice) async throws -> LaunchResult {
        let temp = try TemporaryDirectory(name: "xtool-dev-launch")
        let jsonURL = temp.url.appendingPathComponent("launch.json")
        let envJSON = "{\"OS_ACTIVITY_DT_MODE\":\"1\",\"NSUnbufferedIO\":\"YES\",\"CFLOG_FORCE_STDERR\":\"YES\",\"IDEPreferLogStreaming\":\"YES\"}"

        _ = try await runXcrun([
            "devicectl", "device", "process", "launch",
            "--device", client.udid,
            "--environment-variables", envJSON,
            bundleID,
            "--json-output", jsonURL.path,
        ])

        struct LaunchJSON: Decodable {
            struct ResultNode: Decodable {
                struct ProcessNode: Decodable {
                    let processIdentifier: Int
                    let executable: String
                }

                let deviceIdentifier: String
                let process: ProcessNode
            }

            let result: ResultNode
        }

        let data = try Data(contentsOf: jsonURL)
        let decoded = try JSONDecoder().decode(LaunchJSON.self, from: data)

        guard let executableURL = URL(string: decoded.result.process.executable) else {
            throw Console.Error("Launch output did not include a valid executable URL")
        }

        return .init(
            deviceIdentifier: decoded.result.deviceIdentifier,
            processIdentifier: decoded.result.process.processIdentifier,
            executable: executableURL
        )
    }

    private func launchWithConsole(bundleID: String, on client: ClientDevice, timeoutSeconds: Int) async throws -> (LaunchResult, ConsoleLaunchSession) {
        let temp = try TemporaryDirectory(name: "xtool-dev-launch-console")
        let jsonURL = temp.url.appendingPathComponent("launch.json")
        let envJSON = "{\"OS_ACTIVITY_DT_MODE\":\"1\",\"NSUnbufferedIO\":\"YES\",\"CFLOG_FORCE_STDERR\":\"YES\",\"IDEPreferLogStreaming\":\"YES\"}"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = [
            "devicectl", "device", "process", "launch",
            "--device", client.udid,
            "--environment-variables", envJSON,
            bundleID,
            "--json-output", jsonURL.path,
            "--console",
        ]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                print(text, terminator: "")
            }
        }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            throw Console.Error("Could not launch app console stream: \(error)")
        }

        let start = Date()
        while Date().timeIntervalSince(start) < Double(timeoutSeconds) {
            if FileManager.default.fileExists(atPath: jsonURL.path),
               let data = try? Data(contentsOf: jsonURL)
            {
                struct LaunchJSON: Decodable {
                    struct ResultNode: Decodable {
                        struct ProcessNode: Decodable {
                            let processIdentifier: Int
                            let executable: String
                        }

                        let deviceIdentifier: String
                        let process: ProcessNode
                    }

                    let result: ResultNode
                }

                if let decoded = try? JSONDecoder().decode(LaunchJSON.self, from: data),
                   let executableURL = URL(string: decoded.result.process.executable)
                {
                    let result = LaunchResult(
                        deviceIdentifier: decoded.result.deviceIdentifier,
                        processIdentifier: decoded.result.process.processIdentifier,
                        executable: executableURL
                    )
                    return (result, ConsoleLaunchSession(process: process, outputPipe: pipe))
                }
            }

            try await Task.sleep(nanoseconds: 200_000_000)
        }

        pipe.fileHandleForReading.readabilityHandler = nil
        if process.isRunning {
            process.terminate()
            if process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        throw Console.Error("Launch timed out after \(timeoutSeconds)s (console mode)")
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func runAttach(
        deviceIdentifier: String,
        processIdentifier: Int,
        localExecutable: URL,
        timeoutSeconds: Int
    ) async throws {
        guard FileManager.default.fileExists(atPath: localExecutable.path) else {
            throw Console.Error("Local executable not found at '\(localExecutable.path)'")
        }

        let command = [
            "xcrun", "lldb", "-Q", "-b",
            "-o", shellQuote("platform select remote-ios"),
            "-o", shellQuote("device select \(deviceIdentifier)"),
            "-o", shellQuote("target create \(localExecutable.path)"),
            "-o", shellQuote("device process attach -p \(processIdentifier)"),
            "-o", shellQuote("process status"),
            "-o", shellQuote("quit"),
        ].joined(separator: " ")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        var didStartProcess = false
        defer {
            if didStartProcess {
                if process.isRunning {
                    process.terminate()
                    if process.isRunning {
                        Darwin.kill(process.processIdentifier, SIGKILL)
                    }
                }
                process.waitUntilExit()
            }
            pipe.fileHandleForReading.readabilityHandler = nil
        }

        let outputData = LockIsolated(Data())
        let sawAttachSuccess = LockIsolated(false)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            outputData.withValue { value in
                value.append(data)
                if !sawAttachSuccess.value {
                    let output = String(decoding: value, as: UTF8.self)
                    if output.contains("Process \(processIdentifier) is running.") {
                        sawAttachSuccess.withValue { $0 = true }
                    }
                }
            }
        }

        do {
            try process.run()
            didStartProcess = true
        } catch {
            throw Console.Error("Could not launch LLDB: \(error)")
        }

        let start = Date()
        var didTimeout = false
        while process.isRunning {
            try await Task.sleep(nanoseconds: 200_000_000)
            if sawAttachSuccess.value {
                process.terminate()
                break
            }
            if Date().timeIntervalSince(start) > Double(timeoutSeconds) {
                didTimeout = true
                process.terminate()
                break
            }
        }

        let remaining = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = outputData.withValue { value in
            value.append(remaining)
            return String(decoding: value, as: UTF8.self)
        }

        if didTimeout {
            throw Console.Error(
                "Attach timed out after \(timeoutSeconds)s"
                + (output.isEmpty ? "" : "\nLLDB output:\n\(output)")
            )
        }

        let success = sawAttachSuccess.value || output.contains("Process \(processIdentifier) is running.")
        if success {
            return
        }

        if process.terminationReason != .exit || process.terminationStatus != 0 {
            throw Console.Error(output.isEmpty ? "LLDB attach failed" : output)
        }

        guard success else {
            throw Console.Error("Attach failed. LLDB output:\n\(output)")
        }
    }

    private func shutdownActiveSession(
        client: ClientDevice,
        launchedProcessID: Int?,
        logTask: Task<Void, Swift.Error>?,
        debuggerTask: Task<Void, Swift.Error>?,
        consoleSession: ConsoleLaunchSession?
    ) async {
        if let debuggerTask {
            debuggerTask.cancel()
            _ = try? await withTimeout(seconds: 2, operationName: "Debugger shutdown") {
                try await debuggerTask.value
            }
        }

        if let logTask {
            logTask.cancel()
            _ = try? await withTimeout(seconds: 2, operationName: "Log shutdown") {
                try await logTask.value
            }
        }

        if let consoleSession {
            consoleSession.outputPipe.fileHandleForReading.readabilityHandler = nil
            if consoleSession.process.isRunning {
                consoleSession.process.terminate()
                if consoleSession.process.isRunning {
                    Darwin.kill(consoleSession.process.processIdentifier, SIGKILL)
                }
            }
        }

        if let launchedProcessID {
            do {
                try await terminateProcess(on: client, pid: launchedProcessID)
                print("Stopped app process (pid: \(launchedProcessID))")
            } catch {
                print("Warning: could not stop app process (pid: \(launchedProcessID)): \(error)")
            }
        }
    }

    private func attach(
        deviceIdentifier: String,
        processIdentifier: Int,
        localExecutable: URL
    ) async throws {
        try await Task.sleep(nanoseconds: 1_000_000_000)

        try await runAttach(
            deviceIdentifier: deviceIdentifier,
            processIdentifier: processIdentifier,
            localExecutable: localExecutable,
            timeoutSeconds: attachTimeout
        )
    }

    private func runCrashTracer(
        deviceIdentifier: String,
        processIdentifier: Int,
        localExecutable: URL,
        verbosity: Int,
        onAttached: @escaping @Sendable () -> Void = {}
    ) async throws {
        guard FileManager.default.fileExists(atPath: localExecutable.path) else {
            throw Console.Error("Local executable not found at '\(localExecutable.path)'")
        }

        let command = [
            "xcrun", "lldb", "-Q",
            "-o", shellQuote("platform select remote-ios"),
            "-o", shellQuote("device select \(deviceIdentifier)"),
            "-o", shellQuote("target create \(localExecutable.path)"),
            "-o", shellQuote("device process attach -c -p \(processIdentifier)"),
            "-o", shellQuote("process handle SIGSTOP -p true -s false -n false"),
            "-o", shellQuote("target stop-hook add -o \"thread backtrace all\""),
        ].joined(separator: " ")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        let stdinPipe = Pipe()
        process.standardInput = stdinPipe

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let outputData = LockIsolated(Data())
        let sawAttachSuccess = LockIsolated(false)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }

            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                if verbosity >= 0 {
                    print(text, terminator: "")
                }
            }

            outputData.withValue { value in
                value.append(data)
                if !sawAttachSuccess.value {
                    let output = String(decoding: value, as: UTF8.self)
                    if output.contains("Process \(processIdentifier) is running.")
                        || output.contains("Process \(processIdentifier) stopped")
                        || output.contains("thread #1, stop reason")
                    {
                        sawAttachSuccess.withValue { $0 = true }
                    }
                }
            }
        }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            throw Console.Error("Could not launch LLDB crash tracer: \(error)")
        }

        defer {
            if process.isRunning {
                process.terminate()
                if process.isRunning {
                    Darwin.kill(process.processIdentifier, SIGKILL)
                }
            }
            process.waitUntilExit()
            pipe.fileHandleForReading.readabilityHandler = nil
        }

        let attachStart = Date()
        while Date().timeIntervalSince(attachStart) < Double(attachTimeout) {
            try Task.checkCancellation()
            if sawAttachSuccess.value {
                print("Crash tracer attached (will print stack traces on stops)")
                onAttached()
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        if !sawAttachSuccess.value {
            let remaining = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = outputData.withValue { value in
                value.append(remaining)
                return String(decoding: value, as: UTF8.self)
            }
            throw Console.Error(output.isEmpty ? "LLDB crash tracer did not attach" : output)
        }

        while process.isRunning {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func printAttachDiagnostics(on client: ClientDevice, processName: String, appName: String) async {
        do {
            let appToken = "/\(appName).app/"
            let matches = try await runningProcesses(on: client) { executablePath in
                executablePath.hasSuffix("/\(processName)") || executablePath.contains(appToken)
            }
            if matches.isEmpty {
                print("Attach diagnostics: no matching app process found on device")
            } else {
                print("Attach diagnostics: matching processes on device:")
                for process in matches {
                    print("- pid \(process.pid): \(process.executable)")
                }
            }
        } catch {
            print("Attach diagnostics failed: \(error)")
        }
    }

    private func streamLogs(
        on client: ClientDevice,
        processName: String,
        processIdentifier: LockIsolated<Int?>,
        bundleID: LockIsolated<String?>,
        verbosity: Int
    ) async throws {
        var rawClient: syslog_relay_client_t?
        let startError = syslog_relay_client_start_service(client.device.raw, &rawClient, "xtool")
        guard startError == SYSLOG_RELAY_E_SUCCESS, let rawClient else {
            throw Console.Error("Could not start syslog relay (\(startError.rawValue))")
        }

        defer {
            _ = syslog_relay_client_free(rawClient)
        }

        func parseSender(from line: String) -> (name: String, pid: Int)? {
            guard let bracketOpen = line.lastIndex(of: "["),
                  let bracketClose = line[bracketOpen...].firstIndex(of: "]"),
                  bracketClose > bracketOpen
            else {
                return nil
            }

            let pidText = line[line.index(after: bracketOpen)..<bracketClose]
            guard let pid = Int(pidText) else { return nil }

            let prefix = line[..<bracketOpen]
            guard let nameStart = prefix.lastIndex(of: " ") else { return nil }
            let rawName = prefix[prefix.index(after: nameStart)...]
            let name = rawName.split(separator: "(", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? String(rawName)
            guard !name.isEmpty else { return nil }

            return (name, pid)
        }

        let level = max(0, min(verbosity, 3))
        print("Streaming debug logs (level: \(level), Ctrl+C to stop)...")

        var pending = ""
        var buffer = [CChar](repeating: 0, count: 4096)
        while true {
            try Task.checkCancellation()

            var received: UInt32 = 0
            let readError = syslog_relay_receive_with_timeout(
                rawClient,
                &buffer,
                UInt32(buffer.count),
                &received,
                1000
            )

            if readError == SYSLOG_RELAY_E_TIMEOUT {
                continue
            }
            guard readError == SYSLOG_RELAY_E_SUCCESS else {
                throw Console.Error("Syslog stream failed (\(readError.rawValue))")
            }
            guard received > 0 else {
                continue
            }

            let chunkData = Data(bytes: buffer, count: Int(received))
            pending += String(decoding: chunkData, as: UTF8.self)

            while let newlineIndex = pending.firstIndex(of: "\n") {
                let line = String(pending[..<newlineIndex])
                pending.removeSubrange(...newlineIndex)

                let selectedPID = processIdentifier.value
                let selectedBundleID = bundleID.value
                let sender = parseSender(from: line)

                let matchesProcess = sender?.name == processName
                let matchesPID = selectedPID.map { sender?.pid == $0 } ?? true
                let mentionsTarget = line.localizedCaseInsensitiveContains(processName)
                    || (selectedBundleID.map { line.localizedCaseInsensitiveContains($0) } ?? false)
                    || (selectedPID.map { line.contains("[\($0)]") || line.contains(" \($0) ") || line.contains("\($0):") } ?? false)
                let looksLikeCrashSignal = line.localizedCaseInsensitiveContains("fatal error")
                    || line.localizedCaseInsensitiveContains("uncaught exception")
                    || line.localizedCaseInsensitiveContains("terminating app")
                    || line.localizedCaseInsensitiveContains("exception type")
                    || line.localizedCaseInsensitiveContains("crash")
                    || line.localizedCaseInsensitiveContains("abort")

                let isTouchEventNoise = line.localizedCaseInsensitiveContains("UIEvent")
                    || line.localizedCaseInsensitiveContains("Touch:")
                    || line.localizedCaseInsensitiveContains("systemGestureStateChange")
                    || line.localizedCaseInsensitiveContains("Sending UIEvent")
                    || line.localizedCaseInsensitiveContains("peekAppEvent")
                    || line.localizedCaseInsensitiveContains("TX focusApplication")

                if isTouchEventNoise && level < 3 {
                    continue
                }

                switch level {
                case 0:
                    if matchesProcess && matchesPID {
                        print(line)
                    }
                case 1:
                    if matchesProcess || (looksLikeCrashSignal && mentionsTarget) {
                        print(line)
                    }
                case 2:
                    if matchesProcess || mentionsTarget || looksLikeCrashSignal {
                        print(line)
                    }
                default:
                    print(line)
                }
            }
        }
    }

    func run() async throws {
        let output = try await PackOperation(triple: triple, buildOptions: packOptions).run()

        #if os(macOS)
        if simulator {
            try await SimInstallOperation(path: output).run()
            return
        }
        #endif

        let token = try AuthToken.saved()

        let client = try await connectionOptions.client()
        print("Installing to device: \(client.deviceName) (udid: \(client.udid))")

        let installDelegate = XToolInstallerDelegate()
        let installer = IntegratedInstaller(
            udid: client.udid,
            lookupMode: .only(client.connectionType),
            auth: try token.authData(),
            configureDevice: false,
            delegate: installDelegate
        )

        var logTask: Task<Void, Swift.Error>?
        var debuggerTask: Task<Void, Swift.Error>?
        var consoleSession: ConsoleLaunchSession?
        var launchedProcessID: Int?
        let selectedLogPID = LockIsolated<Int?>(nil)
        let selectedBundleID = LockIsolated<String?>(nil)

        defer { print() }

        do {
            let executableName = try expectedExecutableName(app: output)
            let appName = output.deletingPathExtension().lastPathComponent

            if logs {
                print("Streaming app console logs (Ctrl+C to stop)...")
            }

            try await terminateStaleInstallProcesses(on: client)
            try await terminateExistingProcessIfNeeded(on: client, expectedExecutable: executableName, appName: appName)

            let bundleID: String
            let launchResult: LaunchResult
            bundleID = try await withTimeout(seconds: launchTimeout, operationName: "Install") {
                try await installer.install(app: output, timeout: TimeInterval(launchTimeout))
            }
            selectedBundleID.withValue { $0 = bundleID }
            print("Installed app bundle ID: \(bundleID)")
            print("Launching app on device...")
            if logs {
                let launched = try await withTimeout(seconds: launchTimeout, operationName: "Launch") {
                    try await launchWithConsole(bundleID: bundleID, on: client, timeoutSeconds: launchTimeout)
                }
                launchResult = launched.0
                consoleSession = launched.1
            } else {
                launchResult = try await withTimeout(seconds: launchTimeout, operationName: "Launch") {
                    try await launch(bundleID: bundleID, on: client)
                }
            }
            print("Launched \(launchResult.executable.lastPathComponent) (pid: \(launchResult.processIdentifier))")
            launchedProcessID = launchResult.processIdentifier
            selectedLogPID.withValue { $0 = launchResult.processIdentifier }

            if attach {
                let localExecutable = output.appendingPathComponent(launchResult.executable.lastPathComponent)
                print("Attaching debugger...")
                let crashTracerAttached = LockIsolated(false)
                debuggerTask = Task {
                    do {
                        try await runCrashTracer(
                            deviceIdentifier: launchResult.deviceIdentifier,
                            processIdentifier: launchResult.processIdentifier,
                            localExecutable: localExecutable,
                            verbosity: verbose,
                            onAttached: {
                                crashTracerAttached.withValue { $0 = true }
                            }
                        )
                    } catch is CancellationError {
                    } catch {
                        print("Crash tracer ended: \(error)")
                    }
                }

                do {
                    try await withTimeout(seconds: attachTimeout, operationName: "Attach") {
                        while true {
                            if crashTracerAttached.value {
                                return
                            }
                            try await Task.sleep(nanoseconds: 200_000_000)
                        }
                    }
                    print("Attached to process successfully")
                } catch {
                    debuggerTask?.cancel()
                    let launchedAppName = launchResult.executable.deletingLastPathComponent().deletingPathExtension().lastPathComponent
                    await printAttachDiagnostics(
                        on: client,
                        processName: launchResult.executable.lastPathComponent,
                        appName: launchedAppName
                    )
                    throw error
                }
            }

            if logTask != nil || debuggerTask != nil {
                while true {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        } catch let error as CancellationError {
            await shutdownActiveSession(
                client: client,
                launchedProcessID: launchedProcessID,
                logTask: logTask,
                debuggerTask: debuggerTask,
                consoleSession: consoleSession
            )
            throw error
        } catch {
            await shutdownActiveSession(
                client: client,
                launchedProcessID: launchedProcessID,
                logTask: logTask,
                debuggerTask: debuggerTask,
                consoleSession: consoleSession
            )
            print("\nError: \(error)")
            throw ExitCode.failure
        }
    }
}

struct DevCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "dev",
        abstract: "Build and run an xtool SwiftPM project",
        subcommands: [
            DevXcodeCommand.self,
            DevBuildCommand.self,
            DevRunCommand.self,
        ],
        defaultSubcommand: DevRunCommand.self
    )
}

extension BuildConfiguration: ExpressibleByArgument {}

#if os(macOS)
struct SimInstallOperation {
    var path: URL

    // TODO: allow customizing this
    var simulator = "booted"

    func run() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "install", simulator, path.path]
        try await process.runUntilExit()
        print("Installed to simulator")
    }
}
#endif
