import ArgumentParser
import Testing

@testable import RollpickCLIKit

struct TriageCLIParsingTests {
    @Test func listParsesEveryOption() throws {
        let parsed = try RollpickCommand.parseAsRoot([
            "list", "photos",
            "--rubric", "rubric.json",
            "--filter", "picks",
            "--manual",
            "--sort", "score",
            "--limit", "20",
            "--json",
        ])

        let command = try #require(parsed as? ListCommand)
        #expect(command.report == "photos")
        #expect(command.rubric == "rubric.json")
        #expect(command.filter == .picks)
        #expect(command.manual)
        #expect(command.sort == .score)
        #expect(command.limit == 20)
        #expect(command.json)
    }

    @Test func showAndMarkParse() throws {
        let showParsed = try RollpickCommand.parseAsRoot(["show", "report.json", "IMG_0001", "--json"])
        let showCommand = try #require(showParsed as? ShowCommand)
        #expect(showCommand.report == "report.json")
        #expect(showCommand.stem == "IMG_0001")
        #expect(showCommand.json)

        let markParsed = try RollpickCommand.parseAsRoot([
            "mark", "report.json", "IMG_0001", "IMG_0002",
            "--verdict", "reject",
            "--stars", "1",
            "--dry-run",
            "--json",
        ])
        let markCommand = try #require(markParsed as? MarkCommand)
        #expect(markCommand.stems == ["IMG_0001", "IMG_0002"])
        #expect(markCommand.verdict == .reject)
        #expect(markCommand.stars == 1)
        #expect(markCommand.dryRun)
        #expect(markCommand.json)
    }

    @Test func burstSubcommandsParse() throws {
        let listParsed = try RollpickCommand.parseAsRoot(["burst", "list", "photos", "--json"])
        let listCommand = try #require(listParsed as? BurstListCommand)
        #expect(listCommand.report == "photos")
        #expect(listCommand.json)

        let keepParsed = try RollpickCommand.parseAsRoot(["burst", "keep", "report.json", "IMG_0002", "--dry-run"])
        let keepCommand = try #require(keepParsed as? BurstKeepCommand)
        #expect(keepCommand.report == "report.json")
        #expect(keepCommand.stem == "IMG_0002")
        #expect(keepCommand.dryRun)
    }

    @Test func reportResetAndWriteParse() throws {
        let parsed = try RollpickCommand.parseAsRoot(["report", "photos", "--reset", "--write", "--json"])
        let command = try #require(parsed as? ReportCommand)
        #expect(command.reportPath == "photos")
        #expect(command.reset)
        #expect(command.write)
        #expect(command.json)
    }

    @Test func triageValidationFailuresAreUsageErrors() {
        assertUsageError(["list", "report.json", "--limit", "0"])
        assertUsageError(["list", "report.json", "--filter", "bogus"])
        assertUsageError(["mark", "report.json", "IMG_0001"])
        assertUsageError(["mark", "report.json", "IMG_0001", "--clear", "--stars", "2"])
        assertUsageError(["mark", "report.json", "IMG_0001", "--stars", "6"])
        assertUsageError(["mark", "report.json", "IMG_0001", "--verdict", "bogus"])
        assertUsageError(["report", "report.json", "--reset", "--pick-min", "0.7"])
        assertUsageError(["report", "report.json", "--write", "--out", "copy.json"])
    }

    @Test func jsonModeDetectionIncludesTriageCommands() {
        #expect(RollpickCommand.requestsJSONOutput(["list", "report.json", "--json"]))
        #expect(RollpickCommand.requestsJSONOutput(["show", "report.json", "IMG_0001", "--json"]))
        #expect(RollpickCommand.requestsJSONOutput(["mark", "report.json", "IMG_0001", "--clear", "--json"]))
        #expect(RollpickCommand.requestsJSONOutput(["burst", "list", "report.json", "--json"]))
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
