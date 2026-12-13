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
            let resolved = folder.standardizedFileURL.resolvingSymlinksInPath()
            let digest = SHA256.hash(data: Data(resolved.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            return sessionsDirectory.appendingPathComponent("\(resolved.lastPathComponent)-\(digest).json")
        }
    }

    /// The folder's saved session in either location. If both hold one (a read-only folder kept its old copy,
    /// or a session file was written by path), the newer one wins; on a tie, the configured location.
    public func existingSessionURL(for folder: URL) -> URL? {
        let candidates = ([location] + SessionLocation.allCases.filter { $0 != location }).compactMap { location -> (URL, Date)? in
            let url = sessionURL(for: folder, location: location)
            guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
                return nil
            }
            return (url, modified)
        }
        return candidates.max { $0.1 < $1.1 }?.0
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
            // A copy that can't be removed (a read-only folder) is harmless: the newer session is read first.
            try? FileManager.default.removeItem(at: sessionURL(for: folder, location: other))
        }
    }

    /// Brings over what Rollpick 0.1 kept in a folder's hidden `.rollpick/`: its answers join the answer cache, so
    /// nothing is asked of the model again, and its session moves to the configured location unless one is there.
    /// Each step is best-effort, so an unreadable legacy file or read-only media never blocks opening the folder;
    /// `.rollpick/` is removed only once both steps succeeded, so nothing is lost.
    public func migrateLegacyResults(in folder: URL, cacheURL: URL? = nil) {
        let legacy = folder.appendingPathComponent(".rollpick", isDirectory: true)
        guard FileManager.default.fileExists(atPath: legacy.path) else {
            return
        }
        var migrated = true
        let legacyCache = legacy.appendingPathComponent("cache.sqlite")
        if FileManager.default.fileExists(atPath: legacyCache.path) {
            let destination = cacheURL ?? self.cacheURL
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try SQLiteAnswerCache.importAnswers(from: legacyCache.path, into: destination.path)
            } catch {
                migrated = false
            }
        }
        let legacyReport = legacy.appendingPathComponent("report.json")
        if FileManager.default.fileExists(atPath: legacyReport.path), existingSessionURL(for: folder) == nil {
            do {
                try Self.save(Self.load(url: legacyReport), to: sessionURL(for: folder))
            } catch {
                migrated = false
            }
        }
        if migrated {
            try? FileManager.default.removeItem(at: legacy)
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
