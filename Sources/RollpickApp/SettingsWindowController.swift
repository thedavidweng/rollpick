import AppKit
import RollpickCore

/// The standard Settings window: toolbar tabs, the title follows the selected pane, changes apply at once.
@MainActor
final class SettingsWindowController: NSWindowController {
    private let tabs = NSTabViewController()

    init() {
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = [.crossfade, .allowUserInteraction]
        tabs.addTabViewItem(Self.tab("General", symbol: "gearshape", controller: GeneralSettingsViewController()))
        tabs.addTabViewItem(Self.tab("AI Provider", symbol: "sparkles", controller: ProviderSettingsViewController()))

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.setFrameAutosaveName("RollpickSettings")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(pane index: Int) {
        tabs.selectedTabViewItemIndex = index
        showWindow(nil)
    }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible != true {
            window?.center()
        }
        super.showWindow(sender)
    }

    private static func tab(_ label: String, symbol: String, controller: NSViewController) -> NSTabViewItem {
        // The tab view controller titles the window after the selected pane's controller.
        controller.title = label
        let item = NSTabViewItem(viewController: controller)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }
}

/// A settings pane: a centered form with the standard 20 pt margins. The window takes each pane's fitting size.
@MainActor
class SettingsPaneViewController: NSViewController {
    override func viewWillAppear() {
        super.viewWillAppear()
        preferredContentSize = view.fittingSize
    }

    func makePane(_ content: NSView, width: CGFloat) -> NSView {
        let pane = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(content)
        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalToConstant: width),
            content.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: pane.leadingAnchor, constant: 20),
            content.topAnchor.constraint(equalTo: pane.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -20),
        ])
        return pane
    }
}

@MainActor
final class GeneralSettingsViewController: SettingsPaneViewController {
    private let location = NSPopUpButton(frame: .zero, pullsDown: false)

    override func viewWillAppear() {
        // The CLI can change this setting while the app runs.
        location.selectItem(at: SessionReportStore(defaults: .standard).location == .photoFolder ? 0 : 1)
        super.viewWillAppear()
    }

    override func loadView() {
        let autoAdvance = NSButton(checkboxWithTitle: "Move to the next photo after marking", target: nil, action: nil)
        autoAdvance.bind(.value, to: NSUserDefaultsController.shared, withKeyPath: "values.\(GridPreferences.autoAdvanceKey)")

        let thumbnails = NSPopUpButton(frame: .zero, pullsDown: false)
        for (size, title) in zip(GridPreferences.thumbnailSizes, ["Extra Small", "Small", "Medium", "Large", "Extra Large"]) {
            thumbnails.addItem(withTitle: title)
            thumbnails.lastItem?.tag = Int(size)
        }
        thumbnails.bind(.selectedTag, to: NSUserDefaultsController.shared, withKeyPath: "values.\(GridPreferences.thumbnailSizeKey)")

        location.addItems(withTitles: ["In the Photo Folder", "In Rollpick's Library"])
        location.target = self
        location.action = #selector(changeSessionLocation(_:))

        let locationNote = note("""
            In the photo folder, results are saved as \(SessionReportStore.fileName) and travel with the photos. \
            In Rollpick's library, the photo folder is never written to. Results saved in either place are always found.
            """)
        locationNote.preferredMaxLayoutWidth = 300

        let grid = NSGridView(views: [
            [label("Marking:"), autoAdvance],
            [label("Thumbnails:"), thumbnails],
            [NSGridCell.emptyContentView, note("⌘+ and ⌘− also change the size.")],
            [label("Save results:"), location],
            [NSGridCell.emptyContentView, locationNote],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.row(at: 1).topPadding = 6
        grid.row(at: 3).topPadding = 6
        view = makePane(grid, width: 460)
    }

    @objc private func changeSessionLocation(_ sender: NSPopUpButton) {
        SessionReportStore.saveLocation(sender.indexOfSelectedItem == 0 ? .photoFolder : .library, defaults: .standard)
        NotificationCenter.default.post(name: .sessionLocationDidChange, object: nil)
    }

    private func note(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .secondaryLabelColor
        return field
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }
}

@MainActor
final class ProviderSettingsViewController: SettingsPaneViewController {
    private lazy var setupView = ProviderSetupView(rubricModel: RubricSettingsStore.loadActive().rubric.model)

    override func loadView() {
        let intro = NSTextField(
            wrappingLabelWithString: "AI Cull sends a small preview of each photo to this provider for scoring. Your originals stay on this Mac."
        )
        intro.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        intro.textColor = .secondaryLabelColor
        intro.preferredMaxLayoutWidth = 400

        let stack = NSStackView(views: [setupView, intro])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 18
        view = makePane(stack, width: 520)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupView.onChange = { [weak self] in
            guard let self, self.isViewLoaded else {
                return
            }
            self.preferredContentSize = self.view.fittingSize
        }
    }

    override func viewWillAppear() {
        setupView.reload()
        super.viewWillAppear()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        setupView.commitPendingEdits()
    }
}
