import Foundation

enum CLIExitCode: Int32 {
    case success = 0
    case failure = 1
    case usage = 2
    case paymentRequired = 3
    case missingAPIKey = 4
    case applyFailed = 5
}

enum CLIError: Error, LocalizedError {
    case usage(String)
    case runtime(String)
    case missingAPIKey
    case invalidAPIKey(String)
    case invalidRubric(path: String, diagnostic: String)
    case applyFailed

    var errorDescription: String? {
        switch self {
        case let .usage(message), let .runtime(message):
            message
        case .missingAPIKey:
            "missing API key for the selected provider; pass --api-key, set the provider environment variable documented in rollpick help scan, or save a key with rollpick provider key set"
        case let .invalidAPIKey(message):
            message
        case let .invalidRubric(path, diagnostic):
            "invalid rubric at \(path): \(diagnostic)"
        case .applyFailed:
            "apply completed with errors or failed writes"
        }
    }
}
