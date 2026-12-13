import Foundation
import RollpickCore

struct LoadedTriageSession {
    let url: URL
    /// Set when the session was named by its photo folder; writes then follow the session-location setting.
    let folder: URL?
    let persisted: PersistedCullSession
    let session: TriageSession

    var writeURL: URL {
        folder.map { CLISession.store.sessionURL(for: $0) } ?? url
    }

    func write(_ persisted: PersistedCullSession) throws {
        if let folder {
            try CLISession.store.save(persisted, folder: folder)
        } else {
            try SessionReportStore.save(persisted, to: url)
        }
    }
}

struct TriageListRow: Codable, Equatable {
    let stem: String
    let verdict: CullVerdict
    let starRating: Int
    let weightedScore: Double
    let burstGroupID: String?
    let isBurstChampion: Bool
    let manual: Bool
    let rejectReasons: [String]

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stem, forKey: .stem)
        try container.encode(verdict, forKey: .verdict)
        try container.encode(starRating, forKey: .starRating)
        try container.encode(weightedScore, forKey: .weightedScore)
        if let burstGroupID {
            try container.encode(burstGroupID, forKey: .burstGroupID)
        } else {
            try container.encodeNil(forKey: .burstGroupID)
        }
        try container.encode(isBurstChampion, forKey: .isBurstChampion)
        try container.encode(manual, forKey: .manual)
        try container.encode(rejectReasons, forKey: .rejectReasons)
    }
}

struct TriageListOutput: Codable {
    let count: Int
    let total: Int
    let items: [TriageListRow]
}

struct TriageShowOutput: Codable {
    let stem: String
    let effective: PhotoEvaluation
    let ai: PhotoEvaluation
    let manualOverride: ManualTriageOverride?

    private enum CodingKeys: String, CodingKey {
        case stem
        case effective
        case ai
        case manualOverride = "override"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stem, forKey: .stem)
        try container.encode(effective, forKey: .effective)
        try container.encode(ai, forKey: .ai)
        if let manualOverride {
            try container.encode(manualOverride, forKey: .manualOverride)
        } else {
            try container.encodeNil(forKey: .manualOverride)
        }
    }
}

struct TriageMarkState: Codable {
    let verdict: CullVerdict
    let starRating: Int
}

struct TriageMarkChange: Codable {
    let stem: String
    let before: TriageMarkState
    let after: TriageMarkState
}

struct TriageMarkOutput: Codable {
    let count: Int
    let dryRun: Bool
    let changed: [TriageMarkChange]
}

struct BurstFrameOutput: Codable {
    let stem: String
    let verdict: CullVerdict
    let starRating: Int
    let weightedScore: Double
    let isBurstChampion: Bool
    let manual: Bool
}

struct BurstGroupOutput: Codable {
    let burstGroupID: String
    let champion: String?
    let frames: [BurstFrameOutput]
}

struct BurstListOutput: Codable {
    let count: Int
    let groups: [BurstGroupOutput]
}

struct BurstKeepOutput: Codable {
    let dryRun: Bool
    let kept: String
    let rejected: [String]
}

enum CLISession {
    /// The session store from the app's settings; tests bind their own with `$store.withValue`.
    @TaskLocal static var store = SessionReportStore(defaults: DecisionsProviderSettings.app().defaults)
}

enum TriageSessionSupport {
    static func load(reportInput: String, rubricPath: String?) throws -> LoadedTriageSession {
        let reportURL = try reportURL(for: reportInput)
        guard FileManager.default.fileExists(atPath: reportURL.path) else {
            throw CLIError.runtime("session report does not exist: \(reportURL.path)")
        }
        let persisted: PersistedCullSession
        do {
            persisted = try SessionReportStore.load(url: reportURL)
        } catch {
            throw CLIError.runtime("could not decode cull session at \(reportURL.path): \(error.localizedDescription)")
        }
        let rubric = try RubricResolver.load(path: rubricPath)
        let inputURL = CLIPath.url(reportInput)
        return LoadedTriageSession(
            url: reportURL,
            folder: isDirectory(inputURL) ? inputURL : nil,
            persisted: persisted,
            session: TriageSession(persisted: persisted, rubric: rubric)
        )
    }

