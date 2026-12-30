import AppKit
import SwiftUI
import Carbon
import ServiceManagement
import WebKit
import Combine

enum SettingsRoute: String, CaseIterable {
    case general, appearance, ai, bookmarks, passwords, importer, about

    var url: URL {
        URL(string: "perch://settings" + (self == .general ? "" : "/\(rawValue)"))!
    }

    init?(_ url: URL?) {
        guard let url, url.scheme?.lowercased() == "perch", url.host?.lowercased() == "settings",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return nil }
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath else { return nil }
        if path.isEmpty || path == "/" { self = .general }
        else if let route = Self.allCases.first(where: { path == "/\($0.rawValue)" }) { self = route }
        else { return nil }
    }
}

@MainActor
final class SettingsPageBridge: NSObject, WKScriptMessageHandler {
    weak var web: WKWebView?
    weak var store: Store?
    private var subscriptions = Set<AnyCancellable>()
    var onRouteChanged: ((URL) -> Void)?
    private var activeURL: URL?
    private static let releaseDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    var errors: [SettingsRoute: String] = [:]
    var error: String {
        get { SettingsRoute(web?.url).flatMap { errors[$0] } ?? "" }
        set { if let route = SettingsRoute(web?.url) { errors[route] = newValue } }
    }
    let recorder = KeyRecorder()
    lazy var imports = SettingsImportController()
    var discoveredModels: [String] = []
    var discoveryID = ""
    var modelTask: Task<Void, Never>?
    var capabilityTask: Task<Void, Never>?
    var capabilityRequest = ""
    var capabilityModel = ""
    var capabilityNote = ""
    var detectedConfiguration: AIConfiguration?
    var discoveredConfiguration: AIConfiguration?
    var discoveredCredential = ""
    var providerDraft: AIConfiguration?
    var selectedAgentTemplate: ACPDiscovery.Preset?
    var agentCandidate: ACPDiscovery.Candidate?
    var agentScan: Task<Void, Never>?
    var preparingAgent = false
    var claudeLogin: [UUID: (configuration: ACPConfiguration, required: Bool)] = [:]
    var agentLoginRefresh: Task<Void, Never>?
    var searchDraft: AISearchConfiguration?
    var passwordLoaded = false
    private var revealSheet: NSWindow?
    private var previewingTheme = false

    func revealPassword(_ password: String, origin: String, in window: NSWindow) {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = origin
        let value = NSTextField(labelWithString: password)
        value.isSelectable = true
        value.frame = NSRect(x: 0, y: 0, width: 320, height: 28)
        alert.accessoryView = value
        alert.addButton(withTitle: "完成")
        revealSheet = alert.window
        alert.beginSheetModal(for: window) { [weak self] _ in
            value.stringValue = ""
            self?.revealSheet = nil
        }
    }

    func deactivate(clearSecrets: Bool = true) {
        recorder.stop()
        endThemePreview()
        if clearSecrets, let web, [.ai, .passwords].contains(SettingsRoute(web.url)) {
            web.callAsyncJavaScript("window.perchClearSettingsSecrets?.()", arguments: [:], in: nil,
                                    in: .defaultClient, completionHandler: nil)
        }
        if let sheet = revealSheet, let window = sheet.sheetParent { window.endSheet(sheet) }
    }

    private func endThemePreview() {
        guard previewingTheme else { return }
        previewingTheme = false
        if let store { PerchTheme.shared.selection = store.settings.theme }
    }

