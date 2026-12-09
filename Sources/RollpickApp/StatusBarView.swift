import AppKit

@MainActor
final class StatusBarView: NSView {
    private let separator = NSBox()
    private let leftLabel = NSTextField(labelWithString: "No folder open")
    private let noticeLabel = NSTextField(labelWithString: "")
    private let rightLabel = NSTextField(labelWithString: "")
    private var noticeTask: Task<Void, Never>?
    private var hint = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor

        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        configureLabel(leftLabel, alignment: .left)
        configureLabel(noticeLabel, alignment: .center)
        configureLabel(rightLabel, alignment: .right)
        noticeLabel.textColor = .secondaryLabelColor
        rightLabel.textColor = .secondaryLabelColor

        let leadingSpacer = NSView()
        let trailingSpacer = NSView()
        leadingSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        trailingSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        leadingSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trailingSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [leftLabel, leadingSpacer, noticeLabel, trailingSpacer, rightLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        leftLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        noticeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rightLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        leadingSpacer.widthAnchor.constraint(equalTo: trailingSpacer.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setSummary(_ text: String) {
        leftLabel.stringValue = text
    }

    func setStatus(_ text: String) {
        rightLabel.stringValue = text
    }

    /// The hint names the most useful next step and shows whenever no notice is on screen.
    func setHint(_ text: String) {
        hint = text
        if noticeTask == nil {
            showHint()
        }
    }

    func showNotice(_ message: String) {
        noticeTask?.cancel()
        noticeLabel.stringValue = message
        noticeLabel.textColor = .labelColor
        noticeLabel.toolTip = message
        NSAccessibility.post(
            element: noticeLabel,
            notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
        )
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self else {
                return
            }
            self.noticeTask = nil
            self.showHint()
        }
    }

    private func showHint() {
        noticeLabel.stringValue = hint
        noticeLabel.textColor = .secondaryLabelColor
        noticeLabel.toolTip = nil
    }

    private func configureLabel(_ label: NSTextField, alignment: NSTextAlignment) {
        label.font = .systemFont(ofSize: 11)
        label.alignment = alignment
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
    }
}