    /// A photo folder resolves to its saved session, wherever the session-location setting keeps it.
    static func reportURL(for input: String) throws -> URL {
        let inputURL = CLIPath.url(input)
        guard isDirectory(inputURL) else {
            return inputURL
        }
        let store = CLISession.store
        try store.migrateLegacyResults(in: inputURL)
        return store.existingSessionURL(for: inputURL) ?? store.sessionURL(for: inputURL)
    }

    /// The photos a session describes: the folder itself, or the folder holding a `Rollpick.json`.
    static func photoFolder(for input: String) throws -> URL {
        let inputURL = CLIPath.url(input)
        if isDirectory(inputURL) {
            return inputURL
        }
        let parent = inputURL.deletingLastPathComponent()
        if parent.standardizedFileURL == CLISession.store.sessionsDirectory.standardizedFileURL {
            throw CLIError.usage("\(inputURL.lastPathComponent) is kept in Rollpick's library; pass the photo folder or --asset-root instead")
        }
        return parent
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func validateStems(_ stems: [String], session: TriageSession) throws {
        for stem in stems where session.evaluationsByStem[stem] == nil {
            throw CLIError.usage("unknown stem '\(stem)'")
        }
    }

    static func save(_ session: TriageSession, in loaded: LoadedTriageSession) throws {
        guard let persisted = session.makePersistedSession() else {
            throw CLIError.runtime("session at \(loaded.url.path) contains no evaluations to save")
        }
        try loaded.write(persisted)
    }
}

extension CLICommands {
    static func list(_ command: ListCommand) throws {
        let loaded = try TriageSessionSupport.load(reportInput: command.report, rubricPath: command.rubric)
        let rows = listRows(
            evaluations: loaded.session.orderedEvaluations,
            session: loaded.session,
            filter: command.filter,
            manualOnly: command.manual,
            sort: command.sort
        )
        let limitedRows = command.limit.map { Array(rows.prefix($0)) } ?? rows

        if command.json {
            try CLIFormat.printJSON(TriageListOutput(count: limitedRows.count, total: rows.count, items: limitedRows))
        } else {
            print("Showing \(limitedRows.count) of \(rows.count) photo(s)")
            printListTable(limitedRows)
        }
    }

    static func listRows(
        evaluations: [PhotoEvaluation],
        session: TriageSession,
        filter: TriageListFilter,
        manualOnly: Bool,
        sort: TriageListSort?
    ) -> [TriageListRow] {
        var rows = evaluations.compactMap { evaluation -> TriageListRow? in
            switch filter {
            case .all:
                break
            case .picks where evaluation.verdict != .pick:
                return nil
            case .review where evaluation.verdict != .review:
                return nil
            case .rejects where evaluation.verdict != .reject:
                return nil
            case .bursts where evaluation.burstGroupID == nil:
                return nil
            default:
                break
            }
            let hasOverride = session.overridesByStem[evaluation.stem] != nil
            if manualOnly, !hasOverride {
                return nil
            }
            return TriageListRow(
                stem: evaluation.stem,
                verdict: evaluation.verdict,
                starRating: evaluation.starRating,
                weightedScore: evaluation.weightedScore,
                burstGroupID: evaluation.burstGroupID,
                isBurstChampion: evaluation.isBurstChampion,
                manual: hasOverride,
                rejectReasons: evaluation.rejectReasons
            )
        }
        switch sort {
        case .score:
            rows.sort { lhs, rhs in
                if lhs.weightedScore != rhs.weightedScore {
                    return lhs.weightedScore > rhs.weightedScore
                }
                return lhs.stem < rhs.stem
            }
        case .stem:
            rows.sort { $0.stem < $1.stem }
        case nil:
            break
        }
        return rows
    }

