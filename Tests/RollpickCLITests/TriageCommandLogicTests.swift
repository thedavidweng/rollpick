import Foundation
import Testing
import RollpickCore

@testable import RollpickCLIKit

/// Keeps every test off the developer's real session-location setting and library; child tests inherit the task-local store.
struct IsolatedSessionStore: SuiteTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollpick-cli-library-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: library) }
        try await CLISession.$store.withValue(SessionReportStore(location: .photoFolder, libraryURL: library)) {
            try await function()
        }
    }
}

@Suite(IsolatedSessionStore())
struct TriageCommandLogicTests {
    @Test func listRowsFilterManualAndSort() throws {
        let evaluations = [
            makeEvaluation(stem: "frame-b", verdict: .review, starRating: 2, weightedScore: 0.7, burstGroupID: "burst-1", isBurstChampion: true),
            makeEvaluation(stem: "frame-a", verdict: .pick, starRating: 5, weightedScore: 0.9),
            makeEvaluation(stem: "frame-c", verdict: .reject, starRating: 0, weightedScore: 0.2, burstGroupID: "burst-1"),
        ]
        var session = TriageSession(report: makeReport(evaluations), rubric: makeRubric())
        try session.setVerdict(.pick, for: "frame-c")
        let effectiveEvaluations = session.orderedEvaluations

        let scoreRows = CLICommands.listRows(
            evaluations: effectiveEvaluations,
            session: session,
            filter: .all,
            manualOnly: false,
            sort: .score
        )
        #expect(scoreRows.map(\.stem) == ["frame-a", "frame-b", "frame-c"])
        #expect(scoreRows.first?.manual == false)
        #expect(scoreRows.last?.manual == true)

        let burstRows = CLICommands.listRows(
            evaluations: effectiveEvaluations,
            session: session,
            filter: .bursts,
            manualOnly: false,
            sort: .stem
        )
        #expect(burstRows.map(\.stem) == ["frame-b", "frame-c"])
        #expect(burstRows.map(\.isBurstChampion) == [true, false])

        let manualRows = CLICommands.listRows(
            evaluations: effectiveEvaluations,
            session: session,
            filter: .all,
            manualOnly: true,
            sort: nil
        )
        #expect(manualRows.map(\.stem) == ["frame-c"])
    }

    @Test func listRowJSONEncodesMissingBurstGroupAsNull() throws {
        let row = TriageListRow(
            stem: "frame-a",
            verdict: .pick,
            starRating: 4,
            weightedScore: 0.9,
            burstGroupID: nil,
            isBurstChampion: false,
            manual: false,
            rejectReasons: []
        )

        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as? [String: Any]

        #expect(object?.keys.contains("burstGroupID") == true)
        #expect(object?["burstGroupID"] is NSNull)
    }

    @Test func showJSONEncodesMissingOverrideAsNull() throws {
        let evaluation = makeEvaluation(stem: "frame-a", verdict: .pick, starRating: 4, weightedScore: 0.9)
        let output = TriageShowOutput(stem: "frame-a", effective: evaluation, ai: evaluation, manualOverride: nil)

        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(output)) as? [String: Any]

