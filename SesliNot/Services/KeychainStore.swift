import Foundation
import Security

/// API anahtarını Keychain'de saklar (UserDefaults'a veya dosyaya düz metin yazılmaz).
enum KeychainStore {
    private static let service = "SesliNot"
    private static let homeServerAccount = "homeServerAPIKey"

    static var homeServerAPIKey: String? { read(account: homeServerAccount) }

    static func saveHomeServerAPIKey(_ key: String) throws {
        try save(key, account: homeServerAccount)
    }

    static func deleteHomeServerAPIKey() {
        delete(account: homeServerAccount)
    }

    // MARK: - Genel

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Keychain hatası (\(status))" }
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func read(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty
        else { return nil }
        return value
    }

    static func save(_ value: String, account: String) throws {
        delete(account: account)
        var query = baseQuery(account: account)
        query[kSecValueData as String] = Data(value.utf8)
        // Telefon açıldıktan sonra kilitliyken de okunabilir: arabada Siri için gerekli.
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func delete(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }
}
