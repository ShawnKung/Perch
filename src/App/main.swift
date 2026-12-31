import AppKit
import Combine
import SwiftUI
import WebKit
import UniformTypeIdentifiers

enum Style {
    static var ink: Color { Color(PerchTheme.shared.selection.ink) }
    static var muted: Color { Color(PerchTheme.shared.selection.muted) }
    static var accent: Color { Color(PerchTheme.shared.selection.accent) }
    static var mint: Color { Color(PerchTheme.shared.selection.mint) }
    static var paper: Color { Color(PerchTheme.shared.selection.paper) }
    static var hover: Color { Color(PerchTheme.shared.selection.hover) }
    static var sidebar: Color { Color(PerchTheme.shared.selection.sidebar) }
    static var line: Color { Color(PerchTheme.shared.selection.line) }
    static var windowBody: Color { Color(PerchTheme.shared.selection.windowBody) }
    static let danger = Color(red: 207 / 255, green: 34 / 255, blue: 46 / 255)
    static let dangerSurface = Color(red: 255 / 255, green: 242 / 255, blue: 240 / 255)
    static let dangerBorder = Color(red: 255 / 255, green: 206 / 255, blue: 203 / 255)
    static let dangerHover = Color(red: 255 / 255, green: 221 / 255, blue: 217 / 255)
    static let chromeRadius: CGFloat = 8
}

struct Site: Identifiable, Codable {
    var id = UUID()
    var title: String
    var address: String
    var symbol: String = "globe"
    var folderID: UUID?
    var showOnHome: Bool?

    static let defaults = [
        Site(title: "Google", address: "https://www.google.com", symbol: "magnifyingglass"),
        Site(title: "DuckDuckGo", address: "https://duckduckgo.com", symbol: "magnifyingglass"),
        Site(title: "GitHub", address: "https://github.com", symbol: "chevron.left.forwardslash.chevron.right"),
        Site(title: "ChatGPT", address: "https://chatgpt.com", symbol: "bubble.left"),
        Site(title: "DeepSeek", address: "https://chat.deepseek.com", symbol: "bubble.left"),
        Site(title: "Qwen", address: "https://chat.qwen.ai", symbol: "bubble.left")
    ]
}

extension NSMenuItem {
    func showImageIfSupported() {
        guard responds(to: NSSelectorFromString("setPreferredImageVisibility:")) else { return }
        // The macOS 27 public property uses NSMenuItemImageVisibilityVisible = 1.
        // KVC keeps this source buildable with earlier AppKit SDKs.
        setValue(NSNumber(value: 1), forKey: "preferredImageVisibility")
    }
}

extension NSMenu {
    static let contextMenuIconSpacer = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in true }

    @discardableResult func alignContextMenuIcons() -> Self {
        let rows = items.filter { !$0.isSeparatorItem && !$0.isHidden && $0.view == nil }
        // 原生菜单可能按分隔线分段排版；为整级菜单保留同一图标列。
        let hasIcons = rows.contains { $0.image != nil && $0.image !== Self.contextMenuIconSpacer }
        for item in rows {
            if hasIcons && item.image == nil {
                item.image = Self.contextMenuIconSpacer
                item.showImageIfSupported()
            } else if !hasIcons && item.image === Self.contextMenuIconSpacer {
                item.image = nil
            }
        }
        for item in items { item.submenu?.alignContextMenuIcons() }
        return self
    }
}

enum LocalHTMLDrop {
    static func files(from pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        var seen = Set<URL>()
        return urls.compactMap { URLInput.localHTMLFile($0.absoluteString) }
            .filter { seen.insert($0).inserted }
    }

    static func accepts(_ info: NSDraggingInfo) -> Bool {
        info.draggingSourceOperationMask.contains(.copy) && !files(from: info.draggingPasteboard).isEmpty
    }
}

private final class LocalHTMLDropOverlay: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 20, bounds.height > 20 else { return }
        let accent = NSColor(Style.accent)
        accent.withAlphaComponent(0.10).setFill()
        bounds.fill()

        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 6), xRadius: 12, yRadius: 12)
        border.lineWidth = 1.5
        border.setLineDash([6, 4], count: 2, phase: 0)
        accent.withAlphaComponent(0.62).setStroke()
        border.stroke()

        let text = NSAttributedString(string: "松开以打开本地 HTML", attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor(Style.ink)
        ])
        let textSize = text.size()
        let cardSize = NSSize(width: ceil(textSize.width) + 50, height: 104 + ceil(textSize.height))
        let rect = NSRect(x: bounds.midX - cardSize.width / 2, y: bounds.midY - cardSize.height / 2,
                          width: cardSize.width, height: cardSize.height)
        let card = NSBezierPath(roundedRect: rect, xRadius: 22, yRadius: 22)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = accent.withAlphaComponent(0.13)
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: -5)
        shadow.set()
        NSColor(Style.paper).setFill()
        card.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(Style.line).setStroke()
        card.lineWidth = 1
        card.stroke()

        drawFileIcon(at: NSPoint(x: rect.midX - 26.5, y: rect.minY + 22), accent: accent)
        text.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.minY + 84))
    }

    private func drawFileIcon(at origin: NSPoint, accent: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        context.saveGState()
        context.translateBy(x: 11, y: 7)
        context.rotate(by: -.pi * 14 / 180)
        let back = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 29, height: 36), xRadius: 6, yRadius: 6)
        NSColor(Style.mint).setFill()
        accent.withAlphaComponent(0.30).setStroke()
        back.fill()
        back.stroke()
        context.restoreGState()

        let front = NSBezierPath()
        front.move(to: NSPoint(x: 21, y: 5))
        front.line(to: NSPoint(x: 35, y: 5))
        front.line(to: NSPoint(x: 45, y: 15))
        front.line(to: NSPoint(x: 45, y: 39))
        front.curve(to: NSPoint(x: 39, y: 45), controlPoint1: NSPoint(x: 45, y: 43), controlPoint2: NSPoint(x: 43, y: 45))
        front.line(to: NSPoint(x: 21, y: 45))
        front.curve(to: NSPoint(x: 15, y: 39), controlPoint1: NSPoint(x: 17, y: 45), controlPoint2: NSPoint(x: 15, y: 43))
        front.line(to: NSPoint(x: 15, y: 11))
        front.curve(to: NSPoint(x: 21, y: 5), controlPoint1: NSPoint(x: 15, y: 7), controlPoint2: NSPoint(x: 17, y: 5))
        front.close()
        front.lineWidth = 1.5
        NSColor(Style.paper).setFill()
        accent.setStroke()
        front.fill()
        front.stroke()

        let detail = NSBezierPath()
        for points in [[(35, 5), (35, 12), (38, 15), (45, 15)],
                       [(26, 23), (22, 27), (26, 31)], [(34, 23), (38, 27), (34, 31)],
                       [(32, 21), (28, 33)]] {
            detail.move(to: NSPoint(x: points[0].0, y: points[0].1))
            for (x, y) in points.dropFirst() { detail.line(to: NSPoint(x: x, y: y)) }
        }
        detail.lineCapStyle = .round
        detail.lineJoinStyle = .round
        detail.lineWidth = 1.55
        detail.stroke()
    }
}

final class PageWebView: WKWebView {
    var extendMenu: ((NSMenu) -> Void)?
    private let scrollRouting = ScrollRouting()
    // AppKit builds Services outside NSMenu.items from the view's Services requestor.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        nil
    }
    override func scrollWheel(with event: NSEvent) {
        for routed in scrollRouting.events(for: event) { super.scrollWheel(with: routed) }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        extendMenu?(menu)
        menu.alignContextMenuIcons()
    }
}

struct WebSelection {
    let url: URL
    let title: String
    let text: String
}

final class WebSelectionTracker: NSObject, WKScriptMessageHandler {
    private(set) var selection: WebSelection?
    func clear() { selection = nil }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        selection = nil
        guard let values = message.body as? [String: String], let text = values["text"],
              !text.isEmpty, text.count <= 12000, let web = message.webView,
              let url = web.url, AIController.pageURL(url) != nil,
              !message.frameInfo.isMainFrame || values["url"] == url.absoluteString else { return }
        selection = WebSelection(url: url, title: web.title ?? url.host ?? "网页", text: text)
    }
    static let script = """
    window.addEventListener('contextmenu', () => {
      const selection = getSelection();
      const element = selection?.anchorNode?.nodeType === Node.ELEMENT_NODE
        ? selection.anchorNode : selection?.anchorNode?.parentElement;
      const editable = 'input,textarea,select';
      const text = document.activeElement?.matches(editable) || document.activeElement?.isContentEditable
        || element?.closest(editable) || element?.isContentEditable
        ? '' : (selection?.toString() || '').trim().slice(0, 12000);
      window.webkit.messageHandlers.perchSelection.postMessage({text, url: location.href});
    }, true);
    """
}

enum WebsiteCookies {
    static func matches(_ cookie: HTTPCookie, host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let domain = cookie.domain.lowercased()
        let bareDomain = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return !host.isEmpty && !bareDomain.isEmpty &&
            (host == bareDomain || (domain.hasPrefix(".") && host.hasSuffix("." + bareDomain)))
    }

    @MainActor static func clear(host: String, store: WKHTTPCookieStore) async -> Int {
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let selected = cookies.filter { matches($0, host: host) }
        for cookie in selected {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.delete(cookie) { continuation.resume() }
            }
        }
        return selected.count
    }
}

enum HomeHistoryPage {
    static let url = URL(string: "perch-home://new-tab/")!
    static let homeURL = URL(string: "perch://home")!
    static let title = "首页"
    static func matches(_ url: URL?) -> Bool { InternalPage.matches(url, host: "home") }
}

@MainActor
final class PageZoom: ObservableObject {
    static let home = "perch:home"
    static let chat = "perch:chat"
    static let range = 0.3...3.0
    private static let storageKey = "pageZoomByHost"
    private let defaults: UserDefaults
    @Published private(set) var levels: [String: Double]
    @Published private(set) var openKey: String?
    private var dismissal: Task<Void, Never>?
    private var hovered = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        levels = (defaults.dictionary(forKey: Self.storageKey) as? [String: Double] ?? [:])
            .filter { Self.range.contains($0.value) && $0.value != 1 }
    }
    static func key(for address: String) -> String? {
        if address.isEmpty { return home }
        guard let url = URL(string: address) else { return nil }
        if url == HomeHistoryPage.url || HomeHistoryPage.matches(url) { return home }
        if ChatPage.matches(url) { return chat }
        if DownloadsPage.matches(url) { return "perch:downloads" }
        if HistoryPage.matches(url) { return "perch:history" }
        if SettingsRoute(url) != nil { return "perch:settings" }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return "web:" + (host.hasSuffix(".") ? String(host.dropLast()) : host)
    }
    func level(_ key: String) -> Double { levels[key] ?? 1 }
    func change(_ step: Int, key: String) {
        let current = level(key)
        let next = step == 0 ? 1 : step > 0 ? min(Self.range.upperBound, current * 1.1) : max(Self.range.lowerBound, current / 1.1)
        if abs(next - current) > 0.000001 {
            levels[key] = abs(next - 1) < 0.000001 ? nil : next
            defaults.set(levels, forKey: Self.storageKey)
        }
        show(key)
    }
    func toggle(_ key: String) {
        if openKey == key { close() } else { show(key) }
    }
    private func show(_ key: String) {
        if openKey != key { hovered = false; openKey = key }
        scheduleDismissal()
    }
    func close() {
        dismissal?.cancel()
        openKey = nil
        hovered = false
    }
    func setHovered(_ value: Bool, key: String) {
        guard openKey == key else { return }
        hovered = value
        scheduleDismissal()
    }
    private func scheduleDismissal() {
        dismissal?.cancel()
        guard !hovered else { return }
        dismissal = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }
}

enum ServiceWorkerRecovery {
    static let dataTypes: Set<String> = [WKWebsiteDataTypeServiceWorkerRegistrations, WKWebsiteDataTypeFetchCache]

    static func origin(for error: NSError, fallback: URL?) -> URL? {
        var failure = error
        for _ in 0..<8 {
            let details = [failure.localizedDescription, failure.userInfo[NSDebugDescriptionErrorKey] as? String ?? ""]
            if ["WebKitErrorDomain", "WebKitInternal"].contains(failure.domain), failure.code == 0,
               details.contains(where: { $0.contains("Response served by service worker has redirections") }) {
                // The error URL can be the redirected response, rather than the worker's site.
                let url = fallback ?? failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL
                    ?? (failure.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
                guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
                      components.host?.isEmpty == false else { return nil }
                components.user = nil; components.password = nil
                components.path = "/"; components.query = nil; components.fragment = nil
                return components.url
            }
            guard let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            failure = underlying
        }
        return nil
    }

    static func matches(recordName: String, host: String) -> Bool {
        let name = recordName.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        // WebKit records can aggregate a registrable domain; only its worker/cache data is removed.
        return !name.isEmpty && (host == name || host.hasSuffix("." + name))
    }
}

@MainActor
final class Browser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, NSMenuItemValidation {
    let webView: PageWebView
    let passwordBridge: PasswordBridge
    let hoverLinks: HoverLinkTracker?
    let previewDefaults: UserDefaults
    let downloads: DownloadController?
    let downloadsPage = DownloadsPageBridge()
    let historyPage = HistoryPageBridge()
    let settingsPage = SettingsPageBridge()
    @Published var address = "" { didSet { applyZoom(pageZoom.levels) } }
    @Published var title = ""
    @Published var loading = false
    @Published var progress = 0.0
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var error: String?
    @Published var httpAlternative: URL?
    @Published private(set) var serviceWorkerRecoveryURL: URL?
    @Published private(set) var recoveringServiceWorker = false
    @Published var finding = false
    @Published var findQuery = ""
    private let pageZoom: PageZoom
    private var zoomChanges: AnyCancellable?
    private func applyZoom(_ levels: [String: Double]) {
        let value = PageZoom.key(for: address).flatMap { levels[$0] } ?? 1
        if webView.pageZoom != value { webView.pageZoom = value }
    }
    func find(backward: Bool = false) {
        guard !findQuery.isEmpty else { return }
        let configuration = WKFindConfiguration()
        configuration.backwards = backward; configuration.wraps = true
        webView.find(findQuery, configuration: configuration) { _ in }
    }
    var onVisit: ((String, String) -> Void)?
    var onTitleChanged: ((String) -> Void)?
    var onPageChanged: ((Bool) -> Void)?
    var onNewTab: ((URL, Bool) -> Void)?
    var onOpenInPerch: ((URL) -> Void)?
    var onBookmark: (() -> Void)?
    var onAskAI: ((WebSelection) -> Void)?
    var isBookmarked: (() -> Bool)?
    var isAgentBackground: () -> Bool = { false }
    var onUserNavigation: (() -> Void)?
    weak var pageContainer: WebPageContainer?
    weak var agentCaptureHost: NSView?

    func mountWebView() {
        let host: NSView? = pageContainer?.window?.isVisible == true ? pageContainer : (agentCaptureHost ?? pageContainer)
        guard webView.superview !== host else { return }
        if let host { host.addSubview(webView); host.needsLayout = true }
        else { webView.removeFromSuperview() }
    }
    let selectionTracker = WebSelectionTracker()
    let pageFrames = PageFrames()
    var clipboard = NSPasteboard.general
    let favicon = FaviconLoader()
    private var observations: [NSKeyValueObservation] = []
    private var activeNavigation: WKNavigation?
    private var stoppedNavigation: WKNavigation?
    private var mainFrameRequestURL: URL?
    private var provisionalGET: URL?
    private var retryURL: URL?
    private var localHTMLRoots: Set<URL> = []
    private var pendingLocalHTML: URL?
    private var pendingHistoryItem: WKBackForwardListItem?
    private var provisionalFailure = false
    private var nextAfterInitialLoad: URL?
    private let hasInitialHome: Bool
    private(set) var showingInitialHome = false
    var isHome: Bool { showingInitialHome || HomeHistoryPage.matches(webView.url) }
    private func displayAddress(_ url: URL?) -> String {
        url == HomeHistoryPage.url ? "" : url?.absoluteString ?? ""
    }

