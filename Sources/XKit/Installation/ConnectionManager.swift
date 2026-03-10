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

    public static func rawDiscoveryDebug(
        mode: SearchMode = .all,
        networkViaUSBLockdown: Bool = false
    ) -> String {
        var lines: [String] = []
        var sawNetworkEntry = false

        lines.append("Search mode: \(mode)")

        do {
            let usbmuxDevices = try USBMux.allDevices()
            lines.append("USBMux.allDevices: \(usbmuxDevices.count)")
            for dev in usbmuxDevices where mode.allows(dev.connectionType) {
                if dev.connectionType == .network {
                    sawNetworkEntry = true
                }
                lines.append("  - udid=\(dev.udid) type=\(dev.connectionType) source=usbmux")
            }
        } catch {
            lines.append("USBMux.allDevices error: \(error)")
        }

        do {
            let ideviceDevices = try Device.devices()
            lines.append("Device.devices: \(ideviceDevices.count)")
            for dev in ideviceDevices where mode.allows(dev.connectionType) {
                if dev.connectionType == .network {
                    sawNetworkEntry = true
                }
                lines.append("  - udid=\(dev.udid) type=\(dev.connectionType) source=idevice")
            }
        } catch {
            lines.append("Device.devices error: \(error)")
        }

        #if os(macOS)
        let coreDeviceDevices = ConnectionManager.coreDeviceNetworkDevices()
        lines.append("CoreDevice localNetwork devices: \(coreDeviceDevices.count)")
        for dev in coreDeviceDevices where mode.allows(dev.key.connectionType) {
            sawNetworkEntry = true
            lines.append("  - udid=\(dev.key.udid) type=\(dev.key.connectionType) source=coredevice name=\(dev.value.deviceName)")
        }
        #endif

        if mode != .usb {
            let snapshots = ConnectionManager.wirelessLockdownSnapshots()
            lines.append("Wireless lockdown snapshots over USB: \(snapshots.count)")
            for snapshot in snapshots {
                lines.append("  - udid=\(snapshot.udid) wifi=\(snapshot.wifiStatus) service=\(snapshot.serviceSummary)")
                if let hostHint = snapshot.bonjourHostHint {
                    lines.append("    bonjourHostHint=\(hostHint)")
                }
                if let networkAddress = snapshot.networkAddress {
                    lines.append("    address=\(networkAddress)")
                }
                if let model = snapshot.model {
                    lines.append("    model=\(model)")
                }
                if let error = snapshot.error {
                    lines.append("    error=\(error)")
                }
            }

            if !sawNetworkEntry && snapshots.contains(where: { $0.payload?.supportsWifi == true || $0.payload?.enableWifiConnections == true }) {
                lines.append("Hint: wireless_lockdown reports Wi-Fi capability, but no network devices were surfaced by usbmuxd/libimobiledevice.")
            }

            let mdnsSnapshots = ConnectionManager.mdnsSnapshots()
            lines.append("mDNS service snapshots: \(mdnsSnapshots.count)")
            for snapshot in mdnsSnapshots {
                lines.append("  - service=\(snapshot.serviceType) line=\(snapshot.line)")
            }
            if mdnsSnapshots.isEmpty {
                lines.append("Hint: mDNS browse did not return _apple-mobdev2/_remotepairing entries in this runtime context.")
            }

            if networkViaUSBLockdown {
                let hints = ConnectionManager.wirelessLockdownHintsByUDID(includeLive: true)
                lines.append("wireless-lockdown cache candidates: \(hints.count)")
                for hint in hints.values.sorted(by: { $0.udid < $1.udid }) where hint.supportsWirelessConnection {
                    sawNetworkEntry = true
                    let model = hint.model ?? "unknown"
                    lines.append("  - udid=\(hint.udid) type=network source=wireless-lockdown-cache model=\(model)")
                }
            }
        }

        return lines.joined(separator: "\n")
    }
}

