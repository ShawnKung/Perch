import AppKit
import SwiftUI

@MainActor
final class DetachedGroupWindowController: NSObject, NSWindowDelegate {
    let store: Store
    let groupID: UUID
    let scope: WindowScope
    let panel: Panel
    var window: NSWindow { panel }
    private var hasPlacement = false
    private var fitting = false

    init(store: Store, groupID: UUID) {
        self.store = store
        self.groupID = groupID
        let scope = WindowScope(store: store, groupID: groupID)
        self.scope = scope
        panel = Panel.browserWindow(scope: scope, title: "")
        super.init()
        panel.title = groupName
        panel.delegate = self
        restoreFrame()
        if let selectedID = scope.selected { store.ensureTabLoaded(selectedID) }
    }

    var groupName: String {
        let name = store.tabGroups.first { $0.id == groupID }?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "未命名分组" : name
    }

    func updateTitle() {
        panel.title = groupName
        panel.level = scope.pinned ? .floating : .normal
    }

    func show(on screen: NSScreen? = nil, anchor: NSStatusBarButton? = nil, recordControl: Bool = true) {
        let point = store.settings.followMouseOnShow ? NSEvent.mouseLocation : nil
        if point == nil && !hasPlacement { panel.anchorBelow(anchor) }
        if !panel.styleMask.contains(.fullScreen),
           let screen = point.flatMap({ point in NSScreen.screens.first { $0.frame.contains(point) } })
              ?? screen ?? panel.screen ?? NSScreen.main {
            fitting = true
            panel.fitToScreen(screen, near: point)
            fitting = false
        }
        hasPlacement = true
        saveFrame()
        NSApp.activate(ignoringOtherApps: true)
        panel.showAnimated(recordControl: recordControl)
    }

    func hide() {
        panel.hideAnimated()
    }

    func toggle() {
        if panel.isVisible && !panel.isHiding {
            hide()
        } else {
            show()
        }
    }

    func closeForRemoval() {
        saveFrame()
        panel.delegate = nil
        panel.orderOut(nil)
        panel.close()
    }

    // Red close button hides the window like the main window; "关闭分组" returns the group to main.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    private var frameKey: String { "detachedWindowFrame.\(groupID.uuidString)" }
    private func restoreFrame() {
        if let frame = store.defaults.string(forKey: frameKey),
           let rect = NSRectFromString(frame) as NSRect?,
           rect.width >= panel.minSize.width, rect.height >= panel.minSize.height {
            let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(rect) }
            if visible {
                panel.setFrame(rect, display: false)
                hasPlacement = true
                return
            }
        }
        panel.center()
    }
    private func saveFrame() {
        guard !fitting, !panel.styleMask.contains(.fullScreen) else { return }
        store.defaults.set(NSStringFromRect(panel.frame), forKey: frameKey)
    }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }

    // MARK: window-scoped actions for menu shortcuts

    var selectedTabID: UUID? { scope.selected }

    var selectedBrowser: Browser? {
        guard let id = selectedTabID, store.tabs.first(where: { $0.id == id })?.isHome == false else { return nil }
        return store.cachedBrowser(for: id)
    }

    func newTab() {
        show()
        _ = store.newTabDetached(inGroup: groupID)
    }

    func closeTab() {
        guard let id = selectedTabID else { return }
        store.close(id)
    }

    func reload() {
        guard let id = selectedTabID else { return }
        if let browser = store.cachedBrowser(for: id) {
            browser.webView.reload()
        } else {
            store.reload(id)
        }
    }

    func goBack() { selectedBrowser?.goBack() }
    func goForward() { selectedBrowser?.goForward() }

    func nextTab(by offset: Int) {
        let members = scope.tabs
        guard !members.isEmpty else { return }
        let current = selectedTabID.flatMap { id in members.firstIndex { $0.id == id } } ?? 0
        let next = members[(current + offset + members.count) % members.count]
        store.selectDetachedTab(groupID: groupID, tabID: next.id)
    }

    func numberedTab(_ index: Int) {
        let members = scope.tabs
        guard members.indices.contains(index) else { return }
        store.selectDetachedTab(groupID: groupID, tabID: members[index].id)
    }

}