    init(url: URL, userAgent: String? = nil, dataStore: WKWebsiteDataStore? = nil,
         trackHoverLinks: Bool = false, previewDefaults: UserDefaults = .standard, startsAtHome: Bool = false,
         downloads: DownloadController? = nil, nextAfterInitialLoad: URL? = nil,
         viewport: NSSize = .zero, pageZoom: PageZoom? = nil, isAgentBackground: @escaping () -> Bool = { false }) {
        self.downloads = downloads
        self.pageZoom = pageZoom ?? PageZoom(defaults: previewDefaults)
        self.isAgentBackground = isAgentBackground
        hasInitialHome = startsAtHome
        self.nextAfterInitialLoad = nextAfterInitialLoad
        self.previewDefaults = previewDefaults
        let tracker = trackHoverLinks ? HoverLinkTracker() : nil
        hoverLinks = tracker
        let bridge = PasswordBridge()
        passwordBridge = bridge
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(InternalPageSchemeHandler(settingsPage: settingsPage), forURLScheme: "perch")
        InternalPage.install("downloads", handler: downloadsPage, in: configuration)
        InternalPage.install("history", handler: historyPage, in: configuration, bridge: "perchHistory")
        InternalPage.install("settings", handler: settingsPage, in: configuration, bridge: "perchSettings")
        configuration.websiteDataStore = dataStore ?? .default()
        pageFrames.install(in: configuration)
        configuration.userContentController.add(selectionTracker, contentWorld: .defaultClient, name: "perchSelection")
        configuration.userContentController.addUserScript(WKUserScript(source: WebSelectionTracker.script,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        configuration.userContentController.add(bridge, contentWorld: .defaultClient, name: "perchPassword")
        configuration.userContentController.addUserScript(WKUserScript(source: PasswordBridge.script,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        configuration.userContentController.addUserScript(WKUserScript(source: ScrollRouting.script,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        if let tracker {
            configuration.userContentController.add(tracker, contentWorld: .defaultClient, name: "perchHoverLink")
            configuration.userContentController.addUserScript(WKUserScript(source: HoverLinkTracker.script,
                injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        }
        webView = PageWebView(frame: NSRect(origin: .zero, size: viewport), configuration: configuration)
        downloadsPage.web = webView
        downloadsPage.downloads = downloads
        historyPage.web = webView
        settingsPage.web = webView
        super.init()
        settingsPage.onRouteChanged = { [weak self] url in
            guard let self else { return }
            self.address = self.displayAddress(url)
            self.syncNavigationState()
            self.onVisit?(url.absoluteString, self.title)
        }
        webView.extendMenu = { [weak self] menu in self?.extendContextMenu(menu) }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.customUserAgent = userAgent
        observations = [
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async {
                    guard let self, !self.recoveringServiceWorker else { return }
                    self.title = view.title ?? ""
                    if !view.isLoading && view.url == view.backForwardList.currentItem?.url && !self.isHome {
                        self.onTitleChanged?(self.title)
                    }
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async { self?.syncNavigationState() }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async { self?.progress = view.estimatedProgress }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async { self?.syncNavigationState() }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async { self?.syncNavigationState() }
            },
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async {
                    guard let self, !self.recoveringServiceWorker else { return }
                    if !self.showingInitialHome, self.retryURL == nil, let url = view.url { self.address = self.displayAddress(url) }
                    self.syncNavigationState()
                }
            }
        ]
        zoomChanges = self.pageZoom.$levels.sink { [weak self] levels in self?.applyZoom(levels) }
        if self.nextAfterInitialLoad != nil {
            activeNavigation = webView.load(URLRequest(url: url))
            address = displayAddress(url)
        } else {
            load(url)
        }
    }

    func extendContextMenu(_ menu: NSMenu) {
        guard !menu.items.contains(where: { $0.target === self }) else { return }
        menu.allowsContextMenuPlugIns = false
        if #available(macOS 15.2, *) { menu.automaticallyInsertsWritingToolsItems = false }
        let selectionIDs = ["WKMenuItemIdentifierLookUp", "WKMenuItemIdentifierTranslate",
            "WKMenuItemIdentifierSearchWeb", "WKMenuItemIdentifierCopyLinkWithHighlight",
            "WKMenuItemIdentifierShareMenu", "WKMenuItemIdentifierSpeechMenu",
            "WKMenuItemIdentifierAddHighlightToCurrentQuickNote", "WKMenuItemIdentifierAddHighlightToNewQuickNote",
            "WKMenuItemIdentifierWritingTools", "__NSTextViewContextSubmenuIdentifierWritingTools"]
        let hasSelection = menu.items.contains { $0.identifier?.rawValue == "WKMenuItemIdentifierCopy" }
        if hasSelection {
            for item in menu.items where selectionIDs.contains(item.identifier?.rawValue ?? "") { menu.removeItem(item) }
            menu.items.first { $0.identifier?.rawValue == "WKMenuItemIdentifierCopy" }?.title = "复制"
            if let selection = selectionTracker.selection, onAskAI != nil {
                let item = menu.addItem(withTitle: "问 AI", action: #selector(performContextMenu(_:)), keyEquivalent: "")
                item.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
                item.showImageIfSupported()
                item.target = self; item.representedObject = selection
                item.isEnabled = validateMenuItem(item)
            }
        }
        // WebKit gives Stop no identifier; its forwarded ContextMenuItemTagStop is 11 on macOS.
        let navigationIDs = ["WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward", "WKMenuItemIdentifierReload"]
        for item in menu.items where navigationIDs.contains(item.identifier?.rawValue ?? "") ||
            (item.tag == 11 && item.action == NSSelectorFromString("forwardContextMenuAction:")) {
            menu.removeItem(item)
        }
        for index in menu.items.indices.reversed() where menu.items[index].isSeparatorItem {
            if index == 0 || index == menu.items.count - 1 || menu.items[index - 1].isSeparatorItem {
                menu.removeItem(at: index)
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        func add(_ title: String, _ action: String, to destination: NSMenu? = nil) {
            let item = (destination ?? menu).addItem(withTitle: title, action: #selector(performContextMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [action, address]
            item.isEnabled = validateMenuItem(item)
        }
        add("后退", "back")
        add("前进", "forward")
        add(loading ? "停止加载" : "重新加载", loading ? "stop" : "reload")
        menu.addItem(.separator())
        add("复制当前网址", "copy")
        let formats = NSMenu(title: "另存为")
        add("HTML…", "save", to: formats)
        add("Markdown…", "saveMarkdown", to: formats)
        let save = menu.addItem(withTitle: "另存为", action: nil, keyEquivalent: "")
        save.submenu = formats
        if onBookmark != nil { add(isBookmarked?() == true ? "编辑书签…" : "加入书签", "bookmark") }
        add("在页面中查找…", "find")
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let selection = item.representedObject as? WebSelection {
            return onAskAI != nil && selection.url == webView.url
        }
        guard let values = item.representedObject as? [String], values.count == 2 else { return false }
        switch values[0] {
        case "back": syncNavigationState(); return canGoBack
        case "forward": syncNavigationState(); return canGoForward
        case "stop": return webView.isLoading
        case "copy", "reload": return URLInput.parseNavigation(values[1], search: false) != nil || URLInput.localHTMLAddress(values[1]) != nil
        case "bookmark": return URLInput.parse(values[1], search: false) != nil
        case "save", "saveMarkdown": return webView.url != nil && !isHome
        case "find": return true
        default: return false
        }
    }

    @objc private func performContextMenu(_ item: NSMenuItem) {
        if let selection = item.representedObject as? WebSelection {
            if validateMenuItem(item) { onAskAI?(selection) }
            return
        }
        guard validateMenuItem(item), let values = item.representedObject as? [String] else { return }
        switch values[0] {
        case "back": goBack()
        case "forward": goForward()
        case "reload": reload()
        case "stop": stopLoading()
        case "copy": clipboard.clearContents(); clipboard.setString(values[1], forType: .string)
        case "save": savePage(markdown: false)
        case "saveMarkdown": savePage(markdown: true)
        case "bookmark": onBookmark?()
        case "find": finding = true
        default: break
        }
    }

    func load(_ url: URL, reuseSettings: Bool = true, cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy) {
        retryURL = nil
        resetServiceWorkerRecovery()
        onUserNavigation?()
        if nextAfterInitialLoad != nil && webView.backForwardList.currentItem == nil {
            nextAfterInitialLoad = url
            return
        }
        nextAfterInitialLoad = nil
        error = nil
        httpAlternative = nil
        address = displayAddress(url)
        provisionalFailure = false; pendingHistoryItem = nil
        if url.isFileURL {
            provisionalGET = nil
            pendingLocalHTML = nil
            guard let file = URLInput.localHTMLFile(url.absoluteString) else {
                webView.stopLoading()
                activeNavigation = nil
                retryURL = url
                error = "无法打开本地 HTML：文件不存在、已移动或格式不受支持。"
                syncNavigationState()
                return
            }
            let root = file.deletingLastPathComponent().standardizedFileURL
            localHTMLRoots.insert(root)
            pendingLocalHTML = file
            activeNavigation = webView.loadFileURL(file, allowingReadAccessTo: root)
            syncNavigationState()
            return
        }
        pendingLocalHTML = nil
        if reuseSettings, let destination = SettingsRoute(url), let source = webView.url,
           SettingsRoute(source) != nil, source != url, !webView.isLoading {
            webView.callAsyncJavaScript("return window.perchNavigateSettings?.(route, url) === true",
                                        arguments: ["route": destination.rawValue, "url": url.absoluteString],
                                        in: nil, in: .defaultClient) { [weak self] result in
                guard let self, (try? result.get()) as? Bool != true,
                      self.webView.url == source, self.address == url.absoluteString else { return }
                self.load(url, reuseSettings: false)
            }
            return
        }
        let request = URLRequest(url: url, cachePolicy: cachePolicy)
        provisionalGET = Self.retryableGET(request)
        activeNavigation = webView.load(request)
        syncNavigationState()
    }

    private static func retryableGET(_ request: URLRequest) -> URL? {
        guard request.httpMethod == "GET", let url = request.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    func reload(fromOrigin: Bool = false) {
        guard !recoveringServiceWorker else { return }
        if let retryURL {
            load(retryURL, cachePolicy: fromOrigin ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy)
        } else if fromOrigin {
            webView.reloadFromOrigin()
        } else {
            webView.reload()
        }
    }

    func stopLoading() {
        guard !recoveringServiceWorker else { return }
        // Ignore late callbacks from the request the user stopped.
        rememberInterruptedNavigation()
        nextAfterInitialLoad = nil
        pendingLocalHTML = nil
        stoppedNavigation = activeNavigation
        activeNavigation = nil
        pendingHistoryItem = nil
        webView.stopLoading()
        syncNavigationState()
    }

    private func rememberInterruptedNavigation() {
        retryURL = nextAfterInitialLoad.flatMap { Self.retryableGET(URLRequest(url: $0)) } ?? provisionalGET
        provisionalGET = nil
        provisionalFailure = retryURL != nil
        if let retryURL { address = displayAddress(retryURL) }
    }

    private func resetServiceWorkerRecovery() {
        serviceWorkerRecoveryURL = nil
        recoveringServiceWorker = false
    }

    func recoverServiceWorker() {
        guard serviceWorkerRecoveryURL != nil, !recoveringServiceWorker else { return }
        onUserNavigation?()
        recoveringServiceWorker = true
        webView.stopLoading()
        // Commit an un-controlled document before removing the old registration.
        activeNavigation = webView.loadHTMLString("<!doctype html><title></title>", baseURL: nil)
        if activeNavigation == nil {
            resetServiceWorkerRecovery()
            error = "无法开始清理，请重新打开这个站点。"
        }
    }

    private func finishServiceWorkerRecovery(navigation: WKNavigation) {
        guard let destination = serviceWorkerRecoveryURL, let host = destination.host else { return }
        let store = webView.configuration.websiteDataStore
        Task { @MainActor [weak self] in
            let records: [WKWebsiteDataRecord] = await withCheckedContinuation { continuation in
                store.fetchDataRecords(ofTypes: ServiceWorkerRecovery.dataTypes) { continuation.resume(returning: $0) }
            }
            guard let self, self.recoveringServiceWorker, self.activeNavigation === navigation else { return }
            let selected = records.filter { ServiceWorkerRecovery.matches(recordName: $0.displayName, host: host) }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.removeData(ofTypes: ServiceWorkerRecovery.dataTypes, for: selected) { continuation.resume() }
            }
            guard self.recoveringServiceWorker, self.activeNavigation === navigation else { return }
            self.load(destination)
        }
    }

    private var historyItems: [WKBackForwardListItem] {
        webView.backForwardList.backList + (webView.backForwardList.currentItem.map { [$0] } ?? []) + webView.backForwardList.forwardList
    }
    private var canCancelNewNavigation: Bool {
        guard pendingHistoryItem == nil, let current = webView.backForwardList.currentItem else { return false }
        return provisionalFailure || (webView.isLoading && current.url != webView.url)
    }
    private func syncNavigationState() {
        if let target = pendingHistoryItem, target === webView.backForwardList.currentItem, webView.url == target.url {
            pendingHistoryItem = nil
        }
        loading = webView.isLoading && (stoppedNavigation == nil || activeNavigation != nil)
        if showingInitialHome {
            canGoBack = false
            canGoForward = webView.backForwardList.currentItem != nil
            return
        }
        if let target = pendingHistoryItem, let index = historyItems.firstIndex(where: { $0 === target }) {
            canGoBack = index > 0 || hasInitialHome; canGoForward = index < historyItems.count - 1
        } else {
            canGoBack = webView.canGoBack || canCancelNewNavigation || hasInitialHome
            canGoForward = webView.canGoForward
        }
        // URL can change before the current history item; publish when native navigation state agrees.
        if nextAfterInitialLoad == nil, let url = webView.url, url == webView.backForwardList.currentItem?.url,
           address == displayAddress(url) {
            onPageChanged?(isHome)
        }
    }
    func goBack() { navigateHistory(-1) }
    func goForward() { navigateHistory(1) }
    private func navigateHistory(_ step: Int) {
        resetServiceWorkerRecovery()
        if step < 0, canCancelNewNavigation {
            guard let current = webView.backForwardList.currentItem else { return }
            onUserNavigation?()
            retryURL = nil; provisionalGET = nil
            // Explicitly return to the committed item; stopLoading alone can miss a not-yet-started navigation.
            pendingHistoryItem = current
            activeNavigation = webView.go(to: current)
            if activeNavigation == nil { webView.stopLoading(); pendingHistoryItem = nil }
            provisionalFailure = false
            error = nil; httpAlternative = nil
            address = displayAddress(webView.backForwardList.currentItem?.url)
            syncNavigationState()
            return
        }
        if showingInitialHome {
            guard step > 0, let current = webView.backForwardList.currentItem else { return }
            showingInitialHome = false
            address = displayAddress(current.url)
            syncNavigationState()
            onPageChanged?(isHome)
            return
        }
        if step < 0, hasInitialHome, pendingHistoryItem == nil, !webView.canGoBack {
            // 首页属于标签的历史，外部站点从独立的首个文档开始加载。
            stopLoading()
            retryURL = nil; provisionalFailure = false
            error = nil; httpAlternative = nil
            showingInitialHome = true
            address = ""
            syncNavigationState()
            onPageChanged?(true)
            return
        }
        let items = historyItems
        guard let current = pendingHistoryItem ?? webView.backForwardList.currentItem,
              let index = items.firstIndex(where: { $0 === current }), items.indices.contains(index + step) else { return }
        let target = items[index + step]
        retryURL = nil; provisionalGET = nil
        onUserNavigation?()
        error = nil; httpAlternative = nil; provisionalFailure = false
        if target === webView.backForwardList.currentItem {
            pendingHistoryItem = target
            activeNavigation = webView.go(to: target)
            if activeNavigation == nil { webView.stopLoading(); pendingHistoryItem = nil }
            address = displayAddress(target.url)
        } else {
            pendingHistoryItem = target
            activeNavigation = webView.go(to: target)
            if activeNavigation == nil { pendingHistoryItem = nil }
        }
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let stoppedNavigation, navigation === stoppedNavigation { return }
        if recoveringServiceWorker, navigation === activeNavigation { return }
        stoppedNavigation = nil
        retryURL = nil
        resetServiceWorkerRecovery()
        activeNavigation = navigation
        selectionTracker.clear()
        hoverLinks?.clear()
        passwordBridge.dismiss()
        error = nil
        httpAlternative = nil
        favicon.reset()
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard navigation === activeNavigation else { return }
        if recoveringServiceWorker { return }
        provisionalGET = nil
        pendingLocalHTML = nil
        pendingHistoryItem = nil; provisionalFailure = false
        title = webView.title ?? ""
        if DownloadsPage.matches(webView.url) { downloadsPage.start() }
        else { downloadsPage.stop() }
        if HistoryPage.matches(webView.url) { historyPage.start() }
        else { historyPage.stop() }
        settingsPage.stop()
        if SettingsRoute(webView.url) != nil { settingsPage.start() }
        if !showingInitialHome { address = displayAddress(webView.url) }
        favicon.commit(webView.url)
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === activeNavigation else { return }
        if recoveringServiceWorker {
            finishServiceWorkerRecovery(navigation: navigation)
            return
        }
        pendingLocalHTML = nil
        pendingHistoryItem = nil; provisionalFailure = false
        error = nil; httpAlternative = nil
        syncNavigationState()
        title = webView.title ?? ""
        historyPage.restoreView()
        if nextAfterInitialLoad != nil { openNextAfterInitialLoad(); return }
        if isHome { return }
        if let url = webView.url { onVisit?(url.absoluteString, title) }
        favicon.load(from: webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard navigation === activeNavigation, (error as NSError).code != NSURLErrorCancelled else { return }
        if nextAfterInitialLoad != nil { openNextAfterInitialLoad(); return }
        pendingHistoryItem = nil
        if !recoveringServiceWorker { rememberInterruptedNavigation() }
        provisionalFailure = true
        report(error)
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard navigation === activeNavigation, (error as NSError).code != NSURLErrorCancelled else { return }
        if nextAfterInitialLoad != nil { openNextAfterInitialLoad(); return }
        pendingHistoryItem = nil
        report(error)
        syncNavigationState()
    }

    private func openNextAfterInitialLoad() {
        guard let destination = nextAfterInitialLoad else { return }
        nextAfterInitialLoad = nil
        load(destination)
    }

    private func report(_ error: Error) {
        let failure = error as NSError
        guard failure.domain != NSURLErrorDomain || failure.code != NSURLErrorCancelled else { return }
        self.error = error.localizedDescription
        recoveringServiceWorker = false
        serviceWorkerRecoveryURL = ServiceWorkerRecovery.origin(for: failure,
            fallback: mainFrameRequestURL ?? URL(string: address))
        if serviceWorkerRecoveryURL != nil {
            self.error = "站点的离线缓存返回了不允许的重定向。清理后会打开站点首页，请重新发起登录；登录信息和本地数据会保留。"
        }
        httpAlternative = URLInput.httpAlternative(for: address, error: failure)
        if httpAlternative != nil {
            self.error = "这个内网地址无法建立 HTTPS 连接。若服务使用 HTTP，可改用 HTTP 打开（连接不加密）。"
        }
    }


    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if !isAgentBackground(), navigationAction.targetFrame?.isMainFrame == true {
            switch navigationAction.navigationType {
            case .linkActivated, .formSubmitted, .formResubmitted, .backForward: onUserNavigation?()
            default: break
            }
        }
        if isAgentBackground(), navigationAction.targetFrame?.isMainFrame != false,
           (!["http", "https"].contains(navigationAction.request.url?.scheme?.lowercased() ?? "") ||
            navigationAction.request.url?.user != nil || navigationAction.request.url?.password != nil ||
            (navigationAction.request.httpMethod ?? "GET") != "GET" || navigationAction.shouldPerformDownload) {
            decisionHandler(.cancel)
            return
        }
        guard let url = navigationAction.request.url,
              ["http", "https", "about"].contains(url.scheme?.lowercased() ?? "") ||
                allowsLocalFileNavigation(url, navigationType: navigationAction.navigationType) ||
                (downloads != nil && ["blob", "data"].contains(url.scheme?.lowercased() ?? "")) ||
                DownloadsPage.matches(url) ||
                HistoryPage.matches(url) ||
                SettingsRoute(url) != nil ||
                ChatPage.matches(url) ||
                (HomeHistoryPage.matches(url) &&
                    navigationAction.targetFrame?.isMainFrame == true) else {
            error = "此链接使用其他应用的专用协议，Perch 暂不支持打开。"
            decisionHandler(.cancel)
            return
        }
        if !isAgentBackground(), navigationAction.navigationType == .linkActivated, opensInBackground(navigationAction) {
            onNewTab?(url, true)
            decisionHandler(.cancel)
            return
        }
        let download = navigationAction.shouldPerformDownload && downloads != nil && !isAgentBackground()
        if navigationAction.targetFrame?.isMainFrame == true, !download {
            mainFrameRequestURL = url
            provisionalGET = Self.retryableGET(navigationAction.request)
        }
        decisionHandler(download ? .download : .allow)
    }

    private func allowsLocalFileNavigation(_ url: URL, navigationType: WKNavigationType) -> Bool {
        guard url.isFileURL, let file = URLInput.localHTMLFile(url.absoluteString) else { return false }
        let root = file.deletingLastPathComponent().standardizedFileURL
        guard localHTMLRoots.contains(root) else { return false }
        if pendingLocalHTML?.standardizedFileURL == file.standardizedFileURL { return true }
        if let current = webView.url, current.isFileURL { return true }
        if navigationType == .backForward {
            let items = webView.backForwardList.backList + webView.backForwardList.forwardList
            return items.contains { $0.url.standardizedFileURL == url.standardizedFileURL }
        }
        return false
    }

    private func opensInBackground(_ action: WKNavigationAction) -> Bool {
        // WebKit exposes a button bit mask (middle = 1 << 2), unlike NSEvent's zero-based index.
        action.buttonNumber == 1 << 2 || action.modifierFlags.contains(.command)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?
            .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if navigationResponse.canShowMIMEType && disposition != "attachment" { decisionHandler(.allow) }
        else if downloads != nil && !isAgentBackground() { decisionHandler(.download) }
        else {
            error = "此内容需要下载，请在 Perch 标签页中打开。"
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        downloads?.receive(download, in: webView)
        if navigationAction.targetFrame?.isMainFrame == true { restoreAfterDownload() }
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        downloads?.receive(download, in: webView)
        if navigationResponse.isForMainFrame { restoreAfterDownload() }
    }
    private func restoreAfterDownload() {
        // WebKit may report a policy interruption after handing this navigation to WKDownload.
        retryURL = nil; provisionalGET = nil
        activeNavigation = nil
        pendingHistoryItem = nil; provisionalFailure = false
        let document = webView.backForwardList.currentItem?.url
        if document == nil, hasInitialHome { showingInitialHome = true }
        address = showingInitialHome ? "" : displayAddress(document)
        error = nil; syncNavigationState()
        onPageChanged?(isHome)
    }

    // shortcut: links open in tabs; OAuth flows requiring window.opener need a dedicated popup implementation.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if !isAgentBackground(), navigationAction.targetFrame == nil, let url = navigationAction.request.url,
           ["https", "http"].contains(url.scheme?.lowercased() ?? "") ||
            allowsLocalFileNavigation(url, navigationType: .other) {
            onNewTab?(url, opensInBackground(navigationAction))
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard !isAgentBackground() else { completionHandler(); return }
        let alert = NSAlert()
        alert.messageText = webView.url?.host ?? "网页提示"
        alert.informativeText = message
        alert.runModal()
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard !isAgentBackground() else { completionHandler(false); return }
        let alert = NSAlert()
        alert.messageText = webView.url?.host ?? "网页确认"
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        guard !isAgentBackground() else { completionHandler(nil); return }
        let alert = NSAlert()
        alert.messageText = webView.url?.host ?? "网页输入"
        alert.informativeText = prompt
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        completionHandler(alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        downloadsPage.stop()
        historyPage.stop()
        settingsPage.stop()
        error = "网页进程已退出，点击重新加载即可恢复。"
    }
}

@MainActor
final class Store: ObservableObject {
    let downloads: DownloadController
    lazy var linkPreview = LinkPreviewController(store: self)
    lazy var bookmarkEditor = BookmarkEditorController()
    @Published var bookmarkEditRequest: BookmarkEditRequest?
    private let bookmarkClipboardSession = UUID()
    @Published var sites: [Site] = [] { didSet { suggestionRevision &+= 1 } }
    @Published private(set) var homeShortcutOrder: [UUID] = []
    private var orderedHomeIDs: [UUID] {
        let valid = Set(sites.map(\.id))
        var seen = Set<UUID>()
        return (homeShortcutOrder.filter { valid.contains($0) } + sites.map(\.id))
            .filter { seen.insert($0).inserted }
    }
    var homeShortcuts: [Site] {
        let visible = Dictionary(sites.filter { $0.showOnHome != false }.map { ($0.id, $0) },
                                 uniquingKeysWith: { first, _ in first })
        return orderedHomeIDs.compactMap { visible[$0] }
    }
    @discardableResult func reorderHomeShortcuts(_ ids: [UUID]) -> Bool {
        let visible = Set(homeShortcuts.map(\.id))
        guard ids.count == visible.count, Set(ids) == visible,
              !protectedKeys.contains("homeShortcutOrder"), !protectedKeys.contains("sites") else { return false }
        var iterator = ids.makeIterator()
        let order = orderedHomeIDs.map { visible.contains($0) ? iterator.next()! : $0 }
        guard order != orderedHomeIDs else { return true }
        do {
            defaults.set(try JSONEncoder().encode(order), forKey: "homeShortcutOrder")
            homeShortcutOrder = order
            return true
        } catch { notice = "保存首页顺序失败：\(error.localizedDescription)"; return false }
    }
    @Published var tabs: [Tab] = [] { didSet {
        let groups = Set(tabs.filter { $0.groupID == TabGroup.agentID }.map(\.id))
        if agentPageUses.keys.contains(where: { !groups.contains($0) }) {
            agentPageUses = agentPageUses.filter { groups.contains($0.key) }
        }
        pendingInternalPageLoads = pendingInternalPageLoads.filter { id in tabs.contains { $0.id == id } }
        pendingAgentSettings = pendingAgentSettings.filter { id, _ in tabs.contains { $0.id == id } }
        for page in oldValue where !tabs.contains(where: { $0.id == page.id }) {
            var parts = URLComponents(string: page.address)
            parts?.user = nil; parts?.password = nil; parts?.query = nil; parts?.fragment = nil
            ai.referenceClosed(page.id, reference: AIPageReference(title: page.title, url: parts?.url))
        }
        let retained = tabs + tabGroups.flatMap { $0.hiddenTabs ?? [] }
        ai.retainTabs(Set(retained.map(\.id) + retained.compactMap(\.aiOwner) + [AIController.homeID, fullChatOwner]))
    } }
    @Published private(set) var history: [Visit] = [] { didSet { suggestionRevision &+= 1 } }
    @Published var tabGroups: [TabGroup] = []
    @Published var workspaces: [Workspace] = []
    @Published var activeWorkspaceID: UUID?
    @Published var mruWorkspaceIDs: [UUID] = []
    @Published var mruTabGroupIDs: [UUID] = []
    var openTabGroups: [TabGroup] { tabGroups.filter { !$0.hidden } }
    func isDetached(groupID: UUID?) -> Bool {
        guard let groupID, let group = tabGroups.first(where: { $0.id == groupID }) else { return false }
        return group.independentInBar && !group.hidden
    }
    func detachedGroupID(for tabID: UUID) -> UUID? {
        let groupID = tabs.first { $0.id == tabID }?.groupID
        return isDetached(groupID: groupID) ? groupID : nil
    }
    var mainTabGroups: [TabGroup] { openTabGroups.filter { !$0.independentInBar } }
    func workspaceID(of tab: Tab) -> UUID? { tab.workspaceID ?? workspaces.first?.id }
    func tabs(in workspace: UUID) -> [Tab] {
        tabs.filter { workspaceID(of: $0) == workspace }
    }
    func tabs(inGroup id: UUID) -> [Tab] {
        tabGroups.first { $0.id == id }?.hiddenTabs ?? tabs.filter { $0.groupID == id }
    }
    var activeWorkspace: Workspace? { workspaces.first { $0.id == activeWorkspaceID } }
    // The main window never projects groups that own a detached window.
    var activeWorkspaceTabs: [Tab] {
        let detached = Set(tabGroups.lazy.filter { $0.independentInBar && !$0.hidden }.map(\.id))
        let fallback = workspaces.first?.id
        return tabs.filter { tab in
            (activeWorkspaceID == nil || (tab.workspaceID ?? fallback) == activeWorkspaceID) &&
                tab.groupID.map { !detached.contains($0) } != false
        }
    }
    func activeTab(in workspace: Workspace) -> Tab? {
        let preferred = workspace.id == activeWorkspaceID ? selected : workspace.selectedTabID
        if let preferred, let tab = tabs.first(where: { $0.id == preferred && workspaceID(of: $0) == workspace.id && !isDetached(groupID: $0.groupID) }) {
            return tab
        }
        return tabs.first { workspaceID(of: $0) == workspace.id && !isDetached(groupID: $0.groupID) }
    }
    var tabRows: [TabListRow] {
        let visible = activeWorkspaceTabs
        return TabListRow.rows(tabs: visible, groups: mainTabGroups, selected: selected)
    }
    private func updateWorkspaceSelection() {
        if let activeWorkspaceID, let index = workspaces.firstIndex(where: { $0.id == activeWorkspaceID }) {
            let selectedID = selected.flatMap { id in
                tabs.first { $0.id == id && workspaceID(of: $0) == activeWorkspaceID }?.id
            }
            if workspaces[index].selectedTabID != selectedID { workspaces[index].selectedTabID = selectedID }
        }
        guard let selectedID = selected,
              let tab = tabs.first(where: { $0.id == selectedID }),
              let groupID = tab.groupID,
              let groupIndex = tabGroups.firstIndex(where: { $0.id == groupID && !$0.hidden && !$0.independentInBar }) else { return }
        if tabGroups[groupIndex].selectedTabID != selectedID { tabGroups[groupIndex].selectedTabID = selectedID }
    }
    func touchWorkspaceMRU(_ id: UUID) {
        guard workspaces.contains(where: { $0.id == id }) else { return }
        var updated = mruWorkspaceIDs.filter { candidate in
            candidate != id && workspaces.contains(where: { workspace in workspace.id == candidate })
        }
        updated.insert(id, at: 0)
        guard updated != mruWorkspaceIDs else { return }
        mruWorkspaceIDs = updated
        if !protectedKeys.contains("workspaceMRU") { persist(updated, key: "workspaceMRU") }
    }
    func touchTabGroupMRU(_ id: UUID) {
        guard tabGroups.contains(where: { $0.id == id && !$0.hidden }) else { return }
        var updated = mruTabGroupIDs.filter { candidate in
            candidate != id && tabGroups.contains(where: { $0.id == candidate && !$0.hidden })
        }
        updated.insert(id, at: 0)
        guard updated != mruTabGroupIDs else { return }
        mruTabGroupIDs = updated
        if !protectedKeys.contains("tabGroupMRU") { persist(updated, key: "tabGroupMRU") }
    }
    private func switchActiveWorkspace(to id: UUID) {
        guard id != activeWorkspaceID else { touchWorkspaceMRU(id); return }
        if let activeWorkspaceID, let oldIndex = workspaces.firstIndex(where: { $0.id == activeWorkspaceID }) {
            let oldSelection = selected.flatMap { selectedID in
                tabs.first { $0.id == selectedID && workspaceID(of: $0) == activeWorkspaceID }?.id
            }
            workspaces[oldIndex].selectedTabID = oldSelection
        }
        activeWorkspaceID = id
        pendingAddressFocus = nil
        touchWorkspaceMRU(id)
    }
    func selectWorkspace(_ id: UUID) {
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        touchWorkspaceMRU(id)
        guard id != activeWorkspaceID else { return }
        switchActiveWorkspace(to: id)
        if let target = workspaces[index].selectedTabID.flatMap({ selectedID in
            tabs.first { $0.id == selectedID && workspaceID(of: $0) == id }
        }) ?? tabs.first(where: { workspaceID(of: $0) == id }) {
            activate(target.id)
        } else {
            selected = nil
            persistTabs()
        }
    }
    func activateMRUWorkspace() {
        if let id = mruWorkspaceIDs.first(where: { id in workspaces.contains { $0.id == id } }) {
            selectWorkspace(id)
        } else if let first = workspaces.first {
            selectWorkspace(first.id)
        }
    }
    func activateMRUContext() {
        activateMRUWorkspace()
    }
    func isPageVisible(_ tabID: UUID) -> Bool {
        if (selected ?? AIController.homeID) == tabID { return true }
        if isDetached(groupID: tabID) { return activeTab(forTabGroup: tabID) == nil }
        guard let tab = tabs.first(where: { $0.id == tabID }), let groupID = tab.groupID,
              isDetached(groupID: groupID) else { return false }
        return activeTab(forTabGroup: groupID)?.id == tabID
    }
    func activeTab(forTabGroup id: UUID) -> Tab? {
        let preferred = tabGroups.first { $0.id == id }?.selectedTabID
        var first: Tab?, mainSelection: Tab?
        for tab in tabs where tab.groupID == id {
            if tab.id == preferred { return tab }
            if tab.id == selected { mainSelection = tab }
            if first == nil { first = tab }
        }
        return mainSelection ?? first
    }
    func selectDetachedTab(groupID: UUID, tabID: UUID, userInitiated: Bool = false) {
        guard let index = tabGroups.firstIndex(where: { $0.id == groupID && $0.independentInBar && !$0.hidden }),
              tabs.contains(where: { $0.id == tabID && $0.groupID == groupID }) else { return }
        updateTabOpeners(from: activeTab(forTabGroup: groupID)?.id, to: tabID, userInitiated: userInitiated)
        tabGroups[index].selectedTabID = tabID
        ensureTabLoaded(tabID)
        persistTabs()
    }
    @discardableResult
    func newTabDetached(inGroup groupID: UUID, after: UUID? = nil, address: String = "",
                        title: String = "新标签页", select: Bool = true, customTitle: String? = nil) -> UUID? {
        guard let group = tabGroups.first(where: { $0.id == groupID && $0.independentInBar && !$0.hidden }) else { return nil }
        var tab = Tab(title: title, address: address, customTitle: customTitle)
        tab.groupID = groupID
        tab.workspaceID = tabs.first { $0.groupID == groupID }?.workspaceID ?? activeWorkspaceID ?? workspaces.first?.id
        deferInternalPageLoad(tab, select: select)
        if let anchor = after ?? group.selectedTabID, let at = tabs.firstIndex(where: { $0.id == anchor && $0.groupID == groupID }) {
            tabs.insert(tab, at: at + 1)
        } else if let last = tabs.lastIndex(where: { $0.groupID == groupID }) {
            tabs.insert(tab, at: last + 1)
        } else { tabs.append(tab) }
        recordTabOpener(for: tab, after: after, current: group.selectedTabID, select: select)
        icons[tab.id] = FaviconCache.image(for: tab.address, defaults: defaults)
        if select {
            selectDetachedTab(groupID: groupID, tabID: tab.id)
            if address.isEmpty { pendingAddressFocus = tab.id }
        } else {
            ensureTabLoaded(tab.id)
        }
        persistTabs()
        return tab.id
    }
    func setTabGroupIndependent(_ id: UUID, _ independent: Bool) {
        guard let index = tabGroups.firstIndex(where: { $0.id == id }),
              tabGroups[index].independentInBar != independent else { return }
        let memberIDs = Set(tabs.lazy.filter { $0.groupID == id }.map(\.id))
        tabOpeners = tabOpeners.filter { memberIDs.contains($0.key) == memberIDs.contains($0.value.id) }
        if independent {
            let members = tabs.filter { $0.groupID == id }
            if !members.contains(where: { $0.id == tabGroups[index].selectedTabID }) {
                tabGroups[index].selectedTabID = members.first?.id
            }
            if let selectedID = tabGroups[index].selectedTabID { ensureTabLoaded(selectedID) }
            tabGroups[index].independentInBar = true
            if let selected, tabs.first(where: { $0.id == selected })?.groupID == id {
                self.selected = activeWorkspaceTabs.first { $0.id != selected }?.id
            }
            // The main window may show the same workspace slot; re-activate its remaining selection.
            if let fallback = self.selected { ensureTabLoaded(fallback) }
        } else {
            tabGroups[index].independentInBar = false
            tabGroups[index].collapsed = false
        }
        normalizeTabGroups()
        persistTabs()
    }
    func setTabGroupBarIcon(_ id: UUID, mode: BarIconMode, symbol: String? = nil) {
        guard let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        tabGroups[index].barIconMode = mode
        if mode == .fixed, let symbol, !symbol.isEmpty { tabGroups[index].barIconSymbol = symbol }
        persistTabs()
    }
    func barIconMode(for group: TabGroup) -> BarIconMode {
        group.barIconMode ?? settings.defaultGroupBarIconMode
    }
    func setWindowPinned(_ pinned: Bool, groupID: UUID?) {
        if let groupID {
            guard let index = tabGroups.firstIndex(where: { $0.id == groupID }) else { return }
            tabGroups[index].windowPinned = pinned
            persistTabs()
        } else {
            self.pinned = pinned
            changeWindow?()
        }
    }
    func moveDetachedTab(_ id: UUID, in groupID: UUID, to insertion: Int) {
        guard isDetached(groupID: groupID) else { return }
        let slots = tabs.indices.filter { tabs[$0].groupID == groupID }
        var members = slots.map { tabs[$0] }
        guard (0...members.count).contains(insertion), let source = members.firstIndex(where: { $0.id == id }) else { return }
        let member = members.remove(at: source)
        members.insert(member, at: insertion - (source < insertion ? 1 : 0))
        var reordered = tabs
        for (index, member) in zip(slots, members) { reordered[index] = member }
        tabs = reordered
        persistTabs()
    }

    func setMainBarIcon(_ mode: BarIconMode, symbol: String? = nil) {
        var next = settings
        next.mainBarIconMode = mode
        if let symbol { next.mainBarIconSymbol = symbol }
        do { try saveSettings(next) }
        catch { notice = error.localizedDescription }
    }

    func chooseMainBarIcon() {
        IconLibraryPicker.present(currentSymbol: settings.mainBarIconSymbol) { [weak self] symbol in
            self?.setMainBarIcon(.fixed, symbol: symbol)
        }
    }
    @Published var importedBookmarks: [String: [BookmarkNode]] = [:] { didSet { suggestionRevision &+= 1 } }
    @Published private(set) var suggestionRevision = 0
    let addressSuggestionSearch = AddressSuggestionSearch()
    @Published var bookmarkFolders: [BookmarkFolder] = []
    @Published var pendingPassword: SavedPassword?
    private(set) var pendingPasswordGroupID: UUID?
    let passwords: PasswordVault
    let ai: AIController
    @Published private var homeAIVisible = false
    var aiVisible: Bool {
        get { aiVisible(for: selected) }
        set { setAIVisible(newValue, tabID: selected) }
    }
    func aiVisible(for id: UUID?) -> Bool {
        guard let page = tabs.first(where: { $0.id == id }) else { return id == nil && homeAIVisible }
        return !page.isChat && page.aiSidebarOpen == true
    }
    func setAIVisible(_ visible: Bool, tabID: UUID?) {
        let wasVisible = aiVisible(for: tabID)
        if let index = tabs.firstIndex(where: { $0.id == tabID }) {
            guard !tabs[index].isChat else { return }
            tabs[index].aiSidebarOpen = visible
            persistTabs()
        } else if tabID == nil { homeAIVisible = visible }
        if visible && !wasVisible { referenceCurrentPage(tabID: tabID) }
        if visible { ai.restoreAgentSession(chatOwner(for: tabID)) }
    }
    @Published var selected: UUID? { didSet {
        updateTabOpeners(from: oldValue, to: selected, userInitiated: false)
        if oldValue != selected, let oldValue { browsers[oldValue]?.settingsPage.deactivate() }
        if oldValue != selected {
            pageZoom.close()
            if bookmarkEditRequest != nil { bookmarkEditRequest = nil }
            bookmarkEditor.close()
        }
        if oldValue != selected, let selected, tabs.contains(where: { $0.id == selected }) {
            activationHistory.removeAll { $0 == selected }
            activationHistory.append(selected)
        }
        if pendingAddressFocus != selected { pendingAddressFocus = nil }
        if oldValue != selected, let oldValue { browsers[oldValue]?.passwordBridge.dismiss() }
        if oldValue != selected { selectionChanged?(oldValue, selected) }
        if oldValue != selected { updateWorkspaceSelection() }
        persistTabs()
        if isChatPage || aiVisible { ai.restoreAgentSession(chatOwner) }
    } }
    @Published var pendingAddressFocus: UUID?
    @Published var pinned = false
    @Published var adding = false
    @Published var notice: String?
    @Published var availableUpdate: UpdateCheck.Release?
    @Published private(set) var checkingUpdate = false
    @Published private(set) var updateCheckMessage: String?
    @Published private(set) var updatePhase: UpdatePhase = .idle
    @Published private(set) var updateDownloadProgress: Double?
    @Published private(set) var confirmingUpdate = false
    @Published private(set) var recentReleases: [UpdateCheck.Release] = []
    @Published private(set) var recentReleasesHasMore = false
    @Published private(set) var loadingMoreReleases = false
    @Published private(set) var releaseHistoryError: String?
    private var recentReleasesPage = 0
    private var loadMoreReleasesTask: Task<Void, Never>?
    private var preparedUpdate: PreparedUpdate?
    private var updateTask: Task<Void, Never>?
    private var updateDownloadTask: Task<Void, Never>?
    private var updateDownloadGeneration = 0
    private var updateTimer: Timer?
    private var updateWakeObserver: NSObjectProtocol?
    private var updateSchedulerActive = false
    var updateTargetURL = Bundle.main.bundleURL
    var updateSession: URLSession = .shared
    var updateDownloader: (UpdateCheck.Release, URLSession, @escaping @Sendable (Double?) -> Void) async throws -> URL = {
        try await UpdateInstaller.download($0, session: $1, progress: $2)
    }
    var updatePreparer: (URL, UpdateCheck.Release, URL) async throws -> PreparedUpdate = UpdateInstaller.prepareInBackground
    var updateLauncher: (PreparedUpdate) throws -> Void = UpdateInstaller.launchInstall
    var quitForUpdate: () -> Void = { NSApplication.shared.terminate(nil) }
    @Published var importing = false
    @Published var recentlyClosed: [Tab] = []
    @Published var settings: BrowserSettings
    @Published var icons: [UUID: NSImage] = [:]
    private var browsers: [UUID: Browser] = [:]
    struct AgentPageUse: Equatable {
        var turn: UUID?
        var takenOver = false
        var operation: UUID?
        var action: String?
        var agentControlsPage: Bool { turn != nil && !takenOver }
    }
    @Published private(set) var agentPageUses: [UUID: AgentPageUse] = [:]
    private lazy var websiteDataStore: WKWebsiteDataStore = defaults === UserDefaults.standard ? .default() : .nonPersistent()
    private(set) var pendingInternalPageLoads: Set<UUID> = []
    var windowedTabLists: [UUID?: () -> Bool] = [:]
    private var immediateTabLayouts: [UUID?: (rows: [TabListRow], pending: Bool)] = [:]

    func performTabShortcut(in groupID: UUID?, _ action: () -> Void) {
        guard let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat else {
            immediateTabLayouts.removeValue(forKey: groupID)
            action()
            return
        }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            action()
            immediateTabLayouts[groupID] = (WindowScope(store: self, groupID: groupID).rows, true)
        }
    }

    func tabLayoutIsImmediate(in groupID: UUID?, rows: [TabListRow]) -> Bool {
        immediateTabLayouts[groupID]?.rows == rows
    }

    func consumeImmediateTabLayout(in groupID: UUID?, rows: [TabListRow]) -> Bool {
        guard let layout = immediateTabLayouts[groupID] else { return false }
        guard layout.rows == rows else {
            immediateTabLayouts.removeValue(forKey: groupID)
            return false
        }
        if layout.pending { immediateTabLayouts[groupID]?.pending = false }
        return layout.pending
    }
    private var activationHistory: [UUID] = []
    private var tabOpeners: [UUID: (id: UUID, temporary: Bool)] = [:]
    let defaults: UserDefaults
    let pageZoom: PageZoom
    var selectedZoomKey: String? { zoomKey(for: selected) }
    func zoomKey(for id: UUID?) -> String? {
        guard let tab = tabs.first(where: { $0.id == id }) else { return PageZoom.home }
        if tab.isHome { return PageZoom.home }
        if tab.isChat { return PageZoom.chat }
        if let address = browsers[tab.id]?.address, !address.isEmpty { return PageZoom.key(for: address) }
        return PageZoom.key(for: tab.address)
    }
    var lastUpdateCheckAt: Date? { UpdateSchedule.lastCheck(in: defaults) }
    var updateCheckScheduled: Bool { updateTimer != nil }

    func startUpdateScheduling(current: String = UpdateCheck.currentVersion, session: URLSession = .shared) {
        guard !updateSchedulerActive else { return }
        updateSchedulerActive = true
        updateWakeObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleUpdateWake() }
        }
        checkForUpdates(current: current, session: session)
    }
    func stopUpdateScheduling() {
        updateSchedulerActive = false
        updateTimer?.invalidate()
        updateTimer = nil
        if let updateWakeObserver {
            NotificationCenter.default.removeObserver(updateWakeObserver)
            self.updateWakeObserver = nil
        }
    }
    func handleUpdateWake(current: String = UpdateCheck.currentVersion, session: URLSession = .shared) {
        guard updateSchedulerActive else { return }
        checkForUpdates(current: current, session: session)
    }
    private func scheduleNextUpdateCheck(now: Date = Date()) {
        updateTimer?.invalidate()
        updateTimer = nil
        guard updateSchedulerActive else { return }
        let deadline = UpdateSchedule.nextCheckDate(lastCheck: lastUpdateCheckAt, now: now)
        let delay = max(0, deadline.timeIntervalSince(now))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.automaticUpdateTimerFired() }
        }
        timer.tolerance = delay > 0 ? min(UpdateSchedule.timerTolerance, max(1, delay * 0.1)) : 0
        RunLoop.main.add(timer, forMode: .common)
        updateTimer = timer
    }
    private func automaticUpdateTimerFired() {
        updateTimer = nil
        guard updateSchedulerActive else { return }
        checkForUpdates()
    }
    func checkForUpdates(manual: Bool = false, current: String = UpdateCheck.currentVersion,
                         session: URLSession = .shared) {
        guard !checkingUpdate else { return }
        let now = Date()
        if !manual && !UpdateSchedule.isDue(lastCheck: lastUpdateCheckAt, now: now) {
            scheduleNextUpdateCheck(now: now)
            return
        }
        checkingUpdate = true
        updateCheckMessage = nil
        updateTimer?.invalidate()
        updateTimer = nil
        updateTask = Task { @MainActor [weak self] in
            let result: Result<UpdateCheck.CheckResult, Error>
            do { result = .success(try await UpdateCheck.checkForUpdate(current: current, session: session)) }
            catch { result = .failure(error) }
            guard !Task.isCancelled, let self else { return }
            UpdateSchedule.recordCheck(at: Date(), in: self.defaults)
            switch result {
            case .success(let check):
                let latest = check.latest
                if latest?.tag != self.availableUpdate?.tag { self.resetPendingUpdate() }
                self.availableUpdate = latest
                self.loadMoreReleasesTask?.cancel()
                self.loadMoreReleasesTask = nil
                self.loadingMoreReleases = false
                self.recentReleases = check.page.releases
                self.recentReleasesHasMore = check.page.hasMore
                self.recentReleasesPage = check.page.releases.isEmpty ? 0 : 1
                self.releaseHistoryError = nil
                self.saveReleaseHistory()
                if manual && latest == nil { self.updateCheckMessage = "当前已是最新版本" }
                if latest != nil, self.updatePhase == .idle { self.downloadUpdate() }
            case .failure(let error):
                if manual { self.updateCheckMessage = "无法检查更新：\(error.localizedDescription)" }
            }
            self.checkingUpdate = false
            self.updateTask = nil
            self.scheduleNextUpdateCheck()
        }
    }

    private func saveReleaseHistory() {
        let history = UpdateCheck.ReleaseHistory(releases: recentReleases, hasMore: recentReleasesHasMore,
                                                 pages: recentReleasesPage, fetchedAt: Date())
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: UpdateCheck.historyCacheKey)
        }
    }

    func loadMoreReleases(current: String = UpdateCheck.currentVersion, session: URLSession? = nil) {
        guard !loadingMoreReleases, recentReleasesHasMore, recentReleasesPage > 0 else { return }
        let nextPage = recentReleasesPage + 1
        let requestSession = session ?? updateSession
        loadingMoreReleases = true
        releaseHistoryError = nil
        loadMoreReleasesTask?.cancel()
        loadMoreReleasesTask = Task { @MainActor [weak self] in
            let result: Result<UpdateCheck.ReleasePage, Error>
            do { result = .success(try await UpdateCheck.releases(page: nextPage, current: current, session: requestSession)) }
            catch { result = .failure(error) }
            guard let self, !Task.isCancelled, self.recentReleasesPage == nextPage - 1 else { return }
            switch result {
            case .success(let page):
                let existing = Set(self.recentReleases.map(\.tag))
                self.recentReleases += page.releases.filter { !existing.contains($0.tag) }
                self.recentReleasesHasMore = page.hasMore
                self.recentReleasesPage = nextPage
                self.releaseHistoryError = nil
                self.saveReleaseHistory()
            case .failure(let error):
                self.releaseHistoryError = "加载更多版本失败：\(error.localizedDescription)"
            }
            self.loadingMoreReleases = false
            self.loadMoreReleasesTask = nil
        }
    }
    func cancelUpdateCheck() {
        updateTask?.cancel()
        updateTask = nil
        checkingUpdate = false
        if updateSchedulerActive { scheduleNextUpdateCheck() }
    }
    func cancelPendingUpdate() {
        guard updatePhase != .installing else { return }
        resetPendingUpdate()
    }
    private func resetPendingUpdate() {
        guard updatePhase != .installing else { return }
        updateDownloadGeneration &+= 1
        updateDownloadTask?.cancel()
        updateDownloadTask = nil
        if let prepared = preparedUpdate {
            try? FileManager.default.removeItem(at: prepared.stagingDirectory)
        }
        preparedUpdate = nil
        confirmingUpdate = false
        updateDownloadProgress = nil
        if updatePhase != .idle { updatePhase = .idle }
    }
    func performUpdateAction() {
        guard availableUpdate != nil else { return }
        switch updatePhase {
        case .idle, .failed: downloadUpdate()
        case .ready:
            if ai.hasRunningConversation || downloads.hasUnfinishedTransfers {
                confirmingUpdate = true
            } else {
                installUpdate()
            }
        case .downloading, .staging, .installing: break
        }
    }
    func cancelUpdateConfirmation() {
        confirmingUpdate = false
    }
    func confirmUpdateInstall() {
        guard confirmingUpdate else { return }
        confirmingUpdate = false
        installUpdate()
    }
    func downloadUpdate() {
        guard let release = availableUpdate else { return }
        switch updatePhase {
        case .downloading, .staging, .ready, .installing: return
        case .idle, .failed: break
        }
        updatePhase = .downloading
        updateDownloadProgress = 0
        confirmingUpdate = false
        updateDownloadGeneration &+= 1
        let generation = updateDownloadGeneration
        updateDownloadTask?.cancel()
        let target = updateTargetURL
        let session = updateSession
        let download = updateDownloader
        let prepare = updatePreparer
        let progress: @Sendable (Double?) -> Void = { [weak self] value in
            guard let value else { return }
            Task { @MainActor [weak self] in
                guard let self, self.updateDownloadGeneration == generation,
                      self.availableUpdate?.tag == release.tag, self.updatePhase == .downloading else { return }
                let rounded = ((min(1, max(0, value)) * 100).rounded() / 100)
                if self.updateDownloadProgress != rounded { self.updateDownloadProgress = rounded }
            }
        }
        updateDownloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            @MainActor func isCurrent() -> Bool {
                !Task.isCancelled && self.updateDownloadGeneration == generation &&
                    self.availableUpdate?.tag == release.tag
            }
            do {
                let downloaded = try await download(release, session, progress)
                defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
                try Task.checkCancellation()
                guard isCurrent() else { return }
                self.updateDownloadProgress = nil
                self.updatePhase = .staging
                let prepared = try await prepare(downloaded, release, target)
                guard isCurrent() else {
                    try? FileManager.default.removeItem(at: prepared.stagingDirectory)
                    return
                }
                self.preparedUpdate = prepared
                self.updatePhase = .ready
                self.updateDownloadTask = nil
            } catch {
                guard self.updateDownloadGeneration == generation else { return }
                self.updateDownloadProgress = nil
                if Task.isCancelled || error is CancellationError {
                    self.updatePhase = .idle
                } else {
                    self.updatePhase = .failed(error.localizedDescription)
                }
                self.updateDownloadTask = nil
            }
        }
    }
    func installUpdate() {
        guard updatePhase == .ready, let prepared = preparedUpdate else { return }
        confirmingUpdate = false
        updatePhase = .installing
        updateDownloadProgress = nil
        do {
            try updateLauncher(prepared)
        } catch {
            try? FileManager.default.removeItem(at: prepared.stagingDirectory)
            preparedUpdate = nil
            updatePhase = .failed(error.localizedDescription)
            return
        }
        preparedUpdate = nil
        quitForUpdate()
    }
    func cachedFavicon(_ address: String) -> NSImage? { FaviconCache.image(for: address, defaults: defaults) }
    func openBookmarks(scope: BookmarkScope = .root, groupID: UUID? = nil) {
        switch scope {
        case .all: settingsBookmarkScope = "all"
        case .root: settingsBookmarkScope = "root"
        case .folder(let id): settingsBookmarkScope = "folder:" + id.uuidString
        case .group(let id): settingsBookmarkScope = "group:" + id.uuidString
        case .imported(let name): settingsBookmarkScope = "imported:" + name
        }
        openSettings(.bookmarks, groupID: groupID)
        browser?.settingsPage.update()
    }
    var settingsBookmarkScope = "all"
    var pendingAgentSettings: [UUID: (provider: UUID, suggestDeepSeekKey: Bool)] = [:]
    private var protectedKeys = Set<String>()
    var changeWindow: (() -> Void)?
    var restoreWindowPlacement: (() -> Void)?
    var hideWindow: (() -> Void)?
    var applyDockVisibility: ((Bool) -> Void)?
    var applyHotkeys: ((BrowserSettings) throws -> Void)?
    var shortcutRecording: ((Bool) -> Void)?
    var prepareTabSelection: (() -> Void)?
    var prepareNavigation: (() -> Void)?
    var selectionChanged: ((UUID?, UUID?) -> Void)?
    var homeAddressDrafts: [UUID: [Bool: String]] = [:]

    init(defaults: UserDefaults = .standard, downloadDirectory: URL? = nil) {
        self.defaults = defaults
        pageZoom = PageZoom(defaults: defaults)
        downloads = DownloadController(defaults: defaults, directory: downloadDirectory)
        ai = AIController(defaults: defaults)
        passwords = PasswordVault(memoryOnly: defaults !== UserDefaults.standard)
        settings = BrowserSettings()
        if let data = defaults.data(forKey: "settings") {
            do { settings = try JSONDecoder().decode(BrowserSettings.self, from: data) }
            catch { protectedKeys.insert("settings"); notice = "设置数据无法读取，已保留原数据。" }
        }
        PerchTheme.shared.selection = settings.theme
        PerchTheme.shared.chatFontSize = settings.chatFontSize
        if let data = defaults.data(forKey: "sites") {
            do { sites = try JSONDecoder().decode([Site].self, from: data) }
            catch { protectedKeys.insert("sites"); notice = "收藏数据无法读取，原始数据已保留。请先备份再添加网站。" }
        } else { sites = Site.defaults }
        homeShortcutOrder = restore([UUID].self, key: "homeShortcutOrder") ?? []
        if Set(homeShortcutOrder).count != homeShortcutOrder.count ||
            (defaults.object(forKey: "homeShortcutOrder") != nil && defaults.data(forKey: "homeShortcutOrder") == nil) {
            protectedKeys.insert("homeShortcutOrder"); homeShortcutOrder = []
            notice = "首页顺序数据无法读取，已保留原数据。"
        }
        let restoredTabs = restore([Tab].self, key: "tabs") ?? []
        let restoredSelection = defaults.string(forKey: "selectedTab").flatMap(UUID.init(uuidString:))
        let chatTab = restoredTabs.first { $0.chatOwner != nil && $0.id == restoredSelection } ??
            restoredTabs.first { $0.chatOwner != nil }
        tabGroups = restore([TabGroup].self, key: "tabGroups") ?? []
        do { try TabGroup.validateStoredTabs(tabGroups) }
        catch {
            protectedKeys.insert("tabGroups"); tabGroups = []
            notice = "标签组数据无法读取，已保留原数据。\(error.localizedDescription)"
        }
        var restoredWorkspaces = restore([Workspace].self, key: "workspaces") ?? []
        var seenWorkspaces = Set<UUID>()
        restoredWorkspaces = restoredWorkspaces.filter { workspace in
            guard seenWorkspaces.insert(workspace.id).inserted else { return false }
            let name = workspace.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty
        }
        for index in restoredWorkspaces.indices {
            restoredWorkspaces[index].name = String(restoredWorkspaces[index].name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        }
        if restoredWorkspaces.isEmpty { restoredWorkspaces = [Workspace(name: "分组 1")] }
        let defaultWorkspaceID = restoredWorkspaces[0].id
        workspaces = restoredWorkspaces
        activeWorkspaceID = defaultWorkspaceID
        fullChatOwner = defaults.string(forKey: "fullChatOwner").flatMap(UUID.init(uuidString:)) ??
            chatTab?.chatOwner ?? tabGroups.flatMap { $0.hiddenTabs ?? [] }.compactMap(\.chatOwner).first ?? AIController.homeID
        let legacyTabs = restoredTabs + tabGroups.flatMap { $0.hiddenTabs ?? [] }
        ai.recoverLegacyChatDrafts(Set(legacyTabs.compactMap(\.chatOwner)))
        let validWorkspaceIDs = Set(restoredWorkspaces.map(\.id))
        func normalizedWorkspaceID(_ current: UUID?) -> UUID {
            if let current, validWorkspaceIDs.contains(current) { return current }
            return defaultWorkspaceID
        }
        tabs = restoredTabs.map { tab in
            var tab = tab; tab.migrateChat()
            tab.workspaceID = normalizedWorkspaceID(tab.workspaceID)
            return tab
        }
        for index in tabGroups.indices {
            tabGroups[index].hiddenTabs = tabGroups[index].hiddenTabs?.map { tab in
                var tab = tab; tab.migrateChat()
                tab.workspaceID = normalizedWorkspaceID(tab.workspaceID)
                return tab
            }
        }
        // Tabs and group metadata form one logical snapshot; preserve both if either cannot be decoded.
        if protectedKeys.contains("tabs") || protectedKeys.contains("tabGroups") {
            protectedKeys.formUnion(["tabs", "tabGroups"])
        }
        let storedActiveWorkspaceID = defaults.string(forKey: "activeWorkspaceID").flatMap(UUID.init(uuidString:))
        var resolvedActiveWorkspaceID = defaultWorkspaceID
        if let restoredSelection, let tab = tabs.first(where: { $0.id == restoredSelection }),
           let workspaceID = tab.workspaceID, validWorkspaceIDs.contains(workspaceID) {
            resolvedActiveWorkspaceID = workspaceID
        } else if let storedActiveWorkspaceID, validWorkspaceIDs.contains(storedActiveWorkspaceID) {
            resolvedActiveWorkspaceID = storedActiveWorkspaceID
        }
        for index in workspaces.indices {
            let workspaceID = workspaces[index].id
            let members = tabs.filter { $0.workspaceID == workspaceID }
            let storedSelection = workspaces[index].selectedTabID.flatMap { selectedID in
                members.first { $0.id == selectedID }?.id
            }
            if workspaceID == resolvedActiveWorkspaceID,
               let restoredSelection, members.contains(where: { $0.id == restoredSelection }) {
                workspaces[index].selectedTabID = restoredSelection
            } else {
                workspaces[index].selectedTabID = storedSelection
            }
        }
        var restoredMRU = restore([UUID].self, key: "workspaceMRU") ?? []
        var seenMRU = Set<UUID>()
        restoredMRU = restoredMRU.filter { validWorkspaceIDs.contains($0) && seenMRU.insert($0).inserted }
        restoredMRU.removeAll { $0 == resolvedActiveWorkspaceID }
        restoredMRU.insert(resolvedActiveWorkspaceID, at: 0)
        activeWorkspaceID = resolvedActiveWorkspaceID
        mruWorkspaceIDs = restoredMRU
        let restoredGroupMRU = restore([UUID].self, key: "tabGroupMRU") ?? []
        var seenGroupMRU = Set<UUID>()
        mruTabGroupIDs = restoredGroupMRU.filter { seenGroupMRU.insert($0).inserted }
        normalizeTabGroups()
        let savedPages = tabs + tabGroups.flatMap { $0.hiddenTabs ?? [] }
        ai.classifyWebConversations(owners: Set(savedPages.filter { !$0.isHome && !$0.isChat }.map { $0.aiOwner ?? $0.id }))
        for tab in tabs { icons[tab.id] = FaviconCache.image(for: tab.address, defaults: defaults) }
        history = Self.normalizedHistory(restore([Visit].self, key: "history") ?? [])
        if let data = defaults.data(forKey: UpdateCheck.historyCacheKey),
           let cached = try? JSONDecoder().decode(UpdateCheck.ReleaseHistory.self, from: data),
           !cached.releases.isEmpty {
            recentReleases = cached.releases
            recentReleasesHasMore = cached.hasMore
            recentReleasesPage = cached.pages
        }
        importedBookmarks = restore([String: [BookmarkNode]].self, key: "importedBookmarks") ?? [:]
        bookmarkFolders = restore([BookmarkFolder].self, key: "bookmarkFolders") ?? []
        if let activeWorkspaceID,
           let saved = workspaces.first(where: { $0.id == activeWorkspaceID })?.selectedTabID,
           let targetID = (activeWorkspaceTabs.first { $0.id == saved } ?? activeWorkspaceTabs.first)?.id {
            selected = targetID
            activate(targetID, select: false)
        }
        // Detached group windows restore their own active tab eagerly so their toolbar and page match the main window.
        for group in tabGroups where group.independentInBar && !group.hidden {
            if let selectedID = group.selectedTabID ?? tabs.first(where: { $0.groupID == group.id })?.id {
                ensureTabLoaded(selectedID)
            }
        }
        persistTabs()
        ai.browserStore = self
        ai.restoreAgentSession(fullChatOwner)
        if aiVisible { ai.restoreAgentSession(chatOwner) }
    }

    var browser: Browser? {
        guard let selected, tabs.contains(where: { $0.id == selected && !$0.isHome && !$0.isChat }) else { return nil }
        return browsers[selected]
    }
    func cachedBrowser(for id: UUID) -> Browser? { browsers[id] }
    func visibleTabID(for webView: WKWebView) -> UUID? {
        browsers.first { $0.value.webView === webView && isPageVisible($0.key) }?.key
    }
    func browser(in window: NSWindow) -> Browser? {
        browsers.first { $0.value.webView.window === window && isPageVisible($0.key) }?.value
    }

    func open(_ site: Site, tabID: UUID? = nil) {
        let target = tabID ?? selected
        if target == nil || target == AIController.homeID || isDetached(groupID: target) ||
            tabs.first(where: { $0.id == target })?.isHome == true {
            navigate(site.address, tabID: tabID)
        } else if let tabID, let groupID = tabs.first(where: { $0.id == tabID })?.groupID, isDetached(groupID: groupID) {
            _ = newTabDetached(inGroup: groupID, after: tabID)
            if let created = tabGroups.first(where: { $0.id == groupID })?.selectedTabID {
                navigate(site.address, tabID: created)
            }
        } else { newTab(address: site.address, title: site.title) }
    }

    func openReferencedPage(_ url: URL, from source: UUID? = nil) {
        guard let page = AIController.pageURL(url),
              let safeURL = URLInput.parse(url.absoluteString, search: false) else { return }
        let scope = WindowScope(store: self, groupID: source.flatMap { detachedGroupID(for: $0) })
        if let tab = scope.tabs.first(where: { tab in
            guard !tab.isChat, let address = URL(string: browsers[tab.id]?.address ?? tab.address) else { return false }
            return AIController.pageURL(address) == page
        }) {
            activate(tab.id)
        } else {
            newTab(address: safeURL.absoluteString, after: source)
        }
    }

    func openBookmarks(_ sites: [Site], after source: UUID? = nil) {
        let source = source ?? selected
        let workspace = tabs.first { $0.id == source }.flatMap { workspaceID(of: $0) } ?? activeWorkspaceID
        var added = sites.filter { URLInput.parse($0.address, search: false) != nil }
            .map { site -> Tab in
                var tab = Tab(title: site.title, address: site.address)
                tab.workspaceID = workspace ?? workspaces.first?.id
                return tab
            }
        guard let first = added.first else { return }
        if let index = tabs.firstIndex(where: { $0.id == source }), let group = tabs[index].groupID {
            for index in added.indices { added[index].groupID = group }
            tabs.insert(contentsOf: added, at: index + 1)
        } else { tabs.append(contentsOf: added) }
        // Only load the active page; the other tabs load when selected.
        activate(first.id)
    }

    func activate(_ id: UUID, select: Bool = true, startsAtHome: Bool = false, nextAfterInitialLoad: URL? = nil,
                  userInitiated: Bool = false) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        if let groupID = tab.groupID, isDetached(groupID: groupID) {
            ensureTabLoaded(id, startsAtHome: startsAtHome, nextAfterInitialLoad: nextAfterInitialLoad)
            if select { selectDetachedTab(groupID: groupID, tabID: id, userInitiated: userInitiated) }
            return
        }
        if select, let workspaceID = workspaceID(of: tab), workspaceID != activeWorkspaceID,
           workspaces.contains(where: { $0.id == workspaceID }) {
            switchActiveWorkspace(to: workspaceID)
        }
        if select, selected != id, let groupID = tab.groupID, let index = tabGroups.firstIndex(where: { $0.id == groupID }),
           tabGroups[index].collapsed { tabGroups[index].collapsed = false }
        ensureTabLoaded(id, startsAtHome: startsAtHome, nextAfterInitialLoad: nextAfterInitialLoad)
        if select {
            if userInitiated { updateTabOpeners(from: selected, to: id, userInitiated: true) }
            selected = id
        }
        if let browser = browsers[id], SettingsRoute(browser.webView.url) != nil { browser.settingsPage.start() }
    }

    func pageTitle(for address: String) -> String {
        if let title = URLInput.localHTMLTitle(address) { return title }
        return URL(string: address)?.host ?? address
    }

    func ensureTabLoaded(_ id: UUID, startsAtHome: Bool = false, nextAfterInitialLoad: URL? = nil) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        if icons[id] == nil { icons[id] = FaviconCache.image(for: tab.address, defaults: defaults) }
        if browsers[id] == nil, !pendingInternalPageLoads.contains(id),
           let url = URLInput.localHTMLAddress(tab.address) ?? URLInput.parseNavigation(tab.address, search: false) {
            let agent = tab.groupID == TabGroup.agentID
            let currentViewport = browser?.webView.bounds.size ?? .zero
            let viewport = currentViewport.width > 0 && currentViewport.height > 0 ?
                currentViewport : NSSize(width: 1024, height: 768)
            let view = Browser(url: url, userAgent: settings.userAgent,
                               dataStore: websiteDataStore,
                               trackHoverLinks: true, previewDefaults: defaults, startsAtHome: startsAtHome, downloads: downloads,
                               nextAfterInitialLoad: nextAfterInitialLoad, viewport: agent ? viewport : .zero,
                               pageZoom: pageZoom,
                               isAgentBackground: { [weak self] in
                                   self?.agentPageUses[id]?.agentControlsPage == true || (agent && self?.selected != id)
                               })
            view.onUserNavigation = { [weak self] in self?.releaseAgentPage(id) }
            view.historyPage.store = self
            view.settingsPage.store = self
            view.onPageChanged = { [weak self, weak view] home in
                guard let self, let view, self.browsers[id] === view,
                      let index = self.tabs.firstIndex(where: { $0.id == id }) else { return }
                let title = home ? (view.address.isEmpty ? "新标签页" : HomeHistoryPage.title) :
                    (view.title.isEmpty ? self.pageTitle(for: view.address) : view.title)
                guard self.tabs[index].address != view.address || self.tabs[index].title != title else { return }
                if home && !self.tabs[index].isHome {
                    self.homeAddressDrafts[id]?[true] = nil
                }
                self.tabs[index].address = view.address
                self.tabs[index].title = title
                self.persistTabs()
            }
            linkPreview.start()
            view.hoverLinks?.changed = { [weak self] in self?.linkPreview.hoverChanged() }
            view.onVisit = { [weak self, weak view] address, title in
                guard let self, let view, self.browsers[id] === view, let index = self.tabs.firstIndex(where: { $0.id == id }) else { return }
                self.tabs[index].address = address
                self.tabs[index].title = title.isEmpty ? self.pageTitle(for: address) : title
                self.persistTabs()
                self.recordVisit(title: title, address: address)
            }
            view.onTitleChanged = { [weak self, weak view] title in
                guard let self, let view, self.browsers[id] === view, !title.isEmpty,
                      let index = self.tabs.firstIndex(where: { $0.id == id && $0.address == view.address }) else { return }
                self.tabs[index].title = title
                self.persistTabs()
                if self.settings.historyRecordingEnabled, let visit = self.history.firstIndex(where: { $0.address == view.address }) {
                    self.history[visit].title = title
                    self.persist(self.history, key: "history")
                }
            }
            view.onNewTab = { [weak self] url, background in
                self?.newTab(address: url.absoluteString, after: id, select: !background)
            }
            view.onBookmark = { [weak self, weak view] in
                guard let self, let view else { return }
                self.editCurrentBookmark(title: view.title, address: view.address, tabID: id)
            }
            view.onAskAI = { [weak self] selection in self?.askAI(selection, tabID: id) }
            view.isBookmarked = { [weak self, weak view] in
                guard let self, let view else { return false }
                return self.bookmark(for: view.address) != nil
            }
            view.passwordBridge.requested = { [weak self, weak view] origin, rect, token in
                guard let self, let view, self.isPageVisible(id), !view.isAgentBackground(), !self.adding,
                      self.pendingPassword == nil else { return }
                do {
                    try self.passwords.load()
                    view.passwordBridge.show(self.passwords.entries.filter { $0.origin == origin },
                        at: rect, token: token, in: view.webView,
                        manage: { [weak self] in
                            guard let self else { return }
                            self.openSettings(.passwords, groupID: self.detachedGroupID(for: id))
                        },
                        failed: { [weak self] error in self?.notice = error })
                } catch {
                    // Automatic field focus must not interrupt typing; management shows any vault error.
                    view.passwordBridge.dismiss()
                }
            }
            view.passwordBridge.detected = { [weak self] candidate in
                guard let self, self.settings.savePasswords, !self.adding,
                      self.pendingPassword == nil, self.isPageVisible(id) else { return }
                do {
                    try self.passwords.load()
                    if self.passwords.entries.contains(where: {
                        $0.origin == candidate.origin && $0.username == candidate.username && $0.password == candidate.password
                    }) { return }
                    self.pendingPasswordGroupID = self.detachedGroupID(for: id)
                    self.pendingPassword = candidate
                } catch {
                    // Keep inaccessible records intact and skip the automatic save suggestion.
                }
            }
            view.favicon.changed = { [weak self, weak view] image in
                guard let self, let view, self.browsers[id] === view else { return }
                if let image {
                    FaviconCache.save(image, for: view.address, defaults: self.defaults)
                    self.icons[id] = image
                } else {
                    self.icons[id] = FaviconCache.image(for: view.address, defaults: self.defaults)
                }
            }
            browsers[id] = view
        }
        if let browser = browsers[id], SettingsRoute(browser.webView.url) != nil { browser.settingsPage.start() }
    }

    func openLocalHTMLFiles(_ rawURLs: [URL], in scope: WindowScope? = nil) {
        let files = rawURLs.compactMap { URLInput.localHTMLFile($0.absoluteString) }
        guard !files.isEmpty else { return }
        var anchor = scope?.selected ?? selected
        for file in files {
            let title = file.deletingPathExtension().lastPathComponent
            if let groupID = scope?.groupID {
                anchor = newTabDetached(inGroup: groupID, after: anchor, address: file.absoluteString, title: title)
            } else {
                newTab(address: file.absoluteString, title: title, after: anchor)
                anchor = selected
            }
        }
    }

    func newTab(address: String = "", title: String = "新标签页", after: UUID? = nil, select: Bool = true,
                customTitle: String? = nil) {
        let url = URL(string: address)
        let pageTitle = HomeHistoryPage.matches(url) ? HomeHistoryPage.title :
            URLInput.localHTMLTitle(address) ?? URL(string: address)?.host ?? title
        if let after, let groupID = tabs.first(where: { $0.id == after })?.groupID, isDetached(groupID: groupID) {
            _ = newTabDetached(inGroup: groupID, after: after, address: address,
                               title: title == "新标签页" ? pageTitle : title, select: select, customTitle: customTitle)
            return
        }
        var tab = Tab(title: title == "新标签页" ? pageTitle : title,
                      address: address, customTitle: customTitle)
        tab.workspaceID = activeWorkspaceID ?? workspaces.first?.id
        deferInternalPageLoad(tab, select: select)
        let selectedTab = tabs.first { $0.id == selected }
        let source = after ?? ((settings.newTabPlacement == .afterCurrent || selectedTab?.groupID != nil)
            ? selectedTab?.id : nil)
        if let source, let index = tabs.firstIndex(where: { $0.id == source }) {
            tab.groupID = tabs[index].groupID
            tabs.insert(tab, at: tabs[index].pinned ? tabs.filter(\.pinned).count : index + 1)
        } else { tabs.append(tab) }
        recordTabOpener(for: tab, after: after, current: selected, select: select)
        activate(tab.id, select: select)
        if select && address.isEmpty { pendingAddressFocus = tab.id }
        persistTabs()
    }

    private func deferInternalPageLoad(_ tab: Tab, select: Bool) {
        let url = URL(string: tab.address)
        if select, windowedTabLists[tab.groupID.flatMap { isDetached(groupID: $0) ? $0 : nil }]?() == true,
           DownloadsPage.matches(url) || HistoryPage.matches(url) || SettingsRoute(url) != nil {
            pendingInternalPageLoads.insert(tab.id)
        }
    }

    func tabInsertionDidFinish(_ id: UUID) {
        guard pendingInternalPageLoads.remove(id) != nil, isPageVisible(id) else { return }
        // Publish the arrival of the content controller without changing the selected tab.
        objectWillChange.send()
        activate(id, select: false)
    }

    func openAgentPage(_ url: URL, turn: UUID) -> UUID {
        let groupID = TabGroup.agentID
        if tabGroups.contains(where: { $0.id == groupID && $0.hidden }) {
            openTabGroup(groupID, select: false)
        }
        if !tabGroups.contains(where: { $0.id == groupID }) {
            tabGroups.append(TabGroup(id: groupID, name: "Agent 打开的页面", color: .blue, collapsed: true))
        }
        var tab = Tab(title: url.host ?? "", address: url.absoluteString)
        tab.groupID = groupID
        tab.workspaceID = activeWorkspaceID ?? workspaces.first?.id
        if let index = tabs.lastIndex(where: { workspaceID(of: $0) == activeWorkspaceID && $0.groupID == groupID }) {
            tabs.insert(tab, at: index + 1)
        } else { tabs.append(tab) }
        agentPageUses[tab.id] = AgentPageUse(turn: turn)
        activate(tab.id, select: false)
        persistTabs()
        return tab.id
    }

    func agentPage(_ id: UUID, turn: UUID, operation: UUID? = nil) -> Browser? {
        guard let use = agentPageUses[id], use.turn == turn, use.agentControlsPage,
              operation == nil || use.operation == operation else { return nil }
        return browsers[id]
    }

    func beginAgentPageOperation(_ operation: UUID, action: String, page id: UUID, turn: UUID) {
        guard agentPage(id, turn: turn) != nil, var use = agentPageUses[id] else { return }
        use.operation = operation; use.action = action
        agentPageUses[id] = use
    }

    func endAgentPageOperation(_ operation: UUID, page id: UUID) {
        guard var use = agentPageUses[id], use.operation == operation else { return }
        use.operation = nil; use.action = nil
        agentPageUses[id] = use
    }

    func toggleAgentPageControl(_ id: UUID) {
        guard var use = agentPageUses[id], use.turn != nil, let browser = browsers[id] else { return }
        if use.takenOver {
            guard browser.webView.url.map(AIBrowserAccess.isWebURL) == true else { return }
            if let responder = browser.webView.window?.firstResponder as? NSView,
               responder.isDescendant(of: browser.webView) {
                browser.webView.window?.makeFirstResponder(nil)
            }
            browser.passwordBridge.dismiss()
        }
        use.takenOver.toggle()
        use.operation = nil; use.action = nil
        agentPageUses[id] = use
    }

    func releaseAgentPages(turn: UUID) {
        let ids = agentPageUses.compactMap { $0.value.turn == turn ? $0.key : nil }
        for id in ids { releaseAgentPage(id) }
    }

    private func releaseAgentPage(_ id: UUID) {
        guard let use = agentPageUses[id], use.turn != nil else { return }
        agentPageUses[id] = AgentPageUse(turn: nil, takenOver: use.takenOver)
    }

    func renameTab(_ id: UUID, to title: String) {
        guard !protectedKeys.contains("tabs"), let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let name = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let customTitle = name.isEmpty ? nil : name
        guard tabs[index].customTitle != customTitle else { return }
        tabs[index].customTitle = customTitle
        persistTabs()
    }

    func openDownloads(groupID: UUID? = nil) {
        openWindowPage(DownloadsPage.url, title: "下载记录", groupID: groupID, matching: DownloadsPage.matches)
    }

    func openHistory(groupID: UUID? = nil) {
        openWindowPage(HistoryPage.url, title: "历史记录", groupID: groupID, matching: HistoryPage.matches)
    }

    func openSettings(_ route: SettingsRoute? = nil, groupID: UUID? = nil) {
        bookmarkEditor.close()
        openWindowPage((route ?? .general).url, title: "设置", groupID: groupID,
                       matching: { SettingsRoute($0) != nil }, navigateExisting: route != nil)
    }

    func openAgentSettings(_ provider: UUID, suggestDeepSeekKey: Bool, groupID: UUID? = nil) {
        bookmarkEditor.close()
        let tabID: UUID?
        if let groupID {
            tabID = newTabDetached(inGroup: groupID, address: SettingsRoute.ai.url.absoluteString, title: "设置")
        } else {
            newTab(address: SettingsRoute.ai.url.absoluteString, title: "设置")
            tabID = selected
        }
        guard let tabID else { return }
        pendingAgentSettings[tabID] = (provider, suggestDeepSeekKey)
        browsers[tabID]?.settingsPage.update()
    }

    private func openWindowPage(_ url: URL, title: String, groupID: UUID?,
                                matching: (URL?) -> Bool, navigateExisting: Bool = false) {
        let scope = WindowScope(store: self, groupID: groupID)
        if let tab = scope.tabs.first(where: { matching(URL(string: $0.address)) }) {
            if scope.selected != tab.id { scope.activate(tab.id) }
            if navigateExisting && tab.address != url.absoluteString { navigate(url.absoluteString, tabID: tab.id) }
        } else if let groupID {
            _ = newTabDetached(inGroup: groupID, address: url.absoluteString, title: title)
        } else {
            pendingAddressFocus = nil
            prepareNavigation?()
            newTab(address: url.absoluteString, title: title)
        }
    }

    @Published var chatHistoryVisible = true
    @Published var fullChatOwner = AIController.homeID {
        didSet {
            defaults.set(fullChatOwner.uuidString, forKey: "fullChatOwner")
            ai.restoreAgentSession(fullChatOwner)
        }
    }
    var chatOwner: UUID { chatOwner(for: selected) }
    func chatOwner(for id: UUID?) -> UUID {
        let page = tabs.first(where: { $0.id == id })
        if page?.isChat == true, !isDetached(groupID: page?.groupID) { return fullChatOwner }
        return page?.aiOwner ?? id ?? AIController.homeID
    }
    var isChatPage: Bool { tabs.first(where: { $0.id == selected })?.isChat == true }
    var currentPageURL: URL? { currentPageURL(for: selected) }
    func currentPageURL(for id: UUID?) -> URL? {
        guard let id, let page = tabs.first(where: { $0.id == id && !$0.isChat }),
              let url = URL(string: browsers[id].flatMap { $0.address.isEmpty ? nil : $0.address } ?? page.address),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
    private func referenceCurrentPage(tabID: UUID?) {
        let owner = chatOwner(for: tabID)
        guard let tabID, currentPageURL(for: tabID) != nil, ai.pendingEdits[owner] == nil else { return }
        if !(ai.draftReferences[owner] ?? []).contains(tabID) {
            ai.draftReferences[owner, default: []].append(tabID)
        }
    }
    func askAI(_ selection: WebSelection, tabID: UUID) {
        guard tabs.contains(where: { $0.id == tabID && !$0.isChat }),
              browsers[tabID]?.webView.url == selection.url,
              let url = AIController.pageURL(selection.url), !selection.text.isEmpty else { return }
        let quote = AIQuote(messageID: nil, text: selection.text,
                            page: AIPageReference(title: selection.title, url: url))
        guard quote.valid else { return }
        activate(tabID)
        if ai.sessions[chatOwner(for: tabID)]?.isArchived == true { newChat(tabID: tabID) }
        let owner = chatOwner(for: tabID)
        setAIVisible(true, tabID: tabID)
        if !(ai.draftReferences[owner] ?? []).contains(tabID) {
            ai.draftReferences[owner, default: []].append(tabID)
        }
        ai.draftQuotes[owner] = quote
        ai.composerFocusRequests[owner] = UUID()
    }
    func archiveChatConversations(_ ids: Set<UUID>) {
        let archivesCurrent = ai.sessions[chatOwner].map { ids.contains($0.id) && $0.isArchived != true } ?? false
        ai.archiveConversations(ids)
        if archivesCurrent { newChat() }
    }
    func newChat(group: AIHistoryGroup? = nil, tabID: UUID? = nil) {
        if let tabID, let index = tabs.firstIndex(where: { $0.id == tabID }), isDetached(groupID: tabs[index].groupID) {
            let owner = ai.newChatOwner(context: tabs[index].isChat ? AIController.homeID : tabID,
                                        previous: chatOwner(for: tabID), group: group)
            tabs[index].aiOwner = owner
            if aiVisible(for: tabID) { referenceCurrentPage(tabID: tabID) }
            ai.composerFocusRequests[owner] = UUID()
            persistTabs()
            return
        }
        let previous = chatOwner
        let context = isChatPage || browser == nil ? AIController.homeID : selected ?? AIController.homeID
        let owner = ai.newChatOwner(context: context, previous: previous, group: group)
        if let index = tabs.firstIndex(where: { $0.id == selected }) {
            if isChatPage { fullChatOwner = owner }
            else { tabs[index].aiOwner = owner }
            persistTabs()
        }
        if aiVisible { referenceCurrentPage(tabID: selected) }
        if !isChatPage && browser == nil { openChat(owner: owner) }
        ai.composerFocusRequests[owner] = UUID()
    }
    func openSidebarConversation(_ conversation: UUID, tabID: UUID? = nil) {
        let target = tabID ?? selected
        guard let index = tabs.firstIndex(where: { $0.id == target && !$0.isChat }) else { return }
        tabs[index].aiOwner = ai.resumeConversation(conversation, tab: chatOwner(for: target))
        persistTabs()
    }
    func openChat(owner: UUID? = nil, conversation: UUID? = nil, sourceTabID: UUID? = nil) {
        if let sourceTabID, isDetached(groupID: sourceTabID),
           let created = newTabDetached(inGroup: sourceTabID, address: ChatPage.url.absoluteString, title: "AI 聊天") {
            openChat(owner: owner, conversation: conversation, sourceTabID: created)
            return
        }
        if let sourceTabID, let source = tabs.first(where: { $0.id == sourceTabID }),
           let groupID = source.groupID, isDetached(groupID: groupID) {
            let target: UUID?
            if source.isChat { target = sourceTabID }
            else if source.isHome {
                navigate(ChatPage.url.absoluteString, tabID: sourceTabID)
                target = sourceTabID
            } else {
                target = newTabDetached(inGroup: groupID, after: sourceTabID,
                                        address: ChatPage.url.absoluteString, title: "AI 聊天")
            }
            if let target, let index = tabs.firstIndex(where: { $0.id == target }) {
                let previous = chatOwner(for: target)
                tabs[index].aiOwner = conversation.map { ai.resumeConversation($0, tab: previous) } ?? owner ?? previous
                ai.restoreAgentSession(chatOwner(for: target))
                persistTabs()
            }
            setAIVisible(false, tabID: sourceTabID)
            return
        }
        if let conversation { fullChatOwner = ai.resumeConversation(conversation, tab: UUID()) }
        else if let owner { fullChatOwner = owner }
        else if !isChatPage, aiVisible || ai.drafts[chatOwner]?.isEmpty == false || ai.sessions[chatOwner] != nil ||
                    ai.draftFiles[chatOwner]?.isEmpty == false || ai.draftQuotes[chatOwner] != nil {
            fullChatOwner = chatOwner
        }
        if !isChatPage {
            if selected == nil || tabs.first(where: { $0.id == selected })?.isHome == true {
                navigate(ChatPage.url.absoluteString)
            } else { newTab(address: ChatPage.url.absoluteString, title: "AI 聊天") }
        }
        aiVisible = false
    }
    func referenceBrowser(_ id: UUID) -> Browser? {
        guard tabs.contains(where: { $0.id == id && !$0.isHome && !$0.isChat }) else { return nil }
        if browsers[id] == nil { activate(id, select: false) }
        return browsers[id]
    }
    var loadedReferencePages: [Browser] { tabs.filter { !$0.isHome && !$0.isChat }.compactMap { browsers[$0.id] } }
    func close(_ id: UUID) {
        closeTabs([id], remember: true)
    }

    private func tabScope(of tab: Tab) -> UUID? {
        isDetached(groupID: tab.groupID) ? tab.groupID : workspaceID(of: tab)
    }

    private func clearTabOpeners(in scope: UUID?, temporaryOnly: Bool = false) {
        for tab in tabs where tabScope(of: tab) == scope && (!temporaryOnly || tabOpeners[tab.id]?.temporary == true) {
            tabOpeners.removeValue(forKey: tab.id)
        }
    }

    private func recordTabOpener(for tab: Tab, after: UUID?, current: UUID?, select: Bool) {
        let temporary = tab.address.isEmpty
        guard let source = temporary ? (select ? current : nil) : after,
              let opener = tabs.first(where: { $0.id == source }), tabScope(of: opener) == tabScope(of: tab) else { return }
        // Perch can insert after the current tab; preserve a run of new tabs even with old tabs below it.
        if select && !(temporary && tabOpeners[source]?.temporary == true) {
            clearTabOpeners(in: tabScope(of: tab))
        }
        tabOpeners[tab.id] = (source, temporary)
    }

    private func updateTabOpeners(from old: UUID?, to next: UUID?, userInitiated: Bool) {
        guard old != next, !tabOpeners.isEmpty else { return }
        let oldOpener = old.flatMap { tabOpeners[$0] }
        if let old, oldOpener?.temporary == true, let oldTab = tabs.first(where: { $0.id == old }) {
            let continuesNewTabs = !userInitiated && next.flatMap { tabOpeners[$0] }.map {
                $0.temporary && $0.id == old
            } == true
            if !continuesNewTabs { clearTabOpeners(in: tabScope(of: oldTab), temporaryOnly: true) }
        }
        guard userInitiated, let next, let tab = tabs.first(where: { $0.id == next }) else { return }
        let newOpener = tabOpeners[next]?.id
        if newOpener != oldOpener?.id, newOpener != old, oldOpener?.id != next {
            clearTabOpeners(in: tabScope(of: tab))
        }
    }

    private func tabAfterClosing(_ selected: UUID, in members: [Tab], removing ids: Set<UUID>) -> UUID? {
        guard let index = members.firstIndex(where: { $0.id == selected }) else { return nil }
        let candidates = Array(members.dropFirst(index + 1)) + Array(members.prefix(index).reversed())
        let remaining = candidates.filter { !ids.contains($0.id) }
        let collapsedGroups = Set(tabGroups.lazy.filter { $0.collapsed && !$0.independentInBar }.map(\.id))
        let expanded = remaining.filter { $0.groupID.map(collapsedGroups.contains) != true }
        if let child = expanded.first(where: { tabOpeners[$0.id]?.id == selected }) { return child.id }
        if let opener = tabOpeners[selected]?.id, members.contains(where: { $0.id == opener }) {
            if let sibling = expanded.first(where: { tabOpeners[$0.id]?.id == opener }) { return sibling.id }
            if expanded.contains(where: { $0.id == opener }) { return opener }
        }
        if let group = members[index].groupID,
           let sibling = remaining.first(where: { $0.groupID == group }) { return sibling.id }
        return expanded.first?.id ?? remaining.first?.id
    }

    private func closeTabs(_ ids: Set<UUID>, remember: Bool) {
        let removed = tabs.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        let closesMainSelection = selected.map(ids.contains) == true
        let mainSuccessor = selected.flatMap { closesMainSelection ? tabAfterClosing($0, in: activeWorkspaceTabs, removing: ids) : nil }
        let affectedGroups = Set(removed.compactMap(\.groupID))
        for index in tabGroups.indices where affectedGroups.contains(tabGroups[index].id) &&
            tabGroups[index].independentInBar && !tabGroups[index].hidden {
            let groupID = tabGroups[index].id
            guard let current = activeTab(forTabGroup: groupID)?.id, ids.contains(current) else { continue }
            tabGroups[index].selectedTabID = tabAfterClosing(current, in: tabs.filter { $0.groupID == groupID }, removing: ids)
        }
        // Keep surviving children related to the nearest surviving opener when their parent closes.
        let previousOpeners = tabOpeners
        for (id, relation) in previousOpeners where !ids.contains(id) && ids.contains(relation.id) {
            var opener: UUID? = relation.id
            while let candidate = opener, ids.contains(candidate) { opener = previousOpeners[candidate]?.id }
            tabOpeners[id] = opener.flatMap { $0 == id ? nil : ($0, relation.temporary) }
        }
        for id in ids { tabOpeners.removeValue(forKey: id) }
        tabs.removeAll { ids.contains($0.id) }
        let remaining = Set(tabs.map(\.id))
        activationHistory.removeAll { !remaining.contains($0) }
        normalizeTabGroups()
        for var closed in removed {
            if remember {
                homeAddressDrafts[closed.id] = nil
                if !closed.isChat { closed.aiOwner = closed.aiOwner ?? closed.id }
                recentlyClosed.append(closed)
            }
            if let browser = browsers.removeValue(forKey: closed.id) {
                browser.pageContainer = nil; browser.agentCaptureHost = nil
                browser.passwordBridge.dismiss(); browser.favicon.reset(); browser.webView.stopLoading()
                browser.webView.removeFromSuperview()
            }
            icons.removeValue(forKey: closed.id)
        }
        recentlyClosed = Array(recentlyClosed.suffix(20))
        for groupID in affectedGroups where isDetached(groupID: groupID) {
            guard let index = tabGroups.firstIndex(where: { $0.id == groupID }) else { continue }
            let members = tabs.filter { $0.groupID == groupID }
            if let next = members.first(where: { $0.id == tabGroups[index].selectedTabID }) ?? members.first {
                tabGroups[index].selectedTabID = next.id
                ensureTabLoaded(next.id)
            } else {
                tabGroups[index].selectedTabID = nil
            }
        }
        if closesMainSelection {
            if let mainSuccessor { activate(mainSuccessor) }
            else { selected = nil }
        }
        persistTabs()
    }

    func canReopen(groupID: UUID?) -> Bool {
        recentlyClosed.contains { groupID == nil ? !isDetached(groupID: $0.groupID) : $0.groupID == groupID }
    }

    func reopen(groupID: UUID? = nil) {
        guard let index = recentlyClosed.lastIndex(where: {
            groupID == nil ? !isDetached(groupID: $0.groupID) : $0.groupID == groupID
        }) else { return }
        var tab = recentlyClosed.remove(at: index)
        tab.id = UUID()
        if let groupID, isDetached(groupID: groupID) {
            if let last = tabs.lastIndex(where: { $0.groupID == groupID }) { tabs.insert(tab, at: last + 1) }
            else { tabs.append(tab) }
            selectDetachedTab(groupID: groupID, tabID: tab.id)
            return
        }
        if let origin = tab.workspaceID, workspaces.contains(where: { $0.id == origin }) {
            tab.workspaceID = origin
        } else {
            tab.workspaceID = activeWorkspaceID ?? workspaces.first?.id
        }
        if let workspaceID = tab.workspaceID, workspaceID != activeWorkspaceID {
            selectWorkspace(workspaceID)
        }
        if let groupID = tab.groupID,
           let last = tabs.lastIndex(where: { workspaceID(of: $0) == tab.workspaceID && $0.groupID == groupID }) {
            tabs.insert(tab, at: last + 1)
        } else { tab.groupID = nil; tabs.append(tab) }
        sortPinned(); activate(tab.id)
    }

    func pin(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if let groupID = tabs[index].groupID, isDetached(groupID: groupID) {
            // Pinned tabs always belong to the main window; detaching one returns it to the main list.
            tabs[index].groupID = nil
            tabs[index].workspaceID = activeWorkspaceID ?? workspaces.first?.id
            tabs[index].pinned = true
            sortPinned(); normalizeTabGroups(); persistTabs()
            return
        }
        tabs[index].pinned.toggle()
        tabs[index].groupID = nil
        sortPinned(); normalizeTabGroups(); persistTabs()
    }

    private func sortPinned() { tabs = tabs.filter(\.pinned) + tabs.filter { !$0.pinned } }

    private func mergeActiveWorkspaceTabs(_ visible: [Tab]) -> [Tab] {
        guard let activeWorkspaceID else { return visible }
        var iterator = visible.makeIterator()
        var result: [Tab] = []
        result.reserveCapacity(max(tabs.count, visible.count))
        for tab in tabs {
            if workspaceID(of: tab) == activeWorkspaceID && !isDetached(groupID: tab.groupID) {
                if let next = iterator.next() { result.append(next) }
            } else {
                result.append(tab)
            }
        }
        while let next = iterator.next() { result.append(next) }
        return result
    }

    func move(_ id: UUID, before target: UUID, after: Bool = false) {
        let visible = activeWorkspaceTabs
        guard id != target, let source = visible.firstIndex(where: { $0.id == id }),
              let destination = visible.firstIndex(where: { $0.id == target }),
              visible[source].pinned == visible[destination].pinned else { return }
        moveTab(id, to: destination + (after ? 1 : 0), groupID: visible[destination].groupID)
    }

    func canMove(_ id: UUID, to insertion: Int) -> Bool {
        let visible = activeWorkspaceTabs
        guard let source = visible.firstIndex(where: { $0.id == id }), (0...visible.count).contains(insertion) else { return false }
        let fixed = visible.filter(\.pinned).count
        return visible[source].pinned ? insertion <= fixed : insertion >= fixed
    }

    func move(_ id: UUID, to insertion: Int) {
        moveTab(id, to: insertion, groupID: nil)
    }

    // One ordered tab collection owns group membership. Headers are a projection, never browser tabs.
    func normalizeTabGroups() {
        var seen = Set<UUID>()
        tabGroups = tabGroups.filter { seen.insert($0.id).inserted }
        let valid = Set(openTabGroups.map(\.id))
        var ordered = tabs
        for index in ordered.indices {
            if ordered[index].pinned || ordered[index].groupID.map({ !valid.contains($0) }) == true {
                ordered[index].groupID = nil
            }
        }
        var emitted = Set<UUID>(), result: [Tab] = []
        for tab in ordered {
            if let id = tab.groupID {
                if emitted.insert(id).inserted { result += ordered.filter { $0.groupID == id } }
            } else { result.append(tab) }
        }
        tabs = result.filter(\.pinned) + result.filter { !$0.pinned }
        tabGroups.removeAll { !$0.hidden && !emitted.contains($0.id) }
        let visibleMembers = Dictionary(grouping: tabs.filter { $0.groupID != nil }, by: { $0.groupID! })
        for index in tabGroups.indices {
            let id = tabGroups[index].id
            if tabGroups[index].independentInBar && !tabGroups[index].hidden {
                if let members = visibleMembers[id], !members.isEmpty {
                    if tabGroups[index].selectedTabID == nil ||
                        !members.contains(where: { $0.id == tabGroups[index].selectedTabID }) {
                        tabGroups[index].selectedTabID = members.first?.id
                    }
                } else {
                    tabGroups[index].selectedTabID = nil
                }
                continue
            }
            if let members = visibleMembers[id], !members.isEmpty {
                let selectedMember = selected.flatMap { selectedID in members.first { $0.id == selectedID }?.id }
                let preferred = tabGroups[index].selectedTabID.flatMap { selectedID in members.first { $0.id == selectedID }?.id }
                let recent = activationHistory.reversed().first { candidate in members.contains { $0.id == candidate } }
                tabGroups[index].selectedTabID = selectedMember ?? preferred ?? recent ?? members.first?.id
            } else if let hiddenTabs = tabGroups[index].hiddenTabs, !hiddenTabs.isEmpty {
                if let preferred = tabGroups[index].selectedTabID, hiddenTabs.contains(where: { $0.id == preferred }) { continue }
                tabGroups[index].selectedTabID = hiddenTabs.first?.id
            }
        }
        let validGroups = Set(tabGroups.map(\.id))
        mruTabGroupIDs = mruTabGroupIDs.filter { validGroups.contains($0) }
        // A detached tab keeps its own window selection; never let main selection own it.
        if let selected, isDetached(groupID: tabs.first(where: { $0.id == selected })?.groupID) {
            self.selected = activeWorkspaceTabs.first?.id
        }
    }

    @discardableResult func createTabGroup(_ id: UUID) -> UUID? {
        let visible = activeWorkspaceTabs
        guard let index = visible.firstIndex(where: { $0.id == id }), !visible[index].pinned else { return nil }
        var group = TabGroup()
        group.selectedTabID = id
        // Detach at the boundary of the old group before creating a new one.
        moveTab(id, to: index, groupID: nil)
        guard let newIndex = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        if let raw = defaults.object(forKey: "nextTabGroupColor") as? String,
           let color = TabGroupColor(rawValue: raw) {
            group.color = color
        }
        tabGroups.append(group)
        tabs[newIndex].groupID = group.id
        normalizeTabGroups(); persistTabs()
        let nextColor = TabGroupColor.allCases.drop(while: { $0 != group.color }).dropFirst().first ?? .blue
        defaults.set(nextColor.rawValue, forKey: "nextTabGroupColor")
        return group.id
    }

    func editTabGroup(_ id: UUID, name: String? = nil, color: TabGroupColor? = nil) {
        guard let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        if let name { tabGroups[index].name = name }
        if let color { tabGroups[index].color = color }
        persistTabs()
    }

    func toggleTabGroup(_ id: UUID) {
        guard let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
        tabGroups[index].collapsed.toggle()
        persist(tabGroups, key: "tabGroups")
    }

    func ungroup(_ id: UUID) {
        if tabGroups.first(where: { $0.id == id })?.hidden == true { openTabGroup(id) }
        for index in tabs.indices where tabs[index].groupID == id { tabs[index].groupID = nil }
        tabGroups.removeAll { $0.id == id }
        mruTabGroupIDs.removeAll { $0 == id }
        for index in recentlyClosed.indices where recentlyClosed[index].groupID == id { recentlyClosed[index].groupID = nil }
        normalizeTabGroups(); persistTabs()
    }

    func hideTabGroup(_ id: UUID) {
        guard let index = tabGroups.firstIndex(where: { $0.id == id }), !tabGroups[index].hidden else { return }
        let members = tabs(inGroup: id).map { tab in
            var saved = tab
            if let browser = browsers[tab.id], !browser.address.isEmpty {
                saved.address = browser.address
                if !browser.title.isEmpty { saved.title = browser.title }
            }
            return saved
        }
        guard !members.isEmpty else { return }
        tabGroups[index].hiddenTabs = members
        mruTabGroupIDs.removeAll { $0 == id }
        // Preserve the snapshot before close normalizes the open collection.
        closeTabs(Set(members.map(\.id)), remember: false)
    }

    func openTabGroup(_ id: UUID, tabID: UUID? = nil, select: Bool = true) {
        guard let group = tabGroups.first(where: { $0.id == id }) else { return }
        if group.independentInBar && !group.hidden {
            if let tabID, tabs.contains(where: { $0.id == tabID && $0.groupID == id }) { selectDetachedTab(groupID: id, tabID: tabID) }
            return
        }
        if let saved = group.hiddenTabs {
            guard let index = tabGroups.firstIndex(where: { $0.id == id }) else { return }
            var restored = saved
            var selection = tabID ?? group.selectedTabID
            let openIDs = Set(tabs.map(\.id))
            for offset in restored.indices {
                if openIDs.contains(restored[offset].id) {
                    let original = restored[offset].id
                    restored[offset].id = UUID()
                    if selection == original { selection = restored[offset].id }
                }
                restored[offset].pinned = false; restored[offset].groupID = id
                restored[offset].workspaceID = activeWorkspaceID ?? workspaces.first?.id
            }
            tabs.append(contentsOf: restored)
            tabGroups[index].hiddenTabs = nil
            tabGroups[index].collapsed = !select
            let activeMember = restored.first(where: { $0.id == selection }) ?? restored.first
            tabGroups[index].selectedTabID = activeMember?.id ?? restored.first?.id
            normalizeTabGroups()
            if select, let member = activeMember { activate(member.id) }
        } else {
            if let index = tabGroups.firstIndex(where: { $0.id == id }) { tabGroups[index].collapsed = false }
            if let member = tabs.first(where: { $0.groupID == id && $0.id == tabID }) ??
                tabs.first(where: { $0.id == group.selectedTabID && $0.groupID == id }) ??
                tabs.first(where: { $0.groupID == id }) {
                if let index = tabGroups.firstIndex(where: { $0.id == id }) { tabGroups[index].selectedTabID = member.id }
                activate(member.id)
            }
        }
        persistTabs()
    }

    func deleteTabGroup(_ id: UUID) {
        hideTabGroup(id)
        let members = tabs(inGroup: id)
        for tab in members { homeAddressDrafts[tab.id] = nil }
        tabGroups.removeAll { $0.id == id }
        mruTabGroupIDs.removeAll { $0 == id }
        for index in recentlyClosed.indices where recentlyClosed[index].groupID == id { recentlyClosed[index].groupID = nil }
        let retained = tabs + tabGroups.flatMap { $0.hiddenTabs ?? [] }
        ai.retainTabs(Set(retained.map(\.id) + retained.compactMap(\.aiOwner) + [AIController.homeID, fullChatOwner]))
        persistTabs()
    }

    func newTab(inGroup id: UUID) {
        if isDetached(groupID: id) { _ = newTabDetached(inGroup: id); return }
        let members = tabs.filter { $0.groupID == id }
        guard let last = members.last else { return }
        if let workspaceID = workspaceID(of: last), workspaceID != activeWorkspaceID {
            switchActiveWorkspace(to: workspaceID)
        }
        if let index = tabGroups.firstIndex(where: { $0.id == id }) { tabGroups[index].collapsed = false }
        newTab(after: last.id)
    }

    @discardableResult
    func createWorkspace(name: String? = nil, moving tabID: UUID? = nil) -> UUID {
        let usedNames = Set(workspaces.map(\.name))
        var candidate = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate?.isEmpty != false {
            var number = workspaces.count + 1
            candidate = "分组 \(number)"
            while usedNames.contains(candidate ?? "") {
                number += 1
                candidate = "分组 \(number)"
            }
        }
        let workspace = Workspace(name: String((candidate ?? "分组 1").prefix(40)),
                                  color: TabGroupColor.allCases[workspaces.count % TabGroupColor.allCases.count])
        workspaces.append(workspace)
        if let tabID {
            moveTab(tabID, to: workspace.id)
        } else {
            selectWorkspace(workspace.id)
            persistTabs()
        }
        return workspace.id
    }

    @discardableResult
    func moveCurrentTabToNewWorkspace() -> UUID? {
        guard let tabID = selected ?? activeWorkspaceTabs.first?.id else {
            _ = createWorkspace()
            return nil
        }
        return createWorkspace(moving: tabID)
    }

    func renameWorkspace(_ id: UUID, name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !trimmed.isEmpty, let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        guard workspaces[index].name != trimmed else { return }
        workspaces[index].name = trimmed
        persistTabs()
    }

    func setWorkspaceIndependent(_ id: UUID, _ independent: Bool) {
        guard let index = workspaces.firstIndex(where: { $0.id == id }),
              workspaces[index].independentInBar != independent else { return }
        workspaces[index].independentInBar = independent
        persistTabs()
    }

    func closeWorkspace(_ id: UUID) {
        guard workspaces.count > 1 else {
            notice = "至少保留一个分组。"
            return
        }
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = activeWorkspaceID == id
        workspaces[index].independentInBar = false
        if wasActive {
            let nextID = mruWorkspaceIDs.first { candidate in
                candidate != id && workspaces.contains { $0.id == candidate }
            } ?? workspaces.first { $0.id != id }?.id
            if let nextID {
                selectWorkspace(nextID)
            } else {
                persistTabs()
            }
        } else {
            persistTabs()
        }
    }

    func moveTab(_ tabID: UUID, to targetID: UUID, switchTo: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }),
              let targetIndex = workspaces.firstIndex(where: { $0.id == targetID }),
              let oldWorkspace = workspaceID(of: tabs[index]), oldWorkspace != targetID else { return }
        tabOpeners = tabOpeners.filter { $0.key != tabID && $0.value.id != tabID }
        let oldMembers = tabs.filter { $0.id != tabID && workspaceID(of: $0) == oldWorkspace }
        let oldIndex = tabs.filter { workspaceID(of: $0) == oldWorkspace }.firstIndex(where: { $0.id == tabID }) ?? 0
        let neighbor = activationHistory.reversed().compactMap { id in oldMembers.first { $0.id == id } }.first
            ?? (oldMembers.isEmpty ? nil : oldMembers[min(oldIndex, oldMembers.count - 1)])
        let wasSelected = selected == tabID
        if let oldIndex = workspaces.firstIndex(where: { $0.id == oldWorkspace }),
           workspaces[oldIndex].selectedTabID == tabID || (oldWorkspace == activeWorkspaceID && wasSelected) {
            workspaces[oldIndex].selectedTabID = neighbor?.id
        }
        tabs[index].workspaceID = targetID
        tabs[index].groupID = nil
        normalizeTabGroups()
        if switchTo {
            activeWorkspaceID = targetID
            workspaces[targetIndex].selectedTabID = tabID
            touchWorkspaceMRU(targetID)
            activate(tabID)
            if wasSelected {
                selectionChanged?(tabID, tabID)
                persistTabs()
            }
        } else {
            if wasSelected {
                if let neighbor { activate(neighbor.id) } else { selected = nil }
            } else if workspaces[targetIndex].selectedTabID == nil {
                workspaces[targetIndex].selectedTabID = tabID
            }
            persistTabs()
        }
    }

    func deleteWorkspace(_ id: UUID) {
        guard workspaces.count > 1 else {
            notice = "至少保留一个分组。"
            return
        }
        guard workspaces.contains(where: { $0.id == id }) else { return }
        let wasActive = activeWorkspaceID == id
        let nextID = mruWorkspaceIDs.first { candidate in
            candidate != id && workspaces.contains { $0.id == candidate }
        } ?? workspaces.first(where: { $0.id != id })?.id
        let ids = Set(tabs(in: id).map(\.id))
        if !ids.isEmpty { closeTabs(ids, remember: true) }
        if let index = workspaces.firstIndex(where: { $0.id == id }) { workspaces.remove(at: index) }
        mruWorkspaceIDs.removeAll { $0 == id }
        if wasActive {
            if let nextID {
                selectWorkspace(nextID)
            } else {
                selected = nil
                persistTabs()
            }
        } else {
            persistTabs()
        }
    }

    // Insertion is in the active workspace projection. Ungrouped drops snap to a group boundary.
    func previewMovingTab(_ id: UUID, to insertion: Int, groupID: UUID?) -> [Tab]? {
        let visible = activeWorkspaceTabs
        guard canMove(id, to: insertion), let source = visible.firstIndex(where: { $0.id == id }),
              groupID == nil || (!visible[source].pinned && openTabGroups.contains { $0.id == groupID }) else { return nil }
        var result = visible
        var tab = result.remove(at: source)
        tab.groupID = groupID
        var destination = insertion - (source < insertion ? 1 : 0)
        if let groupID {
            let members = result.indices.filter { result[$0].groupID == groupID }
            if let first = members.first, let last = members.last { destination = min(max(destination, first), last + 1) }
        } else if destination > 0, destination < result.count,
                  let split = result[destination].groupID, result[destination - 1].groupID == split {
            destination = result.firstIndex { $0.groupID == split }!
        }
        result.insert(tab, at: destination)
        return result
    }

    func moveTab(_ id: UUID, to insertion: Int, groupID: UUID?) {
        guard let result = previewMovingTab(id, to: insertion, groupID: groupID) else { return }
        tabs = mergeActiveWorkspaceTabs(result); normalizeTabGroups(); persistTabs()
    }

    func previewMovingGroup(_ id: UUID, to insertion: Int) -> [Tab]? {
        guard id != TabGroup.agentID else { return nil }
        let visible = activeWorkspaceTabs
        let members = visible.filter { $0.groupID == id }
        guard !members.isEmpty, (visible.filter(\.pinned).count...visible.count).contains(insertion) else { return nil }
        var result = visible.filter { $0.groupID != id }
        var destination = insertion - visible.prefix(insertion).filter { $0.groupID == id }.count
        if destination > 0, destination < result.count,
           let split = result[destination].groupID, result[destination - 1].groupID == split {
            destination = result.firstIndex { $0.groupID == split }!
        }
        result.insert(contentsOf: members, at: destination)
        return result
    }

    func moveTabGroup(_ id: UUID, to insertion: Int) {
        guard let result = previewMovingGroup(id, to: insertion) else { return }
        tabs = mergeActiveWorkspaceTabs(result); persistTabs()
    }

    func closeOthers(_ id: UUID, below: Bool = false) {
        let visible: [Tab]
        if let groupID = tabs.first(where: { $0.id == id })?.groupID, isDetached(groupID: groupID) {
            visible = tabs.filter { $0.groupID == groupID }
        } else { visible = activeWorkspaceTabs }
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return }
        let ids = visible.enumerated().filter { $0.element.id != id && !$0.element.pinned && (!below || $0.offset > index) }.map { $0.element.id }
        closeTabs(Set(ids), remember: true)
    }

    func reload(_ id: UUID) {
        if let groupID = tabs.first(where: { $0.id == id })?.groupID, isDetached(groupID: groupID) {
            selectDetachedTab(groupID: groupID, tabID: id)
            ensureTabLoaded(id)
            browsers[id]?.reload()
            return
        }
        activate(id); browser?.reload()
    }

    private func restore<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        do { return try JSONDecoder().decode(type, from: data) }
        catch { protectedKeys.insert(key); notice = "\(key) 数据无法读取，已保留原数据。"; return nil }
    }

    private func persist<T: Encodable>(_ value: T, key: String) {
        guard !protectedKeys.contains(key) else { return }
        do { defaults.set(try JSONEncoder().encode(value), forKey: key) }
        catch { notice = "保存失败：\(error.localizedDescription)" }
    }

    private func persistTabs() {
        persist(tabs, key: "tabs")
        persist(tabGroups, key: "tabGroups")
        persist(workspaces, key: "workspaces")
        defaults.set(activeWorkspaceID?.uuidString, forKey: "activeWorkspaceID")
        persist(mruWorkspaceIDs, key: "workspaceMRU")
        persist(mruTabGroupIDs, key: "tabGroupMRU")
        defaults.set(selected?.uuidString, forKey: "selectedTab")
        defaults.set(fullChatOwner.uuidString, forKey: "fullChatOwner")
    }

    private static let historyLimit = 10_000
    private static func normalizedHistory(_ visits: [Visit]) -> [Visit] {
        var keys = Set<Visit.Key>()
        return Array(visits.filter { URLInput.parse($0.address, search: false) != nil }
            .sorted { $0.date > $1.date }.filter {
                keys.insert($0.key).inserted
            }.prefix(historyLimit))
    }

    func mergeHistory(_ visits: [Visit]) {
        history = Self.normalizedHistory(history + visits)
        persist(history, key: "history")
    }

    private func firstVisitIndex(where predicate: (Visit) -> Bool) -> Int {
        var low = 0, high = history.count
        while low < high {
            let middle = low + (high - low) / 2
            if predicate(history[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    func recordVisit(title: String, address: String, at date: Date = Date()) {
        guard settings.historyRecordingEnabled, URLInput.parse(address, search: false) != nil else { return }
        let visit = Visit(title: title, address: address, date: date)
        let start = firstVisitIndex { $0.second <= visit.second }
        let duplicate = history[start...].prefix(while: { $0.second == visit.second })
            .firstIndex(where: { $0.address == address })
        if let duplicate, history[duplicate].date >= date { return }
        let index = firstVisitIndex { $0.date < date }
        guard index < Self.historyLimit else { return }
        var updated = history
        if let duplicate { updated.remove(at: duplicate) }
        updated.insert(visit, at: index)
        if updated.count > Self.historyLimit { updated.removeLast() }
        history = updated
        persist(history, key: "history")
    }

    func deleteHistory(_ id: UUID? = nil) {
        if let id { history.removeAll { $0.id == id } } else { history.removeAll() }
        persist(history, key: "history")
    }

    func deleteHistory(ids: Set<UUID>) {
        history.removeAll { ids.contains($0.id) }
        persist(history, key: "history")
    }

    func saveSettings(_ value: BrowserSettings) throws {
        guard !protectedKeys.contains("settings") else {
            throw PerchError("设置数据无法读取，已保留原数据。请先备份并修复设置。")
        }
        try value.validate()
        try applyHotkeys?(value)
        applySettings(value)
    }

    private func applySettings(_ value: BrowserSettings) {
        let changed = settings.userAgent != value.userAgent
        let dockChanged = settings.showInDock != value.showInDock
        settings = value
        PerchTheme.shared.selection = value.theme
        PerchTheme.shared.chatFontSize = value.chatFontSize
        linkPreview.settingsChanged()
        persist(value, key: "settings")
        if dockChanged { applyDockVisibility?(value.showInDock) }
        if changed {
            for browser in browsers.values {
                browser.webView.customUserAgent = value.userAgent
                if SettingsRoute(browser.webView.url) == nil { browser.webView.reload() }
            }
        }
    }

    private func checkBackupAccess(_ scope: Set<BackupScope>) throws {
        let keys = Set(scope.contains(.settings) ? ["settings"] : [])
            .union(scope.contains(.bookmarks) ? ["sites", "homeShortcutOrder", "bookmarkFolders", "importedBookmarks", "tabs", "tabGroups"] : [])
        guard protectedKeys.isDisjoint(with: keys), !scope.contains(.ai) || ai.canRestoreSettings else {
            throw PerchError("当前设置或书签数据损坏，已保留原数据。请先备份并修复原始数据。")
        }
    }

    func settingsBackup(launchAtLogin: Bool, scope: Set<BackupScope> = Set(BackupScope.allCases),
                        includeKeys: Bool = false) throws -> SettingsBackup {
        try checkBackupAccess(scope)
        var providers = ai.providers
        for index in providers.indices { providers[index].legacyAccount = nil }
        let backup = SettingsBackup(settings: settings, launchAtLogin: launchAtLogin,
            layout: LayoutPreference.capture(defaults), providers: providers,
            selectedProvider: ai.configuration.id, searchSettings: ai.searchSettings,
            sites: sites, folders: bookmarkFolders, imported: importedBookmarks,
            tabGroups: tabGroups.map { group in
                var saved = group; saved.hiddenTabs = tabs(inGroup: group.id)
                return saved
            }, homeShortcutOrder: orderedHomeIDs, scope: scope,
            credentials: includeKeys && scope.contains(.ai) ? try ai.backupCredentials() : nil)
        try backup.validate()
        return backup
    }

    func restoreSettingsBackup(_ backup: SettingsBackup,
                               setLaunchAtLogin: (Bool) throws -> Void = LaunchAtLogin.set) throws {
        try checkBackupAccess(backup.scope)
        try backup.validate()
        // Imported UUIDs must never resolve to credentials already trusted on this Mac.
        let backup = backup.withFreshCredentialIDs()
        let encoder = JSONEncoder()
        var encoded: [String: Data] = [:]
        if backup.scope.contains(.settings) { encoded["settings"] = try encoder.encode(backup.settings) }
        if backup.scope.contains(.bookmarks) {
            encoded["sites"] = try encoder.encode(backup.sites)
            encoded["homeShortcutOrder"] = try encoder.encode(backup.homeShortcutOrder ?? [])
            encoded["bookmarkFolders"] = try encoder.encode(backup.folders)
            encoded["importedBookmarks"] = try encoder.encode(backup.imported)
            if let groups = backup.tabGroups {
                encoded["tabGroups"] = try encoder.encode(groups)
                encoded["tabs"] = try encoder.encode(tabs.map { tab in
                    var page = tab; page.groupID = nil; return page
                })
            }
        }
        if backup.scope.contains(.ai) {
            encoded["aiProviders"] = try encoder.encode(backup.providers)
            encoded["aiSearchProviders"] = try encoder.encode(backup.searchSettings)
        }
        try ai.withImportedCredentials(backup) {
            guard backup.scope.contains(.settings) else { return }
            try applyHotkeys?(backup.settings)
            do { try setLaunchAtLogin(backup.launchAtLogin) }
            catch {
                let loginError = error
                do { try applyHotkeys?(settings) }
                catch { throw PerchError("登录项导入失败，旧快捷键无法恢复，请重新设置。\(loginError.localizedDescription)") }
                throw loginError
            }
        }
        // All fallible validation/encoding/system operations finish before changing stored data.
        for (key, data) in encoded { defaults.set(data, forKey: key) }
        if backup.scope.contains(.ai) {
            defaults.removeObject(forKey: "aiSearchProvider")
            defaults.set(backup.selectedProvider.uuidString, forKey: "aiSelectedProvider")
            defaults.removeObject(forKey: "aiConfiguration")
            ai.restoreSettings(backup)
        }
        if backup.scope.contains(.bookmarks) {
            sites = backup.sites; bookmarkFolders = backup.folders; importedBookmarks = backup.imported
            homeShortcutOrder = backup.homeShortcutOrder ?? []
            if let groups = backup.tabGroups {
                tabGroups = groups
                for index in tabs.indices { tabs[index].groupID = nil }
            }
        }
        if backup.scope.contains(.settings) {
            LayoutPreference.restore(backup.layout, to: defaults)
            applySettings(backup.settings)
            restoreWindowPlacement?()
        }
    }

    func goHome(tabID: UUID? = nil) {
        let target = tabID ?? selected
        guard target.flatMap({ browsers[$0]?.address }) != HomeHistoryPage.homeURL.absoluteString else { return }
        navigate(HomeHistoryPage.homeURL.absoluteString, tabID: tabID)
    }

    func navigate(_ text: String, tabID: UUID? = nil) {
        guard let url = URLInput.localHTMLFile(text) ?? URLInput.parseNavigation(text, searchTemplate: settings.searchURL) else {
            notice = "请输入有效的 http / https 网址、本地 HTML 文件路径，或输入关键词搜索。"
            return
        }
        if tabID == nil || tabID == selected || tabID == AIController.homeID {
            pendingAddressFocus = nil
            prepareNavigation?()
        } else if let tabID {
            (browsers[tabID]?.webView.window as? Panel ?? NSApp.keyWindow as? Panel)?.endAddressEditing()
        }
        if let tabID, isDetached(groupID: tabID), activeTab(forTabGroup: tabID) == nil {
            if let created = newTabDetached(inGroup: tabID) { navigate(text, tabID: created) }
            return
        }
        let target = tabID == AIController.homeID ? selected : (tabID ?? selected)
        if !tabOpeners.isEmpty, let target, let tab = tabs.first(where: { $0.id == target }),
           !tab.address.isEmpty || tabOpeners[target]?.temporary != true {
            clearTabOpeners(in: tabScope(of: tab))
        }
        if HomeHistoryPage.matches(url), let target, pendingInternalPageLoads.remove(target) != nil {
            activate(target, nextAfterInitialLoad: url)
            return
        }
        if let target, let browser = browsers[target], browser.showingInitialHome {
            browsers.removeValue(forKey: target)
        }
        if let target, let browser = browsers[target] {
            if !HomeHistoryPage.matches(url), let index = tabs.firstIndex(where: { $0.id == target }) {
                tabs[index].address = url.absoluteString
                tabs[index].title = URLInput.localHTMLTitle(url.absoluteString) ?? url.host ?? url.absoluteString
                persistTabs()
            }
            browser.load(url)
        } else if let target, let index = tabs.firstIndex(where: { $0.id == target }) {
            tabs[index].chatOwner = nil
            let startsAtHome = tabs[index].address.isEmpty
            pendingInternalPageLoads.remove(target)
            tabs[index].address = url.absoluteString
            tabs[index].title = HomeHistoryPage.matches(url) ? HomeHistoryPage.title : pageTitle(for: url.absoluteString)
            activate(target, startsAtHome: startsAtHome)
        } else if tabID == nil || tabID == AIController.homeID {
            newTab()
            if let selected { homeAddressDrafts[selected] = homeAddressDrafts.removeValue(forKey: AIController.homeID) }
            navigate(text)
        }
    }

    @discardableResult
    func add(title: String, address: String, folderID: UUID? = nil, showOnHome: Bool? = nil) -> Bool {
        guard validBookmarkFolder(folderID) else { return false }
        guard let url = URLInput.parse(address, search: false) else {
            notice = "请输入完整网址，例如 https://example.com。"
            return false
        }
        guard !sites.contains(where: { URLInput.parse($0.address, search: false) == url }) else {
            notice = "这个网站已经在收藏里了。"
            return false
        }
        let site = Site(title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? url.host! : String(title.prefix(80)), address: url.absoluteString,
                        folderID: folderID, showOnHome: showOnHome)
        let updated = sites + [site]
        guard save(updated) else { return false }
        sites = updated
        return true
    }

    func remove(_ site: Site) {
        _ = removeBookmarks([site.id])
    }

    func toggleBookmarkHome(_ id: UUID) {
        guard let index = sites.firstIndex(where: { $0.id == id }) else { return }
        var updated = sites
        updated[index].showOnHome = !(updated[index].showOnHome != false)
        guard save(updated) else { return }
        sites = updated
    }

    func bookmarkPreviewBrowser(for site: Site) -> Browser? {
        guard let url = URLInput.parse(site.address, search: false) else { return nil }
        let browser = Browser(url: url, userAgent: settings.userAgent,
                              dataStore: websiteDataStore,
                              previewDefaults: defaults, downloads: downloads, pageZoom: pageZoom)
        browser.onNewTab = { [weak self, weak browser] url, background in
            if background { self?.newTab(address: url.absoluteString, select: false) }
            else { browser?.load(url) }
        }
        browser.onOpenInPerch = { [weak self] url in self?.newTab(address: url.absoluteString) }
        return browser
    }

    @discardableResult
    func pasteBookmarks(from board: NSPasteboard, to folderID: UUID?) -> Set<UUID> {
        if let data = board.data(forType: BookmarkClipboard.cutType),
           let cut = try? JSONDecoder().decode(BookmarkClipboard.Cut.self, from: data),
           cut.session == bookmarkClipboardSession {
            guard moveBookmarkItems(cut.ids, to: folderID) else { return [] }
            board.setData(Data(), forType: BookmarkClipboard.cutType)
            return cut.ids
        }
        guard let payload = BookmarkClipboard.payload(board),
              !payload.sites.isEmpty || !payload.folders.isEmpty,
              payload.sites.count + payload.folders.count <= 10_000 else {
            notice = "剪贴板中没有可粘贴的书签、目录或网址。"; return []
        }
        let folderIDs = Set(payload.folders.map(\.id))
        guard folderIDs.count == payload.folders.count else { notice = "剪贴板目录数据无效。"; return [] }
        let parents = Dictionary(uniqueKeysWithValues: payload.folders.map { ($0.id, $0.parentID) })
        var checked = Set<UUID>()
        for folder in payload.folders {
            var visited = Set<UUID>()
            var current: UUID? = folder.id
            while let id = current, folderIDs.contains(id), !checked.contains(id) {
                guard visited.insert(id).inserted else { notice = "剪贴板目录包含循环。"; return [] }
                current = parents[id] ?? nil
            }
            checked.formUnion(visited)
        }
        let mapping = Dictionary(uniqueKeysWithValues: folderIDs.map { ($0, UUID()) })
        var folders: [BookmarkFolder] = []
        var pasted = Set<UUID>()
        for folder in payload.folders {
            let name = folder.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { notice = "剪贴板目录名称为空。"; return [] }
            let id = mapping[folder.id]!
            let parent = folder.parentID.flatMap { mapping[$0] }
            folders.append(BookmarkFolder(id: id, title: String(name.prefix(80)), parentID: parent ?? folderID))
            if parent == nil { pasted.insert(id) }
        }
        var copies: [Site] = []
        for site in payload.sites {
            guard let url = URLInput.parse(site.address, search: false) else {
                notice = "剪贴板中包含无效网址，未粘贴任何书签。"; return []
            }
            let name = site.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let parent = site.folderID.flatMap { mapping[$0] }
            let copy = Site(title: name.isEmpty ? url.host! : String(name.prefix(80)),
                            address: url.absoluteString, folderID: parent ?? folderID)
            copies.append(copy)
            if parent == nil { pasted.insert(copy.id) }
        }
        guard validBookmarkFolder(folderID),
              saveBookmarkOrganization(sites: sites + copies, folders: bookmarkFolders + folders) else { return [] }
        return pasted
    }

    var personalBookmarkItemIDs: Set<UUID> { Set(sites.map(\.id) + bookmarkFolders.map(\.id)) }
    var bookmarkItemIDs: Set<UUID> {
        func ids(_ nodes: [BookmarkNode]) -> [UUID] { nodes.flatMap { [$0.id] + ids($0.children ?? []) } }
        return personalBookmarkItemIDs.union(importedBookmarks.values.flatMap { ids($0) })
    }

    func bookmarkSelectionPayload(_ ids: Set<UUID>) -> BookmarkClipboard.Payload {
        let folders = bookmarkFolders.filter { ids.contains($0.id) }
            .reduce(into: Set<UUID>()) { $0.formUnion(bookmarkFolderDescendants($1.id)) }
        var payload = BookmarkClipboard.Payload(
            sites: sites.filter { ids.contains($0.id) || $0.folderID.map(folders.contains) == true },
            folders: bookmarkFolders.filter { folders.contains($0.id) })
        func visit(_ node: BookmarkNode, parent: UUID?, included: Bool) {
            let included = included || ids.contains(node.id)
            if let children = node.children {
                if included { payload.folders.append(BookmarkFolder(id: node.id, title: node.title, parentID: parent)) }
                for child in children { visit(child, parent: included ? node.id : nil, included: included) }
            } else if included, let address = node.address {
                payload.sites.append(Site(id: node.id, title: node.title, address: address, folderID: parent))
            }
        }
        for source in importedBookmarks.keys.sorted() {
            for node in importedBookmarks[source] ?? [] { visit(node, parent: nil, included: false) }
        }
        var seen = Set<UUID>()
        payload.sites = payload.sites.filter { seen.insert($0.id).inserted }
        seen.removeAll()
        payload.folders = payload.folders.filter { seen.insert($0.id).inserted }
        return payload
    }

    func copyBookmarkItems(_ ids: Set<UUID>, to board: NSPasteboard) {
        BookmarkClipboard.write(bookmarkSelectionPayload(ids), to: board)
    }
    func cutBookmarkItems(_ ids: Set<UUID>, to board: NSPasteboard) {
        guard !ids.isEmpty, ids.isSubset(of: personalBookmarkItemIDs) else {
            notice = "导入目录为只读，请使用复制。"; return
        }
        copyBookmarkItems(ids, to: board)
        if let data = try? JSONEncoder().encode(BookmarkClipboard.Cut(session: bookmarkClipboardSession, ids: ids)) {
            board.setData(data, forType: BookmarkClipboard.cutType)
        }
    }

    @discardableResult
    func moveBookmarkItems(_ ids: Set<UUID>, to destination: UUID?) -> Bool {
        guard !ids.isEmpty, ids.isSubset(of: personalBookmarkItemIDs), validBookmarkFolder(destination) else { return false }
        let selectedFolders = Set(bookmarkFolders.filter { ids.contains($0.id) }.map(\.id))
        let descendants = selectedFolders.reduce(into: Set<UUID>()) { $0.formUnion(bookmarkFolderDescendants($1)) }
        guard destination.map({ !descendants.contains($0) }) ?? true else {
            notice = "目录不能移到自身或子目录中。"; return false
        }
        var folders = bookmarkFolders
        for index in folders.indices where selectedFolders.contains(folders[index].id) {
            if folders[index].parentID.map(descendants.contains) != true { folders[index].parentID = destination }
        }
        var updated = sites
        for index in updated.indices where ids.contains(updated[index].id) {
            if updated[index].folderID.map(descendants.contains) != true { updated[index].folderID = destination }
        }
        return saveBookmarkOrganization(sites: updated, folders: folders)
    }

    @discardableResult
    func reorderBookmarkSites(_ ids: [UUID]) -> Bool {
        let selected = Set(ids)
        let existing = Set(sites.map(\.id))
        guard !ids.isEmpty, selected.count == ids.count, existing.count == sites.count, selected.isSubset(of: existing),
              !protectedKeys.contains("sites"), !protectedKeys.contains("homeShortcutOrder") else { return false }
        let current = Dictionary(sites.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var iterator = ids.makeIterator()
        let updated = sites.map { selected.contains($0.id) ? current[iterator.next()!]! : $0 }
        guard updated.map(\.id) != sites.map(\.id) else { return true }
        do {
            // Freeze the homepage's current order before changing the bookmark fallback order.
            let homeOrder = orderedHomeIDs
            let homeData = try JSONEncoder().encode(homeOrder)
            guard save(updated) else { return false }
            defaults.set(homeData, forKey: "homeShortcutOrder")
            homeShortcutOrder = homeOrder; sites = updated
            return true
        } catch { notice = "保存书签顺序失败：\(error.localizedDescription)"; return false }
    }

    @discardableResult
    func deleteBookmarkItems(_ ids: Set<UUID>) -> Bool {
        let folders = bookmarkFolders.filter { ids.contains($0.id) }
            .reduce(into: Set<UUID>()) { $0.formUnion(bookmarkFolderDescendants($1.id)) }
        return saveBookmarkOrganization(
            sites: sites.filter { !ids.contains($0.id) && $0.folderID.map(folders.contains) != true },
            folders: bookmarkFolders.filter { !folders.contains($0.id) })
    }

    @discardableResult
    func removeBookmarks(_ ids: Set<UUID>) -> Bool {
        let updated = sites.filter { !ids.contains($0.id) }
        guard save(updated) else { return false }
        sites = updated
        return true
    }

    func bookmark(for address: String) -> Site? {
        guard let url = URLInput.parse(address, search: false) else { return nil }
        return allBookmarks.first { URLInput.parse($0.address, search: false) == url }
    }

    var allBookmarks: [Site] {
        sites + importedBookmarks.keys.sorted().flatMap { (importedBookmarks[$0] ?? []).flatMap(\.sites) }
    }

    func editCurrentBookmark(title: String, address: String, tabID: UUID) {
        guard selected == tabID, URLInput.parse(address, search: false) != nil else { return }
        let isNew = bookmark(for: address) == nil
        if isNew, !add(title: title, address: address, showOnHome: false) { return }
        guard let site = bookmark(for: address), sites.contains(where: { $0.id == site.id }) else {
            notice = "这个书签由浏览器导入，为只读。可以在书签管理中查看，重新导入会更新对应目录。"
            return
        }
        bookmarkEditRequest = BookmarkEditRequest(site: site, ownerID: tabID, isNew: isNew)
    }

    func edit(_ site: Site, title: String, address: String) -> Bool {
        guard let current = sites.first(where: { $0.id == site.id }) else { return false }
        return edit(site, title: title, address: address, folderID: current.folderID, showOnHome: current.showOnHome)
    }

    func edit(_ site: Site, title: String, address: String, folderID: UUID?, showOnHome: Bool?) -> Bool {
        guard validBookmarkFolder(folderID) else { return false }
        guard let url = URLInput.parse(address, search: false),
              let index = sites.firstIndex(where: { $0.id == site.id }) else {
            notice = "请输入有效网址。"; return false
        }
        guard URLInput.parse(sites[index].address, search: false) == url ||
              !sites.contains(where: { $0.id != site.id && URLInput.parse($0.address, search: false) == url }) else {
            notice = "这个网站已经在收藏里了。"; return false
        }
        if sites[index].folderID != folderID {
            guard !protectedKeys.contains("bookmarkFolders"),
                  defaults.data(forKey: "bookmarkFolders").map({
                      (try? JSONDecoder().decode([BookmarkFolder].self, from: $0)) != nil
                  }) ?? true else {
                notice = "书签目录数据损坏，原始数据已保留，暂时禁止修改目录。"; return false
            }
        }
        var updated = sites
        updated[index].title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? url.host! : String(title.prefix(80))
        updated[index].address = url.absoluteString
        updated[index].folderID = folderID
        updated[index].showOnHome = showOnHome
        guard save(updated) else { return false }
        sites = updated; return true
    }

    func replaceImportedBookmarks(_ nodes: [BookmarkNode], source: ImportSource) -> Int {
        guard !protectedKeys.contains("importedBookmarks") else {
            notice = "导入书签数据损坏，已保留原值，暂时禁止覆盖。"; return 0
        }
        var updated = importedBookmarks
        updated.removeValue(forKey: source.rawValue)
        updated[source.rawValue] = nodes
        do {
            let data = try JSONEncoder().encode(updated)
            defaults.set(data, forKey: "importedBookmarks")
            importedBookmarks = updated
            return nodes.flatMap(\.sites).count
        } catch { notice = "导入书签保存失败：\(error.localizedDescription)"; return 0 }
    }

    func bookmarkFolderPath(_ id: UUID) -> String {
        var names: [String] = []
        var current: UUID? = id
        var visited = Set<UUID>()
        while let key = current, visited.insert(key).inserted,
              let folder = bookmarkFolders.first(where: { $0.id == key }) {
            names.insert(folder.title, at: 0)
            current = folder.parentID
        }
        return names.joined(separator: " / ")
    }

    func bookmarkFolderDescendants(_ id: UUID) -> Set<UUID> {
        var ids: Set<UUID> = [id]
        while true {
            let children = Set(bookmarkFolders.filter { $0.parentID.map(ids.contains) == true }.map(\.id))
            let added = children.subtracting(ids)
            if added.isEmpty { return ids }
            ids.formUnion(added)
        }
    }

    @discardableResult
    func saveBookmarkFolder(_ folder: BookmarkFolder) -> Bool {
        let name = folder.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { notice = "请输入目录名称。"; return false }
        guard validBookmarkFolder(folder.parentID),
              folder.parentID.map({ !bookmarkFolderDescendants(folder.id).contains($0) }) ?? true else {
            notice = "目录不能移到自身或子目录中。"; return false
        }
        var updated = bookmarkFolders
        var value = folder; value.title = String(name.prefix(80))
        if let index = updated.firstIndex(where: { $0.id == folder.id }) { updated[index] = value }
        else { updated.append(value) }
        return saveBookmarkOrganization(sites: sites, folders: updated)
    }

    @discardableResult
    func moveBookmarks(_ ids: Set<UUID>, to folderID: UUID?) -> Bool {
        guard validBookmarkFolder(folderID) else { return false }
        var updated = sites
        for index in updated.indices where ids.contains(updated[index].id) { updated[index].folderID = folderID }
        return saveBookmarkOrganization(sites: updated, folders: bookmarkFolders)
    }

    @discardableResult
    func deleteBookmarkFolder(_ id: UUID) -> Bool {
        let ids = bookmarkFolderDescendants(id)
        return saveBookmarkOrganization(
            sites: sites.filter { $0.folderID.map(ids.contains) != true },
            folders: bookmarkFolders.filter { !ids.contains($0.id) })
    }

    private func validBookmarkFolder(_ id: UUID?) -> Bool {
        guard let id else { return true }
        guard !protectedKeys.contains("bookmarkFolders"),
              bookmarkFolders.contains(where: { $0.id == id }) else {
            notice = "目标目录不可用，请重新选择。"; return false
        }
        return true
    }

    private func saveBookmarkOrganization(sites updatedSites: [Site], folders: [BookmarkFolder]) -> Bool {
        guard !protectedKeys.contains("bookmarkFolders"),
              defaults.data(forKey: "bookmarkFolders").map({
                  (try? JSONDecoder().decode([BookmarkFolder].self, from: $0)) != nil
              }) ?? true else {
            notice = "书签目录数据损坏，原始数据已保留，暂时禁止修改目录。"; return false
        }
        do {
            let folderData = try JSONEncoder().encode(folders)
            guard save(updatedSites) else { return false }
            defaults.set(folderData, forKey: "bookmarkFolders")
            bookmarkFolders = folders; sites = updatedSites
            return true
        } catch { notice = "书签目录保存失败：\(error.localizedDescription)"; return false }
    }

    private func save(_ value: [Site]) -> Bool {
        // Preserve unreadable data instead of silently replacing it on the next edit.
        if let existing = defaults.data(forKey: "sites"),
           (try? JSONDecoder().decode([Site].self, from: existing)) == nil {
            notice = "原收藏数据损坏，暂时禁止覆盖。请备份偏好设置后重置。"
            return false
        }
        do {
            defaults.set(try JSONEncoder().encode(value), forKey: "sites")
            return true
        } catch {
            notice = "收藏保存失败：\(error.localizedDescription)"
            return false
        }
    }
}

extension View {
    func arrowCursor() -> some View {
        onContinuousHover { phase in
            if case .active = phase { NSCursor.arrow.set() }
        }
    }
}

struct PerchDropdown<Trigger: View, Rows: View>: View {
    var circularFeedback = false
    @ViewBuilder let trigger: () -> Trigger
    @ViewBuilder let rows: (@escaping () -> Void) -> Rows

    var body: some View {
        PerchPopupButton(maxHeight: 290, circularFeedback: circularFeedback, trigger: trigger) { dismiss in
            VStack(alignment: .leading, spacing: 2) { rows(dismiss) }
                .frame(minWidth: 150, maxWidth: 290).fixedSize(horizontal: true, vertical: true)
                .padding(5)
        }
    }
}

struct PerchPopupButton<Trigger: View, Content: View>: View {
    @StateObject private var dropdown = PerchDropdownWindow()
    var maxHeight: CGFloat? = nil
    var circularFeedback = false
    @ViewBuilder let trigger: () -> Trigger
    @ViewBuilder let content: (@escaping () -> Void) -> Content

    var body: some View {
        Button {
            if dropdown.presented { dropdown.dismiss(); return }
            dropdown.show(content { [weak controller = dropdown] in controller?.dismiss() }, maxHeight: maxHeight)
        } label: {
            if circularFeedback {
                trigger().modifier(ToolbarCircleFeedback(active: dropdown.presented))
            } else {
                trigger().contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(dropdown.presented ? "已展开" : "已收起")
        .background(PerchDropdownAnchor(dropdown: dropdown))
    }
}

private struct PerchDropdownAnchor: NSViewRepresentable {
    let dropdown: PerchDropdownWindow
    final class Anchor: NSView {
        weak var dropdown: PerchDropdownWindow?
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { dropdown?.dismiss(immediate: true, restoreFocus: false) }
            super.viewWillMove(toWindow: newWindow)
        }
    }
    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.dropdown = dropdown; dropdown.anchor = view
        return view
    }
    func updateNSView(_ nsView: Anchor, context: Context) {}
}

@MainActor
final class PerchDropdownWindow: ObservableObject {
    final class Panel: NSPanel {
        var acceptingInput = true
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }
    @Published private(set) var presented = false
    weak var anchor: NSView?
    private var panel: Panel?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    func show(_ rows: some View, maxHeight: CGFloat?, takeFocus: Bool = true, beside anchorRect: NSRect? = nil) {
        guard let anchor, let parent = anchor.window else { return }
        let rect = parent.convertToScreen(anchor.convert(anchorRect ?? anchor.bounds, to: nil))
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) })
                ?? parent.screen else { return }
        if panel != nil { dismiss(immediate: true, restoreFocus: false) }
        let natural = NSHostingView(rootView: rows).fittingSize
        let bounds = screen.visibleFrame
        let size = NSSize(width: min(natural.width, bounds.width),
                          height: min(natural.height, maxHeight ?? natural.height, bounds.height))
        let shadowInset: CGFloat = 12
        let shape = RoundedRectangle(cornerRadius: 9)
        let layout = Group {
            if natural.height > size.height { ScrollView { rows } }
            else { rows }
        }
        .frame(width: size.width, height: size.height)
        .foregroundStyle(Style.ink)
        .clipShape(shape)
        .background {
            shape.fill(Style.paper).shadow(color: .black.opacity(0.12), radius: 5, x: 0, y: 3)
                .allowsHitTesting(false)
        }
        .overlay(shape.strokeBorder(Style.line).allowsHitTesting(false))
        .padding(shadowInset)
        let content = NSHostingView(rootView: layout)
        content.sizingOptions = []
        let origin: NSPoint
        if anchorRect != nil {
            let right = rect.maxX + 5, left = rect.minX - size.width - 5
            origin = NSPoint(x: right + size.width <= bounds.maxX || left < bounds.minX ? right : left,
                             y: rect.maxY - size.height)
        } else {
            let below = rect.minY - size.height - 5
            origin = NSPoint(x: rect.maxX - size.width, y: below >= bounds.minY ? below : rect.maxY + 5)
        }
        let frame = NSRect(origin: origin, size: size)
        let bodyFrame = ScreenPlacement.fit(frame, from: bounds, to: bounds)
        let panel = Panel(contentRect: bodyFrame.insetBy(dx: -shadowInset, dy: -shadowInset),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.hasShadow = false; panel.animationBehavior = .none
        panel.contentView = content
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = reduce ? 1 : 0
        self.panel = panel; presented = true
        parent.addChildWindow(panel, ordered: .above)
        if takeFocus { panel.makeKeyAndOrderFront(nil) }
        else { panel.orderFront(nil) }
        if !reduce {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self, weak panel] event in
            if event.type == .keyDown {
                if event.window === panel, event.keyCode == 53 { self?.dismiss(); return nil }
            } else if let panel, event.window === panel {
                let body = CGRect(origin: .zero, size: panel.frame.size).insetBy(dx: shadowInset, dy: shadowInset)
                if !body.contains(event.locationInWindow) { self?.dismiss(); return nil }
            } else if event.window !== panel {
                let inParent = event.window === panel?.parent
                self?.dismiss(restoreFocus: inParent)
                // A second click on the trigger closes this menu; don't pass it back and reopen.
                if anchorRect == nil, inParent, event.type == .leftMouseDown, let anchor = self?.anchor,
                   anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) { return nil }
            }
            return event
        }
        let observed: [(Notification.Name, Any)] = [
            (NSWindow.willCloseNotification, parent), (NSApplication.didResignActiveNotification, NSApplication.shared)
        ]
        for (name, object) in observed {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss(immediate: true, restoreFocus: false) }
            })
        }
    }