    func stop() {
        deactivate()
        modelTask?.cancel(); modelTask = nil
        capabilityTask?.cancel(); capabilityTask = nil
        detectedConfiguration = nil; capabilityRequest = ""; capabilityNote = ""
        discoveredConfiguration = nil
        discoveredModels = []; discoveryID = ""
        agentScan?.cancel(); agentScan = nil
        selectedAgentTemplate = nil; agentCandidate = nil
        agentLoginRefresh?.cancel(); agentLoginRefresh = nil; claudeLogin.removeAll()
        providerDraft = nil; searchDraft = nil
        subscriptions.removeAll(); errors.removeAll(); passwordLoaded = false; activeURL = nil
    }
    func start() {
        guard let store else { return }
        guard let web, let url = web.url, let route = SettingsRoute(url) else { return }
        if let activeURL, activeURL != url {
            deactivate(clearSecrets: false)
            onRouteChanged?(url)
        }
        let enteringAI = route == .ai && activeURL != url
        activeURL = url
        if enteringAI { refreshAgentLogin() }
        if !passwordLoaded, route == .passwords, store.visibleTabID(for: web) != nil {
            passwordLoaded = true
            do { try store.passwords.load() } catch { self.error = error.localizedDescription }
        }
        if subscriptions.isEmpty {
            NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
                .sink { [weak self] _ in self?.deactivate() }.store(in: &subscriptions)
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in self?.refreshAgentLogin() }.store(in: &subscriptions)
            // Read the committed values after the publisher's will-change notification.
            for publisher in [store.$settings.map { _ in () }.eraseToAnyPublisher(),
                              store.$checkingUpdate.map { _ in () }.eraseToAnyPublisher(),
                              store.$availableUpdate.map { _ in () }.eraseToAnyPublisher(),
                              store.$updatePhase.map { _ in () }.eraseToAnyPublisher(),
                              store.$updateDownloadProgress.map { _ in () }.eraseToAnyPublisher(),
                              store.$recentReleases.map { _ in () }.eraseToAnyPublisher(),
                              store.$recentReleasesHasMore.map { _ in () }.eraseToAnyPublisher(),
                              store.$loadingMoreReleases.map { _ in () }.eraseToAnyPublisher(),
                              store.$releaseHistoryError.map { _ in () }.eraseToAnyPublisher(),
                              store.$sites.map { _ in () }.eraseToAnyPublisher(),
                              store.$tabGroups.map { _ in () }.eraseToAnyPublisher(),
                              store.$bookmarkFolders.map { _ in () }.eraseToAnyPublisher(),
                              store.$importedBookmarks.map { _ in () }.eraseToAnyPublisher(),
                              store.passwords.objectWillChange.eraseToAnyPublisher(),
                              store.ai.$keyedProviders.map { _ in () }.eraseToAnyPublisher(),
                              store.ai.$keyedSearchProviders.map { _ in () }.eraseToAnyPublisher(),
                              store.ai.$providers.map { _ in () }.eraseToAnyPublisher(),
                              store.ai.$agentStateRevision.map { _ in () }.eraseToAnyPublisher(),
                              store.ai.$searchSettings.map { _ in () }.eraseToAnyPublisher()] {
                publisher.sink { [weak self] in
                    DispatchQueue.main.async { self?.update() }
                }.store(in: &subscriptions)
            }
        }
        update()
    }

    func update(receipt: Int? = nil) {
        guard let store, let web, let route = SettingsRoute(web.url) else { return }
        let settings = store.settings
        let login = SMAppService.mainApp.status
        PerchTheme.shared.update(web)
        var state: [String: Any] = [
            "route": route.rawValue, "error": error, "values": [
                "showWindowOnLaunch": settings.showWindowOnLaunch, "showInDock": settings.showInDock,
                "followMouseOnShow": settings.followMouseOnShow,
                "newTabPlacement": settings.newTabPlacement.rawValue,
                "mainBarIconMode": settings.mainBarIconMode.rawValue,
                "mainBarIconSymbol": IconLibrary.title(for: settings.mainBarIconSymbol) ?? "",
                "defaultGroupBarIconMode": settings.defaultGroupBarIconMode.rawValue,
                "login": login == .enabled || login == .requiresApproval, "savePasswords": settings.savePasswords,
                "linkPreviewEnabled": settings.linkPreviewEnabled, "linkPreviewDelay": settings.linkPreviewDelay,
                "searchEngine": settings.searchEngine, "customSearchURL": settings.customSearchURL,
                "uaMode": settings.uaMode, "customUA": settings.customUA, "theme": settings.theme.rawValue,
                "chatFontSize": settings.chatFontSize, "chatContentWidth": settings.chatContentWidth,
                "aiSendWithCommand": settings.aiSendWithCommand,
                "aiRevealDuration": settings.aiRevealDuration, "aiRevealWidth": settings.aiRevealWidth,
                "aiHistoryPageSize": settings.aiHistoryPageSize.rawValue,
                "aiExportSubagents": settings.aiExportSubagents,
                "aiExpandTaskProcess": settings.aiExpandTaskProcess
            ] as [String: Any],
            "themes": ThemeColor.allCases.map { ["id": $0.rawValue, "name": $0.name, "color": $0.webColors["accent"]!] },
            "loginNote": login == .requiresApproval ? "等待系统批准，请在登录项设置中允许 Perch。" : "",
            "userAgent": settings.userAgent ?? "使用 macOS WebKit 的默认 UA",
            "shortcuts": ["open": settings.openKey?.label ?? "", "close": settings.closeKey?.label ?? "",
                          "toggle": settings.toggleKey?.label ?? "", "preview": settings.linkPreviewKey.singleKeyLabel],
            "recording": recorder.target ?? "",
            "version": UpdateCheck.currentVersion, "checking": store.checkingUpdate,
            "update": store.availableUpdate?.version ?? "", "updateMessage": store.updateCheckMessage ?? "",
            "updatePhase": store.updatePhase.key, "updateError": store.updatePhase.errorMessage ?? "",
            "updateProgress": store.updatePhase == .downloading
                ? Int(((min(1, max(0, store.updateDownloadProgress ?? 0))) * 100).rounded()) : -1
        ]
        if let receipt { state["receipt"] = receipt }
        switch route {
        case .about:
            state["releases"] = store.recentReleases.map { release in
                [
                    "tag": release.tag,
                    "version": release.version,
                    "notes": release.notesHTML ?? "",
                    "date": release.publishedAt.map(Self.releaseDayFormatter.string(from:)) ?? ""
                ] as [String: String]
            }
            state["releasesHasMore"] = store.recentReleasesHasMore
            state["loadingMoreReleases"] = store.loadingMoreReleases
            state["releasesError"] = store.releaseHistoryError ?? ""
        case .ai:
            state["ai"] = aiState(store.ai)
            if let id = store.visibleTabID(for: web), let request = store.pendingAgentSettings[id] {
                state["agentEditorRequest"] = ["id": request.provider.uuidString, "suggestDeepSeekKey": request.suggestDeepSeekKey] as [String: Any]
            }
        case .bookmarks: state["library"] = bookmarkState(store)
        case .passwords:
            state["passwords"] = store.passwords.entries.map {
                ["id": $0.id.uuidString, "origin": $0.origin, "username": $0.username]
            }
        case .importer:
            state["imports"] = imports.state
            state["importing"] = store.importing
        default: break
        }
        InternalPage.update(state, web: web)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let web, let route = SettingsRoute(web.url),
              InternalPage.accepts(message, web: web, matches: { SettingsRoute($0) == route }),
              let store, let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }
        if action == "ready" { start(); return }
        guard let window = web.window, window.attachedSheet == nil, let tabID = store.visibleTabID(for: web), !store.adding else { return }
        error = ""
        do {
            switch (route, action) {
            case (.general, "loginItems"): SMAppService.openSystemSettingsLoginItems()
            case (.ai, "chat"): store.openChat(sourceTabID: tabID)
            case (.about, "check"): store.checkForUpdates(manual: true)
            case (.about, "source"): NSWorkspace.shared.open(UpdateCheck.repositoryURL)
            case (.about, "release"):
                store.performUpdateAction()
            case (.about, "moreReleases"):
                store.loadMoreReleases()
            case (.appearance, "previewTheme"):
                if let raw = body["theme"] as? String, let color = ThemeColor(rawValue: raw) {
                    previewingTheme = true
                    PerchTheme.shared.selection = color
                } else { endThemePreview() }
            case (.appearance, "chooseMainBarIcon"):
                store.chooseMainBarIcon()
            case (_, "change"):
                guard let key = body["key"] as? String else { return }
                let value = body["value"]
                var next = store.settings
                switch (route, key, value) {
                case (.general, "showWindowOnLaunch", let v as Bool): next.showWindowOnLaunch = v
                case (.general, "showInDock", let v as Bool): next.showInDock = v
                case (.general, "followMouseOnShow", let v as Bool): next.followMouseOnShow = v
                case (.general, "newTabPlacement", let v as String):
                    guard let placement = NewTabPlacement(rawValue: v) else { return }
                    next.newTabPlacement = placement
                case (.general, "login", let v as Bool): try LaunchAtLogin.set(v); update(); return
                case (.general, "linkPreviewEnabled", let v as Bool): next.linkPreviewEnabled = v
                case (.general, "linkPreviewDelay", let v as Double): next.linkPreviewDelay = v
                case (.general, "searchEngine", let v as String): next.searchEngine = v
                case (.general, "customSearchURL", let v as String) where v.count <= 2048: next.customSearchURL = v
                case (.general, "uaMode", let v as String) where ["safari", "chrome", "system", "custom"].contains(v):
                    next.uaMode = v
                    if v == "custom", next.customUA.isEmpty {
                        next.customUA = store.settings.userAgent ?? BrowserSettings().userAgent ?? ""
                    }
                case (.general, "customUA", let v as String) where v.count <= 1024: next.customUA = v
                case (.appearance, "theme", let v as String):
                    guard let theme = ThemeColor(rawValue: v) else { return }
                    endThemePreview()
                    next.theme = theme
                case (.appearance, "chatFontSize", let v as Double): next.chatFontSize = v
                case (.appearance, "chatContentWidth", let v as Double) where v.isFinite:
                    next.chatContentWidth = Int(v.rounded())
                case (.appearance, "mainBarIconMode", let v as String):
                    guard let mode = BarIconMode(rawValue: v), mode != .fixed else { return }
                    next.mainBarIconMode = mode
                case (.appearance, "defaultGroupBarIconMode", let v as String):
                    guard let mode = BarIconMode(rawValue: v), mode != .fixed else { return }
                    next.defaultGroupBarIconMode = mode
                case (.ai, "aiSendWithCommand", let v as Bool): next.aiSendWithCommand = v
                case (.ai, "aiExportSubagents", let v as Bool): next.aiExportSubagents = v
                case (.ai, "aiExpandTaskProcess", let v as Bool): next.aiExpandTaskProcess = v
                case (.ai, "aiRevealDuration", let v as Int): next.aiRevealDuration = v
                case (.ai, "aiRevealWidth", let v as Int): next.aiRevealWidth = v
                case (.ai, "aiHistoryPageSize", let v as String):
                    guard let size = AIHistoryPageSize(rawValue: v) else { return }
                    next.aiHistoryPageSize = size
                case (.passwords, "savePasswords", let v as Bool): next.savePasswords = v
                default: return
                }
                if next != store.settings { try store.saveSettings(next) }
            case (.general, "record"), (.general, "clearShortcut"):
                try shortcut(action, body: body, store: store)
            case (.ai, _): try aiAction(action, body: body, store: store)
            case (.bookmarks, _): try bookmarkAction(action, body: body, store: store)
            case (.passwords, _): try passwordAction(action, body: body, store: store)
            case (.importer, _): imports.handle(action, body: body, store: store, update: { [weak self] in self?.update() })
            default: return
            }
        } catch { self.error = error.localizedDescription }
        update(receipt: body["request"] as? Int)
    }
}

