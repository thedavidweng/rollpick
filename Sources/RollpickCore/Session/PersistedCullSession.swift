import Foundation

public struct ManualTriageOverride: Codable, Equatable, Sendable {
    public var verdict: CullVerdict?
    public var starRating: Int?

    public init(verdict: CullVerdict? = nil, starRating: Int? = nil) {
        self.verdict = verdict
        self.starRating = starRating
    }

    public var isEmpty: Bool {
        verdict == nil && starRating == nil
    }
}

public struct PersistedCullSession: Codable, Equatable, Sendable {
    public let model: String
    public let rubricVersion: String
    public let generatedAt: Date
    public let evaluations: [PhotoEvaluation]
    public let baseEvaluations: [PhotoEvaluation]?
    public let manualOverrides: [String: ManualTriageOverride]?
    public let thresholds: ThresholdPolicy?
    public let rubricFingerprint: String?

    public init(
        model: String,
        rubricVersion: String,
        generatedAt: Date,
        evaluations: [PhotoEvaluation],
        baseEvaluations: [PhotoEvaluation]? = nil,
        manualOverrides: [String: ManualTriageOverride]? = nil,
        thresholds: ThresholdPolicy? = nil,
        rubricFingerprint: String? = nil
    ) {
        self.model = model
        self.rubricVersion = rubricVersion
        self.generatedAt = generatedAt
        self.evaluations = evaluations
        self.baseEvaluations = baseEvaluations
        self.manualOverrides = manualOverrides
        self.thresholds = thresholds
        self.rubricFingerprint = rubricFingerprint
    }
}
