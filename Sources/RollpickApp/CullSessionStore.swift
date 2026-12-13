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

private struct TriageSnapshot: Sendable {
    let customRubricPath: String?
    let session: TriageSession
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

    typealias BurstKeepResult = TriageSession.BurstKeepResult

    private var session: TriageSession
    private(set) var customRubricPath: String?
    /// Every triage, threshold, and rubric change registers a snapshot here so it can be undone.
    var undoManager: UndoManager?

    private(set) var rootURL: URL?
    private(set) var assets: [LogicalAsset] = []

    var filter: Filter = .all {
        didSet { notifyIfChanged(oldValue: oldValue) }
    }

    var onChange: (@MainActor () -> Void)?
    var onTriageStateChange: (@MainActor () -> Void)?

    init(rubric: RubricConfig, customRubricPath: String? = nil) {
        self.session = TriageSession(rubric: rubric)
        self.customRubricPath = customRubricPath
    }

    var rubric: RubricConfig {
        session.rubric
    }

    var thresholds: ThresholdPolicy {
        session.thresholds
    }

    private var evaluationsByStem: [String: PhotoEvaluation] {
        session.evaluationsByStem
    }

    var rubricDisplayName: String {
        RubricSettingsStore.displayName(
            fileName: customRubricPath.map { URL(fileURLWithPath: $0).lastPathComponent },
            version: rubric.version
        )
    }

    var hasAIReport: Bool {
        session.hasReport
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
        session = TriageSession(
            rubric: rubric,
            stemOrder: assets.map(\.captureStem),
            assetBurstGroupIDs: burstGroupIDsByStem()
        )
        undoManager?.removeAllActions()
        notify()
    }

    func replaceRubric(_ newRubric: RubricConfig, customPath: String?) {
        guard newRubric != rubric || customPath != customRubricPath else {
            return
        }
        registerUndo("Change Rubric")
        customRubricPath = customPath
        RubricSettingsStore.customRubricPath = customPath
        session = TriageSession(
            rubric: newRubric,
            stemOrder: assets.map(\.captureStem),
            assetBurstGroupIDs: burstGroupIDsByStem()
        )
        notify()
    }

    func installAIReport(_ report: CullReport) {
        undoManager?.removeAllActions()
        synchronizeAssetBurstGroups(with: report.evaluations)
        session = TriageSession(
            report: report,
            rubric: rubric,
            thresholds: session.thresholds,
            stemOrder: assets.map(\.captureStem),
            assetBurstGroupIDs: burstGroupIDsByStem(),
            manualOverrides: session.overridesByStem
        )
        notify()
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
        let filteredPersisted = PersistedCullSession(
            model: persisted.model,
            rubricVersion: persisted.rubricVersion,
            generatedAt: persisted.generatedAt,
            evaluations: effectiveEvaluations,
            baseEvaluations: baseEvaluations,
            manualOverrides: restoredOverrides.isEmpty ? nil : restoredOverrides,
            thresholds: persisted.thresholds,
            rubricFingerprint: persisted.rubricFingerprint
        )
        session = TriageSession(
            persisted: filteredPersisted,
            rubric: rubric,
            stemOrder: assets.map(\.captureStem),
            assetBurstGroupIDs: burstGroupIDsByStem()
        )
        notify()
        return true
    }

    /// Pass `registersUndo: false` while a slider drag is in progress; call `registerThresholdUndoPoint()` once when it starts.
    func updateThresholds(hardReject: Double, pick: Double, review: Double, registersUndo: Bool = true) {
        if registersUndo {
            registerThresholdUndoPoint()
        }
        session.updateThresholds(hardReject: hardReject, pick: pick, review: review)
        notify()
        onTriageStateChange?()
    }

    func registerThresholdUndoPoint() {
        registerUndo("Change Thresholds")
    }

    func resetThresholds() {
        registerUndo("Reset Thresholds")
        session.resetThresholds()
        notify()
        onTriageStateChange?()
    }

    var canFitThresholdsToMarks: Bool {
        let marks = session.overridesByStem.values.compactMap(\.verdict)
        return hasAIReport && marks.contains(.pick) && marks.contains { $0 != .pick }
    }

    func fitThresholdsToMarks() -> ThresholdFit? {
        guard let fit = session.thresholdsFittedToMarks() else {
            return nil
        }
        registerUndo("Fit Thresholds to Marks")
        session.updateThresholds(
            hardReject: fit.thresholds.hardRejectThreshold,
            pick: fit.thresholds.pickMinScore,
            review: fit.thresholds.reviewMinScore
        )
        notify()
        onTriageStateChange?()
        return fit
    }

    var thresholdsMatchRubric: Bool {
        thresholds == rubric.thresholds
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
        try! session.setVerdicts(verdicts)
        notify()
        onTriageStateChange?()
    }

    func count(forBurstOf row: PhotoGridRow) -> Int {
        guard let burstGroupID = row.burstGroupID else {
            return 0
        }
        return assets.count { (evaluationsByStem[$0.captureStem]?.burstGroupID ?? $0.burstGroupID) == burstGroupID }
    }

    /// Whether AI Cull chose a best frame for the burst `row` belongs to.
    func burstHasChampion(_ row: PhotoGridRow) -> Bool {
        guard let burstGroupID = row.burstGroupID else {
            return false
        }
        return evaluationsByStem.values.contains { $0.burstGroupID == burstGroupID && $0.isBurstChampion }
    }

    /// Picks `stem` and rejects every other frame of its burst in one undoable step.
    func keepBestOfBurst(_ stem: String) -> BurstKeepResult {
        var updatedSession = session
        let result = try! updatedSession.keepBestOfBurst(stem)
        guard case .kept = result else {
            return result
        }
        registerUndo("Keep Best of Burst")
        session = updatedSession
        notify()
        onTriageStateChange?()
        return result
    }

    func setStarRating(_ rating: Int, for stem: String) {
        registerUndo(rating == 0 ? "Clear Rating" : "Rate \(rating) Stars")
        try! session.setStarRating(rating, for: stem)
        notify()
        onTriageStateChange?()
    }

    func makePersistedSession() -> PersistedCullSession? {
        session.makePersistedSession()
    }

    private func registerUndo(_ actionName: String) {
        guard let undoManager else {
            return
        }
        let snapshot = TriageSnapshot(
            customRubricPath: customRubricPath,
            session: session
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
        if customRubricPath != snapshot.customRubricPath {
            customRubricPath = snapshot.customRubricPath
            RubricSettingsStore.customRubricPath = snapshot.customRubricPath
        }
        session = snapshot.session
        notify()
        onTriageStateChange?()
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

    private func burstGroupIDsByStem() -> [String: String] {
        var result: [String: String] = [:]
        for asset in assets {
            if let burstGroupID = asset.burstGroupID {
                result[asset.captureStem] = burstGroupID
            }
        }
        return result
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
