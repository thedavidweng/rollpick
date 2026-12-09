import Foundation

public enum DecisionsWireFormat: String, Sendable, Codable, Equatable {
    case googleNative = "google_native"
    case systemOne = "systemone"
}

public enum DecisionsAuthMode: Sendable, Equatable {
    case googleAPIKeyHeader
    case bearerToken
    case none
}

public enum MediaResolution: String, Codable, Equatable, Sendable {
    case low
    case medium
    case high
    case ultraHigh = "ultra_high"
}

public struct DecisionInputBlock: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case text
        case image
        case audio
        case document
        case video
    }

    public let type: Kind
    public let text: String?
    public let data: String?
    public let uri: String?
    public let mimeType: String?
    public let resolution: MediaResolution?

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case data
        case uri
        case mimeType = "mime_type"
        case resolution
    }

    public init(
        type: Kind,
        text: String? = nil,
        data: String? = nil,
        uri: String? = nil,
        mimeType: String? = nil,
        resolution: MediaResolution? = nil
    ) {
        self.type = type
        self.text = text
        self.data = data
        self.uri = uri
        self.mimeType = mimeType
        self.resolution = resolution
    }

    public static func text(_ text: String) -> DecisionInputBlock {
        DecisionInputBlock(type: .text, text: text)
    }

    public static func image(
        data: Data,
        mimeType: String = "image/jpeg",
        resolution: MediaResolution = .high
    ) -> DecisionInputBlock {
        DecisionInputBlock(
            type: .image,
            data: data.base64EncodedString(),
            mimeType: mimeType,
            resolution: resolution
        )
    }
}

public struct NoulCriteria: Codable, Equatable, Sendable {
    public let trueDescription: String?
    public let falseDescription: String?

    private enum CodingKeys: String, CodingKey {
        case trueDescription = "true_description"
        case falseDescription = "false_description"
    }

    public init(trueDescription: String? = nil, falseDescription: String? = nil) {
        self.trueDescription = trueDescription
        self.falseDescription = falseDescription
    }
}

public enum DecisionQuestion: Codable, Equatable, Sendable {
    case noul(instructions: String, criteria: NoulCriteria?)
    case choice(instructions: String, criteria: [String: String])
    case score(instructions: String, criteria: [String])

    private enum Discriminator: String, Codable {
        case noul
        case choice
        case score
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case instructions
        case criteria
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(Discriminator.self, forKey: .type)
        let instructions = try container.decode(String.self, forKey: .instructions)
        switch type {
        case .noul:
            self = .noul(
                instructions: instructions,
                criteria: try container.decodeIfPresent(NoulCriteria.self, forKey: .criteria)
            )
        case .choice:
            self = .choice(
                instructions: instructions,
                criteria: try container.decode([String: String].self, forKey: .criteria)
            )
        case .score:
            self = .score(
                instructions: instructions,
                criteria: try container.decode([String].self, forKey: .criteria)
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .noul(instructions, criteria):
            try container.encode(Discriminator.noul, forKey: .type)
            try container.encode(instructions, forKey: .instructions)
            try container.encodeIfPresent(criteria, forKey: .criteria)
        case let .choice(instructions, criteria):
            try container.encode(Discriminator.choice, forKey: .type)
            try container.encode(instructions, forKey: .instructions)
            try container.encode(criteria, forKey: .criteria)
        case let .score(instructions, criteria):
            try container.encode(Discriminator.score, forKey: .type)
            try container.encode(instructions, forKey: .instructions)
            try container.encode(criteria, forKey: .criteria)
        }
    }
}

public struct CreateDecisionRequest: Codable, Equatable, Sendable {
    public let model: String
    public let input: [DecisionInputBlock]
    public let questions: [String: DecisionQuestion]

    public init(model: String, input: [DecisionInputBlock], questions: [String: DecisionQuestion]) {
        self.model = model
        self.input = input
        self.questions = questions
    }
}

public enum DecisionAnswer: Codable, Equatable, Sendable {
    case noul(noul: Double, confidence: Double)
    case choice(choice: String, probabilities: [String: Double], confidence: Double)
    case score(score: Double, probabilities: [String: Double], legend: [String: String], confidence: Double)

    private enum Discriminator: String, Codable {
        case noul
        case choice
        case score
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case noul
        case choice
        case score
        case probabilities
        case legend
        case confidence
    }

