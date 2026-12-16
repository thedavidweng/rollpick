import Foundation

public enum CullVerdict: String, Codable, Equatable, Sendable {
    case pick
    case review
    case reject
}

public struct PhotoEvaluation: Codable, Equatable, Sendable {
    public let assetID: String
    public let stem: String
    public let verdict: CullVerdict
    public let starRating: Int
    public let colorLabel: MetadataColorLabel?
    public let gateResults: [String: Double]
    /// The model's confidence in each hard-gate answer, keyed like `gateResults`. Nil for sessions saved before
    /// confidences were persisted and for manual placeholders.
    public let gateConfidences: [String: Double]?
    public let scoreResults: [String: Double]
    public let weightedScore: Double
    public let minConfidence: Double
    public let rejectReasons: [String]
    public let isBurstChampion: Bool
    public let burstGroupID: String?
    public let tokenUsage: DecisionUsage?
    public let cachedQuestionCount: Int
    public let evaluatedAt: Date

    public init(
        assetID: String,
        stem: String,
        verdict: CullVerdict,
        starRating: Int,
        colorLabel: MetadataColorLabel? = nil,
        gateResults: [String: Double],
        gateConfidences: [String: Double]? = nil,
        scoreResults: [String: Double],
        weightedScore: Double,
        minConfidence: Double,
        rejectReasons: [String] = [],
        isBurstChampion: Bool,
        burstGroupID: String? = nil,
        tokenUsage: DecisionUsage? = nil,
        cachedQuestionCount: Int = 0,
        evaluatedAt: Date
    ) {
        self.assetID = assetID
        self.stem = stem
        self.verdict = verdict
        self.starRating = starRating
        self.colorLabel = colorLabel
        self.gateResults = gateResults
        self.gateConfidences = gateConfidences
        self.scoreResults = scoreResults
        self.weightedScore = weightedScore
        self.minConfidence = minConfidence
        self.rejectReasons = rejectReasons
        self.isBurstChampion = isBurstChampion
        self.burstGroupID = burstGroupID
        self.tokenUsage = tokenUsage
        self.cachedQuestionCount = cachedQuestionCount
        self.evaluatedAt = evaluatedAt
    }
}

public struct CullReport: Codable, Equatable, Sendable {
    public let model: String
    public let rubricVersion: String
    public let generatedAt: Date
    public let evaluations: [PhotoEvaluation]

    public init(model: String, rubricVersion: String, generatedAt: Date, evaluations: [PhotoEvaluation]) {
        self.model = model
        self.rubricVersion = rubricVersion
        self.generatedAt = generatedAt
        self.evaluations = evaluations
    }

    public var pickCount: Int {
        evaluations.count { $0.verdict == .pick }
    }

    public var reviewCount: Int {
        evaluations.count { $0.verdict == .review }
    }

    public var rejectCount: Int {
        evaluations.count { $0.verdict == .reject }
    }
}
