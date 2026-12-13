import ArgumentParser
import RollpickCore

struct ScanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "scan",
        abstract: "Scan a directory, evaluate photos, and write a CullReport",
        discussion: """
            Scan <dir>, cluster bursts, evaluate photos through the configured Decisions API provider, and write a CullReport.

            The embedded rubric is deterministic; user configuration files are read only when passed with --rubric. --progress-json emits newline-delimited progress events on stderr at most twice per second plus a final event, independent of --json and TTY detection.

            Provider, endpoint, model, and Keychain keys are shared with the macOS app and can be managed with rollpick provider. Command-line flags take precedence over environment variables, which take precedence over saved settings and Keychain keys.

            Provider API key environment fallback order:
              google: GEMINI_API_KEY, GEMINI_DECISION_API_KEY
              openrouter: OPENROUTER_API_KEY
              systemone: ROLLPICK_API_KEY, OPENROUTER_API_KEY
              systemone also accepts no key for 127.0.0.1 or localhost endpoints

            Examples:
              rollpick scan photos/
              rollpick scan photos/ --rubric rubric.json --provider openrouter --json
            """
    )

    @Argument(help: ArgumentHelp("Directory of photos to scan", valueName: "dir"), completion: .directory)
    var directory: String

    @Option(name: .customLong("rubric"), help: ArgumentHelp("Rubric JSON (default: embedded photography rubric)", valueName: "path"), completion: .file(extensions: ["json"]))
    var rubric: String?

    @Option(name: .customLong("report"), help: ArgumentHelp("Report output (default: the folder's session; see rollpick session path)", valueName: "path"), completion: .file(extensions: ["json"]))
    var report: String?

    @Option(name: .customLong("cache"), help: ArgumentHelp("Answer cache (default: Rollpick's shared answer cache)", valueName: "sqlite-path"), completion: .file(extensions: ["sqlite"]))
    var cache: String?

    @Option(name: .customLong("max-px"), help: ArgumentHelp("Maximum rendition long edge in pixels", valueName: "int"))
    var maximumPixelSize = CullEngine.defaultMaximumPixelSize

    @Flag(name: .customLong("burst"), inversion: .prefixedNo, exclusivity: .exclusive, help: "Enable burst clustering (default); use --no-burst to disable burst clustering and champion comparison")
    var burst = true

    @Option(name: .customLong("burst-gap"), help: ArgumentHelp("Maximum capture-time gap within a burst in seconds", valueName: "sec"))
    var burstGap = 2.5

    @Option(name: .customLong("decode-concurrency"), help: ArgumentHelp("Concurrent image decodes", valueName: "int"))
    var decodeConcurrency = 4

    @Option(name: .customLong("network-concurrency"), help: ArgumentHelp("Concurrent API requests", valueName: "int"))
    var networkConcurrency = 16

    @Option(name: .customLong("provider"), help: ArgumentHelp("google, openrouter, or systemone (default: saved provider)", valueName: "name"), completion: .list(["google", "openrouter", "systemone"]))
    var provider: String?

    @Option(name: .customLong("endpoint"), help: ArgumentHelp("Decisions endpoint URL (provider default when omitted)", valueName: "url"))
    var endpoint: String?

    @Option(name: .customLong("model"), help: ArgumentHelp("Override the model ID from the rubric", valueName: "id"))
    var model: String?

    @Option(name: .customLong("api-key"), help: ArgumentHelp("Provider API key; see the discussion for environment fallback order", valueName: "key"))
    var apiKey: String?

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable summary")
    var json = false

    @Flag(name: .customLong("progress-json"), help: "Emit NDJSON scan progress events on stderr")
    var progressJson = false

    mutating func validate() throws {
        try validateIntegerAtLeast(maximumPixelSize, option: "max-px", minimum: 1)
        try validateNumberAtLeast(burstGap, option: "burst-gap", minimum: 0)
        try validateIntegerAtLeast(decodeConcurrency, option: "decode-concurrency", minimum: 1)
        try validateIntegerAtLeast(networkConcurrency, option: "network-concurrency", minimum: 1)
    }

    mutating func run() async throws {
        try await CLICommands.scan(self)
    }
}

