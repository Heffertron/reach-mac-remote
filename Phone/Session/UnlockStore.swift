import LocalAuthentication
import Security

/// The Mac's login password, if the person chose to save it.
///
/// The keychain itself demands Face ID or Touch ID before giving it up, so no code path can read it
/// without one. Only the app itself can ask, not its widgets or share sheet. It stays on this device, and is erased if someone changes the enrolled face or fingers.
enum UnlockStore {
    enum Problem: Error { case missing, cancelled, unavailable }

    private static func query(_ id: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "reach.unlock", kSecAttrAccount: id,
         kSecAttrAccessGroup: SharedStore.appGroup]
    }

    static func save(_ password: String, for id: String) -> Bool {
        remove(for: id)
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .biometryCurrentSet, nil) else { return false }
        var item = query(id)
        item[kSecValueData] = Data(password.utf8)
        item[kSecAttrAccessControl] = access
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func remove(for id: String) { SecItemDelete(query(id) as CFDictionary) }

    static func has(_ id: String) -> Bool {
        var query = query(id)
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext] = context
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    static func password(for id: String, name: String) async throws -> String {
        guard has(id) else { throw Problem.missing }
        let context = LAContext()
        context.localizedReason = "Unlock \(name)"
        var query = query(id)
        query[kSecReturnData] = true
        query[kSecUseAuthenticationContext] = context
        nonisolated(unsafe) let request = query
        return try await Task.detached {
            var result: CFTypeRef?
            switch SecItemCopyMatching(request as CFDictionary, &result) {
            case errSecSuccess:
                guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else { throw Problem.missing }
                return password
            case errSecItemNotFound: throw Problem.missing
            default: throw Problem.cancelled
            }
        }.value
    }

    static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch context.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        default: "your passcode"
        }
    }

    static var biometrySymbol: String { biometryName == "Touch ID" ? "touchid" : "faceid" }
}
