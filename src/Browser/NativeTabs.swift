import AppKit
import SwiftUI
import QuartzCore

struct MiddlePress {
    private(set) var target: UUID?
    mutating func begin(_ id: UUID?) { target = id }
    mutating func cancel() { target = nil }
    mutating func end(over id: UUID?) -> UUID? {
        defer { target = nil }
        return target != nil && target == id ? target : nil
    }
}

// NSView.toolTip has no public per-view delay; tab cards use a nonactivating native hint.
final class TabTitleHint: ObservableObject {
    struct Content: Equatable {
        let title: String
        let address: String
        var site: String {
            guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host, !host.isEmpty else { return address }
            let domain = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
            return domain + (url.port.map { ":\($0)" } ?? "")
        }
    }
    private final class HintPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
    private let panel = HintPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
    private weak var anchor: NSView?
    private weak var parent: NSWindow?
    private var showTask: Task<Void, Never>?
    private var monitor: Any?
    private var observations: [NSObjectProtocol] = []
    private var browsing = false
    private var animationRevision = 0
    private let belowAnchor: Bool

    init(belowAnchor: Bool = false) {
        self.belowAnchor = belowAnchor
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true; panel.hasShadow = false
        panel.backgroundColor = .clear; panel.isOpaque = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.collectionBehavior = [.fullScreenAuxiliary]
    }
    func enter(_ content: Content, from view: NSView) {
        showTask?.cancel(); showTask = nil
        stopObserving()
        guard let window = view.window, window.isKeyWindow,
              !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { close(); return }
        anchor = view
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            self?.close(); return event
        }
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            observations.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                self?.close()
            })
        }
        if browsing { show(content, view: view, window: window); return }
        showTask = Task { @MainActor [weak self, weak view, weak window] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, let view, let window,
                  self.anchor === view, view.window === window, window.isKeyWindow,
                  !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return }
            self.show(content, view: view, window: window)
        }
    }
    func leave(_ view: NSView) {
        guard anchor === view else { return }
        // Keep the toolbar card visible across the gaps. The toolbar region closes it on exit.
        if belowAnchor, browsing { return }
        hide()
    }
    static func card(_ content: Content, width: CGFloat, centered: Bool = false) -> NSView {
        let background = NSView()
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor.white.cgColor
        background.layer?.cornerRadius = 12; background.layer?.masksToBounds = true
        background.layer?.borderColor = NSColor.black.withAlphaComponent(0.1).cgColor
        background.layer?.borderWidth = 1
        let title = NSTextField(wrappingLabelWithString: content.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.alignment = centered ? .center : .left
        title.maximumNumberOfLines = 3; title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        title.preferredMaxLayoutWidth = width - 28
        title.translatesAutoresizingMaskIntoConstraints = false; background.addSubview(title)
        var constraints = [
            background.widthAnchor.constraint(equalToConstant: width),
            title.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 14),
            title.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14),
            title.topAnchor.constraint(equalTo: background.topAnchor, constant: 14)
        ]
        if !content.site.isEmpty {
            let site = NSTextField(labelWithString: content.site)
            site.font = .systemFont(ofSize: 12); site.textColor = .secondaryLabelColor
            site.lineBreakMode = .byTruncatingMiddle
            site.translatesAutoresizingMaskIntoConstraints = false; background.addSubview(site)
            constraints += [
                site.leadingAnchor.constraint(equalTo: title.leadingAnchor),
                site.trailingAnchor.constraint(equalTo: title.trailingAnchor),
                site.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 7),
                site.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -14)
            ]
        } else {
            constraints.append(title.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -14))
        }
        NSLayoutConstraint.activate(constraints)
        return background
    }
    private func show(_ content: Content, view: NSView, window: NSWindow) {
        let screen = window.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let idealWidth = belowAnchor
            ? ceil((content.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width) + 32
            : 280
        let width = min(idealWidth, screen.width - 32)
        let background = Self.card(content, width: width, centered: belowAnchor)
        let cardSize = NSSize(width: width, height: ceil(background.fittingSize.height))
        // Keep the lighter layer shadow inside the transparent window, without clipping it.
        let inset: CGFloat = 12
        let size = NSSize(width: width + inset * 2, height: cardSize.height + inset * 2)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        background.frame = NSRect(origin: NSPoint(x: inset, y: inset), size: cardSize)
        container.addSubview(background)
        background.layoutSubtreeIfNeeded()
        // AppKit clips the rounded card's backing layer; its parent owns the shadow.
        container.layer?.shadowColor = NSColor.black.cgColor
        container.layer?.shadowOpacity = 0.14
        container.layer?.shadowRadius = 6
        container.layer?.shadowOffset = NSSize(width: 0, height: -2)
        container.layer?.shadowPath = CGPath(roundedRect: background.frame, cornerWidth: 12, cornerHeight: 12, transform: nil)
        let rect = window.convertToScreen(view.convert(view.bounds.intersection(view.visibleRect), to: nil))
        let x = belowAnchor ? rect.midX - size.width / 2 : rect.maxX + 8 - inset
        let y = belowAnchor ? rect.minY - size.height - 4 : rect.maxY - cardSize.height - inset
        let origin = NSPoint(x: min(max(x, screen.minX), screen.maxX - size.width),
                             y: min(max(y, screen.minY), screen.maxY - size.height))
        animationRevision += 1
        let wasVisible = panel.isVisible
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        panel.contentView = container
        panel.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        if parent !== window { parent?.removeChildWindow(panel) }
        panel.alphaValue = wasVisible ? panel.alphaValue : 0
        parent = window; window.addChildWindow(panel, ordered: .above); panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || wasVisible ? 0 : 0.16
            panel.animator().alphaValue = 1
        }
        browsing = true
    }
    func close() {
        browsing = false
        hide(); stopObserving()
    }
    private func hide() {
        showTask?.cancel(); showTask = nil; anchor = nil
        guard panel.isVisible else { return }
        animationRevision += 1
        let revision = animationRevision
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard let self, self.animationRevision == revision else { return }
            self.parent?.removeChildWindow(self.panel); self.parent = nil
            self.panel.orderOut(nil)
        }
    }
    private func stopObserving() {
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        observations.forEach(NotificationCenter.default.removeObserver); observations = []
    }
    deinit {
        showTask?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        observations.forEach(NotificationCenter.default.removeObserver)
        parent?.removeChildWindow(panel); panel.orderOut(nil)
    }
}

final class TabTable: NSTableView {
    let titleHint = TabTitleHint()
    var ids: [UUID] = []
    var theme: ThemeColor = .blue
    var middle = MiddlePress()
    private var middleDownPoint = NSPoint.zero
    var closeTab: ((UUID) -> Void)?
    var isTabOpen: ((UUID) -> Bool)?
    var tabMenu: ((Int) -> NSMenu?)?
    var animatingRows = false
    var animatingGroups = false
    var animationRevision = 0
    var dragSource: Int?
    var dragInsertion: Int?
    private(set) var dragID: UUID?
    private var dragOriginalIDs: [UUID] = []
    var applyPreviewOrder: (([UUID]) -> Void)?
    var updateDragPosition: ((NSPoint) -> NSDragOperation)?
    var resetGroupPreview: (() -> Void)?
    var groupIDs = Set<UUID>()
    var prepareSelection: (() -> Void)?
    var presentedRowRect: ((Int) -> NSRect)?
    func visualRect(ofRow row: Int) -> NSRect { presentedRowRect?(row) ?? rect(ofRow: row) }
    func visualBottom() -> CGFloat { numberOfRows > 0 ? visualRect(ofRow: numberOfRows - 1).maxY : 0 }
    private(set) var pressedID: UUID?
    private var hoverTracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        hoverTracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(hoverTracking!)
    }
    override func mouseExited(with event: NSEvent) { clearHover(); super.mouseExited(with: event) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { titleHint.close() }
    }
    func clearHover(except retained: TabCell? = nil) {
        if retained == nil { titleHint.close() }
        let visible = rows(in: visibleRect)
        guard visible.location != NSNotFound else { return }
        for index in visible.location..<min(NSMaxRange(visible), numberOfRows) {
            let cell = view(atColumn: 0, row: index, makeIfNecessary: false) as? TabCell
            if let retained, cell === retained { continue }
            if let cell, cell.hovered { cell.setHovered(false, animated: false) }
            (rowView(atRow: index, makeIfNecessary: false) as? TabSelectionRow)?.setPointerHovered(false)
        }
    }
    func refreshHover() {
        guard !animatingRows, !animatingGroups, let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        clearHover()
        guard visibleRect.contains(point) else { return }
        let index = row(at: point)
        guard index >= 0 else { return }
        (view(atColumn: 0, row: index, makeIfNecessary: false) as? TabCell)?.setHovered(true, animated: false)
    }
    override func mouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        pressedID = ids.indices.contains(index) ? ids[index] : nil
        defer { pressedID = nil }
        if pressedID != nil { prepareSelection?() }
        super.mouseDown(with: event)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let panel = window as? Panel, LocalHTMLDrop.accepts(sender) {
            panel.showLocalHTMLDropHint(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        LocalHTMLDrop.accepts(sender) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let panel = window as? Panel, LocalHTMLDrop.accepts(sender) {
            return panel.openLocalHTMLDrop(sender)
        }
        return super.performDragOperation(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let panel = window as? Panel, LocalHTMLDrop.accepts(sender) {
            panel.showLocalHTMLDropHint(true)
            return .copy
        }
        let operation = super.draggingUpdated(sender)
        guard sender.draggingSource as? NSTableView === self, dragID != nil else { return operation }
        // AppKit can skip validateDrop at the original row because it considers that a no-op.
        return updateDragPosition?(convert(sender.draggingLocation, from: nil)) ?? operation
    }
    func beginDrag(at row: Int) {
        guard !animatingGroups, ids.indices.contains(row) else { return }
        titleHint.close()
        middle.cancel()
        dragSource = row; dragInsertion = row
        dragID = ids[row]; dragOriginalIDs = ids
    }
    func previewDrag(to destination: Int?) {
        guard let dragID, let source = ids.firstIndex(of: dragID) else { return }
        var order = dragOriginalIDs
        if let destination {
            guard ids.indices.contains(destination) else { return }
            order = ids
            let id = order.remove(at: source)
            order.insert(id, at: destination)
        }
        if order != ids { applyPreviewOrder?(order) }
        refreshDragPlaceholder()
    }
    func refreshDragPlaceholder() {
        enumerateAvailableRowViews { [self] rowView, row in
            guard ids.indices.contains(row) else { return }
            let placeholder = ids[row] == dragID
            let cell = view(atColumn: 0, row: row, makeIfNecessary: false)
            if let cell = cell as? TabCell, cell.content.isHidden != placeholder { cell.content.isHidden = placeholder }
            if let cell = cell as? TabGroupCell, cell.alphaValue != (placeholder ? 0 : 1) {
                cell.alphaValue = placeholder ? 0 : 1
            }
            if let view = rowView as? TabSelectionRow, view.dragPlaceholder != placeholder {
                view.dragPlaceholder = placeholder
                view.needsDisplay = true
            }
        }
    }
    func clearDrag() {
        dragSource = nil; dragInsertion = nil; dragID = nil; dragOriginalIDs = []
        refreshDragPlaceholder()
    }
    func endDragPreview() {
        resetGroupPreview?()
        previewDrag(to: nil)
        clearDrag()
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        (window as? Panel)?.showLocalHTMLDropHint(false)
        resetGroupPreview?()
        previewDrag(to: nil); dragInsertion = nil
        super.draggingExited(sender)
    }
    func tab(at event: NSEvent) -> UUID? {
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point) else { return nil }
        var index = row(at: point)
        // Closing rows retain their artwork, but subsequent presses belong to the next live tab.
        while ids.indices.contains(index) {
            guard !groupIDs.contains(ids[index]) else { return nil }
            if isTabOpen?(ids[index]) != false { return ids[index] }
            index += 1
        }
        return nil
    }
    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { super.otherMouseDown(with: event); return }
        guard !animatingGroups, dragID == nil else { middle.cancel(); return }
        middleDownPoint = event.locationInWindow
        middle.begin(tab(at: event))
    }
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { super.otherMouseUp(with: event); return }
        guard !animatingGroups, dragID == nil else { middle.cancel(); return }
        let point = event.locationInWindow
        let stationary = point == middleDownPoint
        let target = stationary && visibleRect.contains(convert(point, from: nil)) ? middle.target : tab(at: event)
        if let id = middle.end(over: target), isTabOpen?(id) != false { closeTab?(id) }
    }
    override func scrollWheel(with event: NSEvent) { middle.cancel(); clearHover(); super.scrollWheel(with: event) }
    override func reloadData() { middle.cancel(); clearHover(); super.reloadData() }
    override func menu(for event: NSEvent) -> NSMenu? {
        middle.cancel()
        return tabMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
}

