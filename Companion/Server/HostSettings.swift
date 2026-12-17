import Foundation
import Observation
import Security

/// What the person has chosen in Reach Companion.
@MainActor
@Observable
final class HostSettings {
    var startSharingOnOpen: Bool { didSet { save(startSharingOnOpen, "startSharingOnOpen") } }
    var keepAwake: Bool { didSet { save(keepAwake, "keepAwake") } }
    var allowInput: Bool { didSet { save(allowInput, "allowInput") } }
    var keepVirtualDisplay: Bool { didSet { save(keepVirtualDisplay, "keepVirtualDisplay") } }
    var darkenOthers: Bool { didSet { save(darkenOthers, "darkenOthers") } }
    var muteSpeakers: Bool { didSet { save(muteSpeakers, "muteSpeakers") } }
    var switchInput: Bool { didSet { save(switchInput, "switchInput") } }
    var hasPaired: Bool { didSet { save(hasPaired, "hasPaired") } }

    /// Names this Mac to phones that have paired with it. Not secret.
    let id: String

    init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["startSharingOnOpen": true, "keepAwake": true, "allowInput": true,
                                     "darkenOthers": true, "muteSpeakers": true, "switchInput": true])
        startSharingOnOpen = defaults.bool(forKey: "startSharingOnOpen")
        keepAwake = defaults.bool(forKey: "keepAwake")
        allowInput = defaults.bool(forKey: "allowInput")
        keepVirtualDisplay = defaults.bool(forKey: "keepVirtualDisplay")
        darkenOthers = defaults.bool(forKey: "darkenOthers")
        muteSpeakers = defaults.bool(forKey: "muteSpeakers")
        switchInput = defaults.bool(forKey: "switchInput")
        hasPaired = defaults.bool(forKey: "hasPaired")
        if let saved = defaults.string(forKey: "id") {
            id = saved
        } else {
            id = UUID().uuidString
            defaults.set(id, forKey: "id")
        }
    }

    private func save(_ value: Bool, _ key: String) { UserDefaults.standard.set(value, forKey: key) }
}

/// The pairing key, in the Mac's own keychain.
enum HostKey {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "com.chrishefferman.reach.companion",
        kSecAttrAccount: "pairing-key",
    ]

    static func load() -> Data {
        var query = query
        query[kSecReturnData] = true
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let key = result as? Data, key.count == 32 {
            return key
        }
        return reset()
    }

    /// Every phone paired so far has to scan a new code after this.
    @discardableResult
    static func reset() -> Data {
        let key = PairingKey.make()
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData] = key
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
        return key
    }
}
