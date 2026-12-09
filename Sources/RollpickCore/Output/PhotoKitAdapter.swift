import Foundation
import Photos

public enum PhotoKitStarRating: Int, Codable, Equatable, Sendable {
    case unset = 0
    case one = 1
    case two = 2
    case three = 3
    case four = 4
    case five = 5
}

public enum PhotoKitAuthorizationStatus: String, Codable, Equatable, Sendable {
    case notDetermined
    case restricted
    case denied
    case authorized
    case limited
}

public protocol PhotoKitRatingClient: Sendable {
    func authorizationStatus() -> PhotoKitAuthorizationStatus
    func findAssetLocalIdentifier(
        localIdentifier: String?,
        originalFilename: String,
        creationDate: Date?,
        creationDateTolerance: TimeInterval
    ) async -> String?
    func writeRating(_ rating: PhotoKitStarRating, toAssetLocalIdentifier localIdentifier: String) async throws
}

public enum PhotoKitRatingClientError: Error, Equatable, Sendable, LocalizedError {
    case unsupportedOS
    case assetNotFound
    case editNotPermitted

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            "Native Photos ratings require macOS 27 or later."
        case .assetNotFound:
            "The asset was not found in the Photos library."
        case .editNotPermitted:
            "The Photos asset does not permit property edits."
        }
    }
}

public struct LivePhotoKitRatingClient: PhotoKitRatingClient {
    public init() {}

    public func authorizationStatus() -> PhotoKitAuthorizationStatus {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .notDetermined:
            .notDetermined
        case .restricted:
            .restricted
        case .denied:
            .denied
        case .authorized:
            .authorized
        case .limited:
            .limited
        @unknown default:
            .denied
        }
    }

    public func findAssetLocalIdentifier(
        localIdentifier: String?,
        originalFilename: String,
        creationDate: Date?,
        creationDateTolerance: TimeInterval
    ) async -> String? {
        if let localIdentifier, !localIdentifier.isEmpty {
            let result = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
            if let asset = result.firstObject {
                return asset.localIdentifier
            }
        }

        let options = PHFetchOptions()
        if let creationDate {
            let startDate = creationDate.addingTimeInterval(-creationDateTolerance)
            let endDate = creationDate.addingTimeInterval(creationDateTolerance)
            options.predicate = NSPredicate(
                format: "creationDate >= %@ AND creationDate <= %@",
                startDate as NSDate,
                endDate as NSDate
            )
        }

        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var match: String?
        assets.enumerateObjects { asset, _, stop in
            let filenameMatches = PHAssetResource.assetResources(for: asset).contains { resource in
                filenamesMatch(resource.originalFilename, originalFilename)
            }
            let dateMatches: Bool
            if let creationDate, let assetCreationDate = asset.creationDate {
                dateMatches = abs(assetCreationDate.timeIntervalSince(creationDate)) <= creationDateTolerance
            } else {
                dateMatches = creationDate == nil
            }
            if filenameMatches && dateMatches {
                match = asset.localIdentifier
                stop.pointee = true
            }
        }
        return match
    }

    public func writeRating(_ rating: PhotoKitStarRating, toAssetLocalIdentifier localIdentifier: String) async throws {
        guard #available(macOS 27, *) else {
            throw PhotoKitRatingClientError.unsupportedOS
        }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = result.firstObject else {
            throw PhotoKitRatingClientError.assetNotFound
        }
        guard asset.canPerform(.properties) else {
            throw PhotoKitRatingClientError.editNotPermitted
        }
        let nativeRating = nativeRating(for: rating)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetChangeRequest(for: asset)
            request.rating = nativeRating
        }
    }

    @available(macOS 27, *)
    private func nativeRating(for rating: PhotoKitStarRating) -> PHAsset.Rating {
        switch rating {
        case .unset:
            .unset
        case .one:
            .one
        case .two:
            .two
        case .three:
            .three
        case .four:
            .four
        case .five:
            .five
        }
    }

    private func filenamesMatch(_ lhs: String, _ rhs: String) -> Bool {
        if lhs.caseInsensitiveCompare(rhs) == .orderedSame {
            return true
        }
        let lhsStem = URL(fileURLWithPath: lhs).deletingPathExtension().lastPathComponent
        let rhsStem = URL(fileURLWithPath: rhs).deletingPathExtension().lastPathComponent
        return lhsStem.caseInsensitiveCompare(rhsStem) == .orderedSame
    }
}

public struct PhotoKitAdapter: Sendable {
    public let client: any PhotoKitRatingClient
    public let creationDateTolerance: TimeInterval

    public init(
        client: any PhotoKitRatingClient = LivePhotoKitRatingClient(),
        creationDateTolerance: TimeInterval = 120
    ) {
        self.client = client
        self.creationDateTolerance = creationDateTolerance
    }

    public static func rating(forStarRating starRating: Int) -> PhotoKitStarRating? {
        PhotoKitStarRating(rawValue: starRating)
    }

    public func writeRating(
        assetID: String,
        starRating: Int,
        localIdentifier: String? = nil,
        originalFilename: String,
        creationDate: Date? = nil,
        destinationURL: URL? = nil
    ) async -> ApplyAction {
        guard #available(macOS 27, *) else {
            return skipped(
                assetID: assetID,
                destinationURL: destinationURL,
                message: "PhotoKit rating skipped: native ratings require macOS 27 or later"
            )
        }
        guard let rating = Self.rating(forStarRating: starRating) else {
            return skipped(
                assetID: assetID,
                destinationURL: destinationURL,
                message: "PhotoKit rating skipped: star rating must be between 0 and 5"
            )
        }
        switch client.authorizationStatus() {
        case .authorized, .limited:
            break
        case .notDetermined, .restricted, .denied:
            return skipped(
                assetID: assetID,
                destinationURL: destinationURL,
                message: "PhotoKit rating skipped: Photos read/write access is not authorized"
            )
        }

        guard let assetLocalIdentifier = await client.findAssetLocalIdentifier(
            localIdentifier: localIdentifier,
            originalFilename: originalFilename,
            creationDate: creationDate,
            creationDateTolerance: creationDateTolerance
        ) else {
            return skipped(
                assetID: assetID,
                destinationURL: destinationURL,
                message: "PhotoKit rating skipped: asset was not found in the Photos library"
            )
        }

        do {
            try await client.writeRating(rating, toAssetLocalIdentifier: assetLocalIdentifier)
            return ApplyAction(
                assetID: assetID,
                kind: .writePhotoKitRating,
                destinationURL: destinationURL,
                didWrite: true,
                message: nil
            )
        } catch {
            return ApplyAction(
                assetID: assetID,
                kind: .writePhotoKitRating,
                destinationURL: destinationURL,
                didWrite: false,
                message: "PhotoKit rating failed: \(error.localizedDescription)"
            )
        }
    }

    private func skipped(assetID: String, destinationURL: URL?, message: String) -> ApplyAction {
        ApplyAction(
            assetID: assetID,
            kind: .skip,
            destinationURL: destinationURL,
            didWrite: false,
            message: message
        )
    }
}
