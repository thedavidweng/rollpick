import AppKit
import RollpickCore
import UniformTypeIdentifiers

enum MainWindowError: LocalizedError {
    case noOpenFolder

    var errorDescription: String? {
        switch self {
        case .noOpenFolder:
            "Open a photo folder first."
        }
    }
}

@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate {
    private enum ToolbarItemID {
        static let open = NSToolbarItem.Identifier("rollpick.open")
        static let filter = NSToolbarItem.Identifier("rollpick.filter")
        static let scan = NSToolbarItem.Identifier("rollpick.scan")
        static let progress = NSToolbarItem.Identifier("rollpick.progress")
        static let rubric = NSToolbarItem.Identifier("rollpick.rubric")
        static let apply = NSToolbarItem.Identifier("rollpick.apply")
        static let apiKey = NSToolbarItem.Identifier("rollpick.apiKey")
    }

    private let store: CullSessionStore
    private let gridController: PhotoGridViewController
    private let inspectorController: InspectorViewController
    private let splitViewController = NSSplitViewController()
    private let filterControl = NSSegmentedControl()
    private let scanProgressIndicator = NSProgressIndicator()
    private let statusBar = StatusBarView()
    private var answerCache: SQLiteAnswerCache?
    private var answerCacheURL: URL?
    private var folderLoadTask: Task<Void, Never>?
    private var cullTask: Task<Void, Never>?
    private var activeApplySheet: ApplySheetController?
    private var activeAPIKeySheet: APIKeySheetController?
    private var activeShortcutsHUD: KeyboardShortcutsHUDController?
    private var folderLoadGeneration = 0
    private var cullGeneration = 0
    private var isLoadingFolder = false
    private var isRunningCull = false
    private var activeRubricName: String
    private var launchRubricNotice: String?
    private var lastScanProgress: CullEngine.Progress?

    init() {
        let rubricResolution = RubricSettingsStore.loadActive()
        activeRubricName = rubricResolution.displayName
        launchRubricNotice = rubricResolution.notice
        store = CullSessionStore(rubric: rubricResolution.rubric)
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
        updateStatusBar()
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

        let containerController = NSViewController()
        let containerView = NSView(frame: NSRect(x: 0, y: 0, width: 1_160, height: 760))
        containerController.view = containerView
        containerController.addChild(splitViewController)
        splitViewController.view.translatesAutoresizingMaskIntoConstraints = false
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(splitViewController.view)
        containerView.addSubview(statusBar)

        NSLayoutConstraint.activate([
            splitViewController.view.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            splitViewController.view.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            splitViewController.view.topAnchor.constraint(equalTo: containerView.topAnchor),
            splitViewController.view.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 30),
        ])
        window?.contentViewController = containerController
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
        store.onTriageStateChange = { [weak self] in
            self?.persistReportNow()
        }
        gridController.onOpenFolder = { [weak self] url in
            self?.openFolder(url)
        }
        gridController.onOpenFolderRequested = { [weak self] in
            self?.chooseFolder()
        }
        gridController.onKeyboardShortcutsRequested = { [weak self] in
            self?.presentKeyboardShortcuts()
        }
        gridController.onSelectionChanged = { [weak self] row in
            self?.inspectorController.select(row: row)
        }
        inspectorController.onThresholdsChanged = { [weak self] hardReject, pick, review in
            self?.store.updateThresholds(hardReject: hardReject, pick: pick, review: review)
        }
    }

    func finishLaunching() {
        updateStatusBar()
        if let launchRubricNotice {
            statusBar.showNotice(launchRubricNotice)
            self.launchRubricNotice = nil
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
        lastScanProgress = nil
        answerCache = nil
        answerCacheURL = nil
        inspectorController.setAnswerCache(nil)
        showProgress(indeterminate: true)
        window?.subtitle = "Scanning folder…"
        statusBar.setSummary("\(rootURL.lastPathComponent) · scanning folder…")
        statusBar.setStatus(activeRubricName)

        folderLoadTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            defer {
                self.finishFolderLoad(generation: generation)
            }
            do {
                async let scannedAssets = Task.detached(priority: .userInitiated) {
                    try DirectoryScanner().scan(rootURL: rootURL)
                }.value
                async let persistedResult = Task.detached(priority: .userInitiated) { () -> (PersistedCullSession?, String?) in
                    do {
                        return (try SessionReportStore.load(rootURL: rootURL), nil)
                    } catch {
                        return (nil, error.localizedDescription)
                    }
                }.value

                let assets = try await scannedAssets
                let (persistedSession, reportLoadError) = await persistedResult
                guard !Task.isCancelled else {
                    return
                }
                self.store.loadFolder(rootURL: rootURL, assets: assets)
                self.window?.title = "Rollpick — \(rootURL.lastPathComponent)"
                self.window?.subtitle = "\(assets.count) photos"
                self.restoreSessionIfPossible(
                    persistedSession,
                    reportLoadError: reportLoadError,
                    assetCount: assets.count
                )
                self.updateStatusBar()
            } catch {
                guard !Task.isCancelled else {
                    return
                }
                self.presentError(error, title: "Folder scan failed")
                self.window?.subtitle = ""
                self.updateStatusBar()
            }
        }
    }

    private func restoreSessionIfPossible(
        _ persistedSession: PersistedCullSession?,
        reportLoadError: String?,
        assetCount: Int
    ) {
        if let persistedSession {
            let activeFingerprint = RubricFingerprint.make(for: store.rubric)
            let rubricMatches: Bool
            if let persistedFingerprint = persistedSession.rubricFingerprint {
                rubricMatches = persistedFingerprint == activeFingerprint
            } else {
                rubricMatches = persistedSession.rubricVersion == store.rubric.version
            }
            guard rubricMatches else {
                statusBar.showNotice("Saved report was made with another rubric; scan again for \(activeRubricName).")
                return
            }
            if store.installRestoredReport(persistedSession) {
                statusBar.showNotice("Restored \(store.evaluatedCount) evaluations from .rollpick/report.json · 0 API calls")
            } else if assetCount > 0 {
                statusBar.showNotice("Saved report does not match this folder; starting fresh.")
            }
        } else if reportLoadError != nil {
            statusBar.showNotice("Saved report could not be read; starting fresh.")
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
        lastScanProgress = nil
        showProgress(indeterminate: false)
        scanProgressIndicator.doubleValue = 0
        scanProgressIndicator.maxValue = Double(max(1, store.assets.count))
        window?.subtitle = "Scanning with \(provider.title)…"
        updateStatusBar()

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
                    featurePrintExtractor: VisionFeaturePrintExtractor(),
                    maximumPixelSize: 1_600
                )
                let report = try await engine.scanAndCull(
                    assets: assets,
                    rubric: rubric,
                    options: CullEngineOptions(
                        thresholds: thresholds,
                        enableBurstClustering: true,
                        burstClusterer: BurstClusterer()
                    ),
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
                let didPersist = self.persistReportNow()
                self.window?.subtitle = "\(report.pickCount) picks · \(report.reviewCount) review · \(report.rejectCount) rejects"
                if didPersist {
                    self.statusBar.showNotice("Scan complete · report saved to .rollpick/report.json")
                }
                self.updateStatusBar()
            } catch {
                if error is CancellationError {
                    return
                }
                self.presentError(error, title: "AI scan failed")
                self.window?.subtitle = ""
                self.updateStatusBar()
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

    func chooseCustomRubric() {
        guard let window else {
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.prompt = "Load Rubric"
        panel.message = "Choose a rubric JSON file"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else {
                return
            }
            do {
                let rubric = try RubricLoader.load(url: url)
                RubricSettingsStore.customRubricPath = url.path
                self.store.replaceRubric(rubric)
                self.activeRubricName = RubricSettingsStore.displayName(
                    fileName: url.lastPathComponent,
                    version: rubric.version
                )
                self.lastScanProgress = nil
                self.updateStatusBar()
                self.statusBar.showNotice("Using custom rubric “\(url.lastPathComponent)”. Scan again to evaluate with it.")
            } catch {
                self.presentError(error, title: "Invalid rubric JSON")
            }
        }
    }

    func resetToDefaultRubric() {
        guard let rubric = try? EmbeddedRubric.load() else {
            return
        }
        RubricSettingsStore.customRubricPath = nil
        store.replaceRubric(rubric)
        activeRubricName = RubricSettingsStore.displayName(fileName: nil, version: rubric.version)
        lastScanProgress = nil
        updateStatusBar()
        statusBar.showNotice("Using the default rubric.")
    }

    func presentKeyboardShortcuts() {
        guard let window else {
            return
        }
        let hud = KeyboardShortcutsHUDController()
        activeShortcutsHUD = hud
        hud.present(under: window)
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
        updateStatusBar()
    }

    private func updateWindowSubtitleCounts() {
        guard !store.assets.isEmpty else {
            return
        }
        if !isRunningCull && !isLoadingFolder {
            window?.subtitle = "\(store.assets.count) photos · \(store.pickCount) picks · \(store.reviewCount) review · \(store.rejectCount) rejects"
        }
    }

    private func updateStatusBar() {
        if let rootURL = store.rootURL {
            statusBar.setSummary(
                "\(rootURL.lastPathComponent) · \(store.assets.count) photos · \(store.pickCount) picks · \(store.reviewCount) review · \(store.rejectCount) reject · \(store.burstCount) bursts"
            )
        } else {
            statusBar.setSummary("No folder open")
        }

        if isLoadingFolder {
            statusBar.setStatus("\(activeRubricName) · scanning folder…")
        } else if isRunningCull {
            if let lastScanProgress {
                statusBar.setStatus(scanProgressText(lastScanProgress))
            } else {
                statusBar.setStatus("\(activeRubricName) · preparing scan…")
            }
        } else if let lastScanProgress {
            statusBar.setStatus("\(activeRubricName) · \(scanStatsText(lastScanProgress))")
        } else {
            statusBar.setStatus(activeRubricName)
        }
    }

    private func scanProgressText(_ progress: CullEngine.Progress) -> String {
        let base = "Scanning \(progress.completed)/\(progress.total)"
        let stem = progress.currentStem.map { " · \($0)" } ?? ""
        return "\(base)\(stem) · \(progress.cachedHits) hits · \(progress.apiCalls) calls"
    }

    private func scanStatsText(_ progress: CullEngine.Progress) -> String {
        let tokens = progress.totalInputTokens + progress.totalOutputTokens
        let cost = progress.totalCost.map { String(format: "$%.4f", $0) } ?? "$—"
        return "\(progress.cachedHits) cache hits · \(progress.apiCalls) API calls · \(formattedTokenCount(tokens)) tokens · \(cost)"
    }

    private func formattedTokenCount(_ count: Int) -> String {
        if count < 1_000 {
            return "\(count)"
        }
        if count < 1_000_000 {
            return String(format: "%.1fk", Double(count) / 1_000)
        }
        return String(format: "%.2fM", Double(count) / 1_000_000)
    }

    private func scanProgressDidChange(_ progress: CullEngine.Progress, generation: Int) {
        guard generation == cullGeneration, isRunningCull else {
            return
        }
        lastScanProgress = progress
        scanProgressIndicator.isIndeterminate = false
        scanProgressIndicator.maxValue = Double(max(1, progress.total))
        scanProgressIndicator.doubleValue = Double(progress.completed)
        if let stem = progress.currentStem {
            window?.subtitle = "Scanning \(progress.completed)/\(progress.total) · \(stem)"
        } else {
            window?.subtitle = "Scanning \(progress.completed)/\(progress.total)"
        }
        updateStatusBar()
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
        updateStatusBar()
    }

    private func finishCull(generation: Int) {
        guard generation == cullGeneration else {
            return
        }
        isRunningCull = false
        hideProgressIfIdle()
        updateStatusBar()
    }

    private func hideProgressIfIdle() {
        guard !isLoadingFolder && !isRunningCull else {
            return
        }
        scanProgressIndicator.stopAnimation(nil)
        scanProgressIndicator.isHidden = true
    }

    @discardableResult
    private func persistReportNow() -> Bool {
        guard let rootURL = store.rootURL, let snapshot = store.makePersistedSession() else {
            return false
        }
        do {
            try SessionReportStore.save(snapshot, rootURL: rootURL)
            return true
        } catch {
            statusBar.showNotice("Triage report could not be saved.")
            return false
        }
    }

    private func ensureAnswerCache() throws -> SQLiteAnswerCache {
        guard let rootURL = store.rootURL else {
            throw MainWindowError.noOpenFolder
        }
        let cacheURL = SessionReportStore.cacheURL(for: rootURL)
        if let answerCache, answerCacheURL == cacheURL {
            return answerCache
        }
        try FileManager.default.createDirectory(
            at: cacheURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let cache = try SQLiteAnswerCache(path: cacheURL.path)
        answerCache = cache
        answerCacheURL = cacheURL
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

    @objc private func toolbarRubricAction(_ sender: Any?) {
        chooseCustomRubric()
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
            ToolbarItemID.rubric,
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
        case ToolbarItemID.rubric:
            item.label = "Rubric"
            item.image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: "Load Rubric")
            item.toolTip = "Load Rubric JSON… (⌘⇧R)"
            item.target = self
            item.action = #selector(toolbarRubricAction(_:))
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
