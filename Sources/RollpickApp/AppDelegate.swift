import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var pendingFolderURL: URL?

    func applicationWillFinishLaunching(_ notification: Notification) {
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

    @objc func openFolderMenuAction(_ sender: Any?) {
        mainWindowController?.chooseFolder()
    }

    @objc func scanMenuAction(_ sender: Any?) {
        mainWindowController?.runAICull()
    }

    @objc func applyMenuAction(_ sender: Any?) {
        mainWindowController?.presentApplySheet()
    }

    @objc func loadRubricMenuAction(_ sender: Any?) {
        mainWindowController?.chooseCustomRubric()
    }

    @objc func resetRubricMenuAction(_ sender: Any?) {
        mainWindowController?.resetToDefaultRubric()
    }

    @objc func keyboardShortcutsMenuAction(_ sender: Any?) {
        mainWindowController?.presentKeyboardShortcuts()
    }

    @objc func filterMenuAction(_ sender: NSMenuItem) {
        mainWindowController?.selectFilter(index: sender.tag)
    }

    @objc func toggleInspectorMenuAction(_ sender: Any?) {
        mainWindowController?.toggleInspector()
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

    private func installMenuBar() {
        let menuBar = NSMenu()

        let applicationItem = NSMenuItem()
        menuBar.addItem(applicationItem)
        let applicationMenu = NSMenu(title: "Rollpick")
        applicationMenu.addItem(withTitle: "About Rollpick", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "Quit Rollpick", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        applicationItem.submenu = applicationMenu

        let fileItem = NSMenuItem()
        menuBar.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        let openItem = fileMenu.addItem(
            withTitle: "Open Folder…",
            action: #selector(openFolderMenuAction(_:)),
            keyEquivalent: "o"
        )
        openItem.target = self
        let scanItem = fileMenu.addItem(
            withTitle: "Scan with Gemini",
            action: #selector(scanMenuAction(_:)),
            keyEquivalent: "r"
        )
        scanItem.target = self
        fileMenu.addItem(.separator())
        let loadRubricItem = fileMenu.addItem(
            withTitle: "Load Rubric JSON…",
            action: #selector(loadRubricMenuAction(_:)),
            keyEquivalent: "R"
        )
        loadRubricItem.keyEquivalentModifierMask = [.command, .shift]
        loadRubricItem.target = self
        let resetRubricItem = fileMenu.addItem(
            withTitle: "Reset to Default Rubric",
            action: #selector(resetRubricMenuAction(_:)),
            keyEquivalent: ""
        )
        resetRubricItem.target = self
        fileMenu.addItem(.separator())
        let applyItem = NSMenuItem(
            title: "Apply Outputs…",
            action: #selector(applyMenuAction(_:)),
            keyEquivalent: "A"
        )
        applyItem.keyEquivalentModifierMask = [.command, .shift]
        applyItem.target = self
        fileMenu.addItem(applyItem)
        fileItem.submenu = fileMenu

        let viewItem = NSMenuItem()
        menuBar.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        for (index, filter) in CullSessionStore.Filter.allCases.enumerated() {
            let item = viewMenu.addItem(
                withTitle: "Filter \(filter.title)",
                action: #selector(filterMenuAction(_:)),
                keyEquivalent: String(index + 1)
            )
            item.target = self
            item.tag = index
        }
        viewMenu.addItem(.separator())
        let inspectorItem = viewMenu.addItem(
            withTitle: "Toggle Inspector",
            action: #selector(toggleInspectorMenuAction(_:)),
            keyEquivalent: "i"
        )
        inspectorItem.keyEquivalentModifierMask = [.command, .option]
        inspectorItem.target = self
        viewItem.submenu = viewMenu

        let windowItem = NSMenuItem()
        menuBar.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.zoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        let helpItem = NSMenuItem()
        menuBar.addItem(helpItem)
        let helpMenu = NSMenu(title: "Help")
        let shortcutsItem = helpMenu.addItem(
            withTitle: "Keyboard Shortcuts",
            action: #selector(keyboardShortcutsMenuAction(_:)),
            keyEquivalent: "?"
        )
        shortcutsItem.target = self
        helpItem.submenu = helpMenu
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = menuBar
    }
}
