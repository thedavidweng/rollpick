import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum RenditionExtractionError: Error, Equatable, Sendable {
    case invalidMaximumPixelSize
    case unreadableImage
    case undecodableImage
    case jpegEncodingFailed
}

public struct ImageIORenditionExtractor: RenditionExtractor, Sendable {
    public let jpegQuality: Double
    public let minimumAcceptableLongEdge: Int

    public init(jpegQuality: Double = 0.85, minimumAcceptableLongEdge: Int = 768) {
        self.jpegQuality = min(max(jpegQuality, 0), 1)
        self.minimumAcceptableLongEdge = max(1, minimumAcceptableLongEdge)
    }

    public func extractRendition(for asset: LogicalAsset, maximumPixelSize: Int) async throws -> RenditionResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result(catching: {
                    try self.extractRenditionSynchronously(for: asset, maximumPixelSize: maximumPixelSize)
                }))
            }
        }
    }

    private func extractRenditionSynchronously(for asset: LogicalAsset, maximumPixelSize: Int) throws -> RenditionResult {
        let decodeStart = ContinuousClock.now
        let decoded = try decodeImage(
            url: asset.primaryFileURL,
            format: asset.primaryFormat,
            maximumPixelSize: maximumPixelSize
        )
        let decodeMs = milliseconds(decodeStart.duration(to: ContinuousClock.now))

        let encodeStart = ContinuousClock.now
        let srgbImage = try makeSRGBImage(from: decoded.image)
        let jpegData = try encodeJPEG(srgbImage)
        let encodeMs = milliseconds(encodeStart.duration(to: ContinuousClock.now))
        let sha256Hex = SHA256.hash(data: jpegData).map { String(format: "%02x", $0) }.joined()

        return RenditionResult(
            jpegData: jpegData,
            width: srgbImage.width,
            height: srgbImage.height,
            decodeMs: decodeMs,
            encodeMs: encodeMs,
            usedFallbackFullDecode: decoded.usedFallbackFullDecode,
            sha256Hex: sha256Hex
        )
    }

    public func extractCGImageThumbnail(url: URL, maximumPixelSize: Int) throws -> CGImage {
        try decodeImage(
            url: url,
            format: AssetFormat(fileExtension: url.pathExtension),
            maximumPixelSize: maximumPixelSize
        ).image
    }

    private func decodeImage(
        url: URL,
        format: AssetFormat,
        maximumPixelSize: Int
    ) throws -> (image: CGImage, usedFallbackFullDecode: Bool) {
        guard maximumPixelSize > 0 else {
            throw RenditionExtractionError.invalidMaximumPixelSize
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw RenditionExtractionError.unreadableImage
        }

        if format == .raw {
            if let embeddedPreview = createThumbnail(
                from: source,
                maximumPixelSize: maximumPixelSize,
                alwaysDecodeFullImage: false
            ) {
                let sourceLongEdge = self.sourceLongEdge(from: source) ?? maximumPixelSize
                let minimumUsefulLongEdge = min(minimumAcceptableLongEdge, sourceLongEdge, maximumPixelSize)
                if max(embeddedPreview.width, embeddedPreview.height) >= minimumUsefulLongEdge {
                    return (embeddedPreview, false)
                }
            }
        }

        guard let image = createThumbnail(
            from: source,
            maximumPixelSize: maximumPixelSize,
            alwaysDecodeFullImage: true
        ) else {
            throw RenditionExtractionError.undecodableImage
        }
        return (image, true)
    }

    private func sourceLongEdge(from source: CGImageSource) -> Int? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
            let width = properties[kCGImagePropertyPixelWidth as String] as? NSNumber,
            let height = properties[kCGImagePropertyPixelHeight as String] as? NSNumber
        else {
            return nil
        }
        return max(width.intValue, height.intValue)
    }

    private func createThumbnail(
        from source: CGImageSource,
        maximumPixelSize: Int,
        alwaysDecodeFullImage: Bool
    ) -> CGImage? {
        let options: CFDictionary = [
            kCGImageSourceCreateThumbnailFromImageAlways: alwaysDecodeFullImage,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: !alwaysDecodeFullImage,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCache: false,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private func makeSRGBImage(from image: CGImage) throws -> CGImage {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        else {
            throw RenditionExtractionError.jpegEncodingFailed
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let output = context.makeImage() else {
            throw RenditionExtractionError.jpegEncodingFailed
        }
        return output
    }

    private func encodeJPEG(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw RenditionExtractionError.jpegEncodingFailed
        }
        let properties: CFDictionary = [
            kCGImageDestinationLossyCompressionQuality: jpegQuality
        ] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else {
            throw RenditionExtractionError.jpegEncodingFailed
        }
        return output as Data
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1_000_000_000_000_000
    }
}
