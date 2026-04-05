import Foundation
import SwiftyMobileDevice

public struct ClientDevice: Sendable {
    public enum SearchMode: CaseIterable, Sendable {
        case usb
        case network
        case all

        fileprivate func allows(_ connectionType: ConnectionType) -> Bool {
            switch self {
            case .usb:
                return connectionType == .usb
            case .network:
                return connectionType == .network
            case .all:
                return true
            }
        }
    }

    private let key: ConnectionManager.ConnectionKey
    private let value: ConnectionManager.ConnectionValue

    public var udid: String { key.udid }
    public var connectionType: ConnectionType { key.connectionType }
    public var device: Device? { value.device }
    public var deviceName: String { value.deviceName }
    public var lookupMode: LookupMode { value.lookupMode }

    fileprivate init(key: ConnectionManager.ConnectionKey, value: ConnectionManager.ConnectionValue) {
        self.key = key
        self.value = value
    }

    public static func search(
        mode: SearchMode = .all,
        networkViaUSBLockdown: Bool = false
    ) async throws -> AsyncStream<[ClientDevice]> {
        try await ConnectionManager(
            searchMode: mode,
            networkViaUSBLockdown: networkViaUSBLockdown
        ).clients
    }

}

private actor ConnectionManager {
    fileprivate struct WirelessLockdownHint: Codable, Sendable {
        let supportsWirelessConnection: Bool
    }

    fileprivate struct WirelessLockdownPayload: Decodable, Sendable {
        let enableWifiConnections: Bool?
        let supportsWifi: Bool?

        enum CodingKeys: String, CodingKey {
            case enableWifiConnections = "EnableWifiConnections"
            case supportsWifi = "SupportsWifi"
        }
    }

    fileprivate struct WirelessLockdownSnapshot: Sendable {
        let udid: String
        let payload: WirelessLockdownPayload?

        var supportsWirelessConnection: Bool {
            payload?.supportsWifi == true || payload?.enableWifiConnections == true
        }
    }

    fileprivate static func wirelessLockdownSnapshots() -> [WirelessLockdownSnapshot] {
        let usbmuxUDIDs = ((try? USBMux.allDevices()) ?? [])
            .filter { $0.connectionType == .usb }
            .map(\.udid)
        let ideviceUDIDs = ((try? Device.devices()) ?? [])
            .filter { $0.connectionType == .usb }
            .map(\.udid)
        let usbUDIDs = Set(usbmuxUDIDs + ideviceUDIDs)

        let snapshots = usbUDIDs.sorted().map { udid in
            do {
                let device = try Device(udid: udid, lookupMode: .only(.usb))
                let client = try LockdownClient(
                    device: device,
                    label: LockdownClient.installerLabel,
                    performHandshake: false
                )
                let payload = try client.value(
                    ofType: WirelessLockdownPayload.self,
                    forDomain: "com.apple.mobile.wireless_lockdown",
                    key: nil
                )
                return WirelessLockdownSnapshot(udid: udid, payload: payload)
            } catch {
                return WirelessLockdownSnapshot(udid: udid, payload: nil)
            }
        }

        persistWirelessLockdownHints(from: snapshots)
        return snapshots
    }

    fileprivate static func wirelessLockdownHintsByUDID(includeLive: Bool) -> [String: WirelessLockdownHint] {
        var hints = loadWirelessLockdownHints()
        if includeLive {
            let snapshots = wirelessLockdownSnapshots()
            for snapshot in snapshots {
                hints[snapshot.udid] = WirelessLockdownHint(
                    supportsWirelessConnection: snapshot.supportsWirelessConnection
                )
            }
        }
        return hints
    }

    private static func persistWirelessLockdownHints(from snapshots: [WirelessLockdownSnapshot]) {
        var hints = loadWirelessLockdownHints()
        for snapshot in snapshots {
            hints[snapshot.udid] = WirelessLockdownHint(
                supportsWirelessConnection: snapshot.supportsWirelessConnection
            )
        }

        guard let url = wirelessLockdownCacheURL() else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(hints)
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }
    }

    private static func loadWirelessLockdownHints() -> [String: WirelessLockdownHint] {
        guard let url = wirelessLockdownCacheURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return [:]
        }

        return (try? JSONDecoder().decode([String: WirelessLockdownHint].self, from: data)) ?? [:]
    }

    private static func wirelessLockdownCacheURL() -> URL? {
        guard let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty else {
            return nil
        }

        return URL(fileURLWithPath: home)
            .appendingPathComponent(".config")
            .appendingPathComponent("xtool")
            .appendingPathComponent("wireless-lockdown-cache.json")
    }

    private static func mergedDeviceInfos(
        for searchMode: ClientDevice.SearchMode,
        networkViaUSBLockdown: Bool
    ) -> [ConnectionKey] {
        var keys = Set<ConnectionKey>()

        for dev in (try? USBMux.allDevices()) ?? [] {
            guard searchMode.allows(dev.connectionType) else { continue }
            keys.insert(ConnectionKey(udid: dev.udid, connectionType: dev.connectionType))
        }

        // Some Linux/Android stacks may not surface network devices via
        // usbmuxd_get_device_list(), but libimobiledevice's extended list can
        // still contain them. Merge both sources and de-duplicate.
        for dev in (try? Device.devices()) ?? [] {
            guard searchMode.allows(dev.connectionType) else { continue }
            keys.insert(ConnectionKey(udid: dev.udid, connectionType: dev.connectionType))
        }

        #if !os(macOS)
        if networkViaUSBLockdown && searchMode != .usb {
            let hints = wirelessLockdownHintsByUDID(includeLive: true)
            for (udid, hint) in hints {
                guard hint.supportsWirelessConnection else { continue }
                let networkKey = ConnectionKey(udid: udid, connectionType: .network)
                keys.insert(networkKey)
            }
        }
        #endif

        #if os(macOS)
        if searchMode != .usb {
            for dev in coreDeviceNetworkDevices() {
                guard searchMode.allows(dev.key.connectionType) else { continue }
                keys.insert(dev.key)
            }
        }
        #endif

        return Array(keys)
    }

    fileprivate struct ConnectionKey: Hashable, Equatable, Comparable {
        let udid: String
        let connectionType: ConnectionType

        private static func precedence(for connectionType: ConnectionType) -> Int {
            switch connectionType {
            case .network: return 0
            case .usb: return 1
            }
        }

        static func < (lhs: ConnectionManager.ConnectionKey, rhs: ConnectionManager.ConnectionKey) -> Bool {
            lhs.udid < rhs.udid ||
                (lhs.udid == rhs.udid
                    && precedence(for: lhs.connectionType) < precedence(for: rhs.connectionType))
        }
    }

    fileprivate struct ConnectionValue: Sendable {
        let device: Device?
        let deviceName: String
        let lookupMode: LookupMode

        init(device: Device?, deviceName: String, lookupMode: LookupMode) {
            self.device = device
            self.deviceName = deviceName
            self.lookupMode = lookupMode
        }

        init(key: ConnectionKey) throws {
            let deviceConnectionType: ConnectionType
            switch key.connectionType {
            case .network:
                deviceConnectionType = .network
            case .usb:
                deviceConnectionType = .usb
            }
            if let device = try? Device(udid: key.udid, lookupMode: .only(deviceConnectionType)) {
                let deviceName: String
                if let client = try? LockdownClient(
                    device: device,
                    label: LockdownClient.installerLabel,
                    performHandshake: false
                ), let resolvedName = try? client.deviceName() {
                    deviceName = resolvedName
                } else {
                    deviceName = key.udid
                }

                self.device = device
                self.deviceName = deviceName
                self.lookupMode = .only(deviceConnectionType)
                return
            }

            #if !os(macOS)
            if key.connectionType == .network,
               let hint = ConnectionManager.wirelessLockdownHintsByUDID(includeLive: false)[key.udid],
               hint.supportsWirelessConnection {
                self.device = nil
                self.deviceName = key.udid
                self.lookupMode = .only(.network)
                return
            }
            #endif

            #if os(macOS)
            if key.connectionType == .network,
               let fallback = Self.coreDeviceNetworkDevicesByUDID()[key.udid] {
                self.device = nil
                self.deviceName = fallback
                self.lookupMode = .only(.network)
                return
            }
            #endif

            throw LockdownClient.Error.invalidArg
        }

        #if os(macOS)
        private static func coreDeviceNetworkDevicesByUDID() -> [String: String] {
            Dictionary(uniqueKeysWithValues: ConnectionManager.coreDeviceNetworkDevices().map { ($0.key.udid, $0.value.deviceName) })
        }
        #endif
    }

    private var clientsDict: [ConnectionKey: ConnectionValue] {
        didSet {
            clientsDidChange()
        }
    }

    private var subscription: Task<Void, Never>?
    private let continuation: AsyncStream<[ClientDevice]>.Continuation

    let searchMode: ClientDevice.SearchMode
    let networkViaUSBLockdown: Bool
    let clients: AsyncStream<[ClientDevice]>

    private func clientsDidChange() {
        continuation.yield(clientsDict.sorted { $0.0 < $1.0 }.map(ClientDevice.init))
    }

    init(
        searchMode: ClientDevice.SearchMode = .all,
        networkViaUSBLockdown: Bool = false
    ) async throws {
        self.searchMode = searchMode
        self.networkViaUSBLockdown = networkViaUSBLockdown
        self.clientsDict = Dictionary(Self.mergedDeviceInfos(
            for: searchMode,
            networkViaUSBLockdown: networkViaUSBLockdown
        ).compactMap { key -> (ConnectionKey, ConnectionValue)? in
            guard let value = try? ConnectionValue(key: key) else { return nil }
            return (key, value)
        }) { _, b in b }

        let events = try USBMux.subscribe()

        (clients, continuation) = AsyncStream.makeStream()

        clientsDidChange()

        subscription = Task { [events] in
            for await event in events {
                handleEvent(event)
            }
        }
    }

    private func handleEvent(_ event: USBMux.Event) {
        let connectionType = event.device.connectionType
        guard searchMode.allows(connectionType) else { return }
        let udid = event.device.udid
        let key = ConnectionKey(udid: udid, connectionType: connectionType)
        switch event.kind {
        case .removed:
            clientsDict[key] = nil
        case .paired:
            return
        case .added:
            clientsDict[key] = try? ConnectionValue(key: key)
        }
    }

}

