import Foundation

public struct DecisionsAPIClient: Sendable {
    public let apiKey: String
    public let baseURL: URL
    public let endpointURL: URL
    public let wireFormat: DecisionsWireFormat
    public let authMode: DecisionsAuthMode
    public let modelOverride: String?
    public let transport: any HTTPTransport
    public let maxRetries: Int
    public let baseRetryDelay: TimeInterval

    public init(
        apiKey: String,
        baseURL: URL = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!,
        wireFormat: DecisionsWireFormat = .googleNative,
        endpointURL: URL? = nil,
        authMode: DecisionsAuthMode? = nil,
        modelOverride: String? = nil,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        maxRetries: Int = 4,
        baseRetryDelay: TimeInterval = 0.5
    ) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.endpointURL = endpointURL ?? Self.defaultEndpointURL(for: baseURL)
        self.wireFormat = wireFormat
        self.authMode = authMode ?? (wireFormat == .googleNative ? .googleAPIKeyHeader : .bearerToken)
        if let modelOverride = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !modelOverride.isEmpty {
            self.modelOverride = modelOverride
        } else {
            self.modelOverride = nil
        }
        self.transport = transport
        self.maxRetries = max(0, maxRetries)
        self.baseRetryDelay = max(0, baseRetryDelay)
    }

    public static func googleAIStudio(
        apiKey: String,
        transport: any HTTPTransport = URLSessionHTTPTransport()
    ) -> DecisionsAPIClient {
        DecisionsAPIClient(apiKey: apiKey, transport: transport)
    }

    public static func openRouter(
        apiKey: String,
        model: String,
        transport: any HTTPTransport = URLSessionHTTPTransport()
    ) -> DecisionsAPIClient {
        let endpointURL = URL(string: "https://openrouter.ai/api/alpha/decisions")!
        return DecisionsAPIClient(
            apiKey: apiKey,
            baseURL: endpointURL,
            wireFormat: .systemOne,
            endpointURL: endpointURL,
            authMode: .bearerToken,
            modelOverride: model,
            transport: transport
        )
    }

    public static func systemOne(
        endpointURL: URL,
        apiKey: String = "",
        model: String? = nil,
        transport: any HTTPTransport = URLSessionHTTPTransport()
    ) -> DecisionsAPIClient {
        DecisionsAPIClient(
            apiKey: apiKey,
            baseURL: endpointURL,
            wireFormat: .systemOne,
            endpointURL: endpointURL,
            authMode: apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? DecisionsAuthMode.none : DecisionsAuthMode.bearerToken,
            modelOverride: model,
            transport: transport
        )
    }

    public func createDecision(_ request: CreateDecisionRequest) async throws -> CreateDecisionResponse {
        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        applyAuth(to: &urlRequest)
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try encode(request)

        var lastRetryAfter: TimeInterval?
        for attempt in 0...maxRetries {
            do {
                let (data, response) = try await transport.send(urlRequest)
                switch response.statusCode {
                case 200...299:
                    do {
                        return try JSONDecoder().decode(CreateDecisionResponse.self, from: data)
                    } catch {
                        throw DecisionsAPIError.invalidResponse
                    }
                case 402:
                    throw DecisionsAPIError.paymentRequired(message: errorMessage(from: data, statusCode: response.statusCode))
                case 429:
                    lastRetryAfter = retryAfter(from: response)
                    if attempt < maxRetries {
                        try await sleepBeforeRetry(attempt: attempt, retryAfter: lastRetryAfter)
                        continue
                    }
                    throw DecisionsAPIError.rateLimited(retryAfter: lastRetryAfter)
                case 500...599:
                    if attempt < maxRetries {
                        try await sleepBeforeRetry(attempt: attempt, retryAfter: nil)
                        continue
                    }
                    throw DecisionsAPIError.httpError(
                        statusCode: response.statusCode,
                        message: errorMessage(from: data, statusCode: response.statusCode)
                    )
                default:
                    throw DecisionsAPIError.httpError(
                        statusCode: response.statusCode,
                        message: errorMessage(from: data, statusCode: response.statusCode)
                    )
                }
            } catch let error as DecisionsAPIError {
                throw error
            } catch {
                if isCancellation(error) || attempt == maxRetries {
                    throw error
                }
                try await sleepBeforeRetry(attempt: attempt, retryAfter: nil)
            }
        }
        throw DecisionsAPIError.invalidResponse
    }

    public func buildSinglePhotoRequest(
        jpegData: Data,
        rubric: RubricConfig,
        questionKeys: Set<String>? = nil
    ) -> CreateDecisionRequest {
        var questions: [String: DecisionQuestion] = [:]
        for gate in rubric.hardGates where questionKeys?.contains(gate.id) ?? true {
            questions[gate.id] = .noul(instructions: gate.instructions, criteria: gate.criteria)
        }
        for score in rubric.aestheticScores where questionKeys?.contains(score.id) ?? true {
            questions[score.id] = .score(
                instructions: score.instructions,
                criteria: score.levels.sorted { $0.score < $1.score }.map(\.description)
            )
        }
        return CreateDecisionRequest(
            model: effectiveModel(fallback: rubric.model),
            input: [.image(data: jpegData, resolution: rubric.resolution)],
            questions: questions
        )
    }

    public func buildBurstComparisonRequest(
        candidates: [(label: String, jpegData: Data)],
        rubric: RubricConfig
    ) -> CreateDecisionRequest {
        var input: [DecisionInputBlock] = []
        var criteria: [String: String] = [:]
        for candidate in candidates {
            let displayLabel = candidate.label.hasPrefix("Photo ") ? candidate.label : "Photo \(candidate.label)"
            input.append(.text(displayLabel))
            input.append(.image(data: candidate.jpegData, resolution: rubric.resolution))
            criteria[candidate.label] = "Choose \(displayLabel) when it is the strongest frame in this closed set."
        }
        criteria["tie"] = "Choose tie when no frame is meaningfully better than the others."

        var instructions = rubric.burstComparison.instructions
        if !rubric.burstComparison.tieBreakers.isEmpty {
            instructions += "\nWhen frames are close, compare them in this order: \(rubric.burstComparison.tieBreakers.joined(separator: "; "))."
        }

        return CreateDecisionRequest(
            model: effectiveModel(fallback: rubric.model),
            input: input,
            questions: [
                rubric.burstComparison.id: .choice(instructions: instructions, criteria: criteria)
            ]
        )
    }

    public func effectiveModel(fallback: String) -> String {
        modelOverride ?? fallback
    }

    private func encode(_ request: CreateDecisionRequest) throws -> Data {
        switch wireFormat {
        case .googleNative:
            guard let modelOverride else {
                return try JSONEncoder().encode(request)
            }
            return try JSONEncoder().encode(
                CreateDecisionRequest(model: modelOverride, input: request.input, questions: request.questions)
            )
        case .systemOne:
            let effectiveRequest = CreateDecisionRequest(
                model: effectiveModel(fallback: request.model),
                input: request.input,
                questions: request.questions
            )
            return try JSONEncoder().encode(SystemOneDecisionRequest(request: effectiveRequest))
        }
    }

    private func applyAuth(to request: inout URLRequest) {
        switch authMode {
        case .googleAPIKeyHeader:
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        case .bearerToken:
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        case .none:
            break
        }
    }

    private static func defaultEndpointURL(for baseURL: URL) -> URL {
        let path = baseURL.path
        if path.hasSuffix("/decisions") {
            return baseURL
        }
        if path.hasSuffix("/v1beta") {
            return baseURL.appendingPathComponent("decisions")
        }
        return baseURL.appendingPathComponent("v1beta").appendingPathComponent("decisions")
    }

    private func errorMessage(from data: Data, statusCode: Int) -> String {
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data),
            let message = envelope.error?.message,
            !message.isEmpty
        {
            return message
        }
        if let body = String(data: data, encoding: .utf8), !body.isEmpty {
            return body
        }
        return "HTTP \(statusCode)"
    }

    private func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else {
            return nil
        }
        if let seconds = TimeInterval(value) {
            return max(0, seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }

    private func sleepBeforeRetry(attempt: Int, retryAfter: TimeInterval?) async throws {
        let exponential = baseRetryDelay * pow(2.0, Double(attempt))
        let jittered = exponential == 0 ? 0 : Double.random(in: 0...exponential)
        let delay = max(retryAfter ?? 0, jittered)
        guard delay > 0 else {
            return
        }
        try await Task.sleep(for: .seconds(delay))
    }

    private func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError {
            return true
        }
        return (error as? URLError)?.code == .cancelled
    }

    private struct ErrorEnvelope: Decodable {
        let error: ErrorBody?
    }

    private struct ErrorBody: Decodable {
        let message: String?
    }
}

