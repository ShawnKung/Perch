import AppKit
import SwiftUI

struct AddressSuggestion: Identifiable {
    var title: String
    var address: String
    var bookmark: Bool
    var id: String { address }
}

struct AddressSuggestionIndex {
    private struct Entry {
        let item: AddressSuggestion
        let title: String
        let host: String
        let haystack: String
    }
    private var bookmarks: [Entry] = []
    private var visits: [Entry] = []

    init(sites: [Site], imported: [String: [BookmarkNode]], history: [Visit]) throws {
        var known = Set<String>()
        func entry(title: String, address: String, bookmark: Bool) throws -> Entry? {
            try Task.checkCancellation()
            guard let url = URLInput.parse(address, search: false),
                  known.insert(url.absoluteString).inserted else { return nil }
            return Entry(item: AddressSuggestion(title: title, address: url.absoluteString, bookmark: bookmark),
                         title: title.lowercased(), host: (url.host ?? "").lowercased(),
                         haystack: (title + " " + address).lowercased())
        }
        for site in sites {
            if let value = try entry(title: site.title, address: site.address, bookmark: true) { bookmarks.append(value) }
        }
        func collect(_ nodes: [BookmarkNode]) throws {
            for node in nodes {
                try Task.checkCancellation()
                if let children = node.children { try collect(children) }
                else if let address = node.address,
                        let value = try entry(title: node.title, address: address, bookmark: true) {
                    bookmarks.append(value)
                }
            }
        }
        for source in imported.keys.sorted() { try collect(imported[source] ?? []) }
        known.removeAll(keepingCapacity: true)
        for visit in history {
            if let value = try entry(title: visit.title, address: visit.address, bookmark: false) { visits.append(value) }
        }
    }

    func suggestions(for query: String) throws -> [AddressSuggestion] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return [] }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        func best(_ entries: [Entry], limit: Int, excluding: Set<String> = []) throws -> [AddressSuggestion] {
            var result: [(item: AddressSuggestion, score: Int)] = []
            for (offset, entry) in entries.enumerated() {
                if offset % 128 == 0 { try Task.checkCancellation() }
                guard !excluding.contains(entry.item.address),
                      words.allSatisfy({ entry.haystack.contains($0) }) else { continue }
                let score = (entry.title.hasPrefix(text) ? 4 : 0) + (entry.host.hasPrefix(text) ? 4 : 0)
                // Keep only the best eight; equal scores retain source order (recent history first).
                let position = result.firstIndex { $0.score < score } ?? result.count
                if position < limit {
                    result.insert((entry.item, score), at: position)
                    if result.count > limit { result.removeLast() }
                }
            }
            return result.map(\.item)
        }
        let result = try best(bookmarks, limit: 8)
        return result.count == 8 ? result : result + (try best(visits, limit: 8 - result.count, excluding: Set(result.map(\.address))))
    }
}

// Parsing and matching run on the actor's executor, never on the UI thread.
actor AddressSuggestionSearch {
    private var revision: Int?
    private var index: AddressSuggestionIndex?
    func suggestions(for query: String, revision: Int, sites: [Site],
                     imported: [String: [BookmarkNode]], history: [Visit]) throws -> [AddressSuggestion] {
        try Task.checkCancellation()
        if self.revision != revision {
            let updated = try AddressSuggestionIndex(sites: sites, imported: imported, history: history)
            try Task.checkCancellation()
            index = updated
            self.revision = revision
        }
        return try index?.suggestions(for: query) ?? []
    }
}

extension Store {
    func suggestions(for query: String) async throws -> [AddressSuggestion] {
        try await addressSuggestionSearch.suggestions(for: query, revision: suggestionRevision,
            sites: sites, imported: importedBookmarks, history: history)
    }
}

