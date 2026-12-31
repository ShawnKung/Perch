import AppKit
import Combine
import SwiftUI
import WebKit
import UniformTypeIdentifiers

@MainActor
private final class AIFilePreviewWindow: NSObject, NSWindowDelegate, WKNavigationDelegate {
    static let policy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; form-action 'none'; base-uri 'none';"
    private static var windows: [AIFilePreviewWindow] = []
    private let window: NSWindow
    private let web: WKWebView

    static func open(name: String, source: String, from parent: NSWindow?) {
        let preview = AIFilePreviewWindow(name: name, source: source)
        windows.append(preview)
        preview.window.level = parent?.level ?? .normal
        preview.window.center()
        preview.window.makeKeyAndOrderFront(nil)
    }

    private init(name: String, source: String) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let frame = NSRect(x: 0, y: 0, width: 900, height: 650)
        web = WKWebView(frame: frame, configuration: configuration)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = name; window.isReleasedWhenClosed = false; window.delegate = self
        window.contentView = web; web.navigationDelegate = self
        let document = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(Self.policy)\">" + source
        let srcdoc = document.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
        web.loadHTMLString("""
        <!doctype html><meta charset="utf-8"><style>html,body,iframe{width:100%;height:100%;margin:0;border:0;display:block}</style>
        <iframe sandbox="allow-scripts" referrerpolicy="no-referrer" srcdoc="\(srcdoc)"></iframe>
        """, baseURL: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let frame = action.targetFrame, action.navigationType == .other else { decisionHandler(.cancel); return }
        let allowed = frame.isMainFrame ? "about:blank" : "about:srcdoc"
        decisionHandler(action.request.url?.absoluteString == allowed ? .allow : .cancel)
    }

    func windowWillClose(_ notification: Notification) {
        web.stopLoading()
        Self.windows.removeAll { $0 === self }
    }
}

private final class AIChatScheme: NSObject, WKURLSchemeHandler {
    static let url = URL(string: "perch-chat://conversation/")!
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard task.request.url == Self.url else { task.didFailWithError(URLError(.unsupportedURL)); return }
        let data = InternalPage.document("chat")
        task.didReceive(URLResponse(url: Self.url, mimeType: "text/html", expectedContentLength: data.count, textEncodingName: "utf-8"))
        task.didReceive(data); task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

final class AIChatWebView: WKWebView {
    weak var controller: AIChatPageController?
    private var hoverTracker: AIWebHoverTracker?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        controller?.extendContextMenu(menu)
        menu.alignContextMenuIcons()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        hoverTracker = window == nil ? nil : AIWebHoverTracker(web: self, world: .defaultClient)
        if window == nil { controller?.suspend() }
        else { controller?.update() }
    }
}

struct AIChatPage: NSViewRepresentable {
    let controller: AIChatPageController
    @ObservedObject var store: Store
    @ObservedObject var ai: AIController
    let owner: UUID
    let fullPage: Bool
    var sourceTabID: UUID? = nil
    init(controller: AIChatPageController, store: Store, ai: AIController, owner: UUID, fullPage: Bool, sourceTabID: UUID? = nil) {
        self.controller = controller; self.store = store; self.ai = ai
        self.owner = owner; self.fullPage = fullPage
        self.sourceTabID = sourceTabID
    }
    func makeNSView(context: Context) -> WebPageContainer { WebPageContainer() }
    func updateNSView(_ view: WebPageContainer, context: Context) {
        controller.bind(store: store, ai: ai, owner: owner, fullPage: fullPage)
        controller.sourceTabID = sourceTabID
        view.show(controller.web)
        controller.update()
    }
}

