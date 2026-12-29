import AppKit
import WebKit

/// Per-turn authority for explicit references and the pages opened by this turn.
@MainActor
final class AIBrowserAccess {
    let references: [(Browser, URL)]
    let referenceIDs: [Int]
    let available: [[String: Any]]
    private var snapshots: [Int: [String: Any]]
    private let referencedURLs: Set<URL>
    private let documentTokens: [Int: String]
    var hasReferencedPages: Bool { !referencedURLs.isEmpty }
    private var active = true
    let turnID = UUID()
    private weak var store: Store?
    var canNavigate: Bool { store != nil }
    private var agentPages: [UUID: URL] = [:]
    private var busyPages = Set<UUID>()
    var activity: ((AIAgentTool) -> Void)?

    init(references: [(Browser, URL)], referenceIDs: [Int], available: [[String: Any]], store: Store? = nil,
         snapshots: [Int: [String: Any]] = [:], referencedURLs: [URL] = [], documentTokens: [Int: String] = [:]) {
        self.references = references; self.referenceIDs = referenceIDs; self.available = available
        self.snapshots = snapshots
        self.documentTokens = documentTokens
        self.referencedURLs = Set((referencedURLs + references.map(\.1)).compactMap(AIController.pageURL))
        self.store = store
    }
    func restricted(to ids: Set<Int>) -> AIBrowserAccess {
        let indexes = referenceIDs.indices.filter { ids.contains(referenceIDs[$0]) }
        return AIBrowserAccess(references: indexes.map { references[$0] }, referenceIDs: indexes.map { referenceIDs[$0] },
            available: indexes.map { available[$0] }, snapshots: snapshots.filter { ids.contains($0.key) },
            documentTokens: documentTokens.filter { ids.contains($0.key) })
    }
    func invalidate() {
        guard active else { return }
        active = false
        store?.releaseAgentPages(turn: turnID)
        snapshots.removeAll(); agentPages.removeAll()
    }
    func result(_ call: AIPageToolCall) async throws -> String {
        guard active else { throw CancellationError() }
        if Self.navigationTools.contains(call.name) || call.name == "get_page_html" {
            let args = (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) as? [String: String] ?? [:]
            let title: String
            switch call.name {
            case "open_page": title = "打开网页"
            case "read_page", "get_page_html": title = "读取网页"
            case "scroll_page": title = args["direction"] == "up" ? "向上滚动网页" : "向下滚动网页"
            default: title = "关闭标签页"
            }
            let id = args["page_id"].flatMap(UUID.init(uuidString:))
            let url = args["url"].flatMap { URL(string: $0) } ?? id.flatMap { agentPages[$0] }
            let reference = call.name == "get_page_html" ? Self.referenceEntry(call, available: available) : nil
            let host = url.flatMap { Self.isWebURL($0) ? $0.host : nil }
                ?? reference.flatMap { $0["url"] as? String }.flatMap { URL(string: $0)?.host }
            let label = reference?["title"] as? String
            let target = label?.isEmpty == false ? String(label!.prefix(40)) : host
            var tool = AIAgentTool(id: "perch-browser-\(UUID().uuidString)",
                                   title: target.map { "\(title)：\($0)" } ?? title, status: "in_progress")
            activity?(tool)
            defer { activity?(tool) }
            do {
                let result = call.name == "get_page_html" ? try await referenceResult(call) : try await navigate(call.name, args: args)
                let page = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any]
                let error = page?["error"] as? String
                tool.status = error != nil || page?["status"] as? String == "load_failed" ? "failed" : "completed"
                let pageTitle = page?["title"] as? String
                if page?["status"] as? String == "timeout" {
                    tool.detail = (page?["text"] as? String ?? "").isEmpty ? "等待超时，未取得正文。" : "等待超时，已返回部分内容。"
                } else { tool.detail = error ?? (tool.status == "failed" ? "网页加载失败。" : pageTitle) }
                return result
            } catch is CancellationError {
                tool.status = "cancelled"; throw CancellationError()
            } catch {
                let message = (error as? PerchError)?.message ?? "网页工具执行失败。"
                tool.status = "failed"; tool.detail = message
                return Self.json(["error": message])
            }
        }
        return try await referenceResult(call)
    }

    private func referenceResult(_ call: AIPageToolCall) async throws -> String {
        var captured = snapshots
        let result = try await AIBrowserContext.pageToolResult(call, references: references,
            referenceIDs: referenceIDs, documentTokens: documentTokens, snapshots: &captured)
        guard active else { throw CancellationError() }
        snapshots = captured
        return result
    }

    private static func referenceEntry(_ call: AIPageToolCall, available: [[String: Any]]) -> [String: Any]? {
        guard let args = (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) as? [String: Any],
              let id = args["reference_id"] as? Int else { return nil }
        return available.first { $0["reference_id"] as? Int == id }
    }

    static let navigationTools = ["open_page", "read_page", "scroll_page", "close_page"]
    nonisolated static let openPageLimit = 8
    static let referenceInstructions = "用户问「这里」「这个页面」或已引用网页时，只使用引用正文或 get_page_html 读取原标签当前已加载的 DOM。不得重新打开、刷新、搜索或另行抓取引用的同一个页面。原页面不可用或所需区域尚未渲染时，请用户在原标签显示该区域后重新引用。"
    static let navigationInstructions = "仅在任务需要访问另一个网页时，调用 open_page 在 Perch 后台打开它；不可用于重新打开已引用的页面。本轮同时打开的 Agent 网页总数最多 \(openPageLimit) 个，这些页面会一直占用名额，直到调用 close_page 关闭；剩余名额按 \(openPageLimit) 减去当前仍打开的页面数计算，不是每批重新获得 \(openPageLimit) 个。需要访问多个网页时，先列出待访问网址并按剩余名额分批：在同一轮并行调用 open_page 批量打开本批全部网页，然后读取并处理本批内容（open_page 已返回视口正文，可按需调用 read_page、scroll_page）；本批处理完后，必须在同一轮并行调用 close_page 关闭本批释放名额，之后才能发起下一批 open_page。未关闭本批前不得继续发起下一批 open_page；已开满 \(openPageLimit) 个时新的 open_page 会失败，每批数量不得超过当前剩余名额。使用返回的 page_id 调用 read_page、scroll_page（up/down）或 close_page，仅本轮有效。用户接管后停止操作该页，直到用户交还。如需访问引用网页里的目标链接，先用 get_page_html 从原标签取得链接。timeout 仍可能包含已渲染内容。不点击、不输入。"

    private func openPages(in store: Store) -> [Tab] {
        store.tabs.filter { store.agentPageUses[$0.id]?.turn == turnID }
    }

    private func navigate(_ name: String, args: [String: String]) async throws -> String {
        try Task.checkCancellation()
        guard let store else { throw PerchError("本轮未授权操作网页。") }
        let id: UUID, direction: String?
        switch name {
        case "open_page":
            guard Set(args.keys) == ["url"], let address = args["url"], let url = URL(string: address),
                  Self.isWebURL(url) else { throw PerchError("请提供不含账号凭据的完整 HTTP(S) 网址。") }
            if let page = AIController.pageURL(url), referencedURLs.contains(page) {
                throw PerchError("这是已引用的页面，请用 get_page_html 读取原标签；原页面不可用时请用户重新引用。")
            }
            let open = openPages(in: store)
            guard open.count < Self.openPageLimit else {
                return Self.json([
                    "error": "本轮同时打开的网页已达上限（\(Self.openPageLimit) 个），名额不会因分批重置。请先用 close_page 关闭已读完或不再需要的页面释放名额，再打开下一批 open_page。",
                    "open_pages": open.map { tab -> [String: Any] in
                        ["page_id": tab.id.uuidString, "title": tab.title,
                         "url": agentPages[tab.id].map(Self.safeURL) ?? tab.address]
                    }
                ])
            }
            id = store.openAgentPage(url, turn: turnID); agentPages[id] = url; direction = nil
        case "scroll_page", "read_page", "close_page":
            let scroll = name == "scroll_page"
            guard Set(args.keys) == (scroll ? ["page_id", "direction"] : ["page_id"]),
                  let raw = args["page_id"], let page = UUID(uuidString: raw), agentPages[page] != nil,
                  !scroll || ["up", "down"].contains(args["direction"] ?? "") else {
                throw PerchError("请使用本轮 open_page 返回的 page_id；滚动方向只允许 up 或 down。")
            }
            id = page; direction = args["direction"]
        default: throw PerchError("工具名称无效。")
        }
        func unavailable() -> PerchError {
            guard let use = store.agentPageUses[id] else { return PerchError("网页已关闭或移出分组。") }
            guard use.turn == turnID else { return PerchError("Agent 已结束使用此页。") }
            if use.takenOver { return PerchError("用户已接管此页；交还后才可继续操作。") }
            return PerchError("本次网页操作已中断，可重新调用。")
        }
        guard let requested = agentPages[id], let browser = store.agentPage(id, turn: turnID) else {
            throw unavailable()
        }
        guard busyPages.insert(id).inserted else { throw PerchError("此网页操作尚未完成，请稍后重试。") }
        defer { busyPages.remove(id) }
        if name == "close_page" {
            let title = String((browser.webView.title ?? browser.title).prefix(512))
            store.close(id)
            return Self.json(["page_id": id.uuidString, "status": "closed", "title": title])
        }
        let operation = UUID()
        let action = name == "open_page" ? "正在打开网页" :
            (direction == nil ? "正在读取网页" : (direction == "up" ? "正在向上滚动" : "正在向下滚动"))
        store.beginAgentPageOperation(operation, action: action, page: id, turn: turnID)
        defer { store.endAgentPageOperation(operation, page: id) }
        let result = try await capture(browser, id: id, requested: requested, direction: direction) {
            store.agentPage(id, turn: self.turnID, operation: operation) === browser
        }
        guard active else { throw CancellationError() }
        guard store.agentPage(id, turn: turnID, operation: operation) === browser else { throw unavailable() }
        return result
    }

    private func capture(_ browser: Browser, id: UUID, requested: URL, direction: String?,
                         ownsPage: @escaping () -> Bool) async throws -> String {
        let web = browser.webView
        // A detached WebKit view pauses animation frames, leaving some pages stuck in their initial state.
        let window = NSWindow(contentRect: web.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle]
        let host = window.contentView!
        browser.agentCaptureHost = host
        browser.mountWebView()
        window.orderBack(nil)
        defer {
            browser.agentCaptureHost = nil
            browser.mountWebView()
            window.orderOut(nil)
        }
        var latest: [String: Any] = [:]
        var scroll: [String: Any]?
        var task: Task<Void, Never>?, timer: Task<Void, Never>?
        func payload(_ status: String, error: String? = nil) -> String {
            var result = latest.merging([
                "page_id": id.uuidString, "status": status,
                "url": Self.safeURL(web.backForwardList.currentItem?.url ?? requested),
                "title": String((web.title ?? browser.title).prefix(512)),
                "text": "", "urls": [],
                "scroll": scroll as Any? ?? NSNull()
            ]) { old, _ in old }
            result["error"] = error
            return Self.json(result)
        }
        let results = AsyncThrowingStream<String, Error> { continuation in
            timer = Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled else { return }
                continuation.yield(payload("timeout"))
                continuation.finish()
            }
            task = Task {
                var previousKey: String?, stableSince: TimeInterval?
                while !Task.isCancelled && active && ownsPage() {
                    // Hiding the browser window doesn't detach the selected tab's container.
                    browser.mountWebView()
                    if let url = web.url, Self.isWebURL(url), web.backForwardList.currentItem?.url == url,
                       let token = browser.pageFrames.mainToken {
                        if let direction, scroll == nil {
                            let value = try? await web.callAsyncJavaScript(Self.scrollScript,
                                arguments: ["direction": direction, "expected": token], in: nil, contentWorld: .defaultClient)
                            guard !Task.isCancelled, active, ownsPage() else { break }
                            let result = value as? [String: Any]
                            if web.url != url || browser.pageFrames.mainToken != token || result?["page_changed"] as? Bool == true {
                                continuation.yield(payload("page_changed", error: "网页已切换，未完成滚动。"))
                                continuation.finish(); return
                            }
                            guard let result, result["moved"] is Bool else {
                                continuation.yield(payload("scroll_failed", error: "无法滚动当前网页。"))
                                continuation.finish(); return
                            }
                            scroll = result
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            continue
                        }
                        if let page = try? await PageSnapshot.capture(browser, expectedURL: url, viewportOnly: true),
                           !Task.isCancelled, active, ownsPage() {
                            let text = page["text"] as? String ?? ""
                            let allURLs = page["urls"] as? [String] ?? []
                            let urls = allURLs.prefix(50).filter { $0.utf8.count <= 2048 }
                            latest = ["text": text, "urls": Array(urls), "url": Self.safeURL(url),
                                      "title": String((page["title"] as? String ?? browser.title).prefix(512)),
                                      "truncated": page["truncated"] as? Bool == true ||
                                          page["urlsTruncated"] as? Bool == true || urls.count != allURLs.count]
                            let key = token + "\n" + text + "\n" + urls.joined(separator: "\n")
                            let now = ProcessInfo.processInfo.systemUptime
                            if web.isLoading || (direction != nil && scroll == nil) { stableSince = nil }
                            else if stableSince == nil || previousKey != key { stableSince = now }
                            if let stableSince, now - stableSince >= 0.5 {
                                continuation.yield(payload("ready")); continuation.finish(); return
                            }
                            previousKey = key
                        }
                    }
                    if browser.error != nil && !web.isLoading {
                        continuation.yield(payload("load_failed")); continuation.finish(); return
                    }
                    try? await Task.sleep(nanoseconds: 180_000_000)
                }
                if Task.isCancelled || !active { continuation.finish(throwing: CancellationError()) }
                else { continuation.yield(payload("interrupted")); continuation.finish() }
            }
        }
        defer { task?.cancel(); timer?.cancel() }
        var iterator = results.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return result
    }

    static func isWebURL(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && !(url.host ?? "").isEmpty &&
            url.user == nil && url.password == nil
    }

    private static func safeURL(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.user = nil; parts?.password = nil; parts?.query = nil; parts?.fragment = nil
        return parts?.string ?? ""
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return #"{"error":"无法编码网页工具结果。"}"# }
        return String(decoding: data, as: UTF8.self)
    }

    private static let scrollScript = """
    if (window.__perchAIFrame?.token !== expected) return {page_changed: true};
    const root = document.scrollingElement;
    const canScroll = node => node && node.scrollHeight > node.clientHeight + 1 &&
      (node === root || /^(auto|scroll|overlay)$/.test(getComputedStyle(node).overflowY));
    let center = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
    while (center && !canScroll(center)) center = center.parentElement || center.getRootNode().host;
    const node = center || root;
    if (!node) return {moved: false};
    const before = node.scrollTop;
    node.scrollBy({top: Math.max(1, node.clientHeight * 0.85) * (direction === 'up' ? -1 : 1), behavior: 'instant'});
    return {moved: node.scrollTop !== before, at_top: node.scrollTop <= 1,
      at_bottom: node.scrollHeight - node.clientHeight - node.scrollTop <= 1};
    """
}

