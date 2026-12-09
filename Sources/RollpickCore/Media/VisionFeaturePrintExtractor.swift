import Foundation
import Vision

public enum FeaturePrintExtractionError: Error, Equatable, Sendable {
    case missingFeaturePrint
    case invalidSerializedFeaturePrint
}

public struct VisionFeaturePrintExtractor: FeaturePrintExtractor, Sendable {
    public init() {}

    public func featurePrint(forJPEGData data: Data) async throws -> Data {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(data: data, options: [:])
        try handler.perform([request])
        guard let observation = request.results?.first else {
            throw FeaturePrintExtractionError.missingFeaturePrint
        }
        return try NSKeyedArchiver.archivedData(withRootObject: observation, requiringSecureCoding: true)
    }

    public func featurePrintDistance(_ lhs: Data, _ rhs: Data) async throws -> Float {
        guard let first = try NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: lhs),
            let second = try NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: rhs)
        else {
            throw FeaturePrintExtractionError.invalidSerializedFeaturePrint
        }
        var distance: Float = 0
        try first.computeDistance(&distance, to: second)
        return distance
    }
}
