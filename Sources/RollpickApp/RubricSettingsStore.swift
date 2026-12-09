import CryptoKit
import Foundation
import RollpickCore

struct ActiveRubricResolution: Sendable {
    let rubric: RubricConfig
    let displayName: String
    let notice: String?
}

enum RubricFingerprint {
    static func make(for rubric: RubricConfig) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(rubric) else {
            return rubric.version
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum RubricSettingsStore {
    private static let customRubricPathKey = "RollpickCustomRubricPath"

    static var customRubricPath: String? {
        get {
            UserDefaults.standard.string(forKey: customRubricPathKey)
        }
        set {
            if let newValue, !newValue.isEmpty {
                UserDefaults.standard.set(newValue, forKey: customRubricPathKey)
            } else {
                UserDefaults.standard.removeObject(forKey: customRubricPathKey)
            }
        }
    }

    static func loadActive() -> ActiveRubricResolution {
        let defaultRubric = try! EmbeddedRubric.load()
        guard let storedPath = customRubricPath else {
            return ActiveRubricResolution(
                rubric: defaultRubric,
                displayName: displayName(fileName: nil, version: defaultRubric.version),
                notice: nil
            )
        }
        let url = URL(fileURLWithPath: (storedPath as NSString).expandingTildeInPath)
        do {
            let rubric = try RubricLoader.load(url: url)
            return ActiveRubricResolution(
                rubric: rubric,
                displayName: displayName(fileName: url.lastPathComponent, version: rubric.version),
                notice: nil
            )
        } catch {
            return ActiveRubricResolution(
                rubric: defaultRubric,
                displayName: displayName(fileName: nil, version: defaultRubric.version),
                notice: "Custom rubric “\(url.lastPathComponent)” could not be loaded; using the default rubric."
            )
        }
    }

    static func displayName(fileName: String?, version: String) -> String {
        let base = fileName.map { ($0 as NSString).deletingPathExtension } ?? "Default Rubric"
        return "\(base) v\(version)"
    }
}
