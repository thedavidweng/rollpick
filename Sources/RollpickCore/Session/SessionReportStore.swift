import Foundation

public enum SessionReportStore {
    public static func reportURL(for rootURL: URL) -> URL {
        rootURL.appendingPathComponent(".rollpick", isDirectory: true).appendingPathComponent("report.json")
    }

    public static func cacheURL(for rootURL: URL) -> URL {
        rootURL.appendingPathComponent(".rollpick", isDirectory: true).appendingPathComponent("cache.sqlite")
    }

    public static func load(rootURL: URL) throws -> PersistedCullSession? {
        let url = reportURL(for: rootURL)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return try load(url: url)
    }

    public static func load(url: URL) throws -> PersistedCullSession {
        try JSONDecoder().decode(PersistedCullSession.self, from: Data(contentsOf: url))
    }

    public static func save(_ session: PersistedCullSession, rootURL: URL) throws {
        try save(session, to: reportURL(for: rootURL))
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
