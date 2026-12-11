import ArgumentParser
import Foundation
import Testing

import RollpickCore
@testable import RollpickCLIKit

private let testOpenRouterKey = "sk-or-v1-" + String(repeating: "0", count: 64)
private let testGoogleKey = "AIza" + String(repeating: "A", count: 35)

struct ProviderCommandParsingTests {
    @Test func providerCommandsParseTheirOptions() throws {
        let status = try parseCommand(ProviderStatusCommand.self, ["provider", "status", "--provider", "openrouter", "--json"])
        #expect(status.provider == "openrouter")
        #expect(status.json)

        let use = try parseCommand(ProviderUseCommand.self, ["provider", "use", "systemone", "--json"])
        #expect(use.provider == "systemone")
        #expect(use.json)

        let endpoint = try parseCommand(
            ProviderEndpointCommand.self,
            ["provider", "endpoint", "https://endpoint.example/decisions", "--provider", "systemone", "--json"]
        )
        #expect(endpoint.url == "https://endpoint.example/decisions")
        #expect(endpoint.provider == "systemone")
        #expect(endpoint.json)

        let clearEndpoint = try parseCommand(ProviderEndpointCommand.self, ["provider", "endpoint", "--clear"])
        #expect(clearEndpoint.clear)
        #expect(clearEndpoint.url == nil)

        let model = try parseCommand(ProviderModelCommand.self, ["provider", "model", "test/model", "--provider", "google"])
        #expect(model.model == "test/model")
        #expect(model.provider == "google")

        let keySet = try parseCommand(ProviderKeySetCommand.self, ["provider", "key", "set", "--provider", "google", "--no-check", "--json"])
        #expect(keySet.provider == "google")
        #expect(keySet.noCheck)
        #expect(keySet.json)

        let keyCheck = try parseCommand(ProviderKeyCheckCommand.self, ["provider", "key", "check", "--provider", "openrouter", "--json"])
        #expect(keyCheck.provider == "openrouter")
        #expect(keyCheck.json)

        let keyDelete = try parseCommand(ProviderKeyDeleteCommand.self, ["provider", "key", "delete", "--provider", "systemone", "--json"])
        #expect(keyDelete.provider == "systemone")
        #expect(keyDelete.json)
    }

    @Test func endpointAndModelRequireExactlyOneMutation() {
        assertUsageError(["provider", "endpoint"])
        assertUsageError(["provider", "endpoint", "https://endpoint.example", "--clear"])
        assertUsageError(["provider", "model"])
        assertUsageError(["provider", "model", "test/model", "--clear"])
    }

    private func parseCommand<T: ParsableCommand>(_ type: T.Type, _ arguments: [String]) throws -> T {
        let parsed = try RollpickCommand.parseAsRoot(arguments)
        return try #require(parsed as? T)
    }

    private func assertUsageError(_ arguments: [String]) {
        do {
            _ = try RollpickCommand.parseAsRoot(arguments)
            Issue.record("expected \(arguments.joined(separator: " ")) to fail validation")
        } catch {
            #expect(RollpickCommand.rollpickExitCode(for: error) == .usage)
        }
    }
}

