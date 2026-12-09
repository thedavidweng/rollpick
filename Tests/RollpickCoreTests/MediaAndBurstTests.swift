import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import RollpickCore

struct MediaAndBurstTests {
    @Test func scannerPairsRawAndJPEGAndExcludesNoiseDeterministically() throws {
        let rootURL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let jpegData = try makeJPEGData(width: 64, height: 48, seed: 1)
        let rawData = Data([0x52, 0x41, 0x57, 0x21])
        let rawURL = try writeFile(data: rawData, rootURL: rootURL, relativePath: "IMG_0001.dng")
        let pairedJPEGURL = try writeFile(data: jpegData, rootURL: rootURL, relativePath: "img_0001.JPG")
        let standaloneURL = try writeFile(data: jpegData, rootURL: rootURL, relativePath: "nested/IMG_0002.jpg")

        _ = try writeFile(data: jpegData, rootURL: rootURL, relativePath: "@eaDir/IGNORED.jpg")
        _ = try writeFile(data: jpegData, rootURL: rootURL, relativePath: ".sb-cache/IGNORED.jpg")
        _ = try writeFile(data: jpegData, rootURL: rootURL, relativePath: ".git/IGNORED.jpg")
        _ = try writeFile(data: jpegData, rootURL: rootURL, relativePath: "._IMG_0001.jpg")
        _ = try writeFile(data: Data([0]), rootURL: rootURL, relativePath: ".DS_Store")
        _ = try writeFile(data: Data([0]), rootURL: rootURL, relativePath: "IMG_0001.xmp")
        _ = try writeFile(data: Data([0]), rootURL: rootURL, relativePath: "IMG_0001.acr")
        _ = try writeFile(data: Data([0]), rootURL: rootURL, relativePath: "IMG_0001.pp3")
        _ = try writeFile(data: Data([0]), rootURL: rootURL, relativePath: "IMG_0001.photo-edit")
        _ = try writeFile(data: Data([0]), rootURL: rootURL, relativePath: "IMG_0001.mp4")

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        try setFileDate(baseDate.addingTimeInterval(10), url: rawURL)
        try setFileDate(baseDate, url: standaloneURL)

        let scanner = DirectoryScanner()
        let assets = try scanner.scan(rootURL: rootURL)
        let secondScan = try scanner.scan(rootURL: rootURL)

        #expect(assets == secondScan)
        #expect(assets.count == 2)
        #expect(assets.map(\.captureStem) == ["IMG_0002", "IMG_0001"])

        let pairedAsset = try #require(assets.first { $0.captureStem == "IMG_0001" })
        #expect(pairedAsset.primaryFileURL == rawURL)
        #expect(pairedAsset.pairedRawFileURLs.isEmpty)
        #expect(pairedAsset.pairedJPEGFileURLs == [pairedJPEGURL])
        #expect(pairedAsset.fileSizeBytes == Int64(rawData.count))
        #expect(pairedAsset.captureDate == baseDate.addingTimeInterval(10))
        #expect(assets.allSatisfy { !$0.primaryFileURL.lastPathComponent.hasPrefix("IGNORED") })
        #expect(assets.allSatisfy { !$0.primaryFileURL.lastPathComponent.hasPrefix("._") })
    }

    @Test func scannerCanExcludeCuratedSubdirectories() throws {
        let rootURL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let jpegData = try makeJPEGData(width: 32, height: 24, seed: 2)
        _ = try writeFile(data: jpegData, rootURL: rootURL, relativePath: "IMG_0100.jpg")
        _ = try writeFile(data: jpegData, rootURL: rootURL, relativePath: "reject/IMG_0101.jpg")

        let inclusiveAssets = try DirectoryScanner().scan(rootURL: rootURL)
        let exclusiveAssets = try DirectoryScanner(excludeCuratedSubdirs: true).scan(rootURL: rootURL)

        #expect(inclusiveAssets.count == 2)
        #expect(exclusiveAssets.count == 1)
        #expect(exclusiveAssets.first?.captureStem == "IMG_0100")
    }

