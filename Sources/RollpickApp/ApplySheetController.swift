import AppKit
import RollpickCore

@MainActor
final class ApplySheetController: NSViewController {
    private let store: CullSessionStore
    private let coordinator = ApplyCoordinator()
    private var panel: NSPanel?
    private let xmpCheckbox = NSButton(checkboxWithTitle: "Write XMP sidecars (rating, pick flag, tags)", target: nil, action: nil)
    private let finderCheckbox = NSButton(checkboxWithTitle: "Write macOS Finder tags", target: nil, action: nil)
    private let photosCheckbox = NSButton(checkboxWithTitle: "Write Apple Photos ratings", target: nil, action: nil)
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
        view = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 260))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let title = NSTextField(labelWithString: "Apply Culling Metadata")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        stack.addArrangedSubview(title)

        xmpCheckbox.state = .on
        finderCheckbox.state = .on
        photosCheckbox.state = .off
        xmpCheckbox.target = self
        xmpCheckbox.action = #selector(optionsChanged(_:))
        finderCheckbox.target = self
        finderCheckbox.action = #selector(optionsChanged(_:))
        photosCheckbox.target = self
        photosCheckbox.action = #selector(optionsChanged(_:))
        stack.addArrangedSubview(xmpCheckbox)
        stack.addArrangedSubview(finderCheckbox)
        stack.addArrangedSubview(photosCheckbox)

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.startAnimation(nil)
        let summaryRow = NSStackView(views: [progressIndicator, summaryLabel])
        summaryRow.orientation = .horizontal
        summaryRow.spacing = 8
        stack.addArrangedSubview(summaryRow)

        applyButton.keyEquivalent = "\r"
        applyButton.isEnabled = false
        applyButton.target = self
        applyButton.action = #selector(applyNow(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        let buttonRow = NSStackView(views: [cancelButton, applyButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8
        stack.addArrangedSubview(buttonRow)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor),
        ])
    }

    func present(under window: NSWindow, completion: @escaping @MainActor (_ message: String, _ failedCount: Int) -> Void) {
        onCompletion = completion
        let panel = NSPanel(
            contentRect: view.frame,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Apply Outputs"
        panel.contentViewController = self
        self.panel = panel
        window.beginSheet(panel)
        startDryRun()
    }

    private func startDryRun() {
        runningTask?.cancel()
        applyButton.isEnabled = false
        progressIndicator.isHidden = false
        progressIndicator.startAnimation(nil)
        summaryLabel.stringValue = "Preparing dry run…"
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
            self.progressIndicator.isHidden = true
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
        let detail = parts.isEmpty ? "no changes" : parts.joined(separator: ", ")
        return summary.dryRun
            ? "Will write \(detail). Original image data is never changed."
            : "Wrote \(detail)."
    }

    @objc private func optionsChanged(_ sender: Any?) {
        startDryRun()
    }

    @objc private func applyNow(_ sender: Any?) {
        applyButton.isEnabled = false
        progressIndicator.isHidden = false
        progressIndicator.startAnimation(nil)
        summaryLabel.stringValue = "Writing metadata…"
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
