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
    case conflictingFlags(String, String)

    var errorDescription: String? {
        switch self {
        case let .usage(message), let .runtime(message):
            message
        case .missingAPIKey:
            "missing API key for the selected provider; pass --api-key or set the provider environment variable documented in rollpick help scan"
        case let .conflictingFlags(first, second):
            "--\(first) cannot be used together with --\(second)"
        }
    }
}

enum CLICommandKind: String {
    case scan
    case report
    case apply
    case eval
    case bench
    case rubric
}

enum CLIInvocation {
    case help(CLICommandKind?)
    case version
    case run(ParsedCommand)
}

struct CommandSpec {
    let minimumPositionals: Int
    let maximumPositionals: Int
    let valueOptions: Set<String>
    let flagOptions: Set<String>
}

struct ParsedCommand {
    let kind: CLICommandKind
    let positionals: [String]
    let values: [String: String]
    let flags: Set<String>

    func stringValue(_ name: String) -> String? {
        values[name]
    }

    func hasFlag(_ name: String) -> Bool {
        flags.contains(name)
    }

    func integerValue(_ name: String, default defaultValue: Int, minimum: Int = 1) throws -> Int {
        guard let rawValue = values[name] else {
            return defaultValue
        }
        guard let value = Int(rawValue), value >= minimum else {
            throw CLIError.usage("--\(name) must be an integer greater than or equal to \(minimum); got \(rawValue)")
        }
        return value
    }

    func optionalIntegerValue(_ name: String, minimum: Int = 1) throws -> Int? {
        guard let rawValue = values[name] else {
            return nil
        }
        guard let value = Int(rawValue), value >= minimum else {
            throw CLIError.usage("--\(name) must be an integer greater than or equal to \(minimum); got \(rawValue)")
        }
        return value
    }

    func doubleValue(_ name: String, default defaultValue: Double, minimum: Double = 0, maximum: Double? = nil) throws -> Double {
        guard let rawValue = values[name] else {
            return defaultValue
        }
        guard let value = Double(rawValue) else {
            throw CLIError.usage("--\(name) must be a number; got \(rawValue)")
        }
        let isBelowMaximum = maximum.map { value <= $0 } ?? true
        guard value >= minimum, isBelowMaximum else {
            if let maximum {
                throw CLIError.usage("--\(name) must be a number in \(minimum)...\(maximum); got \(rawValue)")
            }
            throw CLIError.usage("--\(name) must be a number greater than or equal to \(minimum); got \(rawValue)")
        }
        return value
    }

    func normalizedScoreValue(_ name: String, default defaultValue: Double) throws -> Double {
        guard let rawValue = values[name] else {
            return defaultValue
        }
        guard let value = Double(rawValue), (0...1).contains(value) else {
            throw CLIError.usage("--\(name) must be a normalized score in 0.0...1.0; got \(rawValue)")
        }
        return value
    }
}

enum CLIParser {
    static let version = "0.1.0"

    private static let specs: [CLICommandKind: CommandSpec] = [
        .scan: CommandSpec(
            minimumPositionals: 1,
            maximumPositionals: 1,
            valueOptions: [
                "rubric",
                "report",
                "cache",
                "max-px",
                "burst-gap",
                "decode-concurrency",
                "network-concurrency",
                "api-key",
                "provider",
                "endpoint",
                "model",
            ],
            flagOptions: ["burst", "no-burst", "json"]
        ),
        .report: CommandSpec(
            minimumPositionals: 1,
            maximumPositionals: 1,
            valueOptions: ["rubric", "pick-min", "review-min", "hard-reject", "min-confidence", "out"],
            flagOptions: ["json"]
        ),
        .apply: CommandSpec(
            minimumPositionals: 1,
            maximumPositionals: 1,
            valueOptions: ["asset-root"],
            flagOptions: ["xmp", "finder-tags", "photos", "dry-run", "yes", "json"]
        ),
        .eval: CommandSpec(
            minimumPositionals: 1,
            maximumPositionals: 1,
            valueOptions: ["report", "rubric"],
            flagOptions: ["sweep", "json"]
        ),
        .bench: CommandSpec(
            minimumPositionals: 1,
            maximumPositionals: 1,
            valueOptions: ["max-px", "limit"],
            flagOptions: ["vision", "json"]
        ),
        .rubric: CommandSpec(
            minimumPositionals: 1,
            maximumPositionals: 2,
            valueOptions: [],
            flagOptions: ["force", "json"]
        ),
    ]

