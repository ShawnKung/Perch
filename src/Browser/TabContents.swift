import AppKit
import SwiftUI
import Combine

@MainActor
final class TabContentState: ObservableObject {
    let store: Store
    let tabID: UUID
    let sharedChat: SharedChatContent
    private let isActive: (() -> Bool)?
    lazy var homeController = HomePageController(store: store, tabID: tabID)
    private var changes: AnyCancellable?
    private var selection: AnyCancellable?
    private var detachedChanges: AnyCancellable?
    init(store: Store, tabID: UUID, sharedChat: SharedChatContent, isActive: (() -> Bool)? = nil) {
        self.store = store; self.tabID = tabID; self.sharedChat = sharedChat; self.isActive = isActive
        let source = isActive == nil ? store.objectWillChange.eraseToAnyPublisher()
            : store.objectWillChange.receive(on: RunLoop.main).eraseToAnyPublisher()
        changes = source.sink { [weak self] in
            guard let self, self.active else { return }
            self.objectWillChange.send()
        }
        // Published delivers the incoming selection before Store changes, so the returning page refreshes with it.
        selection = store.$selected.removeDuplicates().sink { [weak self] selected in
            guard let self, (selected ?? AIController.homeID) == self.tabID, selected != self.store.selected else { return }
            self.objectWillChange.send()
        }
        if isActive != nil {
            detachedChanges = store.$tabGroups.receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self, self.active else { return }
                self.objectWillChange.send()
            }
        }
    }
    private var active: Bool {
        if let isActive { return isActive() }
        return (store.selected ?? AIController.homeID) == tabID
    }
}

// Match the moving sidebar edge instead of giving the native toolbar its final inset at the start.
struct TabContentsWithSidebarInset: View, Animatable {
    let store: Store
    let scope: WindowScope
    var sidebarWidth: Double
    var animatableData: Double {
        get { sidebarWidth }
        set { sidebarWidth = newValue }
    }
    var body: some View {
        TabContents(store: store, scope: scope, controlsInset: RootView.controlsInset(sidebarWidth))
    }
}

// AppKit selects one child content controller; inactive children retain state off-window.
struct TabContents: NSViewControllerRepresentable {
    @ObservedObject var store: Store
    let scope: WindowScope
    let controlsInset: CGFloat

    func makeNSViewController(context: Context) -> TabContentsController {
        TabContentsController()
    }

    func updateNSViewController(_ controller: TabContentsController, context: Context) {
        controller.update(store: store, scope: scope, controlsInset: controlsInset)
    }
}

final class TabContentsController: NSTabViewController {
    private var pages: [UUID: NSTabViewItem] = [:]
    private let sharedChat = SharedChatContent()
    private var controlsInset: CGFloat?

    override func loadView() {
        super.loadView()
        tabStyle = .unspecified
        tabView.tabViewType = .noTabsNoBorder
        tabView.drawsBackground = false
        tabView.clipsToBounds = true
    }

