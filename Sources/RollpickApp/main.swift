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
            _ = ThumbnailCache()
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
