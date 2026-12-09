import Foundation
import ImageIO

public struct DirectoryScanner: Sendable {
    public let recursive: Bool
    public let excludedDirectoryNames: Set<String>
    public let excludedDirectoryPrefixes: [String]
    public let excludeCuratedSubdirs: Bool

    private static let sidecarExtensions: Set<String> = ["xmp", "acr", "pp3", "photo-edit"]
    private static let curatedDirectoryNames: Set<String> = ["pick", "review", "reject"]

    public init(
        recursive: Bool = true,
        excludedDirectoryNames: Set<String> = ["@eaDir", "#recycle", "#snapshot", ".git", ".rollpick"],
        excludedDirectoryPrefixes: [String] = [".sb-", "."],
        excludeCuratedSubdirs: Bool = false
    ) {
        self.recursive = recursive
        self.excludedDirectoryNames = excludedDirectoryNames
        self.excludedDirectoryPrefixes = excludedDirectoryPrefixes
        self.excludeCuratedSubdirs = excludeCuratedSubdirs
    }

    public func scan(rootURL: URL) throws -> [LogicalAsset] {
        let files = try collectImageFiles(rootURL: rootURL.standardizedFileURL)
        let groupedFiles = Dictionary(grouping: files, by: pairingKey(for:))
        var assets: [LogicalAsset] = []

        for filesInGroup in groupedFiles.values {
            let sortedFiles = filesInGroup.sorted { $0.path < $1.path }
            let rawFiles = sortedFiles.filter { AssetFormat(fileExtension: $0.pathExtension) == .raw }
            let jpegFiles = sortedFiles.filter { AssetFormat(fileExtension: $0.pathExtension) == .jpeg }
            let otherFiles = sortedFiles.filter {
                let format = AssetFormat(fileExtension: $0.pathExtension)
                return format != .raw && format != .jpeg
            }

            if let primaryRaw = rawFiles.first {
                assets.append(
                    makeAsset(
                        primaryURL: primaryRaw,
                        pairedRawFileURLs: Array(rawFiles.dropFirst()),
                        pairedJPEGFileURLs: jpegFiles
                    )
                )
                for file in otherFiles {
                    assets.append(makeAsset(primaryURL: file, pairedRawFileURLs: [], pairedJPEGFileURLs: []))
                }
            } else {
                for file in sortedFiles {
                    assets.append(makeAsset(primaryURL: file, pairedRawFileURLs: [], pairedJPEGFileURLs: []))
                }
            }
        }

        return assets.sorted(by: isOrderedBefore)
    }

