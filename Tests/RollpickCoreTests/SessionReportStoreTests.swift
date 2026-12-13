import Foundation
import Testing

@testable import RollpickCore

struct SessionReportStoreTests {
    @Test func sessionMovesToTheConfiguredLocationOnSave() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollpick-store-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let folder = sandbox.appendingPathComponent("Shoot", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = sandbox.appendingPathComponent("Library", isDirectory: true)
        let session = PersistedCullSession(model: "m", rubricVersion: "1", generatedAt: Date(timeIntervalSince1970: 0), evaluations: [])

        let inFolder = SessionReportStore(location: .photoFolder, libraryURL: library)
        try inFolder.save(session, folder: folder)
        let folderFile = folder.appendingPathComponent("Rollpick.json")
        #expect(FileManager.default.fileExists(atPath: folderFile.path))

        let inLibrary = SessionReportStore(location: .library, libraryURL: library)
        let libraryFile = inLibrary.sessionURL(for: folder)
        #expect(libraryFile.deletingLastPathComponent() == inLibrary.sessionsDirectory)
        #expect(libraryFile.lastPathComponent.hasPrefix("Shoot-"))
        #expect(inLibrary.existingSessionURL(for: folder) == folderFile)
        #expect(try inLibrary.load(folder: folder) == session)

        try inLibrary.save(session, folder: folder)
        #expect(!FileManager.default.fileExists(atPath: folderFile.path))
        #expect(inLibrary.existingSessionURL(for: folder) == libraryFile)
        #expect(try inFolder.load(folder: folder) == session)
        #expect(inFolder.cacheURL == library.appendingPathComponent("answers.sqlite"))
    }

    @Test func theNewerCopyWinsWhenBothLocationsHaveOne() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollpick-store-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let folder = sandbox.appendingPathComponent("Shoot", isDirectory: true)
        let store = SessionReportStore(location: .photoFolder, libraryURL: sandbox.appendingPathComponent("Library"))
        let old = PersistedCullSession(model: "old", rubricVersion: "1", generatedAt: Date(timeIntervalSince1970: 0), evaluations: [])
        let new = PersistedCullSession(model: "new", rubricVersion: "1", generatedAt: Date(timeIntervalSince1970: 0), evaluations: [])
        let folderFile = store.sessionURL(for: folder)
        let libraryFile = store.sessionURL(for: folder, location: .library)
        try SessionReportStore.save(old, to: folderFile)
        try SessionReportStore.save(new, to: libraryFile)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: folderFile.path)

        #expect(store.existingSessionURL(for: folder) == libraryFile)
        #expect(try store.load(folder: folder)?.model == "new")
    }

    @Test func locationIsReadFromSettings() throws {
        let suiteName = "dev.rollpick.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        #expect(SessionReportStore(defaults: defaults).location == .photoFolder)
        SessionReportStore.saveLocation(.library, defaults: defaults)
        #expect(SessionReportStore(defaults: defaults).location == .library)
    }
}
