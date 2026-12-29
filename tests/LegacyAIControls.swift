import SwiftUI
import AppKit

// Legacy native controls are retained only for existing self-checks.
final class AIReasoningTextView: NSTextView {
    override func scrollWheel(with event: NSEvent) {
        enclosingScrollView?.scrollWheel(with: event)
    }
}

final class AIReasoningScrollView: NSScrollView {
    let editor = AIReasoningTextView()
    var active = false
    private(set) var followsBottom = false
    private var applyingLayout = false
    private var scrollMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor); self.scrollMonitor = nil }
        guard window != nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.window, !self.isHiddenOrHasHiddenAncestor,
                  abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return event }
            let screenPoint = NSEvent.mouseLocation
            let number = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
            guard number == window.windowNumber else { return event }
            let point = window.convertPoint(fromScreen: screenPoint)
            guard let content = window.contentView,
                  let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else {
                return event
            }
            let hitRect = self.bounds.intersection(self.visibleRect)
            if hitRect.contains(self.convert(point, from: nil)),
               hit === self || hit.isDescendant(of: self) {
                self.scrollWheel(with: event)
                return nil
            }
            // A trackpad gesture can retain its original target after the pointer moves away.
            if let eventWindow = event.window, eventWindow !== window { return event }
            let originalPoint = event.window == nil
                ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
            guard hitRect.contains(self.convert(originalPoint, from: nil)) else { return event }
            var parent = self.superview
            while let view = parent {
                if let scroll = view as? NSScrollView,
                   hit === scroll || hit.isDescendant(of: scroll),
                   scroll.bounds.intersection(scroll.visibleRect).contains(scroll.convert(point, from: nil)) {
                    NotificationCenter.default.post(name: .aiChatUserScroll, object: scroll)
                    scroll.scrollAIWheelContents(with: event)
                    return nil
                }
                parent = view.superview
            }
            return event
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false; hasVerticalScroller = true; autohidesScrollers = true
        useTransientScrollers()
        editor.isEditable = false; editor.isSelectable = true; editor.isRichText = false
        editor.drawsBackground = false; editor.font = .systemFont(ofSize: 12)
        editor.textColor = NSColor(Style.muted)
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.textContainer?.widthTracksTextView = false
        editor.setAccessibilityLabel("思考内容")
        documentView = editor
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: contentView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        NotificationCenter.default.removeObserver(self)
    }

    var bottom: CGFloat { max(0, editor.frame.height - contentSize.height) }
    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else {
            super.scrollWheel(with: event); return
        }
        followsBottom = false
        scrollAIWheelContents(with: event)
        scrolled()
    }
    @objc private func scrolled() {
        guard !applyingLayout else { return }
        followsBottom = bottom - contentView.bounds.minY <= 4
    }
    func update(text: String, active: Bool) {
        self.active = active
        if editor.string != text {
            if editor.string.isEmpty { followsBottom = active }
            let selection = editor.selectedRange()
            let origin = contentView.bounds.origin
            applyingLayout = true
            editor.string = text
            let count = (text as NSString).length
            let start = min(selection.location, count)
            editor.setSelectedRange(NSRange(location: start, length: min(selection.length, count - start)))
            contentView.scroll(to: origin)
            applyingLayout = false
        }
        needsLayout = true
    }
    func textHeight(width: CGFloat) -> CGFloat {
        guard let container = editor.textContainer, let manager = editor.layoutManager else { return 20 }
        container.containerSize = NSSize(width: max(1, width), height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height) + 2
    }
    override func layout() {
        guard !applyingLayout else { return }
        applyingLayout = true
        defer { applyingLayout = false }
        let origin = contentView.bounds.origin
        super.layout()
        let height = max(contentSize.height, textHeight(width: contentSize.width))
        editor.setFrameSize(NSSize(width: contentSize.width, height: height))
        contentView.scroll(to: NSPoint(x: 0, y: active && followsBottom ? bottom : min(bottom, max(0, origin.y))))
        reflectScrolledClipView(contentView)
    }
}

struct AIReasoningText: NSViewRepresentable {
    @ObservedObject private var theme = PerchTheme.shared
    let text: String
    let active: Bool
    final class Container: NSView {
        let scroll = AIReasoningScrollView(frame: .zero)
        override init(frame: NSRect) {
            super.init(frame: frame)
            addSubview(scroll)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() {
            super.layout()
            scroll.frame = bounds
            scroll.layoutSubtreeIfNeeded()
        }
    }
    func makeNSView(context: Context) -> Container { Container(frame: .zero) }
    func updateNSView(_ view: Container, context: Context) {
        if view.scroll.editor.font?.pointSize != CGFloat(theme.chatDetailFontSize) {
            view.scroll.editor.font = .systemFont(ofSize: theme.chatDetailFontSize)
        }
        view.scroll.update(text: text, active: active)
        view.needsLayout = true
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Container, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        return CGSize(width: width, height: min(220, nsView.scroll.textHeight(width: width)))
    }
}

struct AIReasoningView: View {
    @ObservedObject private var theme = PerchTheme.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    var phase: AIResponsePhase?
    var hasBody = false
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AIActivityHeader(title: phase?.title ?? "思考过程", symbol: "brain", expanded: $expanded,
                             active: phase != nil, expandable: !text.isEmpty)
            if expanded && !text.isEmpty {
            AIReasoningText(text: text, active: phase != nil)
                .frame(maxHeight: 220)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: expanded)
        .onAppear { expanded = !hasBody && phase == .thinking && !text.isEmpty }
        .onChange(of: phase) { if !hasBody && $0 == .thinking && !text.isEmpty { expanded = true } }
        .onChange(of: text.isEmpty) { if !hasBody && !$0 && phase == .thinking { expanded = true } }
        .onChange(of: hasBody) { if $0 { expanded = false } }
    }
}

