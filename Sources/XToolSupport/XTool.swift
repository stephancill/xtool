import Foundation
import XKit
import ArgumentParser
import XUtils
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

nonisolated(unsafe) private var xtoolSignalWriteFD: Int32 = -1

private func xtoolSignalHandler(_ signal: Int32) -> Void {
    guard xtoolSignalWriteFD >= 0 else { return }
    var byte = UInt8(truncatingIfNeeded: signal)
    _ = write(xtoolSignalWriteFD, &byte, 1)
}

public enum XTool {
    public static func run(arguments: [String]? = nil) async throws {
        TemporaryDirectory.prepare()
        await XToolCommand.cancellableMain(arguments)
    }
}

private struct XToolCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "xtool",
        abstract: "Cross-platform Xcode replacement",
        version: "xtool \(XTool.version)",
        groupedSubcommands: [
            CommandGroup(
                name: "Configuration",
                subcommands: [
                    SetupCommand.self,
                    AuthCommand.self,
                    SDKCommand.self,
                ]
            ),
            CommandGroup(
                name: "Development",
                subcommands: [
                    NewCommand.self,
                    DevCommand.self,
                    DSCommand.self,
                ]
            ),
            CommandGroup(
                name: "Device",
                subcommands: [
                    DevicesCommand.self,
                    InstallCommand.self,
                    UninstallCommand.self,
                    LaunchCommand.self,
                ]
            )
        ]
    )
}

#if compiler(<6.2)
private typealias SendableMetatype = Any
#endif

extension ParsableCommand where Self: SendableMetatype {
    fileprivate static func cancellableMain(_ arguments: [String]? = nil) async {
        let (canStart, cont) = AsyncStream.makeStream(of: Never.self)
        let task = Task {
            for await _ in canStart {}
            guard !Task.isCancelled else { return }
            do {
                var command = try self.parseAsRoot(arguments)
                if var asyncCommand = command as? AsyncParsableCommand {
                    try await asyncCommand.run()
                } else {
                    try command.run()
                }
            } catch where error is CancellationError || Task.isCancelled {
                print("Cancelled.")
                self.exit()
            } catch {
                if ProcessInfo.processInfo.environment["XTL_DEBUG_ERRORS"] != nil {
                    print("ERROR DETAILS:")
                    print(String(reflecting: error))
                }
                self.exit(withError: error)
            }
        }

        var signalPipe = [Int32](repeating: -1, count: 2)
        var previousSigInt: sig_t?
        var previousSigTerm: sig_t?
        var signalSource: DispatchSourceRead?

        if pipe(&signalPipe) == 0 {
            xtoolSignalWriteFD = signalPipe[1]
            previousSigInt = signal(SIGINT, xtoolSignalHandler)
            previousSigTerm = signal(SIGTERM, xtoolSignalHandler)

            let signalQueue = DispatchQueue(label: "xtool.signal-bridge")
            let source = DispatchSource.makeReadSource(fileDescriptor: signalPipe[0], queue: signalQueue)
            source.setEventHandler {
                var buffer = [UInt8](repeating: 0, count: 32)
                _ = read(signalPipe[0], &buffer, buffer.count)
                task.cancel()
            }
            source.resume()
            signalSource = source
        }

        cont.finish()

        await task.value

        signalSource?.cancel()
        if signalPipe[0] >= 0 {
            _ = close(signalPipe[0])
        }
        if signalPipe[1] >= 0 {
            _ = close(signalPipe[1])
        }
        xtoolSignalWriteFD = -1

        if let previousSigInt {
            _ = signal(SIGINT, previousSigInt)
        }
        if let previousSigTerm {
            _ = signal(SIGTERM, previousSigTerm)
        }
    }
}
