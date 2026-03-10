import Foundation
import XKit
import SwiftyMobileDevice
import ArgumentParser

struct UninstallCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "uninstall",
        abstract: "Uninstall an installed app"
    )

    @OptionGroup var connectionOptions: ConnectionOptions

    @Argument(
        help: "The app to uninstall"
    ) var bundleID: String

    func run() async throws {
        let client = try await connectionOptions.client()
        guard let device = client.device else {
            throw Console.Error("This uninstall path requires a libimobiledevice device handle for the selected transport")
        }
        let installProxy = try InstallationProxyClient(device: device, label: "xtool-inst")
        do {
            try await installProxy.uninstall(
                bundleID: bundleID,
                progress: { _ in }
            )
        } catch {
            print("Failed: \(error)")
            return
        }
        print("Success!")
    }
}
