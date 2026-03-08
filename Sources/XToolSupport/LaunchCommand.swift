import Foundation
import XKit
import SwiftyMobileDevice
import libimobiledevice
import ArgumentParser

struct LaunchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "launch",
        abstract: "Launch an installed app"
    )

    @OptionGroup var connectionOptions: ConnectionOptions

    @Argument(
        help: "The app to launch"
    ) var bundleID: String

    @Argument(
        help: .init(
            "Launch arguments to pass to the app",
            valueName: "arg"
        )
    ) var args: [String] = []

    func run() async throws {
        let client = try await connectionOptions.client()

        let connection = try await Connection.connection(
            forUDID: client.udid,
            preferences: .init(lookupMode: .only(client.connectionType)),
            progress: { _ in }
        )

        let installProxy: InstallationProxyClient = try await connection.startClient()
        let executable: URL
        do {
            executable = try installProxy.executable(forBundleID: bundleID)
        } catch {
            throw Console.Error("Could not find an installed app with bundle ID '\(bundleID)'")
        }

        struct AppInfo: Decodable {
            let container: String?

            enum CodingKeys: String, CodingKey {
                case container = "Container"
            }
        }
        let appInfo = try installProxy.lookup(
            resultType: AppInfo.self,
            apps: [bundleID],
            options: .init(
                applicationType: "Any",
                returnAttributes: ["CFBundleIdentifier", "Container"]
            )
        )
        guard let workingDirectory = appInfo[bundleID]?.container else {
            throw Console.Error("Could not determine app container for '\(bundleID)'")
        }

        print("Launching \(executable.lastPathComponent)...")

        let debugserver: DebugserverClient = try await connection.startClient(sendEscrowBag: true)
        guard debugserver_client_set_receive_params(debugserver.raw, { 0 }, 250) == DEBUGSERVER_E_SUCCESS else {
            throw Console.Error("Launch failed (!set_receive_params)")
        }
        do {
            _ = try debugserver.send(command: "QSetMaxPacketSize:", arguments: ["1024"])
        } catch {
            throw Console.Error("Launch failed at QSetMaxPacketSize: \(error)")
        }
        let workingDirResponse: Data
        do {
            workingDirResponse = try debugserver.send(command: "QSetWorkingDir:", arguments: [workingDirectory])
        } catch {
            throw Console.Error("Launch failed at QSetWorkingDir: \(error)")
        }
        guard workingDirResponse == Data("OK".utf8) else {
            throw Console.Error("Launch failed (!QSetWorkingDir)")
        }

        var cArgs: [UnsafeMutablePointer<Int8>?] = [strdup(executable.path)] + args.map { strdup($0) }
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
    }
}