    func dismiss(immediate: Bool = false, restoreFocus: Bool = true) {
        guard let panel, presented || immediate else { return }
        presented = false
        panel.acceptingInput = false
        panel.ignoresMouseEvents = true
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if restoreFocus, panel.isKeyWindow { panel.parent?.makeKey() }
        let remove: @MainActor @Sendable () -> Void = { [weak self] in
            if let self, self.panel !== panel { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            self?.panel = nil
        }
        if immediate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { remove(); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { remove() } })
    }
}

struct PerchDropdownRow<Title: View>: View {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    let action: () -> Void
    @ViewBuilder let title: () -> Title

    var body: some View {
        Button(action: action) {
            title().font(.system(size: 12))
                .lineLimit(1).padding(.horizontal, 8).frame(minHeight: 26)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hovered && enabled ? Style.hover : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .onHover { hovered = $0 }
    }
}

struct GlyphButton: View {
    @ObservedObject private var theme = PerchTheme.shared
    let symbol: String
    let label: String
    var active = false
    var activeBackground = true
    var size: CGFloat = 32
    var symbolSize: CGFloat = 14
    var symbolRotation: Double = 0
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: symbolSize, weight: .medium))
                .rotationEffect(.degrees(symbolRotation))
                .frame(width: size, height: size)
                .foregroundStyle(active ? Style.accent : Style.muted)
                .background(active && activeBackground ? Style.mint : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain).toolbarHint(label).accessibilityLabel(label)
        .arrowCursor()
    }
}