private actor ConnectionManager {
    fileprivate struct WirelessLockdownHint: Codable, Sendable {
        let udid: String
        let supportsWirelessConnection: Bool
        let model: String?
        let serviceSummary: String?
        let bonjourHostHint: String?
        let capturedAt: Date
    }

    fileprivate struct WirelessLockdownPayload: Decodable, Sendable {
        let enableWifiConnections: Bool?
        let supportsWifi: Bool?
        let bonjourFullServiceName: String?
        let escapedFullServiceName: String?
        let wirelessBuddyID: String?
        let wifiAddress: String?
        let macAddress: String?
        let model: String?

        enum CodingKeys: String, CodingKey {
            case enableWifiConnections = "EnableWifiConnections"
            case supportsWifi = "SupportsWifi"
            case bonjourFullServiceName = "BonjourFullServiceName"
            case escapedFullServiceName = "EscapedFullServiceName"
            case wirelessBuddyID = "WirelessBuddyID"
            case wifiAddress = "WiFiAddress"
            case macAddress = "MACAddress"
            case model = "Model"
        }
    }

    fileprivate struct WirelessLockdownSnapshot: Sendable {
        let udid: String
        let payload: WirelessLockdownPayload?
        let error: String?

        var supportsWirelessConnection: Bool {
            payload?.supportsWifi == true || payload?.enableWifiConnections == true
        }

        var wifiStatus: String {
            guard let payload else { return "unknown" }

            switch (payload.supportsWifi, payload.enableWifiConnections) {
            case (true?, true?):
                return "supported+enabled"
            case (true?, false?):
                return "supported+disabled"
            case (false?, _):
                return "unsupported"
            case (_, true?):
                return "enabled"
            case (_, false?):
                return "disabled"
            default:
                return "unknown"
            }
        }

        var serviceSummary: String {
            payload?.bonjourFullServiceName ?? payload?.escapedFullServiceName ?? payload?.wirelessBuddyID ?? "unavailable"
        }

        var networkAddress: String? {
            payload?.wifiAddress ?? payload?.macAddress
        }

        var model: String? {
            payload?.model
        }

        var bonjourHostHint: String? {
            guard let service = payload?.bonjourFullServiceName ?? payload?.escapedFullServiceName else {
                return nil
            }

            guard let atIndex = service.firstIndex(of: "@") else {
                return nil
            }

            let tail = service[service.index(after: atIndex)...]
            let host = tail.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true).first
            guard let host, !host.isEmpty else {
                return nil
            }

            return String(host)
        }
    }

    fileprivate struct MDNSSnapshot: Sendable {
        let line: String
        let serviceType: String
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
                return WirelessLockdownSnapshot(udid: udid, payload: payload, error: nil)
            } catch {
                return WirelessLockdownSnapshot(udid: udid, payload: nil, error: String(describing: error))
            }
        }

        persistWirelessLockdownHints(from: snapshots)
        return snapshots
    }

    fileprivate static func wirelessLockdownSnapshotsByUDID() -> [String: WirelessLockdownSnapshot] {
        Dictionary(uniqueKeysWithValues: wirelessLockdownSnapshots().map { ($0.udid, $0) })
    }

    fileprivate static func wirelessLockdownHintsByUDID(includeLive: Bool) -> [String: WirelessLockdownHint] {
        var hints = loadWirelessLockdownHints()
        if includeLive {
            let live = wirelessLockdownSnapshots().map { snapshot in
                WirelessLockdownHint(
                    udid: snapshot.udid,
                    supportsWirelessConnection: snapshot.supportsWirelessConnection,
                    model: snapshot.model,
                    serviceSummary: snapshot.serviceSummary,
                    bonjourHostHint: snapshot.bonjourHostHint,
                    capturedAt: Date()
                )
            }
            for hint in live {
                hints[hint.udid] = hint
            }
        }
        return hints
    }

    private static func persistWirelessLockdownHints(from snapshots: [WirelessLockdownSnapshot]) {
        var hints = loadWirelessLockdownHints()
        let now = Date()

        for snapshot in snapshots {
            hints[snapshot.udid] = WirelessLockdownHint(
                udid: snapshot.udid,
                supportsWirelessConnection: snapshot.supportsWirelessConnection,
                model: snapshot.model,
                serviceSummary: snapshot.serviceSummary,
                bonjourHostHint: snapshot.bonjourHostHint,
                capturedAt: now
            )
        }

        guard let url = wirelessLockdownCacheURL() else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(hints)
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

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: WirelessLockdownHint].self, from: data)) ?? [:]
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

    fileprivate static func mdnsSnapshots(timeout: TimeInterval = 4) -> [MDNSSnapshot] {
        guard let mdnsScanPath = executablePath(named: "mdns-scan") else {
            return []
        }

        let timeoutSeconds = max(1, Int(timeout.rounded(.up)))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-lc", "timeout \(timeoutSeconds) \(shellQuote(mdnsScanPath))"]

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        do {
            try process.run()
        } catch {
            return []
        }
        process.waitUntilExit()

        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }

        var seen = Set<String>()
        var snapshots: [MDNSSnapshot] = []
        for line in lines {
            guard !line.isEmpty,
                  !line.hasPrefix("Browsing") else {
                continue
            }

            let normalized: String
            if line.hasPrefix("+") {
                normalized = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            } else {
                normalized = line
            }

            guard seen.insert(normalized).inserted else { continue }

            if normalized.contains("._apple-mobdev2._tcp.local") {
                snapshots.append(MDNSSnapshot(line: normalized, serviceType: "_apple-mobdev2._tcp.local"))
                continue
            }

            if normalized.contains("._remotepairing._tcp.local") {
                snapshots.append(MDNSSnapshot(line: normalized, serviceType: "_remotepairing._tcp.local"))
            }
        }

        return snapshots.sorted { $0.line < $1.line }
    }

    private static func executablePath(named name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let searchPaths = path
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }

        for directory in searchPaths {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }

        return nil
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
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
                if !keys.contains(networkKey) {
                    keys.insert(networkKey)
                }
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
                let fallbackName = hint.model ?? key.udid
                self.device = nil
                self.deviceName = fallbackName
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