        #expect(object?.keys.contains("override") == true)
        #expect(object?["override"] is NSNull)
    }

    @Test func markWritesAllStemsAtomicallyAndFolderInputResolvesSessionReport() throws {
        let rootURL = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let base = [
            makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.6),
            makeEvaluation(stem: "frame-b", verdict: .review, starRating: 2, weightedScore: 0.5),
        ]
        try writeSession(rootURL: rootURL, baseEvaluations: base)
        let parsed = try RollpickCommand.parseAsRoot([
            "mark", rootURL.path, "frame-a", "frame-b", "--verdict", "reject", "--stars", "1",
        ])
        let command = try #require(parsed as? MarkCommand)
        try CLICommands.mark(command)

        let saved = try SessionReportStore.load(url: rootURL.appendingPathComponent(SessionReportStore.fileName))
        #expect(saved.manualOverrides?["frame-a"] == ManualTriageOverride(verdict: .reject, starRating: 1))
        #expect(saved.manualOverrides?["frame-b"] == ManualTriageOverride(verdict: .reject, starRating: 1))
        #expect(saved.evaluations.map(\.verdict) == [.reject, .reject])
        #expect(saved.baseEvaluations?.map(\.verdict) == [.review, .review])

        let badParsed = try RollpickCommand.parseAsRoot([
            "mark", rootURL.path, "frame-a", "missing", "--verdict", "pick",
        ])
        let badCommand = try #require(badParsed as? MarkCommand)
        do {
            try CLICommands.mark(badCommand)
            Issue.record("unknown stems must fail")
        } catch let CLIError.usage(message) {
            #expect(message.contains("missing"))
        }
        #expect(try SessionReportStore.load(url: rootURL.appendingPathComponent(SessionReportStore.fileName)) == saved)
    }

    @Test func libraryLocationResolvesFolderInputAndApplyNeedsTheFolder() throws {
        let rootURL = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let store = SessionReportStore(location: .library, libraryURL: rootURL.appendingPathComponent("Library"))
        try CLISession.$store.withValue(store) {
            let base = [makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.6)]
            try writeSession(rootURL: rootURL, baseEvaluations: base)
            let parsed = try RollpickCommand.parseAsRoot(["mark", rootURL.path, "frame-a", "--verdict", "pick"])
            try CLICommands.mark(try #require(parsed as? MarkCommand))
            // The mark moved the session from the photo folder into the library.
            let folderCopy = rootURL.appendingPathComponent(SessionReportStore.fileName)
            let libraryFile = store.sessionURL(for: rootURL)
            #expect(!FileManager.default.fileExists(atPath: folderCopy.path))
            #expect(TriageSessionSupport.reportURL(for: rootURL.path).path == libraryFile.path)
            #expect(try SessionReportStore.load(url: libraryFile).manualOverrides?["frame-a"]?.verdict == .pick)

            try SessionReportStore.save(SessionReportStore.load(url: libraryFile), to: folderCopy)
            #expect(try TriageSessionSupport.photoFolder(for: folderCopy.path).path == rootURL.path)
            #expect(throws: CLIError.self) {
                try TriageSessionSupport.photoFolder(for: libraryFile.path)
            }
        }
    }

    @Test func burstKeepWritesOverridesAndDryRunDoesNotWrite() throws {
        let rootURL = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let base = [
            makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.8, burstGroupID: "burst-1", isBurstChampion: true),
            makeEvaluation(stem: "frame-b", verdict: .review, starRating: 2, weightedScore: 0.7, burstGroupID: "burst-1"),
            makeEvaluation(stem: "frame-c", verdict: .pick, starRating: 4, weightedScore: 0.9),
        ]
        try writeSession(rootURL: rootURL, baseEvaluations: base)
        let reportURL = rootURL.appendingPathComponent(SessionReportStore.fileName)
        let original = try SessionReportStore.load(url: reportURL)

        let dryParsed = try RollpickCommand.parseAsRoot(["burst", "keep", rootURL.path, "frame-b", "--dry-run"])
        try CLICommands.burstKeep(try #require(dryParsed as? BurstKeepCommand))
        #expect(try SessionReportStore.load(url: reportURL) == original)

        let parsed = try RollpickCommand.parseAsRoot(["burst", "keep", rootURL.path, "frame-b"])
        try CLICommands.burstKeep(try #require(parsed as? BurstKeepCommand))
        let saved = try SessionReportStore.load(url: reportURL)
        #expect(saved.manualOverrides?["frame-b"]?.verdict == .pick)
        #expect(saved.manualOverrides?["frame-a"]?.verdict == .reject)
        #expect(saved.manualOverrides?["frame-c"] == nil)
    }

    @Test func burstKeepRejectsStemOutsideBurstAsUsageError() throws {
        let rootURL = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try writeSession(
            rootURL: rootURL,
            baseEvaluations: [makeEvaluation(stem: "frame-a", verdict: .pick, starRating: 4, weightedScore: 0.9)]
        )
        let parsed = try RollpickCommand.parseAsRoot(["burst", "keep", rootURL.path, "frame-a"])
        let command = try #require(parsed as? BurstKeepCommand)

        do {
            try CLICommands.burstKeep(command)
            Issue.record("a frame outside a burst must fail")
        } catch let CLIError.usage(message) {
            #expect(message.contains("not part of a burst"))
        }
    }

    @Test func reportThresholdsPreserveManualOverridesAndResetReturnsToRubric() throws {
        let rootURL = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let base = makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.8)
        let effective = makeEvaluation(stem: "frame-a", verdict: .reject, starRating: 0, weightedScore: 0.8)
        try writeSession(
            rootURL: rootURL,
            baseEvaluations: [base],
            effectiveEvaluations: [effective],
            overrides: ["frame-a": ManualTriageOverride(verdict: .reject, starRating: 0)]
        )
        let reportURL = rootURL.appendingPathComponent(SessionReportStore.fileName)

        let parsed = try RollpickCommand.parseAsRoot(["report", rootURL.path, "--pick-min", "0.7", "--write"])
        try CLICommands.report(try #require(parsed as? ReportCommand))

        var saved = try SessionReportStore.load(url: reportURL)
        #expect(saved.thresholds?.pickMinScore == 0.7)
        #expect(saved.manualOverrides?["frame-a"] == ManualTriageOverride(verdict: .reject, starRating: 0))
        #expect(saved.baseEvaluations?.first?.verdict == .pick)
        #expect(saved.evaluations.first?.verdict == .reject)
        #expect(saved.evaluations.first?.starRating == 0)

        let resetParsed = try RollpickCommand.parseAsRoot(["report", rootURL.path, "--reset", "--write"])
        try CLICommands.report(try #require(resetParsed as? ReportCommand))
        saved = try SessionReportStore.load(url: reportURL)
        #expect(saved.thresholds?.pickMinScore == 0.62)
        #expect(saved.manualOverrides?["frame-a"]?.verdict == .reject)
    }

    @Test func reportRefusesToRescoreWithAnotherRubric() throws {
        let rootURL = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try writeSession(
            rootURL: rootURL,
            baseEvaluations: [makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.6)],
            rubricFingerprint: "scored-with-another-rubric"
        )
        let parsed = try RollpickCommand.parseAsRoot(["report", rootURL.path, "--pick-min", "0.5", "--write"])
        #expect(throws: CLIError.self) {
            try CLICommands.report(try #require(parsed as? ReportCommand))
        }
    }

    @Test func reportReevaluatesEvenWithoutThresholdOptions() throws {
        let rootURL = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try writeSession(
            rootURL: rootURL,
            baseEvaluations: [makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.8)]
        )
        let parsed = try RollpickCommand.parseAsRoot(["report", rootURL.path, "--write"])

        try CLICommands.report(try #require(parsed as? ReportCommand))

        let saved = try SessionReportStore.load(url: rootURL.appendingPathComponent(SessionReportStore.fileName))
        #expect(saved.evaluations.first?.verdict == .pick)
    }

    @Test func reportAcceptsAndWritesAnEmptySession() throws {
        let rootURL = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try writeSession(rootURL: rootURL, baseEvaluations: [])
        let parsed = try RollpickCommand.parseAsRoot(["report", rootURL.path, "--pick-min", "0.7", "--write"])

        try CLICommands.report(try #require(parsed as? ReportCommand))

        let saved = try SessionReportStore.load(url: rootURL.appendingPathComponent(SessionReportStore.fileName))
        #expect(saved.evaluations.isEmpty)
        #expect(saved.thresholds?.pickMinScore == 0.7)
    }

    @Test func applyReportLoaderUsesEffectiveEvaluationsFromPersistedSession() throws {
        let rootURL = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let base = makeEvaluation(stem: "frame-a", verdict: .pick, starRating: 4, weightedScore: 0.8)
        let effective = makeEvaluation(stem: "frame-a", verdict: .reject, starRating: 0, weightedScore: 0.8)
        try writeSession(
            rootURL: rootURL,
            baseEvaluations: [base],
            effectiveEvaluations: [effective],
            overrides: ["frame-a": ManualTriageOverride(verdict: .reject, starRating: 0)]
        )

        let report = try CLICommands.loadReport(at: rootURL.appendingPathComponent(SessionReportStore.fileName))

        #expect(report.evaluations.first?.verdict == .reject)
        #expect(report.evaluations.first?.starRating == 0)
    }

    private func makeTempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("rollpick-cli-triage-test-\(UUID().uuidString)", isDirectory: true)
    }

    private func writeSession(
        rootURL: URL,
        baseEvaluations: [PhotoEvaluation],
        effectiveEvaluations: [PhotoEvaluation]? = nil,
        overrides: [String: ManualTriageOverride]? = nil,
        rubricFingerprint: String? = nil
    ) throws {
        let rubric = makeRubric()
        try SessionReportStore.save(
            PersistedCullSession(
                model: "test-model",
                rubricVersion: rubric.version,
                generatedAt: fixedDate(),
                evaluations: effectiveEvaluations ?? baseEvaluations,
                baseEvaluations: overrides == nil ? nil : baseEvaluations,
                manualOverrides: overrides,
                thresholds: rubric.thresholds,
                rubricFingerprint: try rubricFingerprint ?? RubricFingerprint.make(for: RubricResolver.load(path: nil))
            ),
            to: rootURL.appendingPathComponent(SessionReportStore.fileName)
        )
    }

    private func makeReport(_ evaluations: [PhotoEvaluation]) -> CullReport {
        CullReport(model: "test-model", rubricVersion: "test-rubric", generatedAt: fixedDate(), evaluations: evaluations)
    }

    private func makeRubric() -> RubricConfig {
        RubricConfig(
            version: "test-rubric",
            model: "test-model",
            resolution: .high,
            hardGates: [],
            aestheticScores: [],
            burstComparison: ChoiceQuestionSpec(
                id: "burst",
                instructions: "choose the best frame",
                minimumFrames: 2,
                maximumFrames: 6,
                tieBreakers: []
            ),
            thresholds: ThresholdPolicy(
                hardRejectThreshold: 0.8,
                minConfidence: 0.55,
                pickMinScore: 0.7,
                reviewMinScore: 0.4,
                starCutoffs: StarRatingCutoffs(one: 0.2, two: 0.4, three: 0.6, four: 0.8, five: 0.95)
            )
        )
    }

    private func makeEvaluation(
        stem: String,
        verdict: CullVerdict,
        starRating: Int,
        weightedScore: Double,
        burstGroupID: String? = nil,
        isBurstChampion: Bool = false
    ) -> PhotoEvaluation {
        // Every answer of the default rubric, so re-evaluation treats the photo as fully scored.
        let rubric = try! RubricResolver.load(path: nil)
        return PhotoEvaluation(
            assetID: stem,
            stem: stem,
            verdict: verdict,
            starRating: starRating,
            colorLabel: verdict == .reject ? .red : (verdict == .pick ? .green : .yellow),
            gateResults: Dictionary(uniqueKeysWithValues: rubric.hardGates.map { ($0.id, 0.0) }),
            scoreResults: Dictionary(uniqueKeysWithValues: rubric.aestheticScores.map { ($0.id, weightedScore) }),
            weightedScore: weightedScore,
            minConfidence: 0.55,
            rejectReasons: verdict == .reject ? ["low_score"] : [],
            isBurstChampion: isBurstChampion,
            burstGroupID: burstGroupID,
            evaluatedAt: fixedDate()
        )
    }

    private func fixedDate() -> Date {
        Date(timeIntervalSince1970: 1_700_000_000)
    }
}