class TabSelectionRow: NSTableRowView {
    static let horizontalInset: CGFloat = 0
    static let verticalInset: CGFloat = 2
    static let rowHeight: CGFloat = 36
    static func highlightHeight(width: CGFloat, rowHeight: CGFloat, compact: Bool) -> CGFloat {
        max(0, rowHeight - 2 * verticalInset)
    }
    var dragPlaceholder = false
    var theme: ThemeColor = .blue
    var horizontalInset = TabSelectionRow.horizontalInset
    var verticalInset = TabSelectionRow.verticalInset
    var extraLeadingInset: CGFloat = 0
    var groupColor: NSColor?
    private var highlightBounds: NSRect {
        var rect = bounds.insetBy(dx: horizontalInset, dy: verticalInset)
        rect.origin.x += extraLeadingInset
        rect.size.width = max(0, rect.width - extraLeadingInset)
        return rect
    }
    private(set) var pointerHovered = false
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    func setPointerHovered(_ value: Bool) {
        pointerHovered = value
        needsDisplay = true
    }
    override func drawBackground(in dirtyRect: NSRect) {
        guard pointerHovered, !isSelected, !dragPlaceholder else { return }
        theme.hover.setFill()
        NSBezierPath(roundedRect: highlightBounds,
                     xRadius: 8, yRadius: 8).fill()
    }
    override func drawSelection(in dirtyRect: NSRect) {
        guard !dragPlaceholder, selectionHighlightStyle != .none else { return }
        theme.mint.setFill()
        NSBezierPath(roundedRect: highlightBounds, xRadius: 8, yRadius: 8).fill()
    }
}

final class TabTitleClipView: NSView {
    private let fade = CAGradientLayer()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        fade.colors = [NSColor.white.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.mask = fade
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        let start = max(0, 1 - 14 / max(1, bounds.width))
        fade.locations = [0, NSNumber(value: start), 1]
        CATransaction.commit()
    }
}

final class TabCloseButton: NSButton {
    private var tracking: NSTrackingArea?
    private(set) var pointerHovered = false
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        isBordered = false
        title = ""
        image = nil
        focusRingType = .none
        setAccessibilityLabel("关闭标签页")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { setPointerHovered(true) }
    override func mouseExited(with event: NSEvent) { setPointerHovered(false) }
    func setPointerHovered(_ value: Bool) {
        pointerHovered = value
        layer?.backgroundColor = value ? NSColor.labelColor.withAlphaComponent(0.12).cgColor : NSColor.clear.cgColor
    }
    override func draw(_ dirtyRect: NSRect) {
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius: CGFloat = 3
        let mark = NSBezierPath()
        mark.move(to: NSPoint(x: center.x - radius, y: center.y - radius))
        mark.line(to: NSPoint(x: center.x + radius, y: center.y + radius))
        mark.move(to: NSPoint(x: center.x - radius, y: center.y + radius))
        mark.line(to: NSPoint(x: center.x + radius, y: center.y - radius))
        mark.lineWidth = 1.6
        mark.lineCapStyle = .round
        NSColor.secondaryLabelColor.setStroke()
        mark.stroke()
    }
}

class TabScrollView: NSScrollView {
    static let bottomFadeHeight: CGFloat = 18
    var fadesBottom = false {
        didSet {
            fadeObservers.forEach { NotificationCenter.default.removeObserver($0) }
            fadeObservers.removeAll()
            if fadesBottom {
                wantsLayer = true
                contentView.postsBoundsChangedNotifications = true
                documentView?.postsFrameChangedNotifications = true
                let changes: [(Notification.Name, NSView?)] = [
                    (NSView.boundsDidChangeNotification, contentView),
                    (NSView.frameDidChangeNotification, documentView)
                ]
                for (name, view) in changes {
                    guard let view else { continue }
                    fadeObservers.append(NotificationCenter.default.addObserver(forName: name,
                        object: view, queue: .main) { [weak self] _ in self?.updateBottomFade() })
                }
            }
            updateBottomFade()
        }
    }
    private let bottomFade = CAGradientLayer()
    private var fadeObservers: [NSObjectProtocol] = []
    var fadesScrollerIn = false
    private var lastScrollTime = Date.distantPast
    deinit { fadeObservers.forEach { NotificationCenter.default.removeObserver($0) } }
    private func updateBottomFade() {
        guard fadesBottom else { layer?.mask = nil; return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bottomFade.frame = bounds
        bottomFade.colors = [NSColor.white.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]
        bottomFade.startPoint = CGPoint(x: 0.5, y: 0)
        bottomFade.endPoint = CGPoint(x: 0.5, y: 1)
        bottomFade.locations = [0, NSNumber(value: max(0, 1 - Self.bottomFadeHeight / max(1, bounds.height))), 1]
        layer?.mask = (documentView?.bounds.maxY ?? 0) > contentView.bounds.maxY + 1 ? bottomFade : nil
        CATransaction.commit()
    }
    private func fadeScrollerIn() {
        guard fadesScrollerIn, let scroller = verticalScroller else { return }
        let now = Date()
        defer { lastScrollTime = now }
        guard now.timeIntervalSince(lastScrollTime) > 0.8,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        scroller.wantsLayer = true
        guard let layer = scroller.layer else { return }
        let mask = layer.mask ?? CALayer()
        mask.frame = layer.bounds
        mask.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        mask.backgroundColor = NSColor.white.cgColor
        layer.mask = mask
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        mask.add(fade, forKey: "scrollFadeIn")
    }
    override func scrollWheel(with event: NSEvent) {
        fadeScrollerIn()
        super.scrollWheel(with: event)
    }
    override func flashScrollers() {
        fadeScrollerIn()
        super.flashScrollers()
    }
    override func tile() { super.tile(); fitColumn(); if fadesBottom { updateBottomFade() } }
    override func layout() { super.layout(); fitColumn(); if fadesBottom { updateBottomFade() } }
    private func fitColumn() {
        guard let table = documentView as? NSTableView, let column = table.tableColumns.first,
              contentSize.width > 0 else { return }
        let width = contentSize.width
        if abs(table.frame.width - width) > 0.5 { table.setFrameSize(NSSize(width: width, height: table.frame.height)) }
        if abs(column.width - width) > 0.5 { column.width = width }
    }
}

final class TabWipeAnimation: NSAnimation {
    private let from: CGFloat
    private let to: CGFloat
    private let changed: @MainActor (CGFloat, Bool) -> Void
    @MainActor init(from: CGFloat, to: CGFloat, duration: TimeInterval? = nil,
                    changed: @escaping @MainActor (CGFloat, Bool) -> Void) {
        self.from = from; self.to = to; self.changed = changed
        let remaining = min(1, abs(to - from))
        let sidebarDuration = max(0.065, TabListContainer.groupAnimationDuration * remaining)
        super.init(duration: duration ?? sidebarDuration, animationCurve: .easeInOut)
        animationBlockingMode = .nonblocking
        frameRate = Float(NSScreen.main?.maximumFramesPerSecond ?? 60)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var runLoopModesForAnimating: [RunLoop.Mode]? { [.common] }
    override var currentProgress: NSAnimation.Progress {
        get { super.currentProgress }
        set {
            super.currentProgress = newValue
            let value = from + (to - from) * CGFloat(currentValue)
            MainActor.assumeIsolated { changed(value, newValue == 1) }
        }
    }
}

final class TabGroupRailView: NSView {
    var progress: CGFloat = 0 { didSet {
        needsDisplay = true
        if progress != oldValue { changed?() }
    } }
    var changed: (() -> Void)?
    private var rowOrigin: CGFloat = 0
    var expanded = false
    private var visibleMemberHeight: CGFloat = 0
    var retainedMemberHeight: CGFloat = 0 { didSet { if oldValue != retainedMemberHeight { needsDisplay = true } } }
    var expansion: CGFloat = 1 { didSet { if oldValue != expansion { needsDisplay = true } } }
    var color = NSColor.clear { didSet { if oldValue != color { needsDisplay = true } } }
    private var wipeAnimation: TabWipeAnimation?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    deinit { wipeAnimation?.stop() }
    func animate(to target: CGFloat, animated: Bool) {
        wipeAnimation?.stop()
        if progress == target { wipeAnimation = nil; return }
        if !animated { wipeAnimation = nil; progress = target; return }
        wipeAnimation = TabWipeAnimation(from: progress, to: target) { [weak self] value, finished in
            self?.progress = value
            if finished { self?.wipeAnimation = nil }
        }
        wipeAnimation?.start()
    }
    var lineRect: NSRect {
        let inset = 5 + expansion * (TabSelectionRow.rowHeight - 5)
        return NSRect(x: TabListContainer.railGutter - 2 + 5 * expansion, y: rowOrigin + inset, width: 2,
            height: max(0, visibleMemberHeight - retainedMemberHeight * (1 - progress) +
                (TabSelectionRow.rowHeight - inset) * progress - 4))
    }
    func updateGeometry(origin: CGFloat, memberHeight: CGFloat) {
        guard rowOrigin != origin || visibleMemberHeight != memberHeight else { return }
        let previous = lineRect
        rowOrigin = origin
        visibleMemberHeight = memberHeight
        // A moving group translates a two-point rail, not the full viewport.
        setNeedsDisplay(previous.union(lineRect).insetBy(dx: -1, dy: -1))
    }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: lineRect, xRadius: 1, yRadius: 1).fill()
    }
}