extension View {
    func toolbarAddressVisibility(_ visible: Bool) -> some View {
        frame(width: visible ? nil : 0)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}

struct AddressTextField: NSViewRepresentable {
    @ObservedObject private var theme = PerchTheme.shared
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    var focusShortcut = true
    var visible = true
    var ownerTab: UUID?
    var focusRequest: UUID?
    var selectRequest: UUID?
    var canFocus: (UUID) -> Bool = { _ in true }
    var focusedRequest: () -> Void = {}
    let changed: () -> Void
    let command: (String) -> Bool
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Field: NSTextField {
        var ownerTab: UUID?
        var attached: (() -> Void)?
        var selectsAddressOnClick = false
        var savedSelection: NSRange?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            selectsAddressOnClick || super.acceptsFirstMouse(for: event)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attached?()
            DispatchQueue.main.async { [weak self] in
                guard let self, let panel = self.window as? Panel else { return }
                panel.restoreCurrentTabFocus()
            }
        }
        func clearStoredSelectionStyling(_ editor: NSTextView) {
            guard let storage = editor.textStorage, storage.length > 0 else { return }
            storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
        }
        /// 聚焦时优先复用上次的非空选区，否则全选。
        func applyPreferredSelection() {
            guard let editor = currentEditor() as? NSTextView else { return }
            let length = (editor.string as NSString).length
            if let saved = savedSelection, saved.length > 0, saved.location >= 0,
               saved.location + saved.length <= length {
                editor.setSelectedRange(saved)
            } else {
                let all = NSRange(location: 0, length: length)
                editor.setSelectedRange(all)
                savedSelection = all
            }
        }
    }
    func makeNSView(context: Context) -> NSTextField {
        let field = Field()
        field.ownerTab = ownerTab
        field.selectsAddressOnClick = focusShortcut
        field.attached = { [weak coordinator = context.coordinator, weak field] in
            if let field { coordinator?.requestFocus(field) }
        }
        field.isBordered = false; field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.placeholderString = placeholder
        field.identifier = NSUserInterfaceItemIdentifier(focusShortcut ? "toolbarAddress" : "homeAddress")
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("网址")
        if focusShortcut {
            context.coordinator.observer = NotificationCenter.default.addObserver(forName: .focusAddress, object: nil, queue: .main) {
                [weak field] notification in
                guard let field, !field.isHidden, let window = field.window,
                      window === ((notification.object as? NSWindow) ?? NSApp.keyWindow) else { return }
                field.window?.makeFirstResponder(field)
                field.selectText(nil)
                if let editor = field.currentEditor() as? NSTextView {
                    field.savedSelection = NSRange(location: 0, length: (editor.string as NSString).length)
                }
            }
        }
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        (field as? Field)?.ownerTab = ownerTab
        if !visible, field.currentEditor() != nil { field.window?.makeFirstResponder(nil) }
        field.isHidden = !visible
        guard visible else { return }
        context.coordinator.requestFocus(field)
        // State redraws must not replace the input method's uncommitted text.
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        if field.stringValue != text {
            field.stringValue = text
            if field.currentEditor() == nil { (field as? Field)?.savedSelection = nil }
        }
        if let request = selectRequest, context.coordinator.lastSelectRequest != request,
           field.currentEditor() != nil {
            context.coordinator.lastSelectRequest = request
            field.selectText(nil)
            if let editor = field.currentEditor() as? NSTextView {
                (field as? Field)?.savedSelection = NSRange(location: 0, length: (editor.string as NSString).length)
            }
        }
        context.coordinator.syncDisplay(field)
        (field.window as? Panel)?.restorePendingSelection(for: field)
    }
    class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AddressTextField
        var observer: NSObjectProtocol?
        var selectionObserver: NSObjectProtocol?
        var lastSelectRequest: UUID?
        var lastDisplay: (text: String, selection: NSRange?)?
        init(_ parent: AddressTextField) { self.parent = parent }
        func requestFocus(_ field: NSTextField) {
            guard let request = parent.focusRequest else { return }
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, !field.isHidden, self.parent.focusRequest == request,
                      self.parent.canFocus(request), let window = field.window,
                      window.makeFirstResponder(field) else { return }
                if let address = field as? Field {
                    address.applyPreferredSelection()
                } else {
                    field.selectText(nil)
                }
                self.parent.focusedRequest()
            }
        }
        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        }
        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.focused = true
            guard let field = notification.object as? Field,
                  let editor = field.currentEditor() as? NSTextView else { return }
            field.clearStoredSelectionStyling(editor)
            if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
            selectionObserver = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification, object: editor, queue: .main
            ) { [weak field] _ in
                guard let field, let editor = field.currentEditor() as? NSTextView,
                      !editor.hasMarkedText() else { return }
                field.savedSelection = editor.selectedRange()
            }
            field.applyPreferredSelection()
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            parent.focused = false
            if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
            selectionObserver = nil
            if let field = notification.object as? Field {
                if let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() {
                    field.savedSelection = editor.selectedRange()
                }
                syncDisplay(field, force: true)
            }
        }
        /// 失焦时用浅灰背景保留上次选区；编辑中由系统 field editor 绘制选区。
        func syncDisplay(_ field: NSTextField, force: Bool = false) {
            guard let field = field as? Field, field.currentEditor() == nil else { return }
            let text = field.stringValue
            var selection: NSRange?
            if let saved = field.savedSelection, saved.length > 0 {
                let ns = text as NSString
                let start = max(0, min(saved.location, ns.length))
                let length = max(0, min(saved.length, ns.length - start))
                if length > 0 { selection = NSRange(location: start, length: length) }
            }
            if !force, let last = lastDisplay, last.text == text, last.selection == selection { return }
            lastDisplay = (text, selection)
            guard !text.isEmpty else {
                field.stringValue = ""
                return
            }
            let style = PerchTheme.shared.selection
            let attr = NSMutableAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: style.ink
            ])
            if let selection {
                attr.addAttribute(.backgroundColor,
                                  value: style.paper.blended(withFraction: 0.24, of: style.accent) ?? style.accent,
                                  range: selection)
            }
            field.attributedStringValue = attr
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            (field.window as? Panel)?.cancelPendingFieldSelection()
            parent.text = field.currentEditor()?.string ?? field.stringValue; parent.changed()
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                let selection = textView.selectedRange()
                if selection.length > 0 {
                    (control.window as? Panel)?.cancelPendingFieldSelection()
                    let caret = NSRange(location: NSMaxRange(selection), length: 0)
                    textView.setSelectedRange(caret)
                    textView.scrollRangeToVisible(caret)
                }
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)), parent.text != textView.string {
                parent.text = textView.string
                parent.changed()
            }
            return parent.command(NSStringFromSelector(commandSelector))
        }
    }
}

