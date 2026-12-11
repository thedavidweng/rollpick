import AppKit
import RollpickCore

/// The one place a Decisions provider is chosen and its key entered. Settings and the first-run sheet both
/// host it. Changes apply as soon as they are valid: a pasted key is cleaned, matched to its provider,
/// checked with the provider, and saved to Keychain unless the provider rejects it.
@MainActor
final class ProviderSetupView: NSView, NSTextFieldDelegate {
    enum Readiness: Equatable {
        case notConfigured
        case checking
        case ready
        case rejected
    }

    /// Called after the readiness, the status line, or the visible rows change, so a host can update its
    /// buttons and size.
    var onChange: (@MainActor () -> Void)?
    private(set) var readiness: Readiness = .notConfigured {
        didSet { onChange?() }
    }

    private let rubricModel: String
    private let providerSettings = DecisionsProviderSettings(defaults: .standard)
    private let grid = NSGridView()
    private let providerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let keyField = NSSecureTextField()
    private let statusIcon = NSImageView()
    private let statusSpinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let getKeyButton = NSButton()
    private let removeKeyButton = NSButton(title: "Remove Key", target: nil, action: nil)
    private let advancedDisclosure = NSButton()
    private let endpointField = NSTextField()
    private let modelField = NSTextField()
    private var keyActionsRow: NSGridRow?
    private var advancedRow: NSGridRow?
    private var endpointRow: NSGridRow?
    private var modelRow: NSGridRow?
    private var checkTask: Task<Void, Never>?
    private var keyFieldLength = 0

