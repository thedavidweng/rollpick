import AppKit
import Quartz

final class QuickLookPreviewer: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    nonisolated(unsafe) private var currentItems: [URL] = []
    nonisolated(unsafe) private var keyMonitor: Any?

    @MainActor var isVisible: Bool {
        QLPreviewPanel.shared()?.isVisible == true
    }

    @MainActor func toggle(items: [URL], selectedIndex: Int) {
        guard !items.isEmpty else {
            return
        }
        if let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.close()
            return
        }
        currentItems = items
        installKeyMonitor()
        guard let panel = QLPreviewPanel.shared() else {
            return
        }
        panel.dataSource = self
        panel.delegate = self
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
        panel.currentPreviewItemIndex = max(0, min(selectedIndex, items.count - 1))
        panel.refreshCurrentPreviewItem()
        if !panel.styleMask.contains(.fullScreen) {
            panel.toggleFullScreen(nil)
        }
    }

    @MainActor func close() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else {
            return
        }
        panel.close()
    }

    @MainActor func update(items: [URL], selectedIndex: Int) {
        guard let panel = QLPreviewPanel.shared(), panel.isVisible else {
            return
        }
        currentItems = items
        panel.reloadData()
        if !items.isEmpty {
            panel.currentPreviewItemIndex = max(0, min(selectedIndex, items.count - 1))
            panel.refreshCurrentPreviewItem()
        }
    }

    @MainActor private func installKeyMonitor() {
        guard keyMonitor == nil else {
            return
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let panel = QLPreviewPanel.shared(), panel.isVisible else {
                return event
            }
            if event.keyCode == 53 {
                panel.close()
                return nil
            }
            return event
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        currentItems.count
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        currentItems[index] as NSURL
    }
}
