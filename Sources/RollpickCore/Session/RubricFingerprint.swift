import CryptoKit
import Foundation

public enum RubricFingerprint {
    public static func make(for rubric: RubricConfig) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(rubric) else {
            return rubric.version
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
