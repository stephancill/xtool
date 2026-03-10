import Foundation
import SwiftyMobileDevice
import ConcurrencyExtras
import Dependencies
import XUtils

extension LockdownClient {
    static let installerLabel = "xtool"
}

#if !os(iOS)

public protocol IntegratedInstallerDelegate: AnyObject, Sendable {
    func setPresentedMessage(_ message: IntegratedInstaller.Message?)
    func installerDidUpdate(toStage stage: String, progress: Double?)

    // defaults to always returning true
    func confirmRevocation(of certificates: [DeveloperServicesCertificate]) async -> Bool
}

extension IntegratedInstallerDelegate {
    public func confirmRevocation(of certificates: [DeveloperServicesCertificate]) async -> Bool {
        true
    }
}

public actor IntegratedInstaller {

    public enum Error: LocalizedError {
        case alreadyInstalling
        case deviceInfoFetchFailed
        case noTeamFound
        case appExtractionFailed
        case appCorrupted
        case appPackagingFailed
        case pairingFailed

        public var errorDescription: String? {
            "Installer.Error.\(self)"
        }
    }

    public enum Message {
        case pairDevice
        case unlockDevice
    }

    let udid: String
    let lookupMode: LookupMode
    let auth: DeveloperAPIAuthData
    let configureDevice: Bool
    let preferredDeviceName: String?
    public weak var delegate: IntegratedInstallerDelegate?

    @Dependency(\.zipCompressor) private var compressor

    private var appInstaller: AppInstaller?

    private var stage: String?

    private nonisolated let updateTask = LockIsolated<Task<Void, Never>?>(nil)

    private nonisolated func queueUpdateTask(
        _ perform: @escaping @Sendable (isolated IntegratedInstaller) async -> Void
    ) {
        updateTask.withValue { task in
            task = Task { [prev = task] in
                await prev?.value
                await perform(self)
            }
        }
    }

    private func updateStage(
        to stage: String,
        initialProgress: Double? = 0
    ) async throws {
        await Task.yield()
        try Task.checkCancellation()
        updateStageIgnoringCancellation(to: stage, initialProgress: initialProgress)
    }

    private func updateStageIgnoringCancellation(
        to stage: String,
        initialProgress: Double? = 0
    ) {
        guard self.stage != stage else { return }
        self.stage = stage
        delegate?.installerDidUpdate(toStage: stage, progress: initialProgress)
    }

    private func updateProgress(to progress: Double?) async throws {
        await Task.yield()
        try Task.checkCancellation()
        updateProgressIgnoringCancellation(to: progress)
    }

    private func updateProgressIgnoringCancellation(to progress: Double?) {
        guard let stage = stage else {
            preconditionFailure("Cannot change progress without setting stage at least once")
        }
        delegate?.installerDidUpdate(toStage: stage, progress: progress)
    }

    public init(
        udid: String,
        lookupMode: LookupMode,
        auth: DeveloperAPIAuthData,
        configureDevice: Bool,
        preferredDeviceName: String? = nil,
        delegate: IntegratedInstallerDelegate
    ) {
        self.udid = udid
        self.lookupMode = lookupMode
        self.auth = auth
        self.configureDevice = configureDevice
        self.preferredDeviceName = preferredDeviceName
        self.delegate = delegate
    }

    private var usesCoreDeviceNetworkInstallFallback: Bool {
        #if os(macOS)
        lookupMode == .only(.network) && !configureDevice && FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun")
        #else
        false
        #endif
    }

    private var usesPyMobileDeviceNetworkInstallFallback: Bool {
        #if !os(macOS)
        lookupMode == .only(.network) && !configureDevice
        #else
        false
        #endif
    }

    #if os(macOS)
    private func coreDeviceDeviceName() throws -> String? {
        struct DeviceList: Decodable {
            struct ResultNode: Decodable {
                let devices: [DeviceNode]
            }

            struct DeviceNode: Decodable {
                struct DeviceProperties: Decodable {
                    let name: String?
                }

                struct HardwareProperties: Decodable {
                    let udid: String?
                }

                let deviceProperties: DeviceProperties?
                let hardwareProperties: HardwareProperties?
            }

            let result: ResultNode
        }

        let jsonURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtool-coredevice-device-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: jsonURL) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["devicectl", "list", "devices", "--json-output", jsonURL.path, "--quiet"]
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            return nil
        }

        let data = try Data(contentsOf: jsonURL)
        let decoded = try JSONDecoder().decode(DeviceList.self, from: data)
        return decoded.result.devices.first(where: { $0.hardwareProperties?.udid == udid })?.deviceProperties?.name
    }

    private func installViaCoreDevice(app: URL, timeout: TimeInterval?) throws {
        let jsonURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtool-coredevice-install-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: jsonURL) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        var arguments = [
            "devicectl", "device", "install", "app",
            "--device", udid,
            "--json-output", jsonURL.path,
            "--quiet",
            app.path,
        ]
        if let timeout, timeout > 0 {
            arguments.insert(contentsOf: ["--timeout", String(Int(timeout))], at: 3)
        }
        process.arguments = arguments

        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let details = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(
                domain: "IntegratedInstaller",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: details?.isEmpty == false ? details! : "CoreDevice app install failed"]
            )
        }
    }
    #endif

    private func performWithRecovery<T>(
        repeatAfter: TimeInterval = 0.1,
        block: () async throws -> sending T
    ) async throws -> sending T {
        var currMessage: Message?

        defer {
            if currMessage != nil {
                delegate?.setPresentedMessage(nil)
            }
        }

        while true {
            let nextMessage: Message
            do {
                return try await block()
            } catch let error as LockdownClient.Error where error == .pairingDialogResponsePending {
                nextMessage = .pairDevice
            } catch let error as LockdownClient.Error where error == .passwordProtected {
                nextMessage = .unlockDevice
            }
            if currMessage != nextMessage {
                delegate?.setPresentedMessage(nextMessage)
                currMessage = nextMessage
            }
            try await Task.sleep(seconds: repeatAfter)
        }
    }

    private func fetchPairingKeys(with lockdownClient: LockdownClient) async throws -> Data {
        try lockdownClient.setValue(udid, forDomain: "com.apple.mobile.wireless_lockdown", key: "WirelessBuddyID")
        try lockdownClient.setValue(true, forDomain: "com.apple.mobile.wireless_lockdown", key: "EnableWifiConnections")

        try await updateProgress(to: 2/3)

        // now create a new pair record based off the existing one, but replacing the
        // SystemBUID and HostID. This is necessary because if two machines with the
        // same HostID try accessing lockdown with the same device wirelessly, it'll
        // fail during the heartbeat. The SystemBUID also has to be different because
        // we can only have one HostID per SystemBUID on iOS 15+
        let oldRecord = try USBMux.pairRecord(forUDID: udid)

        var plistFormat: PropertyListSerialization.PropertyListFormat = .xml
        guard var plist = try PropertyListSerialization
                .propertyList(from: oldRecord, options: [], format: &plistFormat)
                as? [String: Any],
              let deviceCert = plist["DeviceCertificate"] as? Data,
              let hostCert = plist["HostCertificate"] as? Data,
              let rootCert = plist["RootCertificate"] as? Data,
              let systemBUIDString = plist["SystemBUID"] as? String,
              let systemBUID = UUID(uuidString: systemBUIDString)
        else { throw Error.pairingFailed }

        var bytes = systemBUID.uuid
        // byte 7 MSBs 4-7 are the uuid version field
        // byte 8 MSBs 6-7 are the variant field
        // everything else *should* be fair game to modify
        // for UUID v4
        bytes.0 = ~bytes.0
        let newSystemBUID = UUID(uuid: bytes).uuidString
        plist["SystemBUID"] = newSystemBUID

        let hostID = UUID().uuidString
        plist["HostID"] = hostID

        let record = LockdownClient.PairRecord(
            deviceCertificate: deviceCert,
            hostCertificate: hostCert,
            rootCertificate: rootCert,
            hostID: hostID,
            systemBUID: newSystemBUID
        )
        try await performWithRecovery {
            try lockdownClient.pair(withRecord: record)
        }

        let data = try PropertyListSerialization.data(
            fromPropertyList: plist, format: plistFormat, options: 0
        )

        try await updateProgress(to: 1)

        return data
    }

    @discardableResult
    public func install(app: URL, timeout: TimeInterval? = nil) async throws -> String {
        try await self.updateStage(to: "Unpacking app", initialProgress: nil)

        let _tempDir = try TemporaryDirectory(name: "staging")
        let tempDir = _tempDir.url
        defer { withExtendedLifetime(_tempDir) {} }

        switch app.pathExtension {
        case "ipa":
            try await compressor.decompress(
                file: app,
                in: tempDir,
                progress: { progress in
                    self.queueUpdateTask {
                        $0.updateProgressIgnoringCancellation(to: progress)
                    }
                }
            )
        case "app":
            let payload = tempDir.appendingPathComponent("Payload")
            let dest = payload.appendingPathComponent(app.lastPathComponent)
            try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: false)
            try FileManager.default.copyItem(at: app, to: dest)
        default:
            throw Error.appExtractionFailed
        }

        try await self.updateProgress(to: 1)

        let payload = tempDir.appendingPathComponent("Payload")
        guard let appDir = payload.implicitContents.first(where: { $0.pathExtension == "app" })
            else { throw Error.appExtractionFailed }

        try await updateStage(to: "Preparing device")

        let deviceName: String
        if usesCoreDeviceNetworkInstallFallback || usesPyMobileDeviceNetworkInstallFallback {
            try await updateProgress(to: 1)
            #if os(macOS)
            let resolvedDeviceName = try coreDeviceDeviceName()
            deviceName = preferredDeviceName ?? resolvedDeviceName ?? udid
            #else
            deviceName = preferredDeviceName ?? udid
            #endif
        } else {
            // TODO: Maybe use `Connection` here instead of creating the lockdown
            // client manually?
            let device = try Device(udid: udid, lookupMode: lookupMode)

            try await updateProgress(to: configureDevice ? 1/3 : 1/2)

            // we can't reuse any previously created client because we need to perform a handshake this time
            let lockdownClient = try await performWithRecovery {
                try LockdownClient(
                    device: device,
                    label: LockdownClient.installerLabel,
                    performHandshake: true
                )
            }

            deviceName = try lockdownClient.deviceName()

            let pairingKeys: Data? = if configureDevice {
                try await fetchPairingKeys(with: lockdownClient)
            } else {
                nil
            }
            _ = pairingKeys

            try await updateProgress(to: 1)
        }

        let context = try SigningContext(
            auth: auth,
            targetDevice: .init(udid: udid, name: deviceName)
        )

        let signer = AutoSigner(context: context) { certs in
            await self.delegate?.confirmRevocation(of: certs) ?? false
        }
        let bundleID = try await signer.sign(
            app: appDir,
            status: { @Sendable status in
                self.queueUpdateTask {
                    $0.updateStageIgnoringCancellation(to: status)
                }
            },
            progress: { progress in
                self.queueUpdateTask {
                    $0.updateProgressIgnoringCancellation(to: progress)
                }
            },
            didProvision: { @Sendable [self] in
                // TODO: reintroduce Superconfig
                _ = self
            }
        )

        if usesCoreDeviceNetworkInstallFallback || usesPyMobileDeviceNetworkInstallFallback {
            try await self.updateStage(to: "Installing", initialProgress: nil)
            try await self.updateProgress(to: 0)
            #if os(macOS)
            if usesCoreDeviceNetworkInstallFallback {
                try installViaCoreDevice(app: appDir, timeout: timeout)
            } else {
                preconditionFailure("Unexpected fallback mode on macOS")
            }
            #else
            if usesPyMobileDeviceNetworkInstallFallback {
                try PyMobileDevice3NetworkBridge.install(app: appDir, udid: udid, timeout: timeout)
            } else {
                preconditionFailure("Unexpected fallback mode on non-macOS platform")
            }
            #endif
            try await self.updateProgress(to: 1)
        } else {
            try await self.updateStage(to: "Packaging", initialProgress: nil)

            let ipa = try await compressor.compress(
                directory: payload,
                progress: { progress in
                    self.queueUpdateTask {
                        $0.updateProgressIgnoringCancellation(to: progress)
                    }
                }
            )

            try await self.updateProgress(to: 1)

            let appInstaller = AppInstaller(ipa: ipa, udid: udid, connectionPreferences: .init(lookupMode: lookupMode))
            self.appInstaller = appInstaller
            try await appInstaller.install(
                timeout: timeout,
                progress: { stage in
                    self.queueUpdateTask {
                        $0.updateStageIgnoringCancellation(to: stage.displayName)
                        $0.updateProgressIgnoringCancellation(to: stage.displayProgress)
                    }
                }
            )
        }
        return bundleID
    }

}

#endif
