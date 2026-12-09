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
        return try RubricLoader.load(data: Data(DefaultRubric.json.utf8))
    }
}
