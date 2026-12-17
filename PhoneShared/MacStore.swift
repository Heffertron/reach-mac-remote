import Foundation
import Security

/// A Mac this phone has paired with.
struct PairedMac: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var model: String
    var key: Data
    var port: UInt16
    var hosts: [String]
    var tailscaleHosts: [String]
    /// The Mac's address on its own network, for people whose VPN leads there.
    var vpnHost: String?
    var hardwareAddresses: [String]
    var isPortable = false

    init(_ code: PairingCode) {
        id = code.id
        name = code.name
        model = code.model
        key = code.key
        port = code.port
        hosts = code.hosts
        tailscaleHosts = code.tailscale
        hardwareAddresses = code.hardwareAddresses
    }

    /// Addresses change. Every time the phone connects it learns the current ones, Tailscale's included.
    mutating func update(from info: HostInfo) {
        name = info.name
        model = info.model
        port = info.port
        isPortable = info.isPortable
        if !info.lanHosts.isEmpty { hosts = info.lanHosts }
        if !info.tailscaleHosts.isEmpty { tailscaleHosts = info.tailscaleHosts }
        if !info.hardwareAddresses.isEmpty { hardwareAddresses = info.hardwareAddresses }
    }

    var symbol: String { isPortable || model.contains("Book") ? "laptopcomputer" : "desktopcomputer" }
    var routes: String {
        var names = ["Same Wi-Fi"]
        if !tailscaleHosts.isEmpty { names.append("Tailscale") }
        if vpnHost != nil { names.append("Your VPN") }
        return names.formatted(.list(type: .and, width: .narrow))
    }
}

/// What a Mac was doing when Reach last heard from it, for widgets.
struct MacSnapshot: Codable, Sendable {
    var status: HostStatus
    var date: Date
    var reachable: Bool
    var asleep: Bool
}

/// Small values the app, its widgets and the share sheet all need. They sit in a shared keychain group on
/// this device, are never synced, and can't be restored onto another one.
enum SharedStore {
    /// The app's own keychain group, which its widgets and share sheet can't read. From Config/Signing.xcconfig.
    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "ReachKeychainGroup") as? String ?? "reach"
    static let group = appGroup + ".shared"

    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "reach.shared", kSecAttrAccount: name, kSecAttrAccessGroup: group]
    }

    static func data(_ name: String) -> Data? {
        var query = query(name)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    @discardableResult
    static func set(_ data: Data?, for name: String) -> Bool {
        guard let data else { return SecItemDelete(query(name) as CFDictionary) == errSecSuccess }
        if SecItemUpdate(query(name) as CFDictionary, [kSecValueData: data] as CFDictionary) == errSecSuccess { return true }
        var item = query(name)
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func string(_ name: String) -> String? { data(name).map { String(decoding: $0, as: UTF8.self) } }
    static func set(_ text: String?, for name: String) { set(text.map { Data($0.utf8) }, for: name) }
}

/// Paired Macs and what was last heard from them.
enum MacStore {
    static func load() -> [PairedMac] {
        SharedStore.data("macs").flatMap { try? JSONDecoder().decode([PairedMac].self, from: $0) } ?? []
    }

    @discardableResult
    static func save(_ macs: [PairedMac]) -> Bool {
        (try? JSONEncoder().encode(macs)).map { SharedStore.set($0, for: "macs") } ?? false
    }

    static var selectedID: String? {
        get { SharedStore.string("selectedMac") }
        set { SharedStore.set(newValue, for: "selectedMac") }
    }

    static var selected: PairedMac? {
        let macs = load()
        let id = selectedID
        return macs.first { $0.id == id } ?? macs.first
    }

    static func snapshot(of id: String) -> MacSnapshot? {
        SharedStore.data("snapshot.\(id)").flatMap { try? JSONDecoder().decode(MacSnapshot.self, from: $0) }
    }

    static func record(_ snapshot: MacSnapshot, for id: String) {
        SharedStore.set(try? JSONEncoder().encode(snapshot), for: "snapshot.\(id)")
    }
}