    @Test func scannerReadsEXIFCaptureMetadata() throws {
        let rootURL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let exifProperties: [String: Any] = [
            kCGImagePropertyExifDateTimeOriginal as String: "2024:01:02 03:04:05",
            kCGImagePropertyExifSubsecTimeOriginal as String: "123",
            kCGImagePropertyExifLensModel as String: "Test Lens",
        ]
        let tiffProperties: [String: Any] = [
            kCGImagePropertyTIFFModel as String: "Test Camera"
        ]
        let jpegData = try makeJPEGData(
            width: 64,
            height: 48,
            seed: 3,
            exifProperties: exifProperties,
            tiffProperties: tiffProperties
        )
        let jpegURL = try writeFile(data: jpegData, rootURL: rootURL, relativePath: "IMG_0200.jpg")

        let asset = try #require(DirectoryScanner(recursive: false).scan(rootURL: rootURL).first)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let expectedDate = try #require(formatter.date(from: "2024:01:02 03:04:05")).addingTimeInterval(0.123)
        #expect(asset.primaryFileURL == jpegURL)
        #expect(abs((asset.captureDate?.timeIntervalSince(expectedDate)) ?? 1) < 0.001)
        #expect(asset.cameraModel == "Test Camera")
        #expect(asset.lensModel == "Test Lens")
    }

    @Test func renditionProducesOrientedJPEGAndStableSHA256() async throws {
        let rootURL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let sourceData = try makeJPEGData(width: 320, height: 200, seed: 7, orientation: 6)
        let sourceURL = try writeFile(data: sourceData, rootURL: rootURL, relativePath: "oriented.jpg")
        let asset = LogicalAsset(
            captureStem: "oriented",
            primaryFileURL: sourceURL,
            fileSizeBytes: Int64(sourceData.count)
        )
        let extractor = ImageIORenditionExtractor()

        let first = try await extractor.extractRendition(for: asset, maximumPixelSize: 320)
        let second = try await extractor.extractRendition(for: asset, maximumPixelSize: 320)
        let thumbnail = try extractor.extractCGImageThumbnail(url: sourceURL, maximumPixelSize: 320)

        #expect(first.width == 200)
        #expect(first.height == 320)
        #expect(thumbnail.width == 200)
        #expect(thumbnail.height == 320)
        #expect(first.usedFallbackFullDecode)
        #expect(first.jpegData.starts(with: [0xff, 0xd8]))
        #expect(first.sha256Hex.count == 64)
        #expect(first.sha256Hex == second.sha256Hex)
        #expect(first.jpegData == second.jpegData)
        #expect(first.decodeMs >= 0)
        #expect(first.encodeMs >= 0)
    }

    @Test func renditionIgnoresTinyEmbeddedEXIFThumbnailForJPEG() async throws {
        let rootURL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let fullJPEG = try makeJPEGData(width: 1_536, height: 1_024, seed: 11)
        let tinyJPEG = try makeJPEGData(width: 160, height: 120, seed: 11)
        let exifJPEG = try jpegByEmbeddingEXIFThumbnail(tinyJPEG, in: fullJPEG)
        let sourceURL = try writeFile(data: exifJPEG, rootURL: rootURL, relativePath: "embedded-thumbnail.jpg")
        let asset = LogicalAsset(
            captureStem: "embedded-thumbnail",
            primaryFileURL: sourceURL,
            fileSizeBytes: Int64(exifJPEG.count)
        )

        let embeddedPreview = try #require(embeddedPreviewImage(from: sourceURL, maximumPixelSize: 1_536))
        #expect(max(embeddedPreview.width, embeddedPreview.height) == 160)

        let result = try await ImageIORenditionExtractor().extractRendition(for: asset, maximumPixelSize: 1_536)
        #expect(result.width == 1_536)
        #expect(result.height == 1_024)
        #expect(result.usedFallbackFullDecode)
        #expect(max(result.width, result.height) > 160)
    }

    @Test func visionFeaturePrintDistanceSeparatesIdenticalAndDistinctImages() async throws {
        let firstJPEG = try makeJPEGData(width: 512, height: 384, seed: 21)
        let secondJPEG = try makeJPEGData(width: 512, height: 384, seed: 22)
        let extractor = VisionFeaturePrintExtractor()

        let firstPrint = try await extractor.featurePrint(forJPEGData: firstJPEG)
        let repeatedFirstPrint = try await extractor.featurePrint(forJPEGData: firstJPEG)
        let secondPrint = try await extractor.featurePrint(forJPEGData: secondJPEG)

        let identicalDistance = try await extractor.featurePrintDistance(firstPrint, repeatedFirstPrint)
        let distinctDistance = try await extractor.featurePrintDistance(firstPrint, secondPrint)

        #expect(identicalDistance <= 0.000_001)
        #expect(distinctDistance > 0)
    }

