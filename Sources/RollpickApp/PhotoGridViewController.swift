import AppKit
import QuartzCore
import RollpickCore

@MainActor
final class DropContainerView: NSView {
    var folderDropHandler: (@MainActor (URL) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        droppedFolderURL(from: sender) == nil ? [] : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let url = droppedFolderURL(from: sender) else {
            return false
        }
        folderDropHandler?(url)
        return true
    }

    private func droppedFolderURL(from info: any NSDraggingInfo) -> URL? {
        guard let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) else {
            return nil
        }
        for case let url as URL in objects {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == true else {
                continue
            }
            return url
        }
        return nil
    }
}

@MainActor
final class DashedBorderView: NSView {
    private let dashedLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        dashedLayer.fillColor = NSColor.clear.cgColor
        dashedLayer.strokeColor = NSColor.tertiaryLabelColor.cgColor
        dashedLayer.lineWidth = 1.4
        dashedLayer.lineDashPattern = [7, 5]
        layer?.addSublayer(dashedLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        dashedLayer.frame = bounds
        dashedLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: 1, dy: 1),
            cornerWidth: 14,
            cornerHeight: 14,
            transform: nil
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        dashedLayer.strokeColor = NSColor.tertiaryLabelColor.cgColor
    }
}

@MainActor
final class RollpickCollectionView: NSCollectionView {
    var keyboardHandler: (@MainActor (NSEvent) -> Bool)?

    override var acceptsFirstResponder: Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        if keyboardHandler?(event) != true {
            super.keyDown(with: event)
        }
    }
}