enum ThemeColor: String, Codable, CaseIterable {
    case blue, jade, teal, iris, rose, clay, sand, stone

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .blue
    }

    var name: String {
        switch self {
        case .blue: return "雾蓝"
        case .jade: return "青玉"
        case .teal: return "湖青"
        case .iris: return "鸢尾"
        case .rose: return "玫瑰"
        case .clay: return "陶土"
        case .sand: return "暖沙"
        case .stone: return "石墨"
        }
    }

    // Paired sRGB surfaces and foregrounds keep native and internal pages consistent.
    private var palette: (paper: UInt32, sidebar: UInt32, hover: UInt32, mint: UInt32,
                          line: UInt32, accent: UInt32, ink: UInt32, muted: UInt32) {
        switch self {
        case .blue: return (0xFFFFFF, 0xFEFEFF, 0xE7EEFA, 0xD4E0F5, 0xCDD7EA, 0x3C5F9F, 0x292F40, 0x5A6277)
        case .jade: return (0xFFFFFF, 0xFEFFFE, 0xE4F2EA, 0xCEE7D9, 0xCDDED4, 0x226B53, 0x24362F, 0x56675E)
        case .teal: return (0xFFFFFF, 0xFEFFFF, 0xE3F1F2, 0xCDE5E8, 0xC8DCDE, 0x216C78, 0x243638, 0x526669)
        case .iris: return (0xFFFFFF, 0xFFFEFF, 0xF1EAF8, 0xE5D9F3, 0xDBD0E7, 0x6D4E96, 0x342C40, 0x675D75)
        case .rose: return (0xFFFFFF, 0xFFFEFE, 0xF7E9F0, 0xF1D8E5, 0xE4CED8, 0x974868, 0x3D2D35, 0x6F5C66)
        case .clay: return (0xFFFFFF, 0xFFFFFE, 0xF7ECDE, 0xF0DCC3, 0xE0D4C4, 0x964F1B, 0x342E25, 0x6B6050)
        case .sand: return (0xFFFFFF, 0xFFFFFC, 0xF4EFD6, 0xEBE2B6, 0xDED7BD, 0x7C5F14, 0x343128, 0x6B634E)
        case .stone: return (0xFFFFFF, 0xFFFFFE, 0xEAEFED, 0xD8E2DF, 0xD6D9D1, 0x4C565A, 0x343532, 0x62635D)
        }
    }
    private func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: Double((hex >> 16) & 255) / 255,
                green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
    }
    var paper: NSColor { color(palette.paper) }
    var sidebar: NSColor { color(palette.sidebar) }
    var windowBody: NSColor { paper.blended(withFraction: 0.20, of: line) ?? sidebar }
    var hover: NSColor { color(palette.hover) }
    var mint: NSColor { color(palette.mint) }
    var line: NSColor { color(palette.line) }
    var accent: NSColor { color(palette.accent) }
    var ink: NSColor { color(palette.ink) }
    var muted: NSColor { color(palette.muted) }
    var webColors: [String: String] {
        ["paper": palette.paper, "sidebar": palette.sidebar, "hover": palette.hover, "mint": palette.mint,
         "line": palette.line, "accent": palette.accent, "ink": palette.ink, "muted": palette.muted]
            .mapValues { String(format: "#%06x", $0) }
    }
}