final class TabRowWipe: NSView {
    let tab: Tab
    let image: NSImage?
    let position: Int
    var closing: Bool
    var transition = 0
    var finished = false
    var progress: CGFloat { didSet { if progress != oldValue { changed?() } } }
    var changed: (() -> Void)?
    private var wipeAnimation: TabWipeAnimation?
    init(tab: Tab, image: NSImage? = nil, position: Int, closing: Bool, height: CGFloat) {
        self.tab = tab; self.image = image; self.position = position; self.closing = closing
        progress = closing ? height / TabSelectionRow.rowHeight : 0
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    deinit { wipeAnimation?.stop() }
    func animate(to target: CGFloat, completion: @escaping @MainActor () -> Void) {
        transition += 1
        wipeAnimation?.stop()
        finished = false
        let revision = transition
        if progress == target {
            wipeAnimation = nil
            completion()
            return
        }
        wipeAnimation = TabWipeAnimation(from: progress, to: target) { [weak self] value, finished in
            guard let self, self.transition == revision else { return }
            self.progress = value
            if finished { self.wipeAnimation = nil; completion() }
        }
        wipeAnimation?.start()
    }
}

final class TabListContainer: NSView {
    static let railGutter: CGFloat = 3
    static let groupAnimationDuration = 0.20
    static let bottomFadeHeight = TabScrollView.bottomFadeHeight
    let scroll = TabScrollView()
    var expansion: CGFloat = 1 { didSet { railViews.values.forEach { $0.expansion = expansion } } }
    private(set) var rails: [(id: UUID, rows: ClosedRange<Int>, color: NSColor, expanded: Bool, retained: Bool)] = []
    private(set) var railViews: [UUID: TabGroupRailView] = [:]
    private var boundsObserver: NSObjectProtocol?
    private let bottomFade = CAGradientLayer()
    var insertionToReveal: UUID?
    var insertingRows = false
    var targetViewportHeight: CGFloat = 0
    var updatePresentedRows: (() -> Void)?
    var preparePointerInput: ((NSPoint, NSEvent.EventType) -> Void)?
    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        bottomFade.colors = [NSColor.white.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]
        bottomFade.startPoint = CGPoint(x: 0.5, y: 0)
        bottomFade.endPoint = CGPoint(x: 0.5, y: 1)
        addSubview(scroll)
        scroll.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView, queue: .main) { [weak self] _ in
                self?.updatePresentedRows?()
                self?.layoutRails()
            }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) } }
    override func layout() {
        super.layout()
        // Keep the viewport origin fixed while SwiftUI animates the sidebar width.
        let gutter = Self.railGutter
        scroll.frame = NSRect(x: gutter, y: 0, width: max(0, bounds.width - gutter), height: bounds.height)
        updatePresentedRows?()
        revealInsertion()
        layoutRails()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if bounds.contains(local),
           let type = NSApp.currentEvent?.type,
           [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel].contains(type) {
            preparePointerInput?(local, type)
        }
        return super.hitTest(point)
    }
    func revealInsertion() {
        guard let id = insertionToReveal, let table = scroll.documentView as? TabTable,
              let row = table.ids.firstIndex(of: id), row < table.numberOfRows else { return }
        let clip = scroll.contentView
        let viewport = clip.bounds
        guard viewport.height > 0 else { return }
        let rect = table.convert(table.visualRect(ofRow: row), to: clip)
        // Leave the selected row above the fade, or scroll to the end where the fade is removed.
        let documentBottom = table.convert(NSPoint(x: 0, y: table.visualBottom()), to: clip).y
        let bottom = min(rect.maxY + Self.bottomFadeHeight, documentBottom)
        var target = viewport
        if rect.minY < viewport.minY { target.origin.y = rect.minY }
        // The row wipe and SwiftUI viewport have independent animation clocks.
        // Reveal against the final viewport so short lists do not scroll and rebound
        // while the growing viewport catches up with the new row.
        else if bottom > viewport.minY + max(viewport.height, targetViewportHeight) {
            target.origin.y += bottom - viewport.minY - max(viewport.height, targetViewportHeight)
        }
        if target.origin != viewport.origin {
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        if !insertingRows { insertionToReveal = nil }
    }
    private func layoutRails() {
        guard let table = scroll.documentView as? TabTable else { return }
        // Mask the viewport and group rails together without adding a hit-testing overlay.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bottomFade.frame = bounds
        bottomFade.locations = [0, NSNumber(value: max(CGFloat.zero, CGFloat(1) - Self.bottomFadeHeight / max(CGFloat(1), bounds.height))), 1]
        layer?.mask = table.visualBottom() > scroll.contentView.bounds.maxY + 1 ? bottomFade : nil
        CATransaction.commit()
        for rail in rails {
            guard let view = railViews[rail.id] else { continue }
            view.frame = bounds
            let header = table.visualRect(ofRow: rail.rows.lowerBound)
            let height = rail.rows.upperBound < table.numberOfRows
                ? max(0, table.visualRect(ofRow: rail.rows.upperBound).maxY - header.maxY) : 0
            view.updateGeometry(origin: header.minY, memberHeight: height)
            // Scrolling changes the viewport offset, not the group's disclosure progress.
            view.bounds.origin.y = table.enclosingScrollView!.contentView.bounds.minY
        }
    }
    func updateRails(_ rails: [(id: UUID, rows: ClosedRange<Int>, color: NSColor, expanded: Bool, retained: Bool)], animated: Bool) {
        let ids = Set(rails.map(\.id))
        for id in Array(railViews.keys) where !ids.contains(id) { railViews.removeValue(forKey: id)?.removeFromSuperview() }
        self.rails = rails
        let animate = animated && window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for rail in rails {
            let view: TabGroupRailView
            if let existing = railViews[rail.id] { view = existing }
            else {
                view = TabGroupRailView()
                railViews[rail.id] = view
                addSubview(view, positioned: .above, relativeTo: scroll)
            }
            view.retainedMemberHeight = rail.retained ? TabSelectionRow.rowHeight : 0
            view.color = rail.color
            view.expansion = expansion
            if view.expanded != rail.expanded {
                view.expanded = rail.expanded
                view.animate(to: rail.expanded ? 1 : 0, animated: animate)
            }
        }
    }
    func updateRailOrigins() { layoutRails() }
}

final class TabCell: NSTableCellView {
    let content = NSView()
    let icon = NSImageView()
    let titleClip = TabTitleClipView()
    let label = NSTextField(labelWithString: "")
    let pin = NSImageView()
    let closeButton = TabCloseButton()
    private var normalConstraints: [NSLayoutConstraint] = []
    private var iconLeading: NSLayoutConstraint!
    private var pinWidth: NSLayoutConstraint!
    private var titleTrailingNormal: NSLayoutConstraint!
    private var titleTrailingHovered: NSLayoutConstraint!
    private var compact: Bool?
    private var layoutRevision = 0
    private var hoverRevision = 0
    private(set) var hovered = false
    private var tracking: NSTrackingArea?
    private weak var titleHint: TabTitleHint?
    private var hintContent = TabTitleHint.Content(title: "", address: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("tabCell")
        wantsLayer = true
        layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.heightAnchor.constraint(equalToConstant: TabSelectionRow.rowHeight)
        ])
        icon.wantsLayer = true; icon.layer?.cornerRadius = 4; icon.layer?.masksToBounds = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [icon, titleClip, pin, closeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            view.centerYAnchor.constraint(equalTo: content.centerYAnchor).isActive = true
        }
        label.translatesAutoresizingMaskIntoConstraints = false
        titleClip.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: titleClip.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: titleClip.centerYAnchor)
        ])
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 18), icon.heightAnchor.constraint(equalToConstant: 18),
            pin.heightAnchor.constraint(equalToConstant: 11),
            closeButton.widthAnchor.constraint(equalToConstant: 20), closeButton.heightAnchor.constraint(equalToConstant: 20)
        ])
        pinWidth = pin.widthAnchor.constraint(equalToConstant: 0)
        titleTrailingNormal = titleClip.trailingAnchor.constraint(equalTo: pin.leadingAnchor, constant: -3)
        titleTrailingHovered = titleClip.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -5)
        titleTrailingNormal.priority = .defaultHigh
        titleTrailingHovered.priority = .defaultHigh
        iconLeading = icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9)
        normalConstraints = [
            iconLeading,
            titleClip.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            titleClip.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
            titleTrailingNormal,
            titleClip.heightAnchor.constraint(equalTo: content.heightAnchor),
            pinWidth,
            pin.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9)
        ]
        closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9).isActive = true
        NSLayoutConstraint.activate(normalConstraints)
        textField = label; imageView = icon
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) {
        guard let table = enclosingScrollView?.documentView as? TabTable,
              !table.animatingRows, !table.animatingGroups else { return }
        setHovered(true)
    }
    override func mouseExited(with event: NSEvent) {
        guard let table = enclosingScrollView?.documentView as? TabTable,
              !table.animatingRows, !table.animatingGroups else { return }
        setHovered(false)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { titleHint?.leave(self) }
    }
    func setHovered(_ value: Bool, animated: Bool = true, force: Bool = false) {
        (superview as? TabSelectionRow)?.setPointerHovered(value)
        guard hovered != value || force else { return }
        if value, let table = enclosingScrollView?.documentView as? TabTable {
            table.clearHover(except: self)
        }
        hovered = value
        (superview as? TabSelectionRow)?.setPointerHovered(value)
        hoverRevision += 1
        let revision = hoverRevision
        titleHint?.leave(self)
        if value, !content.isHidden, let table = enclosingScrollView?.documentView as? TabTable {
            titleHint = table.titleHint
            table.titleHint.enter(hintContent, from: self)
        }
        let showClose = value && compact == false
        layoutSubtreeIfNeeded()
        if compact == false {
            titleTrailingNormal.isActive = !showClose
            titleTrailingHovered.isActive = showClose
        } else {
            titleTrailingHovered.isActive = false
            titleTrailingNormal.isActive = true
        }
        if showClose { closeButton.isHidden = false }
        closeButton.isEnabled = showClose
        if !showClose { closeButton.setPointerHovered(false) }
        let changes = {
            self.closeButton.alphaValue = showClose ? 1 : 0
            if self.compact != true { self.pin.alphaValue = showClose ? 0 : 1 }
            self.layoutSubtreeIfNeeded()
        }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.allowsImplicitAnimation = true
                changes()
            } completionHandler: { [weak self] in
                guard let self, self.hoverRevision == revision else { return }
                self.closeButton.isHidden = !showClose
            }
        } else {
            changes()
            closeButton.isHidden = !showClose
        }
    }

    func configure(_ tab: Tab, image: NSImage?, compact: Bool, expansion: CGFloat? = nil, dragPlaceholder: Bool = false) {
        let compactChanged = self.compact != compact
        let identityChanged = closeButton.identifier?.rawValue != tab.id.uuidString
        let hint = TabTitleHint.Content(title: tab.displayTitle, address: tab.address)
        let hintChanged = hintContent != hint || content.isHidden != dragPlaceholder
        hintContent = hint
        content.isHidden = dragPlaceholder
        setGroupExpansion(tab.groupID == nil ? 0 : (expansion ?? (compact ? 0 : 1)))
        if self.compact != compact {
            let animate = self.compact != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            layoutSubtreeIfNeeded()
            layoutRevision += 1
            let revision = layoutRevision
            self.compact = compact
            titleClip.setAccessibilityHidden(compact)
            // The close button's visibility is owned by setHovered, including during sidebar transitions.
            let details = [pin]
            if animate {
                details.forEach { $0.isHidden = false }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.22
                    context.allowsImplicitAnimation = true
                    details.forEach { $0.animator().alphaValue = compact ? 0 : 1 }
                    layoutSubtreeIfNeeded()
                } completionHandler: { [weak self] in
                    guard let self, self.layoutRevision == revision else { return }
                    details.forEach { $0.isHidden = compact }
                }
            } else {
                details.forEach { $0.isHidden = compact; $0.alphaValue = compact ? 0 : 1 }
            }
        }
        let title = tab.displayTitle
        label.stringValue = title
        let downloadsPage = DownloadsPage.matches(URL(string: tab.address))
        let historyPage = HistoryPage.matches(URL(string: tab.address))
        let symbol: String? = tab.isChat ? "bubble.left.and.bubble.right" :
            historyPage ? "clock.arrow.circlepath" :
            SettingsRoute(URL(string: tab.address)) != nil ? "gearshape" :
            tab.isHome ? "house" : nil
        label.font = .systemFont(ofSize: 12)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = downloadsPage ? .labelColor : nil
        if downloadsPage {
            icon.image = ToolbarIcon.nativeDownloadImage
        } else if let symbol {
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 16, weight: .regular)
                    .applying(.init(paletteColors: [.labelColor])))
        } else {
            icon.image = image ?? NSImage(systemSymbolName: "globe", accessibilityDescription: "网站")
        }
        icon.setAccessibilityLabel(title)
        pin.image = tab.pinned ? NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "已固定") : nil
        pinWidth.constant = tab.pinned ? 9 : 0
        closeButton.identifier = NSUserInterfaceItemIdentifier(tab.id.uuidString)
        closeButton.toolTip = "关闭 \(title)"
        setHovered(identityChanged ? false : hovered, animated: false, force: compactChanged || hintChanged)
        toolTip = nil
    }
    func setGroupExpansion(_ expansion: CGFloat) {
        let inset = 9 + 10 * expansion
        guard abs(iconLeading.constant - inset) > 0.0001 else { return }
        iconLeading.constant = inset
        layoutSubtreeIfNeeded()
    }
    func dragImage() -> NSImage {
        let size = NSSize(width: max(1, bounds.width - 2), height: bounds.height)
        return dragPreview(size: size, radius: 9, background: PerchTheme.shared.selection.windowBody) ?? NSImage(size: size)
    }
}