struct ToolbarCircleFeedback: ViewModifier {
    var active = false
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.foregroundStyle(active ? Style.accent : Style.muted)
            .background(active ? Style.mint : hovered ? Style.hover : Color.clear, in: Circle())
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: active)
    }
}

struct ToolbarIcon: View {
    enum Kind { case ai, pin, pinned, download, more, compose, history, expand, sidebar, password }
    let kind: Kind
    @MainActor static func nativeImage(_ kind: Kind) -> NSImage {
        let renderer = ImageRenderer(content: ToolbarIcon(kind: kind).foregroundStyle(.black).frame(width: 16, height: 16))
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil) ?? NSImage()
        image.isTemplate = true
        return image
    }
    @MainActor static let nativeDownloadImage = nativeImage(.download)
    @MainActor static let nativePinImage = nativeImage(.pin)
    @MainActor static let nativePinnedImage = nativeImage(.pinned)

    var body: some View {
        Canvas { context, size in
            var context = context
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            var path = Path()
            var filled = Path()
            func line(_ points: CGPoint...) {
                guard let first = points.first else { return }
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
            }
            switch kind {
            case .ai:
                let top = CGPoint(x: 10.5, y: 3.5)
                path.move(to: top)
                path.addQuadCurve(to: CGPoint(x: 18.5, y: 11.5), control: CGPoint(x: 12, y: 10))
                path.addQuadCurve(to: CGPoint(x: 10.5, y: 19.5), control: CGPoint(x: 12, y: 13))
                path.addQuadCurve(to: CGPoint(x: 2.5, y: 11.5), control: CGPoint(x: 9, y: 13))
                path.addQuadCurve(to: top, control: CGPoint(x: 9, y: 10))
                line(.init(x: 19, y: 3), .init(x: 19, y: 8))
                line(.init(x: 16.5, y: 5.5), .init(x: 21.5, y: 5.5))
            case .pin, .pinned:
                line(.init(x: 8, y: 3), .init(x: 16, y: 3))
                line(.init(x: 9, y: 3), .init(x: 9, y: 9), .init(x: 6, y: 13), .init(x: 6, y: 15),
                     .init(x: 18, y: 15), .init(x: 18, y: 13), .init(x: 15, y: 9), .init(x: 15, y: 3))
                if kind == .pinned { filled = path }
                line(.init(x: 12, y: 15), .init(x: 12, y: 21))
            case .download:
                line(.init(x: 12, y: 3.5), .init(x: 12, y: 14.5))
                line(.init(x: 8, y: 10.5), .init(x: 12, y: 14.5), .init(x: 16, y: 10.5))
                line(.init(x: 5, y: 16), .init(x: 5, y: 20), .init(x: 19, y: 20), .init(x: 19, y: 16))
            case .more:
                for y in [4.0, 10.35, 16.7] {
                    filled.addEllipse(in: CGRect(x: 10.35, y: y, width: 3.3, height: 3.3))
                }
            case .compose:
                path.move(to: .init(x: 12, y: 5))
                path.addLine(to: .init(x: 6, y: 5))
                path.addQuadCurve(to: .init(x: 4, y: 7), control: .init(x: 4, y: 5))
                path.addLine(to: .init(x: 4, y: 18))
                path.addQuadCurve(to: .init(x: 6, y: 20), control: .init(x: 4, y: 20))
                path.addLine(to: .init(x: 17, y: 20))
                path.addQuadCurve(to: .init(x: 19, y: 18), control: .init(x: 19, y: 20))
                path.addLine(to: .init(x: 19, y: 12))
                line(.init(x: 10, y: 14), .init(x: 10.5, y: 11), .init(x: 17.5, y: 4))
                path.addQuadCurve(to: .init(x: 20, y: 6.5), control: .init(x: 20, y: 3.5))
                path.addLine(to: .init(x: 13, y: 13.5))
                path.closeSubpath()
            case .history:
                path.addEllipse(in: CGRect(x: 3.5, y: 3.5, width: 17, height: 17))
                line(.init(x: 12, y: 7.4), .init(x: 12, y: 12.2), .init(x: 8.8, y: 12.2))
            case .expand:
                line(.init(x: 9, y: 5), .init(x: 5, y: 5), .init(x: 5, y: 9))
                line(.init(x: 15, y: 19), .init(x: 19, y: 19), .init(x: 19, y: 15))
                line(.init(x: 5, y: 5), .init(x: 10, y: 10))
                line(.init(x: 19, y: 19), .init(x: 14, y: 14))
            case .sidebar:
                path.addRoundedRect(in: CGRect(x: 3.5, y: 5, width: 17, height: 14), cornerSize: CGSize(width: 2, height: 2))
                line(.init(x: 14.8, y: 5), .init(x: 14.8, y: 19))
                line(.init(x: 17.1, y: 9.2), .init(x: 18, y: 9.2))
                line(.init(x: 17.1, y: 12.2), .init(x: 18, y: 12.2))
            case .password:
                path.addArc(center: .init(x: 6.81, y: 12), radius: 5, startAngle: .degrees(26.1),
                            endAngle: .degrees(333.9), clockwise: false)
                let shaft: [CGPoint] = [.init(x: 20.3, y: 9.8), .init(x: 21.9, y: 12), .init(x: 19.9, y: 14),
                                        .init(x: 17.6, y: 14), .init(x: 17.6, y: 16), .init(x: 14.7, y: 16),
                                        .init(x: 14.7, y: 14), .init(x: 11.3, y: 14.2)]
                for point in shaft { path.addLine(to: point) }
                path.closeSubpath()
                filled.addEllipse(in: CGRect(x: 5.65, y: 11.05, width: 1.9, height: 1.9))
            }
            context.fill(filled, with: .foreground)
            context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 15, height: 15)
        .rotationEffect(.degrees(kind == .pin ? 37 : 0))
        .accessibilityHidden(true)
    }
}