final class PerchTheme: ObservableObject {
    static let shared = PerchTheme()
    @Published var selection: ThemeColor = .blue {
        didSet {
            guard oldValue != selection else { return }
            updateRegisteredWebViews()
        }
    }
    @Published var chatFontSize = BrowserSettings.defaultChatFontSize {
        didSet {
            guard oldValue != chatFontSize else { return }
            updateRegisteredWebViews()
        }
    }
    var chatScale: Double { chatFontSize / BrowserSettings.defaultChatFontSize }
    func chatFontSize(relativeTo size: Double) -> Double { size * chatScale }
    var chatDetailFontSize: Double { chatFontSize(relativeTo: 12) }
    private func updateRegisteredWebViews() {
        webViews.removeAll { $0.value == nil }
        for entry in webViews { if let web = entry.value { update(web) } }
    }
    private final class WeakWeb {
        weak var value: WKWebView?
        init(_ value: WKWebView) { self.value = value }
    }
    private var webViews: [WeakWeb] = []
    func register(_ web: WKWebView) {
        webViews.removeAll { $0.value == nil }
        webViews.append(WeakWeb(web))
        let script = WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        web.configuration.userContentController.addUserScript(script)
    }
    func update(_ web: WKWebView) {
        web.evaluateJavaScript(script, completionHandler: nil)
    }
    private var script: String {
        let colors = selection.webColors
        return """
        (() => {
          const root = document.documentElement;
          root.dataset.perchTheme = '\(selection.rawValue)';
          root.style.setProperty('--perch-chat-font-size', '\(chatFontSize)px');
          \(colors.sorted { $0.key < $1.key }.map { "root.style.setProperty('--perch-\($0.key)', '\($0.value)');" }.joined())
        })();
        """
    }
}

struct Tab: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var address: String
    var customTitle: String?
    var pinned = false
    var chatOwner: UUID?
    var aiOwner: UUID?
    var aiSidebarOpen: Bool?
    var groupID: UUID?
    var workspaceID: UUID?
    var isChat: Bool { ChatPage.matches(URL(string: address)) || chatOwner != nil }
    var isHome: Bool { address.isEmpty || HomeHistoryPage.matches(URL(string: address)) }
    var displayTitle: String { customTitle ?? title }
    mutating func migrateChat() {
        guard chatOwner != nil else { return }
        address = ChatPage.url.absoluteString; title = "AI 聊天"; chatOwner = nil
    }
}

enum TabGroupColor: String, Codable, CaseIterable {
    case blue, purple, pink, red, orange, yellow, green, cyan, gray
    var color: NSColor {
        let rgb: (CGFloat, CGFloat, CGFloat)
        switch self {
        case .blue: rgb = (0.26, 0.42, 0.85)
        case .purple: rgb = (0.62, 0.22, 0.96)
        case .pink: rgb = (0.78, 0.00, 0.65)
        case .red: rgb = (0.89, 0.06, 0.16)
        case .orange: rgb = (1.00, 0.56, 0.19)
        case .yellow: rgb = (1.00, 0.81, 0.18)
        case .green: rgb = (0.09, 0.50, 0.16)
        case .cyan: rgb = (0.00, 0.48, 0.51)
        case .gray: rgb = (0.38, 0.40, 0.42)
        }
        return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }
    var foreground: NSColor { self == .yellow || self == .orange ? .black : .white }
    var name: String {
        switch self {
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .pink: return "粉色"
        case .red: return "红色"
        case .orange: return "橙色"
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .cyan: return "青色"
        case .gray: return "灰色"
        }
    }
}

