import ArgumentParser
import Foundation
import RollpickCore
import Testing

@testable import RollpickCLIKit

struct CLIParsingTests {
    @Test func scanParsesEveryOption() throws {
        let parsed = try RollpickCommand.parseAsRoot([
            "scan", "photos",
            "--rubric", "rubric.json",
            "--report", "report.json",
            "--cache", "cache.sqlite",
            "--max-px", "1200",
            "--no-burst",
            "--burst-gap", "1.5",
            "--decode-concurrency", "2",
            "--network-concurrency", "3",
            "--provider", "openrouter",
            "--endpoint", "https://endpoint.example/decisions",
            "--model", "test-model",
            "--api-key", "test-key",
            "--json",
            "--progress-json",
        ])

        let command = try #require(parsed as? ScanCommand)
        #expect(command.directory == "photos")
        #expect(command.rubric == "rubric.json")
        #expect(command.report == "report.json")
        #expect(command.cache == "cache.sqlite")
        #expect(command.maximumPixelSize == 1_200)
        #expect(command.burst == false)
        #expect(command.burstGap == 1.5)
        #expect(command.decodeConcurrency == 2)
        #expect(command.networkConcurrency == 3)
        #expect(command.provider == "openrouter")
        #expect(command.endpoint == "https://endpoint.example/decisions")
        #expect(command.model == "test-model")
        #expect(command.apiKey == "test-key")
        #expect(command.json)
        #expect(command.progressJson)
    }

    @Test func scanDefaultsMatchTheDocumentedValues() throws {
        let parsed = try RollpickCommand.parseAsRoot(["scan", "photos"])
        let command = try #require(parsed as? ScanCommand)

        #expect(command.maximumPixelSize == 1_536)
        #expect(command.burst)
        #expect(command.burstGap == 2.5)
        #expect(command.decodeConcurrency == 4)
        #expect(command.networkConcurrency == 16)
        #expect(command.provider == nil)
        #expect(command.json == false)
        #expect(command.progressJson == false)
    }

    @Test func scanProgressEventParsesDocumentedShape() throws {
        let event = ScanProgressEvent(
            engineProgress: CullEngine.Progress(
                completed: 2,
                total: 5,
                cachedHits: 7,
                apiCalls: 1,
                totalInputTokens: 10,
                currentStem: nil
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        let data = try encoder.encode(event)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let progress = try #require(object["progress"] as? [String: Any])

        #expect(progress["completed"] as? Int == 2)
        #expect(progress["total"] as? Int == 5)
        #expect(progress["cacheHits"] as? Int == 7)
        #expect(progress["apiCalls"] as? Int == 1)
        #expect(progress["phase"] == nil)
        #expect(try JSONDecoder().decode(ScanProgressEvent.self, from: data) == event)
    }

    @Test func nestedRubricAndCompletionCommandsParse() throws {
        let initParsed = try RollpickCommand.parseAsRoot(["rubric", "init", "rubric.json", "--force"])
        let initCommand = try #require(initParsed as? RubricInitCommand)
        #expect(initCommand.outputPath == "rubric.json")
        #expect(initCommand.force)

        let validateParsed = try RollpickCommand.parseAsRoot(["rubric", "validate", "rubric.json", "--json"])
        let validateCommand = try #require(validateParsed as? RubricValidateCommand)
        #expect(validateCommand.path == "rubric.json")
        #expect(validateCommand.json)

        let completionParsed = try RollpickCommand.parseAsRoot(["completion", "zsh"])
        let completionCommand = try #require(completionParsed as? CompletionCommand)
        #expect(completionCommand.shell == .zsh)
    }

    @Test func conflictingFlagsAreUsageErrors() {
        assertUsageError(["scan", "photos", "--burst", "--no-burst"])
        assertUsageError(["apply", "report.json", "--dry-run", "--yes"])
    }

    @Test func invalidRangesAndMissingRequiredOptionsAreUsageErrors() {
        assertUsageError(["scan", "photos", "--max-px", "0"])
        assertUsageError(["scan", "photos", "--burst-gap", "-0.1"])
        assertUsageError(["report", "report.json", "--pick-min", "1.2"])
        assertUsageError(["report", "report.json", "--hard-reject", "0.001"])
        assertUsageError(["bench", "photos", "--limit", "0"])
        assertUsageError(["eval", "labels.json"])
        assertUsageError(["rubric", "init", "--force"])
    }

    @Test func jsonModeDetectionStopsAtTheArgumentTerminator() {
        #expect(RollpickCommand.requestsJSONOutput(["scan", "photos", "--json"]))
        #expect(RollpickCommand.requestsJSONOutput(["rubric", "validate", "rubric.json", "--json"]))
        #expect(RollpickCommand.requestsJSONOutput(["rubric", "init", "--json"]))
        #expect(RollpickCommand.requestsJSONOutput(["scan", "photos"]) == false)
        #expect(RollpickCommand.requestsJSONOutput(["scan", "photos", "--", "--json"]) == false)
    }

    private func assertUsageError(_ arguments: [String]) {
        do {
            _ = try RollpickCommand.parseAsRoot(arguments)
            Issue.record("expected \(arguments.joined(separator: " ")) to fail validation")
        } catch {
            #expect(RollpickCommand.rollpickExitCode(for: error) == .usage)
        }
    }
}
