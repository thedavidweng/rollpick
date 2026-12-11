import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var pendingFolderURL: URL?
    private lazy var settingsWindowController = SettingsWindowController()

    func applicationWillFinishLaunching(_ notification: Notification) {
        GridPreferences.registerDefaults()
        FolderDocumentController.install { [weak self] url in
            self?.openExternalFolder(url)
        }
        installMenuBar()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = MainWindowController()
        mainWindowController = controller
        controller.showWindow(nil)
        controller.finishLaunching()
        NSApp.activate(ignoringOtherApps: true)

        let launchFolderURL = pendingFolderURL ?? Self.commandLineFolderURL()
        pendingFolderURL = nil
        if let launchFolderURL {
            controller.openFolder(launchFolderURL)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        mainWindowController?.flushReportSave()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { Self.isDirectory($0) }) else {
            return
        }
        openExternalFolder(url)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        guard Self.isDirectory(url) else {
            return false
        }
        openExternalFolder(url)
        return true
    }

    private func openExternalFolder(_ url: URL) {
        if let mainWindowController {
            mainWindowController.openFolder(url)
        } else {
            pendingFolderURL = url
        }
    }

    private static func commandLineFolderURL() -> URL? {
        for argument in CommandLine.arguments.dropFirst() where !argument.hasPrefix("-") {
            let url = URL(fileURLWithPath: (argument as NSString).expandingTildeInPath)
            if isDirectory(url) {
                return url
            }
        }
        return nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]) else {
            return false
        }
        return values.isDirectory == true
    }

    // Commands target the responder chain so MainWindowController validates them against the current state.
    private func installMenuBar() {
        typealias Window = MainWindowController
        let menuBar = NSMenu()

        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = servicesItem.submenu

        menuBar.addSubmenu("Rollpick", [
            item("About Rollpick", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettings(_:)), key: ","),
            .separator(),
            servicesItem,
            .separator(),
            item("Hide Rollpick", #selector(NSApplication.hide(_:)), key: "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Rollpick", #selector(NSApplication.terminate(_:)), key: "q"),
        ])

        menuBar.addSubmenu("File", [
            item("Open Folder…", #selector(Window.openFolderAction(_:)), key: "o"),
            openRecentItem(),
            .separator(),
            item("Run AI Cull", #selector(Window.toggleAICullAction(_:)), key: "r"),
            .separator(),
            item("Use Rubric JSON…", #selector(Window.loadRubricAction(_:)), key: "r", modifiers: [.command, .shift]),
            item("Use Default Rubric", #selector(Window.resetRubricAction(_:))),
            .separator(),
            item("Apply Outputs…", #selector(Window.applyOutputsAction(_:)), key: "a", modifiers: [.command, .shift]),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), key: "w"),
        ])

        menuBar.addSubmenu("Edit", [
            item("Undo", Selector(("undo:")), key: "z"),
            item("Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), key: "x"),
            item("Copy", #selector(NSText.copy(_:)), key: "c"),
            item("Paste", #selector(NSText.paste(_:)), key: "v"),
            item("Select All", #selector(NSText.selectAll(_:)), key: "a"),
        ])

        let ratingItems = (0...5).map { rating in
            let menuItem = item(
                rating == 0 ? "No Rating" : String(repeating: "★", count: rating),
                #selector(Window.rateAction(_:)),
                key: "\(rating)",
                modifiers: []
            )
            menuItem.tag = rating
            return menuItem
        }
        let ratingMenuItem = NSMenuItem(title: "Rating", action: nil, keyEquivalent: "")
        ratingMenuItem.submenu = NSMenu(title: "Rating", items: ratingItems)

        menuBar.addSubmenu("Photo", [
            item("Pick", #selector(Window.markPickAction(_:)), key: "p", modifiers: []),
            item("Review", #selector(Window.markReviewAction(_:)), key: "u", modifiers: []),
            item("Reject", #selector(Window.markRejectAction(_:)), key: "x", modifiers: []),
            ratingMenuItem,
            .separator(),
            item("Keep This Frame, Reject Rest of Burst", #selector(Window.keepBestOfBurstAction(_:)), key: "b", modifiers: []),
            .separator(),
            item("View Photo", #selector(Window.viewPhotoAction(_:)), key: " ", modifiers: []),
            item("Quick Look", #selector(Window.quickLookAction(_:)), key: "y"),
            item("Reveal in Finder", #selector(Window.revealInFinderAction(_:)), key: "\r"),
            .separator(),
            item("Move to Next Photo After Marking", #selector(Window.toggleAutoAdvanceAction(_:))),
        ])

        var viewItems: [NSMenuItem] = CullSessionStore.Filter.allCases.enumerated().map { index, filter in
            let menuItem = item("Show \(filter.title)", #selector(Window.filterAction(_:)), key: "\(index + 1)")
            menuItem.tag = index
            return menuItem
        }
        viewItems.append(.separator())
        viewItems.append(item("Zoom In", #selector(Window.zoomInAction(_:)), key: "+"))
        viewItems.append(item("Zoom Out", #selector(Window.zoomOutAction(_:)), key: "-"))
        viewItems.append(.separator())
        viewItems.append(item("Hide Inspector", #selector(Window.toggleInspectorPaneAction(_:)), key: "i", modifiers: [.command, .option]))
        menuBar.addSubmenu("View", viewItems)

        let windowMenu = menuBar.addSubmenu("Window", [
            item("Minimize", #selector(NSWindow.miniaturize(_:)), key: "m"),
            item("Zoom", #selector(NSWindow.zoom(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = windowMenu

        let helpMenu = menuBar.addSubmenu("Help", [
            item("Keyboard Shortcuts", #selector(Window.showKeyboardShortcutsAction(_:)), key: "/"),
        ])
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = menuBar
    }

    /// AppKit fills a submenu that holds a Clear Menu item with the recent folders it tracks.
    private func openRecentItem() -> NSMenuItem {
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        let container = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        container.submenu = recentMenu
        return container
    }

    @objc func showSettings(_ sender: Any?) {
        settingsWindowController.showWindow(nil)
    }

    private func item(
        _ title: String,
        _ action: Selector,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = [.command]
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.keyEquivalentModifierMask = modifiers
        return menuItem
    }
}

private extension NSMenu {
    convenience init(title: String, items: [NSMenuItem]) {
        self.init(title: title)
        self.items = items
    }

    @discardableResult
    func addSubmenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let submenu = NSMenu(title: title, items: items)
        let container = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        container.submenu = submenu
        addItem(container)
        return submenu
    }
}

/// Routes Open Recent and other document opens to the main window; folders are not NSDocuments.
@MainActor
final class FolderDocumentController: NSDocumentController {
    private var openFolder: (@MainActor (URL) -> Void)?

    /// The first NSDocumentController created becomes `shared`, so this must run before AppKit asks for one.
    static func install(openFolder: @escaping @MainActor (URL) -> Void) {
        let controller = FolderDocumentController()
        controller.openFolder = openFolder
    }

    override func openDocument(
        withContentsOf url: URL,
        display displayDocument: Bool,
        completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void
    ) {
        openFolder?(url)
        completionHandler(nil, false, nil)
    }
}