    @Test func burstClustererUsesTimestampWindowAndLeavesSingletonsUnassigned() throws {
        let rootURL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let assets = [
            logicalAsset(rootURL: rootURL, stem: "late", date: baseDate.addingTimeInterval(5)),
            logicalAsset(rootURL: rootURL, stem: "first", date: baseDate),
            logicalAsset(rootURL: rootURL, stem: "second", date: baseDate.addingTimeInterval(1)),
        ]

        let result = try BurstClusterer().cluster(assets: assets)

        #expect(result.groups.count == 1)
        #expect(result.groups.first?.id == "burst-0001")
        #expect(result.groups.first?.count == 2)
        #expect(result.assets.map(\.captureStem) == ["first", "second", "late"])
        #expect(result.assets[0].burstGroupID == "burst-0001")
        #expect(result.assets[1].burstGroupID == "burst-0001")
        #expect(result.assets[2].burstGroupID == nil)
    }

    @Test func burstClustererSplitsVisuallyDistinctFramesDespiteCloseTimestamps() async throws {
        let rootURL = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let assets = (0..<4).map {
            logicalAsset(rootURL: rootURL, stem: "frame-\($0)", date: baseDate.addingTimeInterval(Double($0) * 0.5))
        }

        let firstJPEG = try makeJPEGData(width: 512, height: 384, seed: 31)
        let secondJPEG = try makeJPEGData(width: 512, height: 384, seed: 32)
        let visionExtractor = VisionFeaturePrintExtractor()
        let firstPrint = try await visionExtractor.featurePrint(forJPEGData: firstJPEG)
        let secondPrint = try await visionExtractor.featurePrint(forJPEGData: secondJPEG)
        let distinctDistance = try await visionExtractor.featurePrintDistance(firstPrint, secondPrint)
        #expect(distinctDistance > 0)

        let featurePrints = [
            assets[0].primaryFileURL: firstPrint,
            assets[1].primaryFileURL: firstPrint,
            assets[2].primaryFileURL: secondPrint,
            assets[3].primaryFileURL: secondPrint,
        ]
        let clusterer = BurstClusterer(maxVisualDistance: distinctDistance / 2)
        let result = try clusterer.cluster(assets: assets, featurePrintsByPrimaryURL: featurePrints)

        #expect(result.groups.count == 2)
        #expect(result.groups.map(\.id) == ["burst-0001", "burst-0002"])
        #expect(result.assets[0].burstGroupID == "burst-0001")
        #expect(result.assets[1].burstGroupID == "burst-0001")
        #expect(result.assets[2].burstGroupID == "burst-0002")
        #expect(result.assets[3].burstGroupID == "burst-0002")
    }

    private func logicalAsset(rootURL: URL, stem: String, date: Date?) -> LogicalAsset {
        let url = rootURL.appendingPathComponent("\(stem).jpg")
        return LogicalAsset(captureStem: stem, primaryFileURL: url, captureDate: date, fileSizeBytes: 1)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollpick-media-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL
    }

