import Foundation

public struct DecisionEvaluator: Sendable {
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public func evaluate(
        asset: LogicalAsset,
        answers: [String: DecisionAnswer],
        rubric: RubricConfig,
        thresholds: ThresholdPolicy? = nil,
        isBurstChampion: Bool = false,
        tokenUsage: DecisionUsage? = nil,
        cachedQuestionCount: Int = 0
    ) -> PhotoEvaluation {
        let policy = thresholds ?? rubric.thresholds
        var gateResults: [String: Double] = [:]
        var gateConfidences: [String: Double] = [:]
        var scoreResults: [String: Double] = [:]
        var missingRequiredAnswer = false

        for gate in rubric.hardGates {
            guard let answer = answers[gate.id], case let .noul(noul, confidence) = answer else {
                missingRequiredAnswer = true
                continue
            }
            gateResults[gate.id] = noul
            gateConfidences[gate.id] = confidence
        }

        var weightedTotal = 0.0
        var weightSum = 0.0
        for scoreQuestion in rubric.aestheticScores {
            guard let answer = answers[scoreQuestion.id],
                case let .score(rawScore, _, _, _) = answer
            else {
                missingRequiredAnswer = true
                continue
            }
            let maximumScore = max(1, scoreQuestion.levels.count - 1)
            let normalizedScore = min(1, max(0, rawScore / Double(maximumScore)))
            scoreResults[scoreQuestion.id] = normalizedScore
            weightedTotal += normalizedScore * scoreQuestion.weight
            weightSum += scoreQuestion.weight
        }
        let weightedScore = weightSum > 0 ? weightedTotal / weightSum : 0

        let outcome = makeOutcome(
            gateResults: gateResults,
            gateConfidences: gateConfidences,
            weightedScore: weightedScore,
            rubric: rubric,
            policy: policy,
            isBurstChampion: isBurstChampion,
            missingRequiredAnswer: missingRequiredAnswer
        )

        return PhotoEvaluation(
            assetID: asset.captureStem,
            stem: asset.captureStem,
            verdict: outcome.verdict,
            starRating: outcome.starRating,
            colorLabel: outcome.colorLabel,
            gateResults: gateResults,
            scoreResults: scoreResults,
            weightedScore: weightedScore,
            minConfidence: policy.minConfidence,
            rejectReasons: outcome.rejectReasons,
            isBurstChampion: isBurstChampion,
            burstGroupID: asset.burstGroupID,
            tokenUsage: tokenUsage,
            cachedQuestionCount: cachedQuestionCount,
            evaluatedAt: now()
        )
    }

    public func reevaluate(report: CullReport, rubric: RubricConfig, thresholds: ThresholdPolicy) -> CullReport {
        let evaluations = report.evaluations.map { evaluation in
            var gateConfidences: [String: Double] = [:]
            for gateID in evaluation.gateResults.keys {
                gateConfidences[gateID] = evaluation.rejectReasons.contains(gateID) ? 1.0 : 0
            }
            let outcome = makeOutcome(
                gateResults: evaluation.gateResults,
                gateConfidences: gateConfidences,
                weightedScore: evaluation.weightedScore,
                rubric: rubric,
                policy: thresholds,
                isBurstChampion: evaluation.isBurstChampion,
                missingRequiredAnswer: false
            )
            return PhotoEvaluation(
                assetID: evaluation.assetID,
                stem: evaluation.stem,
                verdict: outcome.verdict,
                starRating: outcome.starRating,
                colorLabel: outcome.colorLabel,
                gateResults: evaluation.gateResults,
                scoreResults: evaluation.scoreResults,
                weightedScore: evaluation.weightedScore,
                minConfidence: thresholds.minConfidence,
                rejectReasons: outcome.rejectReasons,
                isBurstChampion: evaluation.isBurstChampion,
                burstGroupID: evaluation.burstGroupID,
                tokenUsage: evaluation.tokenUsage,
                cachedQuestionCount: evaluation.cachedQuestionCount,
                evaluatedAt: evaluation.evaluatedAt
            )
        }
        return CullReport(
            model: report.model,
            rubricVersion: report.rubricVersion,
            generatedAt: report.generatedAt,
            evaluations: evaluations
        )
    }

