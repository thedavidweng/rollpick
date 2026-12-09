import AppKit
import QuartzCore
import RollpickCore

@MainActor
final class DropContainerView: NSView {
    var folderDropHandler: (@MainActor (URL) -> Void)?
    var onDropTargetChanged: (@MainActor (Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepts = droppedFolderURL(from: sender) != nil
        onDropTargetChanged?(accepts)
        return accepts ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        droppedFolderURL(from: sender) == nil ? [] : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDropTargetChanged?(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onDropTargetChanged?(false)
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

    var isHighlighted = false {
        didSet { updateColors() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        dashedLayer.lineWidth = 1.4
        dashedLayer.lineDashPattern = [7, 5]
        layer?.addSublayer(dashedLayer)
        updateColors()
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
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dashedLayer.strokeColor = (isHighlighted ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).cgColor
            dashedLayer.fillColor = isHighlighted
                ? NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
                : NSColor.clear.cgColor
            dashedLayer.lineWidth = isHighlighted ? 2.4 : 1.4
        }
    }
}

/// Centered title, explanation, and optional action used for loading and empty grid states.
@MainActor
final class GridMessageView: NSStackView {
    private let symbolView = NSImageView()
    private let spinner = NSProgressIndicator()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private var action: (@MainActor () -> Void)?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .centerX
        spacing = 8

        symbolView.contentTintColor = .tertiaryLabelColor
        spinner.style = .spinning
        spinner.controlSize = .regular
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.alignment = .center
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.preferredMaxLayoutWidth = 360
        actionButton.bezelStyle = .rounded
        actionButton.target = self
        actionButton.action = #selector(actionButtonClicked(_:))

        addArrangedSubview(symbolView)
        addArrangedSubview(spinner)
        addArrangedSubview(titleLabel)
        addArrangedSubview(detailLabel)
        addArrangedSubview(actionButton)
        setCustomSpacing(12, after: detailLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(
        symbol: String?,
        loading: Bool = false,
        title: String,
        detail: String,
        actionTitle: String? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        isHidden = false
        if let symbol {
            symbolView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 30, weight: .regular))
        }
        symbolView.isHidden = symbol == nil
        spinner.isHidden = !loading
        if loading {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        detailLabel.isHidden = detail.isEmpty
        actionButton.title = actionTitle ?? ""
        actionButton.isHidden = actionTitle == nil
        self.action = action
    }

    func hide() {
        isHidden = true
        spinner.stopAnimation(nil)
    }

    @objc private func actionButtonClicked(_ sender: Any?) {
        action?()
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

enum GridPreferences {
    private static let autoAdvanceKey = "RollpickAutoAdvance"

    static var autoAdvance: Bool {
        get { UserDefaults.standard.object(forKey: autoAdvanceKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoAdvanceKey) }
    }
}

@MainActor
final class PhotoGridViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    private let store: CullSessionStore
    private let quickLookPreviewer = QuickLookPreviewer()
    private let scrollView = NSScrollView()
    private let collectionView = RollpickCollectionView(frame: .zero)
    private let layout = NSCollectionViewFlowLayout()
    private let dropZoneView = DashedBorderView()
    private let messageView = GridMessageView()
    private var rows: [PhotoGridRow] = []
    private var columnCount = 3
    private var loadingFolderName: String?

    var onOpenFolder: (@MainActor (URL) -> Void)?
    var onOpenFolderRequested: (@MainActor () -> Void)?
    var onKeyboardShortcutsRequested: (@MainActor () -> Void)?
    var onSelectionChanged: (@MainActor (PhotoGridRow?) -> Void)?
    var onNotice: (@MainActor (String) -> Void)?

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
        containerView.onDropTargetChanged = { [weak self] targeted in
            self?.setDropTargeted(targeted)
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
        collectionView.setAccessibilityLabel("Photos")
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        configureDropZone()

        messageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(messageView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            messageView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            messageView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            messageView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            messageView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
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
        guard let index = selectedIndex else {
            return nil
        }
        return rows[index]
    }

    var hasSelection: Bool {
        selectedIndex != nil
    }

    var selectedRowIsInBurst: Bool {
        guard let selectedRow else {
            return false
        }
        return store.count(forBurstOf: selectedRow) > 1
    }

    private var selectedIndex: Int? {
        guard let index = collectionView.selectionIndexPaths.first?.item, rows.indices.contains(index) else {
            return nil
        }
        return index
    }

    func focusGrid() {
        view.window?.makeFirstResponder(collectionView)
    }

    func setLoading(folderName: String?) {
        loadingFolderName = folderName
        updateEmptyState()
    }

    func refresh() {
        let previousRows = rows
        let previousIndex = selectedIndex
        let selectedStem = previousIndex.map { previousRows[$0].asset.captureStem }
        rows = store.rows
        updateEmptyState()

        if !previousRows.isEmpty, previousRows.map(\.asset.captureStem) == rows.map(\.asset.captureStem) {
            // Same photos in the same order: update visible cells in place so scroll position and selection stay put.
            for indexPath in collectionView.indexPathsForVisibleItems()
            where rows.indices.contains(indexPath.item) && rows[indexPath.item] != previousRows[indexPath.item] {
                (collectionView.item(at: indexPath) as? PhotoGridItem)?.configure(row: rows[indexPath.item])
            }
            notifySelectionChanged()
            updateQuickLookItems()
            return
        }

        collectionView.reloadData()
        if let selectedStem, let index = rows.firstIndex(where: { $0.asset.captureStem == selectedStem }) {
            selectRow(at: index, scroll: false)
        } else if !rows.isEmpty {
            // The selected photo left this filter: keep the eye on the same spot, which now holds the next photo.
            selectRow(at: min(previousIndex ?? 0, rows.count - 1), scroll: previousIndex != nil)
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

    func markSelection(_ verdict: CullVerdict) {
        triageSelection { store.setVerdict(verdict, for: $0) }
    }

    func rateSelection(_ rating: Int) {
        triageSelection { store.setStarRating(rating, for: $0) }
    }

    func keepBestOfBurstForSelection() {
        guard let row = selectedRow else {
            return
        }
        switch store.keepBestOfBurst(row.asset.captureStem) {
        case .notInBurst:
            onNotice?("\(row.asset.captureStem) is not part of a burst.")
        case let .kept(rejectedCount):
            onNotice?("Picked \(row.asset.captureStem) and rejected \(rejectedCount) other burst \(rejectedCount == 1 ? "frame" : "frames") · ⌘Z to undo")
        }
    }

    func revealInFinder() {
        guard let row = selectedRow else {
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([row.asset.primaryFileURL])
    }

    func toggleQuickLook() {
        guard let selectedIndex else {
            return
        }
        quickLookPreviewer.toggle(items: rows.map(\.asset.primaryFileURL), selectedIndex: selectedIndex)
    }

    func updateQuickLookItems() {
        quickLookPreviewer.update(
            items: rows.map(\.asset.primaryFileURL),
            selectedIndex: selectedIndex ?? 0
        )
    }

    private func configureDropZone() {
        dropZoneView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dropZoneView)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        dropZoneView.addSubview(stack)

        let symbolView = NSImageView()
        let symbol = NSImage(systemSymbolName: "photo.stack", accessibilityDescription: nil)
        symbolView.image = symbol?.withSymbolConfiguration(.init(pointSize: 42, weight: .regular))
        symbolView.contentTintColor = .tertiaryLabelColor
        stack.addArrangedSubview(symbolView)

        let title = NSTextField(labelWithString: "Drop a Photo Folder Here")
        title.font = .systemFont(ofSize: 19, weight: .semibold)
        title.alignment = .center
        stack.addArrangedSubview(title)

        let subtitle = NSTextField(
            wrappingLabelWithString: "RAW, JPEG, and HEIF files stay where they are. Rollpick only writes ratings and tags when you choose Apply."
        )
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center
        subtitle.preferredMaxLayoutWidth = 340
        stack.addArrangedSubview(subtitle)

        let openButton = NSButton(title: "Open Folder…", target: self, action: #selector(openFolderButtonClicked(_:)))
        openButton.bezelStyle = .rounded
        openButton.controlSize = .large
        openButton.keyEquivalent = "\r"
        openButton.toolTip = "Open Folder… (⌘O)"
        stack.setCustomSpacing(14, after: subtitle)
        stack.addArrangedSubview(openButton)

        NSLayoutConstraint.activate([
            dropZoneView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            dropZoneView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            dropZoneView.widthAnchor.constraint(equalToConstant: 430),
            dropZoneView.heightAnchor.constraint(equalToConstant: 260),

            stack.centerXAnchor.constraint(equalTo: dropZoneView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: dropZoneView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: dropZoneView.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: dropZoneView.trailingAnchor, constant: -28),
        ])
    }

    private func setDropTargeted(_ targeted: Bool) {
        dropZoneView.isHighlighted = targeted
        if store.rootURL != nil, loadingFolderName == nil {
            view.layer?.borderWidth = targeted ? 3 : 0
            view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
    }

    private func updateEmptyState() {
        view.wantsLayer = true
        let hasFolder = store.rootURL != nil
        dropZoneView.isHidden = hasFolder || loadingFolderName != nil
        scrollView.isHidden = loadingFolderName != nil

        if let loadingFolderName {
            messageView.show(symbol: nil, loading: true, title: "Reading “\(loadingFolderName)”…", detail: "Finding photos and any saved culling report.")
            return
        }
        guard hasFolder, rows.isEmpty else {
            messageView.hide()
            return
        }
        if store.assets.isEmpty {
            messageView.show(
                symbol: "photo.badge.exclamationmark",
                title: "No Photos in This Folder",
                detail: "Rollpick looks for RAW, JPEG, and HEIF files, including subfolders.",
                actionTitle: "Open Another Folder…"
            ) { [weak self] in
                self?.onOpenFolderRequested?()
            }
            return
        }
        let (symbol, title, detail) = emptyFilterCopy(store.filter)
        messageView.show(symbol: symbol, title: title, detail: detail, actionTitle: "Show All Photos") { [weak self] in
            self?.store.filter = .all
            self?.focusGrid()
        }
    }

    private func emptyFilterCopy(_ filter: CullSessionStore.Filter) -> (String, String, String) {
        let notCulled = "Run AI Cull (⌘R), or select a photo and press P, U, or X."
        switch filter {
        case .all:
            return ("photo.on.rectangle", "No Photos", "")
        case .picks:
            return ("checkmark.circle", "No Picks Yet", store.evaluatedCount == 0 ? notCulled : "Press P on a photo to pick it.")
        case .review:
            return ("questionmark.circle", "Nothing Left to Review", store.evaluatedCount == 0 ? notCulled : "Every culled photo is a pick or a reject.")
        case .rejects:
            return ("xmark.circle", "No Rejects", store.evaluatedCount == 0 ? notCulled : "Press X on a photo to reject it.")
        case .bursts:
            return (
                "square.stack.3d.down.right",
                "No Bursts Found",
                store.hasAIReport
                    ? "No visually similar runs of frames were found in this folder."
                    : "AI Cull groups visually similar frames into bursts. Run it with ⌘R."
            )
        }
    }

    /// Applies a triage change to the selected photo, then moves on when auto-advance is on.
    private func triageSelection(_ mutation: (String) -> Void) {
        guard let index = selectedIndex else {
            return
        }
        let stem = rows[index].asset.captureStem
        mutation(stem)
        guard GridPreferences.autoAdvance,
            rows.indices.contains(index), rows[index].asset.captureStem == stem,
            index + 1 < rows.count
        else {
            return
        }
        selectRow(at: index + 1, scroll: true)
    }

    private func selectRow(at index: Int, scroll: Bool) {
        guard rows.indices.contains(index) else {
            return
        }
        let indexPath = IndexPath(item: index, section: 0)
        collectionView.selectionIndexPaths = [indexPath]
        if scroll {
            collectionView.scrollToItems(at: [indexPath], scrollPosition: .nearestHorizontalEdge)
        }
        notifySelectionChanged()
        updateQuickLookItems()
    }

    private func moveSelection(by delta: Int) {
        guard !rows.isEmpty else {
            return
        }
        let current = selectedIndex ?? 0
        let target = max(0, min(rows.count - 1, current + delta))
        selectRow(at: target, scroll: true)
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        if modifiers.isEmpty, event.characters == "?" {
            onKeyboardShortcutsRequested?()
            return true
        }
        if event.modifierFlags.contains(.command), event.keyCode == 36 {
            revealInFinder()
            return true
        }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]).isEmpty else {
            return false
        }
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
        case 115:
            moveSelection(by: -rows.count)
            return true
        case 119:
            moveSelection(by: rows.count)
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
            markSelection(.pick)
        case "x":
            markSelection(.reject)
        case "u":
            markSelection(.review)
        case "b":
            keepBestOfBurstForSelection()
        case "0", "1", "2", "3", "4", "5":
            rateSelection(Int(String(character)) ?? 0)
        default:
            return false
        }
        return true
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
