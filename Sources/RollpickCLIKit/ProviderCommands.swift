import ArgumentParser
import Darwin
import Foundation
import RollpickCore

struct ProviderCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "provider",
        abstract: "Inspect and manage the shared Decisions provider configuration",
        discussion: """
            Inspect and manage the same provider, endpoint, model, and Keychain credentials used by the macOS app and rollpick scan.

            Examples:
              rollpick provider status --json
              rollpick provider use openrouter
              rollpick provider key check --provider google
            """,
        subcommands: [
            ProviderStatusCommand.self,
            ProviderUseCommand.self,
            ProviderEndpointCommand.self,
            ProviderModelCommand.self,
            ProviderKeyCommand.self,
        ]
    )

    mutating func run() throws {
        throw CLIError.usage("provider expects an action: status, use, endpoint, model, or key")
    }
}

struct ProviderStatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show the effective provider, endpoint, model, and key source",
        discussion: """
            Shows the effective shared provider configuration without contacting the network. Keys are never printed; only the masked form is shown. A missing key is reported as keySource none.

            Examples:
              rollpick provider status
              rollpick provider status --provider openrouter --json
            """
    )

    @Option(name: .customLong("provider"), help: ArgumentHelp("google, openrouter, or systemone (default: saved provider)", valueName: "name"), completion: .list(["google", "openrouter", "systemone"]))
    var provider: String?

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable provider status")
    var json = false

    mutating func run() throws {
        try ProviderCLI.status(self)
    }
}

struct ProviderUseCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "use",
        abstract: "Save the default Decisions provider",
        discussion: """
            Saves the provider used by the macOS app and by rollpick scan when --provider is omitted.

            Examples:
              rollpick provider use google
              rollpick provider use openrouter --json
            """
    )

    @Argument(help: ArgumentHelp("Provider to save as the default", valueName: "google|openrouter|systemone"), completion: .list(["google", "openrouter", "systemone"]))
    var provider: String

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable change summary")
    var json = false

    mutating func run() throws {
        try ProviderCLI.use(self)
    }
}

struct ProviderEndpointCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "endpoint",
        abstract: "Save or clear a provider endpoint override",
        discussion: """
            Saves an absolute http or https endpoint override for one provider, or clears it with --clear. The override is shared by the macOS app and rollpick scan.

            Examples:
              rollpick provider endpoint https://endpoint.example/decisions --provider systemone
              rollpick provider endpoint --clear --provider systemone
            """
    )

    @Argument(help: ArgumentHelp("Absolute endpoint URL", valueName: "url"))
    var url: String?

    @Flag(name: .customLong("clear"), help: "Clear the saved endpoint override")
    var clear = false

    @Option(name: .customLong("provider"), help: ArgumentHelp("google, openrouter, or systemone (default: saved provider)", valueName: "name"), completion: .list(["google", "openrouter", "systemone"]))
    var provider: String?

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable change summary")
    var json = false

    mutating func validate() throws {
        if clear, url != nil {
            throw ValidationError("pass either <url> or --clear, not both")
        }
        if !clear, url == nil {
            throw ValidationError("provider endpoint expects <url> or --clear")
        }
    }

    mutating func run() throws {
        try ProviderCLI.endpoint(self)
    }
}

struct ProviderModelCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "model",
        abstract: "Save or clear a provider model override",
        discussion: """
            Saves a model override for one provider, or clears it with --clear. The override is shared by the macOS app and rollpick scan.

            Examples:
              rollpick provider model google/gemini-decision-1 --provider openrouter
              rollpick provider model --clear --provider openrouter
            """
    )

    @Argument(help: ArgumentHelp("Provider-specific model identifier", valueName: "id"))
    var model: String?

    @Flag(name: .customLong("clear"), help: "Clear the saved model override")
    var clear = false

    @Option(name: .customLong("provider"), help: ArgumentHelp("google, openrouter, or systemone (default: saved provider)", valueName: "name"), completion: .list(["google", "openrouter", "systemone"]))
    var provider: String?

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable change summary")
    var json = false

    mutating func validate() throws {
        if clear, model != nil {
            throw ValidationError("pass either <id> or --clear, not both")
        }
        if !clear, model == nil {
            throw ValidationError("provider model expects <id> or --clear")
        }
    }

    mutating func run() throws {
        try ProviderCLI.model(self)
    }
}