struct ToolbarIconButton: View {
    let kind: ToolbarIcon.Kind
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ToolbarIcon(kind: kind).frame(width: 28, height: 28)
                .modifier(ToolbarCircleFeedback(active: active))
        }
        .buttonStyle(.plain).toolbarHint(label).accessibilityLabel(label).arrowCursor()
    }
}

struct WebContent: NSViewRepresentable {
    let browser: Browser
    var tracksPreviewBounds = false
    func makeNSView(context: Context) -> WebPageContainer {
        let container = WebPageContainer()
        container.tracksPreviewBounds = tracksPreviewBounds
        return container
    }
    func updateNSView(_ view: WebPageContainer, context: Context) {
        view.show(browser)
    }
}

final class WebPageContainer: NSView {
    private weak var browser: Browser?
    private var standalonePage: WKWebView?
    var tracksPreviewBounds = false
    var blocksPageInput: Bool { browser?.isAgentBackground() == true }

    func show(_ browser: Browser) {
        if let old = self.browser, old !== browser, old.pageContainer === self {
            old.pageContainer = nil
            old.mountWebView()
        }
        standalonePage?.removeFromSuperview()
        standalonePage = nil
        self.browser = browser
        browser.pageContainer = self
        browser.mountWebView()
        needsLayout = true
    }

