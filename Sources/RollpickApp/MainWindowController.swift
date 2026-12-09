import AppKit
import RollpickCore

@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate {
    private enum ToolbarItemID {
        static let open = NSToolbarItem.Identifier("rollpick.open")
        static let filter = NSToolbarItem.Identifier("rollpick.filter")
        static let scan = NSToolbarItem.Identifier("rollpick.scan")
        static let progress = NSToolbarItem.Identifier("rollpick.progress")
        static let apply = NSToolbarItem.Identifier("rollpick.apply")
        static let apiKey = NSToolbarItem.Identifier("rollpick.apiKey")
    }

    private let store: CullSessionStore
    private let gridController: PhotoGridViewController
    private let inspectorController: InspectorViewController
    private let splitViewController = NSSplitViewController()
    private let filterControl = NSSegmentedControl()
    private let scanProgressIndicator = NSProgressIndicator()
    private var answerCache: SQLiteAnswerCache?
    private var folderLoadTask: Task<Void, Never>?
    private var cullTask: Task<Void, Never>?
    private var activeApplySheet: ApplySheetController?
    private var activeAPIKeySheet: APIKeySheetController?
    private var folderLoadGeneration = 0
    private var cullGeneration = 0
    private var isLoadingFolder = false
    private var isRunningCull = false

    init() {
        let rubric = try! EmbeddedRubric.load()
        store = CullSessionStore(rubric: rubric)
        gridController = PhotoGridViewController(store: store)
        inspectorController = InspectorViewController(store: store)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_160, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Rollpick"
        window.minSize = NSSize(width: 900, height: 560)
        window.center()
        super.init(window: window)

        configureSplitView()
        configureToolbar()
        wireCallbacks()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureSplitView() {
        let gridItem = NSSplitViewItem(viewController: gridController)
        gridItem.minimumThickness = 520
        let inspectorItem = NSSplitViewItem(viewController: inspectorController)
        inspectorItem.minimumThickness = 320
        inspectorItem.maximumThickness = 420
        inspectorItem.canCollapse = true
        inspectorItem.holdingPriority = .defaultHigh
        splitViewController.addSplitViewItem(gridItem)
        splitViewController.addSplitViewItem(inspectorItem)
        window?.contentViewController = splitViewController
    }

    private func configureToolbar() {
        filterControl.segmentStyle = .automatic
        filterControl.segmentCount = CullSessionStore.Filter.allCases.count
        filterControl.trackingMode = .selectOne
        for (index, filter) in CullSessionStore.Filter.allCases.enumerated() {
            filterControl.setLabel(filter.title, forSegment: index)
            filterControl.setWidth(66, forSegment: index)
        }
        filterControl.selectedSegment = 0
        filterControl.target = self
        filterControl.action = #selector(filterControlChanged(_:))
        filterControl.sizeToFit()

        scanProgressIndicator.style = .bar
        scanProgressIndicator.controlSize = .small
        scanProgressIndicator.isIndeterminate = true
        scanProgressIndicator.isHidden = true
        scanProgressIndicator.widthAnchor.constraint(equalToConstant: 110).isActive = true

        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("rollpick.main"))
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar
    }

    private func wireCallbacks() {
        store.onChange = { [weak self] in
            self?.storeDidChange()
        }
        gridController.onOpenFolder = { [weak self] url in
            self?.openFolder(url)
        }
        gridController.onSelectionChanged = { [weak self] row in
            self?.inspectorController.select(row: row)
        }
        inspectorController.onThresholdsChanged = { [weak self] hardReject, pick, review in
            self?.store.updateThresholds(hardReject: hardReject, pick: pick, review: review)
        }
    }

    func chooseFolder() {
        guard let window else {
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a photo folder"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else {
                return
            }
            self?.openFolder(url)
        }
    }

    func openFolder(_ rootURL: URL) {
        folderLoadTask?.cancel()
        cullTask?.cancel()
        folderLoadGeneration += 1
        cullGeneration += 1
        let generation = folderLoadGeneration
        isLoadingFolder = true
        isRunningCull = false
        showProgress(indeterminate: true)
        window?.subtitle = "Scanning folder…"
        folderLoadTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            defer {
                self.finishFolderLoad(generation: generation)
            }
            do {
                let clusteredAssets = try await Task.detached(priority: .userInitiated) {
                    let assets = try DirectoryScanner().scan(rootURL: rootURL)
                    return try BurstClusterer(maxVisualDistance: nil).cluster(assets: assets).assets
                }.value
                guard !Task.isCancelled else {
                    return
                }
                self.store.loadFolder(rootURL: rootURL, assets: clusteredAssets)
                self.window?.title = "Rollpick — \(rootURL.lastPathComponent)"
                self.window?.subtitle = "\(clusteredAssets.count) photos"
            } catch {
                guard !Task.isCancelled else {
                    return
                }
                self.presentError(error, title: "Folder scan failed")
                self.window?.subtitle = ""
            }
        }
    }

    func runAICull() {
        guard !store.assets.isEmpty else {
            presentMessage("Open a photo folder before scanning.", title: "No folder open")
            return
        }
        let provider = APISettingsStore.provider
        let endpointURL: URL
        do {
            endpointURL = try APISettingsStore.endpointURL(provider: provider)
        } catch {
            presentError(error, title: "Invalid Decisions endpoint")
            presentAPIKeySheet()
            return
        }
        let apiKey = APIKeyStore.resolvedKey(provider: provider) ?? ""
        if apiKey.isEmpty, !APISettingsStore.allowsEmptyKey(provider: provider, endpointURL: endpointURL) {
            presentAPIKeySheet()
            return
        }
        do {
            let cache = try ensureAnswerCache()
            startDecisionsScan(provider: provider, endpointURL: endpointURL, apiKey: apiKey, cache: cache)
        } catch {
            presentError(error, title: "Answer cache could not be opened")
        }
    }

    private func startDecisionsScan(
        provider: AppDecisionsProvider,
        endpointURL: URL,
        apiKey: String,
        cache: SQLiteAnswerCache
    ) {
        cullTask?.cancel()
        cullGeneration += 1
        let generation = cullGeneration
        isRunningCull = true
        showProgress(indeterminate: false)
        scanProgressIndicator.doubleValue = 0
        scanProgressIndicator.maxValue = Double(max(1, store.assets.count))
        window?.subtitle = "Scanning with \(provider.title)…"

        let assets = store.assets
        let rubric = store.rubric
        let thresholds = store.thresholds
        cullTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            defer {
                self.finishCull(generation: generation)
            }
            do {
                let modelOverride = APISettingsStore.effectiveModelOverride(
                    provider: provider,
                    rubricModel: rubric.model
                )
                let engine = CullEngine(
                    renditionExtractor: ImageIORenditionExtractor(),
                    decisionsClient: DecisionsAPIClient(
                        apiKey: apiKey,
                        baseURL: endpointURL,
                        wireFormat: provider.wireFormat,
                        endpointURL: endpointURL,
                        authMode: provider.authMode,
                        modelOverride: modelOverride
                    ),
                    answerCache: cache,
                    featurePrintExtractor: nil,
                    maximumPixelSize: 1_600
                )
                let report = try await engine.cull(
                    assets: assets,
                    rubric: rubric,
                    thresholds: thresholds,
                    progress: { [weak self] progress in
                        Task { @MainActor in
                            self?.scanProgressDidChange(progress, generation: generation)
                        }
                    }
                )
                guard !Task.isCancelled else {
                    return
                }
                self.store.installAIReport(report)
                self.window?.subtitle = "\(report.pickCount) picks · \(report.reviewCount) review · \(report.rejectCount) rejects"
            } catch {
                if error is CancellationError {
                    return
                }
                self.presentError(error, title: "AI scan failed")
                self.window?.subtitle = ""
            }
        }
    }

    func presentApplySheet() {
        guard let window else {
            return
        }
        guard !store.evaluatedRowsForOutput.isEmpty else {
            presentMessage("Run AI Cull or flag at least one photo before applying outputs.", title: "Nothing to apply")
            return
        }
        let sheet = ApplySheetController(store: store)
        activeApplySheet = sheet
        sheet.present(under: window) { [weak self] message in
            self?.presentMessage(message, title: "Apply Outputs")
            self?.activeApplySheet = nil
        }
    }

    func presentAPIKeySheet() {
        guard let window else {
            return
        }
        let sheet = APIKeySheetController()
        activeAPIKeySheet = sheet
        sheet.present(under: window) { [weak self] in
            self?.activeAPIKeySheet = nil
        }
    }

    func selectFilter(index: Int) {
        gridController.selectFilter(index: index)
    }

    func toggleInspector() {
        guard let item = splitViewController.splitViewItems.last else {
            return
        }
        item.isCollapsed.toggle()
    }

    private func storeDidChange() {
        gridController.refresh()
        inspectorController.refresh()
        filterControl.selectedSegment = store.filter.rawValue
        updateWindowSubtitleCounts()
    }

    private func updateWindowSubtitleCounts() {
        guard !store.assets.isEmpty else {
            return
        }
        if !isRunningCull && !isLoadingFolder {
            window?.subtitle = "\(store.assets.count) photos · \(store.pickCount) picks · \(store.reviewCount) review · \(store.rejectCount) rejects"
        }
    }

    private func scanProgressDidChange(_ progress: CullEngine.Progress, generation: Int) {
        guard generation == cullGeneration, isRunningCull else {
            return
        }
        scanProgressIndicator.isIndeterminate = false
        scanProgressIndicator.maxValue = Double(max(1, progress.total))
        scanProgressIndicator.doubleValue = Double(progress.completed)
        if let stem = progress.currentStem {
            window?.subtitle = "Scanning \(progress.completed)/\(progress.total) · \(stem)"
        } else {
            window?.subtitle = "Scanning \(progress.completed)/\(progress.total)"
        }
    }

    private func showProgress(indeterminate: Bool) {
        scanProgressIndicator.isHidden = false
        scanProgressIndicator.isIndeterminate = indeterminate
        scanProgressIndicator.startAnimation(nil)
    }

    private func finishFolderLoad(generation: Int) {
        guard generation == folderLoadGeneration else {
            return
        }
        isLoadingFolder = false
        hideProgressIfIdle()
    }

    private func finishCull(generation: Int) {
        guard generation == cullGeneration else {
            return
        }
        isRunningCull = false
        hideProgressIfIdle()
    }

    private func hideProgressIfIdle() {
        guard !isLoadingFolder && !isRunningCull else {
            return
        }
        scanProgressIndicator.stopAnimation(nil)
        scanProgressIndicator.isHidden = true
    }

    private func ensureAnswerCache() throws -> SQLiteAnswerCache {
        if let answerCache {
            return answerCache
        }
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = applicationSupport.appendingPathComponent("Rollpick", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cache = try SQLiteAnswerCache(path: directory.appendingPathComponent("answer-cache.sqlite").path)
        answerCache = cache
        inspectorController.setAnswerCache(cache)
        return cache
    }

    private func presentError(_ error: any Error, title: String) {
        presentMessage(error.localizedDescription, title: title)
    }

    private func presentMessage(_ message: String, title: String) {
        guard let window else {
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.beginSheetModal(for: window)
    }

    @objc private func filterControlChanged(_ sender: NSSegmentedControl) {
        selectFilter(index: sender.selectedSegment)
    }

    @objc private func toolbarOpenAction(_ sender: Any?) {
        chooseFolder()
    }

    @objc private func toolbarScanAction(_ sender: Any?) {
        runAICull()
    }

    @objc private func toolbarApplyAction(_ sender: Any?) {
        presentApplySheet()
    }

    @objc private func toolbarAPIKeyAction(_ sender: Any?) {
        presentAPIKeySheet()
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            ToolbarItemID.open,
            .flexibleSpace,
            ToolbarItemID.filter,
            .flexibleSpace,
            ToolbarItemID.scan,
            ToolbarItemID.progress,
            ToolbarItemID.apply,
            ToolbarItemID.apiKey,
        ]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        switch itemIdentifier {
        case ToolbarItemID.open:
            item.label = "Open"
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Open Folder")
            item.target = self
            item.action = #selector(toolbarOpenAction(_:))
        case ToolbarItemID.filter:
            item.label = "Filter"
            item.view = filterControl
        case ToolbarItemID.scan:
            item.label = "AI Cull"
            item.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Run AI Cull")
            item.target = self
            item.action = #selector(toolbarScanAction(_:))
        case ToolbarItemID.progress:
            item.label = "Progress"
            item.view = scanProgressIndicator
        case ToolbarItemID.apply:
            item.label = "Apply Metadata"
            item.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "Apply Metadata")
            item.target = self
            item.action = #selector(toolbarApplyAction(_:))
        case ToolbarItemID.apiKey:
            item.label = "API Settings"
            item.image = NSImage(systemSymbolName: "key", accessibilityDescription: "Decisions API Settings")
            item.target = self
            item.action = #selector(toolbarAPIKeyAction(_:))
        default:
            return nil
        }
        return item
    }
}
