import AppKit
import Combine
import SwiftUI
import QuartzCore

private final class AIHistoryHeaderTitle: NSTextField {
    private var measuredTitle: NSAttributedString?
    private var measuredSize = NSSize.zero
    private var measuredScale: CGFloat = 0
    private var inkCenter: CGFloat?
    var opticalOffset: CGFloat {
        let scale = window?.backingScaleFactor ?? 2
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return 0 }
        if measuredTitle?.isEqual(to: attributedStringValue) == true,
           measuredSize == size, measuredScale == scale { return inkCenter ?? 0 }
        measuredTitle = attributedStringValue.copy() as? NSAttributedString
        measuredSize = size; measuredScale = scale
        inkCenter = nil
        let width = Int(ceil(size.width * scale)), height = Int(ceil(size.height * scale))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 0 }
        bitmap.size = size
        // Measure AppKit's actual fallback-font rendering once per title/layout, not the line box.
        cacheDisplay(in: bounds, to: bitmap)
        var weight = 0.0, moment = 0.0
        var pixel = [Int](repeating: 0, count: 4)
        for y in 0..<height {
            var rowWeight = 0.0
            for x in 0..<width {
                bitmap.getPixel(&pixel, atX: x, y: y)
                rowWeight += Double(pixel[3])
            }
            weight += rowWeight; moment += rowWeight * (Double(y) + 0.5)
        }
        if weight > 0 {
            let center = CGFloat(moment / weight) / scale
            // AppKit's positive centerY constraint constant moves text down.
            inkCenter = size.height / 2 - center
        }
        return inkCenter ?? 0
    }
}

final class AIHistoryChevron: NSView {
    // Cross-fades the right and down gradient arrows like the chat disclosures.
    private let rightArrow = CAGradientLayer()
    private let downArrow = CAGradientLayer()
    private var expanded = false
    private var zoom: CGFloat = 1
    static let glyphColor = NSColor(srgbRed: 0x97 / 255, green: 0xAC / 255, blue: 0xCB / 255, alpha: 1)
    private static let size: CGFloat = 12
    private static let rightPath: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 4.6, y: 2.5))
        path.addLine(to: CGPoint(x: 8.1, y: 6))
        path.addLine(to: CGPoint(x: 4.6, y: 9.5))
        return path
    }()
    private static let downPath: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 2.5, y: 7.4))
        path.addLine(to: CGPoint(x: 6, y: 3.9))
        path.addLine(to: CGPoint(x: 9.5, y: 7.4))
        return path
    }()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        configure(rightArrow, path: Self.rightPath)
        configure(downArrow, path: Self.downPath)
        layer?.addSublayer(rightArrow)
        layer?.addSublayer(downArrow)
        applyArrows(animated: false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func configure(_ arrow: CAGradientLayer, path: CGPath) {
        arrow.bounds = CGRect(x: 0, y: 0, width: Self.size, height: Self.size)
        arrow.colors = [
            CGColor(srgbRed: 0xA9 / 255, green: 0xBA / 255, blue: 0xD2 / 255, alpha: 1),
            CGColor(srgbRed: 0x6D / 255, green: 0x8B / 255, blue: 0xB6 / 255, alpha: 1)
        ]
        arrow.startPoint = CGPoint(x: 2 / Self.size, y: 10 / Self.size)
        arrow.endPoint = CGPoint(x: 10 / Self.size, y: 2 / Self.size)
        let shape = CAShapeLayer()
        shape.frame = arrow.bounds
        shape.path = path
        shape.fillColor = nil
        shape.strokeColor = NSColor.black.cgColor
        shape.lineWidth = 1.7
        shape.lineCap = .round
        shape.lineJoin = .round
        arrow.mask = shape
        arrow.actions = ["opacity": NSNull(), "transform": NSNull(), "position": NSNull(), "bounds": NSNull()]
    }
    private func arrowStates(_ expanded: Bool) -> [(opacity: Float, transform: CATransform3D)] {
        let states: [(opacity: Float, offset: CGPoint, scale: CGFloat)] = expanded
            ? [(0, CGPoint(x: 1.5, y: 0), 0.94), (1, .zero, 1)]
            : [(1, .zero, 1), (0, CGPoint(x: -1.5, y: 1), 0.94)]
        return states.map { state in
            let scale = state.scale * zoom
            let transform = CATransform3DScale(
                CATransform3DMakeTranslation(state.offset.x * zoom, state.offset.y * zoom, 0), scale, scale, 1)
            return (state.opacity, transform)
        }
    }
    private func applyArrows(animated: Bool) {
        let target = arrowStates(expanded)
        let previous = arrowStates(!expanded)
        let arrows = [rightArrow, downArrow]
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (index, arrow) in arrows.enumerated() {
            arrow.position = center
            arrow.transform = target[index].transform
            arrow.opacity = target[index].opacity
        }
        CATransaction.commit()
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for (index, arrow) in arrows.enumerated() {
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = previous[index].opacity; opacity.toValue = target[index].opacity
            opacity.duration = 0.2; opacity.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            let transform = CABasicAnimation(keyPath: "transform")
            transform.fromValue = NSValue(caTransform3D: previous[index].transform)
            transform.toValue = NSValue(caTransform3D: target[index].transform)
            transform.duration = 0.24; transform.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
            arrow.add(opacity, forKey: "opacity")
            arrow.add(transform, forKey: "transform")
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        applyArrows(animated: false)
    }
    func setPointerHover(_ hovered: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.backgroundColor = hovered ? NSColor(Style.mint).cgColor : nil
        layer?.cornerRadius = 5
        CATransaction.commit()
    }
    func setExpanded(_ expanded: Bool, animated: Bool, zoom: CGFloat) {
        let changed = self.expanded != expanded
        self.expanded = expanded; self.zoom = zoom
        applyArrows(animated: animated && changed)
    }
}

final class AIHistoryArchiveButton: NSButton {
    var pointerHovered = false {
        didSet { if oldValue != pointerHovered { needsDisplay = true } }
    }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (pointerHovered || window?.firstResponder === self) {
            NSColor(Style.mint).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        super.draw(dirtyRect)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        isEnabled ? super.hitTest(point) : nil
    }
}

final class AIHistoryProgress: NSProgressIndicator {
    private var displayObserver: NSObjectProtocol?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        style = .spinning; controlSize = .small
        isIndeterminate = true; isDisplayedWhenStopped = true
        setAccessibilityLabel("正在生成")
        displayObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.updateAnimation() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateAnimation() }
    private func updateAnimation() {
        if window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { startAnimation(nil) }
        else { stopAnimation(nil) }
    }
    deinit {
        if let displayObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayObserver) }
    }
}

final class AIHistoryCell: NSTableCellView {
    var zoom: CGFloat = 1
    var archive: (() -> Void)?
    var archiveButton: NSButton?
    var disclosure: AIHistoryChevron?
    var folder: NSImageView?
    var pinnedBadge: NSImageView?
    var progress: AIHistoryProgress?
    var titleTrailing: NSLayoutConstraint?
    var headerCenter: NSLayoutConstraint?
    fileprivate weak var headerTitle: AIHistoryHeaderTitle?
    private var hoverRevision = 0
    override func layout() {
        super.layout()
        if let headerCenter, let title = headerTitle {
            let offset = title.opticalOffset
            if abs(headerCenter.constant - offset) > 0.01 { headerCenter.constant = offset }
        }
    }
    func setDisclosure(expanded: Bool, animated: Bool) {
        folder?.image = DirectoryIcon.image(expanded: expanded)
        folder?.setAccessibilityLabel(expanded ? "已展开的目录" : "已收起的目录")
        disclosure?.setExpanded(expanded, animated: animated, zoom: zoom)
    }
    func setHovered(_ hovered: Bool, animated: Bool) {
        let showArchive = hovered && progress == nil && archiveButton != nil
        hoverRevision += 1
        let revision = hoverRevision
        layoutSubtreeIfNeeded()
        titleTrailing?.constant = (progress != nil || showArchive ? -38 : -8) * zoom
        if showArchive { archiveButton?.isHidden = false }
        archiveButton?.isEnabled = showArchive
        disclosure?.alphaValue = 0.9
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                archiveButton?.animator().alphaValue = showArchive ? 1 : 0
                pinnedBadge?.animator().alphaValue = showArchive ? 0 : 1
                layoutSubtreeIfNeeded()
            } completionHandler: { [weak self] in
                guard let self, self.hoverRevision == revision else { return }
                self.archiveButton?.isHidden = !showArchive
            }
        } else {
            archiveButton?.alphaValue = showArchive ? 1 : 0
            pinnedBadge?.alphaValue = showArchive ? 0 : 1
            archiveButton?.isHidden = !showArchive
            layoutSubtreeIfNeeded()
        }
    }
    @objc func archiveConversation() { archive?() }
}

