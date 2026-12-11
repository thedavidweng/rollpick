import Foundation
import Testing

@testable import RollpickCore

private let googleKey = "AIza" + String(repeating: "A", count: 35)
private let openRouterKey = "sk-or-v1-" + String(repeating: "0", count: 64)

struct ProviderCredentialsTests {
    @Test func parsesBareProviderKeys() throws {
        let google = try #require(PastedAPIKey(googleKey))
        #expect(google.key == googleKey)
        #expect(google.format == .googleAIStudio)

        let openRouter = try #require(PastedAPIKey(openRouterKey))
        #expect(openRouter.key == openRouterKey)
        #expect(openRouter.format == .openRouter)
    }

    @Test func cleansEnvironmentBearersHeadersAndQuotes() throws {
        let cases: [(String, String, APIKeyFormat)] = [
            ("export OPENROUTER_API_KEY=\"\(openRouterKey)\"", openRouterKey, .openRouter),
            ("GEMINI_API_KEY=\(googleKey)", googleKey, .googleAIStudio),
            ("Bearer \(openRouterKey)", openRouterKey, .openRouter),
            ("Authorization: Bearer \(openRouterKey)", openRouterKey, .openRouter),
            ("x-goog-api-key: \(googleKey)", googleKey, .googleAIStudio),
            ("'\(openRouterKey)'", openRouterKey, .openRouter),
        ]

        for (pasted, expectedKey, expectedFormat) in cases {
            let parsed = try #require(PastedAPIKey(pasted))
            #expect(parsed.key == expectedKey)
            #expect(parsed.format == expectedFormat)
        }
    }

    @Test func keepsBase64PaddingInCustomTokens() throws {
        #expect(PastedAPIKey("YWJjZA==")?.key == "YWJjZA==")
        #expect(PastedAPIKey("YWJjZGU=")?.key == "YWJjZGU=")
        #expect(PastedAPIKey("ROLLPICK_API_KEY=YWJjZA==")?.key == "YWJjZA==")
    }

    @Test func picksFirstKnownKeyFromMultilinePaste() throws {
        let pasted = """
            OTHER_API_KEY=not-a-provider-key
            some custom value
            export GEMINI_API_KEY="\(googleKey)"
            \(openRouterKey)
            """

        let parsed = try #require(PastedAPIKey(pasted))

        #expect(parsed.key == googleKey)
        #expect(parsed.format == .googleAIStudio)
    }

    @Test func acceptsUnknownKeysAndMasksThem() throws {
        let parsed = try #require(PastedAPIKey("custom-secret"))

        #expect(parsed.format == .unknown)
        #expect(parsed.masked == "••••cret")
        #expect(PastedAPIKey("tiny")?.masked == "••••")
    }

    @Test func rejectsWhitespaceAndKeysWithInnerWhitespace() {
        #expect(PastedAPIKey(" \n\t") == nil)
        #expect(PastedAPIKey("sk-or-v1-not valid") == nil)
    }

    @Test func googleCheckUsesKeyHeaderAndReportsConnected() async {
        let transport = StubHTTPTransport(statusCode: 200, body: "{}")

        let status = await ProviderConnectionCheck.googleAIStudio(key: googleKey, transport: transport)

        #expect(status == .connected(detail: nil))
        let request = await transport.request
        #expect(request?.httpMethod == "GET")
        #expect(request?.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")
        #expect(request?.value(forHTTPHeaderField: "x-goog-api-key") == googleKey)
    }

    @Test func googleInvalidKeyUsesAPIErrorMessage() async {
        let transport = StubHTTPTransport(statusCode: 400, body: #"{"error":{"message":"API key not valid."}}"#)

        let status = await ProviderConnectionCheck.googleAIStudio(key: googleKey, transport: transport)

        #expect(status == .invalidKey(message: "API key not valid."))
    }

    @Test func openRouterCheckUsesBearerAndFormatsCredit() async {
        let transport = StubHTTPTransport(statusCode: 200, body: #"{"data":{"limit_remaining":4.2}}"#)

        let status = await ProviderConnectionCheck.openRouter(key: openRouterKey, transport: transport)

        #expect(status == .connected(detail: "$4.20 credit left"))
        let request = await transport.request
        #expect(request?.httpMethod == "GET")
        #expect(request?.url?.absoluteString == "https://openrouter.ai/api/v1/key")
        #expect(request?.value(forHTTPHeaderField: "Authorization") == "Bearer \(openRouterKey)")
    }

    @Test func openRouterCreditCanBeMissing() async {
        let transport = StubHTTPTransport(statusCode: 200, body: #"{"data":{"limit_remaining":null}}"#)

        let status = await ProviderConnectionCheck.openRouter(key: openRouterKey, transport: transport)

        #expect(status == .connected(detail: nil))
    }

    @Test func openRouterUnauthorizedIsInvalidKey() async {
        let transport = StubHTTPTransport(statusCode: 401, body: #"{"error":{"message":"Invalid API key."}}"#)

        let status = await ProviderConnectionCheck.openRouter(key: openRouterKey, transport: transport)

        #expect(status == .invalidKey(message: "Invalid API key."))
    }

    @Test func transportErrorIsUnreachable() async {
        let transport = StubHTTPTransport(throwsNotConnected: true)

        let status = await ProviderConnectionCheck.googleAIStudio(key: googleKey, transport: transport)

        guard case .unreachable(let message) = status else {
            Issue.record("expected unreachable, got \(status)")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test func serverErrorIsUnexpected() async {
        let transport = StubHTTPTransport(statusCode: 500, body: "")

        let status = await ProviderConnectionCheck.openRouter(key: openRouterKey, transport: transport)

        #expect(status == .unexpected(statusCode: 500, message: "HTTP 500"))
    }
}

private actor StubHTTPTransport: HTTPTransport {
    private(set) var request: URLRequest?
    private let statusCode: Int
    private let body: String
    private let throwsNotConnected: Bool

    init(statusCode: Int, body: String) {
        self.statusCode = statusCode
        self.body = body
        self.throwsNotConnected = false
    }

    init(throwsNotConnected: Bool) {
        self.statusCode = 0
        self.body = ""
        self.throwsNotConnected = throwsNotConnected
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        self.request = request
        if throwsNotConnected {
            throw URLError(.notConnectedToInternet)
        }
        let response = HTTPURLResponse(
            url: try #require(request.url),
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        return (Data(body.utf8), response)
    }
}
