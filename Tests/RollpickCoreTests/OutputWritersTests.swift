import Foundation
import Testing

@testable import RollpickCore

struct OutputWritersTests {
    @Test func xmpMergeMatchesGoldenAndPreservesExistingMetadata() throws {
        let update = XMPMetadataUpdate(
            rating: 4,
            pickFlag: .pick,
            colorLabel: .blue,
            keywords: ["rollpick/pick", "travel", "rollpick/pick", "client select"]
        )

        let merged = try XMPMerger().mergedXML(existingXML: Self.existingLightroomXMP, update: update)

        #expect(merged == Self.expectedGoldenXMP)

        let description = try firstDescription(in: merged)
        #expect(attribute("crs:Version", on: description) == "17.0")
        #expect(attribute("crs:Exposure2012", on: description) == "+0.45")
        #expect(attribute("exif:PixelXDimension", on: description) == "6000")
        #expect(attribute("tiff:Make", on: description) == "CameraMaker")
        #expect(attribute("photoshop:DateCreated", on: description) == "2024-05-10T08:30:00")
        #expect(attribute("xmp:Rating", on: description) == "4")
        #expect(attribute("xmpDM:pick", on: description) == "1")
        #expect(attribute("xmpDM:good", on: description) == "True")
        #expect(attribute("xmp:Label", on: description) == "Blue")
        #expect(attribute("photoshop:LabelColor", on: description) == "blue")

        let toneCurve = description.elements(forName: "crs:ToneCurvePV2012").first
        let toneCurveValues = toneCurve?
            .elements(forName: "rdf:Seq").first?
            .elements(forName: "rdf:li").compactMap(\.stringValue)
        #expect(toneCurveValues == ["0, 0", "64, 48", "255, 255"])

        let expectedKeywords = ["travel", "rollpick/pick", "client select"]
        #expect(keywordItems(in: description, containerName: "dc:subject", collectionName: "rdf:Bag") == expectedKeywords)
        #expect(keywordItems(in: description, containerName: "lr:hierarchicalSubject", collectionName: "rdf:Bag") == expectedKeywords)
        #expect(keywordItems(in: description, containerName: "digiKam:TagsList", collectionName: "rdf:Seq") == expectedKeywords)
    }

