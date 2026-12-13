import ArgumentParser

enum TriageListFilter: String, ExpressibleByArgument {
    case all
    case picks
    case review
    case rejects
    case bursts
}

enum TriageListSort: String, ExpressibleByArgument {
    case score
    case stem
}

enum TriageVerdictArgument: String, ExpressibleByArgument {
    case pick
    case review
    case reject
}

struct ListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List evaluations in a saved cull session",
        discussion: """
            Read <report> as a persisted cull session. A photo folder resolves to its saved session; see rollpick session path. Rows use effective evaluations, so manual Pick/Review/Reject and star overrides are included.

            Examples:
              rollpick list photos/Rollpick.json
              rollpick list photos/ --filter picks --sort score --limit 20
              rollpick list photos/Rollpick.json --manual --json
            """
    )

    @Argument(help: ArgumentHelp("Session report JSON or photo folder", valueName: "report"), completion: .file(extensions: ["json"]))
    var report: String

    @Option(name: .customLong("rubric"), help: ArgumentHelp("Rubric JSON (default: embedded photography rubric)", valueName: "path"), completion: .file(extensions: ["json"]))
    var rubric: String?

    @Option(name: .customLong("filter"), help: ArgumentHelp("Rows to show: all, picks, review, rejects, or bursts", valueName: "filter"), completion: .list(["all", "picks", "review", "rejects", "bursts"]))
    var filter: TriageListFilter = .all

    @Flag(name: .customLong("manual"), help: "Show only photos with a manual override")
    var manual = false

    @Option(name: .customLong("sort"), help: ArgumentHelp("Sort by descending score or ascending stem (default: report order)", valueName: "key"), completion: .list(["score", "stem"]))
    var sort: TriageListSort?

    @Option(name: .customLong("limit"), help: ArgumentHelp("Show at most this many rows", valueName: "count"))
    var limit: Int?

    @Flag(name: .customLong("json"), help: "Print one compact machine-readable object")
    var json = false

    mutating func validate() throws {
        if let limit, limit < 1 {
            throw ValidationError("--limit must be an integer greater than or equal to 1; got \(limit)")
        }
    }

    mutating func run() throws {
        try CLICommands.list(self)
    }
}

struct ShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show effective, AI, and manual evaluations for one photo",
        discussion: """
            Read <report> as a persisted cull session. A photo folder resolves to its saved session; see rollpick session path. JSON output includes the full effective PhotoEvaluation, the AI base PhotoEvaluation, and the manual override or null.

            Examples:
              rollpick show photos/Rollpick.json IMG_0001
              rollpick show photos/ IMG_0001 --json
            """
    )

    @Argument(help: ArgumentHelp("Session report JSON or photo folder", valueName: "report"), completion: .file(extensions: ["json"]))
    var report: String

    @Argument(help: ArgumentHelp("Photo stem to inspect", valueName: "stem"))
    var stem: String

    @Option(name: .customLong("rubric"), help: ArgumentHelp("Rubric JSON (default: embedded photography rubric)", valueName: "path"), completion: .file(extensions: ["json"]))
    var rubric: String?

    @Flag(name: .customLong("json"), help: "Print one compact machine-readable object")
    var json = false

    mutating func run() throws {
        try CLICommands.show(self)
    }
}

