import Foundation

extension ProbabilityHistogram {
    public var positiveCounts: [Int] {
        Array(counts.prefix(10))
    }

    public var negativeCounts: [Int] {
        Array(counts.dropFirst(10).prefix(10))
    }
}

public struct EvalRunner: Sendable {
    private let evaluator: DecisionEvaluator

    public init(evaluator: DecisionEvaluator = DecisionEvaluator()) {
        self.evaluator = evaluator
    }

    public func loadManifest(url: URL) throws -> EvalManifest {
        try loadManifest(data: Data(contentsOf: url))
    }

    public func loadManifest(data: Data) throws -> EvalManifest {
        try JSONDecoder().decode(EvalManifest.self, from: data)
    }

    public func evaluate(manifest: EvalManifest, report: CullReport) -> EvalMetrics {
        let pairs = pairedSamples(manifest: manifest, report: report)
        let scored = pairs.map { pair in
            (
                sample: pair.sample,
                evaluation: pair.evaluation,
                score: keepScore(for: pair.evaluation),
                predictedPositive: pair.evaluation.verdict == .pick
            )
        }

        var truePositives = 0
        var falsePositives = 0
        var trueNegatives = 0
        var falseNegatives = 0
        for row in scored {
            switch (row.sample.label, row.predictedPositive) {
            case (.positive, true):
                truePositives += 1
            case (.negative, true):
                falsePositives += 1
            case (.negative, false):
                trueNegatives += 1
            case (.positive, false):
                falseNegatives += 1
            }
        }

        let precision = truePositives + falsePositives == 0
            ? 0
            : Double(truePositives) / Double(truePositives + falsePositives)
        let recall = truePositives + falseNegatives == 0
            ? 0
            : Double(truePositives) / Double(truePositives + falseNegatives)
        let f1 = precision + recall == 0 ? 0 : 2 * precision * recall / (precision + recall)
        let accuracy = scored.isEmpty ? 0 : Double(truePositives + trueNegatives) / Double(scored.count)
        let binEdges = (0...10).map { Double($0) / 10 }
        var positiveBins = Array(repeating: 0, count: 10)
        var negativeBins = Array(repeating: 0, count: 10)
        for row in scored {
            let bin = min(9, max(0, Int(row.score * 10)))
            if row.sample.label == .positive {
                positiveBins[bin] += 1
            } else {
                negativeBins[bin] += 1
            }
        }

        let rankedFalsePositives = scored
            .filter { $0.sample.label == .negative && $0.predictedPositive }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return lhs.sample.id < rhs.sample.id
            }
            .map(\.sample.id)
        let rankedFalseNegatives = scored
            .filter { $0.sample.label == .positive && !$0.predictedPositive }
            .sorted { lhs, rhs in
                let lhsError = 1 - lhs.score
                let rhsError = 1 - rhs.score
                if lhsError != rhsError {
                    return lhsError > rhsError
                }
                return lhs.sample.id < rhs.sample.id
            }
            .map(\.sample.id)

        return EvalMetrics(
            auc: areaUnderROCCurve(rows: scored),
            precision: precision,
            recall: recall,
            f1: f1,
            accuracy: accuracy,
            confusionMatrix: ConfusionMatrix(
                truePositives: truePositives,
                falsePositives: falsePositives,
                trueNegatives: trueNegatives,
                falseNegatives: falseNegatives
            ),
            probabilityHistogram: ProbabilityHistogram(
                binEdges: binEdges,
                counts: positiveBins + negativeBins
            ),
            falsePositives: rankedFalsePositives,
            falseNegatives: rankedFalseNegatives
        )
    }

    public func sweepThresholds(
        manifest: EvalManifest,
        report: CullReport,
        rubric: RubricConfig
    ) -> [(threshold: Double, precision: Double, recall: Double, f1: Double)] {
        let maximumNativeScore = max(1, rubric.aestheticScores.map { $0.levels.count - 1 }.max() ?? 1)
        let usesNativeScoreScale = [
            rubric.thresholds.pickMinScore,
            rubric.thresholds.reviewMinScore,
            rubric.thresholds.starCutoffs.one,
            rubric.thresholds.starCutoffs.two,
            rubric.thresholds.starCutoffs.three,
            rubric.thresholds.starCutoffs.four,
            rubric.thresholds.starCutoffs.five,
        ].contains { $0 > 1 }
        let maximumThreshold = usesNativeScoreScale ? Double(maximumNativeScore) : 1
        return (0...20).map { step in
            let threshold = maximumThreshold * Double(step) / 20
            let policy = ThresholdPolicy(
                hardRejectThreshold: rubric.thresholds.hardRejectThreshold,
                minConfidence: rubric.thresholds.minConfidence,
                pickMinScore: threshold,
                reviewMinScore: rubric.thresholds.reviewMinScore,
                starCutoffs: rubric.thresholds.starCutoffs
            )
            let reevaluated = evaluator.reevaluate(report: report, rubric: rubric, thresholds: policy)
            let metrics = evaluate(manifest: manifest, report: reevaluated)
            return (threshold, metrics.precision, metrics.recall, metrics.f1)
        }
    }

    private func areaUnderROCCurve(
        rows: [(sample: LabeledSample, evaluation: PhotoEvaluation, score: Double, predictedPositive: Bool)]
    ) -> Double {
        let positiveScores = rows.filter { $0.sample.label == .positive }.map(\.score)
        let negativeScores = rows.filter { $0.sample.label == .negative }.map(\.score)
        guard !positiveScores.isEmpty, !negativeScores.isEmpty else {
            return 0
        }
        var wins = 0.0
        for positiveScore in positiveScores {
            for negativeScore in negativeScores {
                if positiveScore > negativeScore {
                    wins += 1
                } else if positiveScore == negativeScore {
                    wins += 0.5
                }
            }
        }
        return wins / Double(positiveScores.count * negativeScores.count)
    }

    private func pairedSamples(
        manifest: EvalManifest,
        report: CullReport
    ) -> [(sample: LabeledSample, evaluation: PhotoEvaluation)] {
        var evaluationsByID: [String: PhotoEvaluation] = [:]
        var evaluationsByStem: [String: PhotoEvaluation] = [:]
        for evaluation in report.evaluations {
            evaluationsByID[evaluation.assetID] = evaluationsByID[evaluation.assetID] ?? evaluation
            evaluationsByStem[evaluation.stem] = evaluationsByStem[evaluation.stem] ?? evaluation
        }

        return manifest.samples.compactMap { sample in
            let shootStemKeys = [
                "\(sample.shoot)/\(sample.stem)",
                "\(sample.shoot):\(sample.stem)",
            ]
            let evaluation = evaluationsByID[sample.id]
                ?? shootStemKeys.lazy.compactMap { evaluationsByID[$0] }.first
                ?? evaluationsByStem[sample.id]
                ?? evaluationsByStem[sample.stem]
            guard let evaluation else {
                return nil
            }
            return (sample, evaluation)
        }
    }

    private func keepScore(for evaluation: PhotoEvaluation) -> Double {
        guard evaluation.verdict != .reject else {
            return 0
        }
        return min(1, max(0, evaluation.weightedScore))
    }
}