    static func parse(_ arguments: [String]) throws -> CLIInvocation {
        guard let first = arguments.first else {
            return .help(nil)
        }
        if first == "--help" || first == "-h" {
            return .help(nil)
        }
        if first == "--version" {
            return .version
        }
        if first == "help" {
            guard let commandName = arguments.dropFirst().first else {
                return .help(nil)
            }
            guard let kind = CLICommandKind(rawValue: commandName) else {
                throw CLIError.usage("unknown command '\(commandName)'; expected scan, report, apply, eval, bench, or rubric")
            }
            return .help(kind)
        }
        guard let kind = CLICommandKind(rawValue: first) else {
            throw CLIError.usage("unknown command '\(first)'; expected scan, report, apply, eval, bench, or rubric")
        }
        guard let spec = specs[kind] else {
            throw CLIError.usage("command '\(first)' is not implemented")
        }

        var positionals: [String] = []
        var values: [String: String] = [:]
        var flags: Set<String> = []
        let argumentsAfterCommand = Array(arguments.dropFirst())
        var index = 0
        var optionsEnded = false

        while index < argumentsAfterCommand.count {
            let argument = argumentsAfterCommand[index]
            if !optionsEnded, argument == "--" {
                optionsEnded = true
                index += 1
                continue
            }
            if !optionsEnded, argument == "-h" {
                return .help(kind)
            }
            if !optionsEnded, argument.hasPrefix("--") {
                let name = String(argument.dropFirst(2))
                if name == "help" {
                    return .help(kind)
                }
                if spec.flagOptions.contains(name) {
                    flags.insert(name)
                } else if spec.valueOptions.contains(name) {
                    guard index + 1 < argumentsAfterCommand.count else {
                        throw CLIError.usage("--\(name) requires a value")
                    }
                    guard values[name] == nil else {
                        throw CLIError.usage("--\(name) was provided more than once")
                    }
                    index += 1
                    values[name] = argumentsAfterCommand[index]
                } else {
                    throw CLIError.usage("unknown option --\(name) for '\(kind.rawValue)'")
                }
            } else if !optionsEnded, argument.hasPrefix("-"), argument != "-" {
                throw CLIError.usage("unknown option '\(argument)' for '\(kind.rawValue)'")
            } else {
                positionals.append(argument)
            }
            index += 1
        }

        guard positionals.count >= spec.minimumPositionals, positionals.count <= spec.maximumPositionals else {
            throw CLIError.usage(positionalErrorMessage(for: kind, spec: spec, actualCount: positionals.count))
        }
        if flags.contains("burst"), flags.contains("no-burst") {
            throw CLIError.conflictingFlags("burst", "no-burst")
        }
        if flags.contains("dry-run"), flags.contains("yes") {
            throw CLIError.conflictingFlags("dry-run", "yes")
        }
        if kind == .eval, values["report"] == nil {
            throw CLIError.usage("eval requires --report <report.json>")
        }
        if kind == .rubric {
            try validateRubricInvocation(positionals: positionals, flags: flags)
        }

        return .run(
            ParsedCommand(
                kind: kind,
                positionals: positionals,
                values: values,
                flags: flags
            )
        )
    }

    private static func validateRubricInvocation(positionals: [String], flags: Set<String>) throws {
        guard let action = positionals.first else {
            throw CLIError.usage("rubric expects an action: init or validate")
        }
        switch action {
        case "init":
            if flags.contains("json") {
                throw CLIError.usage("--json is only valid for 'rubric validate'")
            }
            if flags.contains("force"), positionals.count == 1 {
                throw CLIError.usage("--force requires an output path")
            }
        case "validate":
            guard positionals.count == 2 else {
                throw CLIError.usage("rubric validate expects exactly one rubric path")
            }
            if flags.contains("force") {
                throw CLIError.usage("--force is only valid for 'rubric init'")
            }
        default:
            throw CLIError.usage("unknown rubric action '\(action)'; expected init or validate")
        }
    }