struct Workspace: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = "分组 1"
    var color: TabGroupColor = .blue
    var selectedTabID: UUID?
    var independentInBar = false

    init(id: UUID = UUID(), name: String = "分组 1", color: TabGroupColor = .blue,
         selectedTabID: UUID? = nil, independentInBar: Bool = false) {
        self.id = id; self.name = name; self.color = color
        self.selectedTabID = selectedTabID; self.independentInBar = independentInBar
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "分组 1"
        color = try container.decodeIfPresent(TabGroupColor.self, forKey: .color) ?? .blue
        selectedTabID = try container.decodeIfPresent(UUID.self, forKey: .selectedTabID)
        independentInBar = try container.decodeIfPresent(Bool.self, forKey: .independentInBar) ?? false
    }
}

struct TabGroup: Identifiable, Codable, Equatable {
    static let agentID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    var id = UUID()
    var name = "新分组"
    var color: TabGroupColor = .blue
    var collapsed = false
    // Only hidden groups own stored tabs; visible groups use Store.tabs as their source of truth.
    var hiddenTabs: [Tab]?
    var independentInBar = false
    var barIconMode: BarIconMode?
    var barIconSymbol: String?
    var windowPinned: Bool?
    var selectedTabID: UUID?
    var hidden: Bool { hiddenTabs != nil }

    init(id: UUID = UUID(), name: String = "新分组", color: TabGroupColor = .blue, collapsed: Bool = false,
         hiddenTabs: [Tab]? = nil, independentInBar: Bool = false, barIconMode: BarIconMode? = nil,
         barIconSymbol: String? = nil, selectedTabID: UUID? = nil) {
        self.id = id; self.name = name; self.color = color; self.collapsed = collapsed
        self.hiddenTabs = hiddenTabs; self.independentInBar = independentInBar
        self.barIconMode = barIconMode; self.barIconSymbol = barIconSymbol; self.selectedTabID = selectedTabID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "新分组"
        color = try container.decodeIfPresent(TabGroupColor.self, forKey: .color) ?? .blue
        collapsed = try container.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        hiddenTabs = try container.decodeIfPresent([Tab].self, forKey: .hiddenTabs)
        independentInBar = try container.decodeIfPresent(Bool.self, forKey: .independentInBar) ?? false
        barIconMode = try container.decodeIfPresent(BarIconMode.self, forKey: .barIconMode)
        barIconSymbol = try container.decodeIfPresent(String.self, forKey: .barIconSymbol)
        windowPinned = try container.decodeIfPresent(Bool.self, forKey: .windowPinned)
        selectedTabID = try container.decodeIfPresent(UUID.self, forKey: .selectedTabID)
    }

    static func validateStoredTabs(_ groups: [TabGroup]) throws {
        guard groups.count <= 50000 else { throw PerchError("保存的标签组过多。") }
        var groupIDs = Set<UUID>(), tabIDs = Set<UUID>(), count = groups.count
        for group in groups {
            guard groupIDs.insert(group.id).inserted else { throw PerchError("标签组 ID 重复。") }
            guard let members = group.hiddenTabs else { continue }
            count += members.count
            guard !members.isEmpty, count <= 50000 else { throw PerchError("保存的标签组为空或标签过多。") }
            for tab in members {
                guard tabIDs.insert(tab.id).inserted, !tab.pinned, tab.groupID == group.id,
                      tab.address.isEmpty || tab.address == "about:blank" ||
                      URLInput.localHTMLAddress(tab.address) != nil || URLInput.parseNavigation(tab.address, search: false) != nil else {
                    throw PerchError("保存的标签 ID、网址或分组归属无效。")
                }
            }
        }
    }
}

enum TabListRow: Equatable {
    case tab(UUID), group(UUID)
    var id: UUID {
        switch self { case .tab(let id), .group(let id): return id }
    }
    static func rows(tabs: [Tab], groups: [TabGroup], selected: UUID? = nil, draggingGroup: UUID? = nil) -> [TabListRow] {
        let groups = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        var seen = Set<UUID>()
        var result: [TabListRow] = []
        let ordered = groups[TabGroup.agentID] == nil ? tabs :
            tabs.filter { $0.groupID == TabGroup.agentID } + tabs.filter { $0.groupID != TabGroup.agentID }
        for tab in ordered {
            if let id = tab.groupID, let group = groups[id] {
                if seen.insert(id).inserted {
                    result.append(.group(id))
                    // The active page stays visible outside its collapsed group without changing membership.
                    if group.collapsed, draggingGroup != id,
                       let active = tabs.first(where: { $0.id == selected && $0.groupID == id }) {
                        result.append(.tab(active.id))
                    }
                }
                if group.collapsed || draggingGroup == id { continue }
            }
            result.append(.tab(tab.id))
        }
        return result
    }
}

struct Visit: Identifiable, Codable {
    struct Key: Hashable {
        let address: String
        let second: Double
    }
    var id = UUID()
    var title: String
    var address: String
    var date: Date