    override func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        if let host = tabViewItem?.viewController as? TabContentController {
            let page = host.rootView.page
            let tab = page.store.tabs.first { $0.id == page.tabID }
            // AppKit otherwise chooses the first text field and selects its entire address.
            tabViewItem?.initialFirstResponder = tab?.address.isEmpty == false ? host.view : nil
        }
        super.tabView(tabView, willSelect: tabViewItem)
    }

    func update(store: Store, controlsInset: CGFloat) {
        update(store: store, scope: WindowScope(store: store), controlsInset: controlsInset)
    }

    func update(store: Store, scope: WindowScope, controlsInset: CGFloat) {
        _ = view
        let visibleTabs = scope.tabs
        let ids = Set(visibleTabs.map(\.id) + (scope.selected == nil ? [scope.pageID] : []))
        for id in Array(pages.keys) where !ids.contains(id) {
            if let item = pages.removeValue(forKey: id) { removeTabViewItem(item) }
        }
        // Only the selected root follows Store changes; retained roots refresh when selected again.
        if self.controlsInset != controlsInset {
            self.controlsInset = controlsInset
            for item in pages.values {
                if let host = item.viewController as? TabContentController {
                    host.rootView = TabContentView(page: host.rootView.page, controlsInset: controlsInset, windowScope: scope)
                }
            }
        }
        let selected = scope.pageID
        let active: (() -> Bool)?
        if scope.isMain {
            active = nil
        } else {
            active = { scope.pageID == selected }
        }
        if ids.contains(selected), pages[selected] == nil {
            let content = TabContentView(page: TabContentState(store: store, tabID: selected, sharedChat: sharedChat, isActive: active),
                                         controlsInset: controlsInset, windowScope: scope)
            if isEmptyHome(selected, store: store),
               let item = tabView.selectedTabViewItem, let previous = item.identifier as? UUID,
               isEmptyHome(previous, store: store),
               let host = item.viewController as? TabContentController,
               host.view.window?.attachedSheet == nil, hasNoRetainedInputOrScroll(host.view) {
                // Empty, unscrolled homes have no local state to retain; reuse their expensive hosting tree.
                pages[previous] = nil
                item.identifier = selected
                pages[selected] = item
                content.page.homeController = host.rootView.page.homeController
                content.page.homeController.tabID = selected
                host.rootView = content
            } else {
                let host = TabContentController(rootView: content)
                let item = NSTabViewItem(viewController: host)
                item.identifier = selected
                pages[selected] = item
                addTabViewItem(item)
            }
        }
        if let item = pages[selected],
           let index = tabViewItems.firstIndex(of: item), selectedTabViewItemIndex != index {
            selectedTabViewItemIndex = index
        }
        (pages[selected]?.viewController as? TabContentController)?.refreshChat()
    }

    private func isEmptyHome(_ id: UUID, store: Store) -> Bool {
        guard let tab = store.tabs.first(where: { $0.id == id }),
              tab.address.isEmpty, !tab.isChat, store.cachedBrowser(for: id) == nil else { return false }
        return store.homeAddressDrafts[id]?.values.allSatisfy(\.isEmpty) ?? true
    }

    private func hasNoRetainedInputOrScroll(_ view: NSView) -> Bool {
        if let home = view as? HomePageWebView {
            // DOM updates are asynchronous; the native responder protects pending input too.
            if home.controller?.pristine != true ||
                (home.window?.firstResponder as? NSView)?.isDescendant(of: home) == true { return false }
        }
        if let field = view as? AddressTextField.Field {
            let editor = field.currentEditor() as? NSTextView
            if !field.stringValue.isEmpty || editor?.string.isEmpty == false || editor?.hasMarkedText() == true {
                return false
            }
        }
        if let scroll = view as? NSScrollView, scroll.contentView.bounds.origin != .zero { return false }
        return view.subviews.allSatisfy(hasNoRetainedInputOrScroll)
    }
}

