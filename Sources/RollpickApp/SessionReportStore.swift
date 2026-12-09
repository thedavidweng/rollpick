import Foundation
import RollpickCore

struct PersistedCullSession: Codable, Equatable, Sendable {
    let model: String
    let rubricVersion: String
    let generatedAt: Date
    let evaluations: [PhotoEvaluation]
    let baseEvaluations: [PhotoEvaluation]?
    let manualOverrides: [String: ManualTriageOverride]?
    let thresholds: ThresholdPolicy?
    let rubricFingerprint: String?
}

enum SessionReportStore {
    static func reportURL(for rootURL: URL) -> URL {
        rootURL.appendingPathComponent(".rollpick", isDirectory: true).appendingPathComponent("report.json")
    }

    static func cacheURL(for rootURL: URL) -> URL {
        rootURL.appendingPathComponent(".rollpick", isDirectory: true).appendingPathComponent("cache.sqlite")
    }

    static func load(rootURL: URL) throws -> PersistedCullSession? {
        let url = reportURL(for: rootURL)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return try JSONDecoder().decode(PersistedCullSession.self, from: Data(contentsOf: url))
    }

    static func save(_ session: PersistedCullSession, rootURL: URL) throws {
        let url = reportURL(for: rootURL)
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