struct ProviderCommandLogicTests {
    @Test func scanResolutionUsesSavedProviderAndHonorsFlagPrecedence() throws {
        let fixture = makeProviderFixture()
        defer { fixture.removeSuite() }
        fixture.settings.provider = .openRouter
        fixture.settings.setEndpointString("https://settings.example/decisions", provider: .openRouter)
        fixture.settings.setModelOverride("settings/model", provider: .openRouter)
        fixture.keychain.save(testOpenRouterKey, provider: .openRouter)

        let savedCommand = try #require(try RollpickCommand.parseAsRoot(["scan", "photos"]) as? ScanCommand)
        let saved = try ProviderCLI.scanConfiguration(
            for: savedCommand,
            rubricModel: "gemini-decision-1",
            dependencies: fixture.dependencies(environment: [:])
        )
        #expect(saved.provider == .openRouter)
        #expect(saved.endpointURL.absoluteString == "https://settings.example/decisions")
        #expect(saved.modelOverride == "settings/model")
        #expect(saved.key == testOpenRouterKey)
        #expect(saved.keySource == .keychain)

        let flaggedCommand = try #require(
            try RollpickCommand.parseAsRoot([
                "scan", "photos",
                "--provider", "openrouter",
                "--endpoint", "https://flag.example/decisions",
                "--model", "flag/model",
                "--api-key", "flag-key",
            ]) as? ScanCommand
        )
        let flagged = try ProviderCLI.scanConfiguration(
            for: flaggedCommand,
            rubricModel: "gemini-decision-1",
            dependencies: fixture.dependencies(environment: ["OPENROUTER_API_KEY": "environment-key"])
        )
        #expect(flagged.endpointURL.absoluteString == "https://flag.example/decisions")
        #expect(flagged.modelOverride == "flag/model")
        #expect(flagged.key == "flag-key")
        #expect(flagged.keySource == .explicit)
    }

    @Test func scanResolutionUsesEnvironmentBeforeKeychainAndMapsProviderErrors() throws {
        let fixture = makeProviderFixture()
        defer { fixture.removeSuite() }
        fixture.keychain.save(testGoogleKey, provider: .google)
        let command = try #require(try RollpickCommand.parseAsRoot(["scan", "photos"]) as? ScanCommand)

        let environmentKey = try ProviderCLI.scanConfiguration(
            for: command,
            rubricModel: "gemini-decision-1",
            dependencies: fixture.dependencies(environment: ["GEMINI_DECISION_API_KEY": "environment-key"])
        )
        #expect(environmentKey.key == "environment-key")
        #expect(environmentKey.keySource == .environment(name: "GEMINI_DECISION_API_KEY"))

        do {
            _ = try ProviderCLI.scanConfiguration(
                for: command,
                rubricModel: "gemini-decision-1",
                dependencies: fixture.dependencies(environment: [:], keychainLookup: { _ in nil })
            )
            Issue.record("missing google key must throw")
        } catch let error as CLIError {
            guard case .missingAPIKey = error else {
                Issue.record("expected missingAPIKey, got \(error)")
                return
            }
        }

        let badEndpointCommand = try #require(
            try RollpickCommand.parseAsRoot(["scan", "photos", "--endpoint", "not a url", "--api-key", "key"]) as? ScanCommand
        )
        do {
            _ = try ProviderCLI.scanConfiguration(
                for: badEndpointCommand,
                rubricModel: "gemini-decision-1",
                dependencies: fixture.dependencies(environment: [:])
            )
            Issue.record("invalid endpoint must throw")
        } catch let error as CLIError {
            guard case let .usage(message) = error else {
                Issue.record("expected usage, got \(error)")
                return
            }
            #expect(message.contains("--endpoint"))
            #expect(message.contains("not a url"))
        }
    }

    @Test func statusReportsSavedConfigurationAndMissingKeyWithoutThrowing() throws {
        let fixture = makeProviderFixture()
        defer { fixture.removeSuite() }
        fixture.settings.provider = .openRouter
        let command = try #require(try RollpickCommand.parseAsRoot(["provider", "status"]) as? ProviderStatusCommand)

        let missing = try ProviderCLI.statusOutput(command, dependencies: fixture.dependencies(environment: [:]))
        #expect(missing.provider == "openrouter")
        #expect(missing.endpoint == DecisionsProvider.openRouter.defaultEndpointURL.absoluteString)
        #expect(missing.endpointIsDefault)
        #expect(missing.modelOverride == "google/gemini-decision-1")
        #expect(missing.keySource == "none")
        #expect(missing.maskedKey == nil)

        fixture.keychain.save(testOpenRouterKey, provider: .openRouter)
        let withKey = try ProviderCLI.statusOutput(command, dependencies: fixture.dependencies(environment: [:]))
        #expect(withKey.keySource == "keychain")
        #expect(withKey.maskedKey == "••••0000")
    }

    @Test func useEndpointAndModelMutateThrowawaySettings() throws {
        let fixture = makeProviderFixture()
        defer { fixture.removeSuite() }

        let use = try #require(try RollpickCommand.parseAsRoot(["provider", "use", "openrouter"]) as? ProviderUseCommand)
        let useOutput = try ProviderCLI.useOutput(use, dependencies: fixture.dependencies())
        #expect(useOutput == ProviderUseOutput(provider: "openrouter", changed: true))
        #expect(fixture.settings.provider == .openRouter)

        let endpoint = try #require(
            try RollpickCommand.parseAsRoot(["provider", "endpoint", " https://endpoint.example/decisions "]) as? ProviderEndpointCommand
        )
        let endpointOutput = try ProviderCLI.endpointOutput(endpoint, dependencies: fixture.dependencies())
        #expect(endpointOutput.endpoint == "https://endpoint.example/decisions")
        #expect(endpointOutput.changed)
        #expect(fixture.settings.endpointString(provider: .openRouter) == "https://endpoint.example/decisions")

        let clearEndpoint = try #require(try RollpickCommand.parseAsRoot(["provider", "endpoint", "--clear"]) as? ProviderEndpointCommand)
        #expect(try ProviderCLI.endpointOutput(clearEndpoint, dependencies: fixture.dependencies()).cleared)
        #expect(fixture.settings.endpointString(provider: .openRouter) == nil)

        let model = try #require(try RollpickCommand.parseAsRoot(["provider", "model", " test/model "]) as? ProviderModelCommand)
        let modelOutput = try ProviderCLI.modelOutput(model, dependencies: fixture.dependencies())
        #expect(modelOutput.modelOverride == "test/model")
        #expect(fixture.settings.modelOverride(provider: .openRouter) == "test/model")

        let clearModel = try #require(try RollpickCommand.parseAsRoot(["provider", "model", "--clear"]) as? ProviderModelCommand)
        #expect(try ProviderCLI.modelOutput(clearModel, dependencies: fixture.dependencies()).cleared)
        #expect(fixture.settings.modelOverride(provider: .openRouter) == nil)
    }

    @Test func invalidEndpointMutationIsAUsageError() throws {
        let fixture = makeProviderFixture()
        defer { fixture.removeSuite() }
        let command = try #require(try RollpickCommand.parseAsRoot(["provider", "endpoint", "not a url"]) as? ProviderEndpointCommand)

        do {
            _ = try ProviderCLI.endpointOutput(command, dependencies: fixture.dependencies())
            Issue.record("invalid endpoint must throw")
        } catch let error as CLIError {
            guard case let .usage(message) = error else {
                Issue.record("expected usage, got \(error)")
                return
            }
            #expect(message.contains("not a url"))
        }
    }

    @Test func keySetDetectsOpenRouterVerifiesAndSavesOnlyOnSuccess() async throws {
        let fixture = makeProviderFixture()
        defer { fixture.removeSuite() }
        let transport = StubHTTPTransport(statusCode: 200, body: #"{"data":{"limit_remaining":4.2}}"#)
        let command = try #require(try RollpickCommand.parseAsRoot(["provider", "key", "set"]) as? ProviderKeySetCommand)

        let output = try await ProviderCLI.keySetOutput(
            command,
            input: "export OPENROUTER_API_KEY=\"\(testOpenRouterKey)\"",
            dependencies: fixture.dependencies(transport: transport)
        )

        #expect(output.provider == "openrouter")
        #expect(output.saved)
        #expect(output.verified)
        #expect(output.maskedKey == "••••0000")
        #expect(output.detail == "$4.20 credit left")
        #expect(fixture.keychain.lookup(.openRouter) == testOpenRouterKey)
    }

    @Test func keySetRejectsInvalidKeysWithoutSavingAndUnknownFormatNeedsProvider() async throws {
        let fixture = makeProviderFixture()
        defer { fixture.removeSuite() }
        let invalidTransport = StubHTTPTransport(statusCode: 401, body: "{\"error\":{\"message\":\"Invalid API key \(testOpenRouterKey).\"}}")
        let detected = try #require(try RollpickCommand.parseAsRoot(["provider", "key", "set"]) as? ProviderKeySetCommand)

        do {
            _ = try await ProviderCLI.keySetOutput(
                detected,
                input: testOpenRouterKey,
                dependencies: fixture.dependencies(transport: invalidTransport)
            )
            Issue.record("invalid key must throw")
        } catch let error as CLIError {
            guard case let .invalidAPIKey(message) = error else {
                Issue.record("expected invalidAPIKey, got \(error)")
                return
            }
            #expect(!message.contains(testOpenRouterKey))
        }
        #expect(fixture.keychain.lookup(.openRouter) == nil)

        do {
            _ = try await ProviderCLI.keySetOutput(
                detected,
                input: "custom-secret",
                dependencies: fixture.dependencies(transport: invalidTransport)
            )
            Issue.record("unknown key format without --provider must throw")
        } catch let error as CLIError {
            guard case let .usage(message) = error else {
                Issue.record("expected usage, got \(error)")
                return
            }
            #expect(message.contains("--provider"))
        }

        let explicit = try #require(
            try RollpickCommand.parseAsRoot(["provider", "key", "set", "--provider", "systemone", "--no-check"]) as? ProviderKeySetCommand
        )
        let output = try await ProviderCLI.keySetOutput(
            explicit,
            input: "custom-secret",
            dependencies: fixture.dependencies(transport: invalidTransport)
        )
        #expect(output.provider == "systemone")
        #expect(output.verified == false)
        #expect(fixture.keychain.lookup(.systemOne) == "custom-secret")
    }

    @Test func keyCheckReportsEnvironmentSourceAndConnectionDetail() async throws {
        let fixture = makeProviderFixture()
        defer { fixture.removeSuite() }
        let transport = StubHTTPTransport(statusCode: 200, body: #"{"data":{"limit_remaining":4.2}}"#)
        let command = try #require(try RollpickCommand.parseAsRoot(["provider", "key", "check", "--provider", "openrouter"]) as? ProviderKeyCheckCommand)

        let output = try await ProviderCLI.keyCheckOutput(
            command,
            dependencies: fixture.dependencies(
                environment: ["OPENROUTER_API_KEY": testOpenRouterKey],
                transport: transport
            )
        )

        #expect(output.status == "connected")
        #expect(output.keySource == "environment:OPENROUTER_API_KEY")
        #expect(output.maskedKey == "••••0000")
        #expect(output.detail == "$4.20 credit left")
    }

    @Test func keyDeleteReportsWhetherAKeyExisted() throws {
        let fixture = makeProviderFixture()
        defer { fixture.removeSuite() }
        fixture.keychain.save(testGoogleKey, provider: .google)
        let command = try #require(try RollpickCommand.parseAsRoot(["provider", "key", "delete", "--provider", "google"]) as? ProviderKeyDeleteCommand)

        #expect(try ProviderCLI.keyDeleteOutput(command, dependencies: fixture.dependencies()).deleted)
        #expect(fixture.keychain.lookup(.google) == nil)
        #expect(try ProviderCLI.keyDeleteOutput(command, dependencies: fixture.dependencies()).deleted == false)
    }
}

