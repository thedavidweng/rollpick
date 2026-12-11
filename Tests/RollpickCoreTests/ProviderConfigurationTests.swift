import Foundation
import Testing

@testable import RollpickCore

struct ProviderConfigurationTests {
    @Test func settingsRoundTripUsesProviderScopedKeysAndTrimsValues() throws {
        let (settings, suiteName) = makeIsolatedSettings()
        defer { removeSettingsSuite(named: suiteName) }

        #expect(settings.provider == .google)
        settings.provider = .openRouter
        settings.setEndpointString("  https://endpoint.example/v1/decisions  ", provider: .openRouter)
        settings.setModelOverride("  google/gemini-decision-1  ", provider: .openRouter)

        #expect(settings.provider == .openRouter)
        #expect(settings.endpointString(provider: .openRouter) == "https://endpoint.example/v1/decisions")
        #expect(settings.modelOverride(provider: .openRouter) == "google/gemini-decision-1")
        let endpointURL = try settings.endpointURL(provider: .openRouter)
        #expect(endpointURL.absoluteString == "https://endpoint.example/v1/decisions")
        #expect(settings.effectiveModelOverride(provider: .openRouter, rubricModel: "gemini-decision-1") == "google/gemini-decision-1")

        settings.setEndpointString(" ", provider: .openRouter)
        settings.setModelOverride("", provider: .openRouter)
        #expect(settings.endpointString(provider: .openRouter) == nil)
        #expect(settings.modelOverride(provider: .openRouter) == nil)
    }

    @Test func resolverPrefersExplicitEnvironmentThenKeychainKeys() throws {
        let (settings, suiteName) = makeIsolatedSettings()
        defer { removeSettingsSuite(named: suiteName) }
        let keychainLookup: (DecisionsProvider) -> String? = { _ in "keychain-key" }
        let environment = [
            "GEMINI_API_KEY": "environment-key",
            "GEMINI_DECISION_API_KEY": "secondary-environment-key",
        ]

        let explicit = try DecisionsProviderResolver.resolve(
            provider: .google,
            settings: settings,
            rubricModel: "gemini-decision-1",
            keyOverride: "  explicit-key  ",
            environment: environment,
            keychainLookup: keychainLookup
        )
        #expect(explicit.key == "explicit-key")
        #expect(explicit.keySource == .explicit)

        let fromEnvironment = try DecisionsProviderResolver.resolve(
            provider: .google,
            settings: settings,
            rubricModel: "gemini-decision-1",
            environment: environment,
            keychainLookup: keychainLookup
        )
        #expect(fromEnvironment.key == "environment-key")
        #expect(fromEnvironment.keySource == .environment(name: "GEMINI_API_KEY"))

        let fromSecondaryEnvironment = try DecisionsProviderResolver.resolve(
            provider: .google,
            settings: settings,
            rubricModel: "gemini-decision-1",
            environment: ["GEMINI_DECISION_API_KEY": "secondary-environment-key"],
            keychainLookup: keychainLookup
        )
        #expect(fromSecondaryEnvironment.key == "secondary-environment-key")
        #expect(fromSecondaryEnvironment.keySource == .environment(name: "GEMINI_DECISION_API_KEY"))

        let fromKeychain = try DecisionsProviderResolver.resolve(
            provider: .google,
            settings: settings,
            rubricModel: "gemini-decision-1",
            environment: [:],
            keychainLookup: keychainLookup
        )
        #expect(fromKeychain.key == "keychain-key")
        #expect(fromKeychain.keySource == .keychain)
    }