// Native roots keep the shared hosting tree under the same SwiftUI ancestor across tabs.
final class TabContentController: NSViewController {
    private let host: NSHostingController<TabContentView>
    var rootView: TabContentView {
        get { host.rootView }
        set { host.rootView = newValue; refreshChat() }
    }
    init(rootView: TabContentView) {
        host = NSHostingController(rootView: rootView)
        host.sizingOptions = []
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func loadView() {
        let container = ChatContentContainer()
        container.clipsToBounds = true
        addChild(host)
        container.content = host.view
        container.addSubview(host.view)
        view = container
        refreshChat()
    }
    func refreshChat() {
        guard isViewLoaded, let container = view as? ChatContentContainer else { return }
        container.store = rootView.page.store; container.tabID = rootView.page.tabID
        container.shared = rootView.page.sharedChat
        container.shared?.attach(to: container)
        container.needsLayout = true
    }
}

// One rendering tree follows the selected Chat tab; session state remains in Store / AIController.
@MainActor
final class SharedChatContent {
    private var host: NSHostingController<FullChatContent>?
    func attach(to container: ChatContentContainer) {
        guard let store = container.store else { return }
        guard store.tabs.first(where: { $0.id == container.tabID })?.isChat == true else {
            if host?.view.superview === container { host?.view.removeFromSuperview() }
            return
        }
        guard let tabID = container.tabID, store.isPageVisible(tabID), container.window != nil else { return }
        let root = FullChatContent(store: store, sourceTabID: tabID)
        if host == nil {
            host = NSHostingController(rootView: root)
            host?.sizingOptions = []
        }
        guard let view = host?.view, view.superview !== container else { return }
        host?.rootView = root
        view.removeFromSuperview()
        container.addSubview(view)
        container.needsLayout = true
    }
}

struct FullChatContent: View {
    let store: Store
    var sourceTabID: UUID? = nil
    var body: some View {
        AIChatSidebar(store: store, ai: store.ai, fullPage: true, sourceTabID: sourceTabID, close: {})
            .modifier(ContentChrome())
            .defaultAppStorage(store.defaults)
            .foregroundStyle(Style.ink).tint(Style.accent).preferredColorScheme(.light)
    }
}

final class ChatContentContainer: NSView {
    // NSTabView's neutral initial responder must accept focus, or AppKit selects the address field.
    override var acceptsFirstResponder: Bool { true }
    var content: NSView?
    weak var store: Store?
    var tabID: UUID?
    var shared: SharedChatContent?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        shared?.attach(to: self)
        if window != nil { needsLayout = true }
    }
    override func layout() {
        super.layout()
        guard window != nil else { return }
        if content?.frame != bounds { content?.frame = bounds }
        let chatFrame = NSRect(x: 0, y: 0, width: bounds.width,
                               height: max(0, bounds.height - RootView.topBarHeight(chat: true)))
        for child in subviews where child !== content && child.frame != chatFrame { child.frame = chatFrame }
    }
}

struct WindowToolbarFit {
    static let minimumWindowSize = NSSize(width: 50, height: 50)
    let width: CGFloat

    // Width inside the toolbar padding; each tier leaves room for full targets and their gaps.
    var more: Bool { width >= 40 }
    var back: Bool { width >= 72 }
    var address: Bool { width >= 112 }
    var reload: Bool { width >= 210 }
    var forward: Bool { width >= 242 }
    var ai: Bool { width >= 274 }
    var bookmark: Bool { width >= 304 }
    var password: Bool { width >= 332 }
    var downloads: Bool { width >= 364 }
    var pin: Bool { width >= 396 }
}

struct TabContentView: View {
    @ObservedObject var page: TabContentState
    private var store: Store { page.store }
    private var tabID: UUID { page.tabID }
    let controlsInset: CGFloat
    var windowScope: WindowScope? = nil
    private var tab: Tab? { store.tabs.first { $0.id == tabID } }
    private var browser: Browser? { tab?.isHome == false ? store.cachedBrowser(for: tabID) : nil }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let fit = WindowToolbarFit(width: geometry.size.width)
                HStack(spacing: 6) {
                    if tab?.isChat == true {
                        HomeAddressBar(store: store, tabID: tabID, address: ChatPage.url.absoluteString, visible: fit.address)
                    } else if let browser {
                        BrowserAddressBar(browser: browser, store: store, tabID: tabID, fit: fit).id(ObjectIdentifier(browser))
                    } else if let tab, !tab.isHome {
                        if fit.address {
                            Text(tab.address).font(.system(size: 13)).lineLimit(1)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .accessibilityLabel("地址：\(tab.address)")
                        }
                    } else if let cached = store.cachedBrowser(for: tabID) {
                        HomeHistoryAddressBar(browser: cached, store: store, tabID: tabID, fit: fit)
                    } else { HomeAddressBar(store: store, tabID: tabID, visible: fit.address) }
                    if !fit.address { Spacer(minLength: 0) }
                    if fit.more { WindowTools(store: store, fit: fit, scope: windowScope) }
                }
                .frame(width: geometry.size.width, height: 28, alignment: .leading)
            }
            .frame(height: 28).toolbarHints().padding(.horizontal, 8).padding(.leading, controlsInset)
            .padding(.vertical, 8).background(Style.paper).background(WindowDragArea()).zIndex(10)
            if tab?.isChat == true {
                // Full Chat is hosted separately and owns the only content outline.
                Color.clear
            } else {
                ZStack {
                    if let browser {
                        VStack(spacing: 0) {
                            if let use = store.agentPageUses[tabID] {
                                AgentPageControls(use: use) { store.toggleAgentPageControl(tabID) }
                            }
                            ZStack { BrowserTabContent(browser: browser) }
                        }
                        .overlay {
                            AgentPageGlow(active: store.agentPageUses[tabID]?.agentControlsPage == true)
                        }
                    } else if tab?.isHome == false {
                        Style.paper
                    } else { HomeScreen(page: page, zoom: store.pageZoom) }
                }.modifier(ContentChrome(joinedTrailing: windowScope?.aiVisible ?? store.aiVisible))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultAppStorage(store.defaults)
        .foregroundStyle(Style.ink).tint(Style.accent).preferredColorScheme(.light)
        .ignoresSafeArea(.container, edges: .top)
    }
}