    init(rubricModel: String) {
        self.rubricModel = rubricModel
        super.init(frame: .zero)
        build()
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var provider: DecisionsProvider {
        DecisionsProvider.allCases[providerPopup.indexOfSelectedItem]
    }

    var labelColumnWidth: CGFloat? {
        didSet { grid.column(at: 0).width = labelColumnWidth ?? NSGridView.sizedForContent }
    }

    /// Reads the saved provider, endpoint, and model, then checks the saved key, if any, with its provider.
    func reload() {
        providerPopup.selectItem(at: DecisionsProvider.allCases.firstIndex(of: providerSettings.provider) ?? 0)
        showSavedState(checkSavedKey: true)
    }

    /// Saves edits still in the endpoint and model fields, e.g. before a sheet closes.
    func commitPendingEdits() {
        window?.makeFirstResponder(nil)
        saveEndpointAndModel()
    }

    // MARK: - Layout

    private func build() {
        providerPopup.addItems(withTitles: DecisionsProvider.allCases.map(\.title))
        providerPopup.target = self
        providerPopup.action = #selector(providerChanged(_:))
        providerPopup.setAccessibilityLabel("Provider")

        keyField.delegate = self
        keyField.setAccessibilityLabel("API key")
        keyField.lineBreakMode = .byTruncatingTail
        keyField.widthAnchor.constraint(equalToConstant: 300).isActive = true

        statusIcon.setContentHuggingPriority(.required, for: .horizontal)
        statusIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        statusIcon.heightAnchor.constraint(equalToConstant: 14).isActive = true
        statusSpinner.style = .spinning
        statusSpinner.controlSize = .small
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.preferredMaxLayoutWidth = 280
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let statusRow = NSStackView(views: [statusSpinner, statusIcon, statusLabel])
        statusRow.spacing = 5
        statusRow.alignment = .top
        statusRow.setAccessibilityElement(true)
        statusRow.setAccessibilityRole(.staticText)

        getKeyButton.isBordered = false
        getKeyButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        getKeyButton.contentTintColor = .linkColor
        getKeyButton.target = self
        getKeyButton.action = #selector(openKeyPage(_:))

        removeKeyButton.controlSize = .small
        removeKeyButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        removeKeyButton.target = self
        removeKeyButton.action = #selector(removeKey(_:))
        let keyActions = NSStackView(views: [getKeyButton, removeKeyButton])
        keyActions.spacing = 12

        advancedDisclosure.setButtonType(.pushOnPushOff)
        advancedDisclosure.bezelStyle = .disclosure
        advancedDisclosure.title = ""
        advancedDisclosure.target = self
        advancedDisclosure.action = #selector(toggleAdvanced(_:))
        advancedDisclosure.setAccessibilityLabel("Advanced")
        let advancedLabel = NSTextField(labelWithString: "Advanced")
        advancedLabel.textColor = .secondaryLabelColor
        let advancedClick = NSClickGestureRecognizer(target: self, action: #selector(toggleAdvancedFromLabel(_:)))
        advancedLabel.addGestureRecognizer(advancedClick)
        let advancedRow = NSStackView(views: [advancedDisclosure, advancedLabel])
        advancedRow.spacing = 2

        for field in [endpointField, modelField] {
            field.delegate = self
            field.lineBreakMode = .byTruncatingMiddle
            field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        }
        endpointField.setAccessibilityLabel("Endpoint")
        modelField.setAccessibilityLabel("Model")

        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.addRow(with: [label("Provider:"), providerPopup])
        grid.addRow(with: [label("API Key:"), keyField])
        grid.addRow(with: [NSGridCell.emptyContentView, statusRow])
        keyActionsRow = grid.addRow(with: [NSGridCell.emptyContentView, keyActions])
        self.advancedRow = grid.addRow(with: [NSGridCell.emptyContentView, advancedRow])
        self.advancedRow?.topPadding = 6
        endpointRow = grid.addRow(with: [label("Endpoint:"), endpointField])
        modelRow = grid.addRow(with: [label("Model:"), modelField])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.row(at: 2).rowAlignment = .none
        grid.row(at: 2).topPadding = -2
        grid.row(at: 3).topPadding = -4
        grid.row(at: 4).rowAlignment = .none

        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.alignment = .right
        return field
    }

    // MARK: - State

    private func showSavedState(checkSavedKey: Bool) {
        checkTask?.cancel()
        let provider = provider
        keyField.stringValue = ""
        keyFieldLength = 0
        endpointField.stringValue = providerSettings.endpointString(provider: provider) ?? ""
        endpointField.placeholderString = provider == .systemOne ? "https://host/v1/decisions" : provider.defaultEndpointURL.absoluteString
        modelField.stringValue = providerSettings.modelOverride(provider: provider) ?? ""
        modelField.placeholderString = provider.defaultModelOverride(rubricModel: rubricModel) ?? rubricModel
        getKeyButton.title = provider.keyPageURL == nil ? "" : "Get a key from \(provider.title)"
        getKeyButton.image = provider.keyPageURL == nil ? nil : NSImage(systemSymbolName: "arrow.up.forward", accessibilityDescription: nil)
        getKeyButton.imagePosition = .imageTrailing
        getKeyButton.isHidden = provider.keyPageURL == nil
        defer { updateAdvancedRows() }

        if let environmentName = provider.environmentKeys.first(where: { DecisionsAPIKeyStore.hasEnvironmentKey(named: $0) }) {
            keyField.placeholderString = "Set by \(environmentName)"
            keyField.isEnabled = false
            removeKeyButton.isHidden = true
            if checkSavedKey, let key = DecisionsAPIKeyStore.resolveKey(provider: provider).key {
                check(key, provider: provider, saveWhenAccepted: false, intro: nil)
            } else {
                setStatus(.info, "Using \(environmentName) from the environment.")
                readiness = .ready
            }
            return
        }

        keyField.isEnabled = true
        if let savedKey = DecisionsAPIKeyStore.keychainKey(provider: provider) {
            let masked = PastedAPIKey(savedKey)?.masked ?? "••••"
            keyField.placeholderString = "Saved in Keychain  \(masked)"
            removeKeyButton.isHidden = false
            if checkSavedKey {
                check(savedKey, provider: provider, saveWhenAccepted: false, intro: nil)
            } else {
                setStatus(.success, "Saved in Keychain.")
                readiness = .ready
            }
        } else {
            keyField.placeholderString = provider.keyPlaceholder
            removeKeyButton.isHidden = true
            if provider == .systemOne, isLocalEndpoint {
                setStatus(.info, "A local endpoint can run without a key.")
                readiness = .ready
            } else {
                setStatus(.none, "Rollpick keeps your key in the Keychain.")
                readiness = .notConfigured
            }
        }
    }

    private var isLocalEndpoint: Bool {
        guard let url = try? providerSettings.endpointURL(provider: provider) else {
            return false
        }
        return provider.allowsEmptyKey(endpointURL: url)
    }

    private func updateAdvancedRows() {
        // A custom endpoint has no defaults, so its URL and model are never tucked away.
        let isCustom = provider == .systemOne
        let expanded = advancedDisclosure.state == .on || isCustom
        advancedRow?.isHidden = isCustom
        endpointRow?.isHidden = !expanded
        modelRow?.isHidden = !expanded
        endpointRow?.topPadding = isCustom ? 10 : 0
        keyActionsRow?.isHidden = getKeyButton.isHidden && removeKeyButton.isHidden
        onChange?()
    }

    // MARK: - Key entry

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === keyField else {
            return
        }
        // A paste lands as one change of many characters; typing is checked when editing ends.
        let text = keyField.stringValue
        defer { keyFieldLength = text.count }
        guard text.count - keyFieldLength > 8, let pasted = PastedAPIKey(text) else {
            return
        }
        acceptKey(pasted)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        switch notification.object as? NSTextField {
        case keyField:
            let text = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                return
            }
            guard let pasted = PastedAPIKey(text) else {
                setStatus(.failure, "That doesn’t look like an API key. Paste the key itself, without spaces.")
                readiness = .rejected
                return
            }
            acceptKey(pasted)
        case endpointField, modelField:
            saveEndpointAndModel()
        default:
            break
        }
    }