final class AIHistoryRow: TabSelectionRow {
    private(set) var hovered = false
    var conversation = false
    var contentHeight: CGFloat = 32 * PerchTheme.shared.chatScale
    var topSpacing: CGFloat = 0
    private var tracking: NSTrackingArea?
    override func layout() {
        super.layout()
        layer?.masksToBounds = true
        for cell in subviews.compactMap({ $0 as? AIHistoryCell }) {
            cell.frame = NSRect(x: 0, y: 1 + topSpacing, width: bounds.width, height: contentHeight)
        }
    }
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? AIHistoryCell)?.setHovered(hovered, animated: false)
    }
    func setHovered(_ value: Bool, animated: Bool = true) {
        guard hovered != value else { return }
        hovered = value; needsDisplay = true
        subviews.compactMap { $0 as? AIHistoryCell }.forEach { $0.setHovered(value, animated: animated) }
    }
    override func drawBackground(in dirtyRect: NSRect) {
        if !conversation {
            NSColor(Style.sidebar).setFill()
            bounds.fill()
            return
        }
        super.drawBackground(in: dirtyRect)
        if hovered && !isSelected {
            theme.hover.setFill()
            let height = max(0, min(contentHeight, bounds.height - topSpacing - 1))
            let highlight = NSRect(x: horizontalInset + extraLeadingInset, y: 1 + topSpacing,
                                   width: max(0, bounds.width - 2 * horizontalInset - extraLeadingInset), height: height)
            NSBezierPath(roundedRect: highlight, xRadius: 6, yRadius: 6).fill()
        }
    }
    override func drawSelection(in dirtyRect: NSRect) {
        if conversation { super.drawSelection(in: dirtyRect) }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
        setHovered(window.map { $0.isKeyWindow && bounds.intersection(visibleRect).contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false)
    }
    private func updatePointer(_ point: NSPoint?) {
        setHovered(point != nil)
        for cell in subviews.compactMap({ $0 as? AIHistoryCell }) {
            if let button = cell.archiveButton as? AIHistoryArchiveButton {
                button.pointerHovered = point.map { button.bounds.contains(button.convert($0, from: nil)) } ?? false
            }
            if let disclosure = cell.disclosure {
                disclosure.setPointerHover(point.map { disclosure.bounds.contains(disclosure.convert($0, from: nil)) } ?? false)
            }
        }
    }
    override func mouseEntered(with event: NSEvent) { updatePointer(event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updatePointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { updatePointer(nil) }
}

final class AIHistoryTable: NSTableView {
    private final class DragImage: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    var conversationIDs: [UUID?] = []
    var rowIdentities: [String] = []
    var activateRow: ((Int) -> Void)?
    var makeMenu: ((Int) -> NSMenu?)?
    var draggableHeaders = IndexSet()
    var interactive = true {
        didSet { if !interactive { finishHeaderDrag(commit: false) } }
    }
    // 排序只在当前列表内进行，由收到按下事件的表格处理整次拖动。
    private var pressedHeader: (identity: String, point: NSPoint)?
    private var dragImage: DragImage?
    private var dragOffset = NSPoint.zero
    private var lastDragPoint: NSPoint?
    var beginDirectoryDrag: ((Int) -> Bool)?
    var directoryDragRows: ((Int) -> Range<Int>)?
    var endDirectoryDrag: ((Bool) -> Void)?
    var updateDirectoryDrag: ((NSPoint?) -> Void)?
    private var dragSelection: Set<String>?
    func restoreDragSelection() {
        guard let dragSelection else { return }
        selectRowIndexes(IndexSet(rowIdentities.indices.filter { dragSelection.contains(rowIdentities[$0]) }),
                         byExtendingSelection: false)
    }
    private var anchor: String?
    func choose(_ row: Int, modifiers: NSEvent.ModifierFlags) {
        guard conversationIDs.indices.contains(row), conversationIDs[row] != nil else {
            if conversationIDs.indices.contains(row) { activateRow?(row) }
            return
        }
        let identity = rowIdentities.indices.contains(row) ? rowIdentities[row] : String(row)
        if modifiers.contains(.shift), let anchor, let start = rowIdentities.firstIndex(of: anchor) {
            let range = min(start, row)...max(start, row)
            selectRowIndexes(IndexSet(range.filter { conversationIDs[$0] != nil }), byExtendingSelection: modifiers.contains(.command) || modifiers.contains(.control))
        } else if modifiers.contains(.control) || modifiers.contains(.command) {
            if selectedRowIndexes.contains(row) { deselectRow(row) }
            else { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: true) }
            anchor = identity
        } else {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            anchor = identity; activateRow?(row)
        }
    }
    private func finishHeaderDrag(commit: Bool) {
        pressedHeader = nil
        guard let dragImage else { return }
        dragImage.removeFromSuperview()
        self.dragImage = nil
        lastDragPoint = nil
        endDirectoryDrag?(commit)
        restoreDragSelection()
        dragSelection = nil
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, !(hit is NSButton) else { return hit }
        // 预览换位会移动行视图，因此标题的按下和松手都由不移动的表格接收。
        return draggableHeaders.contains(row(at: convert(point, from: superview))) ? self : hit
    }
    override func mouseDown(with event: NSEvent) {
        guard interactive else { return }
        finishHeaderDrag(commit: false)
        window?.makeFirstResponder(self)
        let row = row(at: convert(event.locationInWindow, from: nil))
        if draggableHeaders.contains(row), rowIdentities.indices.contains(row) {
            pressedHeader = (rowIdentities[row], event.locationInWindow)
        } else { choose(row, modifiers: event.modifierFlags) }
    }
    override func mouseDragged(with event: NSEvent) {
        if let press = pressedHeader {
            let location = event.locationInWindow
            guard hypot(location.x - press.point.x, location.y - press.point.y) >= 4 else { return }
            pressedHeader = nil
            guard let row = rowIdentities.firstIndex(of: press.identity), draggableHeaders.contains(row),
                  let preview = directoryDragPreview(row), beginDirectoryDrag?(row) == true else { return }
            dragSelection = Set(selectedRowIndexes.compactMap { rowIdentities.indices.contains($0) ? rowIdentities[$0] : nil })
            let image = DragImage(frame: preview.frame)
            image.image = preview.image
            image.imageScaling = .scaleNone
            image.wantsLayer = true
            image.layer?.zPosition = 100
            addSubview(image, positioned: .above, relativeTo: nil)
            let start = convert(press.point, from: nil)
            dragOffset = NSPoint(x: start.x - preview.frame.minX, y: start.y - preview.frame.minY)
            dragImage = image
        }
        guard dragImage != nil else { return }
        autoscroll(with: event)
        updateHeaderDrag(at: convert(event.locationInWindow, from: nil))
    }
    private func updateHeaderDrag(at point: NSPoint) {
        dragImage?.setFrameOrigin(NSPoint(x: point.x - dragOffset.x, y: point.y - dragOffset.y))
        guard lastDragPoint != point else { return }
        lastDragPoint = point
        updateDirectoryDrag?(visibleRect.contains(point) ? point : nil)
    }
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if dragImage != nil {
            updateHeaderDrag(at: point)
            finishHeaderDrag(commit: visibleRect.contains(point))
        } else if let press = pressedHeader {
            pressedHeader = nil
            let row = row(at: point)
            if rowIdentities.indices.contains(row), rowIdentities[row] == press.identity { activateRow?(row) }
        }
    }
    override func cancelOperation(_ sender: Any?) {
        if dragImage != nil || pressedHeader != nil { finishHeaderDrag(commit: false) }
        else { super.cancelOperation(sender) }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { finishHeaderDrag(commit: false) }
        super.viewWillMove(toWindow: newWindow)
    }
    func directoryDragPreview(_ row: Int) -> (frame: NSRect, image: NSImage)? {
        layoutSubtreeIfNeeded()
        let header = rect(ofRow: row)
        let maxHeight = max(visibleRect.height, header.height * 4)
        let parts: [(NSRect, NSImage)] = (directoryDragRows?(row) ?? row..<(row + 1))
            .prefix { rect(ofRow: $0).maxY <= header.minY + maxHeight }
            .compactMap { index in
                guard let cell = view(atColumn: 0, row: index, makeIfNecessary: true),
                      let snapshot = cell.dragSnapshot() else { return nil }
                let rect = rect(ofRow: index)
                return (NSRect(origin: NSPoint(x: 0, y: rect.minY - header.minY + cell.frame.minY),
                               size: snapshot.size), snapshot)
            }
        guard let last = parts.last else { return nil }
        var frame = header
        frame.size.height = max(header.height, last.0.maxY + 1)
        let color = backgroundColor
        let card = NSImage(size: frame.size, flipped: true) { rect in
            color.setFill()
            rect.fill()
            for (destination, snapshot) in parts {
                // Table rows use top-down coordinates; keep each captured row upright in the card.
                snapshot.draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1,
                              respectFlipped: true, hints: nil)
            }
            return true
        }
        return (frame, card.roundedDragPreview(radius: 8, flipped: true))
    }
    func contextMenu(at row: Int) -> NSMenu? {
        guard conversationIDs.indices.contains(row) else { return nil }
        if draggableHeaders.contains(row) { return makeMenu?(row) }
        guard conversationIDs[row] != nil else { return nil }
        if !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            anchor = rowIdentities.indices.contains(row) ? rowIdentities[row] : String(row)
        }
        return makeMenu?(row)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenu(at: row(at: convert(event.locationInWindow, from: nil)))
    }
}

private final class AIHistoryScrollView: TabScrollView {
    var interactive = true
    private var zoomSubscription: AnyCancellable?
    func bindZoom(_ zoom: PageZoom?, apply: @escaping (CGFloat) -> Void) {
        // Rebuild native row metrics outside the SwiftUI layout pass.
        zoomSubscription = zoom?.$levels.map { $0[PageZoom.chat] ?? 1 }.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { apply(CGFloat($0)) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { interactive ? super.hitTest(point) : nil }
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if #available(macOS 26, *), String(describing: type(of: subview)) == "NSScrollPocket" {
            // AppKit adds this decoration separately from the floating row and exposes no border setting.
            subview.isHidden = true
        }
    }
}

