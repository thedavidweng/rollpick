import Foundation

public enum PickFlag: String, Codable, Equatable, Sendable {
    case pick
    case unflagged
    case reject
}

public enum MetadataColorLabel: String, Codable, Equatable, Sendable, CaseIterable {
    case red
    case orange
    case yellow
    case green
    case blue
    case purple
    case gray
}

public struct XMPMetadataUpdate: Codable, Equatable, Sendable {
    public let rating: Int?
    public let pickFlag: PickFlag?
    public let colorLabel: MetadataColorLabel?
    public let keywords: [String]

    public init(
        rating: Int? = nil,
        pickFlag: PickFlag? = nil,
        colorLabel: MetadataColorLabel? = nil,
        keywords: [String] = []
    ) {
        self.rating = rating
        self.pickFlag = pickFlag
        self.colorLabel = colorLabel
        self.keywords = keywords
    }
}

public struct FinderTagConfig: Codable, Equatable, Sendable {
    public let pickTag: String
    public let reviewTag: String
    public let rejectTag: String
    public let includeColorLabels: Bool

    public init(
        pickTag: String = "photo-pick",
        reviewTag: String = "photo-review",
        rejectTag: String = "photo-reject",
        includeColorLabels: Bool = false
    ) {
        self.pickTag = pickTag
        self.reviewTag = reviewTag
        self.rejectTag = rejectTag
        self.includeColorLabels = includeColorLabels
    }
}

public struct ApplyOptions: Codable, Equatable, Sendable {
    public let writeXMP: Bool
    public let embedJPEGXMP: Bool
    public let writeFinderTags: Bool
    public let writePhotoKitRatings: Bool
    public let dryRun: Bool

    public init(
        writeXMP: Bool = true,
        embedJPEGXMP: Bool = false,
        writeFinderTags: Bool = false,
        writePhotoKitRatings: Bool = false,
        dryRun: Bool = false
    ) {
        self.writeXMP = writeXMP
        self.embedJPEGXMP = embedJPEGXMP
        self.writeFinderTags = writeFinderTags
        self.writePhotoKitRatings = writePhotoKitRatings
        self.dryRun = dryRun
    }
}

public enum ApplyActionKind: String, Codable, Equatable, Sendable {
    case writeXMPSidecar
    case embedJPEGXMP
    case writeFinderTags
    case writePhotoKitRating
    case skip
}

public struct ApplyAction: Codable, Equatable, Sendable {
    public let assetID: String
    public let kind: ApplyActionKind
    public let destinationURL: URL?
    public let didWrite: Bool
    public let message: String?

    public init(
        assetID: String,
        kind: ApplyActionKind,
        destinationURL: URL? = nil,
        didWrite: Bool,
        message: String? = nil
    ) {
        self.assetID = assetID
        self.kind = kind
        self.destinationURL = destinationURL
        self.didWrite = didWrite
        self.message = message
    }
}

public struct ApplySummary: Codable, Equatable, Sendable {
    public let actions: [ApplyAction]
    public let errors: [String]
    public let dryRun: Bool

    public init(actions: [ApplyAction], errors: [String] = [], dryRun: Bool) {
        self.actions = actions
        self.errors = errors
        self.dryRun = dryRun
    }

    public var writtenCount: Int {
        actions.count { $0.didWrite }
    }
}