    private func acceptKey(_ pasted: PastedAPIKey) {
        var intro: String?
        if provider != .systemOne, let detected = DecisionsProvider(keyFormat: pasted.format), detected != provider {
            providerPopup.selectItem(at: DecisionsProvider.allCases.firstIndex(of: detected) ?? 0)
            providerSettings.provider = detected
            showSavedState(checkSavedKey: false)
            intro = "Recognized a \(detected.title) key."
        }
        keyField.stringValue = pasted.key
        keyFieldLength = pasted.key.count
        if provider == .systemOne {
            save(pasted.key, provider: provider, status: (.success, "Saved in Keychain. Rollpick uses it with your endpoint."))
            return
        }
        check(pasted.key, provider: provider, saveWhenAccepted: true, intro: intro)
    }

    private func check(_ key: String, provider: DecisionsProvider, saveWhenAccepted: Bool, intro: String?) {
        checkTask?.cancel()
        readiness = .checking
        setStatus(.checking, [intro, "Checking with \(provider.title)…"].compactMap { $0 }.joined(separator: " "))
        checkTask = Task { @MainActor [weak self] in
            let status: ProviderConnectionStatus = switch provider {
            case .google: await ProviderConnectionCheck.googleAIStudio(key: key)
            case .openRouter: await ProviderConnectionCheck.openRouter(key: key)
            case .systemOne: .connected(detail: nil)
            }
            guard let self, !Task.isCancelled, self.provider == provider else {
                return
            }
            self.show(status, key: key, provider: provider, saveWhenAccepted: saveWhenAccepted)
        }
    }

    private func show(_ status: ProviderConnectionStatus, key: String, provider: DecisionsProvider, saveWhenAccepted: Bool) {
        let source = DecisionsAPIKeyStore.hasEnvironmentKey(provider: provider) ? "Using the environment key." : "Saved in Keychain."
        switch status {
        case let .connected(detail):
            let message = ["Connected", detail].compactMap { $0 }.joined(separator: " · ") + ". " + source
            if saveWhenAccepted {
                save(key, provider: provider, status: (.success, message))
            } else {
                setStatus(.success, message)
                readiness = .ready
            }
        case let .invalidKey(message):
            // Provider wording ("User not found.") rarely says what to do; keep it as a tooltip.
            setStatus(.failure, "\(provider.title) didn’t accept this key. Check that you copied all of it, or create a new one.")
            statusLabel.toolTip = message
            readiness = .rejected
        case .unreachable, .unexpected:
            if saveWhenAccepted {
                save(key, provider: provider, status: (.warning, "Couldn’t reach \(provider.title) to check the key. It’s saved, and AI Cull will use it."))
            } else {
                setStatus(.warning, "Couldn’t reach \(provider.title) to check the key. \(source)")
                readiness = .ready
            }
        }
    }