#if os(macOS)
extension ConnectionManager {
    fileprivate static func coreDeviceNetworkDevices() -> [(key: ConnectionKey, value: ConnectionValue)] {
        struct DevicectlList: Decodable {
            struct ResultNode: Decodable {
                let devices: [DeviceNode]
            }

            struct DeviceNode: Decodable {
                struct ConnectionProperties: Decodable {
                    let transportType: String?
                }

                struct DeviceProperties: Decodable {
                    let name: String?
                }

                struct HardwareProperties: Decodable {
                    let udid: String?
                }

                let connectionProperties: ConnectionProperties?
                let deviceProperties: DeviceProperties?
                let hardwareProperties: HardwareProperties?
            }

            let result: ResultNode
        }

        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun") else {
            return []
        }

        do {
            let jsonURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("xtool-coredevice-list-\(UUID().uuidString).json")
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
                return []
            }

            let data = try Data(contentsOf: jsonURL)
            let decoded = try JSONDecoder().decode(DevicectlList.self, from: data)
            return decoded.result.devices.compactMap { device -> (key: ConnectionKey, value: ConnectionValue)? in
                guard device.connectionProperties?.transportType == "localNetwork",
                      let udid = device.hardwareProperties?.udid else {
                    return nil
                }

                let key = ConnectionKey(udid: udid, connectionType: .network)
                let value = ConnectionValue(device: nil as Device?, deviceName: device.deviceProperties?.name ?? udid, lookupMode: .only(.network))
                return (key, value)
            }
        } catch {
            return []
        }
    }
}
#endif