    func show(_ page: WKWebView) {
        if let browser, browser.pageContainer === self {
            browser.pageContainer = nil
            browser.mountWebView()
        }
        browser = nil
        for view in subviews where view !== page { view.removeFromSuperview() }
        if page.superview !== self { addSubview(page) }
        standalonePage = page
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if browser?.pageContainer === self { browser?.mountWebView() }
        if window != nil { needsLayout = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !blocksPageInput else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        sizePage()
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // SwiftUI can defer laying out a nearly empty viewport during native window resizing.
        if tracksPreviewBounds { sizePage() }
    }
    private func sizePage() {
        // The native tab controller owns visibility; detached pages keep their viewport.
        guard window != nil, let page = browser?.webView ?? standalonePage, page.superview === self,
              tracksPreviewBounds || (bounds.width > 0 && bounds.height > 0) else { return }
        if page.frame != bounds { page.frame = bounds }
    }
}

struct BrowserAddressBar: View {
    @ObservedObject private var theme = PerchTheme.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var browser: Browser
    @ObservedObject var store: Store
    let tabID: UUID
    let fit: WindowToolbarFit
    @State private var addressFocused = false

    private func closeBookmarkEditor() {
        if store.bookmarkEditRequest?.ownerID == tabID { store.bookmarkEditRequest = nil }
        if store.bookmarkEditor.draft?.request.ownerID == tabID { store.bookmarkEditor.close() }
    }

    var body: some View {
        HStack(spacing: 3) {
                if fit.back {
                    GlyphButton(symbol: "chevron.left", label: "后退", size: 28) { browser.goBack() }
                        .disabled(!browser.canGoBack)
                }
                if fit.forward {
                    GlyphButton(symbol: "chevron.right", label: "前进", size: 28) { browser.goForward() }
                        .disabled(!browser.canGoForward)
                }
                if fit.reload {
                    GlyphButton(symbol: browser.loading ? "xmark" : "arrow.clockwise", label: browser.loading ? "停止加载" : "重新加载", size: 28) {
                        if browser.loading { browser.stopLoading() } else { browser.reload() }
                    }
                }
                HStack(spacing: 0) {
                    AddressEntry(store: store, currentAddress: browser.address, ownerTab: tabID, visible: fit.address,
                                 onFocusChange: { addressFocused = $0 })
                        .resetToolbarHintOnHover()
                    if fit.address { ZoomAddressButton(zoom: store.pageZoom, key: store.zoomKey(for: tabID)) }
                    if fit.password {
                        PasswordFillButton(store: store, browser: browser)
                            .disabled(store.agentPageUses[tabID]?.agentControlsPage == true)
                    }
                    if fit.bookmark {
                        let saved = store.bookmark(for: browser.address) != nil
                        GlyphButton(symbol: saved ? "star.fill" : "star",
                                    label: saved ? "编辑当前网页书签" : "收藏当前网页", active: saved, activeBackground: false, size: 26, symbolSize: 12) {
                            store.editCurrentBookmark(title: browser.title, address: browser.address, tabID: tabID)
                        }
                        .disabled(URLInput.parse(browser.address, search: false) == nil)
                        .accessibilityValue(saved ? "已收藏" : "未收藏")
                        .background(BookmarkEditorAnchor(store: store, ownerID: tabID))
                        .padding(.trailing, 3)
                    }
                }.background(addressFocused ? Style.paper : Style.hover, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(Style.accent.opacity(0.35), lineWidth: 1)
                            .opacity(addressFocused ? 1 : 0).allowsHitTesting(false)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: addressFocused)
                    .overlay(alignment: .bottomLeading) {
                        LoadProgressBar(loading: browser.loading, progress: browser.progress)
                            .frame(height: 1.5).padding(.horizontal, 8).padding(.bottom, 2).allowsHitTesting(false)
                    }.toolbarAddressVisibility(fit.address)
        }
        .onChange(of: browser.address) { _ in closeBookmarkEditor() }
        .onChange(of: fit.bookmark) { if !$0 { closeBookmarkEditor() } }
        .onDisappear { closeBookmarkEditor() }
    }
}

private struct LoadProgressBar: View {
    let loading: Bool
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0.0
    @State private var visible = false
    @State private var wasLoading = false
    @State private var generation = 0

    private var clamped: Double { min(max(progress.isFinite ? progress : 0, 0), 1) }

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(Style.accent)
                .frame(width: geometry.size.width * shown, height: 1.5)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: shown)
        .opacity(visible ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: visible)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("网页加载进度")
        .accessibilityValue("\(Int(shown * 100))%")
        .onAppear { sync() }
        .onChange(of: progress) { _ in sync() }
        .onChange(of: loading) { _ in sync() }
        .onDisappear { generation += 1 }
    }

    private func sync() {
        if loading {
            generation += 1
            visible = true
            shown = clamped
            wasLoading = true
            return
        }
        guard wasLoading else { return }
        wasLoading = false
        generation += 1
        let token = generation
        guard !reduceMotion else {
            visible = false
            shown = 0
            return
        }
        let needsFinish = shown < 0.999
        if needsFinish { shown = 1 }
        Task { @MainActor in
            if needsFinish {
                try? await Task.sleep(for: .milliseconds(320))
                guard token == generation, !loading else { return }
            }
            visible = false
            try? await Task.sleep(for: .milliseconds(180))
            guard token == generation, !loading else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { shown = 0 }
        }
    }
}

struct HomeAddressBar: View {
    @ObservedObject private var theme = PerchTheme.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let store: Store
    let tabID: UUID
    var address = ""
    let visible: Bool
    @State private var addressFocused = false
    var body: some View {
        let homeTab: UUID? = address.isEmpty ? tabID : nil
        let zoom = store.pageZoom
        let zoomKey = PageZoom.key(for: address) ?? PageZoom.home
        HStack(spacing: 0) {
            AddressEntry(store: store, currentAddress: address, homeTab: homeTab, ownerTab: tabID,
                         visible: visible, onFocusChange: { addressFocused = $0 })
                .id(homeTab).resetToolbarHintOnHover()
            if visible { ZoomAddressButton(zoom: zoom, key: zoomKey) }
        }
            .background(addressFocused ? Style.paper : Style.hover, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Style.accent.opacity(0.35), lineWidth: 1)
                    .opacity(addressFocused ? 1 : 0).allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: addressFocused)
            .toolbarAddressVisibility(visible)
    }
}

struct HomeHistoryAddressBar: View {
    @ObservedObject var browser: Browser
    @ObservedObject var store: Store
    let tabID: UUID
    let fit: WindowToolbarFit
    var body: some View {
        HStack(spacing: 3) {
            if fit.back {
                GlyphButton(symbol: "chevron.left", label: "后退", size: 28) { browser.goBack() }
                    .disabled(!browser.canGoBack)
            }
            if fit.forward {
                GlyphButton(symbol: "chevron.right", label: "前进", size: 28) { browser.goForward() }
                    .disabled(!browser.canGoForward)
            }
            HomeAddressBar(store: store, tabID: tabID, address: HomeHistoryPage.matches(URL(string: browser.address)) ? browser.address : "",
                           visible: fit.address)
        }
    }
}

struct BrowserScreen: View {
    @ObservedObject private var theme = PerchTheme.shared
    @ObservedObject var browser: Browser
    var body: some View {
        VStack(spacing: 0) {
            if browser.finding { BrowserFindBar(browser: browser) }
            if let error = browser.error {
                VStack(spacing: 16) {
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 32)).foregroundStyle(Style.muted)
                    Text("暂时无法显示这个网页").font(.title3.weight(.semibold))
                    Text(error).font(.callout).foregroundStyle(Style.muted).multilineTextAlignment(.center)
                    if browser.serviceWorkerRecoveryURL != nil {
                        Button { browser.recoverServiceWorker() } label: {
                            Text(browser.recoveringServiceWorker ? "正在清理…" : "清理站点缓存并重新打开")
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Style.mint, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(Style.accent)
                            .disabled(browser.recoveringServiceWorker)
                    }
                    Button {
                        browser.reload()
                    } label: {
                        Text("重新加载").padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Style.mint, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(Style.accent).disabled(browser.recoveringServiceWorker)
                    if let url = browser.httpAlternative {
                        Button { browser.load(url) } label: {
                            Text("使用 HTTP 打开").padding(.horizontal, 12).padding(.vertical, 6).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(Style.accent)
                    }
                }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity).background(Style.paper)
            } else {
                Spacer(minLength: 0)
            }
        }
    }
}

private struct ZoomAddressButton: View {
    @ObservedObject var zoom: PageZoom
    @StateObject private var popup = PerchDropdownWindow()
    let key: String?
    private var expanded: Bool { key != nil && zoom.openKey == key }
    var body: some View {
        // Keep the window anchor attached even at 100%, before the first shortcut reveals the icon.
        ZStack {
            if let key, zoom.level(key) != 1 || expanded {
                let percent = Int((zoom.level(key) * 100).rounded())
                GlyphButton(symbol: zoom.level(key) < 1 ? "minus.magnifyingglass" : "plus.magnifyingglass",
                            label: "页面缩放", size: 26, symbolSize: 12) { zoom.toggle(key) }
                    .modifier(ToolbarCircleFeedback(active: expanded))
                    .accessibilityValue("\(percent)%")
            } else { Color.clear.frame(width: 0, height: 26).allowsHitTesting(false) }
        }
        .background(PerchDropdownAnchor(dropdown: popup))
        .onAppear { DispatchQueue.main.async { syncPopup() } }
        .onChange(of: expanded) { _ in DispatchQueue.main.async { syncPopup() } }
        .onChange(of: key) { _ in DispatchQueue.main.async { syncPopup() } }
        .onChange(of: popup.presented) { if !$0 && expanded { zoom.close() } }
    }
    private func syncPopup() {
        if let key, expanded, !popup.presented {
            popup.show(BrowserZoomControls(zoom: zoom, key: key).fixedSize(), maxHeight: nil, takeFocus: false)
        } else if !expanded {
            popup.dismiss()
        }
    }
}

struct BrowserZoomControls: View {
    @ObservedObject private var theme = PerchTheme.shared
    @ObservedObject var zoom: PageZoom
    let key: String

    var body: some View {
        let value = zoom.level(key)
        HStack(spacing: 4) {
            GlyphButton(symbol: "minus", label: "缩小", size: 32) { zoom.change(-1, key: key) }
                .disabled(value <= 0.3)
            Text("\(Int((value * 100).rounded()))%")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .frame(width: 48)
                .accessibilityLabel("网页缩放比例")
            GlyphButton(symbol: "plus", label: "放大", size: 32) { zoom.change(1, key: key) }
                .disabled(value >= 3)
            Button { zoom.change(0, key: key) } label: {
                Text("重置")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(value == 1 ? Style.muted : Style.accent)
                    .frame(width: 54, height: 30)
                    .background(Style.sidebar, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Style.line, lineWidth: 1).allowsHitTesting(false))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(value == 1)
            .help("重置缩放比例")
        }
        .padding(6)
        .onHover { zoom.setHovered($0, key: key) }
        .onDisappear { zoom.setHovered(false, key: key) }
    }
}

struct ContentChrome: ViewModifier {
    @ObservedObject private var theme = PerchTheme.shared
    var joinedLeading = false
    var joinedTrailing = false
    func body(content: Content) -> some View {
        let outline = ContentOutline(joinedLeading: joinedLeading, joinedTrailing: joinedTrailing)
        return content
            .background(Style.paper)
            .clipShape(outline)
            .overlay {
                outline.border
                    .stroke(Color(red: 57.0 / 255, green: 84.0 / 255, blue: 123.0 / 255).opacity(0.30))
                    .allowsHitTesting(false)
            }
    }
}

private struct ContentOutline: Shape {
    let joinedLeading: Bool
    let joinedTrailing: Bool
    var drawsBorder = false
    var border: Self { Self(joinedLeading: joinedLeading, joinedTrailing: joinedTrailing, drawsBorder: true) }

    func path(in bounds: CGRect) -> Path {
        let inset: CGFloat = drawsBorder ? 0.5 : 0
        let leading = joinedLeading ? 0 : inset
        let rect = CGRect(x: bounds.minX + leading, y: bounds.minY + inset,
                          width: bounds.width - leading - inset, height: bounds.height - 2 * inset)
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let radius = min(Style.chromeRadius - (drawsBorder ? 0.5 : 0), rect.width / 2, rect.height / 2)
        let left = joinedLeading ? 0 : radius
        let right = joinedTrailing ? 0 : radius
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + left))
            func corner(_ x: CGFloat, _ y: CGFloat, to next: CGPoint, radius: CGFloat) {
                if radius == 0 { path.addLine(to: CGPoint(x: x, y: y)) }
                else { path.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: next, radius: radius) }
            }
            corner(rect.minX, rect.minY, to: CGPoint(x: rect.maxX, y: rect.minY), radius: left)
            corner(rect.maxX, rect.minY, to: CGPoint(x: rect.maxX, y: rect.maxY), radius: right)
            corner(rect.maxX, rect.maxY, to: CGPoint(x: rect.minX, y: rect.maxY), radius: right)
            corner(rect.minX, rect.maxY, to: CGPoint(x: rect.minX, y: rect.minY), radius: left)
            if !drawsBorder || !joinedLeading { path.closeSubpath() }
        }
    }
}

struct BrowserFindBar: View {
    @ObservedObject private var theme = PerchTheme.shared
    @ObservedObject var browser: Browser
    @FocusState private var focused: Bool
    var body: some View {
        HStack {
            TextField("在页面中查找", text: $browser.findQuery).textFieldStyle(.roundedBorder)
                .focused($focused).onSubmit { browser.find() }
            Button { browser.find(backward: true) } label: { Image(systemName: "chevron.up") }
            Button { browser.find() } label: { Image(systemName: "chevron.down") }
            Button { browser.finding = false } label: { Image(systemName: "xmark") }
        }.padding(8).background(Style.sidebar).onAppear { focused = true }
            .onExitCommand { browser.finding = false }
    }
}

struct AddSite: View {
    @ObservedObject private var theme = PerchTheme.shared
    @ObservedObject var store: Store
    @State private var title = ""
    @State private var address = ""
    @FocusState private var focus: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("给网页留个位置", systemImage: "bookmark.fill")
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(Style.ink)
            Text("保存后，可以从菜单栏随时打开。").foregroundStyle(Style.muted)
            VStack(alignment: .leading, spacing: 8) {
                Text("网址").font(.callout)
                TextField("https://example.com", text: $address).focused($focus)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("新网站网址")
                Text("名称（可选）").font(.callout).padding(.top, 5)
                TextField("我的常用网站", text: $title).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("网站名称")
            }
            HStack {
                Spacer()
                Button("取消") { store.adding = false }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                Button {
                    if store.add(title: title, address: address) { store.adding = false }
                } label: {
                    Text("添加网站").padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Style.mint, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Style.accent)
                    .keyboardShortcut(.defaultAction).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.padding(28).frame(width: 380).onAppear { focus = true }
            .alert("提示", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
                Button("知道了") { store.notice = nil }
            } message: { Text(store.notice ?? "") }
    }
}

struct WindowTools: View {
    @ObservedObject private var theme = PerchTheme.shared
    let store: Store
    let fit: WindowToolbarFit
    let scope: WindowScope
    private let chatPage: Bool
    private let aiVisible: Bool
    private let pinned: Bool
    private let canClearCookies: Bool
    @State private var cookieTarget: (host: String, store: WKHTTPCookieStore)?
    @State private var confirmingCookies = false
    init(store: Store, fit: WindowToolbarFit, scope: WindowScope? = nil) {
        self.store = store
        self.fit = fit
        let scope = scope ?? WindowScope(store: store)
        self.scope = scope
        chatPage = scope.isChatPage; aiVisible = scope.aiVisible; pinned = scope.pinned
        let scheme = scope.selected.flatMap { store.cachedBrowser(for: $0) }?.webView.url?.scheme?.lowercased()
        canClearCookies = scheme == "http" || scheme == "https"
    }
    private func menuButton(_ title: String, icon: String, detail: String? = nil, action: @escaping () -> Void) -> some View {
        PerchDropdownRow(action: action) {
            HStack(spacing: 8) {
                Group {
                    if let image = InternalPage.navigationImage(icon) {
                        Image(nsImage: image).resizable().frame(width: 15, height: 15)
                    }
                }.frame(width: 16, height: 16).foregroundStyle(Style.muted).accessibilityHidden(true)
                Text(title)
                if let detail {
                    Spacer(minLength: 8)
                    Text(detail).font(.system(size: 10, design: .monospaced)).foregroundStyle(Style.muted)
                }
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
    }
    private func menuGroup<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 10)).foregroundStyle(Style.muted)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
    }
    var body: some View {
        HStack(spacing: 3) {
            if fit.ai && !chatPage {
                ToolbarIconButton(kind: .ai, label: "AI 聊天", active: aiVisible) {
                    scope.setAIVisible(!scope.aiVisible)
                }
            }
            if fit.pin {
                ToolbarIconButton(kind: pinned ? .pinned : .pin, label: "窗口置顶", active: pinned) {
                    scope.togglePin()
                }
            }
            if fit.downloads { DownloadToolbarButton(downloads: store.downloads) { store.openDownloads(groupID: scope.groupID) } }
            PerchPopupButton(maxHeight: 350, circularFeedback: true, trigger: {
                ToolbarIcon(kind: .more).frame(width: 28, height: 28)
            }) { dismiss in
                VStack(alignment: .leading, spacing: 4) {
                    menuGroup("浏览") {
                        menuButton("回到首页", icon: "home") { dismiss(); store.goHome(tabID: scope.pageID) }
                        menuButton("书签管理", icon: "bookmarks") { dismiss(); store.openBookmarks(groupID: scope.groupID) }
                        menuButton("历史记录", icon: "history") { dismiss(); store.openHistory(groupID: scope.groupID) }
                        menuButton("下载记录", icon: "download") { dismiss(); store.openDownloads(groupID: scope.groupID) }
                        menuButton("密码管理", icon: "passwords") { dismiss(); store.openSettings(.passwords, groupID: scope.groupID) }
                    }
                    Divider().opacity(0.65)
                    menuGroup("当前网站") {
                        menuButton("清除当前网站的 Cookie…", icon: "cookie") {
                            dismiss()
                            guard let id = scope.selected, let browser = store.cachedBrowser(for: id), let url = browser.webView.url,
                                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host else { return }
                            cookieTarget = (host, browser.webView.configuration.websiteDataStore.httpCookieStore)
                            confirmingCookies = true
                        }.disabled(!canClearCookies)
                    }
                    Divider().opacity(0.65)
                    menuGroup("应用") {
                        menuButton("设置", icon: "settings") { dismiss(); store.openSettings(groupID: scope.groupID) }
                        menuButton("关于 Perch", icon: "about", detail: UpdateCheck.currentVersion) {
                            dismiss(); store.openSettings(.about, groupID: scope.groupID)
                        }
                        menuButton("退出 Perch", icon: "exit") { dismiss(); NSApp.terminate(nil) }
                    }
                }.padding(6).frame(width: 229)
            }.fixedSize().accessibilityLabel("更多")
                .toolbarHint("更多")
        }
        .alert("清除当前网站的 Cookie？", isPresented: $confirmingCookies) {
            Button("取消", role: .cancel) { cookieTarget = nil }
            Button("清除", role: .destructive) {
                guard let target = cookieTarget else { return }
                cookieTarget = nil
                Task { @MainActor in
                    let count = await WebsiteCookies.clear(host: target.host, store: target.store)
                    store.notice = count == 0 ? "此网站没有可清除的 Cookie。" : "已清除 \(count) 个 Cookie，请刷新网页后重新登录。"
                }
            }
        } message: {
            Text("将清除 \(cookieTarget?.host ?? "") 及共享给它的 Cookie。相同域名的其他端口或子域名可能同时退出登录；缓存和本地存储不受影响。")
        }
    }
}

struct SidebarResizeHandle: NSViewRepresentable {
    var changed: (CGFloat) -> Void
    var ended: () -> Void
    func makeNSView(context: Context) -> ResizeView { ResizeView() }
    func updateNSView(_ view: ResizeView, context: Context) {
        view.changed = changed; view.ended = ended
    }
    final class ResizeView: NSView {
        override var isFlipped: Bool { true }
        var changed: ((CGFloat) -> Void)?
        var ended: (() -> Void)?
        private var tracking: NSTrackingArea?
        private var resizeCursorActive = false
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            tracking = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited],
                                      owner: self)
            addTrackingArea(tracking!)
            window?.invalidateCursorRects(for: self)
            DispatchQueue.main.async { [weak self] in self?.syncCursor() }
        }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { clearResizeCursor() }
            super.viewWillMove(toWindow: newWindow)
        }
        override func cursorUpdate(with event: NSEvent) { syncCursor(at: event.locationInWindow) }
        override func mouseEntered(with event: NSEvent) { syncCursor(at: event.locationInWindow) }
        override func mouseExited(with event: NSEvent) { clearResizeCursor() }
        private func syncCursor(at windowPoint: NSPoint? = nil) {
            guard let window else { clearResizeCursor(); return }
            let point = convert(windowPoint ?? window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.intersection(visibleRect).contains(point) {
                resizeCursorActive = true
                NSCursor.resizeLeftRight.set()
            } else {
                clearResizeCursor()
            }
        }
        private func clearResizeCursor() {
            guard resizeCursorActive else { return }
            resizeCursorActive = false
            NSCursor.arrow.set()
        }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let start = event.locationInWindow.x
            NSCursor.resizeLeftRight.push()
            defer {
                NSCursor.pop()
                syncCursor()
                ended?()
                window.invalidateCursorRects(for: self)
            }
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                changed?(next.locationInWindow.x - start)
                if next.type == .leftMouseUp { break }
            }
        }
    }
}

final class RootHostingView<Content: View>: NSHostingView<Content> {
    private func acceptsLocalHTML(_ info: NSDraggingInfo) -> Bool {
        guard (window as? Panel)?.browserScope != nil,
              LocalHTMLDrop.accepts(info) else { return false }
        let point = superview?.convert(info.draggingLocation, from: nil) ?? info.draggingLocation
        var target = hitTest(point)
        while let view = target, view !== self {
            if view is WKWebView { return view is HomePageWebView }
            target = view.superview
        }
        return target != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepted = acceptsLocalHTML(sender)
        (window as? Panel)?.showLocalHTMLDropHint(accepted)
        return accepted ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        (window as? Panel)?.showLocalHTMLDropHint(false)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { acceptsLocalHTML(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsLocalHTML(sender) else { return false }
        return (window as? Panel)?.openLocalHTMLDrop(sender) ?? false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        resizeHandle(in: self, rootPoint: point) ?? super.hitTest(point)
    }
    private func resizeHandle(in view: NSView, rootPoint: NSPoint) -> SidebarResizeHandle.ResizeView? {
        for child in view.subviews.reversed() where !child.isHidden && child.alphaValue > 0 {
            let local = child.convert(rootPoint, from: self)
            guard child.bounds.contains(local) else { continue }
            if let handle = child as? SidebarResizeHandle.ResizeView { return handle }
            if let handle = resizeHandle(in: child, rootPoint: rootPoint) { return handle }
        }
        return nil
    }
}

extension RootView {
    init(store: Store) {
        self.init(store: store, scope: WindowScope(store: store))
    }
}

struct RootView: View {
    @ObservedObject private var theme = PerchTheme.shared
    @ObservedObject var store: Store
    let scope: WindowScope
    @AppStorage(LayoutPreference.sidebarHidden.rawValue) private var sidebarCollapsed = false
    @AppStorage(LayoutPreference.sidebarWidth.rawValue) private var sidebarWidth = 199.0
    @State private var dragWidth: Double?
    @State private var liveSidebarWidth: Double?
    @AppStorage(LayoutPreference.aiSidebarWidth.rawValue) private var aiWidth = 320.0
    @State private var aiDragWidth: Double?
    private var ownsWindowPresentation: Bool {
        (NSApp.keyWindow as? Panel)?.browserScope?.groupID == scope.groupID
    }
    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let sidebarAvailable = geometry.size.width
                let tabSidebarWidth = min(sidebarAvailable, liveSidebarWidth ??
                    (sidebarCollapsed ? 48 : Self.sidebarSize(sidebarWidth, available: sidebarAvailable)))
                let compactTabs = sidebarCollapsed || sidebarAvailable < 145
                let dividerWidth = min(1, sidebarAvailable - tabSidebarWidth)
                let remainingWidth = sidebarAvailable - tabSidebarWidth - dividerWidth
                let showsAI = scope.aiVisible && !scope.isChatPage
                let preferredAIWidth = showsAI ? aiSize(sidebarAvailable) : 0
                let aiPanelWidth = showsAI ? min(remainingWidth, preferredAIWidth) : 0
                let topBarHeight = Self.topBarHeight(chat: scope.isChatPage)
                let tabRows = scope.rows
                let immediateTabLayout = store.tabLayoutIsImmediate(in: scope.groupID, rows: tabRows)
                let tabHeight = CGFloat(tabRows.count) * TabSelectionRow.rowHeight
                HStack(spacing: 0) {
                    TabSidebar(store: store, scope: scope, compact: compactTabs, expansion: compactTabs ? 0 : 1,
                               contentHeight: tabHeight, targetContentHeight: tabHeight, usesTargetHeight: immediateTabLayout)
                        .animation(immediateTabLayout || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil :
                            .easeInOut(duration: TabListContainer.groupAnimationDuration), value: tabHeight)
                        .transaction { transaction in
                            if immediateTabLayout {
                                transaction.animation = nil
                                transaction.disablesAnimations = true
                            }
                        }
                        .frame(width: tabSidebarWidth)
                        .clipped()
                    SidebarResizeHandle(changed: { translation in
                                if dragWidth == nil {
                                    dragWidth = sidebarCollapsed ? 48 : Self.sidebarSize(sidebarWidth, available: sidebarAvailable)
                                }
                                let width = Self.sidebarDragSize(dragWidth! + translation, available: sidebarAvailable)
                                liveSidebarWidth = width
                                sidebarCollapsed = width < 110
                                if width >= 145 { sidebarWidth = width }
                            }, ended: {
                                if let width = liveSidebarWidth, !sidebarCollapsed {
                                    sidebarWidth = Self.sidebarSize(width, available: sidebarAvailable)
                                }
                                withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.18)) {
                                    liveSidebarWidth = nil
                                }
                                dragWidth = nil
                            })
                        .frame(width: 7, height: max(0, geometry.size.height - topBarHeight - Style.chromeRadius))
                        .padding(.top, topBarHeight + Style.chromeRadius)
                        .padding(.horizontal, -3)
                        .frame(width: dividerWidth)
                        .allowsHitTesting(dividerWidth > 0)
                        .accessibilityLabel("侧栏宽度")
                        .accessibilityAdjustableAction { direction in
                            let width = Self.sidebarDragSize((sidebarCollapsed ? 48 : sidebarWidth) +
                                (direction == .increment ? 20 : -20), available: sidebarAvailable)
                            sidebarCollapsed = width < 145
                            if direction == .increment && sidebarCollapsed {
                                sidebarCollapsed = false; sidebarWidth = 145
                            } else if !sidebarCollapsed { sidebarWidth = width }
                        }
                    TabContentsWithSidebarInset(store: store, scope: scope, sidebarWidth: tabSidebarWidth)
                        .frame(width: remainingWidth - aiPanelWidth, height: geometry.size.height, alignment: .topLeading)
                        .clipped()
                    if showsAI { HStack(spacing: 0) {
                        SidebarResizeHandle(changed: { translation in
                            if aiDragWidth == nil { aiDragWidth = aiSize(geometry.size.width) }
                            aiWidth = min(max(aiDragWidth! - translation, 260), 480)
                        }, ended: { aiDragWidth = nil })
                            .frame(width: 7).padding(.horizontal, -3.5)
                            .accessibilityLabel("AI 侧栏宽度")
                        AIChatSidebar(store: store, ai: store.ai, sourceTabID: scope.selected, joinedPage: remainingWidth - aiPanelWidth > 1) {
                            scope.setAIVisible(false)
                        }
                            .id(store.chatOwner(for: scope.selected))
                            .frame(width: preferredAIWidth)
                    }.frame(width: aiPanelWidth, alignment: .leading)
                        .clipped()
                        .contentShape(.interaction, Rectangle())
                        .transition(.move(edge: .trailing))
                    }
                }.frame(width: sidebarAvailable, alignment: .leading)
                .background {
                    VStack(spacing: 0) {
                        Style.paper.frame(height: topBarHeight)
                        Style.windowBody
                    }.allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        let inset = WindowControls.leadingInset(sidebarAvailable)
                        WindowControls().frame(width: min(64, max(0, sidebarAvailable - inset)), height: 28)
                            .offset(x: inset, y: 8)
                        if sidebarAvailable >= 120 {
                            Button { sidebarCollapsed.toggle() } label: {
                                Image(systemName: "sidebar.left")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(Color.gray)
                            .toolbarHint(sidebarCollapsed ? "展开侧栏" : "折叠侧栏")
                            .toolbarHints()
                            .accessibilityLabel("切换侧栏")
                            .offset(x: 84, y: 6)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }.animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.22),
                            value: sidebarCollapsed)
                    .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.22),
                               value: scope.aiVisible)
                    .transaction {
                        if liveSidebarWidth != nil || aiDragWidth != nil { $0.animation = nil; $0.disablesAnimations = true }
                    }
            }
        }
        .buttonStyle(.plain).foregroundStyle(Style.ink).tint(Style.accent).preferredColorScheme(.light)
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if ownsWindowPresentation, store.confirmingUpdate, let release = store.availableUpdate {
                UpdateConfirmationDialog(release: release, interruptsAI: store.ai.hasRunningConversation,
                    interruptsDownloads: store.downloads.hasUnfinishedTransfers,
                    cancel: { store.cancelUpdateConfirmation() },
                    confirm: { store.confirmUpdateInstall() })
                    .transition(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .identity : .opacity)
            }
        }
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.16),
                   value: store.confirmingUpdate)
        .sheet(isPresented: Binding(get: { ownsWindowPresentation && store.adding },
                                    set: { if !$0 && ownsWindowPresentation { store.adding = false } })) { AddSite(store: store) }
        .sheet(item: Binding(get: { store.pendingPasswordGroupID == scope.groupID ? store.pendingPassword : nil },
                             set: { if store.pendingPasswordGroupID == scope.groupID { store.pendingPassword = $0 } })) {
            candidate in PasswordPrompt(store: store, candidate: candidate)
        }
        .alert("提示", isPresented: Binding(get: { ownsWindowPresentation && store.notice != nil && !store.adding },
                                          set: { if !$0 && ownsWindowPresentation { store.notice = nil } })) {
            Button("知道了") { store.notice = nil }
        } message: { Text(store.notice ?? "") }

    }

    static func sidebarSize(_ width: Double, available: Double) -> Double {
        min(max(width.isFinite ? width : 199, 145), min(360, available))
    }
    static func controlsInset(_ sidebarWidth: Double) -> Double {
        max(0, 109 - sidebarWidth)
    }
    static func topBarHeight(chat: Bool) -> CGFloat {
        44
    }
    private func aiSize(_ available: Double) -> Double {
        min(max(aiWidth.isFinite ? aiWidth : 320, 260), min(480, max(260, available - (sidebarCollapsed ? 48 : 145) - 240)))
    }
    static func sidebarDragSize(_ width: Double, available: Double) -> Double {
        min(max(width.isFinite ? width : 199, 48), min(360, available))
    }
}

extension Notification.Name { static let focusAddress = Notification.Name("PerchFocusAddress") }

enum ScreenPlacement {
    static func nearMouse(_ point: NSPoint, size: NSSize, in bounds: NSRect) -> NSRect {
        let size = NSSize(width: min(size.width, bounds.width), height: min(size.height, bounds.height))
        let frame = NSRect(x: point.x - size.width / 2, y: point.y - size.height - 12,
                           width: size.width, height: size.height)
        return fit(frame, from: bounds, to: bounds)
    }
    static func screenIndex(for frame: NSRect, in screens: [NSRect]) -> Int? {
        screens.indices.filter { screens[$0].intersects(frame) }.max {
            let a = screens[$0].intersection(frame), b = screens[$1].intersection(frame)
            return a.width * a.height < b.width * b.height
        }
    }
    static func fit(_ frame: NSRect, from source: NSRect, to target: NSRect) -> NSRect {
        guard target.width > 0, target.height > 0 else { return frame }
        var result = frame
        if source != target, source.width > 0, source.height > 0 {
            result = NSRect(x: target.minX + (frame.minX - source.minX) / source.width * target.width,
                            y: target.minY + (frame.minY - source.minY) / source.height * target.height,
                            width: min(1, frame.width / source.width) * target.width,
                            height: min(1, frame.height / source.height) * target.height)
        }
        if result.width > target.width || result.height > target.height { return target }
        result.origin.x = max(target.minX, min(result.minX, target.maxX - result.width))
        result.origin.y = max(target.minY, min(result.minY, target.maxY - result.height))
        return result
    }
}