@MainActor
final class PhotoGridViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    private let store: CullSessionStore
    private let quickLookPreviewer = QuickLookPreviewer()
    private let scrollView = NSScrollView()
    private let collectionView = RollpickCollectionView(frame: .zero)
    private let layout = NSCollectionViewFlowLayout()
    private let emptyStateView = DashedBorderView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private var rows: [PhotoGridRow] = []
    private var columnCount = 3

    var onOpenFolder: (@MainActor (URL) -> Void)?
    var onOpenFolderRequested: (@MainActor () -> Void)?
    var onKeyboardShortcutsRequested: (@MainActor () -> Void)?
    var onSelectionChanged: (@MainActor (PhotoGridRow?) -> Void)?

    init(store: CullSessionStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let containerView = DropContainerView(frame: NSRect(x: 0, y: 0, width: 760, height: 620))
        containerView.folderDropHandler = { [weak self] url in
            self?.onOpenFolder?(url)
        }
        view = containerView

        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 10
        layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsEmptySelection = true
        collectionView.allowsMultipleSelection = false
        collectionView.backgroundColors = [.controlBackgroundColor]
        collectionView.register(PhotoGridItem.self, forItemWithIdentifier: PhotoGridItem.reuseIdentifier)
        collectionView.keyboardHandler = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        configureEmptyState()

        emptyLabel.font = .systemFont(ofSize: 15, weight: .medium)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        refresh()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layout.invalidateLayout()
    }

    var selectedRow: PhotoGridRow? {
        guard let index = collectionView.selectionIndexPaths.first?.item, rows.indices.contains(index) else {
            return nil
        }
        return rows[index]
    }

    func refresh() {
        let selectedStem = selectedRow?.asset.captureStem
        rows = store.rows
        updateEmptyState()
        collectionView.reloadData()

        if let selectedStem, let index = rows.firstIndex(where: { $0.asset.captureStem == selectedStem }) {
            selectRow(at: index, scroll: false)
        } else if !rows.isEmpty {
            selectRow(at: 0, scroll: false)
        } else {
            collectionView.deselectItems(at: collectionView.selectionIndexPaths)
            notifySelectionChanged()
        }
        updateQuickLookItems()
    }

    func selectFilter(index: Int) {
        guard let filter = CullSessionStore.Filter(rawValue: index) else {
            return
        }
        store.filter = filter
    }

    func setPick() {
        mutateSelection { store.setVerdict(.pick, for: $0.asset.captureStem) }
    }

    func setReject() {
        mutateSelection { store.setVerdict(.reject, for: $0.asset.captureStem) }
    }

    func setReview() {
        mutateSelection { store.setVerdict(.review, for: $0.asset.captureStem) }
    }

    func setStarRating(_ rating: Int) {
        mutateSelection { store.setStarRating(rating, for: $0.asset.captureStem) }
    }

    func revealInFinder() {
        guard let row = selectedRow else {
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([row.asset.primaryFileURL])
    }

    func toggleQuickLook() {
        guard let selectedIndex = collectionView.selectionIndexPaths.first?.item else {
            return
        }
        quickLookPreviewer.toggle(items: rows.map(\.asset.primaryFileURL), selectedIndex: selectedIndex)
    }

    func updateQuickLookItems() {
        quickLookPreviewer.update(
            items: rows.map(\.asset.primaryFileURL),
            selectedIndex: collectionView.selectionIndexPaths.first?.item ?? 0
        )
    }

    private func configureEmptyState() {
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyStateView)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.addSubview(stack)

        let symbolView = NSImageView()
        let symbol = NSImage(systemSymbolName: "photo.stack", accessibilityDescription: "Photo stack")
        let configuration = NSImage.SymbolConfiguration(pointSize: 42, weight: .regular)
        symbolView.image = symbol?.withSymbolConfiguration(configuration)
        symbolView.contentTintColor = .tertiaryLabelColor
        symbolView.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(symbolView)

        let title = NSTextField(labelWithString: "Drop a Photo Folder to Start Culling")
        title.font = .systemFont(ofSize: 19, weight: .semibold)
        title.alignment = .center
        stack.addArrangedSubview(title)

        let subtitle = NSTextField(wrappingLabelWithString: "Supports RAW, JPEG, HEIF — non-destructive XMP, Finder Tags & Photos")
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center
        subtitle.preferredMaxLayoutWidth = 340
        stack.addArrangedSubview(subtitle)

        let openButton = NSButton(title: "Open Folder…", target: self, action: #selector(openFolderButtonClicked(_:)))
        openButton.bezelStyle = .rounded
        openButton.controlSize = .large
        stack.setCustomSpacing(8, after: subtitle)
        stack.addArrangedSubview(openButton)

        NSLayoutConstraint.activate([
            emptyStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyStateView.widthAnchor.constraint(equalToConstant: 430),
            emptyStateView.heightAnchor.constraint(equalToConstant: 250),

            stack.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyStateView.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: emptyStateView.trailingAnchor, constant: -28),
        ])
    }

    private func updateEmptyState() {
        let hasFolder = store.rootURL != nil
        emptyStateView.isHidden = hasFolder || !rows.isEmpty
        emptyLabel.isHidden = !hasFolder || !rows.isEmpty
        if hasFolder {
            emptyLabel.stringValue = store.assets.isEmpty
                ? "No supported photos found in this folder."
                : "No photos match the current filter."
        }
    }

    private func mutateSelection(_ mutation: (PhotoGridRow) -> Void) {
        guard let row = selectedRow else {
            return
        }
        mutation(row)
    }

    private func selectRow(at index: Int, scroll: Bool) {
        guard rows.indices.contains(index) else {
            return
        }
        let indexPath = IndexPath(item: index, section: 0)
        collectionView.selectItems(at: [indexPath], scrollPosition: scroll ? .nearestHorizontalEdge : [])
        notifySelectionChanged()
    }

    private func moveSelection(by delta: Int) {
        guard !rows.isEmpty else {
            return
        }
        let current = collectionView.selectionIndexPaths.first?.item ?? 0
        let target = max(0, min(rows.count - 1, current + delta))
        selectRow(at: target, scroll: true)
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let commandOrControl = event.modifierFlags.intersection([.command, .option, .control])
        if commandOrControl.isEmpty, event.characters == "?" {
            onKeyboardShortcutsRequested?()
            return true
        }
        if event.modifierFlags.contains(.command), event.keyCode == 36 {
            revealInFinder()
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            switch event.keyCode {
            case 123:
                moveSelection(by: -1)
                return true
            case 124:
                moveSelection(by: 1)
                return true
            case 125:
                moveSelection(by: columnCount)
                return true
            case 126:
                moveSelection(by: -columnCount)
                return true
            case 49:
                toggleQuickLook()
                return true
            default:
                break
            }
            guard let character = event.charactersIgnoringModifiers?.lowercased().first else {
                return false
            }
            switch character {
            case "p":
                setPick()
                return true
            case "x":
                setReject()
                return true
            case "u":
                setReview()
                return true
            case "0":
                setStarRating(0)
                return true
            case "1", "2", "3", "4", "5":
                if let rating = Int(String(character)) {
                    setStarRating(rating)
                }
                return true
            default:
                return false
            }
        }
        return false
    }

    private func notifySelectionChanged() {
        onSelectionChanged?(selectedRow)
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        rows.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: PhotoGridItem.reuseIdentifier, for: indexPath)
        guard let photoItem = item as? PhotoGridItem, rows.indices.contains(indexPath.item) else {
            return item
        }
        photoItem.configure(row: rows[indexPath.item])
        return photoItem
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        notifySelectionChanged()
        updateQuickLookItems()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        notifySelectionChanged()
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        layout collectionViewLayout: NSCollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> NSSize {
        let width = max(320, collectionView.bounds.width)
        let horizontalInsets = layout.sectionInset.left + layout.sectionInset.right
        let spacing = layout.minimumInteritemSpacing
        let desiredColumns = max(2, Int((width - horizontalInsets + spacing) / 230))
        columnCount = desiredColumns
        let itemWidth = floor((width - horizontalInsets - spacing * CGFloat(desiredColumns - 1)) / CGFloat(desiredColumns))
        return NSSize(width: max(150, itemWidth), height: max(178, itemWidth * 0.78 + 34))
    }

    @objc private func openFolderButtonClicked(_ sender: Any?) {
        onOpenFolderRequested?()
    }
}
