import Foundation
import Testing

@testable import RollpickCore

struct ContractTests {
    @Test func embeddedDefaultRubricsMatchPublishedJSON() throws {
        let referenceURL = defaultRubricURL()
        let root = referenceURL.deletingLastPathComponent().deletingLastPathComponent()
        let expected = try canonicalJSON(Data(contentsOf: referenceURL))
        for path in ["Sources/RollpickApp/EmbeddedRubric.swift", "Sources/RollpickCLIKit/DefaultRubric.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            let pieces = source.components(separatedBy: "#\"\"\"\n")
            let embedded = try #require(pieces.count == 2 ? pieces.last : nil, "Expected one embedded rubric in \(path)")
            let ending = try #require(embedded.range(of: "\n\"\"\"#"), "Unterminated embedded rubric in \(path)")
            let actual = try canonicalJSON(Data(embedded[..<ending.lowerBound].utf8))
            #expect(actual == expected, "Default rubric drift in \(path)")
        }
    }

    private func canonicalJSON(_ data: Data) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: JSONSerialization.jsonObject(with: data),
            options: [.sortedKeys]
        )
    }

    @Test func defaultPhotographyRubricDecodes() throws {
        let rubric = try loadDefaultRubric()

        #expect(rubric.version == "1.0")
        #expect(rubric.model == "gemini-decision-1")
        #expect(rubric.resolution == .high)
        #expect(rubric.hardGates.count == 5)
        #expect(rubric.aestheticScores.count == 4)
        #expect(rubric.hardGates.allSatisfy { $0.threshold < 0.99 })
        #expect(rubric.hardGates.map(\.qualityWeight) == [0.22, 0.18, 0.08, 0.18, 0.08])
        #expect(rubric.aestheticScores.allSatisfy { $0.levels.map(\.score) == [0, 1, 2, 3, 4] })
        #expect(rubric.burstComparison.minimumFrames == 2)
        #expect(rubric.burstComparison.maximumFrames == 6)
        #expect(rubric.thresholds.hardRejectThreshold == 0.8)
        #expect(rubric.thresholds.minConfidence == 0.55)
        #expect(rubric.thresholds.pickMinScore == 0.62)
        #expect(rubric.thresholds.reviewMinScore == 0.48)
        #expect(rubric.thresholds.starCutoffs == StarRatingCutoffs(one: 0.32, two: 0.44, three: 0.54, four: 0.64, five: 0.74))
    }

    @Test func canonicalQuestionHashingIsDeterministic() throws {
        let rubric = try loadDefaultRubric()

        let first = RubricLoader.questionCacheKeys(for: rubric)
        let second = RubricLoader.questionCacheKeys(for: rubric)

        #expect(first == second)
        #expect(first.count == 10)
        #expect(first["eyes_closed"]?.hasPrefix("noul:") == true)
        #expect(first["composition"]?.hasPrefix("score:") == true)
        #expect(first["burst_champion"]?.hasPrefix("choice:") == true)
    }

    @Test func rubricLoaderRejectsOutOfRangeNormalizedThresholds() throws {
        try assertInvalidThreshold(field: "pickMinScore", value: 3.2)
        try assertInvalidThreshold(field: "reviewMinScore", value: -0.1)
        try assertInvalidStarCutoff(key: "4", value: 1.2)
    }

    @Test func rubricWithoutQualityWeightDecodesAsNil() throws {
        var object = try defaultRubricObject()
        let hardGates = try #require(object["hardGates"] as? [[String: Any]])
        object["hardGates"] = hardGates.map { gate in
            var gate = gate
            gate.removeValue(forKey: "qualityWeight")
            return gate
        }

        let rubric = try RubricLoader.load(data: JSONSerialization.data(withJSONObject: object))

        #expect(rubric.hardGates.allSatisfy { $0.qualityWeight == nil })
    }

    @Test func rubricLoaderRejectsNegativeNoulQualityWeight() throws {
        var object = try defaultRubricObject()
        var hardGates = try #require(object["hardGates"] as? [[String: Any]])
        var gate = try #require(hardGates.first)
        gate["qualityWeight"] = -0.1
        hardGates[0] = gate
        object["hardGates"] = hardGates
        let data = try JSONSerialization.data(withJSONObject: object)

        do {
            _ = try RubricLoader.load(data: data)
            Issue.record("negative qualityWeight must be rejected")
        } catch let error as RubricLoaderError {
            guard case .invalidNoulQualityWeight("eyes_closed") = error else {
                Issue.record("unexpected rubric loader error: \(error)")
                return
            }
        }
    }

    @Test(arguments: ["manual", "low_score"])
    func rubricLoaderRejectsReservedQuestionIDs(id: String) throws {
        var object = try defaultRubricObject()
        var hardGates = try #require(object["hardGates"] as? [[String: Any]])
        hardGates[0]["id"] = id
        object["hardGates"] = hardGates
        #expect(throws: RubricLoaderError.reservedQuestionID(id)) {
            try RubricLoader.load(data: JSONSerialization.data(withJSONObject: object))
        }
    }

    private func assertInvalidThreshold(field: String, value: Double) throws {
        var object = try defaultRubricObject()
        var thresholds = try #require(object["thresholds"] as? [String: Any])
        thresholds[field] = value
        object["thresholds"] = thresholds
        try assertInvalidNormalizedThreshold(object)
    }

    private func assertInvalidStarCutoff(key: String, value: Double) throws {
        var object = try defaultRubricObject()
        var thresholds = try #require(object["thresholds"] as? [String: Any])
        var cutoffs = try #require(thresholds["starCutoffs"] as? [String: Any])
        cutoffs[key] = value
        thresholds["starCutoffs"] = cutoffs
        object["thresholds"] = thresholds
        try assertInvalidNormalizedThreshold(object)
    }

    private func assertInvalidNormalizedThreshold(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        do {
            _ = try RubricLoader.load(data: data)
            Issue.record("out-of-range normalized threshold must be rejected")
        } catch let error as RubricLoaderError {
            guard case .invalidNormalizedScoreThreshold = error else {
                Issue.record("unexpected rubric loader error: \(error)")
                return
            }
            #expect(error.localizedDescription.contains("normalized 0.0...1.0"))
        }
    }

    private func defaultRubricObject() throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: defaultRubricURL()))
        return try #require(object as? [String: Any])
    }

    private func loadDefaultRubric() throws -> RubricConfig {
        try RubricLoader.load(url: defaultRubricURL())
    }

    private func defaultRubricURL() -> URL {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let packageRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return packageRoot
            .appendingPathComponent("rubrics")
            .appendingPathComponent("default-photography.json")
    }
}