    private func makeOutcome(
        gateResults: [String: Double],
        gateConfidences: [String: Double],
        weightedScore: Double,
        rubric: RubricConfig,
        policy: ThresholdPolicy,
        isBurstChampion: Bool,
        missingRequiredAnswer: Bool
    ) -> (verdict: CullVerdict, starRating: Int, colorLabel: MetadataColorLabel, rejectReasons: [String]) {
        var rejectReasons: [String] = []
        var hasUncertainHardGate = false
        for gate in rubric.hardGates {
            guard let noul = gateResults[gate.id] else {
                continue
            }
            let confidence = gateConfidences[gate.id] ?? 0
            let effectiveGateThreshold = effectiveThreshold(for: gate, rubric: rubric, policy: policy)
            if noul >= effectiveGateThreshold {
                if confidence >= policy.minConfidence {
                    rejectReasons.append(gate.id)
                } else {
                    hasUncertainHardGate = true
                }
            }
        }
        rejectReasons.sort()

        let maximumNativeScore = max(1, rubric.aestheticScores.map { $0.levels.count - 1 }.max() ?? 1)
        let comparisonScore = min(1, weightedScore + (isBurstChampion ? 0.02 : 0))
        let usesNativeScoreScale = usesNativeScoreScale(for: rubric)
        let pickThreshold = normalizedThreshold(
            policy.pickMinScore,
            nativeMaximum: maximumNativeScore,
            usesNativeScoreScale: usesNativeScoreScale
        )
        let reviewThreshold = normalizedThreshold(
            policy.reviewMinScore,
            nativeMaximum: maximumNativeScore,
            usesNativeScoreScale: usesNativeScoreScale
        )

        let verdict: CullVerdict
        if !rejectReasons.isEmpty {
            verdict = .reject
        } else if hasUncertainHardGate || missingRequiredAnswer {
            verdict = .review
        } else if comparisonScore >= pickThreshold {
            verdict = .pick
        } else if comparisonScore >= reviewThreshold {
            verdict = .review
        } else {
            verdict = .reject
        }

        let starRating: Int
        if verdict == .reject {
            starRating = 0
        } else {
            let cutoffs = policy.starCutoffs
            if comparisonScore >= normalizedThreshold(cutoffs.five, nativeMaximum: maximumNativeScore, usesNativeScoreScale: usesNativeScoreScale) {
                starRating = 5
            } else if comparisonScore >= normalizedThreshold(cutoffs.four, nativeMaximum: maximumNativeScore, usesNativeScoreScale: usesNativeScoreScale) {
                starRating = 4
            } else if comparisonScore >= normalizedThreshold(cutoffs.three, nativeMaximum: maximumNativeScore, usesNativeScoreScale: usesNativeScoreScale) {
                starRating = 3
            } else if comparisonScore >= normalizedThreshold(cutoffs.two, nativeMaximum: maximumNativeScore, usesNativeScoreScale: usesNativeScoreScale) {
                starRating = 2
            } else if comparisonScore >= normalizedThreshold(cutoffs.one, nativeMaximum: maximumNativeScore, usesNativeScoreScale: usesNativeScoreScale) {
                starRating = 1
            } else {
                starRating = 0
            }
        }

        let colorLabel: MetadataColorLabel
        switch verdict {
        case .pick:
            colorLabel = .green
        case .review:
            colorLabel = .yellow
        case .reject:
            colorLabel = .red
        }
        return (verdict, starRating, colorLabel, rejectReasons)
    }

    private func effectiveThreshold(for gate: NoulQuestionSpec, rubric: RubricConfig, policy: ThresholdPolicy) -> Double {
        let policyShift = policy.hardRejectThreshold - rubric.thresholds.hardRejectThreshold
        return min(0.98, max(0, gate.threshold + policyShift))
    }

    private func usesNativeScoreScale(for rubric: RubricConfig) -> Bool {
        [
            rubric.thresholds.pickMinScore,
            rubric.thresholds.reviewMinScore,
            rubric.thresholds.starCutoffs.one,
            rubric.thresholds.starCutoffs.two,
            rubric.thresholds.starCutoffs.three,
            rubric.thresholds.starCutoffs.four,
            rubric.thresholds.starCutoffs.five,
        ].contains { $0 > 1 }
    }

    private func normalizedThreshold(_ threshold: Double, nativeMaximum: Int, usesNativeScoreScale: Bool) -> Double {
        if usesNativeScoreScale {
            return threshold / Double(nativeMaximum)
        }
        return threshold
    }
}