final class AIComposerTextView: NSTextView {
    var pasteboard = NSPasteboard.general
    var pasteImage: ((NSPasteboard) -> Bool)?
    var returnKey: ((NSEvent) -> Bool)?
    var showsPlaceholder: Bool { string.isEmpty && !hasMarkedText() }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if showsPlaceholder {
            NSAttributedString(string: "输入问题，/ 调用指令，@ 引用标签页或图片", attributes: [
                .font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(Style.muted)
            ]).draw(at: NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 5),
                               y: textContainerInset.height))
        }
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }
    override func unmarkText() {
        super.unmarkText()
        needsDisplay = true
    }
    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
    override func keyDown(with event: NSEvent) {
        if isEditable, !hasMarkedText(), [36, 76].contains(event.keyCode), returnKey?(event) == true { return }
        super.keyDown(with: event)
    }
    override func paste(_ sender: Any?) {
        if isEditable, pasteImage?(pasteboard) == true { return }
        super.paste(sender)
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable, NSImage.canInit(with: pasteboard) { return true }
        return super.validateUserInterfaceItem(item)
    }
}

struct AIComposerInput: NSViewRepresentable {
    @ObservedObject private var theme = PerchTheme.shared
    @Binding var text: String
    let enabled: Bool
    let mentionChanged: (NSRange?, String) -> Void
    let mentionCommand: (Selector) -> Bool
    var pasteImage: (NSPasteboard) -> Bool = { _ in false }
    var focusRequest: UUID?
    var cancel: () -> Bool = { false }
    var sendWithCommand = false
    var send: () -> Void = {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let editor = AIComposerTextView()
        editor.isRichText = false; editor.drawsBackground = false
        editor.font = .systemFont(ofSize: theme.chatFontSize); editor.textColor = NSColor(Style.ink)
        editor.textContainerInset = NSSize(width: 0, height: 8)
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        editor.pasteImage = { [weak coordinator = context.coordinator] board in coordinator?.parent.pasteImage(board) ?? false }
        editor.returnKey = { [weak coordinator = context.coordinator, weak editor] event in
            guard let coordinator, let editor else { return false }
            return coordinator.handleReturn(event, editor: editor)
        }
        editor.setAccessibilityLabel("向 AI 提问，输入 @ 引用标签页")
        scroll.documentView = editor; scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.useTransientScrollers()
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? NSTextView else { return }
        if editor.font?.pointSize != CGFloat(theme.chatFontSize) {
            editor.font = .systemFont(ofSize: theme.chatFontSize)
            editor.needsDisplay = true
        }
        editor.isEditable = enabled
        editor.setFrameSize(NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, editor.frame.height)))
        if let focusRequest, context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak editor] in
                guard let editor, editor.isEditable else { return }
                editor.window?.makeFirstResponder(editor)
                editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            }
        }
        if !editor.hasMarkedText(), editor.string != text {
            let cursor = editor.string.isEmpty ? (text as NSString).length : editor.selectedRange().location
            context.coordinator.updating = true
            editor.string = text
            editor.needsDisplay = true
            editor.setSelectedRange(NSRange(location: min(cursor, (text as NSString).length), length: 0))
            context.coordinator.updating = false
            DispatchQueue.main.async { [weak editor, weak coordinator = context.coordinator] in
                if let editor { coordinator?.updateMention(editor) }
            }
        }
    }
    class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AIComposerInput
        var updating = false
        var focusRequest: UUID?
        init(_ parent: AIComposerInput) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard !updating, let editor = notification.object as? NSTextView, !editor.hasMarkedText() else { return }
            parent.text = editor.string
            updateMention(editor)
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let editor = notification.object as? NSTextView else { return }
            updateMention(editor)
        }
        func updateMention(_ editor: NSTextView) {
            guard !editor.hasMarkedText() else { return }
            let string = editor.string as NSString
            let caret = min(editor.selectedRange().location, string.length)
            let prefix = string.substring(to: caret) as NSString
            let range = prefix.range(of: "@", options: .backwards)
            if range.location != NSNotFound {
                let query = prefix.substring(from: range.location + 1)
                if !query.contains(where: \.isNewline) {
                    parent.mentionChanged(NSRange(location: range.location, length: caret - range.location), query)
                    return
                }
            }
            parent.mentionChanged(nil, "")
        }
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if parent.mentionCommand(commandSelector) { return true }
            return NSStringFromSelector(commandSelector) == "cancelOperation:" && parent.cancel()
        }
        func handleReturn(_ event: NSEvent, editor: NSTextView) -> Bool {
            guard !editor.hasMarkedText() else { return false }
            // Keychain waits can run SwiftUI updates that replace parent during this callback.
            let composer = parent
            defer { withExtendedLifetime(composer) {} }
            let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
            if flags.isEmpty, composer.mentionCommand(NSSelectorFromString("insertNewline:")) { return true }
            let shouldSend = flags == (composer.sendWithCommand ? [.command] : [])
            if shouldSend {
                let submitted = editor.string
                composer.text = submitted
                composer.send()
                // Clear before a late native notification can publish the submitted text again.
                if composer.text.isEmpty, editor.string == submitted, !editor.string.isEmpty {
                    updating = true
                    editor.string = ""
                    editor.setSelectedRange(NSRange(location: 0, length: 0))
                    editor.needsDisplay = true
                    updating = false
                }
            } else {
                // Explicitly insert a newline so Cmd+Return cannot fall through to a window shortcut.
                editor.insertText("\n", replacementRange: editor.selectedRange())
            }
            return true
        }
    }
}
