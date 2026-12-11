import AppKit

@MainActor
final class KeyboardShortcutsHUDController: NSViewController {
    private var panel: NSPanel?

    private let shortcuts: [(keys: String, action: String)] = [
        ("P / U / X", "Pick, Review, or Reject the selected photo"),
        ("1–5 · 0", "Set or clear the star rating"),
        ("B", "Keep this frame and reject the rest of its burst"),
        ("⌘Z · ⇧⌘Z", "Undo or redo any mark, rating, or threshold change"),
        ("← → ↑ ↓", "Move through the photo grid"),
        ("Home · End", "Jump to the first or last photo"),
        ("Space · Double-click", "View the photo large; ← → step, Esc returns"),
        ("⌘Y", "Quick Look the original file"),
        ("⌘⏎", "Reveal the selected photo in Finder"),
        ("⌘1–5", "Show All, Picks, Review, Rejects, or Bursts"),
        ("⌘O", "Open a photo folder"),
        ("⌘R", "Run or stop AI Cull"),
        ("⇧⌘A", "Preview and apply XMP, Finder tags, and Photos ratings"),
        ("⇧⌘R", "Use a custom rubric JSON"),
        ("⌘,", "Decisions API settings"),
        ("⌥⌘I", "Show or hide the inspector"),
        ("?", "Show this guide"),
    ]

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 500))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let title = NSTextField(labelWithString: "Keyboard Shortcuts")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        stack.addArrangedSubview(title)

        let subtitle = NSTextField(wrappingLabelWithString: "Marking a photo moves to the next one. Turn this off in the Photo menu.")
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        stack.addArrangedSubview(subtitle)
        stack.setCustomSpacing(14, after: subtitle)

        for shortcut in shortcuts {
            stack.addArrangedSubview(makeRow(keys: shortcut.keys, action: shortcut.action))
        }

        stack.setCustomSpacing(14, after: stack.arrangedSubviews.last ?? subtitle)
        let closeButton = NSButton(title: "Close", target: self, action: #selector(close(_:)))
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.bezelStyle = .rounded
        stack.addArrangedSubview(closeButton)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
        ])
    }

    func present(under window: NSWindow) {
        let panel = NSPanel(
            contentRect: view.frame,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Rollpick Shortcuts"
        panel.contentViewController = self
        self.panel = panel
        window.beginSheet(panel)
    }

    private func makeRow(keys: String, action: String) -> NSView {
        let keyLabel = NSTextField(labelWithString: keys)
        keyLabel.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        keyLabel.alignment = .right
        keyLabel.textColor = .controlAccentColor
        keyLabel.widthAnchor.constraint(equalToConstant: 118).isActive = true

        let actionLabel = NSTextField(labelWithString: action)
        actionLabel.font = .systemFont(ofSize: 12)
        actionLabel.lineBreakMode = .byWordWrapping
        actionLabel.maximumNumberOfLines = 0

        let row = NSStackView(views: [keyLabel, actionLabel])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 14
        return row
    }

    @objc private func close(_ sender: Any?) {
        guard let panel, let parent = panel.sheetParent else {
            return
        }
        parent.endSheet(panel)
        self.panel = nil
    }
}
