import Foundation

public enum TriageSessionError: Error, Equatable, Sendable, LocalizedError {
    case unknownStem(String)

    public var errorDescription: String? {
        switch self {
        case let .unknownStem(stem):
            "unknown photo stem '\(stem)'"
        }
    }
}

public struct TriageSession: Equatable, Sendable {
    public enum BurstKeepResult: Equatable, Sendable {
        case notInBurst
        case kept(rejectedCount: Int)
    }

    public let rubric: RubricConfig
    public private(set) var thresholds: ThresholdPolicy
    public private(set) var baseEvaluationsByStem: [String: PhotoEvaluation] = [:]
    public private(set) var overridesByStem: [String: ManualTriageOverride] = [:]
    public private(set) var evaluationsByStem: [String: PhotoEvaluation] = [:]

    private var stemOrder: [String]
    private var knownStems: Set<String>
    private var assetBurstGroupIDs: [String: String]
    private var sourceReport: CullReport?
    /// Fingerprint of the rubric the stored scores came from; edits and threshold changes keep it.
    public private(set) var scoredRubricFingerprint: String?

    public init(
        rubric: RubricConfig,
        stemOrder: [String] = [],
        assetBurstGroupIDs: [String: String] = [:]
    ) {
        let orderedStems = Self.uniqueStems(stemOrder)
        self.rubric = rubric
        self.thresholds = rubric.thresholds
        self.stemOrder = orderedStems
        self.knownStems = Set(orderedStems)
        self.assetBurstGroupIDs = assetBurstGroupIDs
    }