struct MarkCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mark",
        abstract: "Set or clear manual verdicts and star ratings",
        discussion: """
            Apply one manual triage operation atomically to every stem. A photo folder resolves to its saved session; see rollpick session path. At least one of --verdict, --stars, or --clear is required; --clear cannot be combined with the other operations.

            Examples:
              rollpick mark photos/Rollpick.json IMG_0001 --verdict pick --stars 5
              rollpick mark photos/ IMG_0001 IMG_0002 --verdict reject --dry-run
              rollpick mark photos/Rollpick.json IMG_0001 --clear --json
            """
    )

    @Argument(help: ArgumentHelp("Session report JSON or photo folder", valueName: "report"), completion: .file(extensions: ["json"]))
    var report: String

    @Argument(help: ArgumentHelp("Photo stems to mark", valueName: "stem"))
    var stems: [String]

    @Option(name: .customLong("rubric"), help: ArgumentHelp("Rubric JSON (default: embedded photography rubric)", valueName: "path"), completion: .file(extensions: ["json"]))
    var rubric: String?

    @Option(name: .customLong("verdict"), help: ArgumentHelp("Manual verdict: pick, review, or reject", valueName: "verdict"), completion: .list(["pick", "review", "reject"]))
    var verdict: TriageVerdictArgument?

    @Option(name: .customLong("stars"), help: ArgumentHelp("Manual star rating from 0 through 5", valueName: "0-5"))
    var stars: Int?

    @Flag(name: .customLong("clear"), help: "Clear manual verdict and star overrides")
    var clear = false

    @Flag(name: .customLong("dry-run"), help: "Print the result without writing the session")
    var dryRun = false

    @Flag(name: .customLong("json"), help: "Print one compact machine-readable object")
    var json = false

    mutating func validate() throws {
        if stems.isEmpty {
            throw ValidationError("mark requires at least one <stem>")
        }
        if verdict == nil, stars == nil, !clear {
            throw ValidationError("mark requires at least one of --verdict, --stars, or --clear")
        }
        if clear, verdict != nil || stars != nil {
            throw ValidationError("--clear cannot be used together with --verdict or --stars")
        }
        if let stars, !(0...5).contains(stars) {
            throw ValidationError("--stars must be an integer in 0...5; got \(stars)")
        }
    }

    mutating func run() throws {
        try CLICommands.mark(self)
    }
}

struct BurstCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "burst",
        abstract: "Inspect or change burst triage decisions",
        discussion: """
            Inspect burst groups or keep one frame while rejecting the rest of its burst.

            Examples:
              rollpick burst list photos/Rollpick.json
              rollpick burst keep photos/Rollpick.json IMG_0002 --dry-run
            """,
        subcommands: [BurstListCommand.self, BurstKeepCommand.self]
    )

    mutating func run() throws {
        throw CLIError.usage("burst expects an action: list or keep")
    }
}

struct BurstListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List burst groups in a saved cull session",
        discussion: """
            Group frames by burstGroupID and show each group's champion plus effective verdicts. A photo folder resolves to its saved session; see rollpick session path.

            Example:
              rollpick burst list photos/ --json
            """
    )

    @Argument(help: ArgumentHelp("Session report JSON or photo folder", valueName: "report"), completion: .file(extensions: ["json"]))
    var report: String

    @Option(name: .customLong("rubric"), help: ArgumentHelp("Rubric JSON (default: embedded photography rubric)", valueName: "path"), completion: .file(extensions: ["json"]))
    var rubric: String?

    @Flag(name: .customLong("json"), help: "Print one compact machine-readable object")
    var json = false

    mutating func run() throws {
        try CLICommands.burstList(self)
    }
}

struct BurstKeepCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "keep",
        abstract: "Pick one burst frame and reject its siblings",
        discussion: """
            Keep <stem> as the pick for its burst and reject every other frame in that burst. A photo folder resolves to its saved session; see rollpick session path.

            Examples:
              rollpick burst keep photos/Rollpick.json IMG_0002 --dry-run
              rollpick burst keep photos/ IMG_0002 --json
            """
    )

    @Argument(help: ArgumentHelp("Session report JSON or photo folder", valueName: "report"), completion: .file(extensions: ["json"]))
    var report: String

    @Argument(help: ArgumentHelp("Burst frame stem to keep", valueName: "stem"))
    var stem: String

    @Option(name: .customLong("rubric"), help: ArgumentHelp("Rubric JSON (default: embedded photography rubric)", valueName: "path"), completion: .file(extensions: ["json"]))
    var rubric: String?

    @Flag(name: .customLong("dry-run"), help: "Print the result without writing the session")
    var dryRun = false

    @Flag(name: .customLong("json"), help: "Print one compact machine-readable object")
    var json = false

    mutating func run() throws {
        try CLICommands.burstKeep(self)
    }
}
