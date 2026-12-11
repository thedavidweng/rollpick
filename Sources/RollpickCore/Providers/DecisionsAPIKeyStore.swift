import Foundation
import Security

public enum DecisionsAPIKeySource: Equatable, Sendable {
    case explicit
    case environment(name: String)
    case keychain
    case none
}

public struct ResolvedDecisionsAPIKey: Equatable, Sendable {
    public let key: String?
    public let source: DecisionsAPIKeySource

    public init(key: String?, source: DecisionsAPIKeySource) {
        self.key = key
        self.source = source
    }
}

public enum DecisionsAPIKeyStore {
    public static func resolveKey(
        provider: DecisionsProvider = .google,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychainLookup: ((DecisionsProvider) -> String?)? = nil
    ) -> ResolvedDecisionsAPIKey {
        for environmentKey in provider.environmentKeys {
            if let key = DecisionsProviderSettings.normalized(environment[environmentKey]) {
                return ResolvedDecisionsAPIKey(key: key, source: .environment(name: environmentKey))
            }
        }
        let lookup = keychainLookup ?? { Self.keychainKey(provider: $0) }
        if let key = DecisionsProviderSettings.normalized(lookup(provider)) {
            return ResolvedDecisionsAPIKey(key: key, source: .keychain)
        }
        return ResolvedDecisionsAPIKey(key: nil, source: .none)
    }

    public static func hasEnvironmentKey(
        provider: DecisionsProvider = .google,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        provider.environmentKeys.contains { hasEnvironmentKey(named: $0, environment: environment) }
    }

    public static func hasKeychainKey(provider: DecisionsProvider = .google) -> Bool {
        keychainKey(provider: provider) != nil
    }

    public static func saveToKeychain(_ key: String, provider: DecisionsProvider = .google) throws {
        guard let value = DecisionsProviderSettings.normalized(key), let data = value.data(using: .utf8) else {
            throw DecisionsAPIKeyStoreError.emptyKey
        }
        let query = baseQuery(provider: provider)
        let attributes: [CFString: Any] = [kSecValueData: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess {
            return
        }
        if status != errSecItemNotFound {
            throw DecisionsAPIKeyStoreError.keychain(status)
        }
        var insertion = baseQuery(provider: provider)
        insertion[kSecValueData] = data
        let addStatus = SecItemAdd(insertion as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw DecisionsAPIKeyStoreError.keychain(addStatus)
        }
    }

    public static func deleteKeychainKey(provider: DecisionsProvider = .google) throws {
        let status = SecItemDelete(baseQuery(provider: provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DecisionsAPIKeyStoreError.keychain(status)
        }
    }

    public static func hasEnvironmentKey(
        named name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        DecisionsProviderSettings.normalized(environment[name]) != nil
    }

    public static func keychainKey(provider: DecisionsProvider) -> String? {
        var query = baseQuery(provider: provider)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data,
            let key = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return DecisionsProviderSettings.normalized(key)
    }

    private static func baseQuery(provider: DecisionsProvider) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: provider.keychainService,
            kSecAttrAccount: provider.keychainAccount,
        ]
    }
}

public enum DecisionsAPIKeyStoreError: Error, Equatable {
    case emptyKey
    case keychain(OSStatus)
}