    public var confidence: Double {
        switch self {
        case let .noul(_, confidence):
            confidence
        case let .choice(_, _, confidence):
            confidence
        case let .score(_, _, _, confidence):
            confidence
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(Discriminator.self, forKey: .type)
        let confidence = try container.decode(Double.self, forKey: .confidence)
        switch type {
        case .noul:
            self = .noul(
                noul: try container.decode(Double.self, forKey: .noul),
                confidence: confidence
            )
        case .choice:
            self = .choice(
                choice: try container.decode(String.self, forKey: .choice),
                probabilities: try container.decode([String: Double].self, forKey: .probabilities),
                confidence: confidence
            )
        case .score:
            self = .score(
                score: try container.decode(Double.self, forKey: .score),
                probabilities: try container.decode([String: Double].self, forKey: .probabilities),
                legend: try container.decode([String: String].self, forKey: .legend),
                confidence: confidence
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .noul(noul, confidence):
            try container.encode(Discriminator.noul, forKey: .type)
            try container.encode(noul, forKey: .noul)
            try container.encode(confidence, forKey: .confidence)
        case let .choice(choice, probabilities, confidence):
            try container.encode(Discriminator.choice, forKey: .type)
            try container.encode(choice, forKey: .choice)
            try container.encode(probabilities, forKey: .probabilities)
            try container.encode(confidence, forKey: .confidence)
        case let .score(score, probabilities, legend, confidence):
            try container.encode(Discriminator.score, forKey: .type)
            try container.encode(score, forKey: .score)
            try container.encode(probabilities, forKey: .probabilities)
            try container.encode(legend, forKey: .legend)
            try container.encode(confidence, forKey: .confidence)
        }
    }
}

public enum ResponseModality: String, Codable, Equatable, Sendable {
    case text
    case image
    case audio
    case video
    case document
}

public struct ModalityTokens: Codable, Equatable, Sendable {
    public let modality: ResponseModality
    public let tokens: Int

    public init(modality: ResponseModality, tokens: Int) {
        self.modality = modality
        self.tokens = tokens
    }
}

public struct GroundingToolCount: Codable, Equatable, Sendable {
    public let type: String
    public let count: Int

    public init(type: String, count: Int) {
        self.type = type
        self.count = count
    }
}

public struct DecisionUsage: Codable, Equatable, Sendable {
    public let totalInputTokens: Int?
    public let initialInputTokens: Int?
    public let inputTokensByModality: [ModalityTokens]?
    public let totalCachedTokens: Int?
    public let cachedTokensByModality: [ModalityTokens]?
    public let totalOutputTokens: Int?
    public let outputTokensByModality: [ModalityTokens]?
    public let totalToolUseTokens: Int?
    public let toolUseTokensByModality: [ModalityTokens]?
    public let totalThoughtTokens: Int?
    public let totalTokens: Int?
    public let groundingToolCount: [GroundingToolCount]?
    public let cost: Double?

    private enum CodingKeys: String, CodingKey {
        case totalInputTokens = "total_input_tokens"
        case inputTokens = "input_tokens"
        case initialInputTokens = "initial_input_tokens"
        case inputTokensByModality = "input_tokens_by_modality"
        case totalCachedTokens = "total_cached_tokens"
        case cachedTokensByModality = "cached_tokens_by_modality"
        case totalOutputTokens = "total_output_tokens"
        case outputTokens = "output_tokens"
        case outputTokensByModality = "output_tokens_by_modality"
        case totalToolUseTokens = "total_tool_use_tokens"
        case toolUseTokensByModality = "tool_use_tokens_by_modality"
        case totalThoughtTokens = "total_thought_tokens"
        case totalTokens = "total_tokens"
        case groundingToolCount = "grounding_tool_count"
        case cost
    }

    public init(
        totalInputTokens: Int? = nil,
        initialInputTokens: Int? = nil,
        inputTokensByModality: [ModalityTokens]? = nil,
        totalCachedTokens: Int? = nil,
        cachedTokensByModality: [ModalityTokens]? = nil,
        totalOutputTokens: Int? = nil,
        outputTokensByModality: [ModalityTokens]? = nil,
        totalToolUseTokens: Int? = nil,
        toolUseTokensByModality: [ModalityTokens]? = nil,
        totalThoughtTokens: Int? = nil,
        totalTokens: Int? = nil,
        groundingToolCount: [GroundingToolCount]? = nil,
        cost: Double? = nil
    ) {
        self.totalInputTokens = totalInputTokens
        self.initialInputTokens = initialInputTokens
        self.inputTokensByModality = inputTokensByModality
        self.totalCachedTokens = totalCachedTokens
        self.cachedTokensByModality = cachedTokensByModality
        self.totalOutputTokens = totalOutputTokens
        self.outputTokensByModality = outputTokensByModality
        self.totalToolUseTokens = totalToolUseTokens
        self.toolUseTokensByModality = toolUseTokensByModality
        self.totalThoughtTokens = totalThoughtTokens
        self.totalTokens = totalTokens
        self.groundingToolCount = groundingToolCount
        self.cost = cost
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let googleInputTokens = try container.decodeIfPresent(Int.self, forKey: .totalInputTokens)
        let systemOneInputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens)
        let googleOutputTokens = try container.decodeIfPresent(Int.self, forKey: .totalOutputTokens)
        let systemOneOutputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens)

        totalInputTokens = googleInputTokens ?? systemOneInputTokens ?? 0
        initialInputTokens = try container.decodeIfPresent(Int.self, forKey: .initialInputTokens)
        inputTokensByModality = try container.decodeIfPresent([ModalityTokens].self, forKey: .inputTokensByModality)
        totalCachedTokens = try container.decodeIfPresent(Int.self, forKey: .totalCachedTokens)
        cachedTokensByModality = try container.decodeIfPresent([ModalityTokens].self, forKey: .cachedTokensByModality)
        totalOutputTokens = googleOutputTokens ?? systemOneOutputTokens ?? 0
        outputTokensByModality = try container.decodeIfPresent([ModalityTokens].self, forKey: .outputTokensByModality)
        totalToolUseTokens = try container.decodeIfPresent(Int.self, forKey: .totalToolUseTokens)
        toolUseTokensByModality = try container.decodeIfPresent([ModalityTokens].self, forKey: .toolUseTokensByModality)
        totalThoughtTokens = try container.decodeIfPresent(Int.self, forKey: .totalThoughtTokens)
        totalTokens = try container.decodeIfPresent(Int.self, forKey: .totalTokens)
        groundingToolCount = try container.decodeIfPresent([GroundingToolCount].self, forKey: .groundingToolCount)
        cost = try container.decodeIfPresent(Double.self, forKey: .cost)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(totalInputTokens, forKey: .totalInputTokens)
        try container.encodeIfPresent(initialInputTokens, forKey: .initialInputTokens)
        try container.encodeIfPresent(inputTokensByModality, forKey: .inputTokensByModality)
        try container.encodeIfPresent(totalCachedTokens, forKey: .totalCachedTokens)
        try container.encodeIfPresent(cachedTokensByModality, forKey: .cachedTokensByModality)
        try container.encodeIfPresent(totalOutputTokens, forKey: .totalOutputTokens)
        try container.encodeIfPresent(outputTokensByModality, forKey: .outputTokensByModality)
        try container.encodeIfPresent(totalToolUseTokens, forKey: .totalToolUseTokens)
        try container.encodeIfPresent(toolUseTokensByModality, forKey: .toolUseTokensByModality)
        try container.encodeIfPresent(totalThoughtTokens, forKey: .totalThoughtTokens)
        try container.encodeIfPresent(totalTokens, forKey: .totalTokens)
        try container.encodeIfPresent(groundingToolCount, forKey: .groundingToolCount)
        try container.encodeIfPresent(cost, forKey: .cost)
    }
}

public struct PromptFeedback: Codable, Equatable, Sendable {
    public let blockReason: String?

    private enum CodingKeys: String, CodingKey {
        case blockReason = "block_reason"
    }

    public init(blockReason: String? = nil) {
        self.blockReason = blockReason
    }
}

public struct CreateDecisionResponse: Codable, Equatable, Sendable {
    public let answers: [String: DecisionAnswer]
    public let usage: DecisionUsage?
    public let promptFeedback: PromptFeedback?

    private enum CodingKeys: String, CodingKey {
        case answers
        case usage
        case promptFeedback = "prompt_feedback"
    }

    public init(
        answers: [String: DecisionAnswer],
        usage: DecisionUsage? = nil,
        promptFeedback: PromptFeedback? = nil
    ) {
        self.answers = answers
        self.usage = usage
        self.promptFeedback = promptFeedback
    }
}

public enum DecisionsAPIError: Error, Equatable, Sendable {
    case invalidResponse
    case httpError(statusCode: Int, message: String)
    case paymentRequired(message: String)
    case rateLimited(retryAfter: TimeInterval?)
}
