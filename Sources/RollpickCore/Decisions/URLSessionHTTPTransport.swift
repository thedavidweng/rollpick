import Foundation

public final class URLSessionHTTPTransport: HTTPTransport, Sendable {
    private let session: URLSession

    public init(timeoutInterval: TimeInterval = 60, maximumConnectionsPerHost: Int = 16) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeoutInterval
        configuration.timeoutIntervalForResource = timeoutInterval
        configuration.httpMaximumConnectionsPerHost = max(1, maximumConnectionsPerHost)
        configuration.waitsForConnectivity = false
        self.session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw DecisionsAPIError.invalidResponse
        }
        return (data, httpResponse)
    }

    deinit {
        session.invalidateAndCancel()
    }
}
