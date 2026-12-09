import Foundation

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct RenditionResult: Codable, Equatable, Sendable {
    public let jpegData: Data
    public let width: Int
    public let height: Int
    public let decodeMs: Double
    public let encodeMs: Double
    public let usedFallbackFullDecode: Bool
    public let sha256Hex: String

    public init(
        jpegData: Data,
        width: Int,
        height: Int,
        decodeMs: Double,
        encodeMs: Double,
        usedFallbackFullDecode: Bool,
        sha256Hex: String
    ) {
        self.jpegData = jpegData
        self.width = width
        self.height = height
        self.decodeMs = decodeMs
        self.encodeMs = encodeMs
        self.usedFallbackFullDecode = usedFallbackFullDecode
        self.sha256Hex = sha256Hex
    }
}

public protocol RenditionExtractor: Sendable {
    func extractRendition(for asset: LogicalAsset, maximumPixelSize: Int) async throws -> RenditionResult
}

public protocol FeaturePrintExtractor: Sendable {
    func featurePrint(forJPEGData data: Data) async throws -> Data
    func featurePrintDistance(_ lhs: Data, _ rhs: Data) async throws -> Float
}

public protocol AnswerCache: Sendable {
    func cachedAnswer(forKey key: String) async throws -> DecisionAnswer?
    func storeAnswer(_ answer: DecisionAnswer, forKey key: String) async throws
}

public protocol MetadataOutputWriter: Sendable {
    func writeMetadata(
        _ update: XMPMetadataUpdate,
        for asset: LogicalAsset,
        options: ApplyOptions
    ) async throws -> [ApplyAction]
}
