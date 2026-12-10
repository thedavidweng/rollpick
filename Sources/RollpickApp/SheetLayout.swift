import AppKit

/// The layout macOS uses for alert-style sheets: app icon beside a bold title and short body,
/// content aligned with the text, and buttons at the trailing edge. A `form` spans the full width so its
/// labels can sit in the icon's column and its controls line up with the text.
@MainActor
enum SheetLayout {
    static let width: CGFloat = 520
    static let iconSize: CGFloat = 56
    static let iconSpacing: CGFloat = 14

    static func make(title: String, body: String, content: [NSView] = [], form: NSView? = nil, buttons: [NSButton]) -> NSView {
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: iconSize).isActive = true
        icon.heightAnchor.constraint(equalToConstant: iconSize).isActive = true

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let bodyLabel = NSTextField(wrappingLabelWithString: body)
        bodyLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        bodyLabel.preferredMaxLayoutWidth = width - 40 - iconSize - iconSpacing
        let text = NSStackView(views: [titleLabel, bodyLabel] + content)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        text.setCustomSpacing(16, after: bodyLabel)

        let header = NSStackView(views: [icon, text])
        header.alignment = .top
        header.spacing = iconSpacing

        for button in buttons {
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttonRow = NSStackView(views: [spacer] + buttons)
        buttonRow.spacing = 12

        let stack = NSStackView(views: [header] + [form].compactMap { $0 } + [buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 24
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            root.widthAnchor.constraint(equalToConstant: width),
        ])
        return root
    }
}
