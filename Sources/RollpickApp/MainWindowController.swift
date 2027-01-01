import AppKit
import RollpickCore
import UniformTypeIdentifiers

extension Notification.Name {
    /// Posted by Settings after the session-location preference changes.
    static let sessionLocationDidChange = Notification.Name("RollpickSessionLocationDidChange")
}

@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    private enum ToolbarItemID {
        static let filter = NSToolbarItem.Identifier("rollpick.filter")
        static let scan = NSToolbarItem.Identifier("rollpick.scan")
        static let apply = NSToolbarItem.Identifier("rollpick.apply")
        static let inspector = NSToolbarItem.Identifier("rollpick.inspector")
    }

    private let store: CullSessionStore
    private let providerSettings = DecisionsProviderSettings(defaults: .standard)
    private let gridController: PhotoGridViewController
    private let inspectorController: InspectorViewController
    private let splitViewController = NSSplitViewController()
    private let filterControl = NSSegmentedControl()
    private let statusBar = StatusBarView()
    private lazy var statusBarHeight = statusBar.heightAnchor.constraint(equalToConstant: 30)
    private let reportQueue = DispatchQueue(label: "rollpick.report-save", qos: .utility)
    private var scanToolbarItem: NSToolbarItem?
    private var answerCache: SQLiteAnswerCache?
    private var answerCacheURL: URL?
    private var folderLoadTask: Task<Void, Never>?
    private var cullTask: Task<Void, Never>?
    private var reportSaveTask: Task<Void, Never>?
    private var activeApplySheet: ApplySheetController?
    private var activeProviderSheet: ProviderSetupSheetController?
    private var activeShortcutsHUD: KeyboardShortcutsHUDController?
    private var folderLoadGeneration = 0
    private var cullGeneration = 0
    private var isLoadingFolder = false
    private var isRunningCull = false
    private var isResolvingProvider = false
    private var launchRubricNotice: String?
    private var lastScanProgress: CullEngine.Progress?
    private var inspectorWasToggledByUser = false

    init() {
        let rubricResolution = RubricSettingsStore.loadActive()
        launchRubricNotice = rubricResolution.notice
        store = CullSessionStore(rubric: rubricResolution.rubric, customRubricPath: rubricResolution.customPath)
        gridController = PhotoGridViewController(store: store)
        inspectorController = InspectorViewController(store: store)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_160, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Rollpick"
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 900, height: 560)
        window.setFrameAutosaveName("RollpickMainWindow")
        if !window.setFrameUsingName("RollpickMainWindow") {
            window.center()
        }
        super.init(window: window)
        store.undoManager = window.undoManager

        configureSplitView()
        configureToolbar()
        wireCallbacks()
        updateChrome()
        NotificationCenter.default.addObserver(forName: .sessionLocationDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.moveSessionToConfiguredLocation()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureSplitView() {
        let gridItem = NSSplitViewItem(viewController: gridController)
        gridItem.minimumThickness = 520
        let inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorController)
        inspectorItem.minimumThickness = 280
        inspectorItem.maximumThickness = 420
        // Nothing to inspect until a folder is open.
        inspectorItem.isCollapsed = true
        splitViewController.addSplitViewItem(gridItem)
        splitViewController.addSplitViewItem(inspectorItem)
        splitViewController.splitView.autosaveName = "RollpickMainSplit"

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
            statusBarHeight,
        ])

        window?.contentViewController = containerController
    }

    private func configureToolbar() {
        filterControl.segmentStyle = .automatic
        // Segment labels carry live counts; fixed-width digits keep the control from jittering.
        filterControl.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        filterControl.segmentCount = CullSessionStore.Filter.allCases.count
        filterControl.trackingMode = .selectOne
        for (index, filter) in CullSessionStore.Filter.allCases.enumerated() {
            filterControl.setLabel(filter.title, forSegment: index)
            filterControl.setToolTip("Show \(filter.title.lowercased()) (⌘\(index + 1))", forSegment: index)
        }
        filterControl.selectedSegment = 0
        filterControl.target = self
        filterControl.action = #selector(filterControlChanged(_:))
        filterControl.setAccessibilityLabel("Filter photos")

        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("rollpick.main"))
        toolbar.delegate = self
        toolbar.centeredItemIdentifiers = [ToolbarItemID.filter]
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar
    }

    private func wireCallbacks() {
        store.onChange = { [weak self] in
            self?.storeDidChange()
        }
        store.onTriageStateChange = { [weak self] in
            self?.scheduleReportSave()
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
        gridController.onNotice = { [weak self] message in
            self?.statusBar.showNotice(message)
        }
        inspectorController.onKeepBestOfBurst = { [weak self] in
            self?.gridController.keepBestOfBurstForSelection()
        }
        inspectorController.onFitThresholdsToMarks = { [weak self] in
            self?.fitThresholdsToMarks()
        }
    }

    func finishLaunching() {
        // The split view restores its saved layout; with no folder there is nothing to inspect.
        if store.rootURL == nil {
            splitViewController.splitViewItems.last?.isCollapsed = true
        }
        updateChrome()
        if let launchRubricNotice {
            statusBar.showNotice(launchRubricNotice)
            self.launchRubricNotice = nil
        }
    }

    // MARK: - Folder

    func chooseFolder() {
        guard let window else {
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder of photos to cull"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else {
                return
            }
            self?.openFolder(url)
        }
    }

    func openFolder(_ rootURL: URL) {
        flushReportSave()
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
        // Clear the previous folder at once so its photos, counts and inspector don't linger while this one loads.
        store.loadFolder(rootURL: rootURL, assets: [])
        window?.title = rootURL.lastPathComponent
        statusBar.clearNotice()
        gridController.setLoading(folderName: rootURL.lastPathComponent)
        updateChrome()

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
                let sessionStore = self.sessionStore
                async let persistedResult = Task.detached(priority: .userInitiated) { () -> (PersistedCullSession?, String?) in
                    do {
                        return (try sessionStore.load(folder: rootURL), nil)
                    } catch {
                        return (nil, error.localizedDescription)
                    }
                }.value

                let assets = try await scannedAssets
                let (persistedSession, reportLoadError) = await persistedResult
                guard !Task.isCancelled else {
                    return
                }
                self.store.filter = .all
                self.store.loadFolder(rootURL: rootURL, assets: assets)
                if !self.inspectorWasToggledByUser {
                    self.splitViewController.splitViewItems.last?.animator().isCollapsed = false
                }
                self.window?.title = rootURL.lastPathComponent
                self.window?.representedURL = rootURL
                NSDocumentController.shared.noteNewRecentDocumentURL(rootURL)
                self.restoreSessionIfPossible(
                    persistedSession,
                    reportLoadError: reportLoadError,
                    assetCount: assets.count
                )
            } catch {
                guard !Task.isCancelled else {
                    return
                }
                self.presentError(error, title: "“\(rootURL.lastPathComponent)” could not be read")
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
                statusBar.showNotice("Your saved results used a different rubric. Run AI Cull (⌘R) to score with \(store.rubricDisplayName).")
                return
            }
            if store.installRestoredReport(persistedSession) {
                statusBar.showNotice("Picked up where you left off · \(store.evaluatedCount) photos restored, no API calls")
            } else if assetCount > 0 {
                statusBar.showNotice("Saved results don’t match the photos in this folder, so Rollpick is starting fresh.")
            }
        } else if reportLoadError != nil {
            statusBar.showNotice("Saved results could not be read, so Rollpick is starting fresh.")
        }
    }

    // MARK: - AI Cull

    func runAICull() {
        guard !store.assets.isEmpty, !isResolvingProvider else {
            return
        }
        // Reading the key can wait on a Keychain prompt, so keep it off the main thread.
        isResolvingProvider = true
        let settings = providerSettings
        let rubricModel = store.rubric.model
        let rootURL = store.rootURL
        Task { @MainActor [weak self] in
            let result = await Task.detached {
                Result { try DecisionsProviderResolver.resolve(provider: settings.provider, settings: settings, rubricModel: rubricModel) }
            }.value
            guard let self else { return }
            self.isResolvingProvider = false
            // The folder or rubric may have changed while a Keychain prompt was up.
            guard self.store.rootURL == rootURL, self.store.rubric.model == rubricModel else { return }
            self.startAICull(with: result)
        }
    }

    private func startAICull(with result: Result<DecisionsProviderConfiguration, any Error>) {
        let configuration: DecisionsProviderConfiguration
        do {
            configuration = try result.get()
        } catch let error as DecisionsProviderError {
            switch error {
            case .invalidEndpoint:
                presentProviderSetup(message: "The saved endpoint isn’t a valid URL. Fix it under Advanced to run AI Cull.")
            case .missingAPIKey:
                presentProviderSetup()
            }
            return
        } catch {
            presentError(error, title: "The AI provider configuration could not be read")
            return
        }
        do {
            let cache = try ensureAnswerCache()
            startDecisionsScan(configuration: configuration, cache: cache)
        } catch {
            presentError(error, title: "The answer cache could not be opened")
        }
    }

    func stopAICull() {
        guard isRunningCull else {
            return
        }
        cullTask?.cancel()
        cullGeneration += 1
        isRunningCull = false
        hideProgressIfIdle()
        statusBar.showNotice("AI Cull stopped. Answers received so far are cached, so the next run picks up faster.")
        updateChrome()
    }

    private func startDecisionsScan(
        configuration: DecisionsProviderConfiguration,
        cache: SQLiteAnswerCache
    ) {
        cullTask?.cancel()
        cullGeneration += 1
        let generation = cullGeneration
        isRunningCull = true
        lastScanProgress = nil
        showProgress(indeterminate: false)
        statusBar.progressIndicator.doubleValue = 0
        statusBar.progressIndicator.maxValue = Double(max(1, store.assets.count))
        updateChrome()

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
                let engine = CullEngine(
                    renditionExtractor: ImageIORenditionExtractor(),
                    decisionsClient: DecisionsAPIClient(
                        apiKey: configuration.key,
                        baseURL: configuration.endpointURL,
                        wireFormat: configuration.provider.wireFormat,
                        endpointURL: configuration.endpointURL,
                        authMode: configuration.provider.authMode,
                        modelOverride: configuration.modelOverride
                    ),
                    answerCache: cache,
                    featurePrintExtractor: VisionFeaturePrintExtractor()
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
                guard !Task.isCancelled, generation == self.cullGeneration else {
                    return
                }
                self.store.installAIReport(report)
                if self.persistReportNow() {
                    self.statusBar.showNotice("AI Cull finished · \(self.store.count(for: .picks)) picks, \(self.store.count(for: .review)) to review, \(self.store.count(for: .rejects)) rejects")
                }
            } catch {
                guard !(error is CancellationError), generation == self.cullGeneration else {
                    return
                }
                self.presentScanError(error)
            }
        }
    }

    // MARK: - Sheets

    func presentApplySheet() {
        guard let window, !store.evaluatedRowsForOutput.isEmpty else {
            return
        }
        flushReportSave()
        let sheet = ApplySheetController(store: store)
        activeApplySheet = sheet
        sheet.present(under: window) { [weak self] message, failedCount in
            self?.activeApplySheet = nil
            if failedCount > 0 {
                self?.presentMessage(message, title: "Some outputs could not be written")
            } else {
                self?.statusBar.showNotice(message)
            }
        }
    }

    /// Shown when AI Cull needs a provider; the cull starts as soon as the user connects one.
    func presentProviderSetup(message: String? = nil) {
        guard let window, window.attachedSheet == nil else {
            return
        }
        let sheet = ProviderSetupSheetController(rubricModel: store.rubric.model, photoCount: store.assets.count)
        sheet.message = message
        activeProviderSheet = sheet
        sheet.present(under: window) { [weak self] started in
            self?.activeProviderSheet = nil
            if started {
                self?.runAICull()
            }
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
        panel.prompt = "Use Rubric"
        panel.message = "Choose a rubric JSON file"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else {
                return
            }
            do {
                let rubric = try RubricLoader.load(url: url)
                self.switchRubric(to: rubric, customPath: url.path)
            } catch {
                self.presentError(error, title: "“\(url.lastPathComponent)” is not a valid rubric")
            }
        }
    }

    func resetToDefaultRubric() {
        guard let rubric = try? EmbeddedRubric.load() else {
            return
        }
        switchRubric(to: rubric, customPath: nil)
    }

    private func switchRubric(to rubric: RubricConfig, customPath: String?) {
        let hadResults = store.evaluatedCount > 0
        store.replaceRubric(rubric, customPath: customPath)
        lastScanProgress = nil
        updateChrome()
        let name = store.rubricDisplayName
        statusBar.showNotice(
            hadResults
                ? "Now using \(name). Earlier results were cleared · ⌘Z brings them back · ⌘R scores with the new rubric"
                : "Now using \(name) · ⌘R to run AI Cull with it"
        )
    }

    func presentKeyboardShortcuts() {
        guard let window, window.attachedSheet == nil else {
            return
        }
        let hud = KeyboardShortcutsHUDController()
        activeShortcutsHUD = hud
        hud.present(under: window)
    }

    func toggleInspector() {
        guard let item = splitViewController.splitViewItems.last else {
            return
        }
        item.animator().isCollapsed.toggle()
        inspectorWasToggledByUser = true
    }

    // MARK: - Menu and toolbar commands

    @objc func openFolderAction(_ sender: Any?) {
        chooseFolder()
    }

    @objc func toggleAICullAction(_ sender: Any?) {
        if isRunningCull {
            stopAICull()
        } else {
            runAICull()
        }
    }

    @objc func applyOutputsAction(_ sender: Any?) {
        presentApplySheet()
    }

    @objc func loadRubricAction(_ sender: Any?) {
        chooseCustomRubric()
    }

    @objc func resetRubricAction(_ sender: Any?) {
        resetToDefaultRubric()
    }

    @objc func showKeyboardShortcutsAction(_ sender: Any?) {
        presentKeyboardShortcuts()
    }

    @objc func filterAction(_ sender: NSMenuItem) {
        gridController.selectFilter(index: sender.tag)
    }

    @objc func zoomInAction(_ sender: Any?) {
        gridController.zoomThumbnails(by: 1)
    }

    @objc func zoomOutAction(_ sender: Any?) {
        gridController.zoomThumbnails(by: -1)
    }

    @objc func toggleInspectorPaneAction(_ sender: Any?) {
        toggleInspector()
    }

    @objc func markPickAction(_ sender: Any?) {
        gridController.markSelection(.pick)
    }

    @objc func markReviewAction(_ sender: Any?) {
        gridController.markSelection(.review)
    }

    @objc func markRejectAction(_ sender: Any?) {
        gridController.markSelection(.reject)
    }

    @objc func rateAction(_ sender: NSMenuItem) {
        gridController.rateSelection(sender.tag)
    }

    private func fitThresholdsToMarks() {
        let previous = store.thresholds
        guard let fit = store.fitThresholdsToMarks() else {
            return
        }
        let agreement = "\(fit.agreeingMarks) of your \(fit.markCount) marks"
        guard fit.thresholds != previous else {
            statusBar.showNotice("The current thresholds already fit your marks best · AI agrees with \(agreement)")
            return
        }
        let pick = String(format: "%.2f", fit.thresholds.pickMinScore)
        let review = String(format: "%.2f", fit.thresholds.reviewMinScore)
        statusBar.showNotice("Pick \(pick) · Review \(review) · AI now agrees with \(agreement), was \(fit.agreeingMarksBefore)")
    }

    @objc func keepBestOfBurstAction(_ sender: Any?) {
        gridController.keepBestOfBurstForSelection()
    }

    @objc func viewPhotoAction(_ sender: Any?) {
        gridController.toggleViewer()
    }

    @objc func quickLookAction(_ sender: Any?) {
        gridController.setViewerOpen(false)
        gridController.toggleQuickLook()
    }

    @objc func revealInFinderAction(_ sender: Any?) {
        gridController.revealInFinder()
    }

    @objc func toggleAutoAdvanceAction(_ sender: Any?) {
        GridPreferences.autoAdvance.toggle()
        statusBar.showNotice(GridPreferences.autoAdvance ? "Auto-advance on: marking a photo moves to the next one." : "Auto-advance off: marking keeps the current photo selected.")
    }

    /// Plain-letter shortcuts must not fire while the user types in a text field or a sheet is open.
    private var canTriageSelection: Bool {
        guard let window, window.isKeyWindow, window.attachedSheet == nil, !(window.firstResponder is NSText) else {
            return false
        }
        return gridController.hasSelection
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard window?.attachedSheet == nil else {
            return false
        }
        switch menuItem.action {
        case #selector(toggleAICullAction(_:)):
            menuItem.title = isRunningCull ? "Stop AI Cull" : "Run AI Cull"
            return isRunningCull || (!store.assets.isEmpty && !isLoadingFolder)
        case #selector(applyOutputsAction(_:)):
            return !store.evaluatedRowsForOutput.isEmpty && !isRunningCull
        case #selector(loadRubricAction(_:)):
            return !isRunningCull
        case #selector(resetRubricAction(_:)):
            return store.customRubricPath != nil && !isRunningCull
        case #selector(filterAction(_:)):
            menuItem.state = store.filter.rawValue == menuItem.tag ? .on : .off
            return store.rootURL != nil
        case #selector(zoomInAction(_:)):
            return store.rootURL != nil && gridController.canZoomIn
        case #selector(zoomOutAction(_:)):
            return store.rootURL != nil && gridController.canZoomOut
        case #selector(toggleInspectorPaneAction(_:)):
            menuItem.title = splitViewController.splitViewItems.last?.isCollapsed == true ? "Show Inspector" : "Hide Inspector"
            return true
        case #selector(toggleAutoAdvanceAction(_:)):
            menuItem.state = GridPreferences.autoAdvance ? .on : .off
            return true
        case #selector(rateAction(_:)):
            menuItem.state = gridController.selectedRow?.evaluation?.starRating == menuItem.tag && gridController.selectedRow?.evaluation != nil ? .on : .off
            return canTriageSelection
        case #selector(markPickAction(_:)), #selector(markReviewAction(_:)), #selector(markRejectAction(_:)):
            let verdict: CullVerdict = menuItem.action == #selector(markPickAction(_:)) ? .pick
                : menuItem.action == #selector(markReviewAction(_:)) ? .review : .reject
            menuItem.state = gridController.selectedRow?.evaluation?.verdict == verdict ? .on : .off
            return canTriageSelection
        case #selector(viewPhotoAction(_:)):
            menuItem.title = gridController.isViewerOpen ? "Close Photo" : "View Photo"
            return canTriageSelection
        case #selector(quickLookAction(_:)), #selector(revealInFinderAction(_:)):
            return canTriageSelection
        case #selector(keepBestOfBurstAction(_:)):
            return canTriageSelection && gridController.selectedRowIsInBurst
        default:
            return true
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard window?.attachedSheet == nil else {
            return false
        }
        switch item.itemIdentifier {
        case ToolbarItemID.scan:
            return isRunningCull || (!store.assets.isEmpty && !isLoadingFolder)
        case ToolbarItemID.apply:
            return !store.evaluatedRowsForOutput.isEmpty && !isRunningCull
        default:
            return true
        }
    }

    // MARK: - State presentation

    private func storeDidChange() {
        gridController.refresh()
        inspectorController.refresh()
        updateChrome()
    }

    private func updateChrome() {
        updateFilterControl()
        updateWindowSubtitle()
        updateScanToolbarItem()
        updateStatusBar()
        // State can change without an event (a cull finishing), so don't wait for AppKit's next pass.
        window?.toolbar?.validateVisibleItems()
    }

    private func updateFilterControl() {
        for (index, filter) in CullSessionStore.Filter.allCases.enumerated() {
            let count = store.count(for: filter)
            let showsCount = store.rootURL != nil && !isLoadingFolder && (filter == .all || count > 0)
            filterControl.setLabel(showsCount ? "\(filter.title) \(count)" : filter.title, forSegment: index)
            filterControl.setWidth(0, forSegment: index)
        }
        filterControl.selectedSegment = store.filter.rawValue
        filterControl.isEnabled = store.rootURL != nil && !isLoadingFolder
    }

    private func updateWindowSubtitle() {
        if isLoadingFolder {
            window?.subtitle = "Reading folder…"
        } else if isRunningCull {
            window?.subtitle = lastScanProgress.map {
                // Every photo is scored; the engine is comparing frames within bursts.
                $0.completed >= $0.total ? "Comparing bursts…" : "Culling \($0.completed) of \($0.total)"
            } ?? "Starting AI Cull…"
        } else if store.rootURL != nil {
            window?.subtitle = "\(store.assets.count) photos"
        } else {
            window?.subtitle = ""
        }
    }

    private func updateScanToolbarItem() {
        guard let scanToolbarItem else {
            return
        }
        scanToolbarItem.label = isRunningCull ? "Stop" : "AI Cull"
        scanToolbarItem.image = NSImage(
            systemSymbolName: isRunningCull ? "stop.fill" : "sparkles",
            accessibilityDescription: isRunningCull ? "Stop AI Cull" : "Run AI Cull"
        )
        scanToolbarItem.toolTip = isRunningCull
            ? "Stop AI Cull (⌘R). Answers received so far stay cached."
            : "Score every photo and pick the best of each burst (⌘R)"
    }

    private func updateStatusBar() {
        if let rootURL = store.rootURL, !isLoadingFolder {
            var parts = ["\(rootURL.lastPathComponent)", "\(store.evaluatedCount) of \(store.assets.count) culled"]
            if store.burstCount > 0 {
                parts.append(store.burstCount == 1 ? "1 burst" : "\(store.burstCount) bursts")
            }
            statusBar.setSummary(parts.joined(separator: " · "))
        } else {
            statusBar.setSummary(isLoadingFolder ? "Reading folder…" : "No folder open")
        }
        // The welcome screen already says what to do; the status bar returns with a folder.
        statusBar.isHidden = store.rootURL == nil && !isLoadingFolder
        statusBarHeight.constant = statusBar.isHidden ? 0 : 30

        if isRunningCull {
            statusBar.setStatus(lastScanProgress.map(scanProgressText) ?? "Preparing AI Cull…")
        } else if let lastScanProgress {
            statusBar.setStatus("\(store.rubricDisplayName) · \(scanStatsText(lastScanProgress))")
        } else {
            statusBar.setStatus(store.rubricDisplayName)
        }
        statusBar.setHint(nextStepHint())
    }

    private func nextStepHint() -> String {
        if isLoadingFolder {
            return ""
        }
        guard store.rootURL != nil else {
            return "Open a folder (⌘O) or drop one onto the window"
        }
        guard !store.assets.isEmpty else {
            return ""
        }
        if isRunningCull {
            return "You can keep marking photos while AI Cull runs"
        }
        if store.evaluatedCount == 0 {
            return "Run AI Cull (⌘R), or mark photos yourself with P, U, X"
        }
        if store.reviewCount > 0 {
            return "\(store.reviewCount) to review · ⌘3 shows them"
        }
        if store.evaluatedCount < store.assets.count {
            return "\(store.assets.count - store.evaluatedCount) photos not culled yet"
        }
        return "Every photo has a decision · ⌘⇧A writes ratings and tags"
    }

    private func scanProgressText(_ progress: CullEngine.Progress) -> String {
        "\(progress.cachedHits) from cache · \(progress.apiCalls) API calls"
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
        statusBar.progressIndicator.isIndeterminate = progress.completed >= progress.total
        statusBar.progressIndicator.maxValue = Double(max(1, progress.total))
        statusBar.progressIndicator.doubleValue = Double(progress.completed)
        updateWindowSubtitle()
        updateStatusBar()
    }

    private func showProgress(indeterminate: Bool) {
        statusBar.progressIndicator.isHidden = false
        statusBar.progressIndicator.isIndeterminate = indeterminate
        statusBar.progressIndicator.startAnimation(nil)
    }

    private func finishFolderLoad(generation: Int) {
        guard generation == folderLoadGeneration else {
            return
        }
        isLoadingFolder = false
        gridController.setLoading(folderName: nil)
        hideProgressIfIdle()
        updateChrome()
        gridController.focusGrid()
    }

    private func finishCull(generation: Int) {
        guard generation == cullGeneration else {
            return
        }
        isRunningCull = false
        hideProgressIfIdle()
        updateChrome()
    }

    private func hideProgressIfIdle() {
        guard !isLoadingFolder && !isRunningCull else {
            return
        }
        statusBar.progressIndicator.stopAnimation(nil)
        statusBar.progressIndicator.isHidden = true
    }

    // MARK: - Persistence

    /// Coalesces rapid triage keystrokes into one background write; the serial queue keeps writes in order.
    private func scheduleReportSave() {
        guard let rootURL = store.rootURL else {
            return
        }
        reportSaveTask?.cancel()
        reportSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.store.rootURL == rootURL,
                let snapshot = self.store.makePersistedSession()
            else {
                return
            }
            self.reportSaveTask = nil
            let sessionStore = self.sessionStore
            self.reportQueue.async { [weak self] in
                do {
                    try sessionStore.save(snapshot, folder: rootURL)
                } catch {
                    Task { @MainActor in
                        self?.showSaveFailure(sessionStore)
                    }
                }
            }
        }
    }

    /// Writes any pending triage change synchronously, e.g. before switching folders or quitting.
    func flushReportSave() {
        guard let pending = reportSaveTask else {
            reportQueue.sync {}
            return
        }
        pending.cancel()
        reportSaveTask = nil
        persistReportNow()
    }

    @discardableResult
    private func persistReportNow() -> Bool {
        guard let rootURL = store.rootURL, let snapshot = store.makePersistedSession() else {
            return false
        }
        let sessionStore = self.sessionStore
        do {
            try reportQueue.sync {
                try sessionStore.save(snapshot, folder: rootURL)
            }
            return true
        } catch {
            showSaveFailure(sessionStore)
            return false
        }
    }

    /// Moves the open folder's session right away instead of at the next mark. A saved session the app did not
    /// install (scored with another rubric) is moved as it is.
    private func moveSessionToConfiguredLocation() {
        reportSaveTask?.cancel()
        reportSaveTask = nil
        guard let rootURL = store.rootURL else {
            return
        }
        if store.makePersistedSession() != nil {
            persistReportNow()
            return
        }
        let sessionStore = self.sessionStore
        do {
            try reportQueue.sync {
                if let saved = try sessionStore.load(folder: rootURL) {
                    try sessionStore.save(saved, folder: rootURL)
                }
            }
        } catch {
            showSaveFailure(sessionStore)
        }
    }

    /// Read on every use, so a change in Settings applies to the next save.
    private var sessionStore: SessionReportStore {
        SessionReportStore(defaults: .standard)
    }

    private func showSaveFailure(_ sessionStore: SessionReportStore) {
        statusBar.showNotice(sessionStore.location == .photoFolder
            ? "Your marks could not be saved to \(SessionReportStore.fileName) in this folder. If the folder is read-only, choose Save Results: In Rollpick's Library in Settings."
            : "Your marks could not be saved to Rollpick's library.")
    }

    private func ensureAnswerCache() throws -> SQLiteAnswerCache {
        let cacheURL = sessionStore.cacheURL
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

    // MARK: - Alerts

    private func presentScanError(_ error: any Error) {
        guard let window else {
            return
        }
        let alert = NSAlert()
        alert.messageText = "AI Cull Stopped"
        alert.informativeText = "\(error.localizedDescription)\n\nPhotos scored before this are saved, so the next run continues where this one stopped."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Check Provider…")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn {
                self?.presentProviderSetup(message: "AI Cull stopped: \(error.localizedDescription) Check the key or pick another provider, then continue.")
            }
        }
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
        gridController.selectFilter(index: sender.selectedSegment)
        gridController.focusGrid()
    }

    // MARK: - NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            ToolbarItemID.filter,
            .flexibleSpace,
            ToolbarItemID.apply,
            ToolbarItemID.scan,
            .inspectorTrackingSeparator,
            ToolbarItemID.inspector,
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
        if itemIdentifier == .inspectorTrackingSeparator {
            return NSTrackingSeparatorToolbarItem(
                identifier: itemIdentifier,
                splitView: splitViewController.splitView,
                dividerIndex: 0
            )
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        switch itemIdentifier {
        case ToolbarItemID.filter:
            item.label = "Show"
            item.view = filterControl
        case ToolbarItemID.scan:
            item.target = self
            item.action = #selector(toggleAICullAction(_:))
            if #available(macOS 26.0, *) {
                item.style = .prominent
            }
            scanToolbarItem = item
            updateScanToolbarItem()
        case ToolbarItemID.inspector:
            item.label = "Inspector"
            item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Inspector")
            item.toolTip = "Show or hide the inspector (⌥⌘I)"
            item.target = self
            item.action = #selector(toggleInspectorPaneAction(_:))
        case ToolbarItemID.apply:
            item.label = "Apply"
            item.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "Apply Outputs")
            item.toolTip = "Write ratings and tags as XMP, Finder tags, or Photos ratings (⌘⇧A). You preview every change first."
            item.target = self
            item.action = #selector(applyOutputsAction(_:))
        default:
            return nil
        }
        return item
    }
}
