import Foundation
import RollpickCore

struct PhotoGridRow: Equatable, Sendable {
    let asset: LogicalAsset
    let evaluation: PhotoEvaluation?

    var burstGroupID: String? {
        evaluation?.burstGroupID ?? asset.burstGroupID
    }

    var burstBadge: String? {
        guard let burstGroupID else {
            return nil
        }
        let digits = burstGroupID.split(separator: "-").last.map(String.init) ?? burstGroupID
        let label = "Burst \(Int(digits).map(String.init) ?? digits)"
        return evaluation?.isBurstChampion == true ? "\(label) · Best" : label
    }
}

struct ManualTriageOverride: Codable, Equatable, Sendable {
    var verdict: CullVerdict?
    var starRating: Int?

    var isEmpty: Bool {
        verdict == nil && starRating == nil
    }
}

private struct TriageSnapshot: Sendable {
    let rubric: RubricConfig
    let customRubricPath: String?
    let thresholds: ThresholdPolicy
    let aiReport: CullReport?
    let currentReport: CullReport?
    let baseEvaluationsByStem: [String: PhotoEvaluation]
    let overridesByStem: [String: ManualTriageOverride]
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

    enum BurstKeepResult: Equatable {
        case notInBurst
        case kept(rejectedCount: Int)
    }

    private(set) var rubric: RubricConfig
    private(set) var customRubricPath: String?
    private let evaluator = DecisionEvaluator()
    /// Every triage, threshold, and rubric change registers a snapshot here so it can be undone.
    var undoManager: UndoManager?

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

    init(rubric: RubricConfig, customRubricPath: String? = nil) {
        self.rubric = rubric
        self.customRubricPath = customRubricPath
        self.thresholds = rubric.thresholds
    }

    var rubricDisplayName: String {
        RubricSettingsStore.displayName(
            fileName: customRubricPath.map { URL(fileURLWithPath: $0).lastPathComponent },
            version: rubric.version
        )
    }

    var hasAIReport: Bool {
        aiReport != nil
    }

    func count(for filter: Filter) -> Int {
        switch filter {
        case .all: assets.count
        case .picks: pickCount
        case .review: reviewCount
        case .rejects: rejectCount
        case .bursts: burstFrameCount
        }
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
        undoManager?.removeAllActions()
        notify()
    }

    func replaceRubric(_ newRubric: RubricConfig, customPath: String?) {
        guard newRubric != rubric || customPath != customRubricPath else {
            return
        }
        registerUndo("Change Rubric")
        rubric = newRubric
        customRubricPath = customPath
        RubricSettingsStore.customRubricPath = customPath
        thresholds = newRubric.thresholds
        aiReport = nil
        currentReport = nil
        baseEvaluationsByStem = [:]
        overridesByStem = [:]
        evaluationsByStem = [:]
        notify()
    }

    func installAIReport(_ report: CullReport) {
        undoManager?.removeAllActions()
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

        undoManager?.removeAllActions()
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

    /// Pass `registersUndo: false` while a slider drag is in progress; call `registerThresholdUndoPoint()` once when it starts.
    func updateThresholds(hardReject: Double, pick: Double, review: Double, registersUndo: Bool = true) {
        if registersUndo {
            registerThresholdUndoPoint()
        }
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

    func registerThresholdUndoPoint() {
        registerUndo("Change Thresholds")
    }

    func resetThresholds() {
        registerUndo("Reset Thresholds")
        updateThresholds(
            hardReject: rubric.thresholds.hardRejectThreshold,
            pick: rubric.thresholds.pickMinScore,
            review: rubric.thresholds.reviewMinScore,
            registersUndo: false
        )
    }

    var thresholdsMatchRubric: Bool {
        thresholds.hardRejectThreshold == rubric.thresholds.hardRejectThreshold
            && thresholds.pickMinScore == rubric.thresholds.pickMinScore
            && thresholds.reviewMinScore == rubric.thresholds.reviewMinScore
    }

    func evaluation(for stem: String) -> PhotoEvaluation? {
        evaluationsByStem[stem]
    }

    func setVerdict(_ verdict: CullVerdict, for stem: String) {
        setVerdicts([stem: verdict], actionName: "Mark as \(verdict.title)")
    }

    func setVerdicts(_ verdicts: [String: CullVerdict], actionName: String) {
        guard !verdicts.isEmpty else {
            return
        }
        registerUndo(actionName)
        for (stem, verdict) in verdicts {
            var override = overridesByStem[stem] ?? ManualTriageOverride()
            override.verdict = verdict
            overridesByStem[stem] = override
            ensureBaseEvaluation(for: stem)
        }
        rebuildEffectiveEvaluations()
        onTriageStateChange?()
    }

    func count(forBurstOf row: PhotoGridRow) -> Int {
        guard let burstGroupID = row.burstGroupID else {
            return 0
        }
        return assets.count { (evaluationsByStem[$0.captureStem]?.burstGroupID ?? $0.burstGroupID) == burstGroupID }
    }

    /// Picks `stem` and rejects every other frame of its burst in one undoable step.
    func keepBestOfBurst(_ stem: String) -> BurstKeepResult {
        guard let burstGroupID = evaluationsByStem[stem]?.burstGroupID
            ?? assets.first(where: { $0.captureStem == stem })?.burstGroupID
        else {
            return .notInBurst
        }
        let others = assets.filter {
            $0.captureStem != stem && (evaluationsByStem[$0.captureStem]?.burstGroupID ?? $0.burstGroupID) == burstGroupID
        }
        guard !others.isEmpty else {
            return .notInBurst
        }
        var verdicts = Dictionary(uniqueKeysWithValues: others.map { ($0.captureStem, CullVerdict.reject) })
        verdicts[stem] = .pick
        setVerdicts(verdicts, actionName: "Keep Best of Burst")
        return .kept(rejectedCount: others.count)
    }

    func setStarRating(_ rating: Int, for stem: String) {
        registerUndo(rating == 0 ? "Clear Rating" : "Rate \(rating) Stars")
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

    private func registerUndo(_ actionName: String) {
        guard let undoManager else {
            return
        }
        let snapshot = TriageSnapshot(
            rubric: rubric,
            customRubricPath: customRubricPath,
            thresholds: thresholds,
            aiReport: aiReport,
            currentReport: currentReport,
            baseEvaluationsByStem: baseEvaluationsByStem,
            overridesByStem: overridesByStem
        )
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                store.restore(snapshot, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    private func restore(_ snapshot: TriageSnapshot, actionName: String) {
        registerUndo(actionName)
        rubric = snapshot.rubric
        if customRubricPath != snapshot.customRubricPath {
            customRubricPath = snapshot.customRubricPath
            RubricSettingsStore.customRubricPath = snapshot.customRubricPath
        }
        thresholds = snapshot.thresholds
        aiReport = snapshot.aiReport
        currentReport = snapshot.currentReport
        baseEvaluationsByStem = snapshot.baseEvaluationsByStem
        overridesByStem = snapshot.overridesByStem
        rebuildEffectiveEvaluations()
        onTriageStateChange?()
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

extension CullVerdict {
    var title: String {
        switch self {
        case .pick: "Pick"
        case .review: "Review"
        case .reject: "Reject"
        }
    }
}
