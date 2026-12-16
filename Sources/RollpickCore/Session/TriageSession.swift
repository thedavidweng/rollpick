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

public struct ThresholdFit: Codable, Equatable, Sendable {
    public let thresholds: ThresholdPolicy
    /// Photos with a manual Pick, Review or Reject mark.
    public let markCount: Int
    /// Marks the AI verdict matches under `thresholds`.
    public let agreeingMarks: Int
    /// Marks the AI verdict matched before fitting.
    public let agreeingMarksBefore: Int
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
        if let thresholds {
            // The report may have been classified before the thresholds last changed.
            applyThresholds(thresholds)
        } else {
            rebuildEffectiveEvaluations()
        }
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

    /// Pick and review minimums under which the AI verdicts agree with the most Pick/Review/Reject marks, searched on a
    /// 0.01 grid; ties keep the thresholds closest to the current ones. Nil until there is at least one Pick mark and
    /// one Review or Reject mark.
    public func thresholdsFittedToMarks() -> ThresholdFit? {
        guard let sourceReport else {
            return nil
        }
        let marks = scoredMarks(in: sourceReport)
        guard Self.canFit(marks) else {
            return nil
        }
        // Burst champions stay in so their siblings are still capped at Review.
        let evaluations = sourceReport.evaluations.filter { marks[$0.stem] != nil || $0.isBurstChampion }
        let report = CullReport(
            model: sourceReport.model,
            rubricVersion: sourceReport.rubricVersion,
            generatedAt: sourceReport.generatedAt,
            evaluations: evaluations
        )
        let evaluator = DecisionEvaluator()
        func agreement(_ policy: ThresholdPolicy) -> Int {
            evaluator.reevaluate(report: report, rubric: rubric, thresholds: policy).evaluations
                .filter { marks[$0.stem] == $0.verdict }.count
        }
        func policy(pick: Double, review: Double) -> ThresholdPolicy {
            ThresholdPolicy(
                hardRejectThreshold: thresholds.hardRejectThreshold,
                minConfidence: thresholds.minConfidence,
                pickMinScore: pick,
                reviewMinScore: review,
                starCutoffs: thresholds.starCutoffs
            )
        }
        let before = agreement(thresholds)
        // An inverted policy (Review above Pick) is never kept as the answer.
        var best = (policy: thresholds, agreeing: thresholds.reviewMinScore <= thresholds.pickMinScore ? before : -1, distance: 0.0)
        for pickStep in 0...100 {
            for reviewStep in 0...pickStep {
                let pick = Double(pickStep) / 100
                let review = Double(reviewStep) / 100
                let candidate = policy(pick: pick, review: review)
                let agreeing = agreement(candidate)
                let distance = abs(pick - thresholds.pickMinScore) + abs(review - thresholds.reviewMinScore)
                if agreeing > best.agreeing || (agreeing == best.agreeing && distance < best.distance) {
                    best = (candidate, agreeing, distance)
                }
            }
        }
        return ThresholdFit(thresholds: best.policy, markCount: marks.count, agreeingMarks: best.agreeing, agreeingMarksBefore: before)
    }

    /// Whether `thresholdsFittedToMarks()` has enough marks on scored photos to work with.
    public var canFitThresholdsToMarks: Bool {
        sourceReport.map { Self.canFit(scoredMarks(in: $0)) } ?? false
    }

    private func scoredMarks(in report: CullReport) -> [String: CullVerdict] {
        // A restored session carries placeholders for photos marked by hand; they have no AI scores.
        let scoredStems = Set(report.evaluations.lazy.filter { !$0.rejectReasons.contains("manual") }.map(\.stem))
        return overridesByStem.compactMapValues(\.verdict).filter { scoredStems.contains($0.key) }
    }

    private static func canFit(_ marks: [String: CullVerdict]) -> Bool {
        marks.values.contains(.pick) && marks.values.contains { $0 != .pick }
    }

    public mutating func fitThresholdsToMarks() -> ThresholdFit? {
        guard let fit = thresholdsFittedToMarks() else {
            return nil
        }
        applyThresholds(fit.thresholds)
        return fit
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
        // Photos marked by hand that the report doesn't cover keep their placeholder bases.
        baseEvaluationsByStem.merge(evaluations.map { ($0.stem, $0) }) { _, reevaluated in reevaluated }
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
            gateConfidences: evaluation.gateConfidences,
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
