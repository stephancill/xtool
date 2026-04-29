import Foundation
import ArgumentParser
import PackLib
import XKit
import Dependencies
import XUtils
import SwiftyMobileDevice
import libimobiledevice
import ConcurrencyExtras
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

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

        #if os(macOS)
        _ = try await XcodePacker(plan: plan).createProject()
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

    @Flag(
        inversion: .prefixedNo,
        help: "Launch app start-stopped before debugger attach"
    ) var lldbLaunch = false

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

    private enum LogLineRules {
        struct Sender {
            let name: String
            let pid: Int
        }

        static func parseSender(from line: String) -> Sender? {
            guard let bracketOpen = line.lastIndex(of: "["),
                  let bracketClose = line[bracketOpen...].firstIndex(of: "]"),
                  bracketClose > bracketOpen
            else {
                return nil
            }

            let pidSegment = line[line.index(after: bracketOpen)..<bracketClose]
            let pidToken = pidSegment.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true).first
            guard let pidToken,
                  let pid = Int(pidToken)
            else {
                return nil
            }

            let prefix = line[..<bracketOpen]
            guard let nameStart = prefix.lastIndex(of: " ") else { return nil }
            let rawName = prefix[prefix.index(after: nameStart)...]
            let name = rawName.split(separator: "(", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? String(rawName)
            guard !name.isEmpty else { return nil }

            return Sender(name: name, pid: pid)
        }

        static func looksLikeCrashSignal(_ line: String) -> Bool {
            line.localizedCaseInsensitiveContains("fatal error")
                || line.localizedCaseInsensitiveContains("uncaught exception")
                || line.localizedCaseInsensitiveContains("terminating app")
                || line.localizedCaseInsensitiveContains("exception type")
                || line.localizedCaseInsensitiveContains("crash")
                || line.localizedCaseInsensitiveContains("abort")
        }

        static func isTouchEventNoise(_ line: String) -> Bool {
            line.localizedCaseInsensitiveContains("UIEvent")
                || line.localizedCaseInsensitiveContains("Touch:")
                || line.localizedCaseInsensitiveContains("systemGestureStateChange")
                || line.localizedCaseInsensitiveContains("Sending UIEvent")
                || line.localizedCaseInsensitiveContains("peekAppEvent")
                || line.localizedCaseInsensitiveContains("TX focusApplication")
        }

        static func mentionsTarget(line: String, names: Set<String>, bundleID: String?, pid: Int?) -> Bool {
            names.contains(where: { line.localizedCaseInsensitiveContains($0) })
                || (bundleID.map { line.localizedCaseInsensitiveContains($0) } ?? false)
                || (pid.map { line.contains("[\($0)]") || line.contains(" \($0) ") || line.contains("\($0):") } ?? false)
        }

        static func isTimestampedPlainMessage(_ line: String) -> Bool {
            let hasTimestampPrefix = line.range(of: #"^\d{4}-\d{2}-\d{2}\s"#, options: .regularExpression) != nil
            return hasTimestampPrefix && !line.contains("] [")
        }

        static func isLikelyDeveloperPrint(_ line: String) -> Bool {
            let hasTimestampPrefix = line.range(of: #"^\d{4}-\d{2}-\d{2}\s"#, options: .regularExpression) != nil
            return !hasTimestampPrefix
                && !line.contains("Acquired tunnel connection to device.")
                && !line.contains("Enabling developer disk image services.")
                && !line.contains("Acquired usage assertion.")
                && !line.hasPrefix("Launched application with ")
                && !line.hasPrefix("Waiting for the application to terminate")
        }

        static func looksLikeUserPrint(
            _ line: String,
            sender: Sender?,
            observedPID: Int?
        ) -> Bool {
            guard let sender else { return false }
            if let observedPID, sender.pid != observedPID {
                return false
            }

            let hasTimestampPrefix = line.range(of: #"^\d{4}-\d{2}-\d{2}\s"#, options: .regularExpression) != nil
            if !hasTimestampPrefix {
                return true
            }

            return !line.contains("] [")
        }

        static func isLikelyFrameworkNoise(_ line: String) -> Bool {
            let markers = [
                "[connection]",
                "[SceneExtension]",
                "[Application]",
                "[BackgroundTask]",
                "[InterfaceStyle]",
                "[EventDeferring]",
                "[KeyWindow]",
                "[Scenes]",
                "[AX",
                "[EventDelivery]",
                "[monitor]",
                "[activity]",
                "[biome-",
                "[UIScreen]",
                "[Common]",
                "[XPCErrors]",
            ]
            return markers.contains { line.contains($0) }
        }
    }

    private struct ConsoleOutputPolicy {
        typealias Sender = LogLineRules.Sender

        let expectedNames: Set<String>
        let bundleID: String
        let level: Int

        init(expectedNames: Set<String>, bundleID: String, verbosity: Int) {
            self.expectedNames = expectedNames
            self.bundleID = bundleID
            self.level = max(1, min(verbosity, 3))
        }

        func parseSender(from line: String) -> Sender? {
            LogLineRules.parseSender(from: line)
        }

        func isExpectedSender(_ sender: Sender?) -> Bool {
            guard let sender else { return false }
            return expectedNames.contains(sender.name)
        }

        func shouldPrint(line: String, sender: Sender?, observedPID: Int?) -> Bool {
            let matchesProcess = isExpectedSender(sender)
            let matchesPID = observedPID.map { sender?.pid == $0 } ?? true
            let mentionsTarget = LogLineRules.mentionsTarget(line: line, names: expectedNames, bundleID: bundleID, pid: observedPID)
            let looksLikeCrashSignal = LogLineRules.looksLikeCrashSignal(line)
            let isTouchEventNoise = LogLineRules.isTouchEventNoise(line)
            let timestampedPlainMessage = LogLineRules.isTimestampedPlainMessage(line)
            let isLikelyDeveloperPrint = LogLineRules.isLikelyDeveloperPrint(line)
            let looksLikeUserPrint = LogLineRules.looksLikeUserPrint(line, sender: sender, observedPID: observedPID)
            let isLikelyFrameworkNoise = LogLineRules.isLikelyFrameworkNoise(line)

            switch level {
            case 0:
                return isLikelyDeveloperPrint
                    || timestampedPlainMessage
                    || ((matchesProcess && matchesPID) && looksLikeCrashSignal)
                    || ((matchesProcess && matchesPID) && looksLikeUserPrint && !isTouchEventNoise)
                    || ((matchesProcess && matchesPID) && !isTouchEventNoise && !isLikelyFrameworkNoise)
            case 1:
                return isLikelyDeveloperPrint || timestampedPlainMessage || (((matchesProcess && matchesPID) || mentionsTarget) && !isTouchEventNoise)
            case 2:
                return isLikelyDeveloperPrint || timestampedPlainMessage || ((!isTouchEventNoise) && (matchesProcess || mentionsTarget || looksLikeCrashSignal))
            default:
                return true
            }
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

    private func expectedBundleIdentifier(app: URL) throws -> String {
        let infoPlist = app.appendingPathComponent("Info.plist")
        guard let data = FileManager.default.contents(atPath: infoPlist.path) else {
            throw Console.Error("Could not read Info.plist at '\(infoPlist.path)'")
        }

        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = plist as? [String: Any],
              let bundleID = dict["CFBundleIdentifier"] as? String,
              !bundleID.isEmpty
        else {
            throw Console.Error("Info.plist missing CFBundleIdentifier")
        }

        return bundleID
    }

    private func runXcrun(_ args: [String]) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun") else {
            throw Console.Error("xcrun is unavailable on this host")
        }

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

    private var supportsXcodeDeviceCtl: Bool {
        FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun")
    }

    private func debugserverUnavailableMessage(for connection: Connection) async -> String {
        let productVersion = try? await connection.productVersion()
        let majorVersion = productVersion?
            .split(separator: ".")
            .first
            .flatMap { Int($0) }
        if let majorVersion, majorVersion >= 17 {
            let versionSuffix = productVersion.map { " on iOS \($0)" } ?? ""
            return "Debugserver is unavailable over lockdownd\(versionSuffix). This device likely requires a trusted CoreDevice/remoted tunnel instead of the legacy lockdown debugserver service, even when a personalized developer disk image is mounted."
        }

        return "Debugserver is unavailable on this device. A developer disk image likely is not mounted."
    }

    private func launchDirect(bundleID: String, on client: ClientDevice) async throws -> LaunchResult {
        let connection = try await Connection.connection(
            forUDID: client.udid,
            preferences: .init(lookupMode: client.lookupMode),
            progress: { _ in }
        )

        let installProxy: InstallationProxyClient = try await connection.startClient()
        let executable: URL
        do {
            executable = try installProxy.executable(forBundleID: bundleID)
        } catch {
            throw Console.Error("Could not find an installed app with bundle ID '\(bundleID)'")
        }

        let workingDirectory = executable.deletingLastPathComponent().path

        let debugserver: DebugserverClient
        do {
            debugserver = try await connection.startClient(sendEscrowBag: true)
        } catch let error as LockdownClient.Error where error == .invalidService {
            throw Console.Error(await debugserverUnavailableMessage(for: connection))
        }
        guard debugserver_client_set_receive_params(debugserver.raw, { 0 }, 250) == DEBUGSERVER_E_SUCCESS else {
            throw Console.Error("Launch failed (!set_receive_params)")
        }
        do {
            _ = try debugserver.send(command: "QSetMaxPacketSize:", arguments: ["1024"])
        } catch {
            throw Console.Error("Launch failed at QSetMaxPacketSize: \(error)")
        }
        let workingDirResponse = try? debugserver.send(command: "QSetWorkingDir:", arguments: [workingDirectory])
        if let workingDirResponse, workingDirResponse != Data("OK".utf8) {
            throw Console.Error("Launch failed (!QSetWorkingDir)")
        }

        var cArgs: [UnsafeMutablePointer<Int8>?] = [strdup(executable.path)]
        defer { cArgs.forEach { $0.map { free($0) } } }

        var rawLaunchResponse: UnsafeMutablePointer<Int8>?
        let launchError = debugserver_client_set_argv(
            debugserver.raw,
            Int32(cArgs.count),
            &cArgs,
            &rawLaunchResponse
        )

        let launchResponse: String?
        if let rawLaunchResponse {
            launchResponse = String(cString: rawLaunchResponse)
            free(rawLaunchResponse)
        } else {
            launchResponse = nil
        }

        guard launchError == DEBUGSERVER_E_SUCCESS || launchResponse != nil else {
            throw Console.Error("Launch failed (!set_argv)")
        }

        if let launchResponse, launchResponse != "OK" {
            throw Console.Error("Launch failed (\(launchResponse))")
        }

        let launchSuccessResponse: Data
        do {
            launchSuccessResponse = try debugserver.send(command: "qLaunchSuccess", arguments: [])
        } catch {
            throw Console.Error("Launch failed at qLaunchSuccess: \(error)")
        }
        guard launchSuccessResponse == Data("OK".utf8) else {
            throw Console.Error("Launch failed (!qLaunchSuccess)")
        }
        do {
            try debugserver.send(command: "D", arguments: [])
        } catch {
            throw Console.Error("Launch failed at detach: \(error)")
        }

        let pid = (try? await withTimeout(seconds: 10, operationName: "Direct launch PID resolution") {
            while true {
                let installProxy: InstallationProxyClient = try await connection.startClient()
                struct ProcessInfo: Decodable {
                    let pid: Int?

                    enum CodingKeys: String, CodingKey {
                        case pid = "PID"
                    }
                }

                let result = try installProxy.lookup(
                    resultType: ProcessInfo.self,
                    apps: [bundleID],
                    options: .init(
                        applicationType: "Any",
                        returnAttributes: ["CFBundleIdentifier", "PID"]
                    )
                )

                if let pid = result[bundleID]?.pid, pid > 0 {
                    return pid
                }

                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }) ?? 0

        return .init(
            deviceIdentifier: client.udid,
            processIdentifier: pid,
            executable: executable
        )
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

    private func installedBundleIdentifiers(on client: ClientDevice) async throws -> [String] {
        let temp = try TemporaryDirectory(name: "xtool-dev-apps")
        let jsonURL = temp.url.appendingPathComponent("apps.json")

        _ = try await runXcrun([
            "devicectl", "device", "info", "apps",
            "--device", client.udid,
            "--json-output", jsonURL.path,
            "--quiet",
        ])

        struct AppsJSON: Decodable {
            struct ResultNode: Decodable {
                struct AppNode: Decodable {
                    let bundleIdentifier: String
                }

                let installedApps: [AppNode]
            }

            let result: ResultNode
        }

        let data = try Data(contentsOf: jsonURL)
        let decoded = try JSONDecoder().decode(AppsJSON.self, from: data)
        return decoded.result.installedApps.map(\.bundleIdentifier)
    }

    private func resolveInstalledBundleID(on client: ClientDevice, expectedBaseBundleID: String) async throws -> String? {
        let installed = try await installedBundleIdentifiers(on: client)

        if installed.contains(expectedBaseBundleID) {
            return expectedBaseBundleID
        }

        let suffix = ".\(expectedBaseBundleID)"
        let suffixMatches = installed.filter { $0.hasSuffix(suffix) }
        if let prefixed = suffixMatches.first(where: { $0.hasPrefix("XTL-") }) {
            return prefixed
        }
        return suffixMatches.first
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

    private func launch(
        bundleID: String,
        on client: ClientDevice,
        startStopped: Bool = false
    ) async throws -> LaunchResult {
        let temp = try TemporaryDirectory(name: "xtool-dev-launch")
        let jsonURL = temp.url.appendingPathComponent("launch.json")
        let envJSON = "{\"OS_ACTIVITY_DT_MODE\":\"1\",\"NSUnbufferedIO\":\"YES\",\"CFLOG_FORCE_STDERR\":\"YES\",\"IDEPreferLogStreaming\":\"YES\"}"

        var args = [
            "devicectl", "device", "process", "launch",
            "--device", client.udid,
            "--environment-variables", envJSON,
            "--json-output", jsonURL.path,
        ]
        if startStopped {
            args.append("--start-stopped")
        }
        args.append(bundleID)

        _ = try await runXcrun(args)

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

    private func launchWithConsole(
        bundleID: String,
        on client: ClientDevice,
        executableName: String,
        appName: String,
        verbosity: Int,
        timeoutSeconds: Int
    ) async throws -> (LaunchResult, ConsoleLaunchSession) {
        let envJSON = "{\"OS_ACTIVITY_DT_MODE\":\"1\",\"NSUnbufferedIO\":\"YES\",\"CFLOG_FORCE_STDERR\":\"YES\",\"IDEPreferLogStreaming\":\"YES\"}"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = [
            "devicectl", "device", "process", "launch",
            "--device", client.udid,
            "--environment-variables", envJSON,
            "--console",
            bundleID,
        ]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let observedProcess = LockIsolated<(pid: Int, name: String)?>(nil)
        let pendingOutput = LockIsolated("")
        let expectedNames: Set<String> = [
            executableName,
            appName,
            executableName.replacingOccurrences(of: "-App", with: ""),
            appName.replacingOccurrences(of: "-App", with: "")
        ]
        let policy = ConsoleOutputPolicy(expectedNames: expectedNames, bundleID: bundleID, verbosity: verbosity)

        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                if policy.level >= 1 {
                    print(text, terminator: "")
                }
                pendingOutput.withValue { pending in
                    pending += text
                    while let lineBreakIndex = pending.firstIndex(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) {
                        let line = String(pending[..<lineBreakIndex])
                        var removalEnd = lineBreakIndex
                        while removalEnd < pending.endIndex,
                              pending[removalEnd] == "\n" || pending[removalEnd] == "\r" || pending[removalEnd] == "\0"
                        {
                            removalEnd = pending.index(after: removalEnd)
                        }
                        pending.removeSubrange(..<removalEnd)

                        guard !line.isEmpty else { continue }

                        let sender = policy.parseSender(from: line)

                        if let sender, policy.isExpectedSender(sender) {
                            observedProcess.withValue { current in
                                if current == nil {
                                    current = (pid: sender.pid, name: sender.name)
                                }
                            }
                        }

                        if policy.level == 0 && policy.shouldPrint(line: line, sender: sender, observedPID: observedProcess.value?.pid) {
                            print(line)
                        }
                    }
                }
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
            if let observed = observedProcess.value {
                let result = LaunchResult(
                    deviceIdentifier: client.udid,
                    processIdentifier: observed.pid,
                    executable: URL(fileURLWithPath: "/\(executableName)")
                )
                return (result, ConsoleLaunchSession(process: process, outputPipe: pipe))
            }

            if let running = try await runningProcesses(on: client, where: { executablePath in
                let appPathToken = "/\(appName).app/"
                return executablePath.hasSuffix("/\(executableName)") || executablePath.contains(appPathToken)
            }).first {
                let result = LaunchResult(
                    deviceIdentifier: client.udid,
                    processIdentifier: running.pid,
                    executable: URL(fileURLWithPath: running.executable)
                )
                return (result, ConsoleLaunchSession(process: process, outputPipe: pipe))
            }

            try await Task.sleep(nanoseconds: 200_000_000)
        }

        pipe.fileHandleForReading.readabilityHandler = nil
        if process.isRunning {
            process.terminate()
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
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
                    for _ in 0..<20 where process.isRunning {
                        usleep(50_000)
                    }
                    if process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                        for _ in 0..<20 where process.isRunning {
                            usleep(50_000)
                        }
                    }
                }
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

        let signalReceived = LockIsolated(false)
        let signalQueue = DispatchQueue(label: "xtool.attach.signals")
        let previousSIGTERM = signal(SIGTERM, SIG_IGN)
        let previousSIGINT = signal(SIGINT, SIG_IGN)
        let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
        let terminateAttach: @Sendable () -> Void = {
            signalReceived.withValue { $0 = true }
            if process.isRunning {
                process.terminate()
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        sigtermSource.setEventHandler(handler: terminateAttach)
        sigintSource.setEventHandler(handler: terminateAttach)
        sigtermSource.resume()
        sigintSource.resume()
        defer {
            sigtermSource.cancel()
            sigintSource.cancel()
            _ = signal(SIGTERM, previousSIGTERM)
            _ = signal(SIGINT, previousSIGINT)
        }

        let start = Date()
        var didTimeout = false
        while process.isRunning {
            try Task.checkCancellation()
            if signalReceived.value {
                throw CancellationError()
            }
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

        if signalReceived.value || Task.isCancelled {
            throw CancellationError()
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
                    kill(consoleSession.process.processIdentifier, SIGKILL)
                }
            }
        }

        if let launchedProcessID {
            do {
                try await terminateProcess(on: client, pid: launchedProcessID)
                print("Stopped app process (pid: \(launchedProcessID))")
            } catch is CancellationError {
            } catch {
                if String(describing: error).contains("CancellationError") {
                    return
                }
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
        continueOnAttach: Bool = false,
        onAttached: @escaping @Sendable () -> Void = {}
    ) async throws {
        guard FileManager.default.fileExists(atPath: localExecutable.path) else {
            throw Console.Error("Local executable not found at '\(localExecutable.path)'")
        }

        let attachCommand = "device process attach -p \(processIdentifier)"

        let command = [
            "xcrun", "lldb", "-Q",
            "-o", shellQuote("platform select remote-ios"),
            "-o", shellQuote("device select \(deviceIdentifier)"),
            "-o", shellQuote("target create \(localExecutable.path)"),
            "-o", shellQuote(attachCommand),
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
        let sentContinue = LockIsolated(false)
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
                let output = String(decoding: value, as: UTF8.self)
                if !sawAttachSuccess.value {
                    if output.contains("Process \(processIdentifier) is running.")
                        || output.contains("Process \(processIdentifier) stopped")
                        || output.contains("thread #1, stop reason")
                    {
                        sawAttachSuccess.withValue { $0 = true }
                    }
                }

                if !sentContinue.value {
                    let isStopped = output.contains("Process \(processIdentifier) stopped")
                        || output.contains("stop reason = signal SIGSTOP")
                    if isStopped {
                        sentContinue.withValue { $0 = true }
                        if verbosity >= 1 {
                            print("Continuing app after debugger attach...")
                        }
                        let continueCommand = Data("process continue\n".utf8)
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: continueCommand)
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
                    kill(process.processIdentifier, SIGKILL)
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
        guard let device = client.device else {
            throw Console.Error("Log streaming requires a libimobiledevice device handle for the selected transport")
        }

        var rawClient: syslog_relay_client_t?
        let startError = syslog_relay_client_start_service(device.raw, &rawClient, "xtool")
        guard startError == SYSLOG_RELAY_E_SUCCESS, let rawClient else {
            throw Console.Error("Could not start syslog relay (\(startError.rawValue))")
        }

        defer {
            _ = syslog_relay_client_free(rawClient)
        }

        let level = max(0, min(verbosity, 3))
        print("Streaming debug logs (level: \(level), Ctrl+C to stop)...")
        let targetNames: Set<String> = [processName]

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
                let sender = LogLineRules.parseSender(from: line)

                let matchesProcess = sender?.name == processName
                let matchesPID = selectedPID.map { sender?.pid == $0 } ?? true
                let mentionsTarget = LogLineRules.mentionsTarget(line: line, names: targetNames, bundleID: selectedBundleID, pid: selectedPID)
                let looksLikeCrashSignal = LogLineRules.looksLikeCrashSignal(line)
                let isTouchEventNoise = LogLineRules.isTouchEventNoise(line)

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
            lookupMode: client.lookupMode,
            auth: try token.authData(),
            configureDevice: false,
            preferredDeviceName: client.deviceName,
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
            let baseBundleID = try expectedBundleIdentifier(app: output)
            let appName = output.deletingPathExtension().lastPathComponent
            let existingBundleID = supportsXcodeDeviceCtl
                ? (try? await resolveInstalledBundleID(on: client, expectedBaseBundleID: baseBundleID))
                : nil

            if lldbLaunch && !attach {
                throw Console.Error("--lldb-launch requires debugger attach; remove --no-attach")
            }

            if attach && !supportsXcodeDeviceCtl {
                throw Console.Error("Debugger attach currently requires host xcrun/LLDB support")
            }

            let canUseSyslogRelay = client.device != nil
            if logs && !canUseSyslogRelay {
                print("Log streaming requested, but selected network transport does not expose a libimobiledevice device handle on this host. Continuing without log stream.")
            }
            let shouldStreamLogs = logs && canUseSyslogRelay

            if shouldStreamLogs {
                print("Log streaming enabled (Ctrl+C to stop)...")
            }

            if supportsXcodeDeviceCtl {
                try await terminateStaleInstallProcesses(on: client)
                try await terminateExistingProcessIfNeeded(on: client, expectedExecutable: executableName, appName: appName)
            }

            var bundleID: String?
            let launchResult: LaunchResult
            let installResult = LockIsolated<Result<String, Error>?>(nil)
            DispatchQueue.global(qos: .userInitiated).async {
                Task {
                    do {
                        let installedBundleID = try await installer.install(app: output, timeout: TimeInterval(launchTimeout))
                        installResult.withValue { $0 = .success(installedBundleID) }
                    } catch {
                        installResult.withValue { $0 = .failure(error) }
                    }
                }
            }

            let installStart = Date()
            var fallbackBundleID: String?
            while Date().timeIntervalSince(installStart) < Double(launchTimeout) {
                if let result = installResult.value {
                    switch result {
                    case .success(let installedBundleID):
                        bundleID = installedBundleID
                    case .failure(let error):
                        throw error
                    }
                    fallbackBundleID = nil
                    break
                }

                let status = installDelegate.currentStatus()
                let isVerifying100 = status.stage == "Verifying" && (status.progressPercent ?? 0) >= 100
                let verifyingStallSeconds = status.updatedAt.map { Date().timeIntervalSince($0) } ?? 0

                if isVerifying100 && verifyingStallSeconds >= 8 {
                    if let resolved = existingBundleID {
                        print("\nInstall appears complete but callback stalled after Verify; continuing with resolved bundle ID: \(resolved)")
                        fallbackBundleID = resolved
                        break
                    }
                }

                usleep(500_000)
            }

            if let fallbackBundleID {
                bundleID = fallbackBundleID
            } else if let result = installResult.value {
                switch result {
                case .success(let installedBundleID):
                    bundleID = installedBundleID
                case .failure(let error):
                    throw error
                }
            } else {
                throw Console.Error("Install timed out after \(launchTimeout)s")
            }

            guard let bundleID else {
                throw Console.Error("Install did not produce a bundle identifier")
            }
            selectedBundleID.withValue { $0 = bundleID }
            print()
            print("Installed app bundle ID: \(bundleID)")
            print("Launching app on device...")
            if !supportsXcodeDeviceCtl {
                if lldbLaunch {
                    throw Console.Error("--lldb-launch currently requires host xcrun/devicectl support")
                }
                #if !os(macOS)
                if client.connectionType == .network, client.device == nil {
                    let remoteLaunch = try await withTimeout(seconds: launchTimeout, operationName: "Launch") {
                        try await Task.detached(priority: .userInitiated) {
                            try PyMobileDevice3NetworkBridge.launch(bundleID: bundleID, udid: client.udid)
                        }.value
                    }
                    launchResult = .init(
                        deviceIdentifier: client.udid,
                        processIdentifier: remoteLaunch.pid ?? 0,
                        executable: URL(fileURLWithPath: "/\(executableName)")
                    )
                } else {
                    launchResult = try await withTimeout(seconds: launchTimeout, operationName: "Launch") {
                        try await launchDirect(bundleID: bundleID, on: client)
                    }
                }
                #else
                launchResult = try await withTimeout(seconds: launchTimeout, operationName: "Launch") {
                    try await launchDirect(bundleID: bundleID, on: client)
                }
                #endif
            } else if logs && !lldbLaunch {
                let launched = try await withTimeout(seconds: launchTimeout, operationName: "Launch") {
                    try await launchWithConsole(
                        bundleID: bundleID,
                        on: client,
                        executableName: executableName,
                        appName: appName,
                        verbosity: verbose,
                        timeoutSeconds: launchTimeout
                    )
                }
                launchResult = launched.0
                consoleSession = launched.1
            } else if lldbLaunch {
                launchResult = try await withTimeout(seconds: launchTimeout, operationName: "Launch") {
                    try await launch(bundleID: bundleID, on: client, startStopped: true)
                }
            } else {
                launchResult = try await withTimeout(seconds: launchTimeout, operationName: "Launch") {
                    try await launch(bundleID: bundleID, on: client)
                }
            }
            if launchResult.processIdentifier > 0 {
                print("Launched \(launchResult.executable.lastPathComponent) (pid: \(launchResult.processIdentifier))")
                launchedProcessID = launchResult.processIdentifier
                selectedLogPID.withValue { $0 = launchResult.processIdentifier }
            } else {
                print("Launched \(launchResult.executable.lastPathComponent)")
            }

            if shouldStreamLogs && consoleSession == nil {
                logTask = Task {
                    do {
                        try await streamLogs(
                            on: client,
                            processName: launchResult.executable.lastPathComponent,
                            processIdentifier: selectedLogPID,
                            bundleID: selectedBundleID,
                            verbosity: verbose
                        )
                    } catch is CancellationError {
                    } catch {
                        print("Log stream ended: \(error)")
                    }
                }
            }

            if attach {
                let localExecutable = output.appendingPathComponent(launchResult.executable.lastPathComponent)
                print("Attaching debugger (timeout: \(attachTimeout)s)...")
                if client.connectionType == .network {
                    do {
                        try await attach(
                            deviceIdentifier: launchResult.deviceIdentifier,
                            processIdentifier: launchResult.processIdentifier,
                            localExecutable: localExecutable
                        )
                        try Task.checkCancellation()
                        print("Attached to process successfully")
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        let launchedAppName = launchResult.executable.deletingLastPathComponent().deletingPathExtension().lastPathComponent
                        await printAttachDiagnostics(
                            on: client,
                            processName: launchResult.executable.lastPathComponent,
                            appName: launchedAppName
                        )
                        throw Console.Error("Wireless debugger attach failed: \(error)")
                    }
                } else {
                    let crashTracerAttached = LockIsolated(false)
                    debuggerTask = Task {
                        do {
                            try await runCrashTracer(
                                deviceIdentifier: launchResult.deviceIdentifier,
                                processIdentifier: launchResult.processIdentifier,
                                localExecutable: localExecutable,
                                verbosity: verbose,
                                continueOnAttach: lldbLaunch,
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
            }

            if shouldStreamLogs && consoleSession == nil && attach {
                logTask = Task {
                    do {
                        try await streamLogs(
                            on: client,
                            processName: launchResult.executable.lastPathComponent,
                            processIdentifier: selectedLogPID,
                            bundleID: selectedBundleID,
                            verbosity: verbose
                        )
                    } catch is CancellationError {
                    } catch {
                        print("Log stream ended: \(error)")
                    }
                }
            }

            if logTask != nil || debuggerTask != nil || consoleSession != nil {
                print("Session active (logs/debugger attached). Press Ctrl+C to stop.")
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