final class TabGroupCell: NSTableCellView {
    var group = TabGroup()
    var expansion: CGFloat = 1 { didSet { if expansion != oldValue { needsDisplay = true } } }
    var dropTarget = false { didSet { needsDisplay = true } }
    var toggle: (() -> Void)?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = .init("tabGroupCell")
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        layer?.needsDisplayOnBoundsChange = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func accessibilityPerformPress() -> Bool { toggle?(); return true }
    func configure(_ group: TabGroup, compact: Bool, expansion: CGFloat, count: Int) {
        self.group = group; self.expansion = expansion
        toolTip = "\(group.name.isEmpty ? "未命名分组" : group.name) · \(count) 个标签页"
        setAccessibilityLabel(toolTip)
        setAccessibilityValue(group.collapsed ? "已折叠" : "已展开")
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let pill = bounds.insetBy(dx: 2, dy: 3)
        group.color.color.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7).fill()
        if dropTarget {
            group.color.foreground.setStroke()
            let outline = NSBezierPath(roundedRect: pill.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5)
            outline.lineWidth = 2; outline.stroke()
        }
        if expansion > 0 {
            let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
            let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            let title = NSAttributedString(string: group.name.isEmpty ? "未命名分组" : group.name,
                attributes: [.font: font,
                             .foregroundColor: group.color.foreground.withAlphaComponent(expansion), .paragraphStyle: paragraph])
            let height = ceil(font.ascender - font.descender + font.leading)
            title.draw(in: NSRect(x: 11, y: bounds.midY - height / 2,
                                 width: max(0, bounds.width - 39), height: height))
        }
        let center = NSPoint(x: 18 + expansion * (bounds.maxX - 33), y: bounds.midY)
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: center.x - 3, y: center.y + (group.collapsed ? 2 : -2)))
        arrow.line(to: NSPoint(x: center.x, y: center.y + (group.collapsed ? -1 : 1)))
        arrow.line(to: NSPoint(x: center.x + 3, y: center.y + (group.collapsed ? 2 : -2)))
        arrow.lineWidth = 1.5; arrow.lineCapStyle = .round
        group.color.foreground.setStroke(); arrow.stroke()
    }
}

private struct TabGroupEditor: View {
    @ObservedObject var store: Store
    @FocusState private var editingName: Bool
    let id: UUID
    let dismiss: () -> Void
    let chooseIcon: () -> Void
    var body: some View {
        if let group = store.tabGroups.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("为分组命名", text: Binding(get: {
                    store.tabGroups.first(where: { $0.id == id })?.name ?? ""
                }, set: { store.editTabGroup(id, name: $0) }))
                    .textFieldStyle(.roundedBorder).accessibilityLabel("分组名称")
                    .focused($editingName).onAppear { editingName = true }
                HStack(spacing: 4) {
                    ForEach(TabGroupColor.allCases, id: \.self) { color in
                        Button { store.editTabGroup(id, color: color) } label: {
                            Circle().fill(Color(color.color)).frame(width: 16, height: 16)
                                .overlay {
                                    if group.color == color {
                                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                    }
                                }.padding(3)
                        }.buttonStyle(TabGroupMenuButtonStyle()).help(color.name).accessibilityLabel(color.name)
                            .accessibilityValue(group.color == color ? "已选中" : "")
                    }
                }
                Divider()
                independentRow(group)
                if group.independentInBar { iconModeRow(group) }
                Divider()
                action("在组内新建标签页", symbol: "plus") { store.newTab(inGroup: id) }
                action("隐藏分组", symbol: "eye.slash") { store.hideTabGroup(id) }
                action("解散分组", symbol: "rectangle.3.group") { store.ungroup(id) }
                Divider()
                action("删除分组", symbol: "trash", destructive: true) { store.deleteTabGroup(id) }
            }.padding(10).frame(width: 250)
        }
    }
    private func independentRow(_ group: TabGroup) -> some View {
        Button { store.setTabGroupIndependent(id, !group.independentInBar) } label: {
            HStack(spacing: 6) {
                Image(systemName: "macwindow.on.rectangle").frame(width: 18)
                Text("独立显示")
                Spacer(minLength: 0)
                if group.independentInBar {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6).frame(height: 24).contentShape(Rectangle())
        }.buttonStyle(TabGroupMenuButtonStyle())
            .accessibilityLabel("独立显示")
            .accessibilityValue(group.independentInBar ? "已开启" : "已关闭")
    }
    private func iconModeRow(_ group: TabGroup) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2").frame(width: 18)
                Text("菜单栏图标")
                Spacer(minLength: 0)
            }.padding(.horizontal, 6).frame(height: 22)
            HStack(spacing: 4) {
                modeButton(group, mode: .silhouette, title: "剪影", symbol: "sparkles")
                modeButton(group, mode: .defaultIcon, title: "默认", symbol: "bird")
                fixedIconButton(group)
            }.padding(.leading, 24)
        }
    }
    private func modeButton(_ group: TabGroup, mode: BarIconMode, title: String, symbol: String) -> some View {
        let selected = store.barIconMode(for: group) == mode
        return Button { store.setTabGroupBarIcon(id, mode: mode) } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10.5))
                Text(title).font(.system(size: 11, weight: selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 7).frame(height: 22)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 5)
                .stroke(selected ? Color.accentColor.opacity(0.35) : Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1))
            .contentShape(Rectangle())
        }.buttonStyle(TabGroupMenuButtonStyle())
            .help("使用\(title)图标")
    }
    private func fixedIconButton(_ group: TabGroup) -> some View {
        let selected = group.barIconMode == .fixed
        let symbol = selected ? (group.barIconSymbol ?? "square.grid.2x2") : "square.grid.2x2"
        return Button { chooseIcon() } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10.5))
                Text("图标库").font(.system(size: 11, weight: selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 7).frame(height: 22)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 5)
                .stroke(selected ? Color.accentColor.opacity(0.35) : Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1))
            .contentShape(Rectangle())
        }.buttonStyle(TabGroupMenuButtonStyle())
            .help("从图标库选择固定图标")
    }
    private func action(_ title: String, symbol: String, destructive: Bool = false,
                        perform: @escaping () -> Void) -> some View {
        Button { dismiss(); perform() } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(destructive ? Color.red : Color.primary)
                .padding(.horizontal, 6).frame(height: 24).contentShape(Rectangle())
        }.buttonStyle(TabGroupMenuButtonStyle())
    }
}

private struct TabGroupMenuButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration)
    }
    private struct Content: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovered = false
        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hovered ? 0.09 : 0))
                }
                .background(NativeHoverRegion(changed: { hovered = $0 }))
                .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.1),
                           value: hovered)
        }
    }
}

struct NativeHoverRegion: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> TabGroupMenuHoverView {
        let view = TabGroupMenuHoverView()
        view.changed = changed
        view.updateTrackingAreas()
        return view
    }
    func updateNSView(_ view: TabGroupMenuHoverView, context: Context) { view.changed = changed }
}

final class TabGroupMenuHoverView: NSView {
    var changed: ((Bool) -> Void)?
    private(set) var hovered = false
    private var tracking: NSTrackingArea?
    private var monitor: Any?
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        updateTrackingAreas()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        // Popover-hosted SwiftUI onHover misses events; share native tracking and window event coordinates.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.updateHover(with: event)
            return event
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        // Unclipped SwiftUI hosting ancestors can report visibleRect beyond the button's bounds.
        tracking = NSTrackingArea(rect: bounds.intersection(visibleRect), options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { updateHover(with: event) }
    override func mouseMoved(with event: NSEvent) { updateHover(with: event) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    private func updateHover(with event: NSEvent) {
        setHovered(window != nil && event.window === window && !isHiddenOrHasHiddenAncestor &&
                   bounds.intersection(visibleRect).contains(convert(event.locationInWindow, from: nil)))
    }
    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        changed?(value)
    }
}

struct ToolbarHintRegion: NSViewRepresentable {
    let hint: TabTitleHint
    var label: String? = nil
    var resetOnEnter = false

