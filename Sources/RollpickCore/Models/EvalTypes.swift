import Foundation

public enum SampleLabel: String, Codable, Equatable, Sendable {
    case positive
    case negative
}

public enum EvidenceTier: String, Codable, Equatable, Sendable {
    case pixelVerified
    case metadataOnly
    case inferred
}

public struct LabeledSample: Codable, Equatable, Sendable {
    public let id: String
    public let shoot: String
    public let stem: String
    public let primaryPath: String
    public let pairedPaths: [String]
    public let label: SampleLabel
    public let evidenceTier: EvidenceTier

    public init(
        id: String,
        shoot: String,
        stem: String,
        primaryPath: String,
        pairedPaths: [String] = [],
        label: SampleLabel,
        evidenceTier: EvidenceTier
    ) {
        self.id = id
        self.shoot = shoot
        self.stem = stem
        self.primaryPath = primaryPath
        self.pairedPaths = pairedPaths
        self.label = label
        self.evidenceTier = evidenceTier
    }
}

public struct EvalManifest: Codable, Equatable, Sendable {
    public let version: String
    public let samples: [LabeledSample]

    public init(version: String, samples: [LabeledSample]) {
        self.version = version
        self.samples = samples
    }
}

public struct ConfusionMatrix: Codable, Equatable, Sendable {
    public let truePositives: Int
    public let falsePositives: Int
    public let trueNegatives: Int
    public let falseNegatives: Int

    public init(truePositives: Int, falsePositives: Int, trueNegatives: Int, falseNegatives: Int) {
        self.truePositives = truePositives
        self.falsePositives = falsePositives
        self.trueNegatives = trueNegatives
        self.falseNegatives = falseNegatives
    }
}

public struct ProbabilityHistogram: Codable, Equatable, Sendable {
    public let binEdges: [Double]
    public let counts: [Int]

    public init(binEdges: [Double], counts: [Int]) {
        self.binEdges = binEdges
        self.counts = counts
    }
}

public struct EvalMetrics: Codable, Equatable, Sendable {
    public let auc: Double
    public let precision: Double
    public let recall: Double
    public let f1: Double
    public let accuracy: Double
    public let confusionMatrix: ConfusionMatrix
    public let probabilityHistogram: ProbabilityHistogram
    public let falsePositives: [String]
    public let falseNegatives: [String]

    public init(
        auc: Double,
        precision: Double,
        recall: Double,
        f1: Double,
        accuracy: Double,
        confusionMatrix: ConfusionMatrix,
        probabilityHistogram: ProbabilityHistogram,
        falsePositives: [String],
        falseNegatives: [String]
    ) {
        self.auc = auc
        self.precision = precision
        self.recall = recall
        self.f1 = f1
        self.accuracy = accuracy
        self.confusionMatrix = confusionMatrix
        self.probabilityHistogram = probabilityHistogram
        self.falsePositives = falsePositives
        self.falseNegatives = falseNegatives
    }
}