final class Panel: NSPanel {
    private(set) var browserScope: WindowScope?
    @MainActor static func browserWindow(scope: WindowScope, title: String) -> Panel {
        let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 850, height: 660),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        panel.title = title
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.minSize = WindowToolbarFit.minimumWindowSize
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
        panel.browserScope = scope
        panel.contentView = RootHostingView(rootView: RootView(store: scope.store, scope: scope))
        panel.contentView?.registerForDraggedTypes([.fileURL])
        panel.bindTabFocus(to: scope.store, scope: scope)
        return panel
    }
    private var localHTMLDropHint: LocalHTMLDropOverlay?

    func showLocalHTMLDropHint(_ visible: Bool) {
        if !visible {
            localHTMLDropHint?.removeFromSuperview()
            localHTMLDropHint = nil
            return
        }
        guard localHTMLDropHint?.superview == nil,
              let contentView, let frameView = contentView.superview else { return }
        let overlay = LocalHTMLDropOverlay()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        // 提示与 SwiftUI 内容并列，避免在原生 WebView 重排时被盖住。
        frameView.addSubview(overlay, positioned: .above, relativeTo: contentView)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: contentView.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
        localHTMLDropHint = overlay
    }

    func openLocalHTMLDrop(_ info: NSDraggingInfo) -> Bool {
        showLocalHTMLDropHint(false)
        guard let scope = browserScope, info.draggingSourceOperationMask.contains(.copy) else { return false }
        let files = LocalHTMLDrop.files(from: info.draggingPasteboard)
        guard !files.isEmpty else { return false }
        scope.store.openLocalHTMLFiles(files, in: scope)
        return true
    }

    private weak var relocatedSheet: NSWindow?
    private var sheetDismissalFrame: NSRect?
    private var consumedAddressClick = false
    var onWindowControl: (() -> Void)?
    private(set) var placement: (frame: NSRect, bounds: NSRect)?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel:
            onWindowControl?()
        default: break
        }
        if event.type == .leftMouseDown {
            consumedAddressClick = false
            if attachedSheet == nil, event.clickCount == 1,
               event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
               let content = contentView,
               let field = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
                    as? AddressTextField.Field,
               field.selectsAddressOnClick, field.currentEditor() == nil {
                // AppKit can start field editing before NSTextField receives mouseDown.
                // Handle the first click before it starts tracking a caret position.
                cancelPendingFieldSelection()
                field.selectText(nil)
                if field.currentEditor() is NSTextView {
                    field.applyPreferredSelection()
                    consumedAddressClick = true
                    return
                }
            }
        } else if consumedAddressClick {
            if event.type == .leftMouseUp { consumedAddressClick = false; return }
            if event.type == .leftMouseDragged { return }
        }
        super.sendEvent(event)
    }

    func recordPlacement(in bounds: NSRect) {
        placement = (frame, bounds)
    }

    func setPlacement(_ rect: NSRect, display: Bool) {
        if rect != frame, let attachedSheet { relocatedSheet = attachedSheet }
        setFrame(rect, display: display)
    }

    func fitToScreen(_ screen: NSScreen, near point: NSPoint? = nil) {
        let bounds = screen.visibleFrame
        let source = placement?.bounds ?? self.screen?.visibleFrame ?? bounds
        let previous = source == bounds ? frame : placement?.frame ?? frame
        let mapped = ScreenPlacement.fit(previous, from: source, to: bounds)
        let fitted = point.map { ScreenPlacement.nearMouse($0, size: mapped.size, in: bounds) } ?? mapped
        let minimum = WindowToolbarFit.minimumWindowSize
        minSize = NSSize(width: min(minimum.width, bounds.width), height: min(minimum.height, bounds.height))
        maxSize = bounds.size
        if frame != fitted { setPlacement(fitted, display: true) }
        recordPlacement(in: bounds)
    }

    func anchorBelow(_ button: NSStatusBarButton?) {
        guard let button, let window = button.window else { return }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        setFrameOrigin(NSPoint(x: rect.maxX - frame.width, y: rect.minY - frame.height - 6))
    }

    override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
        let previous = sheetDismissalFrame
        if sheetWindow === relocatedSheet {
            sheetDismissalFrame = frame
            relocatedSheet = nil
        }
        defer { sheetDismissalFrame = previous }
        super.endSheet(sheetWindow, returnCode: returnCode)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // A tall sheet remembers the old parent origin. Constrain its dismissal
        // animation before it moves, only when placement changed while attached.
        sheetDismissalFrame ?? super.constrainFrameRect(frameRect, to: screen)
    }

    private final class FocusSnapshot {
        weak var responder: NSView?
        weak var field: NSTextField?
        let fieldIdentifier: NSUserInterfaceItemIdentifier?
        let selection: NSRange?
        let text: String?
        init(_ responder: NSView) {
            self.responder = responder
            if let editor = responder as? NSTextView {
                field = editor.isFieldEditor ? editor.delegate as? NSTextField : nil
                fieldIdentifier = field?.identifier
                selection = editor.selectedRange()
                text = editor.string
            } else {
                field = nil
                fieldIdentifier = nil
                selection = nil
                text = nil
            }
        }
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    private(set) var isHiding = false
    private var transition = 0
    private var focusedBeforeStatusClick = false
    private var tabFocus: [UUID: FocusSnapshot] = [:]
    private var selectedTab: UUID?
    private var restoringTabFocus = false
    private var pendingFieldSelection: (UUID, NSUserInterfaceItemIdentifier, NSRange, String)?
    var statusItemPressed: (() -> Bool)?

    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        var ancestor = responder as? NSView
        while let view = ancestor {
            if let page = view as? WebPageContainer, page.blocksPageInput { return false }
            ancestor = view.superview
        }
        if !restoringTabFocus, responder !== firstResponder, firstResponder is NSView {
            captureFocus(for: selectedTab)
        }
        return super.makeFirstResponder(responder)
    }

    private var scopedFocus: AnyCancellable?
    func bindTabFocus(to store: Store, scope: WindowScope? = nil) {
        let scope = scope ?? WindowScope(store: store)
        selectedTab = scope.selected
        let selectionChanged: (UUID?, UUID?) -> Void = { [weak self] old, new in
            self?.captureFocus(for: old)
            self?.selectedTab = new
            self?.pendingFieldSelection = nil
            guard let new else { return }
            DispatchQueue.main.async {
                guard self?.selectedTab == new else { return }
                self?.restoreFocus(for: new)
            }
        }
        if let groupID = scope.groupID {
            scopedFocus = store.$tabGroups.map { groups in groups.first { $0.id == groupID }?.selectedTabID }
                .removeDuplicates().sink { [weak self] next in
                    guard let self, self.selectedTab != next else { return }
                    selectionChanged(self.selectedTab, next)
                }
        } else {
            store.prepareTabSelection = { [weak self, weak store] in self?.captureFocus(for: store?.selected) }
            store.prepareNavigation = { [weak self] in self?.endAddressEditing() }
            store.selectionChanged = selectionChanged
        }
    }

    func prepareForTabSelection() { captureFocus(for: selectedTab) }

    private func captureFocus(for tab: UUID?) {
        guard let tab, let view = firstResponder as? NSView, view.window === self else { return }
        // The neutral tab root is a transition target, not a user's saved editing position.
        if view is ChatContentContainer { return }
        // NSTextField is a transient responder while AppKit attaches its actual field editor.
        if view is NSTextField { return }
        if let editor = view as? NSTextView, editor.isFieldEditor, !(editor.delegate is NSTextField) { return }
        if let editor = view as? NSTextView, let nativeField = editor.delegate as? NSTextField,
           let field = nativeField as? AddressTextField.Field,
           field.ownerTab != tab { return }
        if let pending = pendingFieldSelection, pending.0 == tab,
           let editor = view as? NSTextView, (editor.delegate as? NSTextField)?.identifier == pending.1 { return }
        var ancestor: NSView? = view
        while let current = ancestor {
            if current is TabTable { return }
            if let home = current as? HomePageWebView, home.controller?.tabID != tab { return }
            ancestor = current.superview
        }
        tabFocus[tab] = FocusSnapshot(view)
    }

    func restoreCurrentTabFocus() {
        if let selectedTab { restoreFocus(for: selectedTab) }
    }

    func restorePendingSelection(for field: NSTextField) {
        guard let (tab, identifier, range, text) = pendingFieldSelection, tab == selectedTab,
              field.identifier == identifier, let editor = field.currentEditor() as? NSTextView,
              editor.string == text else { return }
        pendingFieldSelection = nil
        let location = min(range.location, editor.string.utf16.count)
        editor.setSelectedRange(NSRange(location: location, length: min(range.length, editor.string.utf16.count - location)))
    }

    func cancelPendingFieldSelection() { pendingFieldSelection = nil }

    func endAddressEditing() {
        restoringTabFocus = true
        defer { restoringTabFocus = false }
        makeFirstResponder(nil)
        if let selectedTab { tabFocus[selectedTab] = nil }
        pendingFieldSelection = nil
    }

    private func field(with identifier: NSUserInterfaceItemIdentifier, tab: UUID, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.identifier == identifier,
           (field as? AddressTextField.Field).map({ $0.ownerTab == tab }) ?? true { return field }
        return view.subviews.lazy.compactMap { self.field(with: identifier, tab: tab, in: $0) }.first
    }

    private func restoreFocus(for tab: UUID) {
        guard tab == selectedTab, let snapshot = tabFocus[tab] else { return }
        let target: NSView?
        if let identifier = snapshot.fieldIdentifier, let contentView {
            target = field(with: identifier, tab: tab, in: contentView)
        } else if let field = snapshot.field, field.window === self {
            target = field
        } else if let responder = snapshot.responder, responder.window === self {
            target = responder
        } else {
            tabFocus[tab] = nil
            return
        }
        guard let target, !target.isHiddenOrHasHiddenAncestor else { return }
        restoringTabFocus = true
        defer { restoringTabFocus = false }
        let fieldEditor = (target as? NSTextField)?.currentEditor()
        if target !== firstResponder && (fieldEditor == nil || fieldEditor !== firstResponder) {
            guard makeFirstResponder(target) else { return }
        }
        var ancestor: NSView? = target
        while let view = ancestor {
            if let home = view as? HomePageWebView { home.controller?.restoreFocus(); break }
            ancestor = view.superview
        }
        guard let range = snapshot.selection,
              let editor = ((target as? NSTextField)?.currentEditor() as? NSTextView) ?? target as? NSTextView else { return }
        if let identifier = snapshot.fieldIdentifier, let text = snapshot.text, editor.string != text {
            pendingFieldSelection = (tab, identifier, range, text)
        } else {
            pendingFieldSelection = nil
        }
        let location = min(range.location, editor.string.utf16.count)
        editor.setSelectedRange(NSRange(location: location,
                                        length: min(range.length, editor.string.utf16.count - location)))
    }

    func restorePlacement(from defaults: UserDefaults = .standard) -> Bool {
        // AppKit frame autosave can relocate to the current main screen; retain global coordinates.
        placement = nil
        guard let raw = defaults.string(forKey: LayoutPreference.windowFrame.rawValue) else { return false }
        let frame = NSRectFromString(raw)
        guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.width > 0, frame.height > 0 else { return false }
        setPlacement(frame, display: false)
        if let rawBounds = defaults.string(forKey: LayoutPreference.windowScreenBounds.rawValue) {
            let bounds = NSRectFromString(rawBounds)
            if [bounds.minX, bounds.minY, bounds.width, bounds.height].allSatisfy(\.isFinite),
               bounds.width > 0, bounds.height > 0 {
                placement = (frame, bounds)
            }
        }
        return true
    }

    func savePlacement(to defaults: UserDefaults = .standard) {
        guard !styleMask.contains(.fullScreen) else { return }
        defaults.set(NSStringFromRect(frame), forKey: LayoutPreference.windowFrame.rawValue)
        if let bounds = placement?.bounds ?? screen?.visibleFrame {
            recordPlacement(in: bounds)
            defaults.set(NSStringFromRect(bounds), forKey: LayoutPreference.windowScreenBounds.rawValue)
        } else {
            defaults.removeObject(forKey: LayoutPreference.windowScreenBounds.rawValue)
        }
    }

    override func becomeKey() {
        super.becomeKey()
        focusedBeforeStatusClick = true
    }

    override func resignKey() {
        super.resignKey()
        if attachedSheet == nil { recordStatusFocusLoss() }
    }

    func recordStatusFocusLoss() {
        recordFocusLoss(statusItemPress: statusItemPressed?() ?? false)
    }

    func recordFocusLoss(statusItemPress: Bool) {
        // The menu bar may take key/active status before delivering the button action.
        if !statusItemPress { focusedBeforeStatusClick = false }
    }

    func shouldHideForStatusClick() -> Bool {
        isVisible && !isHiding && focusedBeforeStatusClick
    }

    func focusWindow(recordControl: Bool = true) {
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
        focusedBeforeStatusClick = true
        if recordControl { onWindowControl?() }
    }

    func showAnimated(recordControl: Bool = true) {
        transition += 1
        isHiding = false
        ignoresMouseEvents = false
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !isVisible || alphaValue <= 0 { alphaValue = reduce ? 1 : 0 }
        focusWindow(recordControl: recordControl)
        guard !reduce else { alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    func hideAnimated() {
        guard isVisible, !isHiding else { return }
        focusedBeforeStatusClick = false
        transition += 1
        let token = transition
        isHiding = true
        ignoresMouseEvents = true
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduce ? 0 : 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.transition == token else { return }
            self.orderOut(nil)
            self.alphaValue = 1
            self.ignoresMouseEvents = false
            self.isHiding = false
        })
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let store: Store
    private let workspaceMenu = NSMenu(title: "分组")
    init(store: Store) { self.store = store; super.init() }
    override convenience init() { self.init(store: Store()) }
    var statusItem: NSStatusItem!
    var statusItems: [UUID: NSStatusItem] = [:]
    var detachedWindows: [UUID: DetachedGroupWindowController] = [:]
    private var lastControlledGroupID: UUID? {
        get { store.defaults.string(forKey: "lastControlledGroupID").flatMap(UUID.init(uuidString:)) }
        set { store.defaults.set(newValue?.uuidString, forKey: "lastControlledGroupID") }
    }
    private var keyDetached: DetachedGroupWindowController? {
        guard let key = NSApp.keyWindow else { return nil }
        return detachedWindows.values.first { $0.window === key }
    }
    private var statusSubscriptions: Set<AnyCancellable> = []
    private var statusMenuWorkspaceID: UUID?
    private var statusMenuOwnerItem: NSStatusItem?
    private var anchorStatusItem: NSStatusItem?
    var panel: Panel!
    let hotkeys = Hotkeys()
    private var hasWindowPlacement = false
    private var fittingScreen = false
    private var menuScreen: NSScreen?
    private var pendingPlacementRestore = false
    private var pendingOpenURLs: [URL] = []

    private static func statusImage() -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: "rectangle.topthird.inset.filled",
                                   accessibilityDescription: "Perch 菜单栏浏览器"),
              let regular = symbol.withSymbolConfiguration(.init(pointSize: 18, weight: .semibold)),
              let thicker = symbol.withSymbolConfiguration(.init(pointSize: 18, weight: .bold)) else { return nil }
        let image = NSImage(size: regular.size, flipped: false) { bounds in
            regular.draw(in: bounds)
            NSGraphicsContext.saveGraphicsState()
            let edges = NSBezierPath(rect: NSRect(x: 0, y: 0, width: bounds.width, height: 4))
            edges.appendRect(NSRect(x: 0, y: bounds.height - 4, width: bounds.width, height: 4))
            edges.addClip()
            thicker.draw(in: bounds)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Perch 菜单栏浏览器"
        return image
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyDockVisibility(store.settings.showInDock)
        store.applyDockVisibility = { [weak self] show in self?.applyDockVisibility(show) }
        installMenu()
        panel = Panel.browserWindow(scope: WindowScope(store: store), title: "Perch")
        hasWindowPlacement = panel.restorePlacement(from: store.defaults)
        panel.delegate = self
        installStatusItems()
        NotificationCenter.default.addObserver(self, selector: #selector(screenConfigurationChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        store.changeWindow = { [weak self] in self?.updateWindowLevel() }
        store.restoreWindowPlacement = { [weak self] in self?.restoreImportedPlacement() }
        store.hideWindow = { [weak self] in self?.panel.hideAnimated() }
        store.applyHotkeys = { [weak self] settings in try self?.hotkeys.apply(settings) }
        store.shortcutRecording = { [weak self] recording in
            guard let self else { return }
            do {
                if recording { self.hotkeys.suspend() }
                else { try self.hotkeys.apply(self.store.settings) }
            } catch { self.store.notice = error.localizedDescription }
        }
        hotkeys.action = { [weak self] id in self?.handleWindowShortcut(id) }
        do { try hotkeys.apply(store.settings) }
        catch { store.notice = error.localizedDescription }
        if store.settings.showWindowOnLaunch { showMainWindow(recordControl: false) }
        if !pendingOpenURLs.isEmpty {
            let urls = pendingOpenURLs
            pendingOpenURLs = []
            showMainWindow(recordControl: false)
            store.openLocalHTMLFiles(urls)
        }
        // Isolated previews and self-checks must never contact GitHub or display update prompts.
        if store.defaults === UserDefaults.standard {
            store.startUpdateScheduling()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter { URLInput.localHTMLFile($0.absoluteString) != nil }
        guard !files.isEmpty else { return }
        guard panel != nil else { pendingOpenURLs.append(contentsOf: files); return }
        showMainWindow(recordControl: false)
        store.openLocalHTMLFiles(files)
    }

    @objc func openLocalHTML() {
        let chooser = NSOpenPanel()
        chooser.allowedContentTypes = [UTType.html, UTType(filenameExtension: "htm"), UTType(filenameExtension: "xhtml")].compactMap { $0 }
        chooser.allowsMultipleSelection = true
        chooser.canChooseDirectories = false
        chooser.canChooseFiles = true
        chooser.begin { [weak self] response in
            guard response == .OK, let self, !chooser.urls.isEmpty else { return }
            if !self.panel.isVisible { self.showMainWindow(recordControl: false) }
            self.store.openLocalHTMLFiles(chooser.urls)
        }
    }

    func handleWindowShortcut(_ id: UInt32, on screen: NSScreen? = nil) {
        guard (1...3).contains(id) else { return }
        let screen = screen ?? mouseScreen()
        let key = NSApp.isActive ? NSApp.keyWindow : nil
        let focused = (key?.sheetParent ?? key) as? Panel
        let activePanel = focused.flatMap { $0.isVisible && !$0.isHiding ? $0 : nil }
        let groupID: UUID?
        if let activePanel, activePanel === panel {
            groupID = nil
        } else if let focusedGroup = detachedWindows.first(where: { $0.value.panel === activePanel })?.key,
                  store.isDetached(groupID: focusedGroup) {
            groupID = focusedGroup
        } else {
            groupID = lastControlledGroupID
        }
        if let groupID, store.isDetached(groupID: groupID), let controller = detachedWindows[groupID] {
            let window = controller.panel
            window.onWindowControl?()
            if id == 2 || (id == 3 && window.shouldHideForStatusClick() &&
                          (screen == nil || window.screen?.frame == screen?.frame)) {
                if window.attachedSheet == nil { controller.hide() }
            } else {
                controller.show(on: screen, anchor: statusItems[groupID]?.button)
            }
            return
        }
        panel.onWindowControl?()
        if id == 2 {
            if panel.attachedSheet == nil { panel.hideAnimated() }
            return
        }
        if !panel.isVisible {
            store.activateMRUContext()
            syncStatusItems()
        }
        anchorStatusItem = store.activeWorkspaceID.flatMap { statusItems[$0] }
        if id == 3 { toggleWindow(on: screen) }
        else { present(on: screen) }
    }

    func installStatusItems() {
        if let panel { bindStatusItemFocus(to: panel) }
        syncStatusItems()
        syncDetachedWindows(restoring: true)
        // @Published emits during willSet; defer so the refresh reads the committed state.
        store.$workspaces.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncStatusItems() }.store(in: &statusSubscriptions)
        store.$tabGroups.map { $0.filter { $0.independentInBar && !$0.hidden } }
            .removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncDetachedWindows()
                self?.syncStatusItems()
            }.store(in: &statusSubscriptions)
        store.$tabs.receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncDetachedWindows()
                self?.refreshStatusItems()
            }.store(in: &statusSubscriptions)
        store.$selected.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshStatusItems() }.store(in: &statusSubscriptions)
        store.$icons.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshStatusItems() }.store(in: &statusSubscriptions)
        store.$settings.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshStatusItems() }.store(in: &statusSubscriptions)
        store.$activeWorkspaceID.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncStatusItems() }.store(in: &statusSubscriptions)
    }

    // Each detached group owns one separate window; the main entry stays bound to the main window.
    func syncDetachedWindows(restoring: Bool = false) {
        let valid = Set(store.tabGroups.filter { $0.independentInBar && !$0.hidden }.map(\.id))
        for (id, controller) in detachedWindows where !valid.contains(id) {
            if lastControlledGroupID == id { lastControlledGroupID = nil }
            controller.closeForRemoval()
            detachedWindows.removeValue(forKey: id)
        }
        for group in store.tabGroups where group.independentInBar && !group.hidden {
            if let existing = detachedWindows[group.id] {
                existing.updateTitle()
            } else {
                let controller = DetachedGroupWindowController(store: store, groupID: group.id)
                detachedWindows[group.id] = controller
                bindStatusItemFocus(to: controller.panel, groupID: group.id)
                // 启动只恢复分组入口；运行中主动独立显示仍会打开窗口。
                if !restoring { controller.show() }
            }
        }
    }

    private var visibleBarEntryIDs: Set<UUID> {
        var ids = Set<UUID>()
        if let active = store.activeWorkspaceID { ids.insert(active) }
        for group in store.tabGroups where !group.hidden && group.independentInBar {
            ids.insert(group.id)
        }
        return ids
    }

    private func syncStatusItems() {
        let valid = visibleBarEntryIDs
        for id in Array(statusItems.keys) where !valid.contains(id) {
            if let item = statusItems.removeValue(forKey: id) {
                NSStatusBar.system.removeStatusItem(item)
            }
        }
        if let active = store.activeWorkspaceID, valid.contains(active), statusItems[active] == nil {
            statusItems[active] = makeStatusItem()
        }
        for group in store.tabGroups where valid.contains(group.id) && group.id != store.activeWorkspaceID && statusItems[group.id] == nil {
            statusItems[group.id] = makeStatusItem()
        }
        refreshStatusItems()
    }

    private func makeStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
        return item
    }

    private func refreshStatusItems() {
        for (id, item) in statusItems {
            if let group = store.tabGroups.first(where: { $0.id == id && !$0.hidden && $0.independentInBar }),
               id != store.activeWorkspaceID {
                configureStatusItem(item, group: group)
            } else if id == store.activeWorkspaceID {
                let tab = store.tabs.first { $0.id == store.selected } ?? store.activeTab(in: store.activeWorkspace ?? Workspace())
                item.button?.image = BarIconRenderer.image(for: tab, mode: store.settings.mainBarIconMode,
                    symbol: store.settings.mainBarIconSymbol, defaults: store.defaults)
                item.button?.imagePosition = .imageOnly
                item.button?.imageScaling = .scaleProportionallyDown
                let workspaceName = "Perch"
                let title = tab.flatMap { $0.displayTitle.isEmpty ? nil : $0.displayTitle } ?? "没有打开的标签页"
                item.button?.toolTip = "\(workspaceName) · \(title)"
                item.button?.setAccessibilityLabel("\(workspaceName)，\(title)")
            }
        }
        if let active = store.activeWorkspaceID.flatMap({ statusItems[$0] }) {
            statusItem = active
        } else if statusItem == nil, let first = statusItems.values.first {
            statusItem = first
        }
    }

    private func configureStatusItem(_ item: NSStatusItem, group: TabGroup) {
        let tab = store.activeTab(forTabGroup: group.id)
        item.button?.image = BarIconRenderer.image(for: tab, mode: store.barIconMode(for: group),
                                                  symbol: group.barIconSymbol, defaults: store.defaults)
        item.button?.imagePosition = .imageOnly
        item.button?.imageScaling = .scaleProportionallyDown
        let name = group.name.isEmpty ? "未命名分组" : group.name
        let title = tab.flatMap { $0.displayTitle.isEmpty ? nil : $0.displayTitle } ?? "没有打开的标签页"
        item.button?.toolTip = "\(name) · \(title)"
        item.button?.setAccessibilityLabel("\(name)，\(title)")
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard statusMenuOwnerItem == nil,
              let entry = statusItems.first(where: { $0.value.button === sender }) else { return }
        let entryID = entry.key
        let clickedScreen = mouseScreen()
        if NSApp.currentEvent?.type == .rightMouseUp {
            statusMenuWorkspaceID = entryID
            statusMenuOwnerItem = entry.value
            menuScreen = clickedScreen
            entry.value.menu = makeStatusMenu(workspaceID: entryID)
            entry.value.button?.performClick(nil)
            entry.value.menu = nil
            menuScreen = nil
            statusMenuWorkspaceID = nil
            statusMenuOwnerItem = nil
            return
        }
        openStatusEntry(entryID, screen: clickedScreen, item: entry.value)
    }

    private func openStatusEntry(_ id: UUID, screen: NSScreen?, item: NSStatusItem?) {
        if let controller = detachedWindows[id] {
            if controller.panel.shouldHideForStatusClick() { controller.hide() }
            else { controller.show(on: screen, anchor: item?.button) }
            return
        }
        openWorkspaceFromStatusItem(id, screen: screen, item: item)
    }

    private func openWorkspaceFromStatusItem(_ id: UUID, screen: NSScreen?, item: NSStatusItem?) {
        guard store.workspaces.contains(where: { $0.id == id }) else { return }
        if store.activeWorkspaceID == id, panel.isVisible, panel.shouldHideForStatusClick() {
            panel.hideAnimated()
            return
        }
        if store.activeWorkspaceID != id {
            store.selectWorkspace(id)
            syncStatusItems()
        } else {
            store.touchWorkspaceMRU(id)
        }
        anchorStatusItem = item
        present(on: screen)
    }

    private func applyDockVisibility(_ show: Bool) {
        NSApp.setActivationPolicy(show ? .regular : .accessory)
    }

    func installMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 Perch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let edit = NSMenuItem()
        edit.title = "编辑"
        let editMenu = NSMenu(title: "编辑")
        for (name, selector, key) in [
            ("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"),
            ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")
        ] { editMenu.addItem(withTitle: name, action: Selector(selector), keyEquivalent: key) }
        edit.submenu = editMenu
        main.addItem(edit)
        let location = NSMenuItem(title: "输入网址", action: #selector(focusAddress), keyEquivalent: "l")
        location.target = self
        appMenu.addItem(location)
        let openLocalHTML = NSMenuItem(title: "打开本地 HTML…", action: #selector(openLocalHTML), keyEquivalent: "o")
        openLocalHTML.target = self
        appMenu.addItem(openLocalHTML)
        for (title, action, key, shift) in [
            ("新建标签页", #selector(newTab), "t", false),
            ("关闭标签页", #selector(closeTab), "w", false),
            ("重新打开关闭的标签页", #selector(reopenTab), "t", true),
            ("设置…", #selector(settings), ",", false)
        ] {
            let item = appMenu.addItem(withTitle: title, action: action, keyEquivalent: shift ? key.uppercased() : key)
            item.target = self
            item.keyEquivalentModifierMask = shift ? [.command, .shift] : [.command]
        }
        let navigation = NSMenuItem(title: "浏览", action: nil, keyEquivalent: "")
        let navigationMenu = NSMenu(title: "浏览")
        for (title, action, key, modifiers) in [
            ("重新加载", #selector(reloadPage), "r", NSEvent.ModifierFlags.command),
            ("强制重新加载", #selector(reloadFromOrigin), "r", [.command, .shift]),
            ("后退", #selector(goBack), "[", .command),
            ("前进", #selector(goForward), "]", .command),
            ("收藏当前网页", #selector(bookmarkPage), "d", .command),
            ("查找", #selector(findPage), "f", .command),
            ("查找下一个", #selector(findNext), "g", .command),
            ("查找上一个", #selector(findPrevious), "g", [.command, .shift]),
            ("放大", #selector(zoomIn), "=", .command),
            ("放大", #selector(zoomIn), "+", .command),
            ("放大", #selector(zoomIn), "+", [.command, .shift]),
            ("缩小", #selector(zoomOut), "-", .command),
            ("实际大小", #selector(resetZoom), "0", .command),
            ("下一个标签页", #selector(nextTab), "\t", .control),
            ("上一个标签页", #selector(previousTab), "\t", [.control, .shift]),
            ("下一个标签页", #selector(nextTab), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .option]),
            ("上一个标签页", #selector(previousTab), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option])
        ] {
            let equivalent = modifiers.contains(.shift) ?
                (key == "\t" ? String(UnicodeScalar(NSBackTabCharacter)!) : key.uppercased()) : key
            let item = navigationMenu.addItem(withTitle: title, action: action, keyEquivalent: equivalent)
            item.target = self; item.keyEquivalentModifierMask = modifiers
        }
        for number in 1...9 {
            let item = navigationMenu.addItem(withTitle: "标签页 \(number)", action: #selector(numberedTab(_:)), keyEquivalent: "\(number)")
            item.target = self; item.tag = number
        }
        navigation.submenu = navigationMenu; main.addItem(navigation)
        workspaceMenu.delegate = self
        workspaceMenu.autoenablesItems = false
        let workspaceItem = NSMenuItem(title: "分组", action: nil, keyEquivalent: "")
        workspaceItem.submenu = workspaceMenu
        main.addItem(workspaceItem)
        rebuildWorkspaceMenu()
        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === workspaceMenu { rebuildWorkspaceMenu() }
    }

    private func rebuildWorkspaceMenu() {
        workspaceMenu.removeAllItems()
        for workspace in store.workspaces {
            let item = workspaceMenu.addItem(withTitle: workspace.name,
                                             action: #selector(selectWorkspaceFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = workspace.id.uuidString
            item.state = workspace.id == store.activeWorkspaceID ? .on : .off
            if let tab = store.activeTab(in: workspace) {
                item.image = SiteSilhouette.image(for: tab, defaults: store.defaults)
                item.showImageIfSupported()
            }
        }
        workspaceMenu.addItem(.separator())
        let newItem = workspaceMenu.addItem(withTitle: "新建分组", action: #selector(newWorkspaceFromMenu), keyEquivalent: "n")
        newItem.target = self
        newItem.keyEquivalentModifierMask = [.command, .shift]
        let splitItem = workspaceMenu.addItem(withTitle: "将当前标签页移入新分组",
                                              action: #selector(moveCurrentTabToNewWorkspaceFromMenu), keyEquivalent: "")
        splitItem.target = self
        let moveItem = workspaceMenu.addItem(withTitle: "将当前标签页移到", action: nil, keyEquivalent: "")
        let moveMenu = NSMenu(title: "将当前标签页移到")
        moveMenu.autoenablesItems = false
        for workspace in store.workspaces where workspace.id != store.activeWorkspaceID {
            let item = moveMenu.addItem(withTitle: workspace.name,
                                        action: #selector(moveCurrentTabFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = workspace.id.uuidString
        }
        moveItem.submenu = moveMenu
        moveItem.isEnabled = store.selected != nil && !moveMenu.items.isEmpty
        workspaceMenu.addItem(.separator())
        let renameItem = workspaceMenu.addItem(withTitle: "重命名当前分组…",
                                               action: #selector(renameWorkspaceFromMenu), keyEquivalent: "")
        renameItem.target = self
        let deleteItem = workspaceMenu.addItem(withTitle: "删除当前分组…",
                                               action: #selector(deleteWorkspaceFromMenu(_:)), keyEquivalent: "")
        deleteItem.target = self
        deleteItem.isEnabled = store.workspaces.count > 1
        styleDestructiveMenuItem(deleteItem)
    }

    @objc private func selectWorkspaceFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        store.selectWorkspace(id)
        syncStatusItems()
        if !panel.isVisible { show() }
    }

    @objc func newTab() {
        guard !store.adding else { return }
        let detached = keyDetached
        store.performTabShortcut(in: detached?.groupID) {
            if let detached { detached.newTab() }
            else { store.newTab() }
        }
    }
    @objc func closeTab() {
        if let detached = keyDetached {
            guard detached.selectedTabID != nil else { return }
            store.performTabShortcut(in: detached.groupID) { detached.closeTab() }
            return
        }
        guard let window = NSApp.keyWindow else { return }
        if window !== panel { window.performClose(nil); return }
        guard !store.adding else { return }
        if let id = store.selected { store.performTabShortcut(in: nil) { store.close(id) } }
    }
    @objc func reopenTab() { guard !store.adding else { return }; store.reopen(groupID: keyDetached?.groupID) }
    @objc func settings() { if !store.adding { store.openSettings(groupID: keyDetached?.groupID) } }
    @objc func focusAddress() {
        NotificationCenter.default.post(name: .focusAddress, object: keyDetached?.panel ?? panel)
    }
    private var activeBrowser: Browser? {
        if let detached = keyDetached { return detached.selectedBrowser }
        return panel?.attachedSheet == nil && !store.adding ? store.browser : nil
    }
    @objc func reloadPage() {
        if let detached = keyDetached { detached.reload(); return }
        activeBrowser?.reload()
    }
    @objc func reloadFromOrigin() {
        if let detached = keyDetached { detached.selectedBrowser?.reload(fromOrigin: true); return }
        activeBrowser?.reload(fromOrigin: true)
    }
    private var navigationBrowser: Browser? {
        if let detached = keyDetached { return detached.selectedBrowser }
        guard panel?.attachedSheet == nil, !store.adding,
              let id = store.selected else { return nil }
        return store.cachedBrowser(for: id)
    }
    @objc func goBack() {
        if let detached = keyDetached { detached.goBack(); return }
        navigationBrowser?.goBack()
    }
    @objc func goForward() {
        if let detached = keyDetached { detached.goForward(); return }
        navigationBrowser?.goForward()
    }
    @objc func bookmarkPage() {
        if let detached = keyDetached, let browser = detached.selectedBrowser, let tabID = detached.selectedTabID {
            store.editCurrentBookmark(title: browser.title, address: browser.address, tabID: tabID)
            return
        }
        if let browser = activeBrowser, let tabID = store.selected {
            store.editCurrentBookmark(title: browser.title, address: browser.address, tabID: tabID)
        }
    }
    @objc func findPage() { activeBrowser?.finding = true }
    @objc func findNext() { activeBrowser?.find() }
    @objc func findPrevious() { activeBrowser?.find(backward: true) }
    private func changePageZoom(_ step: Int) {
        if let detached = keyDetached, let tabID = detached.selectedTabID {
            store.pageZoom.change(step, key: store.zoomKey(for: tabID) ?? PageZoom.home)
            return
        }
        guard panel?.attachedSheet == nil, !store.adding, let key = store.selectedZoomKey else { return }
        store.pageZoom.change(step, key: key)
    }
    @objc func zoomIn() { changePageZoom(1) }
    @objc func zoomOut() { changePageZoom(-1) }
    @objc func resetZoom() { changePageZoom(0) }
    @objc func nextTab() {
        if let detached = keyDetached { detached.nextTab(by: 1); return }
        switchTab(by: 1)
    }
    @objc func previousTab() {
        if let detached = keyDetached { detached.nextTab(by: -1); return }
        switchTab(by: -1)
    }
    private func switchTab(by offset: Int) {
        let visible = store.activeWorkspaceTabs
        guard !store.adding, panel?.attachedSheet == nil,
              let index = visible.firstIndex(where: { $0.id == store.selected }), !visible.isEmpty else { return }
        store.activate(visible[(index + offset + visible.count) % visible.count].id, userInitiated: true)
    }
    @objc func numberedTab(_ sender: NSMenuItem) {
        let visible = store.activeWorkspaceTabs
        if let detached = keyDetached {
            detached.numberedTab(sender.tag == 9 ? store.tabs.filter { $0.groupID == detached.groupID }.count - 1 : sender.tag - 1)
            return
        }
        guard !store.adding, panel?.attachedSheet == nil, !visible.isEmpty else { return }
        let index = sender.tag == 9 ? visible.count - 1 : sender.tag - 1
        if visible.indices.contains(index) { store.activate(visible[index].id, userInitiated: true) }
    }
    @objc func toggle() {
        toggleWindow(on: mouseScreen())
    }

    private var menuTargetWorkspaceID: UUID? {
        statusMenuWorkspaceID ?? store.activeWorkspaceID
    }

    func makeStatusMenu(workspaceID: UUID? = nil) -> NSMenu {
        let entryID = workspaceID ?? store.activeWorkspaceID
        if let entryID,
           store.tabGroups.contains(where: { $0.id == entryID && !$0.hidden && $0.independentInBar }) {
            return makeTabGroupStatusMenu(groupID: entryID).alignContextMenuIcons()
        }
        return makeWorkspaceStatusMenu(workspaceID: entryID).alignContextMenuIcons()
    }

    private func makeWorkspaceStatusMenu(workspaceID: UUID?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let targetID = workspaceID ?? store.activeWorkspaceID
        let workspace = store.workspaces.first { $0.id == targetID }
        let visibleHere = panel?.isVisible == true && store.activeWorkspaceID == targetID
        @discardableResult
        func add(_ title: String, _ action: Selector?, _ symbol: String?, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            item.showImageIfSupported()
            return item
        }
        add(visibleHere ? "收起 Perch" : "打开 Perch",
            #selector(toggleFromStatusMenu), "macwindow")
        add("菜单栏图标", nil, "square.grid.2x2").submenu = makeBarIconMenu(group: nil)
        add("新建标签页", #selector(newTabFromStatusMenu), "plus", key: "t")
        add("新建分组", #selector(newWorkspaceFromMenu), "folder.badge.plus")
        add("将当前标签页移入新分组", #selector(moveCurrentTabToNewWorkspaceFromMenu), nil)
        if let workspace, workspace.id != store.activeWorkspaceID, store.selected != nil {
            add("将当前标签页移到此分组", #selector(moveCurrentTabFromMenu(_:)), nil)
        }
        menu.addItem(.separator())
        if workspace != nil {
            add("重命名分组…", #selector(renameWorkspaceFromMenu), "pencil")
            let closeItem = add("关闭分组", #selector(closeWorkspaceFromMenu(_:)), "xmark.rectangle")
            closeItem.representedObject = targetID?.uuidString
            closeItem.isEnabled = store.workspaces.count > 1
            let deleteItem = add("删除分组…", #selector(deleteWorkspaceFromMenu(_:)), "trash")
            deleteItem.isEnabled = store.workspaces.count > 1
            deleteItem.representedObject = targetID?.uuidString
            styleDestructiveMenuItem(deleteItem)
        }
        menu.addItem(.separator())
        add("下载记录", #selector(downloadsFromStatusMenu), nil)
        add("历史记录", #selector(historyFromStatusMenu), nil)
        add("设置", #selector(settingsFromStatusMenu), nil)
        menu.addItem(.separator())
        add(store.pinned ? "取消窗口置顶" : "窗口置顶", #selector(pinFromStatusMenu), nil)
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出 Perch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        quit.image = NSImage(systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil)
        quit.showImageIfSupported()
        return menu
    }

    private func makeTabGroupStatusMenu(groupID: UUID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let group = store.tabGroups.first { $0.id == groupID && !$0.hidden }
        let name = group.map { $0.name.isEmpty ? "未命名分组" : $0.name } ?? "分组"
        let windowVisible = detachedWindows[groupID]?.window.isVisible == true
        @discardableResult
        func add(_ title: String, _ action: Selector?, _ symbol: String?, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            item.showImageIfSupported()
            return item
        }
        let openItem = add(windowVisible ? "收起 \(name)" : "打开 \(name)",
                           #selector(toggleGroupFromStatusMenu(_:)), "macwindow")
        openItem.representedObject = groupID.uuidString
        let newTabItem = add("新建标签页", #selector(newTabInGroupFromStatusMenu(_:)), "plus", key: "t")
        newTabItem.representedObject = groupID.uuidString
        add("菜单栏图标", nil, "square.grid.2x2").submenu = makeBarIconMenu(group: group)
        menu.addItem(.separator())
        let renameItem = add("重命名分组…", #selector(renameTabGroupFromMenu(_:)), "pencil")
        renameItem.representedObject = groupID.uuidString
        let closeItem = add("关闭分组", #selector(closeTabGroupFromMenu(_:)), "xmark.rectangle")
        closeItem.representedObject = groupID.uuidString
        let deleteItem = add("删除分组…", #selector(deleteTabGroupFromMenu(_:)), "trash")
        deleteItem.representedObject = groupID.uuidString
        styleDestructiveMenuItem(deleteItem)
        menu.addItem(.separator())
        add("下载记录", #selector(downloadsFromStatusMenu), nil)
        add("历史记录", #selector(historyFromStatusMenu), nil)
        add("设置", #selector(settingsFromStatusMenu), nil)
        menu.addItem(.separator())
        add(group?.windowPinned == true ? "取消窗口置顶" : "窗口置顶",
            #selector(pinGroupFromStatusMenu(_:)), nil).representedObject = groupID.uuidString
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出 Perch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        quit.image = NSImage(systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil)
        quit.showImageIfSupported()
        return menu
    }

    @objc private func toggleFromStatusMenu() {
        if let target = menuTargetWorkspaceID, target != store.activeWorkspaceID,
           store.workspaces.contains(where: { $0.id == target }) {
            store.selectWorkspace(target)
            syncStatusItems()
            anchorStatusItem = statusItems[target]
            present(on: menuScreen ?? mouseScreen())
            return
        }
        if panel.isVisible { panel.hideAnimated() } else { show() }
    }

    @objc private func toggleGroupFromStatusMenu(_ sender: NSMenuItem) {
        guard let groupID = resolvedMenuGroupID(sender) else { return }
        detachedWindows[groupID]?.toggle()
    }

    private func openFromStatusMenu(_ action: () -> Void) {
        if let target = statusMenuWorkspaceID, store.workspaces.contains(where: { $0.id == target }),
           target != store.activeWorkspaceID {
            store.selectWorkspace(target)
        }
        anchorStatusItem = statusMenuWorkspaceID.flatMap { statusItems[$0] }
            ?? store.activeWorkspaceID.flatMap { statusItems[$0] } ?? statusItems.values.first
        revealAfterSelection()
        guard !store.adding, panel.attachedSheet == nil else { return }
        action()
    }

    private func revealAfterSelection() {
        if panel.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            panel.showAnimated()
        } else {
            present(on: menuScreen ?? mouseScreen())
        }
    }

    private func promptWorkspaceName(current: String, title: String) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "最多 40 个字符。"
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = current
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : String(name.prefix(40))
    }

    private func styleDestructiveMenuItem(_ item: NSMenuItem) {
        item.attributedTitle = NSAttributedString(string: item.title, attributes: [
            .foregroundColor: NSColor.systemRed,
            .font: NSFont.menuFont(ofSize: 0)
        ])
    }

    private func resolvedMenuWorkspaceID(_ sender: Any? = nil) -> UUID? {
        if let raw = (sender as? NSMenuItem)?.representedObject as? String,
           let id = UUID(uuidString: raw), store.workspaces.contains(where: { $0.id == id }) {
            return id
        }
        let target = menuTargetWorkspaceID
        return target.flatMap { id in store.workspaces.contains(where: { $0.id == id }) ? id : nil }
    }

    private func resolvedMenuGroupID(_ sender: Any? = nil) -> UUID? {
        if let raw = (sender as? NSMenuItem)?.representedObject as? String,
           let id = UUID(uuidString: raw), store.tabGroups.contains(where: { $0.id == id }) {
            return id
        }
        if let target = statusMenuWorkspaceID, store.tabGroups.contains(where: { $0.id == target && !$0.hidden }) {
            return target
        }
        return nil
    }

    @objc private func closeWorkspaceFromMenu(_ sender: NSMenuItem) {
        guard let target = resolvedMenuWorkspaceID(sender) else { return }
        store.closeWorkspace(target)
    }

    @objc private func newWorkspaceFromMenu() {
        guard !store.adding else { return }
        _ = store.createWorkspace()
        show()
    }

    @objc private func moveCurrentTabToNewWorkspaceFromMenu() {
        guard !store.adding else { return }
        if store.selected == nil { _ = store.createWorkspace() }
        else { _ = store.moveCurrentTabToNewWorkspace() }
        show()
    }

    @objc private func moveCurrentTabFromMenu(_ sender: Any?) {
        guard !store.adding, let tabID = store.selected else { return }
        let raw = (sender as? NSMenuItem)?.representedObject as? String
        guard let target = raw.flatMap(UUID.init(uuidString:)) ?? statusMenuWorkspaceID else { return }
        store.moveTab(tabID, to: target)
        show()
    }

    @objc private func renameWorkspaceFromMenu() {
        guard let target = menuTargetWorkspaceID,
              let workspace = store.workspaces.first(where: { $0.id == target }),
              let name = promptWorkspaceName(current: workspace.name, title: "重命名分组") else { return }
        store.renameWorkspace(workspace.id, name: name)
    }

    @objc private func deleteWorkspaceFromMenu(_ sender: Any? = nil) {
        guard let target = resolvedMenuWorkspaceID(sender),
              let workspace = store.workspaces.first(where: { $0.id == target }) else { return }
        guard store.workspaces.count > 1 else {
            store.notice = "至少保留一个分组。"
            return
        }
        let tabCount = store.tabs(in: workspace.id).count
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "删除分组「\(workspace.name)」？"
        alert.informativeText = tabCount > 0
            ? "其中的 \(tabCount) 个标签页会被关闭，菜单栏图标也会移除。"
            : "它的菜单栏图标会被移除。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.deleteWorkspace(workspace.id)
    }

    @objc private func newTabInGroupFromStatusMenu(_ sender: NSMenuItem) {
        guard let groupID = resolvedMenuGroupID(sender) else { return }
        if let controller = detachedWindows[groupID] {
            controller.newTab()
        } else {
            store.setTabGroupIndependent(groupID, true)
            detachedWindows[groupID]?.newTab()
        }
    }

    private func makeBarIconMenu(group: TabGroup?) -> NSMenu {
        let menu = NSMenu()
        let current = group.map { store.barIconMode(for: $0) } ?? store.settings.mainBarIconMode
        let target = group?.id.uuidString ?? ""
        for (title, mode) in [("标签页剪影", BarIconMode.silhouette), ("默认图标", .defaultIcon)] {
            let item = menu.addItem(withTitle: title, action: #selector(setGroupBarIconModeFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [target, mode.rawValue]
            item.state = current == mode ? .on : .off
        }
        let picker = menu.addItem(withTitle: "从图标库选择…", action: #selector(chooseGroupIconFromMenu(_:)), keyEquivalent: "")
        picker.target = self
        picker.representedObject = target
        picker.state = current == .fixed ? .on : .off
        return menu
    }

    @objc private func setGroupBarIconModeFromMenu(_ sender: NSMenuItem) {
        guard let args = sender.representedObject as? [String], args.count == 2,
              let mode = BarIconMode(rawValue: args[1]) else { return }
        if let groupID = UUID(uuidString: args[0]) { store.setTabGroupBarIcon(groupID, mode: mode) }
        else if args[0].isEmpty { store.setMainBarIcon(mode) }
    }

    @objc private func chooseGroupIconFromMenu(_ sender: NSMenuItem) {
        if (sender.representedObject as? String) == "" { store.chooseMainBarIcon(); return }
        guard let groupID = resolvedMenuGroupID(sender),
              let group = store.tabGroups.first(where: { $0.id == groupID }) else { return }
        let current = group.barIconMode == .fixed ? group.barIconSymbol : nil
        IconLibraryPicker.present(currentSymbol: current) { [weak self] symbol in
            self?.store.setTabGroupBarIcon(groupID, mode: .fixed, symbol: symbol)
        }
    }

    @objc private func renameTabGroupFromMenu(_ sender: NSMenuItem) {
        guard let groupID = resolvedMenuGroupID(sender),
              let group = store.tabGroups.first(where: { $0.id == groupID }),
              let name = promptWorkspaceName(current: group.name, title: "重命名分组") else { return }
        store.editTabGroup(groupID, name: name)
    }

    @objc private func closeTabGroupFromMenu(_ sender: NSMenuItem) {
        guard let groupID = resolvedMenuGroupID(sender) else { return }
        store.setTabGroupIndependent(groupID, false)
    }

    @objc private func deleteTabGroupFromMenu(_ sender: NSMenuItem) {
        guard let groupID = resolvedMenuGroupID(sender),
              let group = store.tabGroups.first(where: { $0.id == groupID }) else { return }
        let name = group.name.isEmpty ? "未命名分组" : group.name
        let tabCount = store.tabs(inGroup: groupID).count
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "删除分组「\(name)」？"
        alert.informativeText = tabCount > 0
            ? "其中的 \(tabCount) 个标签页会被关闭，菜单栏图标也会移除。"
            : "它的菜单栏图标会被移除。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.deleteTabGroup(groupID)
    }

    @objc private func newTabFromStatusMenu() { openFromStatusMenu { newTab() } }
    @objc private func downloadsFromStatusMenu() {
        if let group = statusMenuWorkspaceID.flatMap({ detachedWindows[$0] }) {
            group.show(); store.openDownloads(groupID: group.groupID)
        } else { openFromStatusMenu { store.openDownloads() } }
    }
    @objc private func historyFromStatusMenu() {
        if let group = statusMenuWorkspaceID.flatMap({ detachedWindows[$0] }) {
            group.show(); store.openHistory(groupID: group.groupID)
        } else { openFromStatusMenu { store.openHistory() } }
    }
    @objc private func settingsFromStatusMenu() {
        if let group = statusMenuWorkspaceID.flatMap({ detachedWindows[$0] }) {
            group.show(); store.openSettings(groupID: group.groupID)
        } else { openFromStatusMenu { store.openSettings() } }
    }
    @objc private func pinFromStatusMenu() { store.pinned.toggle(); updateWindowLevel() }
    @objc private func pinGroupFromStatusMenu(_ sender: NSMenuItem) {
        guard let id = resolvedMenuGroupID(sender) else { return }
        WindowScope(store: store, groupID: id).togglePin()
    }

    func toggleWindow(on target: NSScreen? = nil) {
        if let target, target.frame != currentScreen()?.frame {
            present(on: target)
            return
        }
        if panel.shouldHideForStatusClick() { panel.hideAnimated() }
        else {
            NSApp.activate(ignoringOtherApps: true)
            present(on: target)
        }
    }

    private func bindStatusItemFocus(to panel: Panel, groupID: UUID? = nil) {
        panel.onWindowControl = { [weak self] in
            guard let self, self.lastControlledGroupID != groupID else { return }
            self.lastControlledGroupID = groupID
        }
        panel.statusItemPressed = { [weak self] in
            guard NSEvent.pressedMouseButtons & 1 != 0 ||
                    NSApp.currentEvent?.type == .leftMouseDown ||
                    NSApp.currentEvent?.type == .leftMouseUp else { return false }
            return self?.statusItemContains(NSEvent.mouseLocation, groupID: groupID) ?? false
        }
    }

    func statusItemContains(_ point: NSPoint, groupID: UUID? = nil) -> Bool {
        let item = groupID == nil ? statusItem : groupID.flatMap { statusItems[$0] }
        guard let window = item?.button?.window else { return false }
        // 原生菜单栏项比内嵌按钮更高，点击屏幕顶边也必须算命中。
        return NSMouseInRect(point, window.frame, false)
    }

    func applicationDidResignActive(_ notification: Notification) {
        panel?.recordStatusFocusLoss()
        for controller in detachedWindows.values {
            controller.panel.recordStatusFocusLoss()
        }
    }

    @objc func show() {
        showMainWindow()
    }

    private func showMainWindow(recordControl: Bool = true) {
        if !panel.isVisible {
            store.activateMRUContext()
            syncStatusItems()
        }
        anchorStatusItem = store.activeWorkspaceID.flatMap { statusItems[$0] } ?? statusItems.values.first ?? anchorStatusItem
        present(on: menuScreen, recordControl: recordControl)
    }

    private func mouseScreen() -> NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
    }

    private func currentScreen() -> NSScreen? {
        NSScreen.screens.max {
            let a = $0.visibleFrame.intersection(panel.frame)
            let b = $1.visibleFrame.intersection(panel.frame)
            return (a.isNull ? 0 : a.width * a.height) < (b.isNull ? 0 : b.width * b.height)
        } ?? NSScreen.main
    }

    private func present(on target: NSScreen?, recordControl: Bool = true) {
        applyPendingPlacement()
        let followMouse = store.settings.followMouseOnShow
        let anchorButton = (anchorStatusItem ?? statusItem)?.button
        if !followMouse && !hasWindowPlacement { panel.anchorBelow(anchorButton) }
        clampToScreen(on: followMouse ? mouseScreen() : target, near: followMouse ? NSEvent.mouseLocation : nil)
        hasWindowPlacement = true
        saveWindowPlacement()
        NSApp.activate(ignoringOtherApps: true)
        panel.showAnimated(recordControl: recordControl)
        anchorStatusItem = nil
    }

    func clampToScreen(on target: NSScreen? = nil, near point: NSPoint? = nil) {
        guard !fittingScreen, !panel.styleMask.contains(.fullScreen), !changingFullScreen,
              let screen = target ?? currentScreen() else { return }
        fittingScreen = true
        defer { fittingScreen = false }
        panel.fitToScreen(screen, near: point)
    }

    @objc private func screenConfigurationChanged() {
        clampToScreen()
        saveWindowPlacement()
    }

    func restoreImportedPlacement() {
        pendingPlacementRestore = true
        applyPendingPlacement()
    }

    private func applyPendingPlacement() {
        guard pendingPlacementRestore, !panel.styleMask.contains(.fullScreen), !changingFullScreen else { return }
        pendingPlacementRestore = false
        fittingScreen = true
        hasWindowPlacement = panel.restorePlacement(from: store.defaults)
        fittingScreen = false
        clampToScreen()
    }

    private func saveWindowPlacement() {
        guard !changingFullScreen, !pendingPlacementRestore, !fittingScreen else { return }
        // A move notification may precede the screen-change notification; retain the source geometry.
        if let bounds = panel.placement?.bounds, bounds != currentScreen()?.visibleFrame { return }
        panel.savePlacement(to: store.defaults)
    }

    func updateWindowLevel() {
        panel.level = store.pinned ? .floating : .normal
    }

    private var changingFullScreen = false
    func windowShouldClose(_ sender: NSWindow) -> Bool { panel.hideAnimated(); return false }
    func windowWillEnterFullScreen(_ notification: Notification) { changingFullScreen = true }
    func windowDidEnterFullScreen(_ notification: Notification) { changingFullScreen = false }
    func windowWillExitFullScreen(_ notification: Notification) { changingFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) {
        changingFullScreen = false; applyPendingPlacement(); clampToScreen()
    }
    func windowDidMove(_ notification: Notification) { saveWindowPlacement() }
    func windowDidResize(_ notification: Notification) { clampToScreen(); saveWindowPlacement() }
    func windowDidChangeScreen(_ notification: Notification) { clampToScreen(); saveWindowPlacement() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard store.updatePhase != .installing, store.downloads.hasUnfinishedTransfers else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "有下载尚未完成"
        alert.informativeText = "退出会中断正在进行或暂停的下载。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "退出 Perch")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) {
        store.stopUpdateScheduling()
        store.cancelUpdateCheck()
        store.cancelPendingUpdate()
        store.ai.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
}

@main
enum Perch {
@MainActor
static func main() throws {
#if PERCH_SELF_TEST
if CommandLine.arguments.contains(where: { $0.hasSuffix("-self-test") || $0 == "--verify-preview" }) {
    // Crash-ended checks must neither restore nor overwrite the user's AppKit window state.
    var defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    defaults["ApplePersistenceIgnoreState"] = true
    defaults["NSQuitAlwaysKeepsWindows"] = false
    UserDefaults.standard.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
    _ = SelfCheckApplication.shared
}
#endif
var appearanceDefaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
appearanceDefaults["AppleShowScrollBars"] = "WhenScrolling"
UserDefaults.standard.setVolatileDomain(appearanceDefaults, forName: UserDefaults.argumentDomain)
#if PERCH_SELF_TEST
if let index = CommandLine.arguments.firstIndex(of: "--acp-self-test"), CommandLine.arguments.count > index + 3 {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        do {
            try await ACPIntegrationCheck.run(python: CommandLine.arguments[index + 1],
                script: CommandLine.arguments[index + 2], pageURL: CommandLine.arguments[index + 3],
                desktop: CommandLine.arguments.contains("--desktop"))
            exit(0)
        } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--update-self-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do { try await UpdateSelfCheck.run(); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--update-ui-self-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        await UpdateSelfCheck.ui()
        await UpdateSelfCheck.aboutUI()
        exit(0)
    }
    app.run()
} else if CommandLine.arguments.contains("--scroll-self-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        setbuf(stdout, nil)
        do { try await ScrollSelfCheck.run(); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--home-page-state-self-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        setbuf(stdout, nil)
        do { try await HomePageSelfCheck.state(); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--settings-page-self-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        setbuf(stdout, nil)
        do { try await SettingsPageSelfCheck.ui(); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--history-page-self-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        do { try await HistoryPageSelfCheck.ui(); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--web-tabs-self-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        setbuf(stdout, nil)
        do { try await WebTabSelfCheck.run(); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--download-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do { try await DownloadSelfCheck.run(baseURL: CommandLine.arguments[index + 1]); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--navigation-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do { try await NavigationSelfCheck.run(baseURL: CommandLine.arguments[index + 1]); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--ai-history-self-test") || CommandLine.arguments.contains("--ai-history-scroll-self-test") || CommandLine.arguments.contains("--ai-history-animation-self-test") {
    NSApplication.shared.setActivationPolicy(.regular)
    Task { @MainActor in
        setbuf(stdout, nil)
        do {
            if CommandLine.arguments.contains("--ai-history-animation-self-test") {
                try await AISelfCheck.historyAnimationUI()
            } else if CommandLine.arguments.contains("--ai-history-scroll-self-test") {
                try await AISelfCheck.historyDisclosureScrollUI()
                try await AISelfCheck.historySelectionScrollUI()
            } else {
                try await AISelfCheck.historyDisclosureUI()
            }
            exit(0)
        } catch { print("FAIL: \(error)"); exit(1) }
    }
    NSApplication.shared.run()
} else if CommandLine.arguments.contains("--ai-chat-html-self-test") || CommandLine.arguments.contains("--ai-chat-style-self-test") || CommandLine.arguments.contains("--ai-quote-self-test") {
    #if PERCH_RELEASE_CHECK
    throw PerchError("This desktop check requires make build-self-test.")
    #else
    NSApplication.shared.setActivationPolicy(.regular)
    Task { @MainActor in
        setbuf(stdout, nil)
        NSApp.activate(ignoringOtherApps: true)
        do {
            let index = CommandLine.arguments.firstIndex { $0 == "--ai-chat-html-self-test" || $0 == "--ai-chat-style-self-test" || $0 == "--ai-quote-self-test" }!
            let baseURL = CommandLine.arguments.count > index + 1 ? CommandLine.arguments[index + 1] : nil
            try await AIChatPageSelfCheck.run(baseURL: baseURL, styleOnly: CommandLine.arguments.contains("--ai-chat-style-self-test"),
                                            quoteOnly: CommandLine.arguments.contains("--ai-quote-self-test"))
            print("PASS: HTML Chat self-check"); exit(0)
        } catch { print("FAIL: \(error)"); exit(1) }
    }
    NSApplication.shared.run()
    #endif
} else if CommandLine.arguments.contains("--ai-typography-self-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        setbuf(stdout, nil)
        app.activate(ignoringOtherApps: true)
        do { try await AISelfCheck.typographyUI(); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--ai-markdown-self-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        setbuf(stdout, nil)
        app.activate(ignoringOtherApps: true)
        do { try await AISelfCheck.markdown(); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--ai-browser-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do { try await AISelfCheck.agentBrowserChecks(baseURL: CommandLine.arguments[index + 1]); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--ai-background-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        setbuf(stdout, nil)
        do { try await AISelfCheck.backgroundChatChecks(baseURL: CommandLine.arguments[index + 1]); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--ai-research-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do { try await AISelfCheck.researchChecks(baseURL: CommandLine.arguments[index + 1]); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--ai-streaming-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        setbuf(stdout, nil)
        do {
            let baseURL = CommandLine.arguments[index + 1]
            guard URL(string: baseURL)?.host == "127.0.0.1" else { throw PerchError("Streaming self-check requires loopback") }
            try await AISelfCheck.streamingChecks(baseURL: baseURL); exit(0)
        } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--ai-experience-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        setbuf(stdout, nil)
        do {
            let baseURL = CommandLine.arguments[index + 1]
            guard URL(string: baseURL)?.host == "127.0.0.1" else { throw PerchError("Experience self-check requires loopback") }
            try await AISelfCheck.experienceChecks(baseURL: baseURL); exit(0)
        } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--ai-files-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        do {
            setbuf(stdout, nil)
            let baseURL = CommandLine.arguments[index + 1]
            guard URL(string: baseURL)?.host == "127.0.0.1" else { throw PerchError("File self-check requires a loopback fixture") }
            try await AISelfCheck.fileChecks(baseURL: baseURL); exit(0)
        } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--ai-search-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do {
            setbuf(stdout, nil)
            let baseURL = CommandLine.arguments[index + 1]
            guard URL(string: baseURL)?.host == "127.0.0.1" else { throw PerchError("Search self-check requires a loopback fixture") }
            try await AISelfCheck.searchChecks(baseURL: baseURL); exit(0)
        } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--ai-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    // GUI checks need a foreground application for accessibility and keyboard focus.
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        app.activate(ignoringOtherApps: true)
        do {
            try await AISelfCheck.run(baseURL: CommandLine.arguments[index + 1],
                                       desktop: CommandLine.arguments.contains("--desktop"))
            exit(0)
        }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--ai-composer-self-test"), CommandLine.arguments.count > index + 1 {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        app.activate(ignoringOtherApps: true)
        do {
            setbuf(stdout, nil)
            let baseURL = CommandLine.arguments[index + 1]
            guard URL(string: baseURL)?.host == "127.0.0.1" else { throw PerchError("Composer self-check requires a loopback fixture") }
            try await AISelfCheck.composerUI(baseURL: baseURL); exit(0)
        }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--ai-reading-self-test") {
    #if PERCH_RELEASE_CHECK
    throw PerchError("This desktop check requires make build-self-test.")
    #else
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        do {
            try await AISelfCheck.readingUI(config: AIConfiguration(provider: .custom, baseURL: "http://127.0.0.1:9/v1", model: "synthetic"))
            exit(0)
        } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
    #endif
} else if CommandLine.arguments.contains("--ai-connectivity-check") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do { try await AISelfCheck.connection(); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    app.run()
} else if CommandLine.arguments.contains("--ai-keychain-self-test") {
    try AISelfCheck.keychain()
} else if CommandLine.arguments.contains("--ai-preview") || CommandLine.arguments.contains("--ai-settings-preview") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = AISelfCheck.preview()
    withExtendedLifetime(window) { app.run() }
} else if CommandLine.arguments.contains("--self-test") {
    URLInput.selfTest()
    let encoded = try JSONEncoder().encode(Site.defaults)
    let decoded = try JSONDecoder().decode([Site].self, from: encoded)
    precondition(decoded.map(\.address) == Site.defaults.map(\.address))
    let suite = "dev.perch.selftest.\(UUID().uuidString)"
    let preferences = UserDefaults(suiteName: suite)!
    let store = Store(defaults: preferences)
    precondition(!store.add(title: "Existing", address: "https://duckduckgo.com/"))
    precondition(store.add(title: "Example", address: "example.com"))
    precondition(!store.add(title: "Duplicate", address: "example.com"))
    let restored = Store(defaults: preferences)
    precondition(restored.sites.count == Site.defaults.count + 1)
    restored.remove(restored.sites.last!)
    precondition(Store(defaults: preferences).sites.count == Site.defaults.count)
    let damaged = Data("broken".utf8)
    preferences.set(damaged, forKey: "sites")
    let protected = Store(defaults: preferences)
    precondition(!protected.add(title: "Example", address: "example.com"))
    precondition(preferences.data(forKey: "sites") == damaged)
    preferences.removePersistentDomain(forName: suite)
    print("PASS: bookmark round trip, duplicate prevention, removal, corrupted-data preservation")
    try SelfTests.run()
} else if CommandLine.arguments.contains("--keychain-upgrade-write") || CommandLine.arguments.contains("--keychain-upgrade-read") || CommandLine.arguments.contains("--keychain-upgrade-deny") {
    try SelfTests.keychainUpgrade(write: CommandLine.arguments.contains("--keychain-upgrade-write"))
} else if CommandLine.arguments.contains("--keychain-self-test") {
    try SelfTests.keychain()
} else if CommandLine.arguments.contains("--ui-self-test") || CommandLine.arguments.contains("--ui-preview") {
    #if PERCH_RELEASE_CHECK
    throw PerchError("This desktop check requires make build-self-test.")
    #else
    let app = NSApplication.shared
    // A CLI-launched test needs its own foreground identity while the installed menu-bar app is running.
    app.setActivationPolicy(CommandLine.arguments.contains("--ui-self-test") || CommandLine.arguments.contains("--verify-preview") ? .regular : .accessory)
    Task { @MainActor in
        setbuf(stdout, nil)
        // Activate only after AppKit has finished launching the CLI process.
        _ = LayoutSelfCheck(preview: CommandLine.arguments.contains("--ui-preview"))
    }
    app.run()
    #endif
} else if CommandLine.arguments.contains("--workspace-status-self-test") {
    #if PERCH_RELEASE_CHECK
    throw PerchError("This desktop check requires make build-self-test.")
    #else
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        setbuf(stdout, nil)
        do {
            try await WorkspaceStatusSelfCheck.run()
            exit(0)
        } catch {
            fputs("FAIL: \(error)\n", stderr)
            exit(1)
        }
    }
    app.run()
    #endif
} else if CommandLine.arguments.contains("--window-self-test") {
    #if PERCH_RELEASE_CHECK
    throw PerchError("This desktop check requires make build-self-test.")
    #else
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        setbuf(stdout, nil)
        _ = WindowSelfCheck()
    }
    app.run()
    #endif
} else if CommandLine.arguments.contains("--web-self-test") {
    let app = NSApplication.shared
    let check = WebSelfCheck()
    withExtendedLifetime(check) { app.run() }
} else {
    runApplication()
}
#else
runApplication()
#endif
}

@MainActor
private static func runApplication() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
}
