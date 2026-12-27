import AppKit
import RollpickCore

@MainActor
final class ApplySheetController: NSViewController {
    private let store: CullSessionStore
    private let coordinator = ApplyCoordinator()
    private var panel: NSPanel?
    private let xmpCheckbox = NSButton(checkboxWithTitle: "XMP sidecars", target: nil, action: nil)
    private let finderCheckbox = NSButton(checkboxWithTitle: "Finder tags", target: nil, action: nil)
    private let photosCheckbox = NSButton(checkboxWithTitle: "Apple Photos ratings", target: nil, action: nil)
    private let summaryLabel = NSTextField(wrappingLabelWithString: "Preparing dry run…")
    private let progressIndicator = NSProgressIndicator()
    private let applyButton = NSButton(title: "Apply", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var plannedOptions = ApplyOptions(dryRun: true)
    private var runningTask: Task<Void, Never>?
    private var onCompletion: (@MainActor (String, Int) -> Void)?

    init(store: CullSessionStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        xmpCheckbox.state = .on
        finderCheckbox.state = .on
        photosCheckbox.state = .off
        var options: [NSView] = []
        for (checkbox, note) in [
            (xmpCheckbox, "Rating, pick flag, and labels that Lightroom, Capture One, and Bridge read."),
            (finderCheckbox, "Pick, Review, and Reject tags you can search and filter in Finder."),
            (photosCheckbox, "Star ratings on the matching photos in your Photos library."),
        ] {
            checkbox.target = self
            checkbox.action = #selector(optionsChanged(_:))
            let noteLabel = NSTextField(wrappingLabelWithString: note)
            noteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            noteLabel.textColor = .secondaryLabelColor
            noteLabel.preferredMaxLayoutWidth = 360
            let noteRow = NSStackView(views: [noteLabel])
            noteRow.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
            let group = NSStackView(views: [checkbox, noteRow])
            group.orientation = .vertical
            group.alignment = .leading
            group.spacing = 2
            options.append(group)
        }

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        // Stays in the row when stopped so the summary text doesn't jump sideways.
        progressIndicator.isDisplayedWhenStopped = false
        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.preferredMaxLayoutWidth = 360
        let summaryRow = NSStackView(views: [progressIndicator, summaryLabel])
        summaryRow.spacing = 6
        summaryRow.alignment = .centerY
        options.append(summaryRow)
        let optionsStack = NSStackView(views: options)
        optionsStack.orientation = .vertical
        optionsStack.alignment = .leading
        optionsStack.spacing = 10
        optionsStack.setCustomSpacing(16, after: options[2])

        applyButton.keyEquivalent = "\r"
        // Wide enough for "Write 1234 Changes" so the buttons don't move as the count changes.
        applyButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        applyButton.isEnabled = false
        applyButton.target = self
        applyButton.action = #selector(applyNow(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))

        view = SheetLayout.make(
            title: "Write Ratings and Tags",
            body: "Original image data never changes.",
            content: [optionsStack],
            buttons: [cancelButton, applyButton]
        )
    }

    func present(under window: NSWindow, completion: @escaping @MainActor (_ message: String, _ failedCount: Int) -> Void) {
        onCompletion = completion
        let panel = NSPanel(contentViewController: self)
        panel.styleMask = [.titled]
        panel.title = "Write Ratings and Tags"
        self.panel = panel
        window.beginSheet(panel)
        startDryRun()
    }

    private func startDryRun() {
        runningTask?.cancel()
        applyButton.isEnabled = false
        progressIndicator.startAnimation(nil)
        summaryLabel.stringValue = "Checking what will change…"
        plannedOptions = options(dryRun: true)
        let evaluations = store.evaluatedRowsForOutput
        let assets = store.assets
        let options = plannedOptions
        runningTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            let summary = await self.coordinator.apply(evaluations: evaluations, assets: assets, options: options)
            guard !Task.isCancelled else {
                return
            }
            self.progressIndicator.stopAnimation(nil)
            self.summaryLabel.stringValue = self.describe(summary)
            self.applyButton.isEnabled = summary.plannedCount > 0
            self.applyButton.title = summary.plannedCount > 0 ? "Write \(summary.plannedCount) Changes" : "Nothing to Write"
        }
    }

    private func options(dryRun: Bool) -> ApplyOptions {
        ApplyOptions(
            writeXMP: xmpCheckbox.state == .on,
            embedJPEGXMP: false,
            writeFinderTags: finderCheckbox.state == .on,
            writePhotoKitRatings: photosCheckbox.state == .on,
            dryRun: dryRun
        )
    }

    private func describe(_ summary: ApplySummary) -> String {
        let xmpCount = summary.actions.count { $0.kind == .writeXMPSidecar }
        let finderCount = summary.actions.count { $0.kind == .writeFinderTags }
        let photosCount = summary.actions.count { $0.kind == .writePhotoKitRating }
        var parts: [String] = []
        if xmpCount > 0 { parts.append("\(xmpCount) XMP \(xmpCount == 1 ? "sidecar" : "sidecars")") }
        if finderCount > 0 { parts.append("\(finderCount) Finder tag \(finderCount == 1 ? "update" : "updates")") }
        if photosCount > 0 { parts.append("\(photosCount) Photos \(photosCount == 1 ? "rating" : "ratings")") }
        if summary.skippedCount > 0 { parts.append("\(summary.skippedCount) skipped") }
        if summary.failedCount > 0 { parts.append("\(summary.failedCount) failed") }
        let detail = parts.isEmpty ? "no changes" : ListFormatter.localizedString(byJoining: parts)
        return summary.dryRun ? "Rollpick will write \(detail)." : "Wrote \(detail)."
    }

    @objc private func optionsChanged(_ sender: Any?) {
        startDryRun()
    }

    @objc private func applyNow(_ sender: Any?) {
        applyButton.isEnabled = false
        progressIndicator.startAnimation(nil)
        summaryLabel.stringValue = "Writing…"
        let evaluations = store.evaluatedRowsForOutput
        let assets = store.assets
        let writeOptions = options(dryRun: false)
        runningTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            let summary = await self.coordinator.apply(evaluations: evaluations, assets: assets, options: writeOptions)
            guard !Task.isCancelled else {
                return
            }
            let message = self.describe(summary)
            self.closeSheet()
            self.onCompletion?(message, summary.failedCount)
        }
    }

    @objc private func cancel(_ sender: Any?) {
        runningTask?.cancel()
        closeSheet()
    }

    private func closeSheet() {
        guard let panel, let parent = panel.sheetParent else {
            return
        }
        parent.endSheet(panel)
        self.panel = nil
    }
}
