import Foundation

// Projects Store state for one window. The main window (groupID == nil) and each detached
// group window share the same UI, differing only in which tabs they show and select.
@MainActor
final class WindowScope {
    let store: Store
    let groupID: UUID?

    init(store: Store, groupID: UUID? = nil) {
        self.store = store
        self.groupID = groupID
    }

    var isMain: Bool { groupID == nil }
    var pageID: UUID { selected ?? groupID ?? AIController.homeID }
    var pinned: Bool {
        guard let groupID else { return store.pinned }
        return store.tabGroups.first { $0.id == groupID }?.windowPinned == true
    }
    func togglePin() { store.setWindowPinned(!pinned, groupID: groupID) }

    var tabs: [Tab] {
        if let groupID { return store.tabs.filter { $0.groupID == groupID } }
        return store.activeWorkspaceTabs
    }

    var groups: [TabGroup] {
        if groupID != nil { return [] }
        return store.mainTabGroups
    }

    var selected: UUID? {
        if let groupID { return store.activeTab(forTabGroup: groupID)?.id }
        return store.selected
    }

    var isChatPage: Bool { tabs.first { $0.id == selected }?.isChat == true }
    var aiVisible: Bool { store.aiVisible(for: selected ?? groupID) }
    func setAIVisible(_ visible: Bool) {
        if let groupID, selected == nil, visible {
            if let id = store.newTabDetached(inGroup: groupID) { store.setAIVisible(true, tabID: id) }
        } else { store.setAIVisible(visible, tabID: selected) }
    }

    func canMove(_ id: UUID, to insertion: Int) -> Bool {
        if isMain { return store.canMove(id, to: insertion) }
        let members = tabs
        return (0...members.count).contains(insertion) && members.contains { $0.id == id }
    }

    func move(_ id: UUID, to insertion: Int) {
        if let groupID { store.moveDetachedTab(id, in: groupID, to: insertion) }
        else { store.move(id, to: insertion) }
    }

    var rows: [TabListRow] {
        if groupID != nil {
            return TabListRow.rows(tabs: tabs, groups: [], selected: selected)
        }
        return store.tabRows
    }

    func activate(_ id: UUID) {
        if let groupID {
            store.selectDetachedTab(groupID: groupID, tabID: id, userInitiated: true)
        } else {
            store.activate(id, userInitiated: true)
        }
    }

    func newTab(after: UUID? = nil) {
        if let groupID {
            _ = store.newTabDetached(inGroup: groupID, after: after)
        } else {
            store.newTab(after: after)
        }
    }

    func duplicate(_ tab: Tab, after id: UUID) {
        store.newTab(address: tab.address, title: tab.title, after: id, customTitle: tab.customTitle)
    }
}