    private static func printListTable(_ rows: [TriageListRow]) {
        let headers = ["stem", "verdict", "stars", "score", "burst", "best", "manual", "reasons"]
        let body = rows.map { row in
            [
                row.stem,
                row.verdict.rawValue,
                String(row.starRating),
                CLIFormat.decimal(row.weightedScore),
                row.burstGroupID ?? "-",
                row.isBurstChampion ? "yes" : "no",
                row.manual ? "yes" : "no",
                row.rejectReasons.isEmpty ? "-" : row.rejectReasons.joined(separator: ","),
            ]
        }
        var widths = headers.map(\.count)
        for row in body {
            for (index, value) in row.enumerated() {
                widths[index] = max(widths[index], value.count)
            }
        }
        func line(_ values: [String]) -> String {
            values.enumerated().map { index, value in
                index == values.count - 1 ? value : CLIFormat.padded(value, width: widths[index])
            }.joined(separator: "  ")
        }
        print(line(headers))
        for row in body {
            print(line(row))
        }
    }

    static func show(_ command: ShowCommand) throws {
        let loaded = try TriageSessionSupport.load(reportInput: command.report, rubricPath: command.rubric)
        guard let effective = loaded.session.evaluationsByStem[command.stem] else {
            throw CLIError.usage("unknown stem '\(command.stem)'")
        }
        guard let ai = loaded.session.baseEvaluationsByStem[command.stem] else {
            throw CLIError.runtime("session at \(loaded.url.path) has no base evaluation for '\(command.stem)'")
        }
        let override = loaded.session.overridesByStem[command.stem]

        if command.json {
            try CLIFormat.printJSON(
                TriageShowOutput(stem: command.stem, effective: effective, ai: ai, manualOverride: override)
            )
        } else {
            print(command.stem)
            printEvaluationSummary(title: "effective", evaluation: effective)
            printEvaluationSummary(title: "ai", evaluation: ai)
            if let override {
                let verdict = override.verdict?.rawValue ?? "-"
                let stars = override.starRating.map(String.init) ?? "-"
                print("override: verdict=\(verdict) stars=\(stars)")
            } else {
                print("override: none")
            }
        }
    }

    private static func printEvaluationSummary(title: String, evaluation: PhotoEvaluation) {
        let reasons = evaluation.rejectReasons.isEmpty ? "-" : evaluation.rejectReasons.joined(separator: ",")
        let burst = evaluation.burstGroupID ?? "-"
        print(
            "\(title): verdict=\(evaluation.verdict.rawValue) stars=\(evaluation.starRating)"
                + " score=\(CLIFormat.decimal(evaluation.weightedScore)) burst=\(burst)"
                + " best=\(evaluation.isBurstChampion ? "yes" : "no") reasons=\(reasons)"
        )
    }

    static func mark(_ command: MarkCommand) throws {
        let loaded = try TriageSessionSupport.load(reportInput: command.report, rubricPath: command.rubric)
        try TriageSessionSupport.validateStems(command.stems, session: loaded.session)
        var session = loaded.session
        let before = try states(for: command.stems, session: session)

        if command.clear {
            for stem in command.stems {
                try session.clearOverrides(for: stem)
            }
        } else {
            if let verdict = command.verdict {
                let coreVerdict: CullVerdict
                switch verdict {
                case .pick: coreVerdict = .pick
                case .review: coreVerdict = .review
                case .reject: coreVerdict = .reject
                }
                var verdicts: [String: CullVerdict] = [:]
                for stem in command.stems {
                    verdicts[stem] = coreVerdict
                }
                try session.setVerdicts(verdicts)
            }
            if let stars = command.stars {
                for stem in command.stems {
                    try session.setStarRating(stars, for: stem)
                }
            }
        }

        let after = try states(for: command.stems, session: session)
        if !command.dryRun {
            try TriageSessionSupport.save(session, in: loaded)
        }
        let changes = zip(command.stems, zip(before, after)).map { stem, pair in
            TriageMarkChange(stem: stem, before: pair.0, after: pair.1)
        }

        if command.json {
            try CLIFormat.printJSON(TriageMarkOutput(count: changes.count, dryRun: command.dryRun, changed: changes))
        } else {
            print(command.dryRun ? "Mark preview (dry-run)" : "Marked \(changes.count) photo(s)")
            for change in changes {
                print(
                    "  \(change.stem): \(change.before.verdict.rawValue)/\(change.before.starRating)"
                        + " -> \(change.after.verdict.rawValue)/\(change.after.starRating)"
                )
            }
        }
    }