    var second: Double { date.timeIntervalSince1970.rounded(.towardZero) }
    var key: Key { Key(address: address, second: second) }
}

struct PerchError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct Shortcut: Codable, Equatable {
    var code: UInt32
    var modifiers: UInt32
    var label: String
    var singleKeyLabel: String {
        switch code {
        case 58, 61: return "⌥"
        case 59, 62: return "⌃"
        case 56, 60: return "⇧"
        case 55, 54: return "⌘"
        default: return label
        }
    }
}

enum NewTabPlacement: String, Codable {
    case afterCurrent, bottom
}

enum AIHistoryPageSize: String, Codable {
    case ten = "10", twenty = "20", all

    func nextLimit(after count: Int) -> Int {
        switch self {
        case .ten: return count + 10
        case .twenty: return count + 20
        case .all: return .max
        }
    }
}

struct BrowserSettings: Codable, Equatable {
    static let defaultChatFontSize = 14.0
    static let chatFontSizeRange = 11.0...22.0
    static let defaultChatContentWidth = 720
    static let chatFullWidth = 1160
    static let chatContentWidthRange = 560...chatFullWidth
    var chatFontSize = Self.defaultChatFontSize
    var chatContentWidth = Self.defaultChatContentWidth
    var uaMode = "safari"
    var customUA = ""
    var openKey: Shortcut? = Shortcut(code: 35, modifiers: UInt32(cmdKey | optionKey), label: "⌥⌘P")
    var closeKey: Shortcut? = Shortcut(code: 13, modifiers: UInt32(cmdKey | optionKey), label: "⌥⌘W")
    var toggleKey: Shortcut? = Shortcut(code: 7, modifiers: UInt32(cmdKey | controlKey), label: "⌃⌘X")
    var searchEngine = "google"
    var customSearchURL = "https://www.google.com/search?q={query}"
    var savePasswords = true
    var linkPreviewEnabled = true
    var linkPreviewKey = Shortcut(code: 58, modifiers: 0, label: "⌥ Alt")
    var linkPreviewDelay = 1.0
    var aiSendWithCommand = false
    var aiExportSubagents = false
    var aiExpandTaskProcess = true
    var aiHistoryPageSize: AIHistoryPageSize = .ten
    static let aiRevealDurationRange = 0...1000
    static let aiRevealWidthRange = 0...1000
    var aiRevealDuration = 400
    var aiRevealWidth = 600
    var theme: ThemeColor = .blue
    var mainBarIconMode: BarIconMode = .silhouette
    var mainBarIconSymbol: String?
    var defaultGroupBarIconMode: BarIconMode = .silhouette
    var showWindowOnLaunch = false
    var showInDock = false
    var followMouseOnShow = false
    var newTabPlacement: NewTabPlacement = .afterCurrent
    var historyRecordingEnabled = true
    private var shortcutDefaultsVersion = 1

