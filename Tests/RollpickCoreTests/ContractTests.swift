import Foundation
import Testing

@testable import RollpickCore

struct ContractTests {
    @Test func defaultPhotographyRubricDecodes() throws {
        let rubric = try loadDefaultRubric()

        #expect(rubric.version == "1.0")
        #expect(rubric.model == "gemini-decision-1")
        #expect(rubric.resolution == .high)
        #expect(rubric.hardGates.count == 5)
        #expect(rubric.aestheticScores.count == 4)
        #expect(rubric.hardGates.allSatisfy { $0.threshold < 0.99 })
        #expect(rubric.aestheticScores.allSatisfy { $0.levels.map(\.score) == [0, 1, 2, 3, 4] })
        #expect(rubric.burstComparison.minimumFrames == 2)
        #expect(rubric.burstComparison.maximumFrames == 6)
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

    private func loadDefaultRubric() throws -> RubricConfig {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let packageRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let rubricURL = packageRoot
            .appendingPathComponent("rubrics")
            .appendingPathComponent("default-photography.json")
        return try RubricLoader.load(url: rubricURL)
    }
}
