import Foundation
import Security

/// Everything secret lives here: your Apple ID, the pairing and signing keys.
/// Readable after the first unlock so refreshes work while the phone is locked,
/// and never copied to backups or other devices.
final class Keychain: SecureStore, @unchecked Sendable {
    static let shared = Keychain()
    /// The old name, kept so updates keep your sign-in and pairing.
    private let service = "Evergreen"

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    func read(key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func write(key: String, value: String) -> Bool {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var q = query(key)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func remove(key: String) -> Bool {
        SecItemDelete(query(key) as CFDictionary) == errSecSuccess
    }
}