    init() {}
    enum CodingKeys: String, CodingKey {
        case uaMode, customUA, openKey, closeKey, toggleKey, searchEngine, customSearchURL, savePasswords
        case linkPreviewEnabled, linkPreviewKey, linkPreviewDelay, aiSendWithCommand, theme, showWindowOnLaunch, showInDock
        case historyRecordingEnabled, shortcutDefaultsVersion, chatFontSize, chatContentWidth, followMouseOnShow, newTabPlacement
        case aiRevealDuration, aiRevealWidth, aiHistoryPageSize, aiExportSubagents, aiExpandTaskProcess
        case mainBarIconMode, mainBarIconSymbol, defaultGroupBarIconMode
    }
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mainBarIconSymbol = try c.decodeIfPresent(String.self, forKey: .mainBarIconSymbol)
        mainBarIconMode = try c.decodeIfPresent(BarIconMode.self, forKey: .mainBarIconMode) ?? .silhouette
        defaultGroupBarIconMode = try c.decodeIfPresent(BarIconMode.self, forKey: .defaultGroupBarIconMode) ?? .silhouette
        if defaultGroupBarIconMode == .fixed { defaultGroupBarIconMode = .silhouette }
        uaMode = try c.decodeIfPresent(String.self, forKey: .uaMode) ?? "safari"
        customUA = try c.decodeIfPresent(String.self, forKey: .customUA) ?? ""
        openKey = try c.decodeIfPresent(Shortcut.self, forKey: .openKey)
        closeKey = try c.decodeIfPresent(Shortcut.self, forKey: .closeKey)
        toggleKey = try c.decodeIfPresent(Shortcut.self, forKey: .toggleKey)
        if !c.contains(.shortcutDefaultsVersion) && !c.contains(.toggleKey) {
            let defaultToggle = Shortcut(code: 7, modifiers: UInt32(cmdKey | controlKey), label: "⌃⌘X")
            if ![openKey, closeKey].compactMap({ $0 }).contains(where: {
                $0.code == defaultToggle.code && $0.modifiers == defaultToggle.modifiers
            }) { toggleKey = defaultToggle }
        }
        shortcutDefaultsVersion = 1
        searchEngine = try c.decodeIfPresent(String.self, forKey: .searchEngine) ?? "google"
        customSearchURL = try c.decodeIfPresent(String.self, forKey: .customSearchURL) ?? customSearchURL
        savePasswords = try c.decodeIfPresent(Bool.self, forKey: .savePasswords) ?? true
        linkPreviewEnabled = try c.decodeIfPresent(Bool.self, forKey: .linkPreviewEnabled) ?? true
        linkPreviewKey = try c.decodeIfPresent(Shortcut.self, forKey: .linkPreviewKey) ?? linkPreviewKey
        linkPreviewDelay = try c.decodeIfPresent(Double.self, forKey: .linkPreviewDelay) ?? 1
        aiSendWithCommand = try c.decodeIfPresent(Bool.self, forKey: .aiSendWithCommand) ?? false
        aiExportSubagents = try c.decodeIfPresent(Bool.self, forKey: .aiExportSubagents) ?? false
        aiExpandTaskProcess = try c.decodeIfPresent(Bool.self, forKey: .aiExpandTaskProcess) ?? true
        aiRevealDuration = try c.decodeIfPresent(Int.self, forKey: .aiRevealDuration) ?? aiRevealDuration
        aiHistoryPageSize = try c.decodeIfPresent(AIHistoryPageSize.self, forKey: .aiHistoryPageSize) ?? .ten
        aiRevealWidth = try c.decodeIfPresent(Int.self, forKey: .aiRevealWidth) ?? aiRevealWidth
        guard Self.aiRevealDurationRange.contains(aiRevealDuration) else {
            throw DecodingError.dataCorruptedError(forKey: .aiRevealDuration, in: c, debugDescription: "Invalid AI reveal duration.")
        }
        guard Self.aiRevealWidthRange.contains(aiRevealWidth) else {
            throw DecodingError.dataCorruptedError(forKey: .aiRevealWidth, in: c, debugDescription: "Invalid AI reveal width.")
        }
        theme = try c.decodeIfPresent(ThemeColor.self, forKey: .theme) ?? .blue
        showWindowOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .showWindowOnLaunch) ?? false
        showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? false
        followMouseOnShow = try c.decodeIfPresent(Bool.self, forKey: .followMouseOnShow) ?? false
        newTabPlacement = try c.decodeIfPresent(NewTabPlacement.self, forKey: .newTabPlacement) ?? .afterCurrent
        historyRecordingEnabled = try c.decodeIfPresent(Bool.self, forKey: .historyRecordingEnabled) ?? true
        chatFontSize = try c.decodeIfPresent(Double.self, forKey: .chatFontSize) ?? Self.defaultChatFontSize
        guard chatFontSize.isFinite, Self.chatFontSizeRange.contains(chatFontSize) else {
            throw DecodingError.dataCorruptedError(forKey: .chatFontSize, in: c, debugDescription: "Chat font size must be between 11 and 22.")
        }
        chatContentWidth = try c.decodeIfPresent(Int.self, forKey: .chatContentWidth) ?? Self.defaultChatContentWidth
        guard Self.chatContentWidthRange.contains(chatContentWidth) else {
            throw DecodingError.dataCorruptedError(forKey: .chatContentWidth, in: c, debugDescription: "Chat content width must be between 560 and 1160.")
        }
        if !linkPreviewDelay.isFinite || linkPreviewDelay < 0 { linkPreviewDelay = 1 }
        if linkPreviewKey.code > 127 || linkPreviewKey.code == 53 || linkPreviewKey.modifiers != 0 {
            linkPreviewKey = Shortcut(code: 58, modifiers: 0, label: "⌥ Alt")
        }
    }
    var searchURL: String {
        switch searchEngine {
        case "bing": return "https://www.bing.com/search?q={query}"
        case "duckduckgo": return "https://duckduckgo.com/?q={query}"
        case "custom": return customSearchURL.trimmingCharacters(in: .whitespacesAndNewlines)
        default: return "https://www.google.com/search?q={query}"
        }
    }

    static func version(_ path: String, fallback: String) -> String {
        guard let bundle = Bundle(path: path),
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              version.range(of: #"^[0-9]+(\.[0-9]+)*$"#, options: .regularExpression) != nil else { return fallback }
        return version
    }

    static let safariVersion = version("/Applications/Safari.app", fallback: "26.0")
    static let chromeVersion = version("/Applications/Google Chrome.app", fallback: "142.0.0.0")
    var userAgent: String? {
        switch uaMode {
        case "system": return nil
        case "custom": return customUA.trimmingCharacters(in: .whitespaces)
        case "chrome":
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(Self.chromeVersion) Safari/537.36"
        default:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(Self.safariVersion) Safari/605.1.15"
        }
    }

    func validate() throws {
        guard Self.aiRevealDurationRange.contains(aiRevealDuration), Self.aiRevealWidthRange.contains(aiRevealWidth) else {
            throw PerchError("流式动画时长需在 0–1000 ms 之间，柔边宽度需在 0–1000 px 之间。")
        }
        guard chatFontSize.isFinite, Self.chatFontSizeRange.contains(chatFontSize) else {
            throw PerchError("Chat 字体大小需在 11–22 pt 之间。")
        }
        guard Self.chatContentWidthRange.contains(chatContentWidth) else {
            throw PerchError("Chat 页宽需在 560–1160 px 之间。")
        }
        guard linkPreviewDelay.isFinite, linkPreviewDelay >= 0,
              linkPreviewKey.code <= 127, linkPreviewKey.code != 53, linkPreviewKey.modifiers == 0 else {
            throw PerchError("链接预览等待时间需为非负秒数（0 立即触发），触发键需为 Esc 以外的单个按键。")
        }
        guard ["google", "bing", "duckduckgo", "custom"].contains(searchEngine),
              URLInput.validSearchTemplate(searchURL) else {
            throw PerchError("搜索网址需要包含一个 {query}，例如 https://www.google.com/search?q={query}。")
        }
        if uaMode == "custom" {
            guard let ua = userAgent, !ua.isEmpty, ua.utf8.count <= 1024,
                  ua.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value <= 126 }) else {
                throw PerchError("自定义 UA 必须是 1–1024 字节的 ASCII 文本，不能含换行。")
            }
        }
        let keys = [openKey, closeKey, toggleKey].compactMap({ $0 })
        for shortcut in keys {
            guard shortcut.modifiers & UInt32(cmdKey | controlKey | optionKey) != 0 else {
                throw PerchError("全局快捷键需要包含 ⌘、⌃ 或 ⌥。")
            }
        }
        if Set(keys.map { "\($0.code):\($0.modifiers)" }).count != keys.count {
            throw PerchError("打开、收起与切换窗口不能使用相同快捷键。")
        }
    }
}

