import Foundation
import RollpickCore

struct PhotoGridRow: Equatable, Sendable {
    let asset: LogicalAsset
    let evaluation: PhotoEvaluation?

    var burstBadge: String? {
        guard let burstGroupID = evaluation?.burstGroupID ?? asset.burstGroupID else {
            return nil
        }
        let digits = burstGroupID.split(separator: "-").last.map(String.init) ?? burstGroupID
        let label = Int(digits).map { String(format: "B%02d", $0) } ?? "B\(digits)"
        return evaluation?.isBurstChampion == true ? "\(label) ★" : label
    }
}

@MainActor
final class CullSessionStore {
    enum Filter: Int, CaseIterable {
        case all
        case picks
        case review
        case rejects
        case bursts

        var title: String {
            switch self {
            case .all: "All"
            case .picks: "Picks"
            case .review: "Review"
            case .rejects: "Rejects"
            case .bursts: "Bursts"
            }
        }
    }

    struct ManualOverride: Equatable, Sendable {
        var verdict: CullVerdict?
        var starRating: Int?
    }

    let rubric: RubricConfig
    private let evaluator = DecisionEvaluator()

    private(set) var rootURL: URL?
    private(set) var assets: [LogicalAsset] = []
    private(set) var aiReport: CullReport?
    private(set) var currentReport: CullReport?
    private(set) var thresholds: ThresholdPolicy
    private var baseEvaluationsByStem: [String: PhotoEvaluation] = [:]
    private var overridesByStem: [String: ManualOverride] = [:]
    private(set) var evaluationsByStem: [String: PhotoEvaluation] = [:]

    var filter: Filter = .all {
        didSet { notifyIfChanged(oldValue: oldValue) }
    }

    var onChange: (@MainActor () -> Void)?

    init(rubric: RubricConfig) {
        self.rubric = rubric
        self.thresholds = rubric.thresholds
    }

    var rows: [PhotoGridRow] {
        assets.compactMap { asset in
            let evaluation = evaluationsByStem[asset.captureStem]
            switch filter {
            case .all:
                break
            case .picks where evaluation?.verdict != .pick:
                return nil
            case .review where evaluation?.verdict != .review:
                return nil
            case .rejects where evaluation?.verdict != .reject:
                return nil
            case .bursts where evaluation?.burstGroupID ?? asset.burstGroupID == nil:
                return nil
            default:
                break
            }
            return PhotoGridRow(asset: asset, evaluation: evaluation)
        }
    }

    var evaluatedCount: Int {
        evaluationsByStem.count
    }

    var pickCount: Int {
        evaluationsByStem.values.count { $0.verdict == .pick }
    }

    var reviewCount: Int {
        evaluationsByStem.values.count { $0.verdict == .review }
    }

    var rejectCount: Int {
        evaluationsByStem.values.count { $0.verdict == .reject }
    }

    var burstCount: Int {
        assets.count { $0.burstGroupID != nil }
    }

    var evaluatedRowsForOutput: [PhotoEvaluation] {
        assets.compactMap { evaluationsByStem[$0.captureStem] }
    }

    func loadFolder(rootURL: URL, assets: [LogicalAsset]) {
        self.rootURL = rootURL
        self.assets = assets
        aiReport = nil
        currentReport = nil
        baseEvaluationsByStem = [:]
        overridesByStem = [:]
        evaluationsByStem = [:]
        thresholds = rubric.thresholds
        notify()
    }

    func installAIReport(_ report: CullReport) {
        aiReport = report
        currentReport = report
        baseEvaluationsByStem = Dictionary(
            report.evaluations.map { ($0.stem, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        rebuildEffectiveEvaluations()
    }

    func updateThresholds(hardReject: Double, pick: Double, review: Double) {
        thresholds = ThresholdPolicy(
            hardRejectThreshold: hardReject,
            minConfidence: thresholds.minConfidence,
            pickMinScore: pick,
            reviewMinScore: review,
            starCutoffs: thresholds.starCutoffs
        )
        guard let aiReport else {
            notify()
            return
        }
        let reevaluated = evaluator.reevaluate(report: aiReport, rubric: rubric, thresholds: thresholds)
        currentReport = reevaluated
        baseEvaluationsByStem = Dictionary(
            reevaluated.evaluations.map { ($0.stem, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        rebuildEffectiveEvaluations()
    }

    func resetThresholds() {
        updateThresholds(
            hardReject: rubric.thresholds.hardRejectThreshold,
            pick: rubric.thresholds.pickMinScore,
            review: rubric.thresholds.reviewMinScore
        )
    }

    func evaluation(for stem: String) -> PhotoEvaluation? {
        evaluationsByStem[stem]
    }

    func setVerdict(_ verdict: CullVerdict, for stem: String) {
        var override = overridesByStem[stem] ?? ManualOverride()
        override.verdict = verdict
        overridesByStem[stem] = override
        ensureBaseEvaluation(for: stem)
        rebuildEffectiveEvaluations()
    }

    func setStarRating(_ rating: Int, for stem: String) {
        var override = overridesByStem[stem] ?? ManualOverride()
        override.starRating = min(5, max(0, rating))
        overridesByStem[stem] = override
        ensureBaseEvaluation(for: stem)
        rebuildEffectiveEvaluations()
    }

    private func ensureBaseEvaluation(for stem: String) {
        guard baseEvaluationsByStem[stem] == nil, let asset = assets.first(where: { $0.captureStem == stem }) else {
            return
        }
        baseEvaluationsByStem[stem] = PhotoEvaluation(
            assetID: asset.captureStem,
            stem: asset.captureStem,
            verdict: .review,
            starRating: 0,
            colorLabel: .yellow,
            gateResults: [:],
            scoreResults: [:],
            weightedScore: 0,
            minConfidence: 0,
            rejectReasons: ["manual"],
            isBurstChampion: false,
            burstGroupID: asset.burstGroupID,
            evaluatedAt: Date()
        )
    }

    private func rebuildEffectiveEvaluations() {
        var rebuilt: [String: PhotoEvaluation] = [:]
        for (stem, evaluation) in baseEvaluationsByStem {
            rebuilt[stem] = applying(overridesByStem[stem], to: evaluation)
        }
        evaluationsByStem = rebuilt
        notify()
    }

    private func applying(_ override: ManualOverride?, to evaluation: PhotoEvaluation) -> PhotoEvaluation {
        guard let override else {
            return evaluation
        }
        let verdict = override.verdict ?? evaluation.verdict
        let colorLabel: MetadataColorLabel
        switch verdict {
        case .pick: colorLabel = .green
        case .review: colorLabel = .yellow
        case .reject: colorLabel = .red
        }
        return PhotoEvaluation(
            assetID: evaluation.assetID,
            stem: evaluation.stem,
            verdict: verdict,
            starRating: override.starRating ?? evaluation.starRating,
            colorLabel: colorLabel,
            gateResults: evaluation.gateResults,
            scoreResults: evaluation.scoreResults,
            weightedScore: evaluation.weightedScore,
            minConfidence: evaluation.minConfidence,
            rejectReasons: evaluation.rejectReasons,
            isBurstChampion: evaluation.isBurstChampion,
            burstGroupID: evaluation.burstGroupID,
            tokenUsage: evaluation.tokenUsage,
            cachedQuestionCount: evaluation.cachedQuestionCount,
            evaluatedAt: evaluation.evaluatedAt
        )
    }

    private func notifyIfChanged(oldValue: Filter) {
        if oldValue != filter {
            notify()
        }
    }

    private func notify() {
        onChange?()
    }
}
