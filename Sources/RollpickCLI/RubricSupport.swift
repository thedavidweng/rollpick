import Foundation
import RollpickCore

enum CLIPath {
    static func url(_ path: String, relativeTo baseURL: URL? = nil) -> URL {
        let expandedPath = (path as NSString).expandingTildeInPath
        if expandedPath.hasPrefix("/") {
            return URL(fileURLWithPath: expandedPath).standardizedFileURL
        }
        let base = baseURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        return base.appendingPathComponent(expandedPath).standardizedFileURL
    }
}

enum RubricResolver {
    static func load(path: String?) throws -> RubricConfig {
        if let path {
            return try RubricLoader.load(url: CLIPath.url(path))
        }
        for candidate in repositoryRubricCandidates() where FileManager.default.fileExists(atPath: candidate.path) {
            return try RubricLoader.load(url: candidate)
        }
        return try RubricLoader.load(data: Data(DefaultRubric.json.utf8))
    }

    private static func repositoryRubricCandidates() -> [URL] {
        var directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).standardizedFileURL
        var candidates: [URL] = []
        for _ in 0..<10 {
            candidates.append(directory.appendingPathComponent("rubrics/default-photography.json"))
            if directory.path == "/" {
                break
            }
            directory.deleteLastPathComponent()
        }
        return candidates
    }
}