// The bridge owns presentation and native actions; requests and drafts remain in AIController.
@MainActor
final class AIChatPageController: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate, NSMenuItemValidation {
    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    weak var store: Store?
    private var controllerAI: AIController?
    private(set) var owner = AIController.homeID
    private(set) var fullPage = false
    private(set) var web: AIChatWebView!
    private weak var zoomSource: PageZoom?
    private var zoomSubscription: AnyCancellable?
    private(set) var ready = false
    private var fileTask: Task<Void, Never>?
    private var fileTaskID: UUID?
    private var fileError: String?
    private var mermaidLoaded = false
    private var focusRequest: UUID?
    private var draftRevision = 0
    private var childID: UUID?
    private var childParent: UUID?
    private var thumbnails: [UUID: String] = [:]
    private var savedFiles: [UUID: URL] = [:]
    private var fileContentContext: (owner: UUID, conversation: UUID)?
    private var sentFileContents: [UUID: (content: String, bytes: Int, revision: Int)] = [:]
    private var fileContentRevision = 0
    private var attachmentFiles: [UUID: URL] = [:]
    private var referencePreparation: Task<Void, Never>?
    private var referencePreparationID: UUID?
    private func thumbnail(for file: AIAttachment) -> String? {
        if let cached = thumbnails[file.id] { return cached }
        guard file.isImage, let image = NSImage(data: file.data), image.size.width > 0, image.size.height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 144, pixelsHigh: 144,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        // Match the 72-point cover tile at Retina resolution without enlarging a short side in WebKit.
        let scale = 144 / min(image.size.width, image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = NSRect(x: (144 - size.width) / 2, y: (144 - size.height) / 2, width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        let value = "data:image/png;base64," + png.base64EncodedString()
        thumbnails[file.id] = value
        return value
    }
    var openLocalFile: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var revealLocalFile: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var presentLocalFileMenu: (NSMenu, NSPoint, WKWebView) -> Void = { menu, point, web in
        menu.popUp(positioning: nil, at: point, in: web)
    }
    var presentDirectoryPanel: (NSOpenPanel, NSWindow?, @escaping (URL?) -> Void) -> Void = { panel, window, completion in
        let respond: (NSApplication.ModalResponse) -> Void = { completion($0 == .OK ? panel.url : nil) }
        if let window { panel.beginSheetModal(for: window, completionHandler: respond) }
        else { panel.begin(completionHandler: respond) }
    }
    let markdown = AIMarkdownView.Coordinator(height: .constant(0))
    private var ai: AIController { controllerAI! }
    private var session: AISession { ai.sessions[owner] ?? AISession(id: owner) }
    private var canEdit: Bool { session.isArchived != true && ai.removedAgent(for: owner) == nil }

    func bind(store: Store, ai: AIController, owner: UUID, fullPage: Bool) {
        if self.owner != owner {
            cancelFiles(); fileError = nil
            referencePreparation?.cancel(); referencePreparation = nil; referencePreparationID = nil
            draftRevision = 0; focusRequest = nil
            childID = nil; childParent = nil
        }
        self.store = store; controllerAI = ai; self.owner = owner; self.fullPage = fullPage
        let zoom = fullPage ? store.pageZoom : nil
        if zoomSource !== zoom {
            zoomSource = zoom
            zoomSubscription = (zoom?.$levels.map { $0[PageZoom.chat] ?? 1 }.eraseToAnyPublisher()
                                ?? Just(1).eraseToAnyPublisher()).removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] level in
                    guard let web = self?.web, web.pageZoom != level else { return }
                    web.pageZoom = level
                }
        }
        guard web == nil else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(AIChatScheme(), forURLScheme: "perch-chat")
        for name in ["marked.js", "purify.js", "katex.js", "math.js", "diagram.js", "tables.js", "chat.js"] {
            let source = (AIMarkdownView.asset(name) ?? "")
                .replacingOccurrences(of: "window.webkit.messageHandlers.markdown.postMessage(", with: "window.perchMarkdown(")
            config.userContentController.addUserScript(WKUserScript(source: source,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        InternalPage.install("chat", handler: self, in: config)
        web = AIChatWebView(frame: .zero, configuration: config)
        web.controller = self; web.navigationDelegate = self
        PerchTheme.shared.register(web)
        web.load(URLRequest(url: AIChatScheme.url))
        markdown.openURL = { [weak store] in store?.openReferencedPage($0) }
    }
    deinit { fileTask?.cancel(); referencePreparation?.cancel() }
    func suspend() {
        markdown.citationPreview.close()
        web?.callAsyncJavaScript("window.perchSuspend?.()", arguments: [:], in: nil, in: .defaultClient, completionHandler: nil)
    }
    private func encoded<T: Encodable>(_ value: T) -> Any {
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return NSNull() }
        return object
    }
    func update() {
        guard ready, let store, let web, web.window != nil else { return }
        PerchTheme.shared.update(web)
        let parent = session
        let acpChildren = parent.acpChildren ?? []
        let acpChildIDs = Set(acpChildren.map(\.id))
        if childParent != parent.id || childID.map({ id in
            acpChildren.contains { $0.id == id } || ai.subagent(id, owner: owner) != nil
        }) != true {
            childID = nil
        }
        childParent = parent.id
        let child = childID.flatMap { ai.subagent($0, owner: owner) }
        let acpChild = acpChildren.first { $0.id == childID }
        let thread = child?.thread
        let continuing = thread.map { ai.subagentBusy($0.id, owner: owner) } ?? false
        var value = parent
        if let thread {
            value = AISession(id: thread.id, messages: thread.messages, error: thread.error,
                              isArchived: parent.isArchived)
            if continuing || child?.status == "running" { value.requestID = thread.id; value.phase = thread.phase }
        } else if let acpChild {
            value = AISession(id: acpChild.id, messages: acpChild.messages, isArchived: parent.isArchived)
            if acpChild.status == "running" || acpChild.status == "requires_action" {
                value.requestID = acpChild.id; value.phase = acpChild.phase
            }
        }
        let provider = ai.provider(for: owner)
        let pages = store.tabs.filter { !$0.address.isEmpty && !$0.isChat }
        let closedReferences = ai.draftClosedReferences[owner] ?? []
        let faviconAddresses = pages.map(\.address)
            + closedReferences.compactMap { $0.url?.absoluteString }
            + value.messages.flatMap { message in
                message.references.compactMap { $0.url?.absoluteString }
                    + (message.searchSources ?? []).map { $0.url.absoluteString }
            }
        let faviconPNGs = FaviconCache.pngDataURLs(for: faviconAddresses, defaults: store.defaults)
        func favicon(_ address: String?) -> String {
            guard let address, let key = FaviconCache.key(address) else { return "" }
            return faviconPNGs[key] ?? ""
        }
        if fileContentContext?.owner != owner || fileContentContext?.conversation != value.id {
            fileContentContext = (owner, value.id)
            sentFileContents.removeAll()
        }
        var fileContents: [String: Any] = [:]
        var currentFiles: Set<UUID> = []
        var versionsByName: [String: [[String: Any]]] = [:]
        func fileMetadata(_ file: AIGeneratedFile) -> [String: Any] {
            currentFiles.insert(file.id)
            let record: (content: String, bytes: Int, revision: Int)
            if let sent = sentFileContents[file.id], sent.content == file.content { record = sent }
            else {
                fileContentRevision += 1
                record = (file.content, file.content.utf8.count, fileContentRevision)
                sentFileContents[file.id] = record
                fileContents[file.id.uuidString] = file.content
            }
            return ["id": file.id.uuidString, "name": file.name, "bytes": record.bytes, "revision": record.revision]
        }
        let messages: [[String: Any]] = value.messages.map { message in
            var message = message
            message.limitACPChildLinks(to: acpChildIDs)
            let generatedFiles = message.generatedFiles ?? []
            let files = generatedFiles.map { file -> [String: Any] in
                let metadata = fileMetadata(file)
                versionsByName[file.name, default: []].append(metadata)
                return metadata
            }
            let references: [[String: Any]] = message.references.map { ref in
                var item: [String: Any] = ["title": ref.title, "url": ref.url?.absoluteString ?? ""]
                let icon = favicon(ref.url?.absoluteString)
                if !icon.isEmpty { item["icon"] = icon }
                return item
            }
            let searchSources: [[String: Any]] = (message.searchSources ?? []).map { source in
                var item: [String: Any] = ["id": source.id, "title": source.title, "url": source.url.absoluteString]
                if let excerpt = source.excerpt { item["excerpt"] = excerpt }
                let icon = favicon(source.url.absoluteString)
                if !icon.isEmpty { item["icon"] = icon }
                return item
            }
            var result: [String: Any] = [
                "id": message.id.uuidString, "role": message.role, "text": message.text,
                "tableWidths": message.tableWidths ?? [:],
                "providerName": message.providerName ?? acpChild?.displayTitle ?? provider.name, "quote": encoded(message.quote),
                "references": references, "source": message.source ?? "",
                "sourceURL": message.sourceURL?.absoluteString ?? "", "reasoning": message.reasoning ?? "",
                "researchTasks": message.displayedResearchTasks.map { task -> [String: Any] in
                    var data: [String: Any] = ["title": task.title, "status": task.status, "findings": task.findings ?? "",
                                               "events": encoded(task.events ?? [])]
                    if let id = task.thread?.id { data["childID"] = id.uuidString }
                    return data
                },
                "searchSources": searchSources, "searchStatus": message.searchStatus ?? "",
                "generatedFiles": files, "clarification": encoded(message.clarification),
                "followups": message.followups ?? []
            ]
            result["agentTools"] = encoded(message.agentTools ?? [])
            result["agentBlocks"] = encoded(message.agentBlocks)
            result["acpDirected"] = encoded(message.acpDirected)
            result["agentPlan"] = encoded(message.agentPlan ?? [])
            result["agentNotice"] = message.agentNotice ?? ""
            result["agentStopReason"] = message.agentStopReason ?? ""
            result["command"] = message.command ?? ""
            result["canRewind"] = ai.canRewindMessage(message.id, tab: owner)
            result["goalPrompt"] = message.goalPrompt == true
            result["visibleInTranscript"] = message.isVisibleInTranscript
            if let name = message.providerName, name.hasSuffix(" · Agent 默认") {
                result["providerName"] = String(name.dropLast(" · Agent 默认".count))
            }
            if message.role == "user" {
                result["agentBrand"] = ""
            } else if let name = message.providerName,
                      let match = ai.providers.first(where: { $0.agent != nil && ($0.name == name || name.hasPrefix($0.name + " · ")) }) {
                result["agentBrand"] = match.agent?.iconPreset ?? "chat"
            } else if message.providerName == nil || message.providerName == provider.name {
                result["agentBrand"] = provider.agent?.iconPreset ?? "chat"
            } else {
                result["agentBrand"] = "chat"
            }
            result["attachments"] = message.attachments.map { attachment -> [String: Any] in
                var item: [String: Any] = ["id": attachment.id.uuidString, "name": attachment.name,
                                           "image": attachment.isImage, "unavailable": attachment.contentUnavailable]
                if attachment.isImage, let image = thumbnail(for: attachment) { item["thumbnail"] = image }
                return item
            }
            result["timestamp"] = message.timestamp.map { Self.timestampFormatter.string(from: $0) } ?? ""
            result["searchVisible"] = AISearchEvidence.isVisible(message)
            result["phase"] = value.requestID != nil && message.id == value.messages.last?.id ? (value.phase ?? .waiting).title : ""
            result["versions"] = Dictionary(generatedFiles.map { ($0.id.uuidString, versionsByName[$0.name] ?? []) },
                                             uniquingKeysWith: { _, latest in latest })
            return result
        }
        if !mermaidLoaded && value.messages.contains(where: { $0.text.contains("mermaid") }) {
            mermaidLoaded = true
            web.evaluateJavaScript(AIMarkdownView.asset("mermaid.js") ?? "", in: nil, in: .defaultClient) { [weak self] _ in self?.update() }
        }
        markdown.sources = value.messages.flatMap { $0.searchSources ?? [] }
        let files: [[String: Any]] = (ai.draftFiles[owner] ?? []).map {
            var item: [String: Any] = ["id": $0.id.uuidString, "name": $0.name, "unavailable": $0.contentUnavailable]
            if $0.isImage, let image = thumbnail(for: $0) { item["image"] = image }
            return item
        }
        var thumbnailIDs = Set((ai.draftFiles[owner] ?? []).map(\.id))
        for message in value.messages {
            for attachment in message.attachments where attachment.isImage { thumbnailIDs.insert(attachment.id) }
        }
        thumbnails = thumbnails.filter { thumbnailIDs.contains($0.key) }
        let resolved = provider.resolved(for: ai.model(for: owner), searching: true)
        let native = resolved.nativeSearch.definition(protocol: resolved.apiProtocol) != nil
        let sources: [[String: Any]] = [
            ["id": AISearchChoice.automatic.rawValue, "title": "自动", "enabled": true],
            ["id": AISearchChoice.native.rawValue, "title": native ? "模型原生搜索" : "模型原生搜索（未启用）", "enabled": native],
            ["id": AISearchChoice.deepSeek.rawValue, "title": ai.searchConfiguration.map { "独立搜索 · \($0.name)" } ?? "独立搜索（未配置）", "enabled": ai.searchHasKey]
        ]
        if let request = ai.composerFocusRequests[owner] {
            if focusRequest != request { web.window?.makeFirstResponder(web) }
            focusRequest = request
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ai.composerFocusRequests[self.owner] == request else { return }
                self.ai.composerFocusRequests[self.owner] = nil
            }
        }
        var state: [String: Any] = ["owner": owner.uuidString, "conversation": value.id.uuidString]
        state["fullPage"] = fullPage
        state["filePreviewPolicy"] = AIFilePreviewWindow.policy
        state["ready"] = ai.ready(for: owner)
        if let id = ai.removedAgent(for: owner) {
            state["removedAgent"] = AIHistoryGroup.removedAgentName(id, session: value, removedAgents: ai.removedAgents)
            state["canRestoreRemovedAgent"] = ai.removedAgents[id]?.agent != nil || value.agentBinding != nil
        }
        state["provider"] = provider.name
        state["busy"] = value.requestID != nil
        state["agent"] = provider.agent != nil
        state["agentBrand"] = provider.agent?.iconPreset ?? ""
        state["agentDirectory"] = provider.agent?.directory ?? ""
        let directories = provider.agent == nil ? [] : ai.agentDirectories(for: owner)
        state["agentDirectories"] = directories
        state["agentDirectoryDefault"] = provider.agent?.directory == directories.first
        state["canChangeAgentDirectory"] = ai.canChangeAgentDirectory(for: owner)
        state["agentPermission"] = encoded(ai.agentPermission(for: owner))
        state["agentPermissionNeedsRebind"] = ai.agentPermissionNeedsRebind(owner)
        state["agentOptions"] = encoded(ai.agentOptions(for: owner))
        state["agentRebind"] = ai.agentNeedsRebind(owner)
        state["agentCommands"] = encoded(ai.agentCommands(for: owner))
        let connection = ai.agentState(for: owner)
        state["agentConnection"] = connection.status
        state["agentConnectionError"] = connection.error ?? ""
        state["agentConfiguring"] = ai.isConfiguringAgent(for: owner) || ai.isRewindingAgent(owner)
        state["newConversation"] = !value.hasContent
        state["canMigrate"] = child == nil && acpChild == nil && fileTask == nil &&
            referencePreparation == nil && ai.canMigrateConversation(for: owner)
        if let source = value.migrationSourceID {
            state["migrated"] = value.migrationNoticeDismissed != true
            state["migrationSource"] = ai.conversations[source] == nil ? "" : source.uuidString
        }
        if provider.agent == nil, let options = provider.reasoning(for: ai.model(for: owner)) {
            state["reasoningLevels"] = options.levels.map { ["value": $0, "name": $0] }
            state["reasoningEffort"] = ai.reasoningEffort(for: owner) ?? ""
        }
        state["permission"] = encoded(ai.permissions[owner])
        state["archived"] = value.isArchived == true
        state["messages"] = messages
        if let goal = value.goal {
            state["goal"] = ["text": goal.text, "phase": goal.phase.rawValue, "rounds": goal.rounds,
                             "running": ai.goalIsRunning(owner) || (goal.phase == .active && referencePreparation != nil && goal.rounds == 0),
                             "detail": goal.detail ?? "", "messageID": value.goalMessageID?.uuidString ?? ""] as [String: Any]
        } else {
            state["goal"] = NSNull()
        }
        var recentImages: [[String: Any]] = []
        var recentNames = Set<String>()
        for message in value.messages.reversed() where message.command == nil {
            for attachment in message.attachments.reversed() where attachment.isImage {
                guard recentImages.count < 12, recentNames.insert(attachment.name).inserted else { continue }
                var item: [String: Any] = ["id": attachment.id.uuidString, "name": attachment.name,
                                           "messageID": message.id.uuidString]
                if let image = thumbnail(for: attachment) { item["thumbnail"] = image }
                recentImages.append(item)
            }
        }
        state["recentImages"] = recentImages
        state["error"] = value.error ?? ""
        state["retryConnection"] = provider.agent != nil && value.error != nil &&
            value.requestID == nil && connection != .ready
        state["storageError"] = ai.storageError ?? ""
        state["fileError"] = fileError ?? ""
        state["loadingFiles"] = fileTask != nil
        state["preparingReferences"] = referencePreparation != nil && child == nil && acpChild == nil
        state["draft"] = ai.drafts[owner] ?? ""
        state["draftRevision"] = draftRevision
        if let selection = ai[composerSelection: owner] {
            state["selection"] = ["start": selection.start, "end": selection.end,
                                  "scroll": selection.scroll, "focused": selection.focused] as [String: Any]
        }
        state["quote"] = encoded(ai.draftQuotes[owner])
        state["files"] = files
        state["references"] = (ai.draftReferences[owner] ?? []).map(\.uuidString)
        let loadedReferences = store.loadedReferencePages
        state["closedReferences"] = closedReferences.map { ref in
            var item: [String: Any] = ["id": ref.id.uuidString, "title": ref.title,
                                       "available": loadedReferences.contains(where: ref.matches)]
            let icon = favicon(ref.url?.absoluteString)
            if !icon.isEmpty { item["icon"] = icon }
            return item
        }
        state["pages"] = pages.map { page in
            var item: [String: Any] = ["id": page.id.uuidString, "title": page.title, "address": page.address]
            let icon = favicon(page.address)
            if !icon.isEmpty { item["icon"] = icon }
            return item
        }
        state["edit"] = ai.pendingEdits[owner]?.messageID.uuidString ?? ""
        state["fork"] = ai.pendingEdits[owner]?.fork == true
        state["queue"] = (ai.queuedMessages[owner] ?? []).map {
            ["id": $0.id.uuidString, "question": $0.question, "files": $0.attachments.count,
             "needsPageRemoval": $0.needsPageRemoval] as [String: Any]
        }
        state["paused"] = ai.pausedQueues.contains(owner)
        state["reading"] = encoded(ai.readingPosition(for: value.id))
        state["focus"] = focusRequest?.uuidString ?? ""
        state["chatFontSize"] = store.settings.chatFontSize
        state["chatContentWidth"] = store.settings.chatContentWidth
        state["sendWithCommand"] = store.settings.aiSendWithCommand
        state["revealDuration"] = store.settings.aiRevealDuration
        state["revealWidth"] = store.settings.aiRevealWidth
        state["expandTaskProcess"] = store.settings.aiExpandTaskProcess
        state["providers"] = ai.providers.map { ["id": $0.id.uuidString, "name": $0.name,
            "models": $0.agent == nil ? $0.models : [], "agent": $0.agent != nil,
            "migrationTarget": ai.canMigrate(to: $0)] as [String: Any] }
        state["chatAgents"] = ai.providers.filter { $0.agent?.enabled == true }.map {
            ["id": $0.id.uuidString, "name": $0.name, "brand": $0.agent?.iconPreset ?? ""]
        }
        state["providerID"] = provider.id.uuidString
        state["model"] = ai.model(for: owner)
        state["searchEnabled"] = ai.searchEnabled(for: owner)
        state["searchSource"] = ai.searchChoice(for: owner).rawValue
        state["searchSources"] = sources
        state["automaticSearchTitle"] = ai.automaticSearchTitle(for: owner)
        state["colors"] = PerchTheme.shared.selection.webColors
        state["parentConversation"] = parent.id.uuidString
        state["parentTitle"] = parent.hasHistory ? parent.title : ""
        let tasks = childID.map { id in
            parent.messages.first { $0.researchTasks?.contains { $0.thread?.id == id } == true }?.researchTasks ?? []
        } ?? parent.messages.flatMap { $0.researchTasks ?? [] }
        var children = tasks.compactMap { task -> [String: String]? in
            task.thread.map { ["id": $0.id.uuidString, "title": task.title, "status": $0.phase != nil ? "running" : task.status] }
        }
        if child == nil {
            children += acpChildren.filter { $0.parentID == acpChild?.parentID || (acpChild != nil && $0.parentID == acpChild?.id) }.map {
                ["id": $0.id.uuidString, "title": $0.displayTitle,
                 "status": ai.acpChildPermission($0.id, owner: owner) != nil ? "requires_action" : ($0.status ?? "unknown"),
                 "nested": $0.parentID != nil && $0.parentID == acpChild?.id ? "true" : ""]
            }
        }
        state["children"] = children
        if let thread, let child {
            state["child"] = thread.id.uuidString
            state["childTitle"] = child.title
            state["childStatus"] = child.status
            state["childCanSend"] = child.status != "running" && !continuing
            state["childCanStop"] = continuing || child.status == "running"
            state["ready"] = true
            state["draft"] = thread.draft
            state["reading"] = encoded(thread.reading)
            state["files"] = []; state["pages"] = []; state["references"] = []; state["closedReferences"] = []
            state["queue"] = []; state["quote"] = NSNull(); state["selection"] = NSNull()
            state["edit"] = ""; state["focus"] = ""; state["fileError"] = ""; state["loadingFiles"] = false
            state["permission"] = NSNull(); state["retryConnection"] = false
        } else if let acpChild {
            let permission = ai.acpChildPermission(acpChild.id, owner: owner)
            state["child"] = acpChild.id.uuidString
            state["childTitle"] = acpChild.displayTitle
            state["childStatus"] = permission != nil ? "requires_action" : (acpChild.status ?? "unknown")
            state["childCanSend"] = false
            state["childCanStop"] = parent.isArchived != true && acpChild.canCancel &&
                (acpChild.status == "running" || acpChild.status == "requires_action" || permission != nil)
            state["acpChild"] = true
            state["childModelLabel"] = acpChild.modelLabel ?? ""
            state["ready"] = true; state["draft"] = ""; state["reading"] = encoded(acpChild.reading)
            state["files"] = []; state["pages"] = []; state["references"] = []; state["closedReferences"] = []
            state["queue"] = []; state["quote"] = NSNull(); state["selection"] = NSNull()
            state["edit"] = ""; state["focus"] = ""; state["fileError"] = ""; state["loadingFiles"] = false
            state["permission"] = encoded(permission); state["retryConnection"] = false
            var parents: [[String: String]] = [], seen: Set<UUID> = [acpChild.id]
            var ancestor = acpChild.parentID
            while let id = ancestor, seen.insert(id).inserted, let entry = acpChildren.first(where: { $0.id == id }) {
                parents.append(["id": id.uuidString, "title": entry.displayTitle])
                ancestor = entry.parentID
            }
            state["childAncestors"] = Array(parents.reversed())
        }
        for id in sentFileContents.keys.filter({ !currentFiles.contains($0) }) {
            sentFileContents.removeValue(forKey: id)
            fileContents[id.uuidString] = NSNull()
        }
        state["fileContents"] = fileContents
        InternalPage.update(state, web: web)
    }
    private func focus() { focusRequest = UUID() }
    private func cancelFiles() { fileTask?.cancel(); fileTask = nil; fileTaskID = nil }
    private func fail(_ error: Error) { fileError = (error as? PerchError)?.message ?? error.localizedDescription; update() }
    var sourceTabID: UUID?
    func newChat(group: AIHistoryGroup? = nil) {
        guard let store else { return }
        cancelFiles(); fileError = nil
        store.newChat(group: group, tabID: sourceTabID)
    }
    func extendContextMenu(_ menu: NSMenu) {
        let index = menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifierReload" }
        if let index { menu.removeItem(at: index) }
        var insertion = index ?? menu.items.count
        let beforeTable = insertion
        insertion = markdown.extendTableMenu(menu, before: insertion)
        if insertion != beforeTable, insertion > 0 {
            menu.insertItem(.separator(), at: insertion); insertion += 1
        }
        let item = NSMenuItem(title: "导出为 Markdown", action: #selector(exportFromMenu), keyEquivalent: "")
        item.target = self; item.isEnabled = !session.messages.isEmpty
        item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        item.showImageIfSupported()
        menu.insertItem(item, at: insertion)
    }
    @objc private func exportFromMenu() { exportMarkdown() }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(exportFromMenu) || !session.messages.isEmpty
    }
    func exportMarkdown(conversation id: UUID? = nil) {
        guard let store, let window = web.window, window.attachedSheet == nil else { return }
        let selected: AISession
        if let id {
            guard let value = ai.sessions.values.first(where: { $0.id == id }) ?? ai.conversations[id] else { return }
            selected = value
        } else if let childID, let child = session.acpChildren?.first(where: { $0.id == childID }) {
            selected = AISession(id: child.id, messages: child.messages, summaryTitle: child.displayTitle,
                                 acpChildren: session.acpChildren)
        } else if let childID, let child = ai.subagent(childID, owner: owner), let thread = child.thread {
            selected = AISession(id: thread.id, messages: thread.messages, summaryTitle: child.title)
        } else { selected = session }
        guard !selected.messages.isEmpty else { return }
        let export = AIConversationMarkdownExport(selected, includeSubagents: store.settings.aiExportSubagents)
        let panel: NSSavePanel
        if export.isDirectory {
            let folder = NSOpenPanel()
            folder.canChooseDirectories = true; folder.canChooseFiles = false; folder.canCreateDirectories = true
            folder.prompt = "导出"
            folder.message = "选择保存「\(export.name)」会话目录的位置。"
            panel = folder
        } else {
            panel = NSSavePanel()
            panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
            panel.nameFieldStringValue = export.name + ".md"
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try export.write(to: url) }
            catch { self?.fail(error) }
        }
    }
    private func addFiles(_ added: [AIAttachment], owner: UUID) throws {
        let existing = ai.draftFiles[owner] ?? []
        guard existing.count + added.count <= 5, (existing + added).reduce(0, { $0 + $1.data.count }) <= 12 * 1024 * 1024 else {
            throw PerchError("最多添加 5 个文件，总大小不能超过 12 MB。")
        }
        var used = Set(existing.map(\.name))
        let unique = added.map { file -> AIAttachment in
            let extensionPart = (file.name as NSString).pathExtension
            let stem = (file.name as NSString).deletingPathExtension
            var name = file.name, suffix = 2
            while used.contains(name) {
                name = extensionPart.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(extensionPart)"
                suffix += 1
            }
            used.insert(name)
            return name == file.name ? file : AIAttachment(id: file.id, name: name, data: file.data, text: file.text, mime: file.mime)
        }
        ai.draftFiles[owner] = existing + unique; fileError = nil
    }
    private func attach() {
        guard canEdit, fileTask == nil else { return }
        let panel = NSOpenPanel(), owner = owner, conversation = session.id
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.message = "添加文本、代码、PDF 或图片（最多 5 个文件，共 12 MB）"
        panel.begin { [weak self] response in
            guard let self, response == .OK, self.owner == owner, self.session.id == conversation else { return }
            let urls = panel.urls
            self.loadFiles { try urls.map(AIAttachment.read) }
        }
    }
    private func chooseAgentDirectory() {
        guard fileTask == nil, ai.canChangeAgentDirectory(for: owner), let store else { return }
        let panel = NSOpenPanel(), originalOwner = owner, originalSession = ai.sessions[owner]?.id
        let provider = ai.provider(for: owner), selectedTab = sourceTabID ?? store.selected
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: provider.agent!.directory, isDirectory: true)
        panel.prompt = "选择"
        panel.message = session.hasContent ? "选择工作目录后，将保留原对话并创建副本" : "选择当前对话的工作目录"
        presentDirectoryPanel(panel, web.window) { [weak self] url in
            guard let self, let url, self.web.window != nil,
                  self.owner == originalOwner, self.ai.sessions[originalOwner]?.id == originalSession,
                  self.ai.provider(for: originalOwner) == provider,
                  selectedTab.map({ store.isPageVisible($0) }) ?? (store.selected == nil),
                  store.chatOwner(for: selectedTab) == originalOwner,
                  self.fileTask == nil, self.ai.canChangeAgentDirectory(for: originalOwner) else { return }
            self.applyAgentDirectory(url.path)
        }
    }
    private func applyAgentDirectory(_ directory: String) {
        guard fileTask == nil, ai.canChangeAgentDirectory(for: owner), let store else { return }
        do {
            let destination = try ai.setAgentDirectory(directory, for: owner)
            if destination != owner, let id = ai.sessions[destination]?.id {
                if fullPage { store.openChat(owner: destination, sourceTabID: sourceTabID) }
                else { store.openSidebarConversation(id, tabID: sourceTabID ?? store.selected) }
            }
            ai.configureAgent(tab: destination)
            update()
        } catch { fail(error) }
    }
    private func loadFiles(_ read: @escaping @Sendable () throws -> [AIAttachment]) {
        guard canEdit, fileTask == nil else { return }
        let owner = owner, conversation = session.id, taskID = UUID()
        fileTaskID = taskID
        fileTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.fileTaskID == taskID { self.fileTask = nil; self.fileTaskID = nil; self.update() } }
            do {
                let added = try await Task.detached(operation: read).value
                guard !Task.isCancelled, self.owner == owner, self.session.id == conversation, self.canEdit,
                      let store = self.store,
                      owner == AIController.homeID || owner == store.fullChatOwner || store.tabs.contains(where: { $0.id == owner || $0.aiOwner == owner }) else { return }
                try self.addFiles(added, owner: owner)
            } catch { if !Task.isCancelled { self.fail(error) } }
        }
        update()
    }
    private func dropFiles(_ body: [String: Any]) {
        guard canEdit, fileTask == nil else { return }
        if let error = body["error"] as? String {
            fail(PerchError(String(error.prefix(256)))); return
        }
        guard let files = body["files"] as? [[String: String]], (1...5).contains(files.count),
              files.reduce(0, { $0 + ($1["data"]?.utf8.count ?? 0) }) <= 40 * 1024 * 1024 else {
            fail(PerchError("最多添加 5 个文件，总大小不能超过 12 MB。")); return
        }
        loadFiles {
            try files.map { file in
                guard let name = file["name"], !name.isEmpty, name.count <= 1024,
                      let encoded = file["data"], encoded.utf8.count <= 8 * 1024 * 1024,
                      let data = Data(base64Encoded: encoded) else { throw PerchError("拖入的文件无法读取或超过 6 MB。") }
                let type = UTType(filenameExtension: (name as NSString).pathExtension) ??
                    file["type"].flatMap { UTType(mimeType: $0) }
                return try AIAttachment.read(data, name: name, type: type)
            }
        }
    }
    private func send(goalID: UUID? = nil) {
        var handedOff = false
        defer {
            if let goalID, !handedOff {
                ai.blockGoal(owner, id: goalID, reason: fileError ?? session.error ?? "目标无法开始，请检查模型或附件后继续。")
            }
        }
        guard let store, canEdit else { return }
        guard !ai.isRewindingAgent(owner), !ai.isConfiguringAgent(for: owner) else {
            fail(PerchError("Agent 配置正在更新，请稍候。")); return
        }
        guard ai.ready(for: owner) else { fail(PerchError("当前模型或 Agent 未就绪，请检查配置。")); return }
        guard fileTask == nil, referencePreparation == nil else {
            fail(PerchError("正在准备附件或网页引用，请稍候。")); return
        }
        if let goalID { guard session.goal?.id == goalID, session.goal?.phase == .active else { return } }
        let text = goalID == nil ? (ai.drafts[owner] ?? "") : (session.goal?.text ?? "")
        let files = ai.draftFiles[owner] ?? []
        if let unavailable = files.first(where: \.contentUnavailable) {
            fail(PerchError("附件「\(unavailable.name)」不可用，请移除或重新添加。")); return
        }
        guard text.count <= 8000 else { fail(PerchError("问题最多 8,000 字。")); return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { return }
        let references = ai.draftReferences[owner] ?? []
        var pages = references.compactMap { store.referenceBrowser($0) }
        guard pages.count == references.count else { fail(PerchError("引用的网页无法加载，请移除引用或稍后重试。")); return }
        for reference in ai.draftClosedReferences[owner] ?? [] {
            guard let browser = store.loadedReferencePages.first(where: reference.matches) else {
                fail(PerchError("引用「\(reference.title)」的原页面已不可用，请移除或重新选择。")); return
            }
            if !pages.contains(where: { $0 === browser }) { pages.append(browser) }
        }
        let ready: (Browser) -> Bool = { $0.webView.url != nil && !$0.webView.isLoading && $0.pageFrames.mainToken != nil }
        if pages.contains(where: { !ready($0) }) {
            handedOff = true
            let owner = owner, conversation = session.id, preparationID = UUID()
            referencePreparationID = preparationID
            referencePreparation = Task { @MainActor [weak self] in
                guard let self else { return }
                var hosts: [(Browser, NSWindow)] = []
                for browser in pages where browser.pageContainer?.window?.isVisible != true && browser.agentCaptureHost == nil {
                    let web = browser.webView
                    let size = web.bounds.width > 0 && web.bounds.height > 0 ? web.bounds.size : NSSize(width: 1024, height: 768)
                    web.frame = NSRect(origin: .zero, size: size)
                    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
                    window.alphaValue = 0; window.ignoresMouseEvents = true
                    window.isExcludedFromWindowsMenu = true; window.collectionBehavior = [.transient, .ignoresCycle]
                    browser.agentCaptureHost = window.contentView
                    browser.mountWebView(); window.orderBack(nil)
                    hosts.append((browser, window))
                }
                let deadline = Date().addingTimeInterval(15)
                while Date() < deadline, !Task.isCancelled, self.owner == owner, self.session.id == conversation,
                      pages.contains(where: { !ready($0) }) {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                for (browser, window) in hosts {
                    if browser.pageContainer?.window?.isVisible != true { browser.agentCaptureHost = nil; browser.mountWebView() }
                    window.orderOut(nil)
                }
                guard self.referencePreparationID == preparationID else { return }
                self.referencePreparation = nil; self.referencePreparationID = nil
                guard !Task.isCancelled, self.owner == owner, self.session.id == conversation else { return }
                if pages.allSatisfy({ ready($0) }) { self.send(goalID: goalID) }
                else {
                    let reason = "引用的网页加载超时，请稍后重试或在原标签页查看后再引用。"
                    if let goalID { self.ai.blockGoal(owner, id: goalID, reason: reason) }
                    self.fail(PerchError(reason))
                }
            }
            return
        }
        if ai.needsNativeRewind(owner) {
            let owner = owner, conversation = session.id
            Task { @MainActor [weak self] in
                guard let self, self.owner == owner, self.session.id == conversation,
                      !self.ai.isRewindingAgent(owner) else { return }
                do {
                    try await self.ai.rewindAgentForPendingEdit(owner)
                    if self.owner == owner, self.session.id == conversation { self.send(goalID: goalID) }
                } catch {
                    if self.owner == owner, self.session.id == conversation {
                        self.fail(PerchError((error as? PerchError)?.message ?? "Agent 回滚失败，原会话和草稿已保留。"))
                    }
                }
                self.update()
            }
            return
        }
        if ai.send(text, tab: owner, browser: nil, usePage: false, attachments: files, pages: pages,
                   availablePageProvider: { [weak store] in store?.loadedReferencePages ?? [] },
                   origin: !fullPage && store.browser != nil ? .web : .chat,
                   sidebarURL: fullPage ? nil : store.currentPageURL, quote: ai.draftQuotes[owner], goalID: goalID) {
            handedOff = true
            ai.drafts[owner] = ""; ai.draftFiles[owner] = []; ai.draftReferences[owner] = []
            ai.draftClosedReferences[owner] = []; ai.draftQuotes[owner] = nil; fileError = nil
        } else { fail(PerchError(session.error ?? "消息未能发送，草稿已保留。请检查模型、附件和当前会话状态。")) }
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard InternalPage.accepts(message, web: web, matches: Self.matchesChatURL),
              let body = message.body as? [String: Any], let action = body["action"] as? String, let store else { return }
        if action == "ready" {
            ready = true
            sentFileContents.removeAll()
            web.callAsyncJavaScript("window.perchDiagramStyle(css)", arguments: ["css": AIDiagram.assets.style],
                                    in: nil, in: .defaultClient, completionHandler: nil)
            update(); return
        }
        if action == "markdown", let payload = body["payload"] as? [String: Any],
           let resize = payload["tableResize"] as? [String: Any],
           let parent = (payload["parentConversation"] as? String).flatMap(UUID.init(uuidString:)),
           let messageID = (payload["messageID"] as? String).flatMap(UUID.init(uuidString:)),
           let key = resize["key"] as? String, let widths = resize["widths"] as? [Double] {
            ai.rememberTableWidths(conversationID: parent, messageID: messageID, key: key, widths: widths)
            update(); return
        }
        guard body["owner"] as? String == owner.uuidString else { return }
        let id = (body["id"] as? String).flatMap(UUID.init(uuidString:))
        let parentID = session.id
        markdown.tableResize = id.map { messageID in
            { [weak ai = self.ai] key, widths in
                ai?.rememberTableWidths(conversationID: parentID, messageID: messageID, key: key, widths: widths)
            }
        }
        if action == "conversationPath" {
            guard web.window != nil, body["parent"] as? String == session.id.uuidString else { return }
            if body["id"] != nil {
                guard let id, ai.subagent(id, owner: owner) != nil ||
                    session.acpChildren?.contains(where: { $0.id == id }) == true else { return }
            }
            if childID != id {
                if childID != nil { markdown.citationPreview.close() }
                childID = id; childParent = session.id; draftRevision = 0
            }
            update()
            return
        }
        let child = childID.flatMap { ai.subagent($0, owner: owner)?.thread }
        if let acpChild = session.acpChildren?.first(where: { $0.id == childID }) {
            guard body["conversation"] as? String == acpChild.id.uuidString else { return }
            switch action {
            case "reading":
                guard let id, acpChild.messages.contains(where: { $0.id == id }),
                      let offset = body["offset"] as? Double, offset.isFinite else { return }
                ai.rememberACPChild(acpChild.id, owner: owner, reading: AIReadingPosition(messageID: id, offset: offset))
            case "stop":
                guard web.window != nil else { return }
                ai.stopSubagent(acpChild.id, owner: owner)
            case "permission":
                guard web.window != nil, let id, let option = body["option"] as? String else { return }
                ai.answerACPChild(acpChild.id, owner: owner, permission: id, option: option)
            case "copy":
                guard let value = acpChild.messages.first(where: { $0.id == id })?.text else { return }
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
            case "open":
                if let raw = body["url"] as? String, let url = URLInput.parse(raw, search: false) { store.openReferencedPage(url, from: sourceTabID) }
            case "markdown":
                if let payload = body["payload"] as? [String: Any] { markdown.handle(payload, web: web) }
            default: break
            }
            return
        }
        guard body["conversation"] as? String == (child?.id ?? session.id).uuidString else {
            if action == "send" { fail(PerchError("会话刚刚切换，请确认输入框内容后重新发送。")) }
            return
        }
        if let child {
            switch action {
            case "reading":
                guard let id, child.messages.contains(where: { $0.id == id }),
                      let offset = body["offset"] as? Double, offset.isFinite else { return }
                let position = AIReadingPosition(messageID: id, offset: offset)
                guard child.reading != position else { return }
                ai.updateSubagent(child.id, owner: owner) { $0.reading = position }
            case "draft", "send":
                guard web.window != nil, canEdit, let text = body["text"] as? String, text.utf8.count <= 256_000,
                      let revision = body["revision"] as? Int, revision >= draftRevision else { return }
                draftRevision = revision
                ai.updateSubagent(child.id, owner: owner) { $0.draft = text }
                if action == "send" {
                    if text.count <= 8000 { ai.sendSubagent(child.id, owner: owner) }
                    else { ai.updateSubagent(child.id, owner: owner) { $0.error = "问题最多 8,000 字。" } }
                }
                update()
            case "stop":
                ai.stopSubagent(child.id, owner: owner)
            case "copy":
                guard let value = child.messages.first(where: { $0.id == id })?.text else { return }
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
            case "open":
                if let raw = body["url"] as? String, let url = URLInput.parse(raw, search: false) { store.openReferencedPage(url, from: sourceTabID) }
            case "markdown":
                if let payload = body["payload"] as? [String: Any] {
                    if let selected = child.messages.first(where: { $0.id == id }) { markdown.sources = selected.searchSources ?? [] }
                    markdown.handle(payload, web: web)
                }
            default: break
            }
            return
        }
        if action == "inputState", let start = body["start"] as? Int, let end = body["end"] as? Int,
           let scroll = body["scroll"] as? Double, start >= 0, end >= start, scroll.isFinite {
            ai[composerSelection: owner] = (start, end, max(0, scroll), body["focused"] as? Bool == true)
            return
        }
        if action == "reading", let id, let offset = body["offset"] as? Double, offset.isFinite {
            ai.rememberReadingPosition(AIReadingPosition(messageID: id, offset: offset), conversation: session.id)
            return
        }
        guard web.window != nil else { return }
        switch action {
        case "restoreRemovedAgent":
            do { try ai.restoreRemovedAgent(for: owner); fileError = nil; update() } catch { fail(error) }
        case "continueRemovedAgent":
            guard let id, let destination = ai.continueRemovedAgent(for: owner, with: id) else { return }
            if fullPage { store.openChat(conversation: destination, sourceTabID: sourceTabID) }
            else { store.openSidebarConversation(destination, tabID: sourceTabID) }
        case "agentConfig":
            ai.configureAgent(tab: owner, option: body["option"] as? String, value: body["value"] as? String)
        case "agentPermission":
            if let option = body["option"] as? String, let value = body["value"] as? String {
                ai.selectAgentPermission(option, value: value, owner: owner)
            }
        case "refreshAgent":
            ai.refreshAgent(tab: owner)
        case "chatDisplay":
            var next = store.settings
            if let fontSize = body["fontSize"] as? Double, fontSize.isFinite {
                next.chatFontSize = max(BrowserSettings.chatFontSizeRange.lowerBound,
                                        min(BrowserSettings.chatFontSizeRange.upperBound, fontSize))
            }
            if let width = body["contentWidth"] as? Double, width.isFinite {
                let clamped = max(BrowserSettings.chatContentWidthRange.lowerBound,
                                  min(BrowserSettings.chatContentWidthRange.upperBound, Int(width.rounded())))
                next.chatContentWidth = clamped
            }
            if next != store.settings {
                do { try store.saveSettings(next) } catch { fail(error) }
            }
            update()
        case "permission":
            if let id, let option = body["option"] as? String {
                ai.answerPermission(option, permissionID: id, tab: owner)
            }
        case "draft", "send":
            guard canEdit, let text = body["text"] as? String, let revision = body["revision"] as? Int else { return }
            guard revision >= draftRevision else {
                if action == "send" { fail(PerchError("草稿状态刚刚更新，请确认内容后重新发送。")) }
                return
            }
            draftRevision = revision
            ai.updateUserDraft(text, owner: owner, origin: !fullPage && store.browser != nil ? .web : .chat)
            if action == "send" { send() }
        case "stop": ai.stop(owner)
        case "goal":
            guard canEdit, let op = body["op"] as? String else { return }
            switch op {
            case "set", "edit":
                guard let revision = body["revision"] as? Int, revision >= draftRevision,
                      let text = body["text"] as? String else { return }
                draftRevision = revision
                let origin: AIConversationOrigin = !fullPage && store.browser != nil ? .web : .chat
                guard let id = ai.setGoal(text, tab: owner, edit: op == "edit", origin: origin,
                                          sidebarURL: fullPage ? nil : store.currentPageURL) else {
                    fail(PerchError("无法设置目标：请检查目标长度、现有目标和待发送消息。"))
                    return
                }
                ai.updateUserDraft("", owner: owner, origin: origin)
                send(goalID: id)
            case "pause": ai.pauseGoal(owner)
            case "resume":
                guard referencePreparation == nil else { return }
                ai.resumeGoal(owner) { send(goalID: $0) }
            case "clear": ai.clearGoal(tab: owner)
            default: break
            }
        case "newChat": newChat()
        case "attachAttachment":
            guard canEdit, let id,
                  let messageID = (body["messageID"] as? String).flatMap(UUID.init(uuidString:)),
                  let message = session.messages.first(where: { $0.id == messageID }),
                  let file = message.attachments.first(where: { $0.id == id && $0.isImage }) else { return }
            do {
                try addFiles([AIAttachment(name: file.name, data: file.data, text: nil, mime: file.mime)], owner: owner)
            } catch { fail(error) }
        case "attach": attach()
        case "agentDirectory":
            if let directory = body["directory"] as? String {
                guard ai.agentDirectories(for: owner).contains(directory) else { return }
                applyAgentDirectory(directory)
            } else { chooseAgentDirectory() }
        case "dropFiles": dropFiles(body)
        case "pasteImage":
            guard canEdit else { return }
            do { if let file = try AIAttachment.pasteImage(.general) { try addFiles([file], owner: owner) } }
            catch { fail(error) }
        case "removeFile": if canEdit { ai.draftFiles[owner]?.removeAll { $0.id == id } }
        case "openAttachment":
            guard let id, let file = attachment(id: id, messageID: (body["messageID"] as? String).flatMap(UUID.init(uuidString:))) else { return }
            openAttachment(file)
        case "attachmentMenu":
            guard let id, let file = attachment(id: id, messageID: (body["messageID"] as? String).flatMap(UUID.init(uuidString:))),
                  let x = body["x"] as? Double, let y = body["y"] as? Double, x.isFinite, y.isFinite else { return }
            let point = InternalPage.nativeRect(CGRect(x: x, y: y, width: 0, height: 0), web: web).origin
            guard web.bounds.contains(point) else { return }
            presentLocalFileMenu(attachmentMenu(file), point, web)
        case "previewAttachment":
            guard let id else { return }
            let file: AIAttachment?
            if let messageValue = body["messageID"] {
                guard let value = messageValue as? String, let messageID = UUID(uuidString: value) else { return }
                file = session.messages.first(where: { $0.id == messageID })?
                    .attachments.first(where: { $0.id == id && $0.isImage })
            } else {
                file = ai.draftFiles[owner]?.first(where: { $0.id == id && $0.isImage })
            }
            guard let file else { return }
            if AIImageViewer.open(file, from: web.window) == nil { fail(PerchError("图片无法读取。")) }
        case "removeReference": if canEdit { ai.draftReferences[owner]?.removeAll { $0 == id }; ai.draftClosedReferences[owner]?.removeAll { $0.id == id } }
        case "removeQuote":
            guard canEdit else { return }
            if let expected = body["text"] as? String {
                guard let quote = ai.draftQuotes[owner], quote.messageID == id, quote.text == expected else { return }
            }
            ai.draftQuotes[owner] = nil
        case "reference":
            guard canEdit, let id, let tab = store.tabs.first(where: { $0.id == id && !$0.address.isEmpty && !$0.isChat }),
                  URLInput.parseNavigation(tab.address, search: false) != nil else { return }
            if store.cachedBrowser(for: id) == nil { store.activate(id, select: false) }
            if let browser = store.cachedBrowser(for: id), browser.webView.bounds.isEmpty {
                browser.webView.frame = NSRect(x: 0, y: 0, width: 1024, height: 768)
            }
            if !(ai.draftReferences[owner] ?? []).contains(id) { ai.draftReferences[owner, default: []].append(id) }
        case "edit", "fork":
            guard let id, ai.editMessage(id, tab: owner, fork: action == "fork") != nil else { return }
            cancelFiles(); fileError = nil; focus()
        case "cancelEdit": cancelFiles(); ai.cancelEditing(owner); fileError = nil; focus()
        case "copy":
            guard let value = session.messages.first(where: { $0.id == id })?.text else { return }
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
        case "quote":
            let range = body["range"] as? [String: Int]
            let sourceRange = range.flatMap { value -> AIQuote.SourceRange? in
                guard let start = value["start"], let end = value["end"] else { return nil }
                return AIQuote.SourceRange(start: start, end: end)
            }
            guard let id, let text = body["text"] as? String,
                  ai.quoteSelection(text, messageID: id, tab: owner, sourceRange: sourceRange) else { return }
            focus()
        case "followup", "fillFollowup":
            guard let id, let text = body["text"] as? String else { return }
            if action == "fillFollowup" { ai.fillFollowup(text, messageID: id, tab: owner); focus() }
            else {
                _ = ai.sendFollowup(text, messageID: id, tab: owner,
                    availablePages: { [weak store] in store?.loadedReferencePages ?? [] },
                    origin: !fullPage && store.browser != nil ? .web : .chat, sidebarURL: fullPage ? nil : store.currentPageURL)
            }
        case "clarify":
            if let id, let answers = body["answers"] as? [String] {
                _ = ai.answerClarification(answers, messageID: id, tab: owner, availablePages: { [weak store] in store?.loadedReferencePages ?? [] })
            }
        case "restore": ai.restoreConversations([session.id])
        case "retryConnection":
            guard session.error != nil, session.requestID == nil, ai.provider(for: owner).agent != nil,
                  ai.agentState(for: owner) != .ready, !ai.isConfiguringAgent(for: owner) else { return }
            if session.isArchived == true { ai.restoreConversations([session.id]) }
            ai.refreshAgent(tab: owner)
        case "resumeQueue": ai.resumeQueue(owner)
        case "removeQueue": if let id { ai.removeQueuedMessage(id, tab: owner) }
        case "removeQueuePages": if let id { ai.removeUnavailableQueuedPages(id, tab: owner) }
        case "startQueueEdit": if let id { ai.beginEditingQueuedMessage(id, tab: owner) }
        case "endQueueEdit": if let id { ai.endEditingQueuedMessage(id, tab: owner) }
        case "updateQueue":
            if let id, let question = body["question"] as? String { ai.updateQueuedMessage(id, question: question, tab: owner) }
        case "model":
            if let id, let model = body["model"] as? String { ai.selectModel(model, provider: id, tab: owner) }
        case "migrateConversation":
            guard fileTask == nil, referencePreparation == nil,
                  let id, let model = body["model"] as? String,
                  let destination = ai.migrateConversation(for: owner, to: id, model: model) else {
                fail(PerchError("暂时无法迁移，请检查会话状态和目标配置。"))
                return
            }
            if fullPage { store.openChat(conversation: destination, sourceTabID: sourceTabID) }
            else { store.openSidebarConversation(destination, tabID: sourceTabID) }
        case "migrationSource":
            guard let source = session.migrationSourceID, ai.conversations[source] != nil else { return }
            if fullPage { store.openChat(conversation: source, sourceTabID: sourceTabID) }
            else { store.openSidebarConversation(source, tabID: sourceTabID) }
        case "dismissMigrationNotice": ai.dismissMigrationNotice(for: session.id)
        case "chatExecutor":
            if body["mode"] as? String == "chat" { ai.selectNewChatExecutor(nil, tab: owner) }
            else if let id { ai.selectNewChatExecutor(id, tab: owner) }
        case "reasoning":
            if let effort = body["value"] as? String { ai.selectReasoningEffort(effort, tab: owner) }
        case "modelCapabilities": ai.refreshModelCapabilities(tab: owner)
        case "searchEnabled": ai.setSearchEnabled(!ai.searchEnabled(for: owner), tab: owner)
        case "searchSource":
            if ai.provider(for: owner).agent == nil, let raw = body["source"] as? String,
               let source = AISearchChoice(rawValue: raw) { ai.setSearchSource(source, tab: owner) }
        case "settings":
            ai.select(ai.provider(for: owner).id)
            store.openSettings(.ai, groupID: sourceTabID.flatMap { store.detachedGroupID(for: $0) })
        case "agentErrorSettings":
            let provider = ai.provider(for: owner)
            guard session.error != nil, provider.agent != nil else { return }
            store.openAgentSettings(provider.id,
                suggestDeepSeekKey: session.error == ACPConnection.dshOfficialCredentialMissing,
                groupID: sourceTabID.flatMap { store.detachedGroupID(for: $0) })
        case "open":
            if let raw = body["url"] as? String, let url = URLInput.parse(raw, search: false) { store.openReferencedPage(url, from: sourceTabID) }
        case "openFile", "fileMenu":
            guard let id, let raw = body["path"] as? String,
                  let message = session.messages.first(where: { $0.id == id && $0.role == "assistant" }) else { return }
            let locations = (message.agentTools ?? []).flatMap { $0.locations ?? [] }
            guard !raw.isEmpty, message.text.contains(raw) || locations.contains(where: { $0.path == raw }) else { return }
            do {
                let target = locations.contains(where: { $0.path == raw }) ? URL(fileURLWithPath: raw).absoluteString : raw
                let url = try AILocalFileLink.resolve(target, directory: ai.provider(for: owner).agent?.directory, locations: locations)
                fileError = nil
                if action == "fileMenu" {
                    guard let x = body["x"] as? Double, let y = body["y"] as? Double,
                          x.isFinite, y.isFinite else { return }
                    let point = InternalPage.nativeRect(CGRect(x: x, y: y, width: 0, height: 0), web: web).origin
                    guard web.bounds.contains(point) else { return }
                    presentLocalFileMenu(localFileMenu(url), point, web)
                } else {
                    guard openLocalFile(url) else { throw PerchError("无法打开文件：\(url.lastPathComponent)") }
                }
            } catch { fail(error) }
        case "file": fileAction(body)
        case "markdown":
            // Share native exports, table/diagram viewers and citation previews with the existing renderer.
            if let payload = body["payload"] as? [String: Any] {
                if let id, let message = session.messages.first(where: { $0.id == id }) {
                    markdown.sources = message.searchSources ?? []
                }
                markdown.handle(payload, web: web)
            }
            return
        default: break
        }
        update()
    }
    private final class NativeMenuAction: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func activate(_ sender: Any?) { run() }
    }
    private func attachment(id: UUID, messageID: UUID?) -> AIAttachment? {
        if let messageID {
            return session.messages.first(where: { $0.id == messageID })?.attachments.first(where: { $0.id == id })
        }
        return ai.draftFiles[owner]?.first(where: { $0.id == id })
    }
    private func attachmentFileURL(_ file: AIAttachment) throws -> URL {
        guard !file.contentUnavailable else { throw PerchError("附件「\(file.name)」不可用。") }
        if let cached = attachmentFiles[file.id], FileManager.default.fileExists(atPath: cached.path) { return cached }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Perch Attachments", isDirectory: true)
            .appendingPathComponent(file.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeName = (file.name as NSString).lastPathComponent
        let url = folder.appendingPathComponent(safeName.isEmpty || safeName == "." || safeName == ".." ? "附件" : safeName)
        try file.data.write(to: url, options: .atomic)
        attachmentFiles[file.id] = url
        return url
    }
    private func openAttachment(_ file: AIAttachment) {
        do {
            let url = try attachmentFileURL(file)
            guard openLocalFile(url) else { throw PerchError("无法打开文件：\(file.name)") }
            fileError = nil; update()
        } catch { fail(error) }
    }
    private func saveAttachment(_ file: AIAttachment) {
        guard !file.contentUnavailable else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (file.name as NSString).lastPathComponent
        panel.canCreateDirectories = true
        let complete: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try file.data.write(to: url, options: .atomic) }
            catch { self?.fail(error) }
        }
        if let window = web.window { panel.beginSheetModal(for: window, completionHandler: complete) }
        else { panel.begin(completionHandler: complete) }
    }
    private func attachmentMenu(_ file: AIAttachment) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ run: @escaping () -> Void) {
            let action = NativeMenuAction(run)
            let item = menu.addItem(withTitle: title, action: #selector(NativeMenuAction.activate(_:)), keyEquivalent: "")
            item.target = action; item.representedObject = action
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.showImageIfSupported()
        }
        add("打开", "arrow.up.forward.square") { [weak self] in guard let self else { return }; self.openAttachment(file) }
        add("在 Finder 中显示", "folder") { [weak self] in
            guard let self else { return }
            do { self.revealLocalFile(try self.attachmentFileURL(file)) } catch { self.fail(error) }
        }
        add("另存为…", "square.and.arrow.down") { [weak self] in self?.saveAttachment(file) }
        menu.addItem(.separator())
        add("复制文件", "doc.on.doc") { [weak self] in
            guard let self else { return }
            do {
                let url = try self.attachmentFileURL(file)
                let board = NSPasteboard.general; board.clearContents(); board.writeObjects([url as NSURL])
            } catch { self.fail(error) }
        }
        if file.isImage {
            add("复制图片", "photo") {
                guard let image = NSImage(data: file.data) else { return }
                let board = NSPasteboard.general; board.clearContents(); board.writeObjects([image])
            }
        } else if let text = file.text {
            add("复制文本内容", "doc.text") {
                let board = NSPasteboard.general; board.clearContents(); board.setString(text, forType: .string)
            }
        }
        return menu.alignContextMenuIcons()
    }
    private func localFileMenu(_ url: URL) -> NSMenu {
        let menu = NSMenu()
        for (title, reveal) in [("打开", false), ("在 Finder 中显示", true)] {
            let action = NativeMenuAction { [weak self] in
                guard let self else { return }
                do {
                    let current = try AILocalFileLink.resolve(url.absoluteString, directory: nil)
                    if reveal { self.revealLocalFile(current) }
                    else if !self.openLocalFile(current) { throw PerchError("无法打开文件：\(current.lastPathComponent)") }
                    self.fileError = nil; self.update()
                } catch { self.fail(error) }
            }
            let item = menu.addItem(withTitle: title, action: #selector(NativeMenuAction.activate(_:)), keyEquivalent: "")
            item.target = action; item.representedObject = action
        }
        return menu
    }
    private func fileAction(_ body: [String: Any]) {
        guard let raw = body["message"] as? String, let messageID = UUID(uuidString: raw),
              let card = body["card"] as? String, let cardID = UUID(uuidString: card),
              let current = session.messages.first(where: { $0.id == messageID })?.generatedFiles?.first(where: { $0.id == cardID }),
              let rawID = body["id"] as? String, let id = UUID(uuidString: rawID),
              let file = session.fileVersions(name: current.name, through: messageID).first(where: { $0.id == id }) else { return }
        let complete: (Result<URL, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            var state: [String: Any] = ["id": id.uuidString]
            switch result {
            case .success(let url): self.savedFiles[id] = url; state["saved"] = true
            case .failure(let error): state["error"] = error.localizedDescription
            }
            self.web.callAsyncJavaScript("window.perchFileResult?.(state)", arguments: ["state": state], in: nil, in: .defaultClient, completionHandler: nil)
        }
        switch body["operation"] as? String {
        case "openPreview":
            guard ["html", "htm", "svg"].contains((file.name as NSString).pathExtension.lowercased()) else { return }
            AIFilePreviewWindow.open(name: file.name, source: file.content, from: web.window)
        case "download":
            do {
                let directory = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                complete(.success(try file.download(to: directory)))
            } catch { complete(.failure(error)) }
        case "save": file.saveAs(window: web.window, completion: complete)
        case "copy": NSPasteboard.general.clearContents(); NSPasteboard.general.setString(file.content, forType: .string)
        case "reveal": if let url = savedFiles[id] { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case "diff":
            let versions = session.fileVersions(name: file.name, through: messageID)
            guard let index = versions.firstIndex(where: { $0.id == id }), index > 0 else { return }
            let text = String(AIFileDifference.text(from: versions[index - 1].content, to: file.content).characters)
            web.callAsyncJavaScript("window.perchFileDifference?.(id,text)", arguments: ["id": id.uuidString, "text": text], in: nil, in: .defaultClient, completionHandler: nil)
        default: break
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == true {
            decisionHandler(Self.matchesChatURL(action.request.url) ? .allow : .cancel)
        } else {
            decisionHandler(action.navigationType == .other && action.request.url?.absoluteString == "about:srcdoc" ? .allow : .cancel)
        }
    }
    private static func matchesChatURL(_ url: URL?) -> Bool {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        parts.fragment = nil
        return parts.url == AIChatScheme.url
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false; mermaidLoaded = false; markdown.citationPreview.close(); webView.reload()
    }
}