private struct SystemOneDecisionRequest: Encodable {
    let model: String
    let state: [State]
    let questions: [String: Question]

    init(request: CreateDecisionRequest) {
        model = request.model
        state = request.input.map(State.init(block:))
        questions = request.questions.mapValues(Question.init(question:))
    }

    struct State: Encodable {
        let block: DecisionInputBlock

        private enum CodingKeys: String, CodingKey {
            case type
            case imageURL = "image_url"
        }

        func encode(to encoder: any Encoder) throws {
            switch block.type {
            case .text:
                guard let text = block.text else {
                    throw EncodingError.invalidValue(
                        block,
                        EncodingError.Context(codingPath: encoder.codingPath, debugDescription: "text blocks require text")
                    )
                }
                var container = encoder.singleValueContainer()
                try container.encode(text)
            case .image:
                guard let data = block.data else {
                    throw EncodingError.invalidValue(
                        block,
                        EncodingError.Context(codingPath: encoder.codingPath, debugDescription: "image blocks require data")
                    )
                }
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode("image_url", forKey: .type)
                try container.encode(
                    ImageURL(
                        url: "data:\(block.mimeType ?? "image/jpeg");base64,\(data)",
                        detail: detail(for: block.resolution)
                    ),
                    forKey: .imageURL
                )
            default:
                throw EncodingError.invalidValue(
                    block,
                    EncodingError.Context(
                        codingPath: encoder.codingPath,
                        debugDescription: "System One wire format supports only text and image blocks"
                    )
                )
            }
        }

        private func detail(for resolution: MediaResolution?) -> String? {
            switch resolution {
            case .some(.low):
                "low"
            case .some(.high):
                "high"
            case .some(.medium), .some(.ultraHigh), .none:
                nil
            }
        }
    }

    struct ImageURL: Encodable {
        let url: String
        let detail: String?
    }

    struct Question: Encodable {
        let question: DecisionQuestion

        private enum Discriminator: String, Encodable {
            case noul
            case choice
            case score
        }

        private enum CodingKeys: String, CodingKey {
            case type
            case instructions
            case criteria
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch question {
            case let .noul(instructions, criteria):
                try container.encode(Discriminator.noul, forKey: .type)
                try container.encode(instructions, forKey: .instructions)
                if let criteria {
                    try container.encode(NoulCriteriaWire(criteria: criteria), forKey: .criteria)
                }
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

    struct NoulCriteriaWire: Encodable {
        let criteria: NoulCriteria

        private enum CodingKeys: String, CodingKey {
            case trueDescription = "true"
            case falseDescription = "false"
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(criteria.trueDescription, forKey: .trueDescription)
            try container.encodeIfPresent(criteria.falseDescription, forKey: .falseDescription)
        }
    }
}
