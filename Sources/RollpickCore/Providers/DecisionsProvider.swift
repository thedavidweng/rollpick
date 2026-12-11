import Foundation

public enum DecisionsProvider: String, CaseIterable, Codable, Sendable {
    case google
    case openRouter = "openrouter"
    case systemOne = "systemone"

    public var title: String {
        switch self {
        case .google:
            "Google AI Studio"
        case .openRouter:
            "OpenRouter"
        case .systemOne:
            "Custom Endpoint"
        }
    }

    public var wireFormat: DecisionsWireFormat {
        switch self {
        case .google:
            .googleNative
        case .openRouter, .systemOne:
            .systemOne
        }
    }

    public var authMode: DecisionsAuthMode {
        switch self {
        case .google:
            .googleAPIKeyHeader
        case .openRouter, .systemOne:
            .bearerToken
        }
    }

    public var defaultEndpointURL: URL {
        switch self {
        case .google:
            URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!
        case .openRouter, .systemOne:
            URL(string: "https://openrouter.ai/api/alpha/decisions")!
        }
    }

    public var environmentKeys: [String] {
        switch self {
        case .google:
            ["GEMINI_API_KEY", "GEMINI_DECISION_API_KEY"]
        case .openRouter:
            ["OPENROUTER_API_KEY"]
        case .systemOne:
            ["ROLLPICK_API_KEY", "OPENROUTER_API_KEY"]
        }
    }

    public var keychainAccount: String {
        switch self {
        case .google:
            "GEMINI_API_KEY"
        case .openRouter:
            "OPENROUTER_API_KEY"
        case .systemOne:
            "ROLLPICK_API_KEY"
        }
    }

    public var keychainService: String {
        switch self {
        case .google:
            "ai.rollpick.gemini"
        case .openRouter, .systemOne:
            "ai.rollpick.decisions"
        }
    }

    public var cacheAPIVersion: String {
        switch wireFormat {
        case .googleNative:
            "v1beta"
        case .systemOne:
            "v1beta:\(wireFormat.rawValue)"
        }
    }

    public func defaultModelOverride(rubricModel: String) -> String? {
        switch self {
        case .google, .systemOne:
            nil
        case .openRouter:
            rubricModel == "gemini-decision-1" ? "google/gemini-decision-1" : nil
        }
    }

    /// The provider a pasted key belongs to, when its format is recognizable.
    public init?(keyFormat: APIKeyFormat) {
        switch keyFormat {
        case .googleAIStudio: self = .google
        case .openRouter: self = .openRouter
        case .unknown: return nil
        }
    }

    public func allowsEmptyKey(endpointURL: URL) -> Bool {
        guard self == .systemOne, let host = endpointURL.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost"
    }
}

public struct DecisionsProviderSettings: @unchecked Sendable {
    public static let appDefaultsSuite = "dev.thedavidweng.rollpick"

    private static let providerKey = "decisions.provider"
    private static let endpointKeyPrefix = "decisions.endpoint."
    private static let modelKeyPrefix = "decisions.model."

    public let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The app's settings domain. Inside the app bundle (including its embedded CLI) that is `.standard`;
    /// UserDefaults refuses a suite named after the running bundle, so only standalone binaries open the suite.
    public static func app(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> DecisionsProviderSettings {
        guard bundleIdentifier != appDefaultsSuite, let suite = UserDefaults(suiteName: appDefaultsSuite) else {
            return DecisionsProviderSettings(defaults: .standard)
        }
        return DecisionsProviderSettings(defaults: suite)
    }

    public var provider: DecisionsProvider {
        get {
            guard let rawValue = defaults.string(forKey: Self.providerKey),
                let provider = DecisionsProvider(rawValue: rawValue)
            else {
                return .google
            }
            return provider
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.providerKey)
        }
    }

    public func endpointString(provider: DecisionsProvider) -> String? {
        Self.normalized(defaults.string(forKey: Self.endpointKeyPrefix + provider.rawValue))
    }

    public func setEndpointString(_ value: String?, provider: DecisionsProvider) {
        setNormalized(value, forKey: Self.endpointKeyPrefix + provider.rawValue)
    }

    public func modelOverride(provider: DecisionsProvider) -> String? {
        Self.normalized(defaults.string(forKey: Self.modelKeyPrefix + provider.rawValue))
    }

    public func setModelOverride(_ value: String?, provider: DecisionsProvider) {
        setNormalized(value, forKey: Self.modelKeyPrefix + provider.rawValue)
    }

    public func endpointURL(provider: DecisionsProvider) throws -> URL {
        guard let rawValue = endpointString(provider: provider) else {
            return provider.defaultEndpointURL
        }
        guard let url = Self.validatedEndpointURL(rawValue) else {
            throw DecisionsProviderError.invalidEndpoint(rawValue)
        }
        return url
    }

    public func effectiveModelOverride(provider: DecisionsProvider, rubricModel: String) -> String? {
        modelOverride(provider: provider) ?? provider.defaultModelOverride(rubricModel: rubricModel)
    }

    public static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public static func validatedEndpointURL(_ rawValue: String) -> URL? {
        guard let url = URL(string: rawValue),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            url.host != nil
        else {
            return nil
        }
        return url
    }

    private func setNormalized(_ value: String?, forKey key: String) {
        if let value = Self.normalized(value) {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

public enum DecisionsProviderError: Error, Equatable, LocalizedError {
    case invalidEndpoint(String)
    case missingAPIKey(provider: DecisionsProvider)

    public var errorDescription: String? {
        switch self {
        case let .invalidEndpoint(value):
            "Endpoint must be an absolute http or https URL; got \(value)"
        case let .missingAPIKey(provider):
            "An API key is required for \(provider.title)."
        }
    }
}
