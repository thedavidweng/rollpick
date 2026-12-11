import Foundation
import Security
import RollpickCore

enum AppDecisionsProvider: String, CaseIterable, Sendable {
    case google
    case openRouter = "openrouter"
    case systemOne = "systemone"

    var title: String {
        switch self {
        case .google:
            "Google AI Studio"
        case .openRouter:
            "OpenRouter"
        case .systemOne:
            "Custom Endpoint"
        }
    }

    var wireFormat: DecisionsWireFormat {
        switch self {
        case .google:
            .googleNative
        case .openRouter, .systemOne:
            .systemOne
        }
    }

    var authMode: DecisionsAuthMode {
        switch self {
        case .google:
            .googleAPIKeyHeader
        case .openRouter, .systemOne:
            .bearerToken
        }
    }

    var defaultEndpointURL: URL {
        switch self {
        case .google:
            URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!
        case .openRouter, .systemOne:
            URL(string: "https://openrouter.ai/api/alpha/decisions")!
        }
    }

    var environmentKeys: [String] {
        switch self {
        case .google:
            ["GEMINI_API_KEY", "GEMINI_DECISION_API_KEY"]
        case .openRouter:
            ["OPENROUTER_API_KEY"]
        case .systemOne:
            ["ROLLPICK_API_KEY", "OPENROUTER_API_KEY"]
        }
    }

    var keychainAccount: String {
        switch self {
        case .google:
            "GEMINI_API_KEY"
        case .openRouter:
            "OPENROUTER_API_KEY"
        case .systemOne:
            "ROLLPICK_API_KEY"
        }
    }

    var keychainService: String {
        switch self {
        case .google:
            "ai.rollpick.gemini"
        case .openRouter, .systemOne:
            "ai.rollpick.decisions"
        }
    }

    func defaultModelOverride(rubricModel: String) -> String? {
        switch self {
        case .google, .systemOne:
            nil
        case .openRouter:
            rubricModel == "gemini-decision-1" ? "google/gemini-decision-1" : nil
        }
    }
}

enum APISettingsStore {
    private static let providerKey = "decisions.provider"
    private static let endpointKeyPrefix = "decisions.endpoint."
    private static let modelKeyPrefix = "decisions.model."

    static var provider: AppDecisionsProvider {
        get {
            guard let rawValue = UserDefaults.standard.string(forKey: providerKey),
                let provider = AppDecisionsProvider(rawValue: rawValue)
            else {
                return .google
            }
            return provider
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: providerKey)
        }
    }

    static func endpointString(provider: AppDecisionsProvider) -> String? {
        normalized(UserDefaults.standard.string(forKey: endpointKeyPrefix + provider.rawValue))
    }

    static func setEndpointString(_ value: String?, provider: AppDecisionsProvider) {
        setNormalized(value, forKey: endpointKeyPrefix + provider.rawValue)
    }

    static func modelOverride(provider: AppDecisionsProvider) -> String? {
        normalized(UserDefaults.standard.string(forKey: modelKeyPrefix + provider.rawValue))
    }

    static func setModelOverride(_ value: String?, provider: AppDecisionsProvider) {
        setNormalized(value, forKey: modelKeyPrefix + provider.rawValue)
    }

    static func endpointURL(provider: AppDecisionsProvider) throws -> URL {
        guard let rawValue = endpointString(provider: provider) else {
            return provider.defaultEndpointURL
        }
        guard let url = URL(string: rawValue),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            url.host != nil
        else {
            throw APISettingsStoreError.invalidEndpoint(rawValue)
        }
        return url
    }

    static func effectiveModelOverride(provider: AppDecisionsProvider, rubricModel: String) -> String? {
        modelOverride(provider: provider) ?? provider.defaultModelOverride(rubricModel: rubricModel)
    }

    static func cacheAPIVersion(provider: AppDecisionsProvider) -> String {
        switch provider.wireFormat {
        case .googleNative:
            "v1beta"
        case .systemOne:
            "v1beta:\(provider.wireFormat.rawValue)"
        }
    }

    static func allowsEmptyKey(provider: AppDecisionsProvider, endpointURL: URL) -> Bool {
        guard provider == .systemOne, let host = endpointURL.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost"
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func setNormalized(_ value: String?, forKey key: String) {
        if let value = normalized(value) {
            UserDefaults.standard.set(value, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

enum APISettingsStoreError: Error, LocalizedError {
    case invalidEndpoint(String)

    var errorDescription: String? {
        switch self {
        case let .invalidEndpoint(value):
            "Endpoint must be an absolute http or https URL; got \(value)"
        }
    }
}

enum APIKeyStore {
    static func resolvedKey(
        provider: AppDecisionsProvider = .google,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        for environmentKey in provider.environmentKeys {
            if let environmentKeyValue = normalized(environment[environmentKey]) {
                return environmentKeyValue
            }
        }
        return keychainKey(provider: provider)
    }

    static func hasEnvironmentKey(
        provider: AppDecisionsProvider = .google,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        provider.environmentKeys.contains { hasEnvironmentKey(named: $0, environment: environment) }
    }

    static func hasKeychainKey(provider: AppDecisionsProvider = .google) -> Bool {
        keychainKey(provider: provider) != nil
    }

    static func saveToKeychain(_ key: String, provider: AppDecisionsProvider = .google) throws {
        guard let value = normalized(key), let data = value.data(using: .utf8) else {
            throw APIKeyStoreError.emptyKey
        }
        let query = baseQuery(provider: provider)
        let attributes: [CFString: Any] = [kSecValueData: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess {
            return
        }
        if status != errSecItemNotFound {
            throw APIKeyStoreError.keychain(status)
        }
        var insertion = baseQuery(provider: provider)
        insertion[kSecValueData] = data
        let addStatus = SecItemAdd(insertion as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw APIKeyStoreError.keychain(addStatus)
        }
    }

    static func deleteKeychainKey(provider: AppDecisionsProvider = .google) throws {
        let status = SecItemDelete(baseQuery(provider: provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw APIKeyStoreError.keychain(status)
        }
    }

    static func hasEnvironmentKey(
        named name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        normalized(environment[name]) != nil
    }

    static func keychainKey(provider: AppDecisionsProvider) -> String? {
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
        return normalized(key)
    }

    private static func baseQuery(provider: AppDecisionsProvider) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: provider.keychainService,
            kSecAttrAccount: provider.keychainAccount,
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