@MainActor
final class Hotkeys {
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var current: [UInt32: Shortcut] = [:]
    private var handler: EventHandlerRef?
    private var localMonitor: Any?
    var action: ((UInt32) -> Void)?

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let owner = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue()
            owner.action?(id.id)
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        // Also handle events delivered directly to our app (including accessibility key events).
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            var mods: UInt32 = 0
            for (flag, mask) in [(NSEvent.ModifierFlags.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey)] {
                if event.modifierFlags.contains(flag) { mods |= UInt32(mask) }
            }
            if let id = self.current.first(where: { $0.value.code == UInt32(event.keyCode) && $0.value.modifiers == mods })?.key {
                if !event.isARepeat { self.action?(id) }
                return nil
            }
            return event
        }
    }

    func apply(_ settings: BrowserSettings) throws {
        try settings.validate()
        let desired = Dictionary(uniqueKeysWithValues: [(UInt32(1), settings.openKey), (UInt32(2), settings.closeKey), (UInt32(3), settings.toggleKey)]
            .compactMap { id, key in key.map { (id, $0) } })
        if current == desired { return }
        let previous = current
        unregister()
        do {
            try register(desired)
        } catch {
            unregister()
            do { try register(previous) }
            catch { throw PerchError("快捷键注册失败，旧快捷键也无法恢复。请重新设置。") }
            throw error
        }
    }

    private func register(_ keys: [UInt32: Shortcut]) throws {
        for (id, key) in keys {
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(key.code, key.modifiers, EventHotKeyID(signature: 0x50524348, id: id),
                                            GetApplicationEventTarget(), 0, &reference)
            guard status == noErr, let reference else {
                throw PerchError("快捷键 \(key.label) 无法注册，可能已被其他应用占用（\(status)）。")
            }
            refs[id] = reference
        }
        current = keys
    }

    private func unregister() { refs.values.forEach { UnregisterEventHotKey($0) }; refs.removeAll(); current.removeAll() }
    func suspend() { unregister() }
    deinit {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }
}

@MainActor
final class KeyRecorder: ObservableObject {
    @Published var target: String?
    var recordingChanged: ((Bool) -> Void)?
    private var monitor: Any?
    static func accepts(_ flags: NSEvent.ModifierFlags) -> Bool {
        let modifiers = flags.intersection([.command, .control, .option, .shift])
        return !modifiers.intersection([.command, .control, .option]).isEmpty && modifiers.rawValue.nonzeroBitCount <= 2
    }
    func start(_ target: String, receive: @escaping (Shortcut) -> Void) {
        stop()
        self.target = target
        recordingChanged?(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self else { return event }
                    if event.keyCode == 53 { self.stop(); return nil }
                    let flags = event.modifierFlags
                    guard Self.accepts(flags) else { return nil }
                    var mods: UInt32 = 0
                    var label = ""
                    for (flag, mask, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"),
                                                 (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")] {
                        if flags.contains(flag) { mods |= UInt32(mask); label += symbol }
                    }
                    let key = event.characters(byApplyingModifiers: flags.intersection(.shift))?.uppercased() ?? ""
                    label += key.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value < 127 }) && !key.isEmpty
                        ? key : "键\(event.keyCode)"
                    receive(Shortcut(code: UInt32(event.keyCode), modifiers: mods, label: label))
                    self.stop()
                    return nil
        }
    }
    func stop() {
        let wasRecording = target != nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; target = nil
        if wasRecording { recordingChanged?(false) }
    }
    func startHoldKey(receive: @escaping (Shortcut) -> Void) {
        stop()
        target = "linkPreview"
        recordingChanged?(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { self.stop(); return nil }
            let key: Shortcut
            if event.type == .flagsChanged {
                guard let flag = LinkPreviewController.modifier(UInt32(event.keyCode)),
                      event.modifierFlags.contains(flag) else { return event }
                let values: (UInt32, String)
                switch flag {
                case .option: values = (58, "⌥ Alt")
                case .control: values = (59, "⌃ Control")
                case .shift: values = (56, "⇧ Shift")
                default: values = (55, "⌘ Command")
                }
                key = Shortcut(code: values.0, modifiers: 0, label: values.1)
            } else {
                guard event.modifierFlags.intersection([.option, .control, .shift, .command]).isEmpty else { return nil }
                let text = event.charactersIgnoringModifiers?.uppercased() ?? ""
                let label = !text.isEmpty && text.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value < 127 })
                    ? text : "键 \(event.keyCode)"
                key = Shortcut(code: UInt32(event.keyCode), modifiers: 0, label: label)
            }
            receive(key); self.stop()
            return nil
        }
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}
