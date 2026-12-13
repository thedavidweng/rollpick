import CryptoKit
import Foundation

/// Where a folder's cull session is kept.
public enum SessionLocation: String, CaseIterable, Sendable {
    /// `Rollpick.json` beside the photos, so the results travel with the folder.
    case photoFolder = "photo-folder"
    /// Rollpick's Application Support folder, so the photo folder is never written to.
    case library
}

/// Finds and saves cull sessions. The answer cache is content-addressed, so one cache serves every folder.
public struct SessionReportStore: Sendable {
    public static let fileName = "Rollpick.json"
    public static let locationKey = "session.location"

    public var location: SessionLocation
    public var libraryURL: URL

    public init(location: SessionLocation = .photoFolder, libraryURL: URL = SessionReportStore.defaultLibraryURL) {
        self.location = location
        self.libraryURL = libraryURL
    }

    /// The store configured in the app's settings domain.
    public init(defaults: UserDefaults) {
        self.init(location: defaults.string(forKey: Self.locationKey).flatMap(SessionLocation.init(rawValue:)) ?? .photoFolder)
    }

    public static func saveLocation(_ location: SessionLocation, defaults: UserDefaults) {
        defaults.set(location.rawValue, forKey: locationKey)
    }

    public static var defaultLibraryURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Rollpick", isDirectory: true)
    }

    public var cacheURL: URL {
        libraryURL.appendingPathComponent("answers.sqlite")
    }

    public var sessionsDirectory: URL {
        libraryURL.appendingPathComponent("Sessions", isDirectory: true)
    }

    public func sessionURL(for folder: URL, location: SessionLocation? = nil) -> URL {
        switch location ?? self.location {
        case .photoFolder:
            return folder.appendingPathComponent(Self.fileName)
        case .library:
            let path = folder.standardizedFileURL.resolvingSymlinksInPath().path
            let digest = SHA256.hash(data: Data(path.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
            return sessionsDirectory.appendingPathComponent("\(folder.lastPathComponent)-\(digest).json")
        }
    }

    /// The folder's saved session, looking in the configured location first and then the other one.
    public func existingSessionURL(for folder: URL) -> URL? {
        let candidates = [location] + SessionLocation.allCases.filter { $0 != location }
        return candidates.map { sessionURL(for: folder, location: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func load(folder: URL) throws -> PersistedCullSession? {
        try existingSessionURL(for: folder).map(Self.load(url:))
    }

    /// Saves to the configured location and removes a copy left in the other one, so a folder has one session.
    public func save(_ session: PersistedCullSession, folder: URL) throws {
        try Self.save(session, to: sessionURL(for: folder))
        removeCopiesOutsideConfiguredLocation(folder: folder)
    }

    public func removeCopiesOutsideConfiguredLocation(folder: URL) {
        for other in SessionLocation.allCases where other != location {
            // A copy that can't be removed (a read-only folder) is harmless: the configured location is read first.
            try? FileManager.default.removeItem(at: sessionURL(for: folder, location: other))
        }
    }

    public static func load(url: URL) throws -> PersistedCullSession {
        try JSONDecoder().decode(PersistedCullSession.self, from: Data(contentsOf: url))
    }

    public static func save(_ session: PersistedCullSession, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(session)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}