struct ProviderKeyCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "key",
        abstract: "Set, check, or delete provider API keys in Keychain",
        discussion: """
            Manages provider API keys in the same Keychain entries used by the macOS app.

            Examples:
              printf %s "$KEY" | rollpick provider key set
              rollpick provider key check --provider openrouter
              rollpick provider key delete --provider systemone
            """,
        subcommands: [
            ProviderKeySetCommand.self,
            ProviderKeyCheckCommand.self,
            ProviderKeyDeleteCommand.self,
        ]
    )

    mutating func run() throws {
        throw CLIError.usage("provider key expects an action: set, check, or delete")
    }
}

struct ProviderKeySetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Read a provider API key from stdin, verify it, and save it in Keychain",
        discussion: """
            Reads the key from stdin only so it does not appear in shell history or process lists. Google AI Studio and OpenRouter key formats are detected automatically when --provider is omitted. Keys are checked before saving unless --no-check is passed; custom systemone keys cannot be checked.

            Examples:
              printf %s "$KEY" | rollpick provider key set
              printf %s "$KEY" | rollpick provider key set --provider systemone --no-check
            """
    )

    @Option(name: .customLong("provider"), help: ArgumentHelp("google, openrouter, or systemone (default: detected key format)", valueName: "name"), completion: .list(["google", "openrouter", "systemone"]))
    var provider: String?

    @Flag(name: .customLong("no-check"), help: "Save without verifying the key first")
    var noCheck = false

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable change summary")
    var json = false

    mutating func run() async throws {
        try await ProviderCLI.keySet(self)
    }
}

struct ProviderKeyCheckCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Check the currently resolved provider API key",
        discussion: """
            Resolves the key from the environment or Keychain and checks it when the provider supports a lightweight validation endpoint. The key itself is never printed.

            Examples:
              rollpick provider key check
              rollpick provider key check --provider google --json
            """
    )

    @Option(name: .customLong("provider"), help: ArgumentHelp("google, openrouter, or systemone (default: saved provider)", valueName: "name"), completion: .list(["google", "openrouter", "systemone"]))
    var provider: String?

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable check status")
    var json = false

    mutating func run() async throws {
        try await ProviderCLI.keyCheck(self)
    }
}

struct ProviderKeyDeleteCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a provider API key from Keychain",
        discussion: """
            Deletes only the selected provider's Keychain key. Environment variables are not modified.

            Example:
              rollpick provider key delete --provider openrouter
            """
    )

    @Option(name: .customLong("provider"), help: ArgumentHelp("google, openrouter, or systemone (default: saved provider)", valueName: "name"), completion: .list(["google", "openrouter", "systemone"]))
    var provider: String?

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable change summary")
    var json = false

    mutating func run() throws {
        try ProviderCLI.keyDelete(self)
    }
}

struct ProviderCommandDependencies {
    let settings: DecisionsProviderSettings
    let environment: [String: String]
    let keychainLookup: @Sendable (DecisionsProvider) -> String?
    let saveKeychain: @Sendable (String, DecisionsProvider) throws -> Void
    let deleteKeychain: @Sendable (DecisionsProvider) throws -> Void
    let transport: any HTTPTransport

    static func live() -> Self {
        ProviderCommandDependencies(
            settings: DecisionsProviderSettings(
                defaults: UserDefaults(suiteName: DecisionsProviderSettings.appDefaultsSuite)!
            ),
            environment: ProcessInfo.processInfo.environment,
            keychainLookup: { DecisionsAPIKeyStore.keychainKey(provider: $0) },
            saveKeychain: { try DecisionsAPIKeyStore.saveToKeychain($0, provider: $1) },
            deleteKeychain: { try DecisionsAPIKeyStore.deleteKeychainKey(provider: $0) },
            transport: URLSessionHTTPTransport(timeoutInterval: 10)
        )
    }
}

struct ProviderStatusOutput: Codable, Equatable {
    let provider: String
    let endpoint: String
    let endpointIsDefault: Bool
    let modelOverride: String?
    let keySource: String
    let maskedKey: String?
}

