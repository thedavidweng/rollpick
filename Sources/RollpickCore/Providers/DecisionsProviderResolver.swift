import Foundation

public struct DecisionsProviderConfiguration: Equatable, Sendable {
    public let provider: DecisionsProvider
    public let endpointURL: URL
    public let modelOverride: String?
    public let key: String
    public let keySource: DecisionsAPIKeySource

    public init(
        provider: DecisionsProvider,
        endpointURL: URL,
        modelOverride: String?,
        key: String,
        keySource: DecisionsAPIKeySource
    ) {
        self.provider = provider
        self.endpointURL = endpointURL
        self.modelOverride = modelOverride
        self.key = key
        self.keySource = keySource
    }
}

public enum DecisionsProviderResolver {
    public static func resolve(
        provider: DecisionsProvider,
        settings: DecisionsProviderSettings,
        rubricModel: String,
        endpointOverride: String? = nil,
        modelOverride: String? = nil,
        keyOverride: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychainLookup: ((DecisionsProvider) -> String?)? = nil
    ) throws -> DecisionsProviderConfiguration {
        let endpointRawValue = endpointOverride ?? settings.endpointString(provider: provider)
        let endpointURL: URL
        if let endpointRawValue {
            guard let validatedURL = DecisionsProviderSettings.validatedEndpointURL(endpointRawValue) else {
                throw DecisionsProviderError.invalidEndpoint(endpointRawValue)
            }
            endpointURL = validatedURL
        } else {
            endpointURL = provider.defaultEndpointURL
        }

        let effectiveModelOverride = DecisionsProviderSettings.normalized(modelOverride)
            ?? settings.effectiveModelOverride(provider: provider, rubricModel: rubricModel)

        func configuration(key: String, keySource: DecisionsAPIKeySource) -> DecisionsProviderConfiguration {
            DecisionsProviderConfiguration(
                provider: provider,
                endpointURL: endpointURL,
                modelOverride: effectiveModelOverride,
                key: key,
                keySource: keySource
            )
        }

        if let key = DecisionsProviderSettings.normalized(keyOverride) {
            return configuration(key: key, keySource: .explicit)
        }
        let resolvedKey = DecisionsAPIKeyStore.resolveKey(
            provider: provider,
            environment: environment,
            keychainLookup: keychainLookup
        )
        if let key = resolvedKey.key {
            return configuration(key: key, keySource: resolvedKey.source)
        }
        if provider.allowsEmptyKey(endpointURL: endpointURL) {
            return configuration(key: "", keySource: .none)
        }
        throw DecisionsProviderError.missingAPIKey(provider: provider)
    }
}