    func makeNSView(context: Context) -> TabGroupMenuHoverView { TabGroupMenuHoverView() }
    func updateNSView(_ view: TabGroupMenuHoverView, context: Context) {
        view.changed = { [weak view] hovered in
            guard let view else { return }
            if let label {
                if hovered { hint.enter(.init(title: label, address: ""), from: view) }
                else { hint.leave(view) }
            } else if hovered == resetOnEnter {
                hint.close()
            }
        }
    }
    static func dismantleNSView(_ view: TabGroupMenuHoverView, coordinator: ()) {
        view.changed?(false)
    }
}

private struct ToolbarHintKey: EnvironmentKey {
    static let defaultValue: TabTitleHint? = nil
}

private struct ToolbarHints: ViewModifier {
    @StateObject private var hint = TabTitleHint(belowAnchor: true)

    func body(content: Content) -> some View {
        content.environment(\.toolbarHint, hint)
            .background(ToolbarHintRegion(hint: hint))
            .onDisappear { hint.close() }
    }
}

private struct ToolbarHintLabel: ViewModifier {
    @Environment(\.toolbarHint) private var hint
    let label: String?

    func body(content: Content) -> some View {
        if let hint {
            content.background(ToolbarHintRegion(hint: hint, label: label, resetOnEnter: label == nil))
        } else if let label {
            content.help(label)
        } else {
            content
        }
    }
}

private extension EnvironmentValues {
    var toolbarHint: TabTitleHint? {
        get { self[ToolbarHintKey.self] }
        set { self[ToolbarHintKey.self] = newValue }
    }
}

extension View {
    func toolbarHints() -> some View { modifier(ToolbarHints()) }
    func toolbarHint(_ label: String) -> some View { modifier(ToolbarHintLabel(label: label)) }
    func resetToolbarHintOnHover() -> some View { modifier(ToolbarHintLabel(label: nil)) }
}

struct NativeTabList: NSViewRepresentable {
    @ObservedObject private var theme = PerchTheme.shared
    @ObservedObject var store: Store
    let scope: WindowScope
    var compact = false
    var expansion: CGFloat = 1
    var targetViewportHeight: CGFloat = 0
    func makeCoordinator() -> Coordinator { Coordinator(store: store, scope: scope) }
    func makeNSView(context: Context) -> TabListContainer {
        let table = TabTable()
        table.wantsLayer = true
        table.autoresizingMask = [.width]
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tab"))
        column.minWidth = 0
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = TabSelectionRow.rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.style = .plain
        table.draggingDestinationFeedbackStyle = .none
        table.allowsEmptySelection = true
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.action = #selector(Coordinator.clicked(_:))
        table.registerForDraggedTypes([.string, .fileURL])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.closeTab = { [weak store] id in store?.close(id) }
        table.isTabOpen = { [weak store] id in store?.tabs.contains(where: { $0.id == id }) == true }
        table.prepareSelection = { [weak table, weak store] in
            if let panel = table?.window as? Panel { panel.prepareForTabSelection() }
            else { store?.prepareTabSelection?() }
        }
        table.tabMenu = { [weak coordinator = context.coordinator] index in coordinator?.menu(index) }
        table.applyPreviewOrder = { [weak table, weak coordinator = context.coordinator] order in
            guard let table else { return }
            coordinator?.applyPreviewOrder(order, to: table)
        }
        table.updateDragPosition = { [weak table, weak coordinator = context.coordinator] point in
            guard let table else { return [] }
            return coordinator?.updateDragPosition(point, in: table) ?? []
        }
        table.resetGroupPreview = { [weak table, weak coordinator = context.coordinator] in
            guard let table else { return }
            coordinator?.resetGroupPreview(table)
        }
        let container = TabListContainer()
        store.windowedTabLists[scope.groupID] = { [weak container] in container?.window != nil }
        container.expansion = expansion
        let scroll = container.scroll
        scroll.documentView = table
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets()
        scroll.hasVerticalScroller = false
        scroll.useTransientScrollers()
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        return container
    }
    func updateNSView(_ container: TabListContainer, context: Context) {
        container.expansion = expansion
        container.targetViewportHeight = targetViewportHeight
        let scroll = container.scroll
        guard let table = scroll.documentView as? TabTable else { return }
        scroll.hasVerticalScroller = false
        context.coordinator.store = store
        context.coordinator.scope = scope
        context.coordinator.expansion = expansion
        context.coordinator.update(table, compact: compact, theme: theme.selection)
        container.needsLayout = true
    }
    static func dismantleNSView(_ container: TabListContainer, coordinator: Coordinator) {
        coordinator.store.windowedTabLists.removeValue(forKey: coordinator.scope.groupID)
        coordinator.editor.dismiss(immediate: true, restoreFocus: false)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var store: Store {
            didSet {
                if scope.store !== store { scope = WindowScope(store: store, groupID: scope.groupID) }
            }
        }
        var scope: WindowScope
        var tabs: [Tab] = [] { didSet { tabByID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) }) } }
        private var tabByID: [UUID: Tab] = [:]
        var rows: [TabListRow] = []
        var compact = false
        var expansion: CGFloat = 1
        var updating = false
        private var storeIDs: [UUID] = []
        private var storeRows: [TabListRow] = []
        private var storeMembership: [UUID?] = []
        private var previewTabs: [Tab]?
        private var draggingGroup: UUID?
        private var dropGroup: UUID?
        private var groupDropValid = false
        private weak var table: TabTable?
        private var wipeRows: [Int: (view: TabGroupRailView, offset: Int, count: Int)] = [:]
        private var rowWipes: [UUID: TabRowWipe] = [:]
        private var rowIndexes: [UUID: Int] = [:]
        private var rowHeights: [CGFloat] = []
        private var wipeUpdatePending = false
        private var presentsRowWipes = false
        private var nativeWipeInput = false
        private var presentedRows: [Int: TabSelectionRow] = [:]
        private var wipeGeometry: [(row: Int, height: CGFloat, offset: CGFloat)] = []
        private var lastTabs: [Tab]?
        private var lastGroups: [TabGroup] = []
        private var lastIcons: [UUID: NSImage] = [:]
        private var lastSelection: UUID?
        private var lastExpansion: CGFloat = -1
        let editor = PerchDropdownWindow()
        init(store: Store, scope: WindowScope) { self.store = store; self.scope = scope }
        convenience init(store: Store) { self.init(store: store, scope: WindowScope(store: store)) }
        func update(_ table: TabTable, compact: Bool, theme: ThemeColor) {
            updating = true
            defer { updating = false }
            self.table = table
            let activeTabs = scope.tabs
            let selection = scope.selected
            // SwiftUI also calls this for each viewport-height frame; only changed data needs a new projection.
            if table.dragID == nil, previewTabs == nil, draggingGroup == nil,
               lastTabs == activeTabs, lastGroups == store.tabGroups, lastIcons == store.icons,
               lastSelection == selection, self.compact == compact, table.theme == theme {
                if lastExpansion != expansion {
                    lastExpansion = expansion
                    updateWipeHeights(table, refreshDecoration: true)
                }
                return
            }
            if table.theme != theme {
                table.theme = theme
                table.enumerateAvailableRowViews { row, _ in
                    if let row = row as? TabSelectionRow { row.theme = theme }
                    row.needsDisplay = true
                }
            }
            let incomingIDs = activeTabs.map(\.id)
            let targetRows = TabListRow.rows(tabs: activeTabs, groups: scope.groups, selected: selection)
            let immediateLayout = store.consumeImmediateTabLayout(in: scope.groupID, rows: targetRows)
            if incomingIDs != storeIDs, !table.animatingGroups, table.dragID == nil, table.pressedID == nil {
                nativeWipeInput = false
            }
            if let container = table.enclosingScrollView?.superview as? TabListContainer {
                if let selected = selection, selected != lastSelection, !storeIDs.contains(selected) {
                    container.insertionToReveal = selected
                } else if container.insertionToReveal != selection {
                    container.insertionToReveal = nil
                }
            }
            var startingWipes: [TabRowWipe] = []
            if immediateLayout {
                // Repeated keys can add rows faster than AppKit lays out its visible range.
                // Commit both closing placeholders and new rows before the next key event.
                for wipe in rowWipes.values {
                    wipe.changed = nil
                    wipe.removeFromSuperview()
                }
                rowWipes.removeAll()
            } else if !storeIDs.isEmpty, table.window != nil, table.dragID == nil,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
               let container = table.enclosingScrollView?.superview {
                let incoming = Set(incomingIDs), previous = Set(storeIDs)
                for tab in tabs where !incoming.contains(tab.id) {
                    guard let position = rowIndexes[tab.id] else { continue }
                    let height = table.visualRect(ofRow: position).height
                    rowWipes.removeValue(forKey: tab.id)?.removeFromSuperview()
                    let wipe = TabRowWipe(tab: tab, image: lastIcons[tab.id], position: position, closing: true, height: height)
                    rowWipes[tab.id] = wipe; container.addSubview(wipe); startingWipes.append(wipe)
                }
                for tab in activeTabs where !previous.contains(tab.id) {
                    let wipe = rowWipes[tab.id] ?? TabRowWipe(tab: tab, position: 0, closing: false, height: 0)
                    wipe.closing = false
                    rowWipes[tab.id] = wipe; container.addSubview(wipe); startingWipes.append(wipe)
                }
            }
            if table.dragID != nil && (incomingIDs != storeIDs || targetRows != storeRows ||
                                      activeTabs.map(\.groupID) != storeMembership) {
                table.clearDrag(); previewTabs = nil; draggingGroup = nil; groupDropValid = false
            }
            if let previewTabs {
                let current = Dictionary(uniqueKeysWithValues: activeTabs.map { ($0.id, $0) })
                tabs = previewTabs.compactMap { preview in
                    guard var tab = current[preview.id] else { return nil }
                    tab.groupID = preview.groupID
                    return tab
                }
            } else if table.dragID == nil { tabs = activeTabs }
            else {
                let current = Dictionary(uniqueKeysWithValues: activeTabs.map { ($0.id, $0) })
                tabs = tabs.compactMap { current[$0.id] }
            }
            storeIDs = incomingIDs
            storeRows = targetRows
            storeMembership = activeTabs.map(\.groupID)
            if self.compact != compact {
                table.middle.cancel()
                table.clearHover()
            }
            self.compact = compact
            lastTabs = activeTabs; lastGroups = store.tabGroups; lastIcons = store.icons
            lastSelection = selection; lastExpansion = expansion
            render(table, immediately: immediateLayout)
            if !startingWipes.isEmpty { table.clearHover(); table.animatingRows = true }
            for wipe in startingWipes {
                wipe.changed = { [weak self, weak table, weak wipe] in
                    guard let self, let table, let wipe, self.rowWipes[wipe.tab.id] === wipe else { return }
                    self.scheduleWipeUpdate(table)
                }
            }
            for wipe in startingWipes {
                wipe.animate(to: wipe.closing ? 0 : 1) { [weak self, weak table, weak wipe] in
                    guard let self, let table, let wipe, self.rowWipes[wipe.tab.id] === wipe else { return }
                    wipe.finished = true
                    self.scheduleWipeUpdate(table)
                }
            }
            finishPageInsertions()
        }

        private func finishPageInsertions() {
            let ready = store.pendingInternalPageLoads.filter { storeIDs.contains($0) && rowWipes[$0] == nil }
            guard !ready.isEmpty else { return }
            // Give the native layout transaction its own turn before creating any WebKit views.
            DispatchQueue.main.async { [weak store] in
                for id in ready { store?.tabInsertionDidFinish(id) }
            }
        }

        private func displayedRows(_ table: TabTable, groups: [TabGroup], selection: UUID?) -> [TabListRow] {
            var result = TabListRow.rows(tabs: tabs, groups: groups, selected: selection, draggingGroup: draggingGroup)
            // Retain outgoing members until their wipe reaches zero; keep the active temporary row visible.
            if let container = table.enclosingScrollView?.superview as? TabListContainer,
               container.window != nil, table.dragID == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                for group in groups where group.collapsed &&
                    (container.railViews[group.id]?.progress ?? 0) > 0 {
                    guard let header = result.firstIndex(of: .group(group.id)) else { continue }
                    let members = tabs.filter { $0.groupID == group.id }
                    if members.contains(where: { $0.id == selection }) { result.remove(at: header + 1) }
                    result.insert(contentsOf: members.map { .tab($0.id) }, at: header + 1)
                }
            }
            let closing = rowWipes.values.filter(\.closing).sorted {
                (rowIndexes[$0.tab.id] ?? $0.position) > (rowIndexes[$1.tab.id] ?? $1.position)
            }
            for wipe in closing {
                let position = rowIndexes[wipe.tab.id] ?? wipe.position
                // Resolve from the displayed order, which includes other outgoing rows.
                let anchors = rows.dropFirst(position + 1)
                let index = anchors.lazy.compactMap { anchor in result.firstIndex(of: anchor) }.first
                result.insert(.tab(wipe.tab.id), at: index ?? min(position, result.count))
            }
            return result
        }
        private func render(_ table: TabTable, immediately: Bool = false) {
            let wasPresentingWipes = table.presentedRowRect != nil
            let groups = scope.groups
            let selection = scope.selected
            let oldIDs = rows.map(\.id)
            rows = displayedRows(table, groups: groups, selection: selection)
            rowIndexes = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
            let container = table.enclosingScrollView?.superview as? TabListContainer
            if rowWipes.isEmpty { nativeWipeInput = false }
            presentsRowWipes = !rowWipes.isEmpty && !nativeWipeInput && table.dragID == nil
                && !table.animatingGroups && !groups.contains { group in
                    guard let rail = container?.railViews[group.id] else { return false }
                    return rail.expanded == group.collapsed
                }
            let newIDs = rows.map(\.id)
            if oldIDs != newIDs || !presentsRowWipes { restorePresentedRows(table) }
            table.ids = newIDs
            table.groupIDs = Set(groups.map(\.id))
            if let container {
                container.railViews.values.forEach { $0.changed = nil }
                let railTabs = tabs + rowWipes.values.filter(\.closing).map(\.tab)
                let counts = railTabs.reduce(into: [UUID: Int]()) { counts, tab in
                    if let id = tab.groupID { counts[id, default: 0] += 1 }
                }
                let selectedGroup = selection.flatMap { tabByID[$0]?.groupID }
                container.updateRails(rows.indices.compactMap { start in
                    guard case .group(let id) = rows[start],
                          let group = groups.first(where: { $0.id == id }) else { return nil }
                    let count = counts[id, default: 0]
                    var end = start
                    while end + 1 < rows.count, case .tab(let tabID) = rows[end + 1],
                          displayedTab(tabID)?.groupID == id { end += 1 }
                    return count > 0 ? (id: id, rows: start...end, color: group.color.color,
                                        expanded: !group.collapsed && draggingGroup != id,
                                        retained: selectedGroup == id) : nil
                }, animated: !oldIDs.isEmpty && table.dragID == nil)
                wipeRows = [:]
                var offsets: [UUID: Int] = [:]
                let membership = Dictionary(uniqueKeysWithValues: railTabs.map { ($0.id, $0.groupID) })
                for (row, entry) in rows.enumerated() {
                    guard case .tab(let id) = entry, let groupID = membership[id] ?? nil,
                          let view = container.railViews[groupID],
                          id != selection else { continue }
                    let sticky = selectedGroup == groupID
                    wipeRows[row] = (view, offsets[groupID, default: 0], counts[groupID, default: 0] - (sticky ? 1 : 0))
                    offsets[groupID, default: 0] += 1
                }
            }
            if oldIDs != newIDs {
                let oldSet = Set(oldIDs), newSet = Set(newIDs)
                // Finishing a neighboring close must not cancel a stationary press on a live tab.
                if oldIDs.filter(newSet.contains) != newIDs.filter(oldSet.contains) { table.middle.cancel() }
                let removed = IndexSet(oldIDs.indices.filter { !newSet.contains(oldIDs[$0]) })
                let inserted = IndexSet(newIDs.indices.filter { !oldSet.contains(newIDs[$0]) })
                var previous = oldIDs.filter { newSet.contains($0) }
                for index in inserted {
                    previous.insert(newIDs[index], at: index)
                }
                table.animationRevision += 1
                let revision = table.animationRevision
                table.animatingRows = true
                NSAnimationContext.runAnimationGroup { context in
                    // Disclosure already animates row heights; a second row-frame animation would rebound on reversal.
                    context.duration = immediately || wasPresentingWipes || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ||
                        !rowWipes.isEmpty || (!table.groupIDs.isEmpty && table.dragID == nil) ? 0 : 0.2
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    table.beginUpdates()
                    table.removeRows(at: removed, withAnimation: [])
                    table.insertRows(at: inserted, withAnimation: [])
                    table.endUpdates()
                    if previous != newIDs {
                        for (destination, id) in newIDs.enumerated() {
                            let source = previous.firstIndex(of: id)!
                            if source != destination {
                                previous.insert(previous.remove(at: source), at: destination)
                                table.moveRow(at: source, to: destination)
                            }
                        }
                    }
                } completionHandler: { [weak self, weak table] in
                    MainActor.assumeIsolated {
                        guard let self, let table, table.animationRevision == revision else { return }
                        table.animatingRows = !self.rowWipes.isEmpty
                        table.refreshHover()
                    }
                }
            }
            if let selected = newIDs.firstIndex(where: { $0 == selection }) {
                table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            } else { table.deselectAll(nil) }
            let visible = table.rows(in: table.visibleRect)
            if visible.location != NSNotFound {
                for row in visible.location..<min(NSMaxRange(visible), rows.count) {
                    configure(table.view(atColumn: 0, row: row, makeIfNecessary: false), row: row, table: table)
                    if let view = table.rowView(atRow: row, makeIfNecessary: false) as? TabSelectionRow {
                        decorate(view, row: row)
                    }
                }
            }
            rowHeights = rows.indices.map { table.rect(ofRow: $0).height }
            updateWipeHeights(table, allRows: true)
            container?.railViews.values.forEach { view in
                view.changed = { [weak self, weak table, weak view] in
                    guard let self, let table, let view else { return }
                    // The rail draws its progress directly, so its row geometry must update in the same callback.
                    if view.progress == 0 && !view.expanded {
                        let wasUpdating = self.updating
                        self.updating = true
                        self.render(table)
                        self.updating = wasUpdating
                    } else { self.updateWipeHeights(table, refreshDecoration: true) }
                }
            }
            table.refreshDragPlaceholder()
            // A zero-duration update can finish while progress callbacks are being reconfigured.
            if rows != displayedRows(table, groups: groups, selection: selection) { render(table) }
        }
        // AppKit retains full-height rows; the existing wipe progress positions and clips
        // only the row views intersecting the viewport. The model commits in render().
        private func presentWipes(_ table: TabTable, in container: TabListContainer) {
            var offset: CGFloat = 0
            wipeGeometry = rowWipes.compactMap { id, wipe in
                rowIndexes[id].map { (row: $0, height: max(0.001, TabSelectionRow.rowHeight * wipe.progress)) }
            }.sorted { $0.row < $1.row }.map { row, height in
                let entry = (row, height, offset)
                offset += height - table.rect(ofRow: row).height
                return entry
            }
            if table.presentedRowRect == nil {
                table.presentedRowRect = { [weak self, weak table] row in
                    guard let self, let table else { return .zero }
                    return self.wipeRect(row, in: table)
                }
                container.updatePresentedRows = { [weak self, weak table] in
                    guard let self, let table, !self.updating else { return }
                    self.positionPresentedRows(table)
                }
                container.preparePointerInput = { [weak self, weak table, weak container] point, type in
                    guard let self, let table, let container else { return }
                    let location = table.convert(point, from: container)
                    let nativeRow = table.row(at: location)
                    if type != .scrollWheel, nativeRow >= 0,
                       self.wipeRect(nativeRow, in: table).contains(location) { return }
                    // Let AppKit handle mouse and scroll events with its own geometry.
                    self.nativeWipeInput = true
                    self.restorePresentedRows(table)
                    self.presentsRowWipes = false
                    self.updateWipeHeights(table, allRows: true)
                }
            }
            container.revealInsertion()
            positionPresentedRows(table)
        }
        private func wipeRect(_ row: Int, in table: TabTable) -> NSRect {
            var rect = table.rect(ofRow: row)
            var low = 0, high = wipeGeometry.count
            while low < high {
                let mid = (low + high) / 2
                if wipeGeometry[mid].row < row { low = mid + 1 } else { high = mid }
            }
            if low < wipeGeometry.count {
                let entry = wipeGeometry[low]
                rect.origin.y += entry.offset
                if entry.row == row { rect.size.height = entry.height }
            } else if let last = wipeGeometry.last {
                rect.origin.y += last.offset + last.height - table.rect(ofRow: last.row).height
            }
            return rect
        }
        private func positionPresentedRows(_ table: TabTable) {
            let viewport = table.visibleRect
            var low = 0, high = table.numberOfRows
            while low < high {
                let mid = (low + high) / 2
                if wipeRect(mid, in: table).maxY <= viewport.minY { low = mid + 1 } else { high = mid }
            }
            var visible: [Int: TabSelectionRow] = [:]
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            table.enumerateAvailableRowViews { view, row in
                guard row >= 0, row < table.numberOfRows, let view = view as? TabSelectionRow else { return }
                visible[row] = view
            }
            for row in low..<table.numberOfRows {
                let rect = wipeRect(row, in: table)
                if rect.minY >= viewport.maxY { break }
                if visible[row] == nil {
                    _ = table.view(atColumn: 0, row: row, makeIfNecessary: true)
                    visible[row] = table.rowView(atRow: row, makeIfNecessary: false) as? TabSelectionRow
                }
            }
            for (row, view) in visible {
                let rect = wipeRect(row, in: table)
                if view.frame.origin != rect.origin { view.setFrameOrigin(rect.origin) }
                if view.frame.size != rect.size { view.setFrameSize(rect.size) }
            }
            presentedRows = visible
            CATransaction.commit()
        }
        private func restorePresentedRows(_ table: TabTable) {
            for (row, view) in presentedRows where table.row(for: view) == row {
                view.frame = table.rect(ofRow: row)
            }
            presentedRows.removeAll()
            table.presentedRowRect = nil
            let container = table.enclosingScrollView?.superview as? TabListContainer
            container?.updatePresentedRows = nil
            container?.preparePointerInput = nil
        }
        private func scheduleWipeUpdate(_ table: TabTable) {
            guard !wipeUpdatePending else { return }
            wipeUpdatePending = true
            DispatchQueue.main.async { [weak self, weak table] in
                guard let self, let table else { return }
                self.wipeUpdatePending = false
                let finished = self.rowWipes.values.filter(\.finished)
                for wipe in finished {
                    wipe.changed = nil
                    self.rowWipes[wipe.tab.id] = nil
                    wipe.removeFromSuperview()
                }
                let wasUpdating = self.updating
                self.updating = true
                if !finished.isEmpty { self.render(table) }
                else { self.updateWipeHeights(table) }
                self.updating = wasUpdating
                table.animatingRows = !self.rowWipes.isEmpty
                table.refreshHover()
                if !finished.isEmpty { self.finishPageInsertions() }
            }
        }
        private func updateWipeHeights(_ table: TabTable, allRows: Bool = false, refreshDecoration: Bool = false) {
            let wasUpdating = updating
            updating = true
            defer { updating = wasUpdating }
            let container = table.enclosingScrollView?.superview as? TabListContainer
            let groupsWereAnimating = table.animatingGroups
            table.animatingGroups = container?.railViews.values.contains { $0.progress != ($0.expanded ? 1 : 0) } == true
            if !groupsWereAnimating && table.animatingGroups { table.clearHover() }
            if presentsRowWipes && table.animatingGroups {
                restorePresentedRows(table)
                presentsRowWipes = false
                nativeWipeInput = true
            }
            if presentsRowWipes && !allRows && !refreshDecoration, let container {
                presentWipes(table, in: container)
                container.updateRailOrigins()
                return
            }
            var candidates = allRows ? IndexSet(rows.indices) : IndexSet(wipeRows.keys)
            for id in rowWipes.keys { if let row = rowIndexes[id] { candidates.insert(row) } }
            var changed = IndexSet()
            for row in candidates where row < rowHeights.count && row < table.numberOfRows {
                let height = tableView(table, heightOfRow: row)
                if abs(rowHeights[row] - height) > 0.0001 {
                    rowHeights[row] = height
                    changed.insert(row)
                }
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                if !changed.isEmpty { table.noteHeightOfRows(withIndexesChanged: changed) }
                table.layoutSubtreeIfNeeded()
                // A row wipe changes geometry only; group disclosure and sidebar width change decoration.
                guard allRows || refreshDecoration else { return }
                table.enumerateAvailableRowViews { view, row in
                    guard self.rows.indices.contains(row) else { return }
                    switch self.rows[row] {
                    case .tab(let id):
                        (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TabCell)?
                            .setGroupExpansion(self.groupExpansion(id))
                        if let view = view as? TabSelectionRow { self.decorate(view, row: row) }
                    case .group:
                        (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TabGroupCell)?
                            .expansion = self.expansion
                    }
                }
            }
            // The selected insertion and neighboring rows can still grow after selection.
            container?.insertingRows = !rowWipes.isEmpty
            if presentsRowWipes, let container { presentWipes(table, in: container) }
            else { container?.revealInsertion() }
            container?.updateRailOrigins()
            if groupsWereAnimating && !table.animatingGroups { table.refreshHover() }
        }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            if rows.indices.contains(row), let wipe = rowWipes[rows[row].id] {
                return presentsRowWipes ? TabSelectionRow.rowHeight :
                    max(0.001, TabSelectionRow.rowHeight * wipe.progress)
            }
            guard let wipe = wipeRows[row] else { return TabSelectionRow.rowHeight }
            return max(0.001, min(TabSelectionRow.rowHeight,
                (CGFloat(wipe.count) * wipe.view.progress - CGFloat(wipe.offset)) * TabSelectionRow.rowHeight))
        }
        func applyPreviewOrder(_ order: [UUID], to table: TabTable) {
            guard Set(order) == Set(tabs.map(\.id)) else { return }
            updating = true
            defer { updating = false }
            let current = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
            var previous = tabs.map(\.id)
            tabs = order.compactMap { current[$0] }; table.ids = order
            rows = order.map { .tab($0) }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
                for (destination, id) in order.enumerated() {
                    let source = previous.firstIndex(of: id)!
                    if source != destination {
                        previous.insert(previous.remove(at: source), at: destination)
                        table.moveRow(at: source, to: destination)
                    }
                }
            }
            if let selected = order.firstIndex(where: { $0 == scope.selected }) {
                table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            }
            table.refreshDragPlaceholder()
        }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        private func decorate(_ view: TabSelectionRow, row: Int) {
            var color: NSColor?
            var inset: CGFloat = 0
            if rows.indices.contains(row), case .tab(let id) = rows[row],
               let groupID = displayedTab(id)?.groupID,
               let group = store.tabGroups.first(where: { $0.id == groupID }) {
                color = compact || groupExpansion(id) == 0 ? nil : group.color.color
                inset = 7 * groupExpansion(id)
            }
            guard view.groupColor != color || view.extraLeadingInset != inset else { return }
            view.groupColor = color; view.extraLeadingInset = inset
            view.needsDisplay = true
        }
        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let view = TabSelectionRow()
            view.horizontalInset = 2
            view.theme = (tableView as? TabTable)?.theme ?? .blue
            view.dragPlaceholder = rows.indices.contains(row) && rows[row].id == (tableView as? TabTable)?.dragID
            decorate(view, row: row)
            view.wantsLayer = true
            view.layerContentsRedrawPolicy = .duringViewResize
            view.layer?.needsDisplayOnBoundsChange = true
            return view
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? TabTable else { return }
            let id: UUID
            if let pressed = table.pressedID {
                guard !table.groupIDs.contains(pressed), tabs.contains(where: { $0.id == pressed }) else { return }
                id = pressed
            } else {
                guard rows.indices.contains(table.selectedRow), case .tab(let selected) = rows[table.selectedRow] else { return }
                id = selected
            }
            scope.activate(id)
        }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            guard rows.indices.contains(row) else { return false }
            if case .group = rows[row] { return false }
            return true
        }
        @objc func clicked(_ sender: TabTable) {
            guard !updating, sender.dragID == nil else { return }
            let id = sender.pressedID ?? (rows.indices.contains(sender.clickedRow) ? rows[sender.clickedRow].id : nil)
            guard let id, sender.groupIDs.contains(id) else { return }
            store.toggleTabGroup(id)
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let table = tableView as? TabTable else { return nil }
            if case .group = rows[row] {
                let cell = (table.makeView(withIdentifier: .init("tabGroupCell"), owner: self) as? TabGroupCell) ?? TabGroupCell()
                configure(cell, row: row, table: table)
                return cell
            }
            let cell = (tableView.makeView(withIdentifier: .init("tabCell"), owner: self) as? TabCell) ?? TabCell()
            configure(cell, row: row, table: table)
            cell.closeButton.target = self
            cell.closeButton.action = #selector(close(_:))
            return cell
        }
        private func configure(_ view: NSView?, row: Int, table: TabTable) {
            switch rows[row] {
            case .tab(let id):
                guard let tab = displayedTab(id) else { return }
                // Closed rows retain their displayed content until the wipe releases them.
                let image = rowWipes[id]?.closing == true ? rowWipes[id]?.image : store.icons[id]
                (view as? TabCell)?.configure(tab, image: image, compact: compact, expansion: groupExpansion(id),
                                             dragPlaceholder: id == table.dragID)
            case .group(let id):
                guard var group = store.tabGroups.first(where: { $0.id == id }) else { return }
                if draggingGroup == id { group.collapsed = true }
                (view as? TabGroupCell)?.configure(group, compact: compact, expansion: expansion,
                                                 count: tabs.filter { $0.groupID == id }.count)
                (view as? TabGroupCell)?.dropTarget = groupDropValid && dropGroup == id
                (view as? TabGroupCell)?.toggle = { [weak store] in store?.toggleTabGroup(id) }
                view?.alphaValue = id == table.dragID ? 0 : 1
            }
        }
        private func displayedTab(_ id: UUID) -> Tab? {
            tabByID[id] ?? rowWipes[id]?.tab
        }
        private func groupExpansion(_ id: UUID) -> CGFloat {
            guard let groupID = displayedTab(id)?.groupID,
                  let container = table?.enclosingScrollView?.superview as? TabListContainer,
                  let rail = container.railViews[groupID] else { return 0 }
            return expansion * rail.progress
        }
        @objc private func close(_ sender: NSButton) {
            if let value = sender.identifier?.rawValue, let id = UUID(uuidString: value) { store.close(id) }
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard rows.indices.contains(row), rows[row] != .group(TabGroup.agentID) else { return nil }
            let item = NSPasteboardItem()
            item.setString(rows[row].id.uuidString, forType: .string)
            return item
        }
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            guard let table = tableView as? TabTable, let row = rowIndexes.first,
                  let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) else { return }
            table.beginDrag(at: row)
            let image: NSImage
            if let cell = cell as? TabCell { image = cell.dragImage() }
            else { image = cell.dragPreview(radius: 9) ?? NSImage(size: cell.bounds.size) }
            session.enumerateDraggingItems(options: [], for: table, classes: [NSPasteboardItem.self], searchOptions: [:]) {
                item, _, _ in
                let frame = table.rect(ofRow: row).insetBy(dx: 1, dy: 0)
                item.setDraggingFrame(frame, contents: image)
            }
            session.animatesToStartingPositionsOnCancelOrFail = true
            if case .group(let id) = rows[row] {
                draggingGroup = id
                updating = true; render(table); updating = false
            } else { table.refreshDragPlaceholder() }
        }
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            guard let table = tableView as? TabTable else { return }
            table.endDragPreview()
            update(table, compact: compact, theme: table.theme)
        }
        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            guard let table = tableView as? TabTable, info.draggingSource as? NSTableView === table,
                  table.dragID != nil else { return [] }
            let point = table.convert(info.draggingLocation, from: nil)
            return updateDragPosition(point, in: table)
        }
        func updateDragPosition(_ point: NSPoint, in table: TabTable) -> NSDragOperation {
            if !scope.groups.isEmpty { return updateGroupedDrag(point, in: table) }
            guard let dragID = table.dragID else { return [] }
            let visible = scope.tabs
            guard let source = visible.firstIndex(where: { $0.id == dragID }) else { return [] }
            let proposed = Int(floor(point.y / (table.rowHeight + table.intercellSpacing.height)))
            let group = visible.indices.filter { visible[$0].pinned == visible[source].pinned }
            guard let first = group.first, let last = group.last else { return [] }
            let destination = min(max(first, proposed), last)
            let insertion = destination > source ? destination + 1 : destination
            guard scope.canMove(dragID, to: insertion) else { return [] }
            table.dragInsertion = insertion
            table.previewDrag(to: destination)
            table.setDropRow(destination, dropOperation: .above)
            return .move
        }
        func resetGroupPreview(_ table: TabTable) {
            guard previewTabs != nil || draggingGroup != nil else { return }
            previewTabs = nil; draggingGroup = nil; groupDropValid = false
            tabs = scope.tabs
            updating = true; render(table); updating = false
        }

        // Header/row bodies join a group; the leading gutter and outer edges leave it.
        // Resolve against the displayed rows, but calculate every preview from committed tabs.
        func updateGroupedDrag(_ point: NSPoint, in table: TabTable) -> NSDragOperation {
            guard let id = table.dragID, !rows.isEmpty else { return [] }
            let visible = scope.tabs
            let movingGroup = store.tabGroups.contains { $0.id == id }
            if movingGroup { draggingGroup = id }
            let row = min(max(0, Int(floor(point.y / table.rowHeight))), rows.count - 1)
            let target = rows[row]
            let localY = point.y - CGFloat(row) * table.rowHeight
            if target.id == id && (movingGroup || (point.x >= 8 && localY < table.rowHeight - 7)) { return .move }
            var insertion = visible.count
            var groupID: UUID?
            if point.y < 0 { insertion = visible.filter(\.pinned).count }
            else if point.y >= CGFloat(rows.count) * table.rowHeight { insertion = visible.count }
            else {
                switch target {
                case .group(let targetID):
                    let members = visible.indices.filter { visible[$0].groupID == targetID }
                    guard let first = members.first, let last = members.last else { return [] }
                    if movingGroup { insertion = localY < table.rowHeight / 2 ? first : last + 1 }
                    else if localY < 7 || point.x < 8 { insertion = first }
                    else { insertion = first; groupID = targetID }
                case .tab(let targetID):
                    guard let index = visible.firstIndex(where: { $0.id == targetID }) else { return [] }
                    let tab = displayedTab(targetID) ?? visible[index]
                    groupID = movingGroup ? nil : tab.groupID
                    insertion = index + (localY >= table.rowHeight / 2 ? 1 : 0)
                    if let actualGroup = visible[index].groupID,
                       store.tabGroups.contains(where: { $0.id == actualGroup && $0.collapsed }),
                       let last = visible.lastIndex(where: { $0.groupID == actualGroup }) {
                        insertion = last + 1
                    }
                    if let currentGroup = tab.groupID {
                        let members = visible.indices.filter { visible[$0].groupID == currentGroup }
                        guard let first = members.first, let last = members.last else { return [] }
                        let isEnd = row + 1 == rows.count || {
                            if case .tab(let next) = rows[row + 1] { return tabs.first { $0.id == next }?.groupID != currentGroup }
                            return true
                        }()
                        if movingGroup || point.x < 8 || (isEnd && localY >= table.rowHeight - 7) {
                            groupID = nil
                            insertion = movingGroup || (isEnd && localY >= table.rowHeight - 7) ? last + 1 :
                                (localY < table.rowHeight / 2 ? first : last + 1)
                        }
                    }
                }
            }
            let result = movingGroup ? store.previewMovingGroup(id, to: insertion) :
                store.previewMovingTab(id, to: insertion, groupID: groupID)
            guard let result else { groupDropValid = false; return [] }
            table.dragInsertion = insertion; dropGroup = groupID; groupDropValid = true
            previewTabs = result; tabs = result
            updating = true; render(table); updating = false
            table.setDropRow(-1, dropOperation: .above)
            return .move
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            guard let table = tableView as? TabTable, let insertion = table.dragInsertion,
                  let raw = info.draggingPasteboard.string(forType: .string), let id = UUID(uuidString: raw),
                  info.draggingSource as? NSTableView === table, id == table.dragID else { return false }
            if !scope.groups.isEmpty {
                guard groupDropValid else { return false }
                let isGroup = store.tabGroups.contains { $0.id == id }
                let destinationGroup = dropGroup
                previewTabs = nil; draggingGroup = nil; groupDropValid = false
                table.clearDrag()
                if isGroup { store.moveTabGroup(id, to: insertion) }
                else { store.moveTab(id, to: insertion, groupID: destinationGroup) }
                update(table, compact: compact, theme: table.theme)
                return true
            }
            guard scope.canMove(id, to: insertion) else { return false }
            table.clearDrag()
            scope.move(id, to: insertion)
            return true
        }
        func editGroup(_ id: UUID) {
            guard let table, let row = rows.firstIndex(of: .group(id)) else { return }
            let anchor = table.rect(ofRow: row).intersection(table.visibleRect)
            guard !anchor.isEmpty else { return }
            editor.anchor = table
            editor.show(TabGroupEditor(store: store, id: id, dismiss: { [weak editor] in editor?.dismiss() },
                                       chooseIcon: { [weak self] in self?.chooseGroupIcon(id) })
                .fixedSize(horizontal: false, vertical: true), maxHeight: nil, beside: anchor)
        }
        private func chooseGroupIcon(_ id: UUID) {
            guard let group = store.tabGroups.first(where: { $0.id == id }) else { return }
            let current = group.barIconMode == .fixed ? group.barIconSymbol : nil
            editor.dismiss()
            DispatchQueue.main.async { [weak self] in
                IconLibraryPicker.present(currentSymbol: current) { [weak self] symbol in
                    self?.store.setTabGroupBarIcon(id, mode: .fixed, symbol: symbol)
                }
            }
        }
        func menu(_ row: Int) -> NSMenu? {
            guard rows.indices.contains(row) else { return nil }
            if case .group(let id) = rows[row] { editGroup(id); return nil }
            guard let tab = tabs.first(where: { $0.id == rows[row].id }) else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            func add(_ title: String, _ action: String, enabled: Bool = true, symbol: String? = nil) {
                let item = menu.addItem(withTitle: title, action: #selector(performMenu(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [tab.id.uuidString, action]
                item.isEnabled = enabled
                item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                item.showImageIfSupported()
            }
            add("在下方新增标签页", "new", symbol: "plus")
            if !tab.pinned && scope.isMain {
                let groups = NSMenu()
                func groupItem(_ title: String, action: String, symbol: String? = nil, color: TabGroupColor? = nil) {
                    let item = groups.addItem(withTitle: title, action: #selector(performMenu(_:)), keyEquivalent: "")
                    item.target = self; item.representedObject = [tab.id.uuidString, action]
                    if let color {
                        item.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
                            color.color.setFill()
                            NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5)).fill()
                            return true
                        }
                        item.image?.isTemplate = false
                    } else {
                        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                    }
                    item.showImageIfSupported()
                }
                groupItem("新建组", action: "group", symbol: "folder.badge.plus")
                let openGroups = scope.groups
                if !openGroups.isEmpty { groups.addItem(.separator()) }
                for group in openGroups {
                    groupItem(group.name.isEmpty ? "未命名分组" : group.name, action: "group:" + group.id.uuidString, color: group.color)
                    groups.items.last?.state = tab.groupID == group.id ? .on : .off
                }
                let item = menu.addItem(withTitle: "向群组中添加标签页", action: nil, keyEquivalent: "")
                item.submenu = groups
                item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                item.showImageIfSupported()
                if tab.groupID != nil { add("移出分组", "ungroup") }
            }
            menu.addItem(.separator())
            add("重新加载", "reload", enabled: !tab.address.isEmpty, symbol: "arrow.clockwise")
            add("重命名…", "rename")
            add("复制", "duplicate", symbol: "plus.square.on.square")
            if scope.isMain { add(tab.pinned ? "取消固定" : "固定", "pin", symbol: tab.pinned ? "pin.slash" : "pin") }
            menu.addItem(.separator())
            add("将此标签页加入书签", "bookmark", enabled: !tab.isHome, symbol: "bookmark")
            add("复制网址", "copy", enabled: !tab.address.isEmpty)
            menu.addItem(.separator())
            add("关闭", "close", symbol: "xmark")
            add("关闭其他标签页", "others")
            add("关闭下方标签页", "below")
            menu.addItem(.separator())
            add("重新打开关闭的标签页", "reopen", enabled: store.canReopen(groupID: scope.groupID), symbol: "return")
            return menu.alignContextMenuIcons()
        }
        @objc private func performMenu(_ sender: NSMenuItem) {
            guard let args = sender.representedObject as? [String], args.count == 2,
                  let id = UUID(uuidString: args[0]), let tab = store.tabs.first(where: { $0.id == id }) else { return }
            switch args[1] {
            case "new": scope.newTab(after: id)
            case "reload": store.reload(id)
            case "rename": rename(tab)
            case "duplicate": scope.duplicate(tab, after: id)
            case "pin": store.pin(id)
            case "bookmark": _ = store.add(title: tab.displayTitle, address: tab.address)
            case "copy": copyAddress(tab.address)
            case "close": store.close(id)
            case "others": store.closeOthers(id)
            case "below": store.closeOthers(id, below: true)
            case "reopen": store.reopen(groupID: scope.groupID)
            case "group":
                if let groupID = store.createTabGroup(id), let table {
                    update(table, compact: compact, theme: table.theme)
                    editGroup(groupID)
                }
            case "ungroup":
                if let groupID = tab.groupID,
                   let last = scope.tabs.lastIndex(where: { $0.groupID == groupID }) {
                    store.moveTab(id, to: last + 1, groupID: nil)
                }
            default:
                if args[1].hasPrefix("group:"), let groupID = UUID(uuidString: String(args[1].dropFirst(6))),
                   let last = scope.tabs.lastIndex(where: { $0.groupID == groupID }) {
                    store.moveTab(id, to: last + 1, groupID: groupID)
                }
            }
        }

        private func rename(_ tab: Tab) {
            guard let window = table?.window, window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = "重命名标签页"
            alert.informativeText = "留空可恢复自动标题。"
            alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消")
            let field = NSTextField(string: tab.displayTitle)
            field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
            field.setAccessibilityLabel("标签页名称")
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.beginSheetModal(for: window) { [weak store] response in
                if response == .alertFirstButtonReturn { store?.renameTab(tab.id, to: field.stringValue) }
            }
            field.selectText(nil)
        }
    }
}
