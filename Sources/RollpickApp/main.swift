import AppKit
import Foundation
import RollpickCore

let arguments = CommandLine.arguments

enum SmokeCheckError: Error {
    case storeInvariantFailed
}

if arguments.contains("--version") {
    print("RollpickApp 0.1.0")
    exit(0)
}

if arguments.contains("--smoke-check") {
    do {
        let rubric = try EmbeddedRubric.load()
        let asset = LogicalAsset(
            captureStem: "smoke-check",
            primaryFileURL: URL(fileURLWithPath: "/tmp/smoke-check.jpg"),
            fileSizeBytes: 0
        )
        let evaluation = DecisionEvaluator().evaluate(
            asset: asset,
            answers: [:],
            rubric: rubric
        )
        guard !rubric.hardGates.isEmpty, evaluation.verdict == .review else {
            print("RollpickApp smoke-check failed")
            exit(1)
        }
        try MainActor.assumeIsolated {
            let store = CullSessionStore(rubric: rubric)
            store.loadFolder(rootURL: asset.primaryFileURL.deletingLastPathComponent(), assets: [asset])
            store.setVerdict(.pick, for: asset.captureStem)
            store.setStarRating(5, for: asset.captureStem)
            store.filter = .picks
            guard store.rows.count == 1,
                store.rows.first?.evaluation?.verdict == .pick,
                store.rows.first?.evaluation?.starRating == 5
            else {
                throw SmokeCheckError.storeInvariantFailed
            }

            let smokeRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("rollpickapp-smoke-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: smokeRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: smokeRoot) }
            guard let snapshot = store.makePersistedSession() else {
                throw SmokeCheckError.storeInvariantFailed
            }
            let smokeStore = SessionReportStore(location: .photoFolder, libraryURL: smokeRoot)
            try smokeStore.save(snapshot, folder: smokeRoot)
            guard let persisted = try smokeStore.load(folder: smokeRoot) else {
                throw SmokeCheckError.storeInvariantFailed
            }
            let restoredStore = CullSessionStore(rubric: rubric)
            restoredStore.loadFolder(rootURL: smokeRoot, assets: [asset])
            guard restoredStore.installRestoredReport(persisted),
                restoredStore.evaluation(for: asset.captureStem)?.verdict == .pick,
                restoredStore.evaluation(for: asset.captureStem)?.starRating == 5
            else {
                throw SmokeCheckError.storeInvariantFailed
            }
            let plainReport = try JSONDecoder().decode(
                CullReport.self,
                from: Data(contentsOf: smokeStore.sessionURL(for: smokeRoot))
            )
            guard plainReport.evaluations.first?.verdict == .pick,
                plainReport.evaluations.first?.starRating == 5
            else {
                throw SmokeCheckError.storeInvariantFailed
            }
            _ = ThumbnailCache()

            let undoManager = UndoManager()
            undoManager.groupsByEvent = false
            let burstRoot = URL(fileURLWithPath: "/tmp/rollpick-smoke-burst", isDirectory: true)
            let burstAssets = ["a", "b", "c"].map { stem in
                LogicalAsset(
                    captureStem: stem,
                    primaryFileURL: burstRoot.appendingPathComponent("\(stem).jpg"),
                    burstGroupID: stem == "c" ? nil : "burst-1",
                    fileSizeBytes: 0
                )
            }
            let burstStore = CullSessionStore(rubric: rubric, customRubricPath: RubricSettingsStore.customRubricPath)
            burstStore.undoManager = undoManager
            burstStore.loadFolder(rootURL: burstRoot, assets: burstAssets)
            @MainActor func undoable(_ change: () -> Void) {
                undoManager.beginUndoGrouping()
                change()
                undoManager.endUndoGrouping()
            }
            undoable { burstStore.setVerdict(.review, for: "a") }
            var keepResult = CullSessionStore.BurstKeepResult.notInBurst
            undoable { keepResult = burstStore.keepBestOfBurst("a") }
            guard keepResult == .kept(rejectedCount: 1),
                burstStore.evaluation(for: "a")?.verdict == .pick,
                burstStore.evaluation(for: "b")?.verdict == .reject,
                burstStore.evaluation(for: "c") == nil,
                burstStore.keepBestOfBurst("c") == .notInBurst
            else {
                throw SmokeCheckError.storeInvariantFailed
            }
            undoManager.undo()
            guard burstStore.evaluation(for: "a")?.verdict == .review, burstStore.evaluation(for: "b") == nil else {
                throw SmokeCheckError.storeInvariantFailed
            }
            undoManager.redo()
            guard burstStore.evaluation(for: "b")?.verdict == .reject else {
                throw SmokeCheckError.storeInvariantFailed
            }
            undoable { burstStore.replaceRubric(rubric, customPath: "/tmp/other-rubric.json") }
            guard burstStore.evaluatedCount == 0 else {
                throw SmokeCheckError.storeInvariantFailed
            }
            undoManager.undo()
            guard burstStore.customRubricPath == RubricSettingsStore.customRubricPath, burstStore.evaluation(for: "a")?.verdict == .pick else {
                throw SmokeCheckError.storeInvariantFailed
            }
        }
        print("RollpickApp smoke-check ok: \(rubric.hardGates.count) gates, \(rubric.aestheticScores.count) score dimensions")
        exit(0)
    } catch {
        print("RollpickApp smoke-check failed: \(error.localizedDescription)")
        exit(1)
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
