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

struct ManualTriageOverride: Codable, Equatable, Sendable {
    var verdict: CullVerdict?
    var starRating: Int?

    var isEmpty: Bool {
        verdict == nil && starRating == nil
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

    private(set) var rubric: RubricConfig
    private let evaluator = DecisionEvaluator()

    private(set) var rootURL: URL?
    private(set) var assets: [LogicalAsset] = []
    private(set) var aiReport: CullReport?
    private(set) var currentReport: CullReport?
    private(set) var thresholds: ThresholdPolicy
    private var baseEvaluationsByStem: [String: PhotoEvaluation] = [:]
    private var overridesByStem: [String: ManualTriageOverride] = [:]
    private(set) var evaluationsByStem: [String: PhotoEvaluation] = [:]

    var filter: Filter = .all {
        didSet { notifyIfChanged(oldValue: oldValue) }
    }

    var onChange: (@MainActor () -> Void)?
    var onTriageStateChange: (@MainActor () -> Void)?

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
            case .bursts where (evaluation?.burstGroupID ?? asset.burstGroupID) == nil:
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
        Set(assets.compactMap(\.burstGroupID)).count
    }

    var burstFrameCount: Int {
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

    func replaceRubric(_ newRubric: RubricConfig) {
        guard newRubric != rubric else {
            return
        }
        rubric = newRubric
        thresholds = newRubric.thresholds
        aiReport = nil
        currentReport = nil
        baseEvaluationsByStem = [:]
        overridesByStem = [:]
        evaluationsByStem = [:]
        notify()
    }

    func installAIReport(_ report: CullReport) {
        synchronizeAssetBurstGroups(with: report.evaluations)
        aiReport = report
        currentReport = report
        baseEvaluationsByStem = Dictionary(
            report.evaluations.map { ($0.stem, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        rebuildEffectiveEvaluations()
    }

    @discardableResult
    func installRestoredReport(_ persisted: PersistedCullSession) -> Bool {
        let assetStems = Set(assets.map(\.captureStem))
        let effectiveEvaluations = uniqueEvaluations(persisted.evaluations.filter { assetStems.contains($0.stem) })
        guard !effectiveEvaluations.isEmpty else {
            return false
        }
        let baseEvaluations = uniqueEvaluations(
            (persisted.baseEvaluations ?? effectiveEvaluations).filter { assetStems.contains($0.stem) }
        )

        var restoredOverrides: [String: ManualTriageOverride] = [:]
        for (stem, override) in persisted.manualOverrides ?? [:] where assetStems.contains(stem) && !override.isEmpty {
            restoredOverrides[stem] = override
        }

        synchronizeAssetBurstGroups(with: effectiveEvaluations)
        aiReport = CullReport(
            model: persisted.model,
            rubricVersion: persisted.rubricVersion,
            generatedAt: persisted.generatedAt,
            evaluations: baseEvaluations
        )
        currentReport = CullReport(
            model: persisted.model,
            rubricVersion: persisted.rubricVersion,
            generatedAt: persisted.generatedAt,
            evaluations: effectiveEvaluations
        )
        thresholds = persisted.thresholds ?? rubric.thresholds
        baseEvaluationsByStem = Dictionary(
            baseEvaluations.map { ($0.stem, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        overridesByStem = restoredOverrides
        rebuildEffectiveEvaluations()
        return true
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
        var override = overridesByStem[stem] ?? ManualTriageOverride()
        override.verdict = verdict
        overridesByStem[stem] = override
        ensureBaseEvaluation(for: stem)
        rebuildEffectiveEvaluations()
        onTriageStateChange?()
    }

    func setStarRating(_ rating: Int, for stem: String) {
        var override = overridesByStem[stem] ?? ManualTriageOverride()
        override.starRating = min(5, max(0, rating))
        overridesByStem[stem] = override
        ensureBaseEvaluation(for: stem)
        rebuildEffectiveEvaluations()
        onTriageStateChange?()
    }

    func makePersistedSession() -> PersistedCullSession? {
        let stems = assets.map(\.captureStem)
        let effectiveEvaluations = stems.compactMap { evaluationsByStem[$0] }
        guard !effectiveEvaluations.isEmpty else {
            return nil
        }
        let baseEvaluations = stems.compactMap { baseEvaluationsByStem[$0] }
        let manualOverrides = overridesByStem.reduce(into: [String: ManualTriageOverride]()) { result, pair in
            if evaluationsByStem[pair.key] != nil, !pair.value.isEmpty {
                result[pair.key] = pair.value
            }
        }
        return PersistedCullSession(
            model: currentReport?.model ?? aiReport?.model ?? "manual",
            rubricVersion: currentReport?.rubricVersion ?? aiReport?.rubricVersion ?? rubric.version,
            generatedAt: currentReport?.generatedAt ?? aiReport?.generatedAt ?? Date(),
            evaluations: effectiveEvaluations,
            baseEvaluations: manualOverrides.isEmpty ? nil : baseEvaluations,
            manualOverrides: manualOverrides.isEmpty ? nil : manualOverrides,
            thresholds: thresholds,
            rubricFingerprint: RubricFingerprint.make(for: rubric)
        )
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
        if let currentReport {
            self.currentReport = CullReport(
                model: currentReport.model,
                rubricVersion: currentReport.rubricVersion,
                generatedAt: currentReport.generatedAt,
                evaluations: evaluatedRowsForOutput
            )
        }
        notify()
    }

    private func applying(_ override: ManualTriageOverride?, to evaluation: PhotoEvaluation) -> PhotoEvaluation {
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

    private func synchronizeAssetBurstGroups(with evaluations: [PhotoEvaluation]) {
        let burstByStem = Dictionary(
            evaluations.compactMap { evaluation in
                evaluation.burstGroupID.map { (evaluation.stem, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        guard !burstByStem.isEmpty else {
            return
        }
        assets = assets.map { asset in
            guard let burstGroupID = burstByStem[asset.captureStem], asset.burstGroupID != burstGroupID else {
                return asset
            }
            return LogicalAsset(
                captureStem: asset.captureStem,
                primaryFileURL: asset.primaryFileURL,
                pairedRawFileURLs: asset.pairedRawFileURLs,
                pairedJPEGFileURLs: asset.pairedJPEGFileURLs,
                captureDate: asset.captureDate,
                cameraModel: asset.cameraModel,
                lensModel: asset.lensModel,
                burstGroupID: burstGroupID,
                fileSizeBytes: asset.fileSizeBytes
            )
        }
    }

    private func uniqueEvaluations(_ evaluations: [PhotoEvaluation]) -> [PhotoEvaluation] {
        var seen: Set<String> = []
        return evaluations.filter { seen.insert($0.stem).inserted }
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
