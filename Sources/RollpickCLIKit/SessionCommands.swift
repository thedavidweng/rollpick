import ArgumentParser
import Foundation
import RollpickCore

extension SessionLocation: ExpressibleByArgument {}

struct SessionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "session",
        abstract: "Show or change where cull sessions are saved",
        discussion: """
            A folder's session holds every verdict, star rating, and manual mark. It is saved either as Rollpick.json in the photo folder or in Rollpick's library, the same setting as the app's Settings › General › Save Results. Sessions in the other location are still found, and the next save moves them.

            Examples:
              rollpick session location
              rollpick session location library
              rollpick session path photos/ --json
            """,
        subcommands: [SessionLocationCommand.self, SessionPathCommand.self]
    )

    mutating func run() throws {
        throw CLIError.usage("session expects an action: location or path")
    }
}

struct SessionLocationCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "location",
        abstract: "Show or save where new sessions are saved",
        discussion: """
            Without an argument, shows the saved location. photo-folder writes Rollpick.json beside the photos; library writes into Rollpick's Application Support folder and leaves the photo folder untouched.

            Examples:
              rollpick session location --json
              rollpick session location photo-folder
            """
    )

    @Argument(help: ArgumentHelp("Location to save", valueName: "photo-folder|library"))
    var location: SessionLocation?

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable location summary")
    var json = false

    mutating func run() throws {
        let defaults = DecisionsProviderSettings.app().defaults
        if let location {
            SessionReportStore.saveLocation(location, defaults: defaults)
        }
        let store = SessionReportStore(defaults: defaults)
        let output = SessionLocationOutput(
            location: store.location.rawValue,
            sessionsPath: store.sessionsDirectory.path,
            cachePath: store.cacheURL.path
        )
        if json {
            try CLIFormat.printJSON(output)
        } else {
            print(store.location == .photoFolder
                ? "Sessions are saved as \(SessionReportStore.fileName) in each photo folder"
                : "Sessions are saved in \(output.sessionsPath)")
            print("Answer cache: \(output.cachePath)")
        }
    }
}

struct SessionPathCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "path",
        abstract: "Show where a photo folder's session is",
        discussion: """
            Prints the session file the other commands read for <folder>: the existing one if there is one, otherwise where the next scan will write it.

            Examples:
              rollpick session path photos/
              rollpick session path photos/ --json
            """
    )

    @Argument(help: ArgumentHelp("Photo folder", valueName: "folder"), completion: .directory)
    var folder: String

    @Flag(name: .customLong("json"), help: "Print a compact machine-readable path summary")
    var json = false

    mutating func run() throws {
        let folderURL = try CLICommands.validatedDirectoryURL(folder)
        let store = CLISession.store
        try store.migrateLegacyResults(in: folderURL)
        let existing = store.existingSessionURL(for: folderURL)
        let output = SessionPathOutput(
            folder: folderURL.path,
            sessionPath: (existing ?? store.sessionURL(for: folderURL)).path,
            exists: existing != nil
        )
        if json {
            try CLIFormat.printJSON(output)
        } else {
            print(output.exists ? output.sessionPath : "\(output.sessionPath) (not created yet)")
        }
    }
}

struct SessionLocationOutput: Encodable {
    let location: String
    let sessionsPath: String
    let cachePath: String
}

struct SessionPathOutput: Encodable {
    let folder: String
    let sessionPath: String
    let exists: Bool
}