    static func helpText(for kind: CLICommandKind?) -> String {
        guard let kind else {
            return """
            rollpick \(version) — native macOS photo culling

            Usage:
              rollpick <command> [options]

            Commands:
              scan     Scan a directory, evaluate photos, and write a CullReport
              report   Re-evaluate a CullReport locally with adjusted thresholds
              apply    Preview or apply XMP sidecars, Finder tags, or Photos ratings
              eval     Measure a report against a labeled manifest
              bench    Benchmark local image rendition performance
              rubric   Create or validate rubric JSON (init or validate)

            Examples:
              rollpick scan photos/
              rollpick scan photos/ --json
              rollpick rubric init rubric.json
              rollpick rubric validate rubric.json --json

            Global:
              rollpick --help
              rollpick help <command>
              rollpick --version

            JSON mode prints one compact JSON object per invocation, compatible with NDJSON pipelines.

            Exit codes:
              0 success
              1 runtime failure
              2 invalid arguments or invalid rubric
              3 payment required by the Decisions API
              4 missing API key
              5 apply completed with errors or failed writes
            """
        }

        switch kind {
        case .scan:
            return """
            Usage:
              rollpick scan <dir> [options]

            Scan <dir>, cluster bursts, evaluate photos through the configured Decisions API provider, and write a CullReport.

            Options:
              --rubric <path>              Rubric JSON (default: embedded photography rubric)
              --report <path>              Report output (default: <dir>/.rollpick/report.json)
              --cache <sqlite-path>        Answer cache (default: <dir>/.rollpick/cache.sqlite)
              --max-px <int>               Maximum rendition long edge in pixels (default: 1536)
              --burst                      Enable burst clustering (default)
              --no-burst                   Disable burst clustering and champion comparison
              --burst-gap <sec>            Maximum capture-time gap within a burst (default: 2.5)
              --decode-concurrency <int>   Concurrent image decodes (default: 4)
              --network-concurrency <int>  Concurrent API requests (default: 16)
              --provider <name>            google, openrouter, or systemone (default: google)
              --endpoint <url>             Decisions endpoint URL (provider default when omitted)
              --model <id>                 Override the model ID from the rubric
              --api-key <key>              Provider API key. Environment fallback order:
                                           google: GEMINI_API_KEY, GEMINI_DECISION_API_KEY
                                           openrouter: OPENROUTER_API_KEY
                                           systemone: ROLLPICK_API_KEY, OPENROUTER_API_KEY
                                           systemone also accepts no key for 127.0.0.1 or localhost endpoints
              --json                       Print a compact machine-readable summary

            The embedded rubric is deterministic; user configuration files are read only when passed with --rubric.

            Examples:
              rollpick scan photos/
              rollpick scan photos/ --rubric rubric.json --provider openrouter --json
            """
        case .report:
            return """
            Usage:
              rollpick report <report.json> [options]

            Re-evaluate cached scores locally with new threshold values. This makes no API calls.
            Weighted scores, pick minimums, review minimums, and star cutoffs use the normalized 0.0...1.0 scale.

            Options:
              --rubric <path>           Rubric JSON (default: embedded photography rubric)
              --pick-min <double>       Normalized pick score threshold (0.0...1.0)
              --review-min <double>     Normalized review score threshold (0.0...1.0)
              --hard-reject <double>    Hard-gate reject threshold shift basis (0.01...0.99)
              --min-confidence <double> Minimum hard-gate confidence (0.01...0.99)
              --out <path>              Write the updated CullReport JSON
              --json                    Print a compact machine-readable summary

            Examples:
              rollpick report photos/.rollpick/report.json --pick-min 0.7
              rollpick report photos/.rollpick/report.json --review-min 0.5 --out adjusted.json
            """
        case .apply:
            return """
            Usage:
              rollpick apply <report.json> [options]

            Preview or apply metadata outputs. Assets are resolved by scanning the directory containing the report, or the parent directory when the report lives in .rollpick. Dry-run is the default; mutations require --yes.

            Options:
              --asset-root <dir>  Override the asset directory scanned to resolve report stems
              --xmp          Write merged XMP sidecars
              --finder-tags  Write Rollpick Finder tags
              --photos       Write native Photos ratings on macOS 27 or later
              --dry-run      Explicitly preview without writing (default)
              --yes          Execute the selected writes
              --json         Print a compact machine-readable ApplySummary

            Examples:
              rollpick apply photos/.rollpick/report.json --xmp
              rollpick apply photos/.rollpick/report.json --xmp --finder-tags --yes
            """
        case .eval:
            return """
            Usage:
              rollpick eval <manifest.json> --report <report.json> [options]

            Measure a report against labeled manifest samples.

            Options:
              --report <path>   CullReport JSON to evaluate (required)
              --rubric <path>   Rubric JSON used for threshold sweeps
              --sweep           Print a normalized 0.0...1.0 pick-threshold precision/recall/F1 sweep
              --json            Print compact machine-readable metrics

            Examples:
              rollpick eval labels.json --report photos/.rollpick/report.json
              rollpick eval labels.json --report photos/.rollpick/report.json --sweep --json
            """
        case .bench:
            return """
            Usage:
              rollpick bench <dir> [options]

            Benchmark ImageIO rendition extraction on real local files.

            Options:
              --max-px <int>  Maximum rendition long edge in pixels (default: 1536)
              --vision        Also benchmark Vision FeaturePrint generation
              --limit <int>   Benchmark at most this many assets
              --json          Print compact machine-readable benchmark rows

            Examples:
              rollpick bench photos/ --limit 100
              rollpick bench photos/ --vision --json
            """
        case .rubric:
            return """
            Usage:
              rollpick rubric init [output-path] [--force]
              rollpick rubric validate <path> [--json]

            Create or validate rubric JSON. init prints the embedded default-photography rubric when no output path is given.

            Options:
              --force  Overwrite an existing init output file
              --json   Print compact machine-readable validation details

            Validation reports the rubric version, model, resolution, hard gates, weighted score dimensions, threshold policy, and cacheable question count.

            Examples:
              rollpick rubric init
              rollpick rubric init rubric.json
              rollpick rubric init rubric.json --force
              rollpick rubric validate rubric.json --json
            """
        }
    }

    private static func positionalErrorMessage(for kind: CLICommandKind, spec: CommandSpec, actualCount: Int) -> String {
        if spec.minimumPositionals == spec.maximumPositionals {
            return "\(kind.rawValue) expects exactly \(spec.minimumPositionals) positional argument(s); got \(actualCount)"
        }
        return "\(kind.rawValue) expects between \(spec.minimumPositionals) and \(spec.maximumPositionals) positional arguments; got \(actualCount)"
    }
}
