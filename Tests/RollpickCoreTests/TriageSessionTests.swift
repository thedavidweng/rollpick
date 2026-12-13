import Foundation
import Testing

@testable import RollpickCore

struct TriageSessionTests {
    @Test func persistedSessionRoundTripsAndPlainCullReportDecodes() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollpick-triage-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let rubric = makeRubric()
        let base = makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.6)
        let effective = makeEvaluation(stem: "frame-a", verdict: .pick, starRating: 5, weightedScore: 0.6)
        let persisted = PersistedCullSession(
            model: "test-model",
            rubricVersion: rubric.version,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            evaluations: [effective],
            baseEvaluations: [base],
            manualOverrides: ["frame-a": ManualTriageOverride(verdict: .pick, starRating: 5)],
            thresholds: rubric.thresholds,
            rubricFingerprint: "test-fingerprint"
        )

        try SessionReportStore.save(persisted, to: rootURL.appendingPathComponent(SessionReportStore.fileName))
        let reportURL = rootURL.appendingPathComponent(SessionReportStore.fileName)

        #expect(try SessionReportStore.load(url: reportURL) == persisted)
        #expect(try SessionReportStore(libraryURL: rootURL).load(folder: rootURL) == persisted)

        var restored = TriageSession(persisted: persisted, rubric: rubric)
        #expect(restored.evaluationsByStem["frame-a"]?.verdict == .pick)
        #expect(restored.evaluationsByStem["frame-a"]?.starRating == 5)
        try restored.clearOverrides(for: "frame-a")
        #expect(restored.evaluationsByStem["frame-a"] == base)

        let plainReport = CullReport(
            model: "test-model",
            rubricVersion: rubric.version,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            evaluations: [base]
        )
        let plainData = try JSONEncoder().encode(plainReport)
        let decodedPlain = try JSONDecoder().decode(PersistedCullSession.self, from: plainData)
        #expect(decodedPlain.evaluations == [base])
        #expect(decodedPlain.baseEvaluations == nil)
        #expect(decodedPlain.manualOverrides == nil)
        #expect(decodedPlain.thresholds == nil)
        #expect(decodedPlain.rubricFingerprint == nil)
    }

    @Test func verdictAndStarOverridesChangeEffectiveEvaluationOnly() throws {
        let rubric = makeRubric()
        let base = makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.6)
        var session = TriageSession(
            report: CullReport(model: "test-model", rubricVersion: rubric.version, generatedAt: fixedDate(), evaluations: [base]),
            rubric: rubric
        )

        try session.setVerdict(.pick, for: "frame-a")
        try session.setStarRating(4, for: "frame-a")

        #expect(session.baseEvaluationsByStem["frame-a"] == base)
        #expect(session.evaluationsByStem["frame-a"]?.verdict == .pick)
        #expect(session.evaluationsByStem["frame-a"]?.colorLabel == .green)
        #expect(session.evaluationsByStem["frame-a"]?.starRating == 4)

        try session.setStarRating(0, for: "frame-a")
        #expect(session.evaluationsByStem["frame-a"]?.starRating == 0)

        let persisted = try #require(session.makePersistedSession())
        #expect(persisted.evaluations.count == 1)
        #expect(persisted.baseEvaluations == [base])
        #expect(persisted.manualOverrides?["frame-a"] == ManualTriageOverride(verdict: .pick, starRating: 0))
        #expect(persisted.thresholds == rubric.thresholds)
    }

    @Test func aFreshReportKeepsManualMarksForPhotosItCovers() throws {
        let rubric = makeRubric()
        let report = CullReport(
            model: "test-model",
            rubricVersion: rubric.version,
            generatedAt: fixedDate(),
            evaluations: [makeEvaluation(stem: "frame-a", verdict: .pick, starRating: 5, weightedScore: 0.9)]
        )
        let session = TriageSession(
            report: report,
            rubric: rubric,
            manualOverrides: [
                "frame-a": ManualTriageOverride(verdict: .reject),
                "gone": ManualTriageOverride(verdict: .pick),
            ]
        )

        #expect(session.evaluationsByStem["frame-a"]?.verdict == .reject)
        #expect(session.baseEvaluationsByStem["frame-a"]?.verdict == .pick)
        #expect(session.overridesByStem.keys.sorted() == ["frame-a"])
    }

    @Test func thresholdsFitTheMarksAndStayCloseToTheCurrentOnes() throws {
        let rubric = makeRubric()
        let scores = ["reject-me": 0.50, "unmarked": 0.52, "review-me": 0.55, "pick-a": 0.58, "pick-b": 0.60]
        let report = CullReport(
            model: "test-model",
            rubricVersion: rubric.version,
            generatedAt: fixedDate(),
            evaluations: scores.map { makeEvaluation(stem: $0.key, verdict: .review, starRating: 2, weightedScore: $0.value) }
        )
        var session = TriageSession(report: report, rubric: rubric)
        #expect(session.thresholdsFittedToMarks() == nil)
        #expect(!session.canFitThresholdsToMarks)

        try session.setVerdicts(["reject-me": .reject, "review-me": .review, "pick-a": .pick, "pick-b": .pick])
        #expect(session.canFitThresholdsToMarks)
        let fitted = session.fitThresholdsToMarks()
        let fit = try #require(fitted)

        #expect(fit.thresholds.pickMinScore == 0.58)
        #expect(fit.thresholds.reviewMinScore == 0.51)
        #expect(fit.agreeingMarksBefore == 1)
        #expect(fit.agreeingMarks == 4)
        #expect(session.baseEvaluationsByStem["unmarked"]?.verdict == .review)
    }

    @Test func fittingNeverReturnsReviewAbovePickAndIgnoresPlaceholdersAfterRestore() throws {
        let rubric = makeRubric()
        let report = CullReport(
            model: "test-model",
            rubricVersion: rubric.version,
            generatedAt: fixedDate(),
            evaluations: [
                makeEvaluation(stem: "low", verdict: .review, starRating: 2, weightedScore: 0.60),
                makeEvaluation(stem: "high", verdict: .review, starRating: 2, weightedScore: 0.95),
            ]
        )
        var session = TriageSession(report: report, rubric: rubric, stemOrder: ["low", "high", "added-later"])
        session.updateThresholds(hardReject: 0.8, pick: 0.7, review: 0.9)
        try session.setVerdicts(["low": .reject, "high": .pick, "added-later": .review])

        let fit = try #require(session.thresholdsFittedToMarks())
        #expect(fit.thresholds.reviewMinScore <= fit.thresholds.pickMinScore)
        #expect(fit.markCount == 2)

        let restored = TriageSession(persisted: try #require(session.makePersistedSession()), rubric: rubric)
        #expect(restored.thresholdsFittedToMarks()?.markCount == 2)
    }

    @Test func aReportFinishedAfterAThresholdChangeIsClassifiedWithTheNewThresholds() {
        let rubric = makeRubric(pickMinScore: 0.7)
        let lowered = ThresholdPolicy(
            hardRejectThreshold: rubric.thresholds.hardRejectThreshold,
            minConfidence: rubric.thresholds.minConfidence,
            pickMinScore: 0.5,
            reviewMinScore: rubric.thresholds.reviewMinScore,
            starCutoffs: rubric.thresholds.starCutoffs
        )
        let report = CullReport(
            model: "test-model",
            rubricVersion: rubric.version,
            generatedAt: fixedDate(),
            evaluations: [makeEvaluation(stem: "frame-a", verdict: .review, starRating: 3, weightedScore: 0.6)]
        )

        let session = TriageSession(report: report, rubric: rubric, thresholds: lowered)

        #expect(session.evaluationsByStem["frame-a"]?.verdict == .pick)
    }

    @Test func changingThresholdsKeepsPhotosMarkedByHandThatAICullDidNotScore() throws {
        let rubric = makeRubric()
        let report = CullReport(
            model: "test-model",
            rubricVersion: rubric.version,
            generatedAt: fixedDate(),
            evaluations: [makeEvaluation(stem: "scored", verdict: .review, starRating: 3, weightedScore: 0.6)]
        )
        var session = TriageSession(report: report, rubric: rubric, stemOrder: ["scored", "added-later"])
        try session.setVerdict(.pick, for: "added-later")

        session.updateThresholds(hardReject: 0.8, pick: 0.5, review: 0.4)

        #expect(session.evaluationsByStem["added-later"]?.verdict == .pick)
        #expect(session.overridesByStem["added-later"]?.verdict == .pick)
    }

    @Test func aPhotoMissingAnAnswerStaysInReviewWhateverTheThresholds() {
        let base = makeRubric()
        let rubric = RubricConfig(
            version: base.version,
            model: base.model,
            resolution: base.resolution,
            hardGates: [],
            aestheticScores: [
                ScoreQuestionSpec(id: "composition", instructions: "rate it", weight: 1, levels: [
                    ScoreLevelSpec(score: 0, description: "poor"),
                    ScoreLevelSpec(score: 1, description: "good"),
                ]),
                ScoreQuestionSpec(id: "impact", instructions: "rate it", weight: 1, levels: [
                    ScoreLevelSpec(score: 0, description: "poor"),
                    ScoreLevelSpec(score: 1, description: "good"),
                ]),
            ],
            burstComparison: base.burstComparison,
            thresholds: base.thresholds
        )
        let partial = PhotoEvaluation(
            assetID: "partial",
            stem: "partial",
            verdict: .review,
            starRating: 3,
            colorLabel: .yellow,
            gateResults: [:],
            scoreResults: ["composition": 0.9],
            weightedScore: 0.9,
            minConfidence: 0.55,
            isBurstChampion: false,
            evaluatedAt: fixedDate()
        )
        let report = CullReport(model: "test-model", rubricVersion: rubric.version, generatedAt: fixedDate(), evaluations: [partial])

        let reevaluated = DecisionEvaluator().reevaluate(report: report, rubric: rubric, thresholds: rubric.thresholds)

        #expect(reevaluated.evaluations.first?.verdict == .review)
    }

    @Test func editsKeepTheFingerprintOfTheRubricThatScoredTheSession() throws {
        let base = makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.6)
        let persisted = PersistedCullSession(
            model: "test-model",
            rubricVersion: "custom",
            generatedAt: fixedDate(),
            evaluations: [base],
            baseEvaluations: nil,
            manualOverrides: nil,
            thresholds: nil,
            rubricFingerprint: "scored-with-custom-rubric"
        )
        var session = TriageSession(persisted: persisted, rubric: makeRubric())

        try session.setVerdict(.pick, for: "frame-a")
        session.updateThresholds(hardReject: 0.7, pick: 0.5, review: 0.3)

        #expect(session.makePersistedSession()?.rubricFingerprint == "scored-with-custom-rubric")
    }

    @Test func clearingOverridesReturnsToBaseEvaluation() throws {
        let rubric = makeRubric()
        let base = makeEvaluation(stem: "frame-a", verdict: .reject, starRating: 0, weightedScore: 0.2)
        var session = TriageSession(
            report: CullReport(model: "test-model", rubricVersion: rubric.version, generatedAt: fixedDate(), evaluations: [base]),
            rubric: rubric
        )
        try session.setVerdict(.pick, for: "frame-a")
        try session.setStarRating(5, for: "frame-a")

        try session.clearOverrides(for: "frame-a")

        #expect(session.overridesByStem["frame-a"] == nil)
        #expect(session.evaluationsByStem["frame-a"] == base)
    }

    @Test func keepBestOfBurstRejectsSiblingsAndUsesAssetBurstFallback() throws {
        let rubric = makeRubric()
        let evaluations = [
            makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.6, burstGroupID: "burst-1"),
            makeEvaluation(stem: "frame-b", verdict: .review, starRating: 2, weightedScore: 0.6),
            makeEvaluation(stem: "frame-c", verdict: .review, starRating: 2, weightedScore: 0.6),
        ]
        var session = TriageSession(
            report: CullReport(model: "test-model", rubricVersion: rubric.version, generatedAt: fixedDate(), evaluations: evaluations),
            rubric: rubric,
            assetBurstGroupIDs: ["frame-b": "burst-1"]
        )

        let result = try session.keepBestOfBurst("frame-a")

        #expect(result == .kept(rejectedCount: 1))
        #expect(session.evaluationsByStem["frame-a"]?.verdict == .pick)
        #expect(session.evaluationsByStem["frame-b"]?.verdict == .reject)
        #expect(session.evaluationsByStem["frame-c"]?.verdict == .review)
        #expect(try session.keepBestOfBurst("frame-c") == .notInBurst)
    }

    @Test func rethresholdingPreservesManualOverridesAndResetRestoresRubric() throws {
        let rubric = makeRubric(pickMinScore: 0.9)
        let base = makeEvaluation(stem: "frame-a", verdict: .review, starRating: 2, weightedScore: 0.8)
        var session = TriageSession(
            report: CullReport(model: "test-model", rubricVersion: rubric.version, generatedAt: fixedDate(), evaluations: [base]),
            rubric: rubric
        )
        try session.setVerdict(.reject, for: "frame-a")

        session.updateThresholds(hardReject: 0.8, pick: 0.7, review: 0.4, minConfidence: 0.7)

        #expect(session.thresholds.minConfidence == 0.7)
        #expect(session.baseEvaluationsByStem["frame-a"]?.verdict == .pick)
        #expect(session.evaluationsByStem["frame-a"]?.verdict == .reject)
        #expect(session.overridesByStem["frame-a"]?.verdict == .reject)

        try session.clearOverrides(for: "frame-a")
        #expect(session.evaluationsByStem["frame-a"]?.verdict == .pick)

        session.resetThresholds()
        #expect(session.thresholds == rubric.thresholds)
    }

    @Test func unknownStemsThrowClearError() throws {
        var session = TriageSession(rubric: makeRubric(), stemOrder: ["frame-a"])

        do {
            try session.setVerdict(.pick, for: "missing")
            Issue.record("unknown stems must throw")
        } catch TriageSessionError.unknownStem(let stem) {
            #expect(stem == "missing")
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    private func makeRubric(pickMinScore: Double = 0.7) -> RubricConfig {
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
                pickMinScore: pickMinScore,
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
        burstGroupID: String? = nil
    ) -> PhotoEvaluation {
        PhotoEvaluation(
            assetID: stem,
            stem: stem,
            verdict: verdict,
            starRating: starRating,
            colorLabel: verdict == .reject ? .red : .yellow,
            gateResults: [:],
            scoreResults: [:],
            weightedScore: weightedScore,
            minConfidence: 0.55,
            isBurstChampion: false,
            burstGroupID: burstGroupID,
            evaluatedAt: fixedDate()
        )
    }

    private func fixedDate() -> Date {
        Date(timeIntervalSince1970: 1_700_000_000)
    }
}