    private func save(_ key: String, provider: DecisionsProvider, status: (StatusKind, String)) {
        do {
            try DecisionsAPIKeyStore.saveToKeychain(key, provider: provider)
            providerSettings.provider = provider
            keyField.stringValue = ""
            keyFieldLength = 0
            keyField.placeholderString = "Saved in Keychain  \(PastedAPIKey(key)?.masked ?? "••••")"
            removeKeyButton.isHidden = false
            updateAdvancedRows()
            setStatus(status.0, status.1)
            readiness = .ready
        } catch {
            setStatus(.failure, "The key couldn’t be saved to Keychain.")
            readiness = .rejected
        }
    }

    private func saveEndpointAndModel() {
        let endpoint = endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !endpoint.isEmpty {
            guard let url = URL(string: endpoint), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else {
                setStatus(.failure, "The endpoint must be a full http or https URL.")
                readiness = .rejected
                return
            }
        }
        let hadKeylessLocalEndpoint = isLocalEndpoint
        providerSettings.setEndpointString(endpoint, provider: provider)
        providerSettings.setModelOverride(modelField.stringValue, provider: provider)
        if readiness == .rejected || hadKeylessLocalEndpoint != isLocalEndpoint {
            showSavedState(checkSavedKey: false)
        }
    }

    // MARK: - Actions

    @objc private func providerChanged(_ sender: Any?) {
        providerSettings.provider = provider
        showSavedState(checkSavedKey: true)
    }

    @objc private func removeKey(_ sender: Any?) {
        try? DecisionsAPIKeyStore.deleteKeychainKey(provider: provider)
        showSavedState(checkSavedKey: false)
        window?.makeFirstResponder(keyField)
    }

    @objc private func openKeyPage(_ sender: Any?) {
        if let url = provider.keyPageURL {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleAdvanced(_ sender: Any?) {
        updateAdvancedRows()
    }

    @objc private func toggleAdvancedFromLabel(_ sender: Any?) {
        advancedDisclosure.state = advancedDisclosure.state == .on ? .off : .on
        updateAdvancedRows()
    }

    // MARK: - Status line

    private enum StatusKind {
        case none, checking, info, success, warning, failure
    }

    private func setStatus(_ kind: StatusKind, _ message: String) {
        let symbol: (String, NSColor)? = switch kind {
        case .none, .checking: nil
        case .info: ("info.circle.fill", .secondaryLabelColor)
        case .success: ("checkmark.circle.fill", .systemGreen)
        case .warning: ("exclamationmark.triangle.fill", .systemOrange)
        case .failure: ("xmark.circle.fill", .systemRed)
        }
        if let symbol {
            statusIcon.image = NSImage(systemSymbolName: symbol.0, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize, weight: .regular))
            statusIcon.contentTintColor = symbol.1
        }
        statusIcon.isHidden = symbol == nil
        statusSpinner.isHidden = kind != .checking
        if kind == .checking {
            statusSpinner.startAnimation(nil)
        } else {
            statusSpinner.stopAnimation(nil)
        }
        statusLabel.stringValue = message
        statusLabel.toolTip = nil
        statusLabel.textColor = kind == .failure ? .systemRed : .secondaryLabelColor
        onChange?()
        if kind == .success || kind == .failure || kind == .warning {
            NSAccessibility.post(
                element: statusLabel,
                notification: .announcementRequested,
                userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
            )
        }
    }
}

extension DecisionsProvider {
    init?(keyFormat: APIKeyFormat) {
        switch keyFormat {
        case .googleAIStudio: self = .google
        case .openRouter: self = .openRouter
        case .unknown: return nil
        }
    }

    var keyPageURL: URL? {
        switch self {
        case .google: URL(string: "https://aistudio.google.com/apikey")
        case .openRouter: URL(string: "https://openrouter.ai/settings/keys")
        case .systemOne: nil
        }
    }

    var keyPlaceholder: String {
        switch self {
        case .google: "Paste a key that starts with AIza"
        case .openRouter: "Paste a key that starts with sk-or-"
        case .systemOne: "Paste the key for your endpoint"
        }
    }
}