enum AIHistoryGroup: Hashable {
    case pinned, chat, web, recent
    case agent(UUID)
    case directory(UUID, String?)
    case removed, removedAgent(UUID)
    var rawValue: String {
        switch self {
        case .pinned: return "pinned"
        case .chat: return "chat"
        case .web: return "web"
        case .recent: return "recent"
        case .agent(let id): return "agent:\(id)"
        case .directory(let id, let path): return "directory:\(id):\(path ?? "")"
        case .removed: return "removedAgents"
        case .removedAgent(let id): return "removedAgent:\(id)"
        }
    }
    var title: String {
        switch self {
        case .pinned: return "置顶会话"
        case .chat: return AIConversationOrigin.chat.title
        case .web: return AIConversationOrigin.web.title
        case .recent: return "最近会话"
        case .agent: return "Agent"
        case .directory(_, let path): return path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "目录未知"
        case .removed: return "已移除的 Agent"
        case .removedAgent: return "原 Agent · 已移除"
        }
    }
    var depth: Int {
        switch self { case .directory, .removedAgent: return 1; default: return 0 }
    }
    var parentGroup: Self? {
        if case .directory(let id, _) = self { return .agent(id) }
        return nil
    }
    static func directory(for session: AISession, provider: AIConfiguration?) -> String? {
        let path = session.agentBinding?.configuration.directory ?? session.agentDirectory ?? provider?.agent?.directory
        return path.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path }
    }
    static func removedAgentID(for session: AISession, providers: [AIConfiguration],
                               removedAgents: [UUID: AIConfiguration]) -> UUID? {
        guard let id = session.agentBinding?.providerID ?? session.providerID,
              !providers.contains(where: { $0.id == id }),
              session.agentBinding != nil || removedAgents[id] != nil else { return nil }
        return id
    }
    static func removedAgentName(_ id: UUID, session: AISession?, removedAgents: [UUID: AIConfiguration]) -> String {
        if let name = removedAgents[id]?.name, !name.isEmpty { return name }
        if let label = session?.messages.first(where: { $0.role == "assistant" && $0.providerName?.contains(" · ") == true })?.providerName,
           let separator = label.range(of: " · ") { return String(label[..<separator.lowerBound]) }
        if let brand = session?.agentBinding?.configuration.iconPreset,
           let preset = ACPDiscovery.Preset(rawValue: brand) { return preset.title }
        return "原 Agent"
    }
    static func group(for session: AISession, archived: Bool, providers: [AIConfiguration] = [],
                      removedAgents: [UUID: AIConfiguration] = [:]) -> Self {
        if !archived && session.isPinned == true { return .pinned }
        if let id = removedAgentID(for: session, providers: providers, removedAgents: removedAgents) { return .removedAgent(id) }
        if let id = session.agentBinding?.providerID ??
            session.providerID.flatMap({ id in providers.contains(where: { $0.id == id && $0.agent != nil }) ? id : nil }) {
            return .agent(id)
        }
        return session.origin == .web ? .web : .chat
    }
}

struct AIHistoryEntry {
    let origin: AIHistoryGroup
    var session: AISession?
    var more = false
    var zoom: CGFloat = 1
    var isHeader: Bool { session == nil && !more }
    var identity: String { "\(origin.rawValue):\(session?.id.uuidString ?? (more ? "more" : "header"))" }
    var topSpacing: CGFloat { isHeader ? (origin.depth == 0 ? 8 : 3) * zoom : 0 }
    var contentHeight: CGFloat { PerchTheme.shared.chatFontSize(relativeTo: isHeader ? 28 : more ? 25 : 36) * zoom }
    var height: CGFloat { contentHeight + topSpacing + 2 * zoom }
    var iconLeading: CGFloat { (5 + 14 * CGFloat(origin.depth)) * zoom }
    var titleLeading: CGFloat { iconLeading + 14 * zoom }
}

