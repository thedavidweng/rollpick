import AppKit

/// Asks for a provider key at the moment AI Cull needs one, then starts the cull as soon as it is connected.
@MainActor
final class ProviderSetupSheetController: NSViewController {
    private let rubricModel: String
    private let photoCount: Int
    private lazy var setupView = ProviderSetupView(rubricModel: rubricModel)
    private let continueButton = NSButton(title: "", target: nil, action: nil)
    private var panel: NSPanel?
    private var onFinish: (@MainActor (Bool) -> Void)?
    var message: String?

    init(rubricModel: String, photoCount: Int) {
        self.rubricModel = rubricModel
        self.photoCount = photoCount
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        continueButton.title = photoCount == 1 ? "Cull 1 Photo" : "Cull \(photoCount) Photos"
        continueButton.keyEquivalent = "\r"
        continueButton.target = self
        continueButton.action = #selector(continueClicked(_:))

        // The form's labels sit in the icon's column so its controls line up with the text.
        setupView.labelColumnWidth = SheetLayout.iconSize + SheetLayout.iconSpacing - 8
        view = SheetLayout.make(
            title: "Connect an AI Provider",
            body: message
                ?? "AI Cull sends a small preview of each photo to the provider you choose for scoring. Your originals stay on this Mac.",
            form: setupView,
            buttons: [cancelButton, continueButton]
        )
        setupView.onChange = { [weak self] in
            self?.updateContinueButton()
        }
        updateContinueButton()
    }

    /// `onFinish(true)` means the provider is ready and the cull should start now.
    func present(under window: NSWindow, onFinish: @escaping @MainActor (Bool) -> Void) {
        self.onFinish = onFinish
        let panel = NSPanel(contentViewController: self)
        panel.styleMask = [.titled]
        panel.title = "Connect an AI Provider"
        self.panel = panel
        window.beginSheet(panel)
    }

    private func updateContinueButton() {
        continueButton.isEnabled = setupView.readiness == .ready
    }

    @objc private func continueClicked(_ sender: Any?) {
        setupView.commitPendingEdits()
        guard setupView.readiness == .ready else {
            return
        }
        close(started: true)
    }

    @objc private func cancel(_ sender: Any?) {
        setupView.commitPendingEdits()
        close(started: false)
    }

    private func close(started: Bool) {
        guard let panel, let parent = panel.sheetParent else {
            return
        }
        parent.endSheet(panel)
        self.panel = nil
        onFinish?(started)
    }
}