    private static func states(for stems: [String], session: TriageSession) throws -> [TriageMarkState] {
        try stems.map { stem in
            guard let evaluation = session.evaluationsByStem[stem] else {
                throw CLIError.usage("unknown stem '\(stem)'")
            }
            return TriageMarkState(verdict: evaluation.verdict, starRating: evaluation.starRating)
        }
    }

    static func burstList(_ command: BurstListCommand) throws {
        let loaded = try TriageSessionSupport.load(reportInput: command.report, rubricPath: command.rubric)
        let groups = burstGroups(
            evaluations: loaded.session.orderedEvaluations,
            session: loaded.session
        )
        if command.json {
            try CLIFormat.printJSON(BurstListOutput(count: groups.count, groups: groups))
        } else {
            print("Burst groups: \(groups.count)")
            for group in groups {
                print("\(group.burstGroupID) champion=\(group.champion ?? "-") frames=\(group.frames.count)")
                for frame in group.frames {
                    let flags = [frame.isBurstChampion ? "best" : nil, frame.manual ? "manual" : nil]
                        .compactMap { $0 }
                        .joined(separator: ",")
                    print(
                        "  \(frame.stem) \(frame.verdict.rawValue) stars=\(frame.starRating)"
                            + " score=\(CLIFormat.decimal(frame.weightedScore))"
                            + (flags.isEmpty ? "" : " \(flags)")
                    )
                }
            }
        }
    }

    static func burstGroups(evaluations: [PhotoEvaluation], session: TriageSession) -> [BurstGroupOutput] {
        let grouped = Dictionary(grouping: evaluations.filter { $0.burstGroupID != nil }) { $0.burstGroupID ?? "" }
        return grouped.keys.sorted().map { groupID in
            let frames = grouped[groupID] ?? []
            return BurstGroupOutput(
                burstGroupID: groupID,
                champion: frames.first(where: \.isBurstChampion)?.stem,
                frames: frames.map { evaluation in
                    BurstFrameOutput(
                        stem: evaluation.stem,
                        verdict: evaluation.verdict,
                        starRating: evaluation.starRating,
                        weightedScore: evaluation.weightedScore,
                        isBurstChampion: evaluation.isBurstChampion,
                        manual: session.overridesByStem[evaluation.stem] != nil
                    )
                }
            )
        }
    }

    static func burstKeep(_ command: BurstKeepCommand) throws {
        let loaded = try TriageSessionSupport.load(reportInput: command.report, rubricPath: command.rubric)
        try TriageSessionSupport.validateStems([command.stem], session: loaded.session)
        var session = loaded.session
        guard let keptEvaluation = session.evaluationsByStem[command.stem],
            let groupID = keptEvaluation.burstGroupID
        else {
            throw CLIError.usage("stem '\(command.stem)' is not part of a burst")
        }
        let rejected = session.orderedEvaluations
            .filter { $0.stem != command.stem && $0.burstGroupID == groupID }
            .map(\.stem)
        guard !rejected.isEmpty else {
            throw CLIError.usage("stem '\(command.stem)' is not part of a burst")
        }

        let result = try session.keepBestOfBurst(command.stem)
        guard case .kept = result else {
            throw CLIError.usage("stem '\(command.stem)' is not part of a burst")
        }
        if !command.dryRun {
            try TriageSessionSupport.save(session, in: loaded)
        }

        if command.json {
            try CLIFormat.printJSON(
                BurstKeepOutput(dryRun: command.dryRun, kept: command.stem, rejected: rejected)
            )
        } else {
            print(command.dryRun ? "Burst keep preview (dry-run)" : "Burst keep applied")
            print("Kept: \(command.stem)")
            print("Rejected: \(rejected.joined(separator: ", "))")
        }
    }
}
