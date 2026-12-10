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
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 56).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 56).isActive = true

        let title = NSTextField(labelWithString: "Connect an AI Provider")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let body = NSTextField(
            wrappingLabelWithString: message
                ?? "AI Cull sends a small preview of each photo to the provider you choose for scoring. Your originals stay on this Mac."
        )
        body.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        body.preferredMaxLayoutWidth = 380
        let heading = NSStackView(views: [title, body])
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = 4

        let header = NSStackView(views: [icon, heading])
        header.alignment = .top
        header.spacing = 14

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        continueButton.title = photoCount == 1 ? "Cull 1 Photo" : "Cull \(photoCount) Photos"
        continueButton.keyEquivalent = "\r"
        continueButton.target = self
        continueButton.action = #selector(continueClicked(_:))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancelButton, continueButton])
        buttons.spacing = 12
        cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
        continueButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true

        let stack = NSStackView(views: [header, setupView, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.setCustomSpacing(24, after: setupView)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            root.widthAnchor.constraint(equalToConstant: 520),
        ])
        view = root

        // Line the form's controls up with the heading text beside the icon.
        setupView.labelColumnWidth = 56 + header.spacing - 8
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
