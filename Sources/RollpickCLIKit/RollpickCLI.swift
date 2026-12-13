import ArgumentParser
import Foundation
import RollpickCore

struct RollpickCommand: AsyncParsableCommand {
    static let version = "0.1.0"

    static let configuration = CommandConfiguration(
        commandName: "rollpick",
        abstract: "Native macOS photo culling",
        discussion: """
            rollpick \(version) — native macOS photo culling

            JSON mode prints one compact JSON object per invocation, compatible with NDJSON pipelines. When a command that supports --json fails, stderr carries one compact error object and stdout is reserved for result JSON.

            Agent inspection:
              rollpick --experimental-dump-help prints the full command tree as JSON.

            Examples:
              rollpick scan photos/
              rollpick scan photos/ --json
              rollpick provider status --json
              rollpick rubric validate rubric.json --json

            Shell completions:
              rollpick completion zsh
              rollpick --generate-completion-script zsh

            Global:
              rollpick --help
              rollpick help <command>
              rollpick --version

            Exit codes:
              0 success
              1 runtime failure
              2 invalid arguments or invalid rubric
              3 payment required by the Decisions API
              4 missing or invalid API key
              5 apply completed with errors or failed writes
            """,
        version: version,
        subcommands: [
            ScanCommand.self,
            ReportCommand.self,
            ListCommand.self,
            ShowCommand.self,
            MarkCommand.self,
            BurstCommand.self,
            ApplyCommand.self,
            EvalCommand.self,
            BenchCommand.self,
            RubricCommand.self,
            ProviderCommand.self,
            SessionCommand.self,
            CompletionCommand.self,
        ]
    )

    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.isEmpty {
            print(helpMessage())
            return
        }
        if arguments.first == "help", let commandName = arguments.dropFirst().first {
            let commandNames = configuration.subcommands.map { $0._commandName }
            if !commandNames.contains(commandName) {
                handle(
                    CLIError.usage("unknown command '\(commandName)'; expected \(commandNames.joined(separator: ", "))"),
                    jsonOutput: false
                )
            }
        }