    private func collectImageFiles(rootURL: URL) throws -> [URL] {
        var imageFiles: [URL] = []

        func visit(directoryURL: URL) throws {
            let entries = try FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: []
            )
            for entryURL in entries.sorted(by: { $0.path < $1.path }) {
                guard let values = try? entryURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]) else {
                    continue
                }
                if values.isDirectory == true {
                    if recursive && !shouldExcludeDirectory(named: entryURL.lastPathComponent) {
                        try visit(directoryURL: entryURL)
                    }
                } else if values.isRegularFile == true, isImageFile(entryURL) {
                    imageFiles.append(entryURL.standardizedFileURL)
                }
            }
        }

        try visit(directoryURL: rootURL)
        return imageFiles
    }

    private func shouldExcludeDirectory(named name: String) -> Bool {
        if excludedDirectoryNames.contains(name) {
            return true
        }
        if excludedDirectoryPrefixes.contains(where: { name.hasPrefix($0) }) {
            return true
        }
        return excludeCuratedSubdirs && Self.curatedDirectoryNames.contains(name.lowercased())
    }

    private func isImageFile(_ url: URL) -> Bool {
        let filename = url.lastPathComponent
        if filename == ".DS_Store" || filename.hasPrefix("._") {
            return false
        }
        let pathExtension = url.pathExtension.lowercased()
        if Self.sidecarExtensions.contains(pathExtension) {
            return false
        }
        return AssetFormat(fileExtension: pathExtension) != .other
    }

    private func pairingKey(for url: URL) -> PairingKey {
        PairingKey(
            parentPath: url.deletingLastPathComponent().standardizedFileURL.path,
            stem: url.deletingPathExtension().lastPathComponent.lowercased()
        )
    }

    private func makeAsset(
        primaryURL: URL,
        pairedRawFileURLs: [URL],
        pairedJPEGFileURLs: [URL]
    ) -> LogicalAsset {
        let primaryMetadata = exifMetadata(for: primaryURL)
        var captureDate = primaryMetadata.captureDate
        var cameraModel = primaryMetadata.cameraModel
        var lensModel = primaryMetadata.lensModel

        for jpegURL in pairedJPEGFileURLs where captureDate == nil || cameraModel == nil || lensModel == nil {
            let jpegMetadata = exifMetadata(for: jpegURL)
            if captureDate == nil {
                captureDate = jpegMetadata.captureDate
            }
            if cameraModel == nil {
                cameraModel = jpegMetadata.cameraModel
            }
            if lensModel == nil {
                lensModel = jpegMetadata.lensModel
            }
        }

        if captureDate == nil {
            captureDate = fileDate(for: primaryURL)
        }

        return LogicalAsset(
            captureStem: primaryURL.deletingPathExtension().lastPathComponent,
            primaryFileURL: primaryURL,
            pairedRawFileURLs: pairedRawFileURLs,
            pairedJPEGFileURLs: pairedJPEGFileURLs,
            captureDate: captureDate,
            cameraModel: cameraModel,
            lensModel: lensModel,
            burstGroupID: nil,
            fileSizeBytes: fileSizeBytes(for: primaryURL)
        )
    }

    private func exifMetadata(for url: URL) -> (captureDate: Date?, cameraModel: String?, lensModel: String?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else {
            return (nil, nil, nil)
        }

        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let exifAux = properties[kCGImagePropertyExifAuxDictionary as String] as? [String: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]

        var captureDate: Date?
        if let dateString = exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String {
            captureDate = parseEXIFDate(
                dateString,
                subseconds: exif?[kCGImagePropertyExifSubsecTimeOriginal as String] as? String
            )
        }
        if captureDate == nil, let dateString = exif?[kCGImagePropertyExifDateTimeDigitized as String] as? String {
            captureDate = parseEXIFDate(
                dateString,
                subseconds: exif?[kCGImagePropertyExifSubsecTimeDigitized as String] as? String
            )
        }

        let cameraModel = nonEmptyString(tiff?[kCGImagePropertyTIFFModel as String])
        let lensModel =
            nonEmptyString(exifAux?[kCGImagePropertyExifAuxLensModel as String])
            ?? nonEmptyString(exif?[kCGImagePropertyExifLensModel as String])

        return (captureDate, cameraModel, lensModel)
    }

    private func parseEXIFDate(_ value: String, subseconds: String?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard var date = formatter.date(from: value) else {
            return nil
        }
        let digits = subseconds?.trimmingCharacters(in: .whitespacesAndNewlines).filter(\.isNumber) ?? ""
        if !digits.isEmpty, let fraction = Double("0.\(digits)") {
            date = date.addingTimeInterval(fraction)
        }
        return date
    }

    private func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else {
            return nil
        }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func fileDate(for url: URL) -> Date? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return (attributes[.creationDate] as? Date) ?? (attributes[.modificationDate] as? Date)
    }

    private func fileSizeBytes(for url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attributes[.size] as? NSNumber
        else {
            return 0
        }
        return size.int64Value
    }

    private func isOrderedBefore(_ lhs: LogicalAsset, _ rhs: LogicalAsset) -> Bool {
        switch (lhs.captureDate, rhs.captureDate) {
        case let (leftDate?, rightDate?) where leftDate != rightDate:
            return leftDate < rightDate
        case (nil, .some):
            return true
        case (.some, nil):
            return false
        default:
            return lhs.primaryFileURL.path < rhs.primaryFileURL.path
        }
    }

    private struct PairingKey: Hashable {
        let parentPath: String
        let stem: String
    }
}
