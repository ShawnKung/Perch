import AppKit
import SwiftUI
import UniformTypeIdentifiers

func copyAddress(_ address: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(address, forType: .string)
}

struct WindowDragArea: NSViewRepresentable {
    class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
            (window?.delegate as? AppDelegate)?.clampToScreen()
        }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

struct WindowControls: NSViewRepresentable {
    static func leadingInset(_ width: CGFloat) -> CGFloat { min(12, max(2, width - 48)) }

    func makeNSView(context: Context) -> ControlsView { ControlsView() }
    func updateNSView(_ view: ControlsView, context: Context) { view.positionButtons() }

    final class ControlsView: NSView {
        private var windowObservers: [NSObjectProtocol] = []
        private var hoverTracking: NSTrackingArea?
        private(set) var hovered = false
        var buttons: [NSButton] {
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowObservers.forEach(NotificationCenter.default.removeObserver)
            windowObservers.removeAll()
            guard let window else { return }
            windowObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
                object: window, queue: .main) { [weak self] _ in self?.positionButtons() })
            windowObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification,
                object: window, queue: .main) { [weak self] _ in
                    DispatchQueue.main.async { self?.positionButtons() }
                })
            positionButtons()
        }
        override func layout() { super.layout(); positionButtons() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverTracking { removeTrackingArea(hoverTracking) }
            hoverTracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways],
                                          owner: self)
            addTrackingArea(hoverTracking!)
        }
        override func mouseEntered(with event: NSEvent) { setHovered(true, event: event) }
        override func mouseExited(with event: NSEvent) { setHovered(false, event: event) }
        private func setHovered(_ value: Bool, event: NSEvent) {
            hovered = value
            if value { buttons.first?.superview?.mouseEntered(with: event) }
            else { buttons.first?.superview?.mouseExited(with: event) }
        }
        func positionButtons() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            let width = window.frame.width
            let leading = WindowControls.leadingInset(width)
            let buttons = self.buttons
            let buttonWidth = buttons.map(\.frame.width).max() ?? 14
            let stride = min(22, max(buttonWidth, (width - leading - 2 - buttonWidth) / 2))
            // Keep the window's own titlebar group so AppKit draws native hover symbols.
            for (index, button) in buttons.enumerated() {
                guard let parent = button.superview else { continue }
                // Anchor to the window while SwiftUI's toolbar layout catches up during resize.
                let origin = parent.convert(NSPoint(x: leading + CGFloat(index) * stride, y: window.frame.height - 29), from: nil)
                if button.frame.origin != origin { button.setFrameOrigin(origin) }
                button.isHidden = false
                if index > 0 {
                    button.target = self
                    button.action = index == 1 ? #selector(minimizeWindow) : #selector(fullScreenWindow)
                }
            }
        }
        deinit { windowObservers.forEach(NotificationCenter.default.removeObserver) }
        @objc private func minimizeWindow() {
            clearHover()
            if let parent = window?.parent { parent.removeChildWindow(window!) }
            window?.miniaturize(nil)
        }
        @objc private func fullScreenWindow() {
            clearHover()
            if let parent = window?.parent { parent.removeChildWindow(window!) }
            window?.toggleFullScreen(nil)
        }
        private func clearHover() {
            hovered = false
        }
    }
}

struct TabSidebar: View, Animatable {
    @ObservedObject private var theme = PerchTheme.shared
    @State private var newTabHovered = false
    @ObservedObject var store: Store
    let scope: WindowScope
    var compact = false
    var expansion: CGFloat = 1
    var contentHeight: CGFloat
    var targetContentHeight: CGFloat
    var usesTargetHeight = false
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(expansion, contentHeight) }
        set { expansion = newValue.first; contentHeight = newValue.second }
    }
    var body: some View {
        GeometryReader { geometry in
            let availableHeight = max(0, geometry.size.height - 81 - (store.availableUpdate == nil ? 0 : 40))
            VStack(alignment: .leading, spacing: 4) {
                NativeTabList(store: store, scope: scope, compact: compact, expansion: expansion,
                              targetViewportHeight: min(targetContentHeight, availableHeight))
                    .frame(height: min(usesTargetHeight ? targetContentHeight : contentHeight, availableHeight))
                    .padding(.leading, -2 - TabListContainer.railGutter)
                    .padding(.trailing, -2)
                    .padding(.top, 38)
                Button { scope.newTab() } label: {
                    Image(systemName: "plus").font(.system(size: 17, weight: .medium))
                        .frame(maxWidth: .infinity).frame(height: TabSelectionRow.rowHeight)
                        .background {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(newTabHovered ? Style.hover : Color.clear)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(Style.line.opacity(0.65), lineWidth: 1)
                                }
                                .frame(height: TabSelectionRow.highlightHeight(width: geometry.size.width,
                                    rowHeight: TabSelectionRow.rowHeight, compact: compact))
                                .allowsHitTesting(false)
                        }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("新建标签页 ⌘T").accessibilityLabel("新建标签页")
                .onHover { newTabHovered = $0 }
                .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.1),
                           value: newTabHovered)
                Spacer(minLength: 0)
                if let release = store.availableUpdate {
                    UpdateIndicator(release: release, phase: store.updatePhase,
                                    progress: store.updateDownloadProgress, compact: compact) {
                        store.performUpdateAction()
                    }
                    .disabled(!store.updatePhase.allowsUpdateAction)
                    .frame(height: TabSelectionRow.highlightHeight(width: geometry.size.width,
                        rowHeight: TabSelectionRow.rowHeight, compact: compact))
                    .frame(maxWidth: .infinity)
                    .frame(height: TabSelectionRow.rowHeight)
                }
            }
            .padding(.bottom, 4)
        }.padding(.horizontal, 8).padding(.top, 12)
            .frame(maxHeight: .infinity)
    }
}