        let jsonOutput = requestsJSONOutput(arguments)
        do {
            var command = try parseAsRoot(arguments)
            if var asyncCommand = command as? AsyncParsableCommand {
                try await asyncCommand.run()
            } else {
                try command.run()
            }
        } catch {
            handle(error, jsonOutput: jsonOutput)
        }
    }

    static func rollpickExitCode(for error: Error) -> CLIExitCode {
        if let cliError = error as? CLIError {
            switch cliError {
            case .usage, .invalidRubric:
                return .usage
            case .runtime:
                return .failure
            case .missingAPIKey, .invalidAPIKey:
                return .missingAPIKey
            case .applyFailed:
                return .applyFailed
            }
        }
        if let providerError = error as? DecisionsProviderError {
            switch providerError {
            case .invalidEndpoint:
                return .usage
            case .missingAPIKey:
                return .missingAPIKey
            }
        }
        if let apiError = error as? DecisionsAPIError, case .paymentRequired = apiError {
            return .paymentRequired
        }
        let parserExitCode = exitCode(for: error)
        if parserExitCode == .success {
            return .success
        }
        if parserExitCode == .validationFailure {
            return .usage
        }
        return .failure
    }

    static func requestsJSONOutput(_ arguments: [String]) -> Bool {
        let argumentsBeforeTerminator = arguments.prefix { $0 != "--" }
        return argumentsBeforeTerminator.contains("--json")
    }

    private static func handle(_ error: Error, jsonOutput: Bool) -> Never {
        if let cliError = error as? CLIError {
            handle(cliError, jsonOutput: jsonOutput)
        }
        if let providerError = error as? DecisionsProviderError {
            handle(providerError, jsonOutput: jsonOutput)
        }
        if let apiError = error as? DecisionsAPIError {
            handle(apiError, jsonOutput: jsonOutput)
        }

        let parserExitCode = exitCode(for: error)
        if parserExitCode == .success {
            print(fullMessage(for: error))
            Foundation.exit(CLIExitCode.success.rawValue)
        }
        if parserExitCode == .validationFailure {
            fail(
                code: "usage",
                message: message(for: error),
                humanMessage: humanParserMessage(for: error),
                exitCode: .usage,
                jsonOutput: jsonOutput
            )
        }

        let message = describe(error)
        fail(
            code: "runtime",
            message: message,
            humanMessage: "error: \(message)",
            exitCode: .failure,
            jsonOutput: jsonOutput
        )
    }

    private static func handle(_ error: CLIError, jsonOutput: Bool) -> Never {
        switch error {
        case let .usage(message):
            fail(
                code: "usage",
                message: message,
                humanMessage: "error: \(message)\nRun 'rollpick --help' for usage.",
                exitCode: .usage,
                jsonOutput: jsonOutput
            )
        case let .runtime(message):
            fail(
                code: "runtime",
                message: message,
                humanMessage: "error: \(message)",
                exitCode: .failure,
                jsonOutput: jsonOutput
            )
        case .missingAPIKey:
            let message = error.localizedDescription
            fail(
                code: "missing_api_key",
                message: message,
                humanMessage: "error: \(message)",
                exitCode: .missingAPIKey,
                jsonOutput: jsonOutput
            )
        case let .invalidAPIKey(message):
            fail(
                code: "invalid_api_key",
                message: message,
                humanMessage: "error: \(message)",
                exitCode: .missingAPIKey,
                jsonOutput: jsonOutput
            )
        case let .invalidRubric(path, diagnostic):
            let message = "invalid rubric at \(path): \(diagnostic)"
            fail(
                code: "usage",
                message: message,
                humanMessage: "error: \(message)\nFix the JSON or regenerate a starter rubric with: rollpick rubric init \(path) --force",
                exitCode: .usage,
                jsonOutput: jsonOutput
            )
        case .applyFailed:
            fail(
                code: "apply_failed",
                message: error.localizedDescription,
                humanMessage: "",
                exitCode: .applyFailed,
                jsonOutput: jsonOutput
            )
        }
    }

    private static func handle(_ error: DecisionsProviderError, jsonOutput: Bool) -> Never {
        switch error {
        case .invalidEndpoint:
            let message = error.localizedDescription
            fail(
                code: "usage",
                message: message,
                humanMessage: "error: \(message)\nRun 'rollpick --help' for usage.",
                exitCode: .usage,
                jsonOutput: jsonOutput
            )
        case .missingAPIKey:
            let message = error.localizedDescription
            fail(
                code: "missing_api_key",
                message: message,
                humanMessage: "error: \(message)",
                exitCode: .missingAPIKey,
                jsonOutput: jsonOutput
            )
        }
    }

    private static func handle(_ error: DecisionsAPIError, jsonOutput: Bool) -> Never {
        switch error {
        case let .paymentRequired(message):
            let errorMessage = "Decisions API payment required: \(message)"
            fail(
                code: "payment_required",
                message: errorMessage,
                humanMessage: "error: \(errorMessage)\nRestore billing or quota for the configured API key, then rerun the command.",
                exitCode: .paymentRequired,
                jsonOutput: jsonOutput
            )
        default:
            let message = describe(error)
            fail(
                code: "runtime",
                message: message,
                humanMessage: "error: \(message)",
                exitCode: .failure,
                jsonOutput: jsonOutput
            )
        }
    }

    private static func fail(code: String, message: String, humanMessage: String, exitCode: CLIExitCode, jsonOutput: Bool) -> Never {
        if jsonOutput {
            CLIFormat.stderr(jsonErrorLine(code: code, message: message, exitCode: exitCode))
        } else if !humanMessage.isEmpty {
            CLIFormat.stderr(humanMessage)
        }
        Foundation.exit(exitCode.rawValue)
    }

    private static func jsonErrorLine(code: String, message: String, exitCode: CLIExitCode) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let encodedMessage = try! encoder.encode(message)
        return "{\"error\":{\"code\":\"\(code)\",\"message\":\(String(decoding: encodedMessage, as: UTF8.self)),\"exitCode\":\(exitCode.rawValue)}}"
    }

    private static func humanParserMessage(for error: Error) -> String {
        let message = fullMessage(for: error)
        guard message.hasPrefix("Error: ") else {
            return message
        }
        return "error: " + String(message.dropFirst("Error: ".count))
    }

    private static func describe(_ error: any Error) -> String {
        if let localizedError = error as? LocalizedError, let description = localizedError.errorDescription {
            return description
        }
        return String(describing: error)
    }
}

public enum RollpickCLI {
    public static func main() async {
        await RollpickCommand.main()
    }
}