struct ReportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "report",
        abstract: "Re-evaluate a saved cull session locally with adjusted thresholds",
        discussion: """
            Re-evaluate cached scores locally with new threshold values while preserving manual overrides. This makes no API calls. A photo folder resolves to its saved session; see rollpick session path.
            Weighted scores, pick minimums, review minimums, and star cutoffs use the normalized 0.0...1.0 scale.

            Examples:
              rollpick report photos/Rollpick.json --pick-min 0.7 --write
              rollpick report photos/ --review-min 0.5 --out adjusted.json
              rollpick report photos/Rollpick.json --reset --json
              rollpick report photos/ --fit-to-marks --write
            """
    )

    @Argument(help: ArgumentHelp("Session report JSON or photo folder", valueName: "report"), completion: .file(extensions: ["json"]))
    var reportPath: String

    @Option(name: .customLong("rubric"), help: ArgumentHelp("Rubric JSON (default: embedded photography rubric)", valueName: "path"), completion: .file(extensions: ["json"]))
    var rubric: String?

    @Option(name: .customLong("pick-min"), help: ArgumentHelp("Normalized pick score threshold (0.0...1.0)", valueName: "double"))
    var pickMin: Double?

    @Option(name: .customLong("review-min"), help: ArgumentHelp("Normalized review score threshold (0.0...1.0)", valueName: "double"))
    var reviewMin: Double?

    @Option(name: .customLong("hard-reject"), help: ArgumentHelp("Hard-gate reject threshold shift basis (0.01...0.99)", valueName: "double"))
    var hardReject: Double?

    @Option(name: .customLong("min-confidence"), help: ArgumentHelp("Minimum hard-gate confidence (0.01...0.99)", valueName: "double"))
    var minConfidence: Double?

    @Option(name: .customLong("out"), help: ArgumentHelp("Write the updated cull session JSON", valueName: "path"), completion: .file(extensions: ["json"]))
    var out: String?

    @Flag(name: .customLong("write"), help: "Write the updated session back to the input report")
    var write = false

    @Flag(name: .customLong("reset"), help: "Reset all thresholds to the selected rubric before re-evaluating")
    var reset = false

    @Flag(name: .customLong("fit-to-marks"), help: "Set the pick and review minimums that agree best with your Pick/Review/Reject marks")
    var fitToMarks = false

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable summary")
    var json = false

    mutating func validate() throws {
        if let pickMin {
            try validateNormalizedScore(pickMin, option: "pick-min")
        }
        if let reviewMin {
            try validateNormalizedScore(reviewMin, option: "review-min")
        }
        if let hardReject {
            try validateNumberRange(hardReject, option: "hard-reject", minimum: 0.01, maximum: 0.99)
        }
        if let minConfidence {
            try validateNumberRange(minConfidence, option: "min-confidence", minimum: 0.01, maximum: 0.99)
        }
        if reset, pickMin != nil || reviewMin != nil || hardReject != nil || minConfidence != nil {
            throw ValidationError("--reset cannot be used together with threshold options")
        }
        if fitToMarks, reset || pickMin != nil || reviewMin != nil {
            throw ValidationError("--fit-to-marks cannot be used together with --reset, --pick-min, or --review-min")
        }
        if write, out != nil {
            throw ValidationError("--write cannot be used together with --out")
        }
    }

    mutating func run() throws {
        try CLICommands.report(self)
    }
}

struct ApplyCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apply",
        abstract: "Preview or apply XMP sidecars, Finder tags, or Photos ratings",
        discussion: """
            Preview or apply metadata outputs. Assets are resolved by scanning the photo folder, or the directory containing the report. Dry-run is the default; mutations require --yes.

            Examples:
              rollpick apply photos/Rollpick.json --xmp
              rollpick apply photos/Rollpick.json --xmp --finder-tags --yes
              rollpick apply photos/ --xmp --dry-run
            """
    )

    @Argument(help: ArgumentHelp("Session report JSON or photo folder", valueName: "report"), completion: .file(extensions: ["json"]))
    var reportPath: String

    @Option(name: .customLong("asset-root"), help: ArgumentHelp("Override the asset directory scanned to resolve report stems", valueName: "dir"), completion: .directory)
    var assetRoot: String?

    @Flag(name: .customLong("xmp"), help: "Write merged XMP sidecars")
    var xmp = false

    @Flag(name: .customLong("finder-tags"), help: "Write Rollpick Finder tags")
    var finderTags = false

    @Flag(name: .customLong("photos"), help: "Write native Photos ratings on macOS 27 or later")
    var photos = false

    @Flag(name: .customLong("dry-run"), help: "Explicitly preview without writing (default)")
    var dryRun = false

    @Flag(name: .customLong("yes"), help: "Execute the selected writes")
    var yes = false

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable ApplySummary")
    var json = false

    mutating func validate() throws {
        if dryRun, yes {
            throw ValidationError("--dry-run cannot be used together with --yes")
        }
    }

    mutating func run() async throws {
        try await CLICommands.apply(self)
    }
}

struct EvalCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "eval",
        abstract: "Measure a report against a labeled manifest",
        discussion: """
            Measure a report against labeled manifest samples.

            Examples:
              rollpick eval labels.json --report photos/Rollpick.json
              rollpick eval labels.json --report photos/Rollpick.json --sweep --json
            """
    )

    @Argument(help: ArgumentHelp("Labeled manifest JSON", valueName: "manifest.json"), completion: .file(extensions: ["json"]))
    var manifestPath: String

    @Option(name: .customLong("report"), help: ArgumentHelp("CullReport JSON to evaluate (required)", valueName: "path"), completion: .file(extensions: ["json"]))
    var reportPath: String

    @Option(name: .customLong("rubric"), help: ArgumentHelp("Rubric JSON used for threshold sweeps", valueName: "path"), completion: .file(extensions: ["json"]))
    var rubric: String?

    @Flag(name: .customLong("sweep"), help: "Print a normalized 0.0...1.0 pick-threshold precision/recall/F1 sweep")
    var sweep = false

    @Flag(name: .customLong("json"), help: "Print compact machine-readable metrics")
    var json = false

    mutating func run() throws {
        try CLICommands.evaluate(self)
    }
}

