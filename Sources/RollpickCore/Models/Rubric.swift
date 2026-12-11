import CryptoKit
import Foundation

public struct RubricConfig: Codable, Equatable, Sendable {
    public let version: String
    public let model: String
    public let resolution: MediaResolution
    public let hardGates: [NoulQuestionSpec]
    public let aestheticScores: [ScoreQuestionSpec]
    public let burstComparison: ChoiceQuestionSpec
    public let thresholds: ThresholdPolicy

    public init(
        version: String,
        model: String,
        resolution: MediaResolution,
        hardGates: [NoulQuestionSpec],
        aestheticScores: [ScoreQuestionSpec],
        burstComparison: ChoiceQuestionSpec,
        thresholds: ThresholdPolicy
    ) {
        self.version = version
        self.model = model
        self.resolution = resolution
        self.hardGates = hardGates
        self.aestheticScores = aestheticScores
        self.burstComparison = burstComparison
        self.thresholds = thresholds
    }
}

public struct NoulQuestionSpec: Codable, Equatable, Sendable {
    public let id: String
    public let instructions: String
    public let criteria: NoulCriteria
    public let threshold: Double
    public let qualityWeight: Double?

    public init(id: String, instructions: String, criteria: NoulCriteria, threshold: Double, qualityWeight: Double? = nil) {
        self.id = id
        self.instructions = instructions
        self.criteria = criteria
        self.threshold = threshold
        self.qualityWeight = qualityWeight
    }
}

public struct ScoreQuestionSpec: Codable, Equatable, Sendable {
    public let id: String
    public let instructions: String
    public let weight: Double
    public let levels: [ScoreLevelSpec]

    public init(id: String, instructions: String, weight: Double, levels: [ScoreLevelSpec]) {
        self.id = id
        self.instructions = instructions
        self.weight = weight
        self.levels = levels
    }
}

public struct ScoreLevelSpec: Codable, Equatable, Sendable {
    public let score: Int
    public let description: String

    public init(score: Int, description: String) {
        self.score = score
        self.description = description
    }
}

public struct ChoiceQuestionSpec: Codable, Equatable, Sendable {
    public let id: String
    public let instructions: String
    public let minimumFrames: Int
    public let maximumFrames: Int
    public let tieBreakers: [String]

    public init(
        id: String,
        instructions: String,
        minimumFrames: Int,
        maximumFrames: Int,
        tieBreakers: [String]
    ) {
        self.id = id
        self.instructions = instructions
        self.minimumFrames = minimumFrames
        self.maximumFrames = maximumFrames
        self.tieBreakers = tieBreakers
    }
}

public struct ThresholdPolicy: Codable, Equatable, Sendable {
    public let hardRejectThreshold: Double
    public let minConfidence: Double
    public let pickMinScore: Double
    public let reviewMinScore: Double
    public let starCutoffs: StarRatingCutoffs

    public init(
        hardRejectThreshold: Double,
        minConfidence: Double,
        pickMinScore: Double,
        reviewMinScore: Double,
        starCutoffs: StarRatingCutoffs
    ) {
        self.hardRejectThreshold = hardRejectThreshold
        self.minConfidence = minConfidence
        self.pickMinScore = pickMinScore
        self.reviewMinScore = reviewMinScore
        self.starCutoffs = starCutoffs
    }
}

public struct StarRatingCutoffs: Codable, Equatable, Sendable {
    public let one: Double
    public let two: Double
    public let three: Double
    public let four: Double
    public let five: Double

    private enum CodingKeys: String, CodingKey {
        case one = "1"
        case two = "2"
        case three = "3"
        case four = "4"
        case five = "5"
    }

    public init(one: Double, two: Double, three: Double, four: Double, five: Double) {
        self.one = one
        self.two = two
        self.three = three
        self.four = four
        self.five = five
    }
}

public enum RubricLoaderError: Error, Equatable, Sendable, LocalizedError {
    case duplicateQuestionID(String)
    case invalidNoulThreshold(String)
    case invalidNoulQualityWeight(String)
    case invalidScoreLevels(String)
    case invalidBurstFrameRange
    case reservedQuestionID(String)
    case invalidNormalizedScoreThreshold(field: String, value: Double)

    public var errorDescription: String? {
        switch self {
        case let .duplicateQuestionID(id):
            "duplicate question ID '\(id)'"
        case let .invalidNoulThreshold(id):
            "noul question '\(id)' has a threshold outside 0.0..<0.99"
        case let .invalidNoulQualityWeight(id):
            "noul question '\(id)' has a negative or non-finite qualityWeight"
        case let .invalidScoreLevels(id):
            "score question '\(id)' must have ordered levels starting at 0"
        case .invalidBurstFrameRange:
            "burst comparison frame range is invalid"
        case let .reservedQuestionID(id):
            "question ID '\(id)' is reserved for Rollpick's own reject reasons"
        case let .invalidNormalizedScoreThreshold(field, value):
            "rubric threshold '\(field)' must use the normalized 0.0...1.0 score scale; got \(value)"
        }
    }
}

