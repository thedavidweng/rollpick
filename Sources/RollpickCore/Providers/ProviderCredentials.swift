import Foundation

public enum APIKeyFormat: String, Sendable, Equatable, CaseIterable {
    case googleAIStudio
    case openRouter
    case unknown
}

public struct PastedAPIKey: Sendable, Equatable {
    public let key: String
    public let format: APIKeyFormat

    public init?(_ pasted: String) {
        let lines = pasted
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let firstLine = lines.first else {
            return nil
        }

        let cleanedLines = lines.map(Self.clean)
        let selected = cleanedLines.first { Self.format(for: $0) != .unknown } ?? Self.clean(firstLine)
        guard !selected.isEmpty, !selected.unicodeScalars.contains(where: Self.isInvalidKeyScalar) else {
            return nil
        }
        key = selected
        format = Self.format(for: selected)
    }

    public var masked: String {
        guard key.count >= 8 else {
            return "••••"
        }
        return "••••" + key.suffix(4)
    }

    private static func clean(_ line: String) -> String {
        var value = line.trimmingCharacters(in: .whitespacesAndNewlines)
        value = stripPrefix(#"^export\s+"#, from: value)
        // `NAME=value` or `NAME: value`, but never the `=` padding at the end of a base64 token.
        let unassigned = stripPrefix(#"^[A-Za-z_][A-Za-z0-9_]*(?:\s*=(?!=)\s*|:\s+)"#, from: value)
        if !unassigned.isEmpty {
            value = unassigned
        }
        value = stripPrefix(#"^(?:authorization|x-goog-api-key):\s+"#, from: value, caseInsensitive: true)
        value = stripPrefix(#"^bearer\s+"#, from: value, caseInsensitive: true)
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)

        if value.count >= 2, let first = value.first, let last = value.last,
            first == last, ["\"", "'", "`"].contains(first)
        {
            value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    private static func stripPrefix(_ pattern: String, from value: String, caseInsensitive: Bool = false) -> String {
        var options: String.CompareOptions = [.regularExpression, .anchored]
        if caseInsensitive {
            options.insert(.caseInsensitive)
        }
        guard let range = value.range(of: pattern, options: options) else {
            return value
        }
        return String(value[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func format(for key: String) -> APIKeyFormat {
        if key.range(of: #"^AIza[0-9A-Za-z_-]{35}$"#, options: .regularExpression) != nil {
            return .googleAIStudio
        }
        if key.hasPrefix("sk-or-"), key.count >= 20 {
            return .openRouter
        }
        return .unknown
    }

    private static func isInvalidKeyScalar(_ scalar: UnicodeScalar) -> Bool {
        CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
    }
}

public enum ProviderConnectionStatus: Sendable, Equatable {
    case connected(detail: String?)
    case invalidKey(message: String)
    case unreachable(message: String)
    case unexpected(statusCode: Int, message: String)
}

public enum ProviderConnectionCheck {
    public static func googleAIStudio(
        key: String,
        transport: any HTTPTransport = URLSessionHTTPTransport(timeoutInterval: 10)
    ) async -> ProviderConnectionStatus {
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")!)
        request.httpMethod = "GET"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        return await check(
            request,
            transport: transport,
            invalidStatusCodes: [400, 401, 403],
            invalidMessage: "Google AI Studio rejected this key.",
            detail: { _ in nil }
        )
    }

    public static func openRouter(
        key: String,
        transport: any HTTPTransport = URLSessionHTTPTransport(timeoutInterval: 10)
    ) async -> ProviderConnectionStatus {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return await check(
            request,
            transport: transport,
            invalidStatusCodes: [401, 403],
            invalidMessage: "OpenRouter rejected this key.",
            detail: openRouterDetail
        )
    }

    private static func check(
        _ request: URLRequest,
        transport: any HTTPTransport,
        invalidStatusCodes: Set<Int>,
        invalidMessage: String,
        detail: (Data) -> String?
    ) async -> ProviderConnectionStatus {
        do {
            let (data, response) = try await transport.send(request)
            if response.statusCode == 200 {
                return .connected(detail: detail(data))
            }
            let message = errorMessage(from: data)
            if invalidStatusCodes.contains(response.statusCode) {
                return .invalidKey(message: message ?? invalidMessage)
            }
            return .unexpected(statusCode: response.statusCode, message: message ?? "HTTP \(response.statusCode)")
        } catch {
            return .unreachable(message: error.localizedDescription)
        }
    }

    private static func openRouterDetail(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let payload = object["data"] as? [String: Any],
            let remaining = payload["limit_remaining"] as? NSNumber
        else {
            return nil
        }
        return String(format: "$%.2f credit left", remaining.doubleValue)
    }

    private static func errorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = object["error"] as? [String: Any],
            let message = error["message"] as? String,
            !message.isEmpty
        else {
            return nil
        }
        return message
    }
}