struct BrowserTabContent: View {
    @ObservedObject var browser: Browser
    var body: some View {
        WebContent(browser: browser)
        BrowserScreen(browser: browser)
    }
}

private struct AgentPageControls: View {
    @ObservedObject private var theme = PerchTheme.shared
    let use: Store.AgentPageUse
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: use.agentControlsPage ? "sparkles" : (use.turn == nil ? "checkmark" : "hand.raised"))
                .foregroundStyle(use.agentControlsPage ? Style.accent : Style.muted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(use.turn == nil ? "Agent 已结束使用" : (use.takenOver ? "你已接管此页" : "Agent 正在使用此页"))
                    .font(.system(size: 13, weight: .medium))
                if use.turn != nil {
                    Text(use.takenOver ? "Agent 已暂停操作此页" : (use.action ?? "你可以查看，接管后可操作此页"))
                        .font(.system(size: 11)).foregroundStyle(Style.muted)
                }
            }
            Spacer(minLength: 8)
            if use.turn != nil {
                Button(action: toggle) {
                    Text(use.takenOver ? "交还 Agent" : "接管此页")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12).frame(minHeight: 28)
                        .foregroundStyle(use.takenOver ? Style.ink : Style.accent)
                        .background(use.takenOver ? Style.hover : Style.mint, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(minHeight: 48)
        .background(Style.paper)
        .overlay(alignment: .bottom) { Style.line.frame(height: 1).allowsHitTesting(false) }
    }
}

private struct AgentPageGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let active: Bool
    private let palette = [
        Color(red: 0.94, green: 0.49, blue: 0.58),
        Color(red: 0.91, green: 0.71, blue: 0.30),
        Color(red: 0.34, green: 0.75, blue: 0.60),
        Color(red: 0.39, green: 0.66, blue: 0.93),
        Color(red: 0.65, green: 0.55, blue: 0.91)
    ]

    var body: some View {
        Color.clear.overlay {
            if active {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                    let phase = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) / 6
                    AngularGradient(colors: palette + [palette[0]], center: .center, angle: .degrees(phase * 360))
                }
                .mask {
                    Canvas { context, size in
                        // All bands share one color field and a continuous inward falloff.
                        let bounds = CGRect(origin: .zero, size: size)
                        for edge in 0..<30 {
                            let inset = CGFloat(edge)
                            guard size.width > 2 * inset + 2, size.height > 2 * inset + 2 else { break }
                            let ring = Path(roundedRect: bounds.insetBy(dx: inset + 0.5, dy: inset + 0.5),
                                            cornerRadius: max(0.5, Style.chromeRadius - inset))
                            context.stroke(ring, with: .color(.white.opacity(0.86 * exp(-Double(edge) / 6.5))), lineWidth: 1.1)
                        }
                    }.blur(radius: 0.8)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: active)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