struct ProviderUseOutput: Codable, Equatable {
    let provider: String
    let changed: Bool
}

struct ProviderEndpointOutput: Codable, Equatable {
    let provider: String
    let endpoint: String?
    let cleared: Bool
    let changed: Bool
}

struct ProviderModelOutput: Codable, Equatable {
    let provider: String
    let modelOverride: String?
    let cleared: Bool
    let changed: Bool
}

struct ProviderKeySetOutput: Codable, Equatable {
    let provider: String
    let saved: Bool
    let verified: Bool
    let maskedKey: String
    let detail: String?
}

struct ProviderKeyCheckOutput: Codable, Equatable {
    let provider: String
    let keySource: String
    let maskedKey: String?
    let status: String
    let detail: String?
}

struct ProviderKeyDeleteOutput: Codable, Equatable {
    let provider: String
    let deleted: Bool
}

enum ProviderCLI {
    static func scanConfiguration(
        for command: ScanCommand,
        rubricModel: String,
        dependencies: ProviderCommandDependencies
    ) throws -> DecisionsProviderConfiguration {
        let provider = try provider(named: command.provider, settings: dependencies.settings)
        do {
            return try DecisionsProviderResolver.resolve(
                provider: provider,
                settings: dependencies.settings,
                rubricModel: rubricModel,
                endpointOverride: command.endpoint,
                modelOverride: command.model,
                keyOverride: command.apiKey,
                environment: dependencies.environment,
                keychainLookup: dependencies.keychainLookup
            )
        } catch let error as DecisionsProviderError {
            throw cliError(for: error, endpointOverride: command.endpoint)
        }
    }

    static func status(_ command: ProviderStatusCommand, dependencies: ProviderCommandDependencies = .live()) throws {
        let output = try statusOutput(command, dependencies: dependencies)
        try emit(
            output,
            json: command.json,
            human: """
                Provider: \(output.provider)
                Endpoint: \(output.endpoint) (\(output.endpointIsDefault ? "default" : "override"))
                Model override: \(output.modelOverride ?? "(none)")
                Key: \(output.keySource)\(output.maskedKey.map { " \($0)" } ?? "")
                """
        )
    }

    static func statusOutput(
        _ command: ProviderStatusCommand,
        dependencies: ProviderCommandDependencies
    ) throws -> ProviderStatusOutput {
        let provider = try provider(named: command.provider, settings: dependencies.settings)
        let rubricModel = try RubricResolver.load(path: nil).model
        let endpointURL = try endpointURL(provider: provider, settings: dependencies.settings)
        let settingsModelOverride = dependencies.settings.effectiveModelOverride(provider: provider, rubricModel: rubricModel)
        do {
            let configuration = try DecisionsProviderResolver.resolve(
                provider: provider,
                settings: dependencies.settings,
                rubricModel: rubricModel,
                environment: dependencies.environment,
                keychainLookup: dependencies.keychainLookup
            )
            return ProviderStatusOutput(
                provider: provider.rawValue,
                endpoint: configuration.endpointURL.absoluteString,
                endpointIsDefault: dependencies.settings.endpointString(provider: provider) == nil,
                modelOverride: configuration.modelOverride,
                keySource: keySourceName(configuration.keySource),
                maskedKey: maskedKey(configuration.key)
            )
        } catch let error as DecisionsProviderError {
            guard case .missingAPIKey = error else {
                throw cliError(for: error)
            }
            let resolvedKey = DecisionsAPIKeyStore.resolveKey(
                provider: provider,
                environment: dependencies.environment,
                keychainLookup: dependencies.keychainLookup
            )
            return ProviderStatusOutput(
                provider: provider.rawValue,
                endpoint: endpointURL.absoluteString,
                endpointIsDefault: dependencies.settings.endpointString(provider: provider) == nil,
                modelOverride: settingsModelOverride,
                keySource: keySourceName(resolvedKey.source),
                maskedKey: resolvedKey.key.flatMap(maskedKey)
            )
        }
    }

    static func use(_ command: ProviderUseCommand, dependencies: ProviderCommandDependencies = .live()) throws {
        let output = try useOutput(command, dependencies: dependencies)
        try emit(
            output,
            json: command.json,
            human: output.changed
                ? "Default provider changed to \(output.provider)"
                : "Default provider already is \(output.provider)"
        )
    }

