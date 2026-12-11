import Foundation
import RollpickCore

public enum RollpickCLI {
    public static func main() async {
        do {
            let invocation = try CLIParser.parse(Array(CommandLine.arguments.dropFirst()))
            switch invocation {
            case let .help(kind):
                print(CLIParser.helpText(for: kind))
            case .version:
                print(CLIParser.version)
            case let .run(command):
                let exitCode = try await CLICommands.run(command)
                if exitCode != .success {
                    Foundation.exit(exitCode.rawValue)
                }
            }
        } catch let error as CLIError {
            CLIFormat.stderr("error: \(error.localizedDescription)")
            if case .usage = error {
                CLIFormat.stderr("Run 'rollpick --help' for usage.")
                Foundation.exit(CLIExitCode.usage.rawValue)
            }
            if case .conflictingFlags = error {
                CLIFormat.stderr("Run 'rollpick --help' for usage.")
                Foundation.exit(CLIExitCode.usage.rawValue)
            }
            if case .missingAPIKey = error {
                Foundation.exit(CLIExitCode.missingAPIKey.rawValue)
            }
            Foundation.exit(CLIExitCode.failure.rawValue)
        } catch let error as DecisionsAPIError {
            switch error {
            case let .paymentRequired(message):
                CLIFormat.stderr("error: Decisions API payment required: \(message)")
                CLIFormat.stderr("Restore billing or quota for the configured API key, then rerun the command.")
                Foundation.exit(CLIExitCode.paymentRequired.rawValue)
            default:
                CLIFormat.stderr("error: \(describe(error))")
                Foundation.exit(CLIExitCode.failure.rawValue)
            }
        } catch {
            CLIFormat.stderr("error: \(describe(error))")
            Foundation.exit(CLIExitCode.failure.rawValue)
        }
    }

    private static func describe(_ error: any Error) -> String {
        if let localizedError = error as? LocalizedError, let description = localizedError.errorDescription {
            return description
        }
        return String(describing: error)
    }
}