    @Test func xmpUnflaggingRemovesGoodAndSetsPickZero() throws {
        let existing = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about=""
              xmlns:xmpDM="http://ns.adobe.com/xmp/1.0/DynamicMedia/"
              xmpDM:pick="1"
              xmpDM:good="True">
              <xmpDM:good>True</xmpDM:good>
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        """

        let merged = try XMPMerger().mergedXML(
            existingXML: existing,
            update: XMPMetadataUpdate(pickFlag: .unflagged)
        )

        let description = try firstDescription(in: merged)
        #expect(attribute("xmpDM:pick", on: description) == "0")
        #expect(attribute("xmpDM:good", on: description) == nil)
        #expect(!merged.contains("xmpDM:good"))
    }

    @Test func xmpMergeIsIdempotentAndDoesNotDuplicateKeywords() throws {
        let update = XMPMetadataUpdate(
            rating: 4,
            pickFlag: .pick,
            colorLabel: .blue,
            keywords: ["rollpick/pick", "travel"]
        )

        let merger = XMPMerger()
        let first = try merger.mergedXML(existingXML: Self.existingLightroomXMP, update: update)
        let second = try merger.mergedXML(existingXML: first, update: update)

        #expect(second == first)
        #expect(occurrences(of: "<rdf:li>rollpick/pick</rdf:li>", in: second) == 3)
        #expect(occurrences(of: "<rdf:li>travel</rdf:li>", in: second) == 3)
    }

    @Test func finderTagRoundTripPreservesUserTagsAndReplacesManagedVerdict() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("sample.jpg")
        try Data("jpeg fixture".utf8).write(to: fileURL)
        try (fileURL as NSURL).setResourceValue(["ClientKeep"], forKey: .tagNamesKey)

        let writer = FinderTagWriter()
        let pickPlan = try writer.applyTags(to: fileURL, verdict: .pick)
        #expect(pickPlan.existingTags == ["ClientKeep"])
        #expect(pickPlan.addedTags == ["Rollpick:Pick"])
        #expect(try writer.tags(for: fileURL) == ["ClientKeep", "Rollpick:Pick"])

        let rejectPlan = try writer.applyTags(to: fileURL, verdict: .reject)
        #expect(rejectPlan.removedTags == ["Rollpick:Pick"])
        let finalTags = try writer.tags(for: fileURL)
        #expect(finalTags.contains("ClientKeep"))
        #expect(finalTags.contains("Rollpick:Reject"))
        #expect(!finalTags.contains("Rollpick:Pick"))
    }

    @Test func applyCoordinatorDryRunPlansWithoutWritingAnything() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rawURL = directory.appendingPathComponent("IMG_0001.ARW")
        let jpegURL = directory.appendingPathComponent("IMG_0001.JPG")
        try Data("raw fixture".utf8).write(to: rawURL)
        try Data("jpeg fixture".utf8).write(to: jpegURL)
        let asset = LogicalAsset(
            captureStem: "IMG_0001",
            primaryFileURL: rawURL,
            pairedJPEGFileURLs: [jpegURL],
            captureDate: Date(timeIntervalSince1970: 1_700_000_000),
            fileSizeBytes: 11
        )
        let evaluation = makeEvaluation(assetID: "asset-1", stem: "IMG_0001", verdict: .pick, starRating: 5)
        let options = ApplyOptions(
            writeXMP: true,
            writeFinderTags: true,
            writePhotoKitRatings: true,
            dryRun: true
        )

        let summary = await ApplyCoordinator().apply(evaluations: [evaluation], assets: [asset], options: options)

        #expect(summary.errors.isEmpty)
        #expect(summary.failedCount == 0)
        #expect(summary.plannedCount == 4)
        #expect(!FileManager.default.fileExists(atPath: rawURL.deletingPathExtension().appendingPathExtension("xmp").path))
        #expect(try FinderTagWriter().tags(for: rawURL).isEmpty)
        #expect(try FinderTagWriter().tags(for: jpegURL).isEmpty)
        #expect(try Data(contentsOf: rawURL) == Data("raw fixture".utf8))
        #expect(try Data(contentsOf: jpegURL) == Data("jpeg fixture".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
    }

    @Test func applyCoordinatorWritesRawSidecarAndTagsBothFilesInPair() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rawURL = directory.appendingPathComponent("IMG_0002.ARW")
        let jpegURL = directory.appendingPathComponent("IMG_0002.JPG")
        try Data("raw fixture".utf8).write(to: rawURL)
        try Data("jpeg fixture".utf8).write(to: jpegURL)
        let asset = LogicalAsset(
            captureStem: "IMG_0002",
            primaryFileURL: rawURL,
            pairedJPEGFileURLs: [jpegURL],
            fileSizeBytes: 11
        )
        let evaluation = makeEvaluation(assetID: "asset-2", stem: "IMG_0002", verdict: .reject, starRating: 1)
        let options = ApplyOptions(writeXMP: true, embedJPEGXMP: true, writeFinderTags: true, dryRun: false)

        let summary = await ApplyCoordinator().apply(evaluations: [evaluation], assets: [asset], options: options)

        #expect(summary.errors.isEmpty)
        #expect(summary.failedCount == 0)
        let rawSidecarURL = rawURL.deletingPathExtension().appendingPathExtension("xmp")
        #expect(FileManager.default.fileExists(atPath: rawSidecarURL.path))
        #expect(rawSidecarURL == jpegURL.deletingPathExtension().appendingPathExtension("xmp"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.lowercased().hasSuffix(".xmp") }.count == 1)
        let xmp = try String(contentsOf: rawSidecarURL, encoding: .utf8)
        #expect(xmp.contains("xmpDM:pick=\"-1\""))
        #expect(xmp.contains("xmpDM:good=\"False\""))
        #expect(xmp.contains("<rdf:li>rollpick/reject</rdf:li>"))
        #expect(try FinderTagWriter().tags(for: rawURL).contains("Rollpick:Reject"))
        #expect(try FinderTagWriter().tags(for: jpegURL).contains("Rollpick:Reject"))
        let skip = try #require(summary.actions.first { $0.kind == .skip && $0.destinationURL == jpegURL })
        #expect(!skip.didWrite)
        #expect(try Data(contentsOf: jpegURL) == Data("jpeg fixture".utf8))
    }

    @Test func photoKitRatingMappingIsExact() {
        #expect(PhotoKitAdapter.rating(forStarRating: 0) == .unset)
        #expect(PhotoKitAdapter.rating(forStarRating: 1) == .one)
        #expect(PhotoKitAdapter.rating(forStarRating: 2) == .two)
        #expect(PhotoKitAdapter.rating(forStarRating: 3) == .three)
        #expect(PhotoKitAdapter.rating(forStarRating: 4) == .four)
        #expect(PhotoKitAdapter.rating(forStarRating: 5) == .five)
        #expect(PhotoKitAdapter.rating(forStarRating: -1) == nil)
        #expect(PhotoKitAdapter.rating(forStarRating: 6) == nil)
    }

    @Test func photoKitAdapterWritesMappedRatingThroughClient() async {
        guard #available(macOS 27, *) else {
            return
        }
        let client = MockPhotoKitRatingClient(status: .authorized, foundIdentifier: "photos-local-id")
        let adapter = PhotoKitAdapter(client: client)

        let action = await adapter.writeRating(
            assetID: "asset-3",
            starRating: 4,
            localIdentifier: "photos-local-id",
            originalFilename: "IMG_0003.ARW"
        )

        #expect(action.kind == .writePhotoKitRating)
        #expect(action.didWrite)
        let writes = await client.recordedWrites()
        #expect(writes.count == 1)
        #expect(writes.first.map { $0.0 } == "photos-local-id")
        #expect(writes.first.map { $0.1 } == .four)
    }

    @Test func photoKitAdapterReturnsStructuredSkipsForUnauthorizedAndMissingAssets() async {
        guard #available(macOS 27, *) else {
            return
        }
        let unauthorizedClient = MockPhotoKitRatingClient(status: .denied, foundIdentifier: "photos-local-id")
        let unauthorizedAction = await PhotoKitAdapter(client: unauthorizedClient).writeRating(
            assetID: "asset-4",
            starRating: 3,
            originalFilename: "IMG_0004.ARW"
        )
        #expect(unauthorizedAction.kind == .skip)
        #expect(!unauthorizedAction.didWrite)
        #expect(unauthorizedAction.message?.contains("not authorized") == true)
        #expect(await unauthorizedClient.recordedWrites().isEmpty)

        let missingClient = MockPhotoKitRatingClient(status: .authorized, foundIdentifier: nil)
        let missingAction = await PhotoKitAdapter(client: missingClient).writeRating(
            assetID: "asset-4",
            starRating: 3,
            originalFilename: "IMG_0004.ARW"
        )
        #expect(missingAction.kind == .skip)
        #expect(!missingAction.didWrite)
        #expect(missingAction.message?.contains("not found") == true)
        #expect(await missingClient.recordedWrites().isEmpty)
    }

    private func makeEvaluation(assetID: String, stem: String, verdict: CullVerdict, starRating: Int) -> PhotoEvaluation {
        PhotoEvaluation(
            assetID: assetID,
            stem: stem,
            verdict: verdict,
            starRating: starRating,
            gateResults: [:],
            scoreResults: [:],
            weightedScore: 0,
            minConfidence: 1,
            isBurstChampion: false,
            evaluatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("rollpick-output-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func firstDescription(in xml: String) throws -> XMLElement {
        let document = try XMLDocument(xmlString: xml)
        guard let rdf = document.rootElement()?.elements(forName: "rdf:RDF").first,
            let description = rdf.elements(forName: "rdf:Description").first
        else {
            throw TestFixtureError.missingRDFDescription
        }
        return description
    }

    private func attribute(_ name: String, on element: XMLElement) -> String? {
        element.attribute(forName: name)?.stringValue
    }

    private func keywordItems(in description: XMLElement, containerName: String, collectionName: String) -> [String] {
        description.elements(forName: containerName).first?
            .elements(forName: collectionName).first?
            .elements(forName: "rdf:li").compactMap(\.stringValue) ?? []
    }

    private func occurrences(of needle: String, in haystack: String) -> Int {
        haystack.components(separatedBy: needle).count - 1
    }

    private static let existingLightroomXMP = """
    <?xml version="1.0" encoding="UTF-8"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 9.1-c002">
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about=""
          xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
          xmlns:exif="http://ns.adobe.com/exif/1.0/"
          xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
          xmlns:dc="http://purl.org/dc/elements/1.1/"
          xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
          crs:Version="17.0"
          crs:Exposure2012="+0.45"
          exif:PixelXDimension="6000"
          tiff:Make="CameraMaker"
          photoshop:DateCreated="2024-05-10T08:30:00">
          <crs:ToneCurvePV2012>
            <rdf:Seq>
              <rdf:li>0, 0</rdf:li>
              <rdf:li>64, 48</rdf:li>
              <rdf:li>255, 255</rdf:li>
            </rdf:Seq>
          </crs:ToneCurvePV2012>
          <dc:subject>
            <rdf:Bag>
              <rdf:li>travel</rdf:li>
            </rdf:Bag>
          </dc:subject>
        </rdf:Description>
      </rdf:RDF>
    </x:xmpmeta>
    """

    private static let expectedGoldenXMP = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 9.1-c002">
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:tiff="http://ns.adobe.com/tiff/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:xmpDM="http://ns.adobe.com/xmp/1.0/DynamicMedia/" xmlns:lr="http://ns.adobe.com/lightroom/1.0/" xmlns:digiKam="http://www.digikam.org/ns/1.0/" rdf:about="" crs:Version="17.0" crs:Exposure2012="+0.45" exif:PixelXDimension="6000" tiff:Make="CameraMaker" photoshop:DateCreated="2024-05-10T08:30:00" xmp:Rating="4" xmpDM:pick="1" xmpDM:good="True" xmp:Label="Blue" photoshop:LabelColor="blue">
                <crs:ToneCurvePV2012>
                    <rdf:Seq>
                        <rdf:li>0, 0</rdf:li>
                        <rdf:li>64, 48</rdf:li>
                        <rdf:li>255, 255</rdf:li>
                    </rdf:Seq>
                </crs:ToneCurvePV2012>
                <dc:subject>
                    <rdf:Bag>
                        <rdf:li>travel</rdf:li>
                        <rdf:li>rollpick/pick</rdf:li>
                        <rdf:li>client select</rdf:li>
                    </rdf:Bag>
                </dc:subject>
                <lr:hierarchicalSubject>
                    <rdf:Bag>
                        <rdf:li>travel</rdf:li>
                        <rdf:li>rollpick/pick</rdf:li>
                        <rdf:li>client select</rdf:li>
                    </rdf:Bag>
                </lr:hierarchicalSubject>
                <digiKam:TagsList>
                    <rdf:Seq>
                        <rdf:li>travel</rdf:li>
                        <rdf:li>rollpick/pick</rdf:li>
                        <rdf:li>client select</rdf:li>
                    </rdf:Seq>
                </digiKam:TagsList>
            </rdf:Description>
        </rdf:RDF>
    </x:xmpmeta>
    """
}

private enum TestFixtureError: Error {
    case missingRDFDescription
}

private actor MockPhotoKitRatingClient: PhotoKitRatingClient {
    nonisolated let status: PhotoKitAuthorizationStatus
    nonisolated let foundIdentifier: String?
    private var writes: [(String, PhotoKitStarRating)] = []

    init(status: PhotoKitAuthorizationStatus, foundIdentifier: String?) {
        self.status = status
        self.foundIdentifier = foundIdentifier
    }

    nonisolated func authorizationStatus() -> PhotoKitAuthorizationStatus {
        status
    }

    nonisolated func findAssetLocalIdentifier(
        localIdentifier: String?,
        originalFilename: String,
        creationDate: Date?,
        creationDateTolerance: TimeInterval
    ) async -> String? {
        foundIdentifier
    }

    func writeRating(_ rating: PhotoKitStarRating, toAssetLocalIdentifier localIdentifier: String) async throws {
        writes.append((localIdentifier, rating))
    }

    func recordedWrites() -> [(String, PhotoKitStarRating)] {
        writes
    }
}