    static func useOutput(
        _ command: ProviderUseCommand,
        dependencies: ProviderCommandDependencies
    ) throws -> ProviderUseOutput {
        let provider = try parseProvider(command.provider, label: "provider")
        let changed = dependencies.settings.provider != provider
        dependencies.settings.provider = provider
        return ProviderUseOutput(provider: provider.rawValue, changed: changed)
    }

    static func endpoint(_ command: ProviderEndpointCommand, dependencies: ProviderCommandDependencies = .live()) throws {
        let output = try endpointOutput(command, dependencies: dependencies)
        let human: String
        if output.cleared {
            human = output.changed
                ? "Cleared the endpoint override for \(output.provider)"
                : "No endpoint override was saved for \(output.provider)"
        } else {
            human = output.changed
                ? "Saved endpoint for \(output.provider): \(output.endpoint ?? "")"
                : "Endpoint for \(output.provider) already is \(output.endpoint ?? "")"
        }
        try emit(output, json: command.json, human: human)
    }

    static func endpointOutput(
        _ command: ProviderEndpointCommand,
        dependencies: ProviderCommandDependencies
    ) throws -> ProviderEndpointOutput {
        let provider = try provider(named: command.provider, settings: dependencies.settings)
        if command.clear {
            let changed = dependencies.settings.endpointString(provider: provider) != nil
            dependencies.settings.setEndpointString(nil, provider: provider)
            return ProviderEndpointOutput(provider: provider.rawValue, endpoint: nil, cleared: true, changed: changed)
        }
        guard let rawValue = command.url, let normalized = normalizedCLIValue(rawValue) else {
            throw CLIError.usage("provider endpoint expects <url> or --clear")
        }
        guard let url = validatedCLIEndpointURL(normalized) else {
            throw CLIError.usage("endpoint must be an absolute http or https URL; got \(normalized)")
        }
        let changed = dependencies.settings.endpointString(provider: provider) != normalized
        dependencies.settings.setEndpointString(normalized, provider: provider)
        return ProviderEndpointOutput(
            provider: provider.rawValue,
            endpoint: url.absoluteString,
            cleared: false,
            changed: changed
        )
    }

    static func model(_ command: ProviderModelCommand, dependencies: ProviderCommandDependencies = .live()) throws {
        let output = try modelOutput(command, dependencies: dependencies)
        let human: String
        if output.cleared {
            human = output.changed
                ? "Cleared the model override for \(output.provider)"
                : "No model override was saved for \(output.provider)"
        } else {
            human = output.changed
                ? "Saved model override for \(output.provider): \(output.modelOverride ?? "")"
                : "Model override for \(output.provider) already is \(output.modelOverride ?? "")"
        }
        try emit(output, json: command.json, human: human)
    }

    static func modelOutput(
        _ command: ProviderModelCommand,
        dependencies: ProviderCommandDependencies
    ) throws -> ProviderModelOutput {
        let provider = try provider(named: command.provider, settings: dependencies.settings)
        if command.clear {
            let changed = dependencies.settings.modelOverride(provider: provider) != nil
            dependencies.settings.setModelOverride(nil, provider: provider)
            return ProviderModelOutput(provider: provider.rawValue, modelOverride: nil, cleared: true, changed: changed)
        }
        guard let rawValue = command.model, let normalized = normalizedCLIValue(rawValue) else {
            throw CLIError.usage("provider model expects <id> or --clear")
        }
        let changed = dependencies.settings.modelOverride(provider: provider) != normalized
        dependencies.settings.setModelOverride(normalized, provider: provider)
        return ProviderModelOutput(
            provider: provider.rawValue,
            modelOverride: normalized,
            cleared: false,
            changed: changed
        )
    }

    static func keySet(_ command: ProviderKeySetCommand, dependencies: ProviderCommandDependencies = .live()) async throws {
        let input = try readStandardInput()
        let output = try await keySetOutput(command, input: input, dependencies: dependencies)
        var human = "Saved \(output.provider) key in Keychain \(output.maskedKey)"
        human += output.verified ? "; verified" : "; not verified"
        if let detail = output.detail {
            human += " (\(detail))"
        }
        try emit(output, json: command.json, human: human)
    }