@MainActor
enum AIBrowserContext {
    static func snapshot(_ browser: Browser, expectedURL: URL) async throws -> [String: Any] {
        var page = try await PageSnapshot.capture(browser, expectedURL: expectedURL)
        page.removeValue(forKey: "title")
        return page
    }

    static func context(_ browser: Browser) async throws -> (String, String) {
        let (body, source, _, _) = try await referenceContext(browser)
        return (body, source)
    }

    static func referenceContext(_ browser: Browser) async throws -> (String, String, AIPageReference, [String: Any]) {
        guard let url = browser.webView.url, let citation = AIController.pageURL(url),
              let token = browser.pageFrames.mainToken else {
            throw PerchError("网页尚未加载或无法引用，请在原标签页查看后重试。")
        }
        let page = try await snapshot(browser, expectedURL: url)
        try Task.checkCancellation()
        guard browser.webView.url == url, browser.pageFrames.mainToken == token, let text = page["text"] as? String else {
            throw PerchError("未能读取正文或页面已切换，请重试或移除这条页面引用。")
        }
        let source = (page["selected"] as? Bool == true ? "选中文字" : "当前网页") +
            (page["truncated"] as? Bool == true ? " · 已截断" : "")
        let reference = AIPageReference(title: browser.title.isEmpty ? browser.address : browser.title, url: citation, documentToken: token)
        return ("标题：\(reference.title)\n网址：\(citation.absoluteString)\n\(text.isEmpty ? "页面没有可提取的正文，可按需获取 HTML。" : text)", source, reference, page)
    }
    static func htmlContext(_ browser: Browser, expectedURL: URL) async throws -> String {
        guard browser.webView.url == expectedURL else { throw PerchError("引用网页已切换，请重新引用后获取 HTML。") }
        let page = try await snapshot(browser, expectedURL: expectedURL)
        try Task.checkCancellation()
        guard browser.webView.url == expectedURL else {
            throw PerchError("网页已切换或无法读取 HTML，请重新引用。")
        }
        let htmlPage = page.filter { !["text", "selected", "truncated"].contains($0.key) }
        return String(data: try JSONSerialization.data(withJSONObject: htmlPage, options: [.sortedKeys, .withoutEscapingSlashes]), encoding: .utf8)!
    }