struct BenchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bench",
        abstract: "Benchmark local image rendition performance",
        discussion: """
            Benchmark ImageIO rendition extraction on real local files.

            Examples:
              rollpick bench photos/ --limit 100
              rollpick bench photos/ --vision --json
            """
    )

    @Argument(help: ArgumentHelp("Directory of photos to benchmark", valueName: "dir"), completion: .directory)
    var directory: String

    @Option(name: .customLong("max-px"), help: ArgumentHelp("Maximum rendition long edge in pixels", valueName: "int"))
    var maximumPixelSize = CullEngine.defaultMaximumPixelSize

    @Flag(name: .customLong("vision"), help: "Also benchmark Vision FeaturePrint generation")
    var vision = false

    @Option(name: .customLong("limit"), help: ArgumentHelp("Benchmark at most this many assets", valueName: "int"))
    var limit: Int?

    @Flag(name: .customLong("json"), help: "Print compact machine-readable benchmark rows")
    var json = false

    mutating func validate() throws {
        try validateIntegerAtLeast(maximumPixelSize, option: "max-px", minimum: 1)
        if let limit {
            try validateIntegerAtLeast(limit, option: "limit", minimum: 1)
        }
    }

    mutating func run() async throws {
        try await CLICommands.bench(self)
    }
}

struct RubricCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rubric",
        abstract: "Create or validate rubric JSON",
        discussion: """
            Create or validate rubric JSON. init prints the embedded default-photography rubric when no output path is given.

            Examples:
              rollpick rubric init
              rollpick rubric init rubric.json
              rollpick rubric init rubric.json --force
              rollpick rubric validate rubric.json --json
            """,
        subcommands: [RubricInitCommand.self, RubricValidateCommand.self]
    )

    mutating func run() throws {
        throw CLIError.usage("rubric expects an action: init or validate")
    }
}

struct RubricInitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "init",
        abstract: "Print or write the embedded default-photography rubric",
        discussion: """
            Prints the embedded default-photography rubric when no output path is given. With an output path, writes the rubric atomically and refuses to overwrite an existing file unless --force is passed.

            Examples:
              rollpick rubric init
              rollpick rubric init rubric.json
              rollpick rubric init rubric.json --force
            """
    )

    @Argument(help: ArgumentHelp("Optional rubric output path", valueName: "output-path"), completion: .file(extensions: ["json"]))
    var outputPath: String?

    @Flag(name: .customLong("force"), help: "Overwrite an existing init output file")
    var force = false

    mutating func validate() throws {
        if force, outputPath == nil {
            throw ValidationError("--force requires an output path")
        }
    }

    mutating func run() throws {
        try CLICommands.rubricInit(self)
    }
}

struct RubricValidateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "validate",
        abstract: "Validate rubric JSON",
        discussion: """
            Validation reports the rubric version, model, resolution, hard gates, weighted score dimensions, threshold policy, and cacheable question count.

            Example:
              rollpick rubric validate rubric.json --json
            """
    )

    @Argument(help: ArgumentHelp("Rubric JSON path", valueName: "path"), completion: .file(extensions: ["json"]))
    var path: String

    @Flag(name: .customLong("json"), help: "Print compact machine-readable validation details")
    var json = false

    mutating func run() throws {
        try CLICommands.rubricValidate(self)
    }
}

enum CompletionShellName: String, ExpressibleByArgument {
    case zsh
    case bash
    case fish

    var completionShell: CompletionShell {
        switch self {
        case .zsh:
            .zsh
        case .bash:
            .bash
        case .fish:
            .fish
        }
    }
}

struct CompletionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "completion",
        abstract: "Print a shell completion script",
        discussion: """
            Prints the same zsh, bash, or fish completion script as --generate-completion-script.

            Example:
              rollpick completion zsh
            """
    )

    @Argument(help: ArgumentHelp("Shell to generate completions for", valueName: "zsh|bash|fish"), completion: .list(["zsh", "bash", "fish"]))
    var shell: CompletionShellName

    mutating func run() {
        print(RollpickCommand.completionScript(for: shell.completionShell))
    }
}

private func validateIntegerAtLeast(_ value: Int, option: String, minimum: Int) throws {
    guard value >= minimum else {
        throw ValidationError("--\(option) must be an integer greater than or equal to \(minimum); got \(value)")
    }
}

private func validateNumberAtLeast(_ value: Double, option: String, minimum: Double) throws {
    guard value >= minimum else {
        throw ValidationError("--\(option) must be a number greater than or equal to \(minimum); got \(value)")
    }
}

private func validateNumberRange(_ value: Double, option: String, minimum: Double, maximum: Double) throws {
    guard value >= minimum, value <= maximum else {
        throw ValidationError("--\(option) must be a number in \(minimum)...\(maximum); got \(value)")
    }
}

private func validateNormalizedScore(_ value: Double, option: String) throws {
    guard (0...1).contains(value) else {
        throw ValidationError("--\(option) must be a normalized score in 0.0...1.0; got \(value)")
    }
}
