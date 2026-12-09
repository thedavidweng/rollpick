import AppKit

@MainActor
final class APIKeySheetController: NSViewController {
    private var panel: NSPanel?
    private let providerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let endpointField = NSTextField()
    private let modelField = NSTextField()
    private let secureField = NSSecureTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete Keychain Key", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var onChange: (@MainActor () -> Void)?
    private let reasonLabel = NSTextField(wrappingLabelWithString: "")
    /// Explains why the sheet opened, e.g. when AI Cull is waiting for a key.
    var reason: String?

    var isPresented: Bool {
        panel != nil
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 330))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let title = NSTextField(labelWithString: "Decisions API Settings")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        stack.addArrangedSubview(title)

        reasonLabel.font = .systemFont(ofSize: 12)
        reasonLabel.preferredMaxLayoutWidth = 400
        stack.addArrangedSubview(reasonLabel)

        providerPopup.removeAllItems()
        providerPopup.addItems(withTitles: AppDecisionsProvider.allCases.map(\.title))
        providerPopup.target = self
        providerPopup.action = #selector(providerChanged(_:))
        stack.addArrangedSubview(makeRow(label: "Provider", control: providerPopup))

        endpointField.placeholderString = "Default endpoint for the selected provider"
        endpointField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        stack.addArrangedSubview(makeRow(label: "Endpoint", control: endpointField))

        modelField.placeholderString = "Optional model override"
        modelField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        stack.addArrangedSubview(makeRow(label: "Model", control: modelField))

        secureField.placeholderString = "Paste an API key for the selected provider"
        secureField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        stack.addArrangedSubview(makeRow(label: "API key", control: secureField))

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.preferredMaxLayoutWidth = 400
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
        let provider = APISettingsStore.provider
        selectProvider(provider)
        endpointField.stringValue = APISettingsStore.endpointString(provider: provider) ?? ""
        modelField.stringValue = APISettingsStore.modelOverride(provider: provider) ?? ""
        updateStatus()
        reasonLabel.stringValue = reason ?? ""
        reasonLabel.isHidden = reason == nil
        let panel = NSPanel(
            contentRect: view.frame,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Decisions API Settings"
        panel.contentViewController = self
        self.panel = panel
        window.beginSheet(panel)
    }

    private func makeRow(label: String, control: NSControl) -> NSStackView {
        let labelField = NSTextField(labelWithString: label)
        labelField.alignment = .right
        labelField.widthAnchor.constraint(equalToConstant: 70).isActive = true
        let row = NSStackView(views: [labelField, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func selectedProvider() -> AppDecisionsProvider {
        AppDecisionsProvider.allCases[safe: providerPopup.indexOfSelectedItem] ?? .google
    }

    private func selectProvider(_ provider: AppDecisionsProvider) {
        guard let index = AppDecisionsProvider.allCases.firstIndex(of: provider) else {
            return
        }
        providerPopup.selectItem(at: index)
    }

    private func updateStatus() {
        statusLabel.textColor = .secondaryLabelColor
        let provider = selectedProvider()
        let environmentNames = provider.environmentKeys.joined(separator: " or ")
        if APIKeyStore.hasEnvironmentKey(provider: provider) {
            statusLabel.stringValue = "\(environmentNames) is set in the environment and takes precedence. Existing secrets are never displayed."
        } else if APIKeyStore.hasKeychainKey(provider: provider) {
            statusLabel.stringValue = "A key for \(provider.title) is stored in the login keychain. Existing secrets are never displayed."
        } else {
            statusLabel.stringValue = "No key is configured for \(provider.title). Save one here or set \(environmentNames) in the environment."
        }
        if provider == .systemOne {
            statusLabel.stringValue += " Localhost System One endpoints may run without a key."
        }
    }

    @objc private func providerChanged(_ sender: Any?) {
        let provider = selectedProvider()
        endpointField.stringValue = APISettingsStore.endpointString(provider: provider) ?? ""
        modelField.stringValue = APISettingsStore.modelOverride(provider: provider) ?? ""
        secureField.stringValue = ""
        secureField.placeholderString = "Paste an API key for \(provider.title)"
        updateStatus()
    }

    @objc private func save(_ sender: Any?) {
        let provider = selectedProvider()
        let endpointString = normalized(endpointField.stringValue)
        let endpointURL: URL
        if let endpointString {
            guard let parsedEndpoint = validEndpointURL(endpointString) else {
                presentInlineError("Endpoint must be an absolute http or https URL.")
                return
            }
            endpointURL = parsedEndpoint
        } else {
            endpointURL = provider.defaultEndpointURL
        }

        do {
            let key = normalized(secureField.stringValue)
            if let key {
                try APIKeyStore.saveToKeychain(key, provider: provider)
            }
            APISettingsStore.provider = provider
            APISettingsStore.setEndpointString(endpointString, provider: provider)
            APISettingsStore.setModelOverride(normalized(modelField.stringValue), provider: provider)
            let resolvedKey = key ?? APIKeyStore.resolvedKey(provider: provider)
            if resolvedKey == nil, !APISettingsStore.allowsEmptyKey(provider: provider, endpointURL: endpointURL) {
                updateStatus()
                presentInlineError("A key is required for \(provider.title); the settings were saved but no key is configured.")
                secureField.stringValue = ""
                onChange?()
                return
            }
            secureField.stringValue = ""
            updateStatus()
            closeSheet()
            onChange?()
        } catch {
            presentInlineError("The key could not be saved to Keychain.")
        }
    }

    @objc private func deleteKey(_ sender: Any?) {
        do {
            try APIKeyStore.deleteKeychainKey(provider: selectedProvider())
            updateStatus()
            onChange?()
        } catch {
            presentInlineError("The keychain key could not be deleted.")
        }
    }

    @objc private func cancel(_ sender: Any?) {
        closeSheet()
    }

    private func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func validEndpointURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            url.host != nil
        else {
            return nil
        }
        return url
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

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