    private func writeFile(data: Data, rootURL: URL, relativePath: String) throws -> URL {
        var url = rootURL
        for component in relativePath.split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url)
        return url.standardizedFileURL
    }

    private func setFileDate(_ date: Date, url: URL) throws {
        try FileManager.default.setAttributes(
            [.creationDate: date, .modificationDate: date],
            ofItemAtPath: url.path
        )
    }

    private func makeJPEGData(
        width: Int,
        height: Int,
        seed: UInt64,
        orientation: Int? = nil,
        exifProperties: [String: Any]? = nil,
        tiffProperties: [String: Any]? = nil
    ) throws -> Data {
        let image = try makeCGImage(width: width, height: height, seed: seed)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw TestFixtureError.imageEncodingFailed
        }
        var properties: [String: Any] = [
            kCGImageDestinationLossyCompressionQuality as String: 0.9
        ]
        if let orientation {
            properties[kCGImagePropertyOrientation as String] = orientation
        }
        if let exifProperties {
            properties[kCGImagePropertyExifDictionary as String] = exifProperties
        }
        if let tiffProperties {
            properties[kCGImagePropertyTIFFDictionary as String] = tiffProperties
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw TestFixtureError.imageEncodingFailed
        }
        return output as Data
    }

    private func makeCGImage(width: Int, height: Int, seed: UInt64) throws -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var state = seed &+ 0x9e37_79b9_7f4a_7c15
        for index in stride(from: 0, to: pixels.count, by: 4) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            pixels[index] = UInt8((state >> 16) & 0xff)
            pixels[index + 1] = UInt8((state >> 32) & 0xff)
            pixels[index + 2] = UInt8((state >> 48) & 0xff)
            pixels[index + 3] = 255
        }
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData),
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        else {
            throw TestFixtureError.imageCreationFailed
        }
        return image
    }

    private func embeddedPreviewImage(from url: URL, maximumPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: CFDictionary = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private func jpegByEmbeddingEXIFThumbnail(_ thumbnailJPEG: Data, in fullJPEG: Data) throws -> Data {
        guard fullJPEG.starts(with: [0xff, 0xd8]) else {
            throw TestFixtureError.invalidJPEGFixture
        }

        var tiff = Data()
        tiff.append(contentsOf: [0x49, 0x49, 0x2a, 0x00])
        appendUInt32LE(8, to: &tiff)
        appendUInt16LE(1, to: &tiff)
        appendIFDEntry(tag: 0x0112, type: 3, count: 1, value: 1, to: &tiff)
        appendUInt32LE(26, to: &tiff)
        guard tiff.count == 26 else {
            throw TestFixtureError.invalidJPEGFixture
        }

        let thumbnailOffset = 26 + 2 + (3 * 12) + 4
        appendUInt16LE(3, to: &tiff)
        appendIFDEntry(tag: 0x0103, type: 3, count: 1, value: 6, to: &tiff)
        appendIFDEntry(tag: 0x0201, type: 4, count: 1, value: thumbnailOffset, to: &tiff)
        appendIFDEntry(tag: 0x0202, type: 4, count: 1, value: thumbnailJPEG.count, to: &tiff)
        appendUInt32LE(0, to: &tiff)
        guard tiff.count == thumbnailOffset else {
            throw TestFixtureError.invalidJPEGFixture
        }
        tiff.append(thumbnailJPEG)

        let segmentLength = 2 + 6 + tiff.count
        guard segmentLength <= 65_535 else {
            throw TestFixtureError.invalidJPEGFixture
        }
        var segment = Data([0xff, 0xe1])
        appendUInt16BE(segmentLength, to: &segment)
        segment.append(contentsOf: [0x45, 0x78, 0x69, 0x66, 0x00, 0x00])
        segment.append(tiff)

        var output = fullJPEG
        output.insert(contentsOf: segment, at: 2)
        return output
    }

    private func appendIFDEntry(tag: Int, type: Int, count: Int, value: Int, to data: inout Data) {
        appendUInt16LE(tag, to: &data)
        appendUInt16LE(type, to: &data)
        appendUInt32LE(count, to: &data)
        appendUInt32LE(value, to: &data)
    }

    private func appendUInt16LE(_ value: Int, to data: inout Data) {
        data.append(contentsOf: [UInt8(value & 0xff), UInt8((value >> 8) & 0xff)])
    }

    private func appendUInt32LE(_ value: Int, to data: inout Data) {
        data.append(
            contentsOf: [
                UInt8(value & 0xff),
                UInt8((value >> 8) & 0xff),
                UInt8((value >> 16) & 0xff),
                UInt8((value >> 24) & 0xff),
            ]
        )
    }

    private func appendUInt16BE(_ value: Int, to data: inout Data) {
        data.append(contentsOf: [UInt8((value >> 8) & 0xff), UInt8(value & 0xff)])
    }

    private enum TestFixtureError: Error {
        case imageCreationFailed
        case imageEncodingFailed
        case invalidJPEGFixture
    }
}