struct AIHistoryList: NSViewRepresentable {
    @ObservedObject private var theme = PerchTheme.shared
    let conversations: [AISession]
    let active: UUID?
    let open: (UUID) -> Void
    let delete: (Set<UUID>) -> Void
    let fork: (UUID) -> Void
    var archived = false
    var restore: (Set<UUID>) -> Void = { _ in }
    var newChat: () -> Void = {}
    var newChatInGroup: (AIHistoryGroup) -> Void = { _ in }
    var rename: (UUID, String) -> Void = { _, _ in }
    var pin: (Set<UUID>, Bool) -> Void = { _, _ in }
    var export: (UUID) -> Void = { _ in }
    var providers: [AIConfiguration] = []
    var removedAgents: [UUID: AIConfiguration] = [:]
    var directoryPreferences: [AIDirectoryPreference] = []
    var pinDirectory: (AIHistoryGroup, Bool) -> Void = { _, _ in }
    var removeDirectory: (AIHistoryGroup) -> Void = { _ in }
    var reorderDirectories: ([AIHistoryGroup]) -> Void = { _ in }
    var sectionOrder: [String] = []
    var reorderSections: ([AIHistoryGroup]) -> Void = { _ in }
    var pageSize: AIHistoryPageSize = .ten
    var zoom: PageZoom? = nil
    var interactive = true
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = AIHistoryScrollView()
        scroll.interactive = interactive
        let table = AIHistoryTable()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        table.addTableColumn(column)
        table.headerView = nil; table.rowHeight = 40; table.intercellSpacing = .zero
        table.backgroundColor = NSColor(Style.sidebar); table.focusRingType = .none
        table.style = .plain
        table.floatsGroupRows = true
        table.allowsMultipleSelection = true; table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = context.coordinator; table.delegate = context.coordinator
        table.interactive = interactive
        table.activateRow = { [weak coordinator = context.coordinator] in coordinator?.activate($0) }
        table.makeMenu = { [weak coordinator = context.coordinator] in coordinator?.menu($0) }
        table.beginDirectoryDrag = { [weak coordinator = context.coordinator] in coordinator?.beginDirectoryDrag($0) ?? false }
        table.directoryDragRows = { [weak coordinator = context.coordinator] in
            coordinator?.directoryDragRows($0) ?? $0..<($0 + 1)
        }
        table.endDirectoryDrag = { [weak coordinator = context.coordinator] in coordinator?.endDirectoryDrag($0) }
        table.updateDirectoryDrag = { [weak coordinator = context.coordinator] in coordinator?.updateDirectoryDrag(at: $0) }
        table.setAccessibilityLabel("历史对话，Ctrl 或 Shift 多选")
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.useTransientScrollers()
        scroll.fadesScrollerIn = true
        scroll.fadesBottom = true
        context.coordinator.table = table
        context.coordinator.refresh()
        scroll.bindZoom(zoom) { [weak coordinator = context.coordinator] scale in
            coordinator?.zoom = scale
            coordinator?.refresh()
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if !interactive, let responder = scroll.window?.firstResponder as? NSView, responder.isDescendant(of: scroll) {
            scroll.window?.makeFirstResponder(nil)
        }
        (scroll as? AIHistoryScrollView)?.interactive = interactive
        if let table = scroll.documentView as? AIHistoryTable {
            table.interactive = interactive
            table.backgroundColor = NSColor(Style.sidebar)
        }
        context.coordinator.parent = self
        context.coordinator.theme = theme.selection
        context.coordinator.refresh()
        if let table = scroll.documentView as? NSTableView {
            table.enumerateAvailableRowViews { row, _ in
                if let row = row as? AIHistoryRow { row.theme = theme.selection }
                row.needsDisplay = true
            }
        }
    }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: AIHistoryList
        var theme: ThemeColor = .blue
        weak var table: AIHistoryTable?
        var rows: [AIHistoryEntry] = []
        var collapsed: Set<AIHistoryGroup> = [.removed]
        private static let initialLimit = 5
        var pageLimits: [AIHistoryGroup: Int] = [:]
        private var pageWipes: [AIHistoryGroup: Range<Int>] = [:]
        var lastDisclosure: [AIHistoryGroup: Date] = [:]
        private let createdAt = Date()
        var menuSelection: Set<UUID> = []
        var forkID: UUID?
        private var pinSelection = false
        private var renderedRows: [String] = []
        private var renderedContent: [String] = []
        private var renderedActive: UUID?
        private var renderedFontSize = BrowserSettings.defaultChatFontSize
        var zoom: CGFloat = 1
        private var renderedZoom: CGFloat = 1
        private enum Transition: Hashable { case disclosure(AIHistoryGroup), more(AIHistoryGroup) }
        private var animations: [Transition: TabWipeAnimation] = [:]
        var isAnimatingDisclosure: Bool { !animations.isEmpty }
        private var progress: [Transition: CGFloat] = [:]
        private var wipeSpans: [Transition: CGFloat] = [:]
        private var disclosureReveal: (transition: Transition, header: String, startY: CGFloat)?
        private var groupRanges: [AIHistoryGroup: Range<Int>] = [:]
        private var moreRanges: [AIHistoryGroup: Range<Int>] = [:]
        private var rowHeights: [CGFloat] = []
        private var layoutRows: [AIHistoryEntry] = []
        private var projectedHeights: [String: CGFloat] = [:]
        private var renderedConversations: [AISession] = []
        private(set) var draggingGroup: AIHistoryGroup?
        private var originalDirectoryOrder: [AIHistoryGroup] = []
        private var previewDirectoryOrder: [AIHistoryGroup] = []
        private var directoryDropCommitted = false
        private var validDirectoryDrop = false
        init(_ parent: AIHistoryList) { self.parent = parent }
        deinit { animations.values.forEach { $0.stop() } }
        func title(for group: AIHistoryGroup) -> String {
            if case .removedAgent(let id) = group {
                return AIHistoryGroup.removedAgentName(id, session: parent.conversations.first {
                    ($0.agentBinding?.providerID ?? $0.providerID) == id
                }, removedAgents: parent.removedAgents) + " · 已移除"
            }
            if case .directory(let id, let path) = group {
                guard let path else { return group.title }
                let peers = (animations.isEmpty ? rows : layoutRows).filter { $0.isHeader }.compactMap { entry -> String? in
                    guard case .directory(let provider, let directory) = entry.origin, provider == id else { return nil }
                    return directory
                }
                let components = path.split(separator: "/")
                for count in 1...max(1, components.count) {
                    let suffix = components.suffix(count).joined(separator: "/")
                    if peers.filter({ $0.split(separator: "/").suffix(count).joined(separator: "/") == suffix }).count <= 1 {
                        return suffix.isEmpty ? "/" : suffix
                    }
                }
                return path
            }
            guard case .agent(let id) = group else { return group.title }
            return parent.providers.first(where: { $0.id == id })?.name ?? group.title
        }
        func sourceTitle(_ session: AISession, in origin: AIHistoryGroup) -> String? {
            if origin == .recent, let id = AIHistoryGroup.removedAgentID(for: session, providers: parent.providers,
                                                                       removedAgents: parent.removedAgents) {
                return AIHistoryGroup.removedAgentName(id, session: session, removedAgents: parent.removedAgents) + " · 已移除"
            }
            if origin == .recent,
               case .agent(let id) = AIHistoryGroup.group(for: session, archived: true, providers: parent.providers) {
                let provider = parent.providers.first { $0.id == id }
                let directory = AIHistoryGroup.directory(for: session, provider: provider)
                return "\(title(for: .agent(id))) - \(title(for: .directory(id, directory)))"
            }
            let references = (session.pageReferences ?? []) + session.messages.flatMap(\.references)
            var seen = Set<String>()
            let titles = references.compactMap { reference -> String? in
                let title = reference.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = !title.isEmpty ? title : (reference.url?.host ?? "")
                let key = reference.url?.absoluteString ?? name
                return !name.isEmpty && seen.insert(key).inserted ? "@ " + name : nil
            }
            if !titles.isEmpty { return titles.joined(separator: "  ") }
            let urls = (session.webPageURLs ?? []) + session.messages.compactMap(\.sourceURL)
            return urls.first.map { "@ " + ($0.host ?? $0.absoluteString) }
        }
        private func groupIcon(_ group: AIHistoryGroup, session: AISession? = nil, muted: Bool = false) -> NSView {
            let symbol: String
            var brand: String?
            switch group {
            case .pinned: symbol = "pin"
            case .chat: symbol = "bubble.left"
            case .web: symbol = "macwindow"
            case .recent: symbol = "clock"
            case .agent(let id):
                symbol = "terminal"
                let providerBrand = parent.providers.first { $0.id == id }?.agent?.iconPreset
                brand = providerBrand?.isEmpty == false ? providerBrand : session?.agentBinding?.configuration.iconPreset
            case .directory: symbol = "folder"
            case .removed, .removedAgent: symbol = "archivebox"
            }
            let logo = brand.flatMap { InternalPage.agentImage($0, monochrome: muted) }
            let scale: CGFloat
            if muted { scale = 1 }
            else if logo != nil {
                switch brand.flatMap(ACPDiscovery.Preset.init(rawValue:)) {
                case .dsh: scale = 0.96
                case .codex: scale = 0.88
                case .traex: scale = 1.10
                default: scale = 1
                }
            } else {
                switch group {
                case .recent: scale = 0.98
                case .chat: scale = 1.03 / 0.95
                case .web: scale = 1.07
                default: scale = 1
                }
            }
            let image: NSImage
            if let logo { image = logo }
            else {
                image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!
                    .withSymbolConfiguration(.init(pointSize: 12 * scale * renderedZoom, weight: .regular))!
            }
            let view = NSImageView(image: image)
            view.imageScaling = logo != nil && (scale != 1 || renderedZoom != 1) ? .scaleProportionallyUpOrDown : .scaleProportionallyDown
            view.contentTintColor = logo == nil || muted ? NSColor(Style.muted) : nil
            view.alphaValue = muted ? 0.72 : 1
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setAccessibilityElement(false)
            guard scale != 1 else { return view }
            // Balance the artwork within a fixed title slot so larger marks do not move the text.
            let slot = NSView()
            slot.translatesAutoresizingMaskIntoConstraints = false
            slot.addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
                view.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
                view.widthAnchor.constraint(equalTo: slot.widthAnchor, multiplier: scale),
                view.heightAnchor.constraint(equalTo: slot.heightAnchor, multiplier: scale)
            ])
            return slot
        }
        func refresh(animatedOrigin: AIHistoryGroup? = nil, settlingDisclosure: Bool = false, instantOrigin: AIHistoryGroup? = nil) {
            guard let table else { return }
            if draggingGroup == nil, directoryDropCommitted, previewIsSaved {
                previewDirectoryOrder = []
                directoryDropCommitted = false
            }
            // A send/edit advances updated; legacy message references are only read when drawing a row.
            let sessions = parent.conversations.map { session -> String in
                let group = AIHistoryGroup.group(for: session, archived: parent.archived, providers: parent.providers,
                                                 removedAgents: parent.removedAgents)
                let directory = AIHistoryGroup.directory(for: session, provider: nil) ?? ""
                let pages = (session.pageReferences ?? []).map { "\($0.title)|\($0.url?.absoluteString ?? "")" }
                return "\(session.id)|\(session.title)|\(session.updated.timeIntervalSince1970)|\(session.userActivity?.timeIntervalSince1970 ?? 0)|\(group.rawValue)|\(directory)|\(session.agentBinding?.configuration.iconPreset ?? "")|\(session.isPinned == true)|\(session.requestID != nil)|\(pages)"
            }
            let content = sessions +
                parent.providers.map { "\($0.id)|\($0.name)|\($0.agent?.directory ?? "")|\($0.agent?.enabled == true)|\($0.agent?.iconPreset ?? "")" } +
                parent.removedAgents.keys.sorted { $0.uuidString < $1.uuidString }.map { "removed:\($0)|\(parent.removedAgents[$0]?.name ?? "")" } +
                parent.directoryPreferences.map { "\($0.group.rawValue)|\($0.pinned)|\($0.hidden)" } +
                parent.sectionOrder.map { "section:\($0)" } +
                previewDirectoryOrder.map { "preview:\($0.rawValue)" } + [theme.rawValue, "archived:\(parent.archived)"]
            let signature = content + collapsed.map(\.rawValue).sorted() +
                pageLimits.map { "limit:\($0.key.rawValue):\($0.value)" }.sorted()
            let fontSize = PerchTheme.shared.chatFontSize
            let fontChanged = renderedFontSize != fontSize || renderedZoom != zoom
            guard settlingDisclosure || signature != renderedRows || renderedActive != parent.active || fontChanged else { return }
            let canKeepRows = settlingDisclosure && content == renderedContent && !fontChanged
            // Keep live rows until the height transition finishes; apply content updates afterwards.
            if animatedOrigin == nil && !animations.isEmpty { return }
            // Reversals use the same row identities until pending inserts/deletes can be applied.
            if animations.isEmpty {
                renderedConversations = parent.conversations
                renderedContent = content
                renderedFontSize = fontSize
                renderedZoom = zoom
            }
            let topRow = table.rows(in: table.visibleRect).location
            let topIdentity = rows.indices.contains(topRow) ? rows[topRow].identity : nil
            let offset = topRow != NSNotFound && topRow < rows.count ? table.visibleRect.minY - table.rect(ofRow: topRow).minY : 0
            let activeChanged = renderedActive != parent.active
            renderedRows = signature; renderedActive = parent.active
            let selected = Set(table.selectedRowIndexes.compactMap { table.conversationIDs.indices.contains($0) ? table.conversationIDs[$0] : nil })
            let activeAlreadySelected = parent.active.map { selected.contains($0) } ?? false
            let oldRows = rows
            let agentGroups = Set(renderedConversations.map {
                AIHistoryGroup.group(for: $0, archived: parent.archived, providers: parent.providers)
            } + parent.providers.filter { $0.agent?.enabled == true }.map { .agent($0.id) })
            .filter { if case .agent = $0 { return true }; return false }.sorted {
                let left = title(for: $0), right = title(for: $1)
                return left == right ? $0.rawValue < $1.rawValue : left.localizedStandardCompare(right) == .orderedAscending
            }
            let sorted = renderedConversations.sorted {
                let left = $0.userActivity ?? $0.updated, right = $1.userActivity ?? $1.updated
                return left == right ? $0.id.uuidString < $1.id.uuidString : left > right
            }
            let removed = Dictionary(grouping: sorted.compactMap { session -> (AIHistoryGroup, AISession)? in
                let group = AIHistoryGroup.group(for: session, archived: parent.archived, providers: parent.providers,
                                                 removedAgents: parent.removedAgents)
                if case .removedAgent = group { return (group, session) }
                return nil
            }, by: { $0.0 }).mapValues { $0.map { $0.1 } }
            moreRanges.removeAll()
            func visible(_ group: AIHistoryGroup) -> Bool {
                !collapsed.contains(group) || progress[.disclosure(group)] != nil
            }
            func appendSessions(_ sessions: [AISession], to group: AIHistoryGroup) {
                let limit = pageLimits[group] ?? Self.initialLimit
                let wipe = pageWipes[group]
                let count = min(sessions.count, max(limit, wipe?.upperBound ?? 0))
                let start = rows.count
                rows += sessions.prefix(count).map { AIHistoryEntry(origin: group, session: $0) }
                if let wipe, wipe.lowerBound < count { moreRanges[group] = (start + wipe.lowerBound)..<(start + count) }
                if sessions.count > limit || (wipe != nil && sessions.count > Self.initialLimit) {
                    rows.append(AIHistoryEntry(origin: group, more: true))
                }
            }
            rows = []
            let defaultSections = [.pinned, .chat, .web] + agentGroups + (parent.archived ? [] : [.recent]) +
                (removed.isEmpty ? [] : [.removed])
            let savedSections = parent.sectionOrder.compactMap { key in defaultSections.first { $0.rawValue == key } }
            let sections = (savedSections.contains(.pinned) ? [] : [.pinned]) + savedSections +
                defaultSections.filter { $0 != .pinned && !savedSections.contains($0) }
            for origin in applyingPreview(to: sections) {
                let sessions = origin == .recent ? sorted :
                    sorted.filter { AIHistoryGroup.group(for: $0, archived: parent.archived, providers: parent.providers) == origin }
                if origin == .pinned && sessions.isEmpty { continue }
                rows.append(AIHistoryEntry(origin: origin))
                guard visible(origin) else { continue }
                if origin == .removed {
                    for group in removed.keys.sorted(by: { (title(for: $0), $0.rawValue) < (title(for: $1), $1.rawValue) }) {
                        rows.append(AIHistoryEntry(origin: group))
                        if visible(group) { appendSessions(removed[group] ?? [], to: group) }
                    }
                    continue
                }
                if case .agent(let id) = origin {
                    let provider = parent.providers.first { $0.id == id }
                    let directories = Dictionary(grouping: sessions) { AIHistoryGroup.directory(for: $0, provider: provider) }
                    var groups = directories.keys.sorted {
                        let left = directories[$0]!.first!, right = directories[$1]!.first!
                        let leftDate = left.userActivity ?? left.updated, rightDate = right.userActivity ?? right.updated
                        return leftDate == rightDate ? ($0 ?? "") < ($1 ?? "") : leftDate > rightDate
                    }
                    // Keep the default directory available for a new Agent without history.
                    if groups.isEmpty, let directory = provider?.agent?.directory {
                        groups = [URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL.path]
                    }
                    let preferences = parent.directoryPreferences.filter { $0.providerID == id }
                    groups.removeAll { path in preferences.contains { $0.path == path && $0.hidden } }
                    let recentOrder = groups
                    groups.sort { left, right in
                        let lhs = preferences.first { $0.path == left }, rhs = preferences.first { $0.path == right }
                        if (lhs?.pinned == true) != (rhs?.pinned == true) { return lhs?.pinned == true }
                        let leftIndex = preferences.firstIndex { $0.path == left }
                        let rightIndex = preferences.firstIndex { $0.path == right }
                        if leftIndex != nil || rightIndex != nil {
                            return (leftIndex ?? Int.max) < (rightIndex ?? Int.max)
                        }
                        return recentOrder.firstIndex(of: left)! < recentOrder.firstIndex(of: right)!
                    }
                    for group in applyingPreview(to: groups.map { .directory(id, $0) }) {
                        guard case .directory(_, let path) = group else { continue }
                        rows.append(AIHistoryEntry(origin: group))
                        if visible(group) { appendSessions(directories[path] ?? [], to: group) }
                    }
                } else { appendSessions(sessions, to: origin) }
            }
            for index in rows.indices { rows[index].zoom = renderedZoom }
            groupRanges.removeAll()
            for (index, entry) in rows.enumerated() where entry.isHeader {
                let end = rows[(index + 1)...].firstIndex { $0.isHeader && $0.origin.depth <= entry.origin.depth } ?? rows.count
                groupRanges[entry.origin] = (index + 1)..<end
            }
            layoutRows = rows
            let changedHeights = updateHeights()
            table.conversationIDs = rows.map { $0.session?.id }
            table.rowIdentities = rows.map(\.identity)
            table.draggableHeaders = IndexSet(rows.indices.filter { rows[$0].isHeader })
            if animatedOrigin != nil || canKeepRows {
                if let origin = animatedOrigin ?? instantOrigin,
                   let header = oldRows.firstIndex(where: { $0.origin == origin && $0.isHeader }) {
                    let cell = table.view(atColumn: 0, row: header, makeIfNecessary: false) as? AIHistoryCell
                    cell?.setDisclosure(expanded: !collapsed.contains(origin), animated: animatedOrigin != nil)
                }
                // Ordinary disclosure keeps the live headers and their hover state.
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    updateAnimatedRows(from: oldRows, changedHeights: changedHeights)
                }
            } else if !previewDirectoryOrder.isEmpty, Set(oldRows.map(\.identity)) == Set(rows.map(\.identity)) {
                var previous = oldRows.map(\.identity)
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    for (destination, entry) in rows.enumerated() {
                        guard let source = previous.firstIndex(of: entry.identity), source != destination else { continue }
                        previous.insert(previous.remove(at: source), at: destination)
                        table.moveRow(at: source, to: destination)
                    }
                }
                table.noteHeightOfRows(withIndexesChanged: IndexSet(rows.indices))
            } else {
                table.reloadData()
            }
            updateDirectoryPlaceholder()
            if fontChanged {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(rows.indices))
            }
            if previewDirectoryOrder.isEmpty, animatedOrigin == nil, (!activeChanged || activeAlreadySelected), let topIdentity,
               let row = rows.firstIndex(where: { $0.identity == topIdentity }), let scroll = table.enclosingScrollView {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: row).minY + offset))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            let followActive = activeChanged || selected.isEmpty
            let ids = followActive ? Set(parent.active.map { [$0] } ?? []) : selected
            table.selectRowIndexes(IndexSet(rows.indices.filter { rows[$0].session.map { ids.contains($0.id) } == true }), byExtendingSelection: false)
            if previewDirectoryOrder.isEmpty, animatedOrigin == nil, followActive, !activeAlreadySelected,
               let active = parent.active, let row = table.conversationIDs.firstIndex(of: active) {
                table.scrollRowToVisible(row)
            }
        }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            return rows[row].session != nil || (rows[row].isHeader && rows[row].origin.depth == 1)
        }
        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].isHeader && rows[row].origin.depth == 0 }
        private func updateHeights() -> IndexSet {
            var heights = layoutRows.map(\.height)
            func wipe(_ range: Range<Int>, _ value: CGFloat, _ transition: Transition) {
                let height = range.reduce(CGFloat(0)) { $0 + heights[$1] }
                let span = min(height, wipeSpans[transition] ?? height)
                // Spend the animation on visible rows even when the full list is very long.
                // Both endpoints retain the full geometry; no height is restored at completion.
                var remaining = value == 1 ? height :
                    (height > 0 ? height * span * value / (height * (1 - value) + span * value) : 0)
                for row in range {
                    let height = heights[row]
                    heights[row] = max(0, min(height, remaining))
                    remaining -= height
                }
            }
            for (group, range) in moreRanges { wipe(range, progress[.more(group)] ?? 1, .more(group)) }
            for (group, range) in groupRanges.sorted(by: { $0.key.depth > $1.key.depth }) {
                wipe(range, progress[.disclosure(group)] ?? (collapsed.contains(group) ? 0 : 1), .disclosure(group))
            }
            // Zero-height rows defeat AppKit's viewport virtualization. Keep only the
            // revealed projection in the table; layoutRows retains reversal state.
            let visible = layoutRows.indices.filter { heights[$0] > 0.001 }
            rows = visible.map { layoutRows[$0] }
            rowHeights = visible.map { heights[$0] }
            let changed = IndexSet(rows.indices.filter { projectedHeights[rows[$0].identity] != rowHeights[$0] })
            projectedHeights = Dictionary(uniqueKeysWithValues: zip(rows.map(\.identity), rowHeights))
            return changed
        }
        private func updateAnimatedRows(from previous: [AIHistoryEntry], changedHeights: IndexSet) {
            guard let table else { return }
            let oldIDs = Set(previous.map(\.identity)), newIDs = Set(rows.map(\.identity))
            let removed = IndexSet(previous.indices.filter { !newIDs.contains(previous[$0].identity) })
            let inserted = IndexSet(rows.indices.filter { !oldIDs.contains(rows[$0].identity) })
            table.conversationIDs = rows.map { $0.session?.id }
            table.rowIdentities = rows.map(\.identity)
            table.draggableHeaders = IndexSet(rows.indices.filter { rows[$0].isHeader })
            if !removed.isEmpty || !inserted.isEmpty {
                table.beginUpdates()
                if !removed.isEmpty { table.removeRows(at: removed, withAnimation: []) }
                if !inserted.isEmpty { table.insertRows(at: inserted, withAnimation: []) }
                table.endUpdates()
            }
            table.noteHeightOfRows(withIndexesChanged: changedHeights)
            table.layoutSubtreeIfNeeded()
        }
        private func revealExpandedContent() {
            guard let reveal = disclosureReveal, let table, let scroll = table.enclosingScrollView,
                  let header = rows.firstIndex(where: { $0.identity == reveal.header }) else { return }
            let end = rows[(header + 1)...].firstIndex {
                $0.isHeader && $0.origin.depth <= rows[header].origin.depth
            } ?? rows.count
            let nextRow = header + 6
            let showsMore = nextRow < end && rows[nextRow].more
            var contentHeight = rowHeights[(header + 1)..<end].prefix(5).reduce(0, +)
            if nextRow < end {
                contentHeight += min(rowHeights[nextRow], rows[nextRow].height * (showsMore ? 1 : 0.5))
            }
            let viewport = scroll.contentView.bounds
            let rect = table.rect(ofRow: header)
            // Keep the load-more action fully visible; loaded lists reveal at most five and a half rows.
            let visibleHeight = showsMore ? contentHeight : min(contentHeight, max(0, viewport.height - rect.height))
            var target = viewport
            target.origin.y = max(reveal.startY, rect.maxY + visibleHeight - viewport.height)
            let origin = scroll.contentView.constrainBoundsRect(target).origin
            guard abs(origin.y - viewport.minY) > 0.001 else { return }
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            rowHeights[row]
        }
        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let entry = rows[row]
            let view = AIHistoryRow()
            view.theme = theme
            view.conversation = !entry.isHeader
            view.contentHeight = entry.contentHeight
            view.topSpacing = entry.topSpacing
            view.horizontalInset = 1
            view.extraLeadingInset = entry.isHeader ? max(0, entry.iconLeading - 8) : entry.titleLeading - 8
            view.verticalInset = 1
            return view
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let entry = rows[row]
            let cell = AIHistoryCell()
            let z = entry.zoom
            cell.zoom = z
            let directory = entry.origin.depth == 1
            var titlePrefix: NSView?
            let textContainer: NSView
            if !entry.isHeader {
                let clip = TabTitleClipView()
                clip.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(clip)
                cell.titleTrailing = clip.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8 * z)
                NSLayoutConstraint.activate([
                    clip.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                    cell.titleTrailing!,
                    clip.topAnchor.constraint(equalTo: cell.topAnchor),
                    clip.bottomAnchor.constraint(equalTo: cell.bottomAnchor)
                ])
                textContainer = clip
            } else { textContainer = cell }
            let titleText = entry.session.map {
                $0.title.isEmpty ? "附件对话" : $0.title
            } ?? (entry.more ? "加载更多" : title(for: entry.origin))
            let label = entry.isHeader ? AIHistoryHeaderTitle(labelWithString: titleText) : NSTextField(labelWithString: titleText)
            label.font = .systemFont(ofSize: PerchTheme.shared.chatFontSize(relativeTo: entry.more ? 11 : 12) * z,
                weight: entry.isHeader ? .medium : .regular)
            let sectionText = theme.ink.blended(withFraction: 0.42, of: theme.muted) ?? theme.ink
            label.textColor = entry.more ? NSColor(Style.accent) : entry.isHeader ? (directory ? theme.muted : sectionText) : theme.ink
            label.maximumNumberOfLines = entry.isHeader || entry.more ? 1 : 2
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            textContainer.addSubview(label)
            cell.headerTitle = label as? AIHistoryHeaderTitle
            // AppKit replaces the registered text field's rendered font on native group rows.
            if !entry.isHeader || directory { cell.textField = label }
            let source = entry.session.flatMap { sourceTitle($0, in: entry.origin) }
            if source != nil { label.maximumNumberOfLines = 1 }
            let sourceLabel = source.map { text -> NSTextField in
                let view = NSTextField(labelWithString: text)
                view.font = .systemFont(ofSize: PerchTheme.shared.chatFontSize(relativeTo: 9.5) * z)
                view.textColor = .secondaryLabelColor
                view.lineBreakMode = .byTruncatingTail
                view.translatesAutoresizingMaskIntoConstraints = false
                textContainer.addSubview(view)
                return view
            }
            if entry.isHeader {
                let disclosure = AIHistoryChevron()
                disclosure.translatesAutoresizingMaskIntoConstraints = false
                cell.disclosure = disclosure; cell.addSubview(disclosure)
                NSLayoutConstraint.activate([
                    disclosure.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4 * z),
                    disclosure.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    disclosure.widthAnchor.constraint(equalToConstant: 20 * z),
                    disclosure.heightAnchor.constraint(equalToConstant: 18 * z)
                ])
                cell.setDisclosure(expanded: !collapsed.contains(entry.origin), animated: false)
            }
            if entry.isHeader && !directory || entry.origin == .recent && entry.session != nil {
                let sourceGroup = entry.session.map {
                    AIHistoryGroup.group(for: $0, archived: true, providers: parent.providers, removedAgents: parent.removedAgents)
                }
                let icon = groupIcon(sourceGroup ?? entry.origin, session: entry.session, muted: sourceGroup != nil)
                textContainer.addSubview(icon)
                titlePrefix = icon
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor, constant: sourceGroup == nil ? entry.iconLeading : entry.titleLeading),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: 14 * z), icon.heightAnchor.constraint(equalToConstant: 14 * z)
                ])
            }
            if directory && entry.isHeader {
                let folder = NSImageView(image: DirectoryIcon.image(expanded: !collapsed.contains(entry.origin)))
                if z != 1 { folder.imageScaling = .scaleProportionallyUpOrDown }
                folder.contentTintColor = NSColor(Style.muted); folder.translatesAutoresizingMaskIntoConstraints = false
                folder.setAccessibilityLabel(collapsed.contains(entry.origin) ? "已收起的目录" : "已展开的目录")
                cell.folder = folder
                cell.addSubview(folder)
                titlePrefix = folder
                NSLayoutConstraint.activate([
                    folder.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: entry.iconLeading),
                    folder.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    folder.widthAnchor.constraint(equalToConstant: 14 * z), folder.heightAnchor.constraint(equalToConstant: 14 * z)
                ])
                if parent.directoryPreferences.contains(where: { $0.group == entry.origin && $0.pinned }) {
                    let pin = NSImageView(image: NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "已置顶")!)
                    if z != 1 { pin.imageScaling = .scaleProportionallyUpOrDown }
                    pin.contentTintColor = NSColor(Style.muted); pin.translatesAutoresizingMaskIntoConstraints = false
                    cell.pinnedBadge = pin; cell.addSubview(pin)
                    NSLayoutConstraint.activate([
                        pin.centerXAnchor.constraint(equalTo: cell.trailingAnchor, constant: -34 * z),
                        pin.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                        pin.widthAnchor.constraint(equalToConstant: 10 * z), pin.heightAnchor.constraint(equalToConstant: 10 * z)
                    ])
                }
                if case .directory(let id, let path) = entry.origin, let path,
                   let provider = parent.providers.first(where: { $0.id == id }),
                   path == provider.agent.map({ URL(fileURLWithPath: $0.directory, isDirectory: true).standardizedFileURL.path }) {
                    let badge = NSTextField(labelWithString: "默认")
                    badge.font = .systemFont(ofSize: PerchTheme.shared.chatFontSize(relativeTo: 9.5) * z)
                    badge.textColor = NSColor(Style.muted); badge.translatesAutoresizingMaskIntoConstraints = false
                    badge.setContentCompressionResistancePriority(.required, for: .horizontal)
                    cell.addSubview(badge)
                    NSLayoutConstraint.activate([
                        badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                        badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -48 * z),
                        label.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -6 * z)
                    ])
                }
            }
            let canCreate: Bool = {
                if case .directory(_, nil) = entry.origin { return false }
                if case .removedAgent = entry.origin { return false }
                if entry.origin == .removed { return false }
                return entry.isHeader && !parent.archived
            }()
            if canCreate {
                let button = AIHistoryArchiveButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "新建对话")!, target: cell, action: #selector(AIHistoryCell.archiveConversation))
                button.isBordered = false; button.focusRingType = .none; button.imagePosition = .imageOnly
                button.contentTintColor = AIHistoryChevron.glyphColor
                button.alphaValue = 0; button.isEnabled = false; button.isHidden = true
                button.toolTip = "新建对话"; button.setAccessibilityLabel("在 \(title(for: entry.origin)) 分组新建对话")
                cell.archive = { [weak self] in self?.parent.newChatInGroup(entry.origin) }
                cell.archiveButton = button
                button.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(button)
                NSLayoutConstraint.activate([
                    button.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -24 * z),
                    button.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    button.widthAnchor.constraint(equalToConstant: 20 * z),
                    button.heightAnchor.constraint(equalToConstant: 20 * z)
                ])
            }
            if let session = entry.session {
                let actionTitle = parent.archived ? "恢复对话" : "归档对话"
                let button = AIHistoryArchiveButton(image: NSImage(systemSymbolName: parent.archived ? "arrow.uturn.backward" : "archivebox", accessibilityDescription: actionTitle)!,
                                      target: cell, action: #selector(AIHistoryCell.archiveConversation))
                button.isBordered = false; button.focusRingType = .none; button.imagePosition = .imageOnly
                button.contentTintColor = AIHistoryChevron.glyphColor
                button.alphaValue = 0; button.isEnabled = false; button.isHidden = true
                button.toolTip = actionTitle; button.setAccessibilityLabel(actionTitle)
                button.translatesAutoresizingMaskIntoConstraints = false
                cell.archive = { [weak self] in
                    guard let self else { return }
                    if self.parent.archived { self.parent.restore([session.id]) }
                    else { self.parent.delete([session.id]) }
                }
                cell.archiveButton = button; cell.addSubview(button)
                NSLayoutConstraint.activate([
                    button.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10 * z),
                    button.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    button.widthAnchor.constraint(equalToConstant: 22 * z),
                    button.heightAnchor.constraint(equalToConstant: 22 * z)
                ])
            }
            if entry.session?.requestID != nil {
                let progress = AIHistoryProgress()
                progress.translatesAutoresizingMaskIntoConstraints = false
                cell.progress = progress; cell.addSubview(progress)
                NSLayoutConstraint.activate([
                    progress.centerXAnchor.constraint(equalTo: cell.trailingAnchor, constant: -21 * z),
                    progress.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    progress.widthAnchor.constraint(equalToConstant: 16 * z),
                    progress.heightAnchor.constraint(equalToConstant: 16 * z)
                ])
            }
            NSLayoutConstraint.activate([
                titlePrefix.map { label.leadingAnchor.constraint(equalTo: $0.trailingAnchor, constant: 7 * z) } ??
                    label.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor, constant: entry.titleLeading),
                label.trailingAnchor.constraint(lessThanOrEqualTo: textContainer.trailingAnchor, constant: (canCreate ? -46 : entry.isHeader ? -25 : -8) * z)
            ])
            if let sourceLabel {
                let textGroup = NSLayoutGuide()
                cell.addLayoutGuide(textGroup)
                NSLayoutConstraint.activate([
                    textGroup.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: 1),
                    textGroup.topAnchor.constraint(equalTo: label.topAnchor),
                    textGroup.bottomAnchor.constraint(equalTo: sourceLabel.bottomAnchor),
                    textGroup.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                    textGroup.trailingAnchor.constraint(equalTo: label.trailingAnchor),
                    sourceLabel.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                    sourceLabel.trailingAnchor.constraint(equalTo: label.trailingAnchor),
                    sourceLabel.topAnchor.constraint(equalTo: label.bottomAnchor)
                ])
            } else if entry.isHeader {
                let center = label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                cell.headerCenter = center
                center.isActive = true
            } else {
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: 1).isActive = true
            }
            if entry.more {
                let button = NSButton(title: "", target: cell, action: #selector(AIHistoryCell.archiveConversation))
                button.isBordered = false; button.focusRingType = .none
                button.setAccessibilityLabel("加载更多，显示 \(title(for: entry.origin)) 的全部会话")
                button.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(button)
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                    button.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                    button.topAnchor.constraint(equalTo: cell.topAnchor),
                    button.bottomAnchor.constraint(equalTo: cell.bottomAnchor)
                ])
                cell.archive = { [weak self] in
                    guard let self, let index = self.rows.firstIndex(where: { $0.identity == entry.identity }) else { return }
                    self.activate(index)
                }
            }
            if case .directory(_, let path) = entry.origin, entry.isHeader { cell.toolTip = path }
            else { cell.toolTip = [entry.session?.title, source].compactMap { $0 }.joined(separator: "\n") }
            cell.setHovered(false, animated: false)
            cell.alphaValue = dragHides(entry) ? 0 : 1
            return cell
        }
        func activate(_ row: Int) {
            guard rows.indices.contains(row) else { return }
            if let session = rows[row].session { parent.open(session.id) }
            else {
                let origin = rows[row].origin
                let transition: Transition
                let from: CGFloat
                let to: CGFloat
                var transitions: [(Transition, CGFloat, CGFloat)] = []
                if rows[row].more {
                    transition = .more(origin)
                    guard progress[transition] == nil else { return }
                    let previous = pageLimits[origin] ?? Self.initialLimit
                    let next = parent.pageSize.nextLimit(after: previous)
                    pageLimits[origin] = next
                    pageWipes[origin] = previous..<next
                    from = 0; to = 1
                } else {
                    transition = .disclosure(origin)
                    let wasCollapsed = collapsed.contains(origin)
                    from = progress[transition] ?? (wasCollapsed ? 0 : 1)
                    let now = Date()
                    if now.timeIntervalSince(lastDisclosure[origin] ?? createdAt) > 600,
                       let previous = pageLimits.removeValue(forKey: origin), !wasCollapsed {
                        // Shrink stale overflow with the same wipe, including rapid reversals.
                        let wipe = Transition.more(origin)
                        pageWipes[origin] = Self.initialLimit..<previous
                        transitions.append((wipe, progress[wipe] ?? 1, 0))
                    }
                    lastDisclosure[origin] = now
                    if collapsed.contains(origin) { collapsed.remove(origin) } else { collapsed.insert(origin) }
                    to = collapsed.contains(origin) ? 0 : 1
                }
                transitions.append((transition, from, to))
                if case .disclosure = transition {
                    disclosureReveal = to > from ? table?.enclosingScrollView.map {
                        (transition, rows[row].identity, $0.contentView.bounds.minY)
                    } : nil
                }
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    animations.values.forEach { $0.stop() }
                    animations.removeAll(); progress.removeAll(); wipeSpans.removeAll(); pageWipes.removeAll()
                    if case .disclosure = transition {
                        refresh(settlingDisclosure: true, instantOrigin: origin)
                    } else {
                        renderedRows = []
                        refresh()
                    }
                    table?.layoutSubtreeIfNeeded()
                    revealExpandedContent()
                    disclosureReveal = nil
                    return
                }
                for (transition, from, to) in transitions {
                    animations[transition]?.stop()
                    progress[transition] = from
                    let animation = TabWipeAnimation(from: from, to: to, duration: 0.22) { [weak self] value, finished in
                        guard let self, self.table != nil else { return }
                        self.progress[transition] = value
                        let previous = self.rows
                        let heights = self.updateHeights()
                        NSAnimationContext.runAnimationGroup { context in
                            context.duration = 0
                            self.updateAnimatedRows(from: previous, changedHeights: heights)
                            if self.disclosureReveal?.transition == transition { self.revealExpandedContent() }
                        }
                        if finished {
                            if self.disclosureReveal?.transition == transition { self.disclosureReveal = nil }
                            self.animations.removeValue(forKey: transition)
                            if self.animations.isEmpty {
                                self.progress.removeAll()
                                self.wipeSpans.removeAll()
                                self.pageWipes.removeAll()
                                if case .disclosure = transition {
                                    self.refresh(settlingDisclosure: true)
                                } else {
                                    // Pagination keeps AppKit's full refresh to reconcile the scrollable extent.
                                    self.renderedRows = []
                                    self.refresh()
                                }
                            }
                        }
                    }
                    animations[transition] = animation
                }
                refresh(animatedOrigin: origin)
                if let table {
                    for (transition, _, _) in transitions where wipeSpans[transition] == nil {
                        let range: Range<Int>?
                        switch transition {
                        case .disclosure(let group): range = groupRanges[group]
                        case .more(let group): range = moreRanges[group]
                        }
                        guard let range, !range.isEmpty else { continue }
                        let viewport = table.enclosingScrollView?.contentView.bounds ?? table.visibleRect
                        // Capture once, including the part above a floating header. Reversals use
                        // the same mapping instead of changing geometry midway through a wipe.
                        let preceding = layoutRows[range.lowerBound - 1].identity
                        guard let row = rows.firstIndex(where: { $0.identity == preceding }) else { continue }
                        wipeSpans[transition] = max(viewport.height,
                            viewport.maxY - table.rect(ofRow: row).maxY, 1)
                    }
                }
                for (transition, _, _) in transitions { animations[transition]?.start() }
            }
        }
        func menu(_ row: Int) -> NSMenu? {
            guard let table, rows.indices.contains(row) else { return nil }
            let entry = rows[row]
            if entry.isHeader, !parent.archived, case .removedAgent(let id) = entry.origin {
                let menu = NSMenu()
                let archive = NSMenuItem(title: "归档这个 Agent 的对话", action: #selector(archiveRemovedAgent(_:)), keyEquivalent: "")
                archive.target = self; archive.representedObject = id
                menu.addItem(archive)
                return menu
            }
            if entry.isHeader, case .directory(_, let path) = entry.origin {
                let menu = NSMenu()
                let pinned = parent.directoryPreferences.contains { $0.group == entry.origin && $0.pinned }
                let pin = NSMenuItem(title: pinned ? "取消置顶" : "置顶", action: #selector(toggleDirectoryPin(_:)), keyEquivalent: "")
                pin.image = NSImage(systemSymbolName: pinned ? "pin.slash" : "pin", accessibilityDescription: nil)
                let reveal = NSMenuItem(title: "在 Finder 中显示", action: #selector(revealDirectory(_:)), keyEquivalent: "")
                reveal.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                reveal.isEnabled = path != nil
                let remove = NSMenuItem(title: "移除项目", action: #selector(removeDirectory(_:)), keyEquivalent: "")
                remove.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
                for item in [pin, reveal, remove] {
                    item.target = self; item.representedObject = entry.origin
                    item.showImageIfSupported(); menu.addItem(item)
                }
                menu.autoenablesItems = false
                return menu.alignContextMenuIcons()
            }
            guard let session = entry.session else { return nil }
            menuSelection = Set(table.selectedRowIndexes.compactMap { rows[$0].session?.id })
            forkID = session.id
            let menu = NSMenu()
            if menuSelection.count == 1 {
                let rename = NSMenuItem(title: "重命名…", action: #selector(renameConversation), keyEquivalent: "")
                rename.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
                rename.target = self; menu.addItem(rename)
            }
            if AIHistoryGroup.removedAgentID(for: session, providers: parent.providers, removedAgents: parent.removedAgents) == nil {
                let copy = NSMenuItem(title: "复制会话", action: #selector(copyConversation), keyEquivalent: "")
                copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
                copy.target = self; menu.addItem(copy)
            }
            if menuSelection.count == 1 && !session.messages.isEmpty {
                let export = NSMenuItem(title: "导出为 Markdown", action: #selector(exportConversation), keyEquivalent: "")
                export.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
                export.target = self; menu.addItem(export)
            }
            if !parent.archived {
                pinSelection = parent.conversations.contains { menuSelection.contains($0.id) && $0.isPinned != true }
                let pin = NSMenuItem(title: pinSelection ? "置顶会话" : "取消置顶", action: #selector(pinConversations), keyEquivalent: "")
                pin.image = NSImage(systemSymbolName: pinSelection ? "pin" : "pin.slash", accessibilityDescription: nil)
                pin.target = self; menu.addItem(pin)
            }
            if parent.archived {
                let restore = NSMenuItem(title: "恢复对话", action: #selector(restoreSelection), keyEquivalent: "")
                restore.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)
                restore.target = self; menu.addItem(restore)
            }
            let verb = parent.archived ? "彻底删除" : "归档"
            let remove = NSMenuItem(title: menuSelection.count > 1 ? "\(verb) \(menuSelection.count) 个会话" : "\(verb)会话",
                                    action: #selector(deleteSelection), keyEquivalent: "")
            remove.image = NSImage(systemSymbolName: parent.archived ? "trash" : "archivebox", accessibilityDescription: nil)
            remove.target = self; menu.addItem(remove)
            for item in menu.items { item.showImageIfSupported() }
            return menu.alignContextMenuIcons()
        }
        @objc func toggleDirectoryPin(_ sender: NSMenuItem) {
            guard let group = sender.representedObject as? AIHistoryGroup else { return }
            parent.pinDirectory(group, !parent.directoryPreferences.contains { $0.group == group && $0.pinned })
        }
        @objc func revealDirectory(_ sender: NSMenuItem) {
            guard let group = sender.representedObject as? AIHistoryGroup,
                  case .directory(_, let path?) = group else { return }
            guard FileManager.default.fileExists(atPath: path) else {
                guard let window = table?.window, window.attachedSheet == nil else { return }
                let alert = NSAlert()
                alert.messageText = "目录不存在"
                alert.informativeText = path
                alert.addButton(withTitle: "好")
                alert.beginSheetModal(for: window)
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: true)])
        }
        @objc func removeDirectory(_ sender: NSMenuItem) {
            if let group = sender.representedObject as? AIHistoryGroup { parent.removeDirectory(group) }
        }
        @objc func archiveRemovedAgent(_ sender: NSMenuItem) {
            guard let id = sender.representedObject as? UUID else { return }
            parent.delete(Set(parent.conversations.filter {
                AIHistoryGroup.removedAgentID(for: $0, providers: parent.providers, removedAgents: parent.removedAgents) == id
            }.map(\.id)))
        }
        func beginDirectoryDrag(_ row: Int) -> Bool {
            guard rows.indices.contains(row), rows[row].isHeader,
                  let order = directoryOrder(rows[row].origin, at: row) else { return false }
            draggingGroup = rows[row].origin
            originalDirectoryOrder = order
            previewDirectoryOrder = order
            directoryDropCommitted = false
            validDirectoryDrop = true
            updateDirectoryPlaceholder()
            return true
        }
        func directoryDragRows(_ row: Int) -> Range<Int> {
            row..<(groupRanges[rows[row].origin]?.upperBound ?? row + 1)
        }
        private func applyingPreview(to groups: [AIHistoryGroup]) -> [AIHistoryGroup] {
            let positions = groups.indices.filter { previewDirectoryOrder.contains(groups[$0]) }
            var result = groups
            for (index, group) in zip(positions, previewDirectoryOrder.filter({ groups.contains($0) })) {
                result[index] = group
            }
            return result
        }
        private var previewIsSaved: Bool {
            let keys = previewDirectoryOrder.map(\.rawValue)
            let saved = previewDirectoryOrder.first?.depth == 0 ? parent.sectionOrder : parent.directoryPreferences.map { $0.group.rawValue }
            return saved.filter { keys.contains($0) } == keys
        }
        private func dragHides(_ entry: AIHistoryEntry) -> Bool {
            guard let draggingGroup else { return false }
            return draggingGroup == entry.origin || draggingGroup == entry.origin.parentGroup
        }
        private func updateDirectoryPlaceholder() {
            table?.enumerateAvailableRowViews { view, row in
                guard self.rows.indices.contains(row) else { return }
                for cell in view.subviews.compactMap({ $0 as? AIHistoryCell }) {
                    cell.alphaValue = self.dragHides(self.rows[row]) ? 0 : 1
                }
            }
        }
        private func resetDirectoryPreview() {
            guard draggingGroup != nil, !directoryDropCommitted else { return }
            validDirectoryDrop = false
            guard previewDirectoryOrder != originalDirectoryOrder else { return }
            previewDirectoryOrder = originalDirectoryOrder
            refresh()
        }
        func endDirectoryDrag(_ commit: Bool) {
            if commit, validDirectoryDrop, let group = draggingGroup, previewDirectoryOrder != originalDirectoryOrder {
                directoryDropCommitted = true
                if group.depth == 0 { parent.reorderSections(previewDirectoryOrder) }
                else { parent.reorderDirectories(previewDirectoryOrder) }
            }
            if !directoryDropCommitted { resetDirectoryPreview() }
            draggingGroup = nil
            updateDirectoryPlaceholder()
            // Keep the committed order until the controller delivers its persisted preferences.
            if !directoryDropCommitted || previewIsSaved {
                previewDirectoryOrder = []
            }
            originalDirectoryOrder = []
            renderedRows = []
            refresh()
        }
        func updateDirectoryDrag(at point: NSPoint?) {
            guard let table, let group = draggingGroup else { return }
            guard let point else { resetDirectoryPreview(); return }
            var row = table.row(at: point)
            if row < 0 { row = point.y < 0 ? 0 : rows.count }
            else if point.y > table.rect(ofRow: row).midY { row += 1 }
            guard let order = directoryOrder(group, at: row) else { resetDirectoryPreview(); return }
            validDirectoryDrop = true
            guard previewDirectoryOrder != order else { return }
            previewDirectoryOrder = order
            refresh()
        }
        private func directoryOrder(_ group: AIHistoryGroup, at row: Int) -> [AIHistoryGroup]? {
            guard animations.isEmpty else { return nil }
            let pinned = parent.directoryPreferences.contains { $0.group == group && $0.pinned }
            let headers = rows.indices.filter { row in
                guard rows[row].isHeader else { return false }
                if group.depth == 0 { return rows[row].origin.depth == 0 }
                guard case .directory(let providerID, _) = group, case .directory(let id, _) = rows[row].origin else { return false }
                return id == providerID &&
                    parent.directoryPreferences.contains { $0.group == rows[row].origin && $0.pinned } == pinned
            }
            guard let first = headers.first, let last = headers.last,
                  headers.contains(where: { rows[$0].origin == group }) else { return nil }
            let end = groupRanges[rows[last].origin]?.upperBound ?? last + 1
            guard row >= first, row <= end else { return nil }
            let boundaries = headers + [end]
            let insertion = boundaries.min { abs($0 - row) < abs($1 - row) }!
            let target = boundaries.firstIndex(of: insertion)!
            var order = headers.map { rows[$0].origin }
            let source = order.firstIndex(of: group)!
            order.remove(at: source)
            order.insert(group, at: target > source ? target - 1 : target)
            return order
        }
        @objc func copyConversation() { if let forkID { parent.fork(forkID) } }
        @objc func exportConversation() { if let forkID { parent.export(forkID) } }
        @objc func renameConversation() {
            guard let id = forkID, let session = parent.conversations.first(where: { $0.id == id }),
                  let window = table?.window, window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = "重命名会话"
            alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消")
            let field = NSTextField(string: session.title)
            field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
            field.setAccessibilityLabel("会话名称")
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn { self?.parent.rename(id, field.stringValue) }
            }
            field.selectText(nil)
        }
        @objc func pinConversations() { parent.pin(menuSelection, pinSelection) }
        @objc func deleteSelection() { parent.delete(menuSelection) }
        @objc func restoreSelection() { parent.restore(menuSelection) }
        @objc func newConversation() { parent.newChat() }
    }
}