struct AddressEntry: View {
    private struct RowItem: Identifiable {
        let index: Int
        let item: AddressSuggestion
        var id: String { item.id }
    }
    @ObservedObject private var theme = PerchTheme.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let store: Store
    var currentAddress = ""
    var focusShortcut = true
    var homeTab: UUID?
    let visible: Bool
    private let ownerTab: UUID?
    private let focusRequest: UUID?
    @State private var suggestionRevision: Int
    private let onFocusChange: (Bool) -> Void
    @State private var text = ""
    @State private var focused = false
    @State private var editing = false
    @State private var selectionRequest: UUID?
    @State private var selected = -1
    @State private var hovered = -1
    @State private var items: [AddressSuggestion] = []
    private let rowHeight: CGFloat = 44
    private let headerHeight: CGFloat = 24
    private let listPadding: CGFloat = 6
    private let maxListHeight: CGFloat = 328
    private let footerHeight: CGFloat = 30
    private struct Request: Hashable {
        let text: String
        let revision: Int
        let active: Bool
    }
    init(store: Store, currentAddress: String = "", focusShortcut: Bool = true, homeTab: UUID? = nil,
         ownerTab: UUID? = nil, visible: Bool = true, onFocusChange: @escaping (Bool) -> Void = { _ in }) {
        self.store = store; self.currentAddress = currentAddress
        self.focusShortcut = focusShortcut; self.homeTab = homeTab
        self.visible = visible
        self.ownerTab = ownerTab ?? homeTab ?? store.selected
        focusRequest = visible && focusShortcut && store.pendingAddressFocus == self.ownerTab ? store.pendingAddressFocus : nil
        _suggestionRevision = State(initialValue: store.suggestionRevision)
        self.onFocusChange = onFocusChange
    }
    private var request: Request { Request(text: text, revision: suggestionRevision, active: focused && editing) }
    private var showsSuggestions: Bool { focused && editing && !items.isEmpty }
    private var words: [String] {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(whereSeparator: \.isWhitespace).map(String.init)
    }
    private var bookmarkRows: [RowItem] {
        items.enumerated().compactMap { offset, item in
            item.bookmark ? RowItem(index: offset, item: item) : nil
        }
    }
    private var historyRows: [RowItem] {
        items.enumerated().compactMap { offset, item in
            item.bookmark ? nil : RowItem(index: offset, item: item)
        }
    }
    private var groupCount: Int {
        (bookmarkRows.isEmpty ? 0 : 1) + (historyRows.isEmpty ? 0 : 1)
    }
    private var contentHeight: CGFloat {
        listPadding * 2 + CGFloat(items.count) * rowHeight + CGFloat(groupCount) * headerHeight
    }
    private var listHeight: CGFloat { min(contentHeight, maxListHeight) }
    var body: some View {
        AddressTextField(text: $text, focused: $focused, placeholder: "输入网址或搜索", focusShortcut: focusShortcut,
                         visible: visible,
                         ownerTab: ownerTab,
                         focusRequest: focusRequest,
                         selectRequest: selectionRequest,
                         canFocus: { id in store.pendingAddressFocus == id && store.isPageVisible(id) &&
                             !store.tabs.contains(where: { $0.id == id && $0.isChat }) },
                         focusedRequest: { store.pendingAddressFocus = nil },
                         changed: {
                             if let homeTab { store.homeAddressDrafts[homeTab, default: [:]][focusShortcut] = text }
                             editing = true; selected = -1; hovered = -1
                             if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items = [] }
                         }, command: handle)
            .frame(height: 22).padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 2)
            .overlay(alignment: .topLeading) {
                if showsSuggestions {
                    suggestionPanel
                        .offset(y: 30)
                        .transition(.opacity.combined(with: .scale(scale: 0.992, anchor: .top)))
                }
            }
            .animation(reduceMotion ? nil : showsSuggestions ? .easeOut(duration: 0.16) : .easeIn(duration: 0.14),
                       value: showsSuggestions)
            .onAppear { text = homeTab.flatMap { store.homeAddressDrafts[$0]?[focusShortcut] } ?? currentAddress }
            .onChange(of: currentAddress) { value in
                // 已提交的地址与未输入草稿时，页面最终地址始终回显（与浏览器一致）。
                guard !focused || !editing else { return }
                text = value
                editing = false; selected = -1; hovered = -1
            }
            .onChange(of: focused) { value in
                onFocusChange(value)
                if !value { dismissSuggestions() }
            }
            .onReceive(store.$suggestionRevision) { suggestionRevision = $0 }
            .task(id: request) {
                let pending = request
                selected = -1; hovered = -1
                guard pending.active, !pending.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    items = []
                    return
                }
                do {
                    let result = try await store.suggestions(for: pending.text)
                    try Task.checkCancellation()
                    guard request == pending else { return }
                    selected = -1; hovered = -1; items = result
                } catch { /* A new query or dismissal cancels the previous search. */ }
            }
    }

    private var suggestionPanel: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        if !bookmarkRows.isEmpty {
                            groupHeader("书签")
                            ForEach(bookmarkRows) { entry in
                                row(entry.item, index: entry.index)
                            }
                        }
                        if !historyRows.isEmpty {
                            groupHeader("历史记录")
                            ForEach(historyRows) { entry in
                                row(entry.item, index: entry.index)
                            }
                        }
                    }
                    .padding(.vertical, listPadding)
                }
                .frame(height: listHeight)
                .mask {
                    if contentHeight > maxListHeight {
                        LinearGradient(stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 1 - 20 / maxListHeight),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    } else {
                        Color.black
                    }
                }
                .onChange(of: selected) { value in
                    guard value >= 0, items.indices.contains(value) else { return }
                    if reduceMotion { proxy.scrollTo(value, anchor: nil) } else {
                        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(value, anchor: nil) }
                    }
                }
            }
            footer
        }
        // macOS 26 放在 Capsule 背景的工具栏里时，先铺底色再 clipShape 会把面板误画成胶囊玻璃底；
        // 直接以圆角矩形作为背景形状，边框与阴影才能保持面板原本的圆角。
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Style.paper))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Style.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 8)
        .accessibilityElement(children: .contain)
    }

    private func groupHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Style.muted.opacity(0.82))
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: headerHeight)
            .padding(.horizontal, listPadding + 8)
    }

    private func row(_ item: AddressSuggestion, index: Int) -> some View {
        let isSelected = index == selected
        let isHovered = index == hovered
        let background = isSelected ? Style.mint : (isHovered ? Style.hover : Color.clear)
        let markBackground = isSelected ? Style.accent.opacity(0.16) : Style.mint.opacity(0.7)
        let parts = splitAddress(item.address)
        let title = item.title.isEmpty ? item.address : item.title
        return Button { navigate(item.address) } label: {
            HStack(spacing: 10) {
                icon(item, selected: isSelected)
                VStack(alignment: .leading, spacing: 1) {
                    Text(highlighted(title, size: 12.5, weight: .medium, color: Style.ink,
                                     markBackground: markBackground))
                        .lineLimit(1)
                    Text(urlText(origin: parts.origin, rest: parts.rest, markBackground: markBackground))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                keycap("↵", tint: Style.accent, border: Style.accent.opacity(0.3))
                    .opacity(isSelected ? 0.85 : 0)
                    .offset(x: isSelected ? 0 : -2)
            }
            .padding(.horizontal, 9)
            .frame(height: rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(background))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, listPadding)
        .onHover { inside in
            if inside { hovered = index }
            else if hovered == index { hovered = -1 }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isSelected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .id(index)
    }

    @ViewBuilder private func icon(_ item: AddressSuggestion, selected: Bool) -> some View {
        ZStack {
            if let image = store.cachedFavicon(item.address) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else if item.bookmark {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Style.accent.opacity(0.18) : Style.mint.opacity(0.62))
                    .overlay {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Style.accent)
                    }
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Style.accent.opacity(0.10) : Style.hover.opacity(0.8))
                    .overlay {
                        Image(systemName: "clock")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(selected ? Style.accent : Style.muted)
                    }
            }
        }
        .frame(width: 26, height: 26)
    }

    private func highlighted(_ text: String, size: CGFloat, weight: Font.Weight, color: Color,
                             markBackground: Color) -> AttributedString {
        var base = AttributeContainer()
        base.font = .system(size: size, weight: weight)
        base.foregroundColor = color
        var mark = AttributeContainer()
        mark.font = .system(size: size, weight: .semibold)
        mark.foregroundColor = Style.accent
        mark.backgroundColor = markBackground
        let matchWords = words
        guard !matchWords.isEmpty,
              let regex = try? NSRegularExpression(
                  pattern: matchWords.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|"),
                  options: [.caseInsensitive]) else {
            return AttributedString(text, attributes: base)
        }
        let source = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return AttributedString(text, attributes: base) }
        var result = AttributedString()
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                result.append(AttributedString(source.substring(with: NSRange(location: cursor,
                                                                           length: match.range.location - cursor)),
                                               attributes: base))
            }
            result.append(AttributedString(source.substring(with: match.range), attributes: mark))
            cursor = NSMaxRange(match.range)
        }
        if cursor < source.length {
            result.append(AttributedString(source.substring(from: cursor), attributes: base))
        }
        return result
    }

    private func urlText(origin: String, rest: String, markBackground: Color) -> AttributedString {
        var result = highlighted(origin, size: 10.5, weight: .semibold, color: Style.muted,
                                 markBackground: markBackground)
        if !rest.isEmpty {
            result.append(highlighted(rest, size: 10.5, weight: .regular, color: Style.muted,
                                      markBackground: markBackground))
        }
        return result
    }

    private func splitAddress(_ address: String) -> (origin: String, rest: String) {
        guard let scheme = address.range(of: "://") else { return (address, "") }
        let authority = address[scheme.upperBound...]
        guard let cut = authority.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) else {
            return (address, "")
        }
        let rest = String(address[cut...])
        return (String(address[..<cut]), rest.removingPercentEncoding ?? rest)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            hint(keys: ["↑", "↓"], label: "选择")
            hint(keys: ["↵"], label: "打开")
            hint(keys: ["esc"], label: "关闭")
            Spacer(minLength: 0)
            Text("书签优先 · 历史补足")
                .font(.system(size: 10.5))
                .foregroundStyle(Style.muted.opacity(0.85))
        }
        .padding(.horizontal, 12)
        .frame(height: footerHeight)
        .overlay(alignment: .top) {
            Rectangle().fill(Style.line.opacity(0.72)).frame(height: 1)
        }
    }
    private func hint(keys: [String], label: String) -> some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in keycap(key) }
            Text(label).font(.system(size: 10.5)).foregroundStyle(Style.muted)
        }
    }
    private func keycap(_ text: String, tint: Color = Style.muted, border: Color = Style.line) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            .foregroundStyle(tint)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 15)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Style.paper))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(border, lineWidth: 1))
    }

    private func handle(_ command: String) -> Bool {
        switch command {
        case "moveDown:":
            guard !items.isEmpty else { return false }; selected = min(selected + 1, items.count - 1); return true
        case "moveUp:":
            guard !items.isEmpty else { return false }; selected = max(selected - 1, -1); return true
        case "cancelOperation:":
            if showsSuggestions {
                dismissSuggestions()
            } else if text == currentAddress, !editing {
                NSApp.keyWindow?.makeFirstResponder(nil)
            } else {
                text = currentAddress
                editing = false; selected = -1; hovered = -1; items = []
                selectionRequest = UUID()
            }
            return true
        case "insertNewline:":
            navigate(items.indices.contains(selected) ? items[selected].address : text); return true
        default: return false
        }
    }
    private func dismissSuggestions() {
        editing = false; selected = -1; hovered = -1; items = []
    }
    private func navigate(_ address: String) {
        dismissSuggestions()
        store.navigate(address, tabID: ownerTab)
    }
}
