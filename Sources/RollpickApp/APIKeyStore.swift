import Foundation
import Security

enum APIKeyStore {
    private static let service = "ai.rollpick.gemini"
    private static let account = "GEMINI_API_KEY"

    static func resolvedKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let environmentKey = normalized(environment["GEMINI_API_KEY"]) {
            return environmentKey
        }
        return keychainKey()
    }

    static func hasEnvironmentKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        normalized(environment["GEMINI_API_KEY"]) != nil
    }

    static func hasKeychainKey() -> Bool {
        keychainKey() != nil
    }

    static func saveToKeychain(_ key: String) throws {
        guard let value = normalized(key), let data = value.data(using: .utf8) else {
            throw APIKeyStoreError.emptyKey
        }
        let query = baseQuery()
        let attributes: [CFString: Any] = [kSecValueData: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess {
            return
        }
        if status != errSecItemNotFound {
            throw APIKeyStoreError.keychain(status)
        }
        var insertion = baseQuery()
        insertion[kSecValueData] = data
        let addStatus = SecItemAdd(insertion as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw APIKeyStoreError.keychain(addStatus)
        }
    }

    static func deleteKeychainKey() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw APIKeyStoreError.keychain(status)
        }
    }

    private static func keychainKey() -> String? {
        var query = baseQuery()
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data,
            let key = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return normalized(key)
    }

    private static func baseQuery() -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

enum APIKeyStoreError: Error, Equatable {
    case emptyKey
    case keychain(OSStatus)
}