private final class FakeKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [DecisionsProvider: String] = [:]

    func lookup(_ provider: DecisionsProvider) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return keys[provider]
    }

    func save(_ key: String, provider: DecisionsProvider) {
        lock.lock()
        keys[provider] = key
        lock.unlock()
    }

    func delete(_ provider: DecisionsProvider) {
        lock.lock()
        keys[provider] = nil
        lock.unlock()
    }
}

private struct ProviderFixture {
    let settings: DecisionsProviderSettings
    let suiteName: String
    let keychain: FakeKeychain

    func dependencies(
        environment: [String: String] = [:],
        transport: any HTTPTransport = StubHTTPTransport(statusCode: 200, body: "{}"),
        keychainLookup: (@Sendable (DecisionsProvider) -> String?)? = nil
    ) -> ProviderCommandDependencies {
        ProviderCommandDependencies(
            settings: settings,
            environment: environment,
            keychainLookup: keychainLookup ?? { [keychain] in keychain.lookup($0) },
            saveKeychain: { [keychain] in keychain.save($0, provider: $1) },
            deleteKeychain: { [keychain] in keychain.delete($0) },
            transport: transport
        )
    }

    func removeSuite() {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }
}

private func makeProviderFixture() -> ProviderFixture {
    let suiteName = "dev.rollpick.cli-tests.\(UUID().uuidString)"
    return ProviderFixture(
        settings: DecisionsProviderSettings(defaults: UserDefaults(suiteName: suiteName)!),
        suiteName: suiteName,
        keychain: FakeKeychain()
    )
}

private actor StubHTTPTransport: HTTPTransport {
    private let statusCode: Int
    private let body: String

    init(statusCode: Int, body: String) {
        self.statusCode = statusCode
        self.body = body
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        return (Data(body.utf8), response)
    }
}
