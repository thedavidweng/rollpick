import AppKit

@MainActor
final class APIKeySheetController: NSViewController {
    private var panel: NSPanel?
    private let secureField = NSSecureTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete Keychain Key", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var onChange: (@MainActor () -> Void)?

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 190))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let title = NSTextField(labelWithString: "Gemini API Key")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        stack.addArrangedSubview(title)

        secureField.placeholderString = "Paste a Gemini API key"
        secureField.widthAnchor.constraint(equalToConstant: 380).isActive = true
        stack.addArrangedSubview(secureField)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(statusLabel)

        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(save(_:))
        deleteButton.target = self
        deleteButton.action = #selector(deleteKey(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        let buttons = NSStackView(views: [deleteButton, cancelButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        stack.addArrangedSubview(buttons)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
        ])
    }

    func present(under window: NSWindow, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        updateStatus()
        let panel = NSPanel(
            contentRect: view.frame,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Gemini API Key"
        panel.contentViewController = self
        self.panel = panel
        window.beginSheet(panel)
    }

    private func updateStatus() {
        if APIKeyStore.hasEnvironmentKey() {
            statusLabel.stringValue = "GEMINI_API_KEY is set in the environment and takes precedence. The keychain entry is used only when the environment variable is absent."
        } else if APIKeyStore.hasKeychainKey() {
            statusLabel.stringValue = "A key is stored in the login keychain. Existing secrets are never displayed."
        } else {
            statusLabel.stringValue = "No key is configured. Save one here or set GEMINI_API_KEY in the environment."
        }
    }

    @objc private func save(_ sender: Any?) {
        do {
            try APIKeyStore.saveToKeychain(secureField.stringValue)
            secureField.stringValue = ""
            updateStatus()
            onChange?()
            closeSheet()
        } catch {
            presentInlineError("The key could not be saved to Keychain.")
        }
    }

    @objc private func deleteKey(_ sender: Any?) {
        do {
            try APIKeyStore.deleteKeychainKey()
            updateStatus()
            onChange?()
        } catch {
            presentInlineError("The keychain key could not be deleted.")
        }
    }

    @objc private func cancel(_ sender: Any?) {
        closeSheet()
    }

    private func presentInlineError(_ message: String) {
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = message
    }

    private func closeSheet() {
        guard let panel, let parent = panel.sheetParent else {
            return
        }
        parent.endSheet(panel)
        self.panel = nil
    }
}