    static func keySetOutput(
        _ command: ProviderKeySetCommand,
        input: String,
        dependencies: ProviderCommandDependencies
    ) async throws -> ProviderKeySetOutput {
        guard let pasted = PastedAPIKey(input) else {
            throw CLIError.usage("provider key set expects an API key on stdin")
        }
        let provider: DecisionsProvider
        if let requested = command.provider {
            provider = try parseProvider(requested, label: "--provider")
        } else if let detected = detectedProvider(forKeyFormat: pasted.format) {
            provider = detected
        } else {
            throw CLIError.usage("the key format was not recognized; pass --provider google, openrouter, or systemone")
        }

        var verified = false
        var detail: String?
        if !command.noCheck, let status = await connectionStatus(
            for: provider,
            key: pasted.key,
            transport: dependencies.transport
        ) {
            switch status {
            case let .connected(connectionDetail):
                verified = true
                detail = connectionDetail
            case let .invalidKey(message):
                throw CLIError.invalidAPIKey("\(provider.title) rejected the key: \(redactingKey(message, key: pasted.key)); nothing was saved")
            case let .unreachable(message):
                throw CLIError.runtime("could not verify the \(provider.title) key: \(message); nothing was saved")
            case let .unexpected(statusCode, message):
                throw CLIError.runtime("could not verify the \(provider.title) key (HTTP \(statusCode)): \(redactingKey(message, key: pasted.key)); nothing was saved")
            }
        }

        do {
            try dependencies.saveKeychain(pasted.key, provider)
        } catch {
            throw CLIError.runtime("could not save the \(provider.rawValue) key in Keychain: \(error)")
        }
        return ProviderKeySetOutput(
            provider: provider.rawValue,
            saved: true,
            verified: verified,
            maskedKey: pasted.masked,
            detail: detail
        )
    }

    static func keyCheck(_ command: ProviderKeyCheckCommand, dependencies: ProviderCommandDependencies = .live()) async throws {
        let output = try await keyCheckOutput(command, dependencies: dependencies)
        var human = "\(output.provider) key (\(output.keySource)\(output.maskedKey.map { ", \($0)" } ?? "")): \(output.status)"
        if let detail = output.detail {
            human += " (\(detail))"
        }
        try emit(output, json: command.json, human: human)
    }

    static func keyCheckOutput(
        _ command: ProviderKeyCheckCommand,
        dependencies: ProviderCommandDependencies
    ) async throws -> ProviderKeyCheckOutput {
        let provider = try provider(named: command.provider, settings: dependencies.settings)
        let configuration: DecisionsProviderConfiguration
        do {
            configuration = try DecisionsProviderResolver.resolve(
                provider: provider,
                settings: dependencies.settings,
                rubricModel: RubricResolver.load(path: nil).model,
                environment: dependencies.environment,
                keychainLookup: dependencies.keychainLookup
            )
        } catch let error as DecisionsProviderError {
            throw cliError(for: error)
        }

        guard let status = await connectionStatus(for: provider, key: configuration.key, transport: dependencies.transport) else {
            return ProviderKeyCheckOutput(
                provider: provider.rawValue,
                keySource: keySourceName(configuration.keySource),
                maskedKey: maskedKey(configuration.key),
                status: "skipped",
                detail: "connection checks support google and openrouter"
            )
        }
        switch status {
        case let .connected(detail):
            return ProviderKeyCheckOutput(
                provider: provider.rawValue,
                keySource: keySourceName(configuration.keySource),
                maskedKey: maskedKey(configuration.key),
                status: "connected",
                detail: detail
            )
        case let .invalidKey(message):
            throw CLIError.invalidAPIKey("\(provider.title) rejected the resolved key: \(redactingKey(message, key: configuration.key))")
        case let .unreachable(message):
            throw CLIError.runtime("could not check the \(provider.title) key: \(message)")
        case let .unexpected(statusCode, message):
            throw CLIError.runtime("could not check the \(provider.title) key (HTTP \(statusCode)): \(redactingKey(message, key: configuration.key))")
        }
    }

