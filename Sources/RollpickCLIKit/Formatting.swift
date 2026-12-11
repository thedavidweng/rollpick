import Foundation

enum CLIFormat {
    static func printJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        print(String(decoding: data, as: UTF8.self))
    }

    static func writeJSON(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    static func stderr(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1_000_000_000_000_000
    }

    static func decimal(_ value: Double, digits: Int = 3) -> String {
        String(format: "%.*f", digits, value)
    }

    static func padded(_ value: String, width: Int) -> String {
        if value.count >= width {
            return value
        }
        return value + String(repeating: " ", count: width - value.count)
    }

    static func histogramLines(edges: [Double], counts: [Int], maximumWidth: Int = 30) -> [String] {
        let maximumCount = counts.max() ?? 0
        return counts.enumerated().map { index, count in
            let lower = index < edges.count ? edges[index] : 0
            let upper = index + 1 < edges.count ? edges[index + 1] : 1
            let barLength = maximumCount == 0 ? 0 : Int((Double(count) / Double(maximumCount)) * Double(maximumWidth))
            let bar = String(repeating: "#", count: barLength)
            return String(format: "  %.1f-%.1f | ", lower, upper) + padded(bar, width: maximumWidth) + " \(count)"
        }
    }
}