    @Test func resolverUsesExplicitSettingsAndProviderDefaultsForEndpointAndModel() throws {
        let (settings, suiteName) = makeIsolatedSettings()
        defer { removeSettingsSuite(named: suiteName) }
        settings.setEndpointString("https://settings.example/decisions", provider: .openRouter)
        settings.setModelOverride("settings/model", provider: .openRouter)

        let fromSettings = try DecisionsProviderResolver.resolve(
            provider: .openRouter,
            settings: settings,
            rubricModel: "gemini-decision-1",
            keyOverride: "key",
            environment: [:],
            keychainLookup: { _ in nil }
        )
        #expect(fromSettings.endpointURL.absoluteString == "https://settings.example/decisions")
        #expect(fromSettings.modelOverride == "settings/model")

        let explicit = try DecisionsProviderResolver.resolve(
            provider: .openRouter,
            settings: settings,
            rubricModel: "gemini-decision-1",
            endpointOverride: "https://explicit.example/decisions",
            modelOverride: "explicit/model",
            keyOverride: "key",
            environment: [:],
            keychainLookup: { _ in nil }
        )
        #expect(explicit.endpointURL.absoluteString == "https://explicit.example/decisions")
        #expect(explicit.modelOverride == "explicit/model")

        settings.setEndpointString(nil, provider: .openRouter)
        settings.setModelOverride(nil, provider: .openRouter)
        let providerDefault = try DecisionsProviderResolver.resolve(
            provider: .openRouter,
            settings: settings,
            rubricModel: "gemini-decision-1",
            keyOverride: "key",
            environment: [:],
            keychainLookup: { _ in nil }
        )
        #expect(providerDefault.endpointURL == DecisionsProvider.openRouter.defaultEndpointURL)
        #expect(providerDefault.modelOverride == "google/gemini-decision-1")
    }

    @Test func localhostSystemOneMayResolveWithoutKeyButRemoteSystemOneMayNot() throws {
        let (settings, suiteName) = makeIsolatedSettings()
        defer { removeSettingsSuite(named: suiteName) }

        let local = try DecisionsProviderResolver.resolve(
            provider: .systemOne,
            settings: settings,
            rubricModel: "gemini-decision-1",
            endpointOverride: "http://localhost:8080/v1/decisions",
            environment: [:],
            keychainLookup: { _ in nil }
        )
        #expect(local.key == "")
        #expect(local.keySource == .none)

        do {
            _ = try DecisionsProviderResolver.resolve(
                provider: .systemOne,
                settings: settings,
                rubricModel: "gemini-decision-1",
                endpointOverride: "https://decisions.example/v1/decisions",
                environment: [:],
                keychainLookup: { _ in nil }
            )
            Issue.record("remote systemone endpoint without a key must throw")
        } catch let error as DecisionsProviderError {
            #expect(error == .missingAPIKey(provider: .systemOne))
        }
    }

    @Test func appSettingsUseStandardDefaultsInsideTheAppBundle() {
        let bundled = DecisionsProviderSettings.app(bundleIdentifier: DecisionsProviderSettings.appDefaultsSuite)
        #expect(bundled.defaults === UserDefaults.standard)
        let standalone = DecisionsProviderSettings.app(bundleIdentifier: nil)
        #expect(standalone.defaults !== UserDefaults.standard)
    }

    @Test func invalidEndpointThrowsTypedError() throws {
        let (settings, suiteName) = makeIsolatedSettings()
        defer { removeSettingsSuite(named: suiteName) }
        settings.setEndpointString("not a url", provider: .google)

        do {
            _ = try DecisionsProviderResolver.resolve(
                provider: .google,
                settings: settings,
                rubricModel: "gemini-decision-1",
                keyOverride: "key",
                environment: [:],
                keychainLookup: { _ in nil }
            )
            Issue.record("invalid endpoint must throw")
        } catch let error as DecisionsProviderError {
            #expect(error == .invalidEndpoint("not a url"))
        }
    }
}

private func makeIsolatedSettings() -> (DecisionsProviderSettings, suiteName: String) {
    let suiteName = "dev.rollpick.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    return (DecisionsProviderSettings(defaults: defaults), suiteName)
}

private func removeSettingsSuite(named suiteName: String) {
    UserDefaults.standard.removePersistentDomain(forName: suiteName)
}