public enum RubricLoader {
    /// Reject reasons Rollpick adds itself; a question with one of these IDs would be mistaken for them.
    public static let reservedQuestionIDs: Set<String> = ["manual", "low_score"]

    public static func load(url: URL) throws -> RubricConfig {
        try load(data: Data(contentsOf: url))
    }

    public static func load(data: Data) throws -> RubricConfig {
        let rubric = try JSONDecoder().decode(RubricConfig.self, from: data)
        try validate(rubric)
        return rubric
    }

    public static func canonicalQuestionHash(for question: NoulQuestionSpec) -> String {
        sha256Hex(
            canonical([
                "noul",
                question.instructions,
                question.criteria.trueDescription ?? "",
                question.criteria.falseDescription ?? "",
            ])
        )
    }

    public static func canonicalQuestionHash(for question: ScoreQuestionSpec) -> String {
        var parts = [
            "score",
            question.instructions,
        ]
        for level in question.levels {
            parts.append("level:\(level.score)")
            parts.append(level.description)
        }
        return sha256Hex(canonical(parts))
    }

    public static func canonicalQuestionHash(for question: ChoiceQuestionSpec) -> String {
        sha256Hex(
            canonical(
                [
                    "choice",
                    question.id,
                    question.instructions,
                    "minimum:\(question.minimumFrames)",
                    "maximum:\(question.maximumFrames)",
                ] + question.tieBreakers
            )
        )
    }

    public static func questionCacheKeys(for rubric: RubricConfig) -> [String: String] {
        var keys: [String: String] = [:]
        for question in rubric.hardGates {
            keys[question.id] = "noul:\(canonicalQuestionHash(for: question))"
        }
        for question in rubric.aestheticScores {
            keys[question.id] = "score:\(canonicalQuestionHash(for: question))"
        }
        keys[rubric.burstComparison.id] = "choice:\(canonicalQuestionHash(for: rubric.burstComparison))"
        return keys
    }

    private static func validate(_ rubric: RubricConfig) throws {
        var seen: Set<String> = []
        for question in rubric.hardGates {
            guard seen.insert(question.id).inserted else {
                throw RubricLoaderError.duplicateQuestionID(question.id)
            }
            guard question.threshold >= 0, question.threshold < 0.99 else {
                throw RubricLoaderError.invalidNoulThreshold(question.id)
            }
            if let qualityWeight = question.qualityWeight {
                guard qualityWeight.isFinite, qualityWeight >= 0 else {
                    throw RubricLoaderError.invalidNoulQualityWeight(question.id)
                }
            }
        }
        for question in rubric.aestheticScores {
            guard seen.insert(question.id).inserted else {
                throw RubricLoaderError.duplicateQuestionID(question.id)
            }
            guard question.levels.count >= 2, question.levels.map(\.score) == Array(0..<question.levels.count) else {
                throw RubricLoaderError.invalidScoreLevels(question.id)
            }
        }
        guard seen.insert(rubric.burstComparison.id).inserted else {
            throw RubricLoaderError.duplicateQuestionID(rubric.burstComparison.id)
        }
        if let reserved = seen.intersection(reservedQuestionIDs).sorted().first {
            throw RubricLoaderError.reservedQuestionID(reserved)
        }
        guard rubric.burstComparison.minimumFrames >= 2,
            rubric.burstComparison.maximumFrames >= rubric.burstComparison.minimumFrames
        else {
            throw RubricLoaderError.invalidBurstFrameRange
        }
        try validateNormalizedScoreThresholds(rubric.thresholds)
    }

    private static func validateNormalizedScoreThresholds(_ thresholds: ThresholdPolicy) throws {
        let values = [
            ("pickMinScore", thresholds.pickMinScore),
            ("reviewMinScore", thresholds.reviewMinScore),
            ("starCutoffs.1", thresholds.starCutoffs.one),
            ("starCutoffs.2", thresholds.starCutoffs.two),
            ("starCutoffs.3", thresholds.starCutoffs.three),
            ("starCutoffs.4", thresholds.starCutoffs.four),
            ("starCutoffs.5", thresholds.starCutoffs.five),
        ]
        for (field, value) in values {
            guard value >= 0, value <= 1 else {
                throw RubricLoaderError.invalidNormalizedScoreThreshold(field: field, value: value)
            }
        }
    }

    private static func canonical(_ parts: [String]) -> String {
        parts.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
    }

    private static func sha256Hex(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
