import Foundation

public enum AssetFormat: String, Codable, Equatable, Sendable, CaseIterable {
    case raw
    case jpeg
    case heif
    case png
    case tiff
    case other

    public init(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "raw", "dng", "cr2", "cr3", "nef", "nrw", "arw", "orf", "rw2", "raf":
            self = .raw
        case "jpg", "jpeg":
            self = .jpeg
        case "heic", "heif":
            self = .heif
        case "png":
            self = .png
        case "tif", "tiff":
            self = .tiff
        default:
            self = .other
        }
    }
}

public struct LogicalAsset: Codable, Equatable, Sendable {
    public let captureStem: String
    public let primaryFileURL: URL
    public let pairedRawFileURLs: [URL]
    public let pairedJPEGFileURLs: [URL]
    public let captureDate: Date?
    public let cameraModel: String?
    public let lensModel: String?
    public let burstGroupID: String?
    public let fileSizeBytes: Int64

    public init(
        captureStem: String,
        primaryFileURL: URL,
        pairedRawFileURLs: [URL] = [],
        pairedJPEGFileURLs: [URL] = [],
        captureDate: Date? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil,
        burstGroupID: String? = nil,
        fileSizeBytes: Int64
    ) {
        self.captureStem = captureStem
        self.primaryFileURL = primaryFileURL
        self.pairedRawFileURLs = pairedRawFileURLs
        self.pairedJPEGFileURLs = pairedJPEGFileURLs
        self.captureDate = captureDate
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.burstGroupID = burstGroupID
        self.fileSizeBytes = fileSizeBytes
    }

    public var primaryFormat: AssetFormat {
        AssetFormat(fileExtension: primaryFileURL.pathExtension)
    }

    public var allFileURLs: [URL] {
        [primaryFileURL] + pairedRawFileURLs + pairedJPEGFileURLs
    }
}