    /// A session for a fresh AI report. `manualOverrides` carries the user's marks across a re-cull; marks for
    /// photos the report doesn't cover are dropped.
    public init(
        report: CullReport,
        rubric: RubricConfig,
        thresholds: ThresholdPolicy? = nil,
        stemOrder: [String] = [],
        assetBurstGroupIDs: [String: String] = [:],
        manualOverrides: [String: ManualTriageOverride] = [:]
    ) {
        self.init(rubric: rubric, stemOrder: stemOrder, assetBurstGroupIDs: assetBurstGroupIDs)
        let evaluations = Self.uniqueEvaluations(report.evaluations)
        self.thresholds = thresholds ?? rubric.thresholds
        self.stemOrder = Self.mergedStemOrder(stemOrder, additionalStems: evaluations.map(\.stem))
        self.knownStems.formUnion(self.stemOrder)
        self.sourceReport = report
        self.baseEvaluationsByStem = Dictionary(
            evaluations.map { ($0.stem, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.overridesByStem = manualOverrides.filter { baseEvaluationsByStem[$0.key] != nil && !$0.value.isEmpty }
        rebuildEffectiveEvaluations()
    }

    public init(
        persisted: PersistedCullSession,
        rubric: RubricConfig,
        stemOrder: [String] = [],
        assetBurstGroupIDs: [String: String] = [:]
    ) {
        self.init(rubric: rubric, stemOrder: stemOrder, assetBurstGroupIDs: assetBurstGroupIDs)
        let effectiveEvaluations = Self.uniqueEvaluations(persisted.evaluations)
        let baseEvaluations = Self.uniqueEvaluations(persisted.baseEvaluations ?? effectiveEvaluations)
        self.thresholds = persisted.thresholds ?? rubric.thresholds
        self.stemOrder = Self.mergedStemOrder(
            stemOrder,
            additionalStems: effectiveEvaluations.map(\.stem) + baseEvaluations.map(\.stem)
        )
        self.knownStems.formUnion(self.stemOrder)
        self.scoredRubricFingerprint = persisted.rubricFingerprint
        self.sourceReport = CullReport(
            model: persisted.model,
            rubricVersion: persisted.rubricVersion,
            generatedAt: persisted.generatedAt,
            evaluations: baseEvaluations
        )
        self.baseEvaluationsByStem = Dictionary(
            baseEvaluations.map { ($0.stem, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.overridesByStem = (persisted.manualOverrides ?? [:]).reduce(into: [:]) { result, pair in
            if self.baseEvaluationsByStem[pair.key] != nil, !pair.value.isEmpty {
                result[pair.key] = pair.value
            }
        }
        rebuildEffectiveEvaluations()
    }

    public var hasReport: Bool {
        sourceReport != nil
    }

    public var orderedEvaluations: [PhotoEvaluation] {
        stemOrder.compactMap { evaluationsByStem[$0] }
    }

    public mutating func setVerdict(_ verdict: CullVerdict, for stem: String) throws {
        try setVerdicts([stem: verdict])
    }

    public mutating func setVerdicts(_ verdicts: [String: CullVerdict]) throws {
        guard !verdicts.isEmpty else {
            return
        }
        try validateKnownStems(Array(verdicts.keys))
        for (stem, verdict) in verdicts {
            var override = overridesByStem[stem] ?? ManualTriageOverride()
            override.verdict = verdict
            overridesByStem[stem] = override
            ensureBaseEvaluation(for: stem)
        }
        rebuildEffectiveEvaluations()
    }

    public mutating func clearOverrides(for stem: String) throws {
        try validateKnownStems([stem])
        if overridesByStem.removeValue(forKey: stem) != nil {
            rebuildEffectiveEvaluations()
        }
    }

    public mutating func setStarRating(_ rating: Int, for stem: String) throws {
        try validateKnownStems([stem])
        var override = overridesByStem[stem] ?? ManualTriageOverride()
        override.starRating = min(5, max(0, rating))
        overridesByStem[stem] = override
        ensureBaseEvaluation(for: stem)
        rebuildEffectiveEvaluations()
    }

    /// Picks `stem` and rejects every other frame of its burst.
    @discardableResult
    public mutating func keepBestOfBurst(_ stem: String) throws -> BurstKeepResult {
        try validateKnownStems([stem])
        guard let groupID = burstGroupID(for: stem) else {
            return .notInBurst
        }
        let others = stemOrder.filter {
            $0 != stem && burstGroupID(for: $0) == groupID
        }
        guard !others.isEmpty else {
            return .notInBurst
        }
        var verdicts = Dictionary(uniqueKeysWithValues: others.map { ($0, CullVerdict.reject) }) as [String: CullVerdict]
        verdicts[stem] = .pick
        try setVerdicts(verdicts)
        return .kept(rejectedCount: others.count)
    }

    public mutating func updateThresholds(
        hardReject: Double,
        pick: Double,
        review: Double,
        minConfidence: Double? = nil
    ) {
        applyThresholds(
            ThresholdPolicy(
                hardRejectThreshold: hardReject,
                minConfidence: minConfidence ?? thresholds.minConfidence,
                pickMinScore: pick,
                reviewMinScore: review,
                starCutoffs: thresholds.starCutoffs
            )
        )
    }

    public mutating func resetThresholds() {
        applyThresholds(rubric.thresholds)
    }

    public func makePersistedSession() -> PersistedCullSession? {
        let effectiveEvaluations = orderedEvaluations
        guard !effectiveEvaluations.isEmpty else {
            return nil
        }
        let baseEvaluations = stemOrder.compactMap { baseEvaluationsByStem[$0] }
        let manualOverrides = overridesByStem.reduce(into: [String: ManualTriageOverride]()) { result, pair in
            if evaluationsByStem[pair.key] != nil, !pair.value.isEmpty {
                result[pair.key] = pair.value
            }
        }
        return PersistedCullSession(
            model: sourceReport?.model ?? "manual",
            rubricVersion: sourceReport?.rubricVersion ?? rubric.version,
            generatedAt: sourceReport?.generatedAt ?? Date(),
            evaluations: effectiveEvaluations,
            baseEvaluations: manualOverrides.isEmpty ? nil : baseEvaluations,
            manualOverrides: manualOverrides.isEmpty ? nil : manualOverrides,
            thresholds: thresholds,
            rubricFingerprint: scoredRubricFingerprint ?? RubricFingerprint.make(for: rubric)
        )
    }

    private mutating func applyThresholds(_ policy: ThresholdPolicy) {
        thresholds = policy
        guard let sourceReport else {
            return
        }
        let reevaluated = DecisionEvaluator().reevaluate(report: sourceReport, rubric: rubric, thresholds: policy)
        let evaluations = Self.uniqueEvaluations(reevaluated.evaluations)
        baseEvaluationsByStem = Dictionary(
            evaluations.map { ($0.stem, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        rebuildEffectiveEvaluations()
    }

    private func burstGroupID(for stem: String) -> String? {
        evaluationsByStem[stem]?.burstGroupID ?? assetBurstGroupIDs[stem]
    }

    private func validateKnownStems(_ stems: [String]) throws {
        for stem in stems where !knownStems.contains(stem) {
            throw TriageSessionError.unknownStem(stem)
        }
    }

    private mutating func ensureBaseEvaluation(for stem: String) {
        guard baseEvaluationsByStem[stem] == nil else {
            return
        }
        baseEvaluationsByStem[stem] = PhotoEvaluation(
            assetID: stem,
            stem: stem,
            verdict: .review,
            starRating: 0,
            colorLabel: .yellow,
            gateResults: [:],
            scoreResults: [:],
            weightedScore: 0,
            minConfidence: 0,
            rejectReasons: ["manual"],
            isBurstChampion: false,
            burstGroupID: assetBurstGroupIDs[stem],
            evaluatedAt: Date()
        )
    }

    private mutating func rebuildEffectiveEvaluations() {
        var rebuilt: [String: PhotoEvaluation] = [:]
        for (stem, evaluation) in baseEvaluationsByStem {
            rebuilt[stem] = Self.applying(overridesByStem[stem], to: evaluation)
        }
        evaluationsByStem = rebuilt
    }

    private static func applying(_ override: ManualTriageOverride?, to evaluation: PhotoEvaluation) -> PhotoEvaluation {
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

    private static func uniqueEvaluations(_ evaluations: [PhotoEvaluation]) -> [PhotoEvaluation] {
        var seen: Set<String> = []
        return evaluations.filter { seen.insert($0.stem).inserted }
    }

    private static func uniqueStems(_ stems: [String]) -> [String] {
        var seen: Set<String> = []
        return stems.filter { seen.insert($0).inserted }
    }

    private static func mergedStemOrder(_ preferred: [String], additionalStems: [String]) -> [String] {
        uniqueStems(preferred + additionalStems)
    }
}
