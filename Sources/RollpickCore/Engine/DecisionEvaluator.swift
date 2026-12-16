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
        hasResolvedBurstChampion: Bool = false,
        tokenUsage: DecisionUsage? = nil,
        cachedQuestionCount: Int = 0
    ) -> PhotoEvaluation {
        let policy = thresholds ?? rubric.thresholds
        var gateResults: [String: Double] = [:]
        var gateConfidences: [String: Double] = [:]
        var scoreResults: [String: Double] = [:]
        var missingRequiredAnswer = false
        var weightedTotal = 0.0
        var weightSum = 0.0

        for gate in rubric.hardGates {
            guard let answer = answers[gate.id], case let .noul(noul, confidence) = answer else {
                missingRequiredAnswer = true
                continue
            }
            gateResults[gate.id] = noul
            gateConfidences[gate.id] = confidence
            if let qualityWeight = gate.qualityWeight, qualityWeight > 0 {
                weightedTotal += (1.0 - noul) * qualityWeight
                weightSum += qualityWeight
            }
        }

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
            capsBurstNonChampion: asset.burstGroupID != nil && !isBurstChampion && hasResolvedBurstChampion,
            missingRequiredAnswer: missingRequiredAnswer
        )

        return PhotoEvaluation(
            assetID: asset.captureStem,
            stem: asset.captureStem,
            verdict: outcome.verdict,
            starRating: outcome.starRating,
            colorLabel: outcome.colorLabel,
            gateResults: gateResults,
            gateConfidences: gateConfidences,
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
        let resolvedBurstGroupIDs = Set(report.evaluations.compactMap { evaluation in
            evaluation.isBurstChampion ? evaluation.burstGroupID : nil
        })
        let evaluations = report.evaluations.map { evaluation in
            if evaluation.rejectReasons.contains("manual") {
                return evaluation
            }
            // Sessions saved before confidences were persisted fall back to the old reconstruction.
            let gateConfidences: [String: Double]
            if let stored = evaluation.gateConfidences {
                gateConfidences = stored
            } else {
                var rebuilt: [String: Double] = [:]
                for gateID in evaluation.gateResults.keys {
                    rebuilt[gateID] = evaluation.rejectReasons.contains(gateID) ? 1.0 : 0
                }
                gateConfidences = rebuilt
            }
            let hasResolvedBurstChampion = evaluation.burstGroupID.map { resolvedBurstGroupIDs.contains($0) } ?? false
            let outcome = makeOutcome(
                gateResults: evaluation.gateResults,
                gateConfidences: gateConfidences,
                weightedScore: evaluation.weightedScore,
                rubric: rubric,
                policy: thresholds,
                isBurstChampion: evaluation.isBurstChampion,
                capsBurstNonChampion: !evaluation.isBurstChampion && hasResolvedBurstChampion,
                missingRequiredAnswer: rubric.hardGates.contains { evaluation.gateResults[$0.id] == nil }
                    || rubric.aestheticScores.contains { evaluation.scoreResults[$0.id] == nil }
            )
            return PhotoEvaluation(
                assetID: evaluation.assetID,
                stem: evaluation.stem,
                verdict: outcome.verdict,
                starRating: outcome.starRating,
                colorLabel: outcome.colorLabel,
                gateResults: evaluation.gateResults,
                gateConfidences: evaluation.gateConfidences,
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
        capsBurstNonChampion: Bool,
        missingRequiredAnswer: Bool
    ) -> (verdict: CullVerdict, starRating: Int, colorLabel: MetadataColorLabel, rejectReasons: [String]) {
        var rejectReasons: [String] = []
        var hasUncertainHardGate = false
        for gate in rubric.hardGates {
            guard let noul = gateResults[gate.id] else {
                continue
            }
            let confidence = gateConfidences[gate.id] ?? 0
            let effectiveGateThreshold = Self.effectiveThreshold(for: gate, rubric: rubric, policy: policy)
            if noul >= effectiveGateThreshold {
                if confidence >= policy.minConfidence {
                    rejectReasons.append(gate.id)
                } else {
                    hasUncertainHardGate = true
                }
            }
        }
        rejectReasons.sort()

        let comparisonScore = min(1, weightedScore + (isBurstChampion ? 0.02 : 0))
        let pickThreshold = policy.pickMinScore
        let reviewThreshold = policy.reviewMinScore

        let verdict: CullVerdict
        if !rejectReasons.isEmpty {
            verdict = .reject
        } else if hasUncertainHardGate || missingRequiredAnswer {
            verdict = .review
        } else if comparisonScore >= pickThreshold {
            verdict = capsBurstNonChampion ? .review : .pick
        } else if comparisonScore >= reviewThreshold {
            verdict = .review
        } else {
            verdict = .reject
        }
        if verdict == .reject, comparisonScore < reviewThreshold {
            rejectReasons.append("low_score")
        }

        var starRating: Int
        if verdict == .reject {
            starRating = 0
        } else {
            let cutoffs = policy.starCutoffs
            if comparisonScore >= cutoffs.five {
                starRating = 5
            } else if comparisonScore >= cutoffs.four {
                starRating = 4
            } else if comparisonScore >= cutoffs.three {
                starRating = 3
            } else if comparisonScore >= cutoffs.two {
                starRating = 2
            } else if comparisonScore >= cutoffs.one {
                starRating = 1
            } else {
                starRating = 0
            }
        }
        if capsBurstNonChampion {
            starRating = min(starRating, 4)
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

    /// The chance at which `gate` rejects a photo under `policy`; the app shows it against each answer.
    public static func effectiveThreshold(for gate: NoulQuestionSpec, rubric: RubricConfig, policy: ThresholdPolicy) -> Double {
        let policyShift = policy.hardRejectThreshold - rubric.thresholds.hardRejectThreshold
        return min(0.98, max(0, gate.threshold + policyShift))
    }
}
