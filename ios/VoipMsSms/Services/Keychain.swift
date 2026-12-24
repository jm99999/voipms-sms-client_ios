import Foundation
import Security
import VoipMsCore

nonisolated struct KeychainError: LocalizedError {
    var status: OSStatus
    var errorDescription: String? {
        "Couldn't use the keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "code \(status)")"
    }
}

/// Keeps the VoIP.ms sign-in on this device only. It isn't synced or included in backups to other devices.
nonisolated enum Keychain {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "voip.ms API",
    ]

    /// Returns nil if nobody is signed in. Throws if the keychain can't be read right now, which happens
    /// when iOS starts the app in the background before the device was first unlocked.
    static func load() throws -> Credentials? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([
            kSecReturnAttributes: true, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]) { $1 } as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let item = item as? [CFString: Any],
              let email = item[kSecAttrAccount] as? String, let data = item[kSecValueData] as? Data else {
            throw KeychainError(status: status)
        }
        return Credentials(email: email, password: String(decoding: data, as: UTF8.self))
    }

    static func save(_ credentials: Credentials?) throws {
        let deleted = SecItemDelete(query as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw KeychainError(status: deleted) }
        guard let credentials else { return }
        let status = SecItemAdd(query.merging([
            kSecAttrAccount: credentials.email,
            kSecValueData: Data(credentials.password.utf8),
            // Background checks also run while the iPad is locked.
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