    static func pageToolResult(_ call: AIPageToolCall, references: [(Browser, URL)], referenceIDs: [Int]? = nil,
                               documentTokens: [Int: String] = [:], snapshots: inout [Int: [String: Any]]) async throws -> String {
        let availableIDs = referenceIDs ?? references.indices.map { $0 + 1 }
        guard availableIDs.count == references.count, Set(availableIDs).count == availableIDs.count else {
            throw PerchError("网页引用状态无效。")
        }
        func integer(_ value: Any?) -> Int? {
            if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
               number.doubleValue == Double(number.intValue) { return number.intValue }
            if let string = value as? String, !string.isEmpty, string.allSatisfy({ $0.isASCII && $0.isNumber }) { return Int(string) }
            return nil
        }
        do {
            try Task.checkCancellation()
            guard call.name == "get_page_html" else { throw PerchError("工具名称无效，请调用 get_page_html。") }
            guard let data = call.arguments.data(using: .utf8),
                  let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(args.keys).isSubset(of: ["reference_id", "offset"]) else {
                throw PerchError("工具参数必须是 JSON 对象，且只包含 reference_id 和可选 offset。")
            }
            guard !availableIDs.isEmpty else {
                throw PerchError("本轮没有可直接读取的引用网页。请在原标签页打开所需页面后重新引用。")
            }
            guard let id = integer(args["reference_id"]), let referenceIndex = availableIDs.firstIndex(of: id) else {
                throw PerchError("网页引用编号无效，请使用 available_reference_ids 中的编号重试。")
            }
            guard let offset = integer(args["offset"] ?? 0), offset >= 0 else { throw PerchError("HTML 分页 offset 无效。") }
            let (browser, url) = references[referenceIndex]
            guard browser.webView.url == url, documentTokens[id].map({ browser.pageFrames.mainToken == $0 }) ?? true else {
                throw PerchError("引用网页已切换，请重新引用后获取 HTML。")
            }
            if snapshots[id] == nil {
                let snapshot = try await htmlContext(browser, expectedURL: url)
                guard documentTokens[id].map({ browser.pageFrames.mainToken == $0 }) ?? true else {
                    throw PerchError("引用网页已切换，请重新引用后获取 HTML。")
                }
                snapshots[id] = try JSONSerialization.jsonObject(with: Data(snapshot.utf8)) as? [String: Any]
            }
            try Task.checkCancellation()
            let page = snapshots[id]!
            let html = (page["html"] as? String ?? "") as NSString
            let start = offset
            guard start <= html.length else { throw PerchError("HTML 分页 offset 超出范围。") }
            if start > 0, start < html.length,
               (0xDC00...0xDFFF).contains(Int(html.character(at: start))),
               (0xD800...0xDBFF).contains(Int(html.character(at: start - 1))) {
                throw PerchError("请使用工具返回的 next_offset 继续读取 HTML。")
            }
            var end = min(html.length, start + 64000)
            if end < html.length, (0xD800...0xDBFF).contains(Int(html.character(at: end - 1))) { end -= 1 }
            let result: [String: Any] = ["reference_id": id, "title": browser.title.isEmpty ? browser.address : browser.title,
                "url": AIController.pageURL(url)?.absoluteString ?? url.absoluteString,
                "html": html.substring(with: NSRange(location: start, length: end - start)),
                "offset": start, "next_offset": end < html.length ? end as Any : NSNull(), "total_characters": html.length,
                "htmlTruncated": page["htmlTruncated"] ?? false, "urls": start == 0 ? page["urls"] ?? [] : [],
                "urlsTruncated": page["urlsTruncated"] ?? false,
                "scope": "当前已加载且可见的 DOM，包括开放 Shadow DOM 与可见 iframe 内部；排除脚本、表单输入、隐藏及未加载内容，不另行加载。urls 仅在第一页返回，截断标记为 true 时不能声称完整。"]
            return String(data: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes]), encoding: .utf8)!
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            let available = zip(availableIDs, references).map { id, item in
                ["reference_id": id, "title": item.0.title.isEmpty ? item.0.address : item.0.title,
                 "url": AIController.pageURL(item.1)?.absoluteString ?? item.1.absoluteString] as [String: Any]
            }
            return String(data: try JSONSerialization.data(withJSONObject: [
                "error": (error as? PerchError)?.message ?? "未能读取引用网页 HTML。",
                "available_reference_ids": availableIDs,
                "available_references": available
            ], options: [.sortedKeys, .withoutEscapingSlashes]), encoding: .utf8)!
        }
    }
}
