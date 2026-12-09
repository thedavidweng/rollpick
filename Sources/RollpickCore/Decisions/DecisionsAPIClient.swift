import Foundation

public struct DecisionsAPIClient: Sendable {
    public let apiKey: String
    public let baseURL: URL
    public let transport: any HTTPTransport
    public let maxRetries: Int
    public let baseRetryDelay: TimeInterval

    public init(
        apiKey: String,
        baseURL: URL = URL(string: "https://generativelanguage.googleapis.com")!,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        maxRetries: Int = 4,
        baseRetryDelay: TimeInterval = 0.5
    ) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.transport = transport
        self.maxRetries = max(0, maxRetries)
        self.baseRetryDelay = max(0, baseRetryDelay)
    }

    public func createDecision(_ request: CreateDecisionRequest) async throws -> CreateDecisionResponse {
        var urlRequest = URLRequest(url: Self.endpointURL(for: baseURL))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(request)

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
            model: rubric.model,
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
            instructions += "\nBreak ties in this order: \(rubric.burstComparison.tieBreakers.joined(separator: "; "))."
        }

        return CreateDecisionRequest(
            model: rubric.model,
            input: input,
            questions: [
                rubric.burstComparison.id: .choice(instructions: instructions, criteria: criteria)
            ]
        )
    }

    private static func endpointURL(for baseURL: URL) -> URL {
        let path = baseURL.path
        if path.hasSuffix("/v1beta/decisions") {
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
