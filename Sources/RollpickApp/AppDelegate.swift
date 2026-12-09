import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        installMenuBar()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = MainWindowController()
        mainWindowController = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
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

    @objc func filterMenuAction(_ sender: NSMenuItem) {
        mainWindowController?.selectFilter(index: sender.tag)
    }

    @objc func toggleInspectorMenuAction(_ sender: Any?) {
        mainWindowController?.toggleInspector()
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

        NSApp.mainMenu = menuBar
    }

    private func presentError(_ error: any Error, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .critical
        alert.runModal()
    }
}