    static func keyDelete(_ command: ProviderKeyDeleteCommand, dependencies: ProviderCommandDependencies = .live()) throws {
        let output = try keyDeleteOutput(command, dependencies: dependencies)
        try emit(
            output,
            json: command.json,
            human: output.deleted
                ? "Deleted the Keychain key for \(output.provider)"
                : "No Keychain key was saved for \(output.provider)"
        )
    }

    static func keyDeleteOutput(
        _ command: ProviderKeyDeleteCommand,
        dependencies: ProviderCommandDependencies
    ) throws -> ProviderKeyDeleteOutput {
        let provider = try provider(named: command.provider, settings: dependencies.settings)
        let existed = dependencies.keychainLookup(provider) != nil
        do {
            try dependencies.deleteKeychain(provider)
        } catch {
            throw CLIError.runtime("could not delete the \(provider.rawValue) key from Keychain: \(error)")
        }
        return ProviderKeyDeleteOutput(provider: provider.rawValue, deleted: existed)
    }

    private static func endpointURL(provider: DecisionsProvider, settings: DecisionsProviderSettings) throws -> URL {
        do {
            return try settings.endpointURL(provider: provider)
        } catch let error as DecisionsProviderError {
            throw cliError(for: error)
        }
    }

    private static func provider(named rawValue: String?, settings: DecisionsProviderSettings) throws -> DecisionsProvider {
        guard let rawValue else {
            return settings.provider
        }
        return try parseProvider(rawValue, label: "--provider")
    }

    private static func parseProvider(_ rawValue: String, label: String) throws -> DecisionsProvider {
        guard let provider = DecisionsProvider(rawValue: rawValue) else {
            throw CLIError.usage("\(label) must be google, openrouter, or systemone; got \(rawValue)")
        }
        return provider
    }

    private static func cliError(for error: DecisionsProviderError, endpointOverride: String? = nil) -> CLIError {
        switch error {
        case let .invalidEndpoint(value):
            let source = endpointOverride == nil ? "saved endpoint" : "--endpoint"
            return .usage("\(source) must be an absolute http or https URL; got \(value)")
        case .missingAPIKey:
            return .missingAPIKey
        }
    }

    private static func keySourceName(_ source: DecisionsAPIKeySource) -> String {
        switch source {
        case .explicit:
            "flag"
        case let .environment(name):
            "environment:\(name)"
        case .keychain:
            "keychain"
        case .none:
            "none"
        }
    }

    private static func maskedKey(_ key: String) -> String? {
        guard !key.isEmpty else {
            return nil
        }
        return PastedAPIKey(key)?.masked ?? "••••"
    }

    private static func normalizedCLIValue(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func validatedCLIEndpointURL(_ rawValue: String) -> URL? {
        guard let url = URL(string: rawValue),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            url.host != nil
        else {
            return nil
        }
        return url
    }

    private static func redactingKey(_ message: String, key: String) -> String {
        guard !key.isEmpty else {
            return message
        }
        return message.replacingOccurrences(of: key, with: "••••")
    }

    private static func detectedProvider(forKeyFormat format: APIKeyFormat) -> DecisionsProvider? {
        switch format {
        case .googleAIStudio:
            .google
        case .openRouter:
            .openRouter
        case .unknown:
            nil
        }
    }

    private static func connectionStatus(
        for provider: DecisionsProvider,
        key: String,
        transport: any HTTPTransport
    ) async -> ProviderConnectionStatus? {
        switch provider {
        case .google:
            await ProviderConnectionCheck.googleAIStudio(key: key, transport: transport)
        case .openRouter:
            await ProviderConnectionCheck.openRouter(key: key, transport: transport)
        case .systemOne:
            nil
        }
    }

    private static func readStandardInput() throws -> String {
        guard isatty(STDIN_FILENO) == 0 else {
            throw CLIError.usage(#"provider key set reads the API key from stdin; pipe it, for example: printf %s "$KEY" | rollpick provider key set"#)
        }
        return String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    }

    private static func emit(_ output: some Encodable, json: Bool, human: String) throws {
        if json {
            try CLIFormat.printJSON(output)
        } else {
            print(human)
        }
    }
}
