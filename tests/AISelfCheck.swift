import AppKit
import SwiftUI
import WebKit

// Synthetic provider and page only; never touches the production defaults or Keychain.
@MainActor
enum AISelfCheck {
    static func agentBrowserChecks(baseURL: String) async throws {
        guard URL(string: baseURL)?.host == "127.0.0.1" else { throw PerchError("Browser self-check requires loopback") }
        let suite = "Perch.BrowserFixture.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        store.newTab(address: baseURL + "/agent-pages/login")
        let original = store.selected!
        store.pin(original)
        try await wait { store.browser?.webView.isLoading == false && store.browser?.pageFrames.mainToken != nil }
        let live = store.browser!
        let originalURL = live.webView.url!
        _ = try await live.webView.evaluateJavaScript("document.body.textContent = 'Original live DOM'")
        let (body, _, reference, snapshot) = try await AIBrowserContext.referenceContext(live)
        let sameURL = Browser(url: originalURL, dataStore: .nonPersistent())
        try await wait { sameURL.pageFrames.mainToken != nil && !sameURL.webView.isLoading }
        _ = try await live.webView.evaluateJavaScript("document.body.textContent = 'Later DOM'")
        let referenced = AIBrowserAccess(references: [(live, originalURL)], referenceIDs: [1],
            available: [["reference_id": 1, "url": originalURL.absoluteString]], store: store, snapshots: [1: snapshot],
            documentTokens: [1: reference.documentToken!])
        let html = try await referenced.result(AIPageToolCall(id: "read-original", name: "get_page_html",
            arguments: #"{"reference_id":1}"#))
        let duplicate = try await referenced.result(AIPageToolCall(id: "no-reopen", name: "open_page",
            arguments: "{\"url\":\"\(originalURL.absoluteString)?alternate=1\"}"))
        guard body.contains("Original live DOM"), html.contains("Original live DOM"), !html.contains("Later DOM"),
              duplicate.contains("请用 get_page_html"), store.tabs(inGroup: TabGroup.agentID).isEmpty,
              reference.matches(live), !reference.matches(sameURL) else {
            throw PerchError("Reference did not reuse the original in-memory document and snapshot")
        }
        let pages = AIBrowserAccess(references: [], referenceIDs: [], available: [], store: store)
        var configuration = AIConfiguration(provider: .custom, baseURL: baseURL + "/agent-pages", model: "fixture")
        configuration.nativeSearch = .deepSeek
        let input = AITurnInput(configuration: configuration, model: "fixture", reasoningEffort: nil,
            key: "synthetic-key", search: nil, searchKey: nil, route: .native, history: [],
            content: "Read \(baseURL)/agent-pages/read", attachments: [], pages: pages,
            assistant: AIMessage(role: "assistant", text: ""))
        var answer = input.assistant
        var sawLiveTool = false
        try await AIModelRuntime().run(input) {
            if case .message(let message, _) = $0 {
                answer = message
                sawLiveTool = sawLiveTool || message.agentTools?.contains { $0.status == "in_progress" } == true
            }
        }
        let ids = store.tabs(inGroup: TabGroup.agentID).map(\.id)
        guard answer.text == "Browser tools verified", ids.count == 1, store.selected == original,
              sawLiveTool, answer.agentTools?.map(\.status) == Array(repeating: "completed", count: 5),
              answer.agentBlocks?.map(\.kind) == ["tool", "tool", "tool", "tool", "tool", "text"],
              answer.agentTools?.last?.title.hasPrefix("关闭标签页") == true,
              store.tabRows == [.group(TabGroup.agentID), .tab(original)],
              let id = ids.first, let page = store.agentPage(id, turn: pages.turnID),
              page.webView.window == nil,
              store.previewMovingGroup(TabGroup.agentID, to: store.tabs.count) == nil
        else { throw PerchError("Agent tabs escaped their pinned group or changed the selected tab") }
        let parallelPages = AIBrowserAccess(references: [], referenceIDs: [], available: [], store: store)
        var parallelAnswer = AIMessage(role: "assistant", text: "")
        let parallelInput = AITurnInput(configuration: configuration, model: "fixture", reasoningEffort: nil,
            key: "synthetic-key", search: nil, searchKey: nil, route: .native, history: [],
            content: "Parallel browser fixture", attachments: [], pages: parallelPages, assistant: parallelAnswer)
        try await AIModelRuntime().run(parallelInput) {
            if case .message(let message, _) = $0 { parallelAnswer = message }
        }
        guard parallelAnswer.text == "Parallel tools verified",
              parallelAnswer.agentTools?.map(\.status) == Array(repeating: "completed", count: 4),
              parallelAnswer.toolRounds?.map({ $0.calls.count }) == [2, 2],
              store.tabs(inGroup: TabGroup.agentID).count == 1 else {
            throw PerchError("Parallel browser tool calls were duplicated or misrouted")
        }
        parallelPages.invalidate()
        let mcp = ACPBrowserServer()
        let endpoint = try await mcp.start()
        defer { mcp.close() }
        mcp.pages = pages
        func rpc(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
            var request = URLRequest(url: URL(string: endpoint["url"] as! String)!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            for header in endpoint["headers"] as! [[String: String]] {
                request.setValue(header["value"], forHTTPHeaderField: header["name"]!)
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
            let (data, _) = try await URLSession.shared.data(for: request)
            let response = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return response?["result"] as? [String: Any] ?? [:]
        }
        let list = try await rpc("tools/list")
        let names = (list["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        let scrolled = try await rpc("tools/call", ["name": "scroll_page", "arguments": ["page_id": id.uuidString, "direction": "up"]])
        let toolText = (scrolled["content"] as? [[String: String]])?.first?["text"] ?? ""
        guard names == ["get_page_html", "open_page", "read_page", "scroll_page", "close_page"],
              toolText.contains("Authenticated viewport") else { throw PerchError("HTTP MCP did not list or execute browser tools") }
        SelfTests.prepareAccessibility()
        let host = NSHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        let window = Panel(contentRect: NSRect(x: 40, y: 40, width: 950, height: 600),
                           styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.bindTabFocus(to: store)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        let read = AIPageToolCall(id: "read-visible", name: "read_page", arguments: "{\"page_id\":\"\(id)\"}")
        let readInProgress = Task { try await pages.result(read) }
        try await wait { store.agentPageUses[id]?.action == "正在读取网页" && page.webView.window != nil }
        store.activate(id)
        try await wait { page.webView.window === window }
        store.activate(original)
        try await wait { page.webView.window != nil && page.webView.window !== window }
        store.activate(id)
        try await wait { page.webView.window === window }
        let visible = try await readInProgress.value
        guard visible.contains("Authenticated viewport"), store.agentPage(id, turn: pages.turnID) === page,
              page.webView.window === window else { throw PerchError("Tab selection interrupted capture or stole the visible WebView") }
        let readWhileHiding = Task { try await pages.result(read) }
        try await wait { store.agentPageUses[id]?.operation != nil }
        window.orderOut(nil)
        try await wait { page.webView.window != nil && page.webView.window !== window }
        window.makeKeyAndOrderFront(nil)
        try await wait { page.webView.window === window }
        let afterHiding = try await readWhileHiding.value
        guard afterHiding.contains("Authenticated viewport") else {
            throw PerchError("Hiding the visible browser window interrupted capture")
        }
        let frontScroll = try await pages.result(AIPageToolCall(id: "scroll-visible", name: "scroll_page",
            arguments: "{\"page_id\":\"\(id)\",\"direction\":\"down\"}"))
        guard frontScroll.contains("\"moved\":true"), page.webView.window === window else {
            throw PerchError("Agent could not scroll the displayed WebView")
        }
        func button(_ node: Any, _ label: String) -> NSObject? {
            guard let object = node as? NSObject else { return nil }
            for key in ["accessibilityLabel", "accessibilityTitle"] where object.responds(to: NSSelectorFromString(key)) {
                if object.value(forKey: key) as? String == label { return object }
            }
            guard object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return nil }
            return (object.value(forKey: "accessibilityChildren") as? [Any] ?? []).lazy.compactMap { button($0, label) }.first
        }
        func click(_ label: String) async throws {
            func bounds() -> CGRect? { (button(host, label)?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue }
            try await wait { bounds()?.isEmpty == false }
            let frame = bounds()!
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            SelfTests.click(point, in: window)
        }
        let interrupted = Task { try await pages.result(read) }
        try await wait { store.agentPageUses[id]?.operation != nil }
        try await click("接管此页")
        let call = AIPageToolCall(id: "handoff", name: "close_page", arguments: "{\"page_id\":\"\(id)\"}")
        let interruptedResult = try await interrupted.value
        let denied = try await pages.result(call)
        guard interruptedResult.contains("用户已接管此页"), denied.contains("用户已接管此页"),
              store.selected == id, page.pageContainer?.blocksPageInput == false else {
            throw PerchError("Explicit takeover did not stop pending read and block close")
        }
        try await click("交还 Agent")
        try await wait { store.agentPageUses[id]?.agentControlsPage == true }
        let resumed = try await pages.result(read)
        guard resumed.contains("\"status\":\"ready\""), page.pageContainer?.blocksPageInput == true else {
            throw PerchError("Returning control did not restore Agent access: \(resumed.prefix(180))")
        }
        let limited = AIBrowserAccess(references: [], referenceIDs: [], available: [], store: store)
        defer { limited.invalidate() }
        var limitedIDs: [UUID] = []
        for _ in 0..<AIBrowserAccess.openPageLimit {
            let response = try await limited.result(AIPageToolCall(id: UUID().uuidString, name: "open_page",
                arguments: "{\"url\":\"\(originalURL.absoluteString)\"}"))
            guard let payload = try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any],
                  let raw = payload["page_id"] as? String, let opened = UUID(uuidString: raw) else {
                throw PerchError("Concurrent page fixture failed to open: \(response.prefix(180))")
            }
            limitedIDs.append(opened)
        }
        let overflow = try await limited.result(AIPageToolCall(id: "overflow", name: "open_page",
            arguments: "{\"url\":\"\(originalURL.absoluteString)\"}"))
        let overflowPayload = try JSONSerialization.jsonObject(with: Data(overflow.utf8)) as? [String: Any]
        let listed = overflowPayload?["open_pages"] as? [[String: Any]]
        guard let overflowError = overflowPayload?["error"] as? String, overflowError.contains("close_page"),
              listed?.count == AIBrowserAccess.openPageLimit,
              Set(listed?.compactMap { ($0["page_id"] as? String).flatMap(UUID.init(uuidString:)) } ?? []) == Set(limitedIDs),
              store.tabs(inGroup: TabGroup.agentID).count == AIBrowserAccess.openPageLimit + 1 else {
            throw PerchError("Concurrent page limit did not report closable open pages: \(overflow.prefix(240))")
        }
        let freed = try await limited.result(AIPageToolCall(id: "free-slot", name: "close_page",
            arguments: "{\"page_id\":\"\(limitedIDs[0].uuidString)\"}"))
        let reopened = try await limited.result(AIPageToolCall(id: "reopen", name: "open_page",
            arguments: "{\"url\":\"\(originalURL.absoluteString)\"}"))
        let reopenedID = ((try JSONSerialization.jsonObject(with: Data(reopened.utf8)) as? [String: Any])?["page_id"] as? String)
            .flatMap(UUID.init(uuidString:))
        guard freed.contains("\"status\":\"closed\""), let reopenedID, !limitedIDs.contains(reopenedID) else {
            throw PerchError("Closing an agent page did not release the concurrent slot: \(reopened.prefix(180))")
        }
        for id in limitedIDs.dropFirst() + [reopenedID] {
            let closed = try await limited.result(AIPageToolCall(id: UUID().uuidString, name: "close_page",
                arguments: "{\"page_id\":\"\(id.uuidString)\"}"))
            guard closed.contains("\"status\":\"closed\"") else { throw PerchError("Closing a limited page failed: \(closed.prefix(120))") }
        }
        limited.invalidate()
        let other = AIBrowserAccess(references: [], referenceIDs: [], available: [], store: store)
        defer { other.invalidate() }
        let otherID = store.openAgentPage(originalURL, turn: other.turnID)
        pages.invalidate()
        guard store.agentPageUses[id]?.turn == nil, store.agentPageUses[id]?.agentControlsPage == false,
              page.pageContainer?.blocksPageInput == false, store.selected == id,
              store.agentPage(otherID, turn: other.turnID) != nil else {
            throw PerchError("Turn cleanup did not leave the tab open or was not isolated by turn")
        }
        try await wait { button(host, "接管此页") == nil && button(host, "交还 Agent") == nil }
        do {
            _ = try await pages.result(call)
            throw PerchError("Invalidated access still allowed browser tools")
        } catch is CancellationError { }
        print("PASS: grouped browsing, shared HttpOnly login, soft timeout, foreground capture and scroll, explicit takeover/return, concurrent page limit, turn cleanup")
    }

    static func wait(timeout: TimeInterval = 8, file: StaticString = #fileID, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw PerchError("AI self-check timed out (\(file):\(line))") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
    static func frameChecks(baseURL: String) async throws {
        func check(_ condition: Bool, _ message: String = "", line: Int = #line) throws {
            guard condition else { throw PerchError("Frame/export fixture line \(line): \(message)") }
        }
        let browser = Browser(url: URL(string: baseURL + "/frames/main")!, dataStore: .nonPersistent())
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 600, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = browser.webView; window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await wait { !browser.webView.isLoading && browser.pageFrames.frames.count >= 7 }
        let cookie = HTTPCookie(properties: [.domain: "localhost", .path: "/", .name: "fixture_icon", .value: "allowed"])!
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            browser.webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { continuation.resume() }
        }
        let url = browser.webView.url!
        func requests() async throws -> Int {
            let (data, _) = try await URLSession.shared.data(from: URL(string: baseURL + "/frames/count")!)
            return (try JSONSerialization.jsonObject(with: data) as! [String: Int])["count"]!
        }
        let before = try await requests()
        let (text, source) = try await AIBrowserContext.context(browser)
        let html = try await AIBrowserContext.htmlContext(browser, expectedURL: url)
        for value in ["Main start", "Cross origin current", "Nested current", "Direct shadow text", "Shadow text", "Shadow frame current", "Main end", "Visible aria text", "θ="] {
            guard text.contains(value), html.contains(value) else { throw PerchError("Loaded frame content missing: \(value)") }
        }
        for secret in ["FRAME_SECRET", "FRAME_EDIT_SECRET", "FRAME_PLAIN_SECRET", "FRAME_HIDDEN", "HIDDEN_FRAME_SECRET", "ARIA_DISPLAY_SECRET", "ARIA_VISIBILITY_SECRET", "ARIA_OPACITY_SECRET"] {
            guard !text.contains(secret), !html.contains(secret) else { throw PerchError("Hidden frame or form leaked: \(secret)") }
        }
        try check(source == "当前网页" && html.contains("/frame-link"))
        try check(text.range(of: "Main start")!.lowerBound < text.range(of: "Cross origin current")!.lowerBound)
        try check(text.range(of: "Cross origin current")!.lowerBound < text.range(of: "Nested current")!.lowerBound)
        try check(text.range(of: "Nested current")!.lowerBound < text.range(of: "Main end")!.lowerBound)
        let exported = try await browser.htmlSnapshot()
        let markdown = try await PageMarkdown.convert(exported.html, in: browser.webView)
        for value in ["Main start", "Cross origin current", "Nested current", "Direct shadow text", "Shadow text", "Shadow frame current", "Main end", "Visible aria text", "θ="] {
            try check(exported.html.contains(value) && markdown.contains(value), "Both exports must contain visible frame content: \(value)")
        }
        for secret in ["FRAME_SECRET", "FRAME_EDIT_SECRET", "FRAME_PLAIN_SECRET", "FRAME_HIDDEN", "HIDDEN_FRAME_SECRET", "ARIA_DISPLAY_SECRET", "ARIA_VISIBILITY_SECRET", "ARIA_OPACITY_SECRET"] {
            try check(!exported.html.contains(secret) && !markdown.contains(secret), "Exports must exclude form and hidden content")
        }
        try check(exported.html.contains("srcdoc=") && exported.html.contains("sandbox=\"\"") &&
                     !exported.html.contains("<script") && !exported.html.contains("src=\"http://localhost"))
        let referenced = try JSONSerialization.jsonObject(with: Data(html.utf8)) as! [String: Any]
        let referencedHTML = referenced["html"] as! String
        try check(referencedHTML.contains("class=\"mfrac\"") &&
                     referencedHTML.contains("style=\"position:absolute;top:20px\">y</span>") &&
                     referencedHTML.contains("style=\"position:absolute;top:0px\">x</span>"),
                     "AI HTML must preserve visible math glyphs, fraction hierarchy and inline positioning")
        try check(markdown.contains("# Export heading") && markdown.contains("-   List item") &&
                     markdown.contains("> Quoted text") && markdown.contains("```swift") &&
                     markdown.contains("| Name | Value |") && markdown.contains("[Frame link](http://localhost") &&
                     markdown.contains("![Fixture image](\(baseURL)/nav/auth-icon.png)") &&
                     markdown.contains("![Responsive image](\(baseURL)/nav/auth-icon.png)") &&
                     markdown.contains("![Picture image](\(baseURL)/nav/auth-icon.png)"),
                     "Markdown structure: \(markdown)")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perch-frame-export-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let markdownFile = directory.appendingPathComponent("另存 名称.md")
        try await PageMarkdown.save(exported.html, to: markdownFile, in: browser.webView, pageURL: url)
        let localMarkdown = try String(contentsOf: markdownFile, encoding: .utf8)
        let imagesFolder = markdownFile.deletingPathExtension()
        let images = try FileManager.default.contentsOfDirectory(at: imagesFolder, includingPropertiesForKeys: nil)
        try check(images.count == 3 && images.allSatisfy { $0.pathExtension == "png" },
                     "Authenticated main/frame images, data and blob images must be saved with duplicates reused")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2ioAAAAASUVORK5CYII=")!
        for image in images {
            let data = try Data(contentsOf: image)
            try check(data == png)
        }
        try check(!localMarkdown.contains("![Fixture image](http") && !localMarkdown.contains("](data:") &&
                     !localMarkdown.contains("](blob:") && localMarkdown.contains("%E5%8F%A6%E5%AD%98%20%E5%90%8D%E7%A7%B0/"),
                     "Markdown image references must use the final same-name folder and relative escaped paths")
        let retainedFile = imagesFolder.appendingPathComponent("keep.txt")
        try "Unrelated user file".write(to: retainedFile, atomically: true, encoding: .utf8)
        try await PageMarkdown.save(exported.html, to: markdownFile, in: browser.webView, pageURL: url)
        let retainedText = try String(contentsOf: retainedFile)
        try check(retainedText == "Unrelated user file")
        let priorMarkdown = try String(contentsOf: markdownFile, encoding: .utf8)
        let priorFiles = try FileManager.default.contentsOfDirectory(atPath: imagesFolder.path).sorted()
        var failed = false
        do {
            try await PageMarkdown.save("<img src=\"\(baseURL)/favicon.ico\">",
                to: markdownFile, in: browser.webView, pageURL: url)
        } catch { failed = true }
        let markdownAfterFailure = try String(contentsOf: markdownFile, encoding: .utf8)
        let filesAfterFailure = try FileManager.default.contentsOfDirectory(atPath: imagesFolder.path).sorted()
        try check(failed && markdownAfterFailure == priorMarkdown && filesAfterFailure == priorFiles,
                     "Failed image download must preserve existing Markdown and image folders")
        enum WriteFailure: Error { case fixture }
        let stagedImage = directory.appendingPathComponent("staged.png")
        let rollbackFolder = directory.appendingPathComponent("rollback-images")
        let publishedImage = rollbackFolder.appendingPathComponent("exported.png")
        let concurrentFile = rollbackFolder.appendingPathComponent("concurrent.txt")
        try png.write(to: stagedImage)
        do {
            try await PageMarkdown.publishImages([(stagedImage, publishedImage)], in: rollbackFolder) {
                try check(FileManager.default.fileExists(atPath: publishedImage.path))
                try "Concurrent user file".write(to: concurrentFile, atomically: true, encoding: .utf8)
                throw WriteFailure.fixture
            }
            throw PerchError("The fixture write must fail")
        } catch WriteFailure.fixture {}
        let rollbackFiles = try FileManager.default.contentsOfDirectory(atPath: rollbackFolder.path)
        try check(rollbackFiles == [concurrentFile.lastPathComponent], "Rollback must remove only the export's files")
        let directoryContents = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try check(directoryContents.allSatisfy { !$0.hasPrefix(".perch-export-") })
        let referencePattern = try NSRegularExpression(pattern: #"!\[[^\]]*\]\(([^)]*)\)"#)
        let references = referencePattern.matches(in: priorMarkdown, range: NSRange(priorMarkdown.startIndex..., in: priorMarkdown))
        for reference in references {
            let relative = (priorMarkdown as NSString).substring(with: reference.range(at: 1))
            let image = URL(string: relative, relativeTo: markdownFile)!.absoluteURL
            let data = try Data(contentsOf: image)
            try check(data == png, "Every relative Markdown image must resolve to the saved PNG")
        }
        let file = directory.appendingPathComponent("frames.html")
        try exported.html.write(to: file, atomically: true, encoding: .utf8)
        let savedBrowser = Browser(url: file, dataStore: .nonPersistent())
        savedBrowser.webView.stopLoading()
        // Saved sandbox frames intentionally do not run user scripts; use WebKit's native navigation handles.
        final class SavedFrames: NSObject, WKNavigationDelegate {
            var frames: [WKFrameInfo] = []
            func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                         decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
                if let frame = action.targetFrame, !frame.isMainFrame { frames.append(frame) }
                decisionHandler(.allow)
            }
        }
        let savedFrames = SavedFrames()
        savedBrowser.webView.navigationDelegate = savedFrames
        let savedWindow = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 600, height: 500),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        savedWindow.contentView = savedBrowser.webView; savedWindow.orderFront(nil)
        defer { savedWindow.orderOut(nil); savedBrowser.webView.stopLoading() }
        savedBrowser.webView.loadFileURL(file, allowingReadAccessTo: directory)
        try await wait { !savedBrowser.webView.isLoading && savedBrowser.webView.url == file && savedFrames.frames.count >= 3 }
        let restoredFrames = try await savedBrowser.webView.evaluateJavaScript("""
        Array.from(document.querySelectorAll('iframe')).every(frame =>
          !frame.hasAttribute('src') && frame.hasAttribute('srcdoc') && frame.getAttribute('sandbox') === '') &&
          document.getElementById('visible').srcdoc.includes('Nested current')
        """) as? Bool
        try check(restoredFrames == true, "Reopened HTML must use captured sandboxed documents")
        var savedText = ""
        for frame in savedFrames.frames {
            savedText += try await savedBrowser.webView.callAsyncJavaScript("return document.body.innerText",
                arguments: [:], in: frame, contentWorld: .defaultClient) as? String ?? ""
        }
        try check(savedText.contains("Cross origin current") && savedText.contains("Nested current") &&
                     savedText.contains("Shadow frame current"), "Reopened HTML must render captured iframe bodies")
        let restoredStyle = try await savedBrowser.webView.evaluateJavaScript("getComputedStyle(document.querySelector('h1')).color") as? String
        try check(restoredStyle == "rgb(12, 34, 56)", "Reopened HTML must preserve page styles")
        savedWindow.orderOut(nil)
        let child = browser.pageFrames.frames.values.first { $0.request.url?.path == "/frames/child" }!
        _ = try await browser.webView.callAsyncJavaScript("""
        const node = document.getElementById('selected');
        node.textContent = 'Updated loaded excerpt';
        const range = document.createRange(); range.selectNodeContents(node);
        getSelection().removeAllRanges(); getSelection().addRange(range); return true;
        """, arguments: [:], in: child, contentWorld: .defaultClient)
        let (selected, selectedSource) = try await AIBrowserContext.context(browser)
        guard selectedSource == "选中文字", selected.contains("Updated loaded excerpt"),
              !selected.contains("Main start"), !selected.contains("Nested current") else {
            throw PerchError("Cross-frame selection priority failed")
        }
        let updatedExport = try await browser.htmlSnapshot()
        let updatedMarkdown = try await PageMarkdown.convert(updatedExport.html, in: browser.webView)
        try check(updatedMarkdown.contains("Updated loaded excerpt") && updatedMarkdown.contains("Main start") &&
                     updatedMarkdown.contains("Nested current"), "Export must read current DOM and ignore selection narrowing")
        let selectionAfterExport = try await browser.webView.callAsyncJavaScript("return getSelection().toString()",
            arguments: [:], in: child, contentWorld: .defaultClient) as? String
        try check(selectionAfterExport == "Updated loaded excerpt", "Export must preserve the live selection")
        _ = try await browser.webView.evaluateJavaScript("document.getElementById('visible').hidden = true")
        let (hidden, _) = try await AIBrowserContext.context(browser)
        try check(!hidden.contains("Updated loaded excerpt") && !hidden.contains("Nested current"))
        _ = try await browser.webView.evaluateJavaScript("document.getElementById('visible').remove()")
        let removed = try await AIBrowserContext.htmlContext(browser, expectedURL: url)
        try check(!removed.contains("Updated loaded excerpt") && !removed.contains("Nested current"))
        guard try await requests() == before else { throw PerchError("Frame extraction issued an extra network request") }
        let oldMain = browser.pageFrames.mainToken
        browser.webView.reload()
        try await wait { !browser.webView.isLoading && browser.pageFrames.mainToken != oldMain && browser.pageFrames.frames.count >= 7 }
        let (reloaded, _) = try await AIBrowserContext.context(browser)
        try check(reloaded.contains("Cross origin current") && !reloaded.contains("Updated loaded excerpt"))
        _ = try await browser.webView.evaluateJavaScript("document.getElementById('visible').src = '/frames/replacement'")
        try await wait { browser.pageFrames.frames.values.contains { $0.request.url?.path == "/frames/replacement" } }
        let (replaced, _) = try await AIBrowserContext.context(browser)
        try check(replaced.contains("Replacement current") && !replaced.contains("Cross origin current") && !replaced.contains("Nested current"))
        browser.load(URL(string: baseURL + "/frames/replacement")!)
        try await wait { !browser.webView.isLoading && browser.webView.url?.path == "/frames/replacement" }
        browser.webView.goBack()
        try await wait(timeout: 30) { !browser.webView.isLoading && browser.webView.url == url }
        func restoredContext(timeout: TimeInterval) async -> String {
            let deadline = Date().addingTimeInterval(timeout)
            var restored = ""
            repeat {
                if !browser.webView.isLoading && browser.webView.url == url {
                    restored = (try? await AIBrowserContext.context(browser).0) ?? ""
                }
                if restored.contains("Shadow frame current") && restored.contains("Main start") { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            } while Date() < deadline
            return restored
        }
        var restored = await restoredContext(timeout: 15)
        if !restored.contains("Shadow frame current") || !restored.contains("Main start") {
            // WebKit can restore the page without re-registering all child frame tokens.
            browser.webView.reload()
            try await wait(timeout: 30) { !browser.webView.isLoading && browser.webView.url == url }
            restored = await restoredContext(timeout: 15)
        }
        try check(restored.contains("Shadow frame current") && restored.contains("Main start"))

        let localDirectory = directory.appendingPathComponent("local pages", isDirectory: true)
        try FileManager.default.createDirectory(at: localDirectory, withIntermediateDirectories: false)
        let localPage = localDirectory.appendingPathComponent("index.html")
        try png.write(to: localDirectory.appendingPathComponent("fixture image.png"))
        try png.write(to: directory.appendingPathComponent("outside.png"))
        try FileManager.default.createSymbolicLink(at: localDirectory.appendingPathComponent("linked.png"),
                                                  withDestinationURL: directory.appendingPathComponent("outside.png"))
        try """
        <!doctype html><title>Local export</title>
        <a href="next.html">Next</a><a href="../outside.html">Outside</a>
        <img src="fixture%20image.png" alt="Local image">
        """.write(to: localPage, atomically: true, encoding: .utf8)
        let localBrowser = Browser(url: localPage, dataStore: .nonPersistent())
        try await wait { !localBrowser.webView.isLoading && localBrowser.pageFrames.mainToken != nil }
        let localExport = try await localBrowser.htmlSnapshot()
        try check(localExport.html.contains("/local%20pages/fixture%20image.png") &&
                  localExport.html.contains("/local%20pages/next.html") && !localExport.html.contains("outside.html"))
        let localAI = try await PageSnapshot.capture(localBrowser, expectedURL: localBrowser.webView.url!)
        try check(!(localAI["html"] as? String ?? "").contains("file:"))
        let localOutput = directory.appendingPathComponent("Local.md")
        try await PageMarkdown.save(localExport.html, to: localOutput, in: localBrowser.webView, pageURL: localPage)
        let exportedImages = try FileManager.default.contentsOfDirectory(at: localOutput.deletingPathExtension(), includingPropertiesForKeys: nil)
        try check(exportedImages.count == 1)
        try check(try Data(contentsOf: exportedImages[0]) == png)
        var rejected = false
        do {
            try await PageMarkdown.save("<img src=\"\(localDirectory.appendingPathComponent("linked.png").absoluteString)\">",
                                        to: localOutput, in: localBrowser.webView, pageURL: localPage)
        } catch { rejected = true }
        try check(rejected, "Markdown must reject a symlink that escapes the local HTML directory")
        print("PASS: local HTML keeps same-directory links and images, Markdown copies a local image and rejects a symlink outside the page directory")
        print("PASS: loaded cross-origin/nested/Shadow DOM frames, sandboxed HTML, GFM Markdown with authenticated/data/blob images in relative same-name folders, duplicate reuse/failure rollback, live selection, frame navigation and no extra frame requests")
    }

    static func fileChecks(baseURL: String) async throws {
        try await frameChecks(baseURL: baseURL)
        try await reasoningCapabilities(baseURL: baseURL)
        try await draftReuse(baseURL: baseURL)
        let suite = "dev.perch.files.selftest.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perch-files-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let ai = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(AIProvider.allCases.allSatisfy { $0.model.isEmpty } && AIConfiguration().models.isEmpty)
        var config = AIConfiguration(provider: .custom, baseURL: baseURL + "/v1", model: "fixture")
        precondition(ai.save(config, key: "synthetic-key"))
        var example: AIGeneratedFile?
        for apiProtocol in AIProtocol.allCases {
            config.apiProtocol = apiProtocol
            precondition(ai.save(config))
            let reasoningTab = UUID()
            precondition(ai.send("Reasoning fixture", tab: reasoningTab, browser: nil, usePage: false))
            precondition(ai.sessions[reasoningTab]?.phase == .waiting && ai.sessions[reasoningTab]?.messages.last?.reasoning == nil)
            try await wait { ai.sessions[reasoningTab]?.messages.last?.reasoning?.isEmpty == false }
            precondition(ai.sessions[reasoningTab]?.requestID != nil && ai.sessions[reasoningTab]?.messages.last?.text == "" && ai.sessions[reasoningTab]?.phase == .thinking)
            try await wait { ai.sessions[reasoningTab]?.requestID == nil }
            let reasoningSession = ai.sessions[reasoningTab]!
            precondition(reasoningSession.error == nil && reasoningSession.messages.last?.reasoning == "Inspect fixture.")
            precondition(reasoningSession.phase == nil)
            precondition(reasoningSession.messages.last?.text == "Reasoning verified")
            let restoredReasoning = AIController(defaults: defaults, conversationDirectory: directory)
            precondition(restoredReasoning.sessions[reasoningTab]?.messages.last?.reasoning == "Inspect fixture.")
            let reasoningFork = ai.forkConversation(reasoningSession.id)!
            precondition(ai.conversations[reasoningFork]?.messages.last?.reasoning == "Inspect fixture.")
            precondition(reasoningSession.markdown.contains("### 思考过程\n\nInspect fixture."))
            let reasoningView = NSHostingView(rootView: AIReasoningView(text: "Inspect fixture.", phase: .thinking))
            reasoningView.frame = NSRect(x: 0, y: 0, width: 300, height: 260)
            reasoningView.layoutSubtreeIfNeeded()
            precondition(reasoningView.fittingSize.height > 0)
            print("PASS: \(apiProtocol.rawValue) live reasoning, snapshot deduplication, final answer, persistence, Fork, export and native disclosure layout")
            let phases = UUID()
            precondition(ai.send("File phase fixture", tab: phases, browser: nil, usePage: false))
            try await wait { ai.sessions[phases]?.phase == .creatingFile }
            precondition(ai.sessions[phases]?.messages.last?.generatedFiles == nil)
            try await wait { ai.sessions[phases]?.phase == .fileReady }
            precondition(ai.sessions[phases]?.requestID != nil && ai.sessions[phases]?.messages.last?.generatedFiles?.count == 1)
            try await wait { ai.sessions[phases]?.phase == .thinking && ai.sessions[phases]?.messages.last?.text.hasPrefix("Before tool") == true }
            precondition(ai.sessions[phases]?.requestID != nil)
            try await wait { ai.sessions[phases]?.requestID == nil }
            precondition(ai.sessions[phases]?.phase == nil && ai.sessions[phases]?.error == nil)
            precondition(ai.sessions[phases]?.messages.last?.reasoning == "Second round.")
            precondition(ai.sessions[phases]?.messages.last?.text == "Before toolAfter tool")
            let fileWait = UUID()
            precondition(ai.send("File phase fixture", tab: fileWait, browser: nil, usePage: false))
            try await wait { ai.sessions[fileWait]?.phase == .fileReady }
            ai.stop(fileWait)
            precondition(ai.sessions[fileWait]?.phase == nil && ai.sessions[fileWait]?.requestID == nil)
            precondition(ai.sessions[fileWait]?.messages.last?.generatedFiles?.count == 1)
            let restoredFileWait = AIController(defaults: defaults, conversationDirectory: directory)
            precondition(restoredFileWait.sessions[fileWait]?.phase == nil && restoredFileWait.sessions[fileWait]?.messages.last?.generatedFiles?.count == 1)
            print("PASS: \(apiProtocol.rawValue) file-ready waiting, continued reasoning, completion and cancellation preserve delivered files")
            let tab = UUID()
            precondition(ai.send("File fixture", tab: tab, browser: nil, usePage: false))
            try await wait(timeout: 15) { ai.sessions[tab]?.requestID == nil }
            guard let session = ai.sessions[tab], session.error == nil,
                  let files = session.messages.last?.generatedFiles, files.count == 2 else {
                throw PerchError("File delivery failed (\(apiProtocol)): \(ai.sessions[tab]?.error ?? "missing files")")
            }
            let script = files[0]
            precondition(script.name == "helper.user.js" && script.content.utf8.count > 16384 && script.content.hasSuffix("// updated\n"))
            let calls = session.messages.last!.toolRounds!.first!.calls
            let results = session.messages.last!.toolRounds!.first!.results
            precondition(calls.count == 3)
            let firstResult = try JSONSerialization.jsonObject(with: Data(results[0].utf8)) as! [String: Any]
            let thirdResult = try JSONSerialization.jsonObject(with: Data(results[2].utf8)) as! [String: Any]
            precondition(firstResult["file_id"] as? String == thirdResult["file_id"] as? String)
            precondition(session.markdown.contains(script.content) && session.markdown.contains("````text"))
            let restored = AIController(defaults: defaults, conversationDirectory: directory)
            precondition(restored.sessions[tab]?.messages.last?.generatedFiles == files)
            let fork = ai.forkConversation(session.id)!
            precondition(ai.conversations[fork]?.messages.last?.generatedFiles == files)
            // Replay the same history across all three protocol representations.
            for replay in AIProtocol.allCases {
                config.apiProtocol = replay; precondition(ai.save(config))
                precondition(ai.send("File followup", tab: tab, browser: nil, usePage: false))
                try await wait { ai.sessions[tab]?.requestID == nil }
                precondition(ai.sessions[tab]?.error == nil && ai.sessions[tab]?.messages.last?.text == "File history verified")
            }
            config.apiProtocol = apiProtocol; precondition(ai.save(config))
            precondition(ai.send("File revision", tab: tab, browser: nil, usePage: false))
            try await wait { ai.sessions[tab]?.requestID == nil }
            precondition(ai.sessions[tab]?.messages[1].generatedFiles == files)
            precondition(ai.sessions[tab]?.messages.last?.generatedFiles?.first?.id != script.id)
            for mode in ["invalid", "interrupted", "truncated", "missing-id"] {
                let bad = UUID()
                precondition(ai.send("File \(mode)", tab: bad, browser: nil, usePage: false))
                try await wait { ai.sessions[bad]?.requestID == nil }
                precondition((ai.sessions[bad]?.messages.last?.generatedFiles ?? []).isEmpty)
                precondition(ai.sessions[bad]?.error != nil)
            }
            let first = try script.download(to: directory)
            let second = try script.download(to: directory)
            precondition(first != second && second.lastPathComponent.hasSuffix(".user.js"))
            let bytes = try Data(contentsOf: first), duplicate = try Data(contentsOf: second)
            precondition(bytes == Data(script.content.utf8) && bytes == duplicate)
            example = script
            print("PASS: \(apiProtocol.rawValue) file-only delivery, >16 KiB, multiple files, stable IDs, cross-protocol replay, versions, persistence, Fork, export and incomplete-stream rejection")
        }
        var bounded = AIReasoningStream()
        let reasoningEvent = String(data: try JSONSerialization.data(withJSONObject: [
            "choices": [["delta": ["reasoning_content": String(repeating: "思", count: 32000)]]]
        ]), encoding: .utf8)!
        for _ in 0..<12 { bounded.consume(reasoningEvent, protocol: .openAI) }
        precondition(bounded.text.hasPrefix(String(repeating: "思", count: 63950)) && bounded.text.count <= 64000 && bounded.text.contains("思考内容过长"))
        let legacyMessage = AIMessage(role: "assistant", text: "legacy")
        let legacyData = try JSONEncoder().encode(legacyMessage)
        let decodedLegacy = try JSONDecoder().decode(AIMessage.self, from: legacyData)
        precondition(decodedLegacy.reasoning == nil)
        print("PASS: reasoning display bound does not abort generation; old message archive remains readable")
        var files: [AIGeneratedFile] = []
        for (name, content) in [("../bad.py", "text"), ("a\\b.py", "text"), (".hidden", "text"),
                                ("bad\n.py", "text"), ("ok.py", ""), ("ok.py", "\0"),
                                ("ok.py", String(repeating: "x", count: AIGeneratedFile.contentLimit + 1))] {
            let args = try JSONSerialization.data(withJSONObject: ["name": name, "content": content])
            let result = try AIGeneratedFile.receive(String(decoding: args, as: UTF8.self), files: &files)
            precondition(result.contains("error") && files.isEmpty)
        }
        for n in 0..<9 {
            let args = try JSONSerialization.data(withJSONObject: ["name": "\(n).txt", "content": "text"])
            _ = try AIGeneratedFile.receive(String(decoding: args, as: UTF8.self), files: &files)
        }
        precondition(files.count == 8)
        files = []
        for n in 0..<5 {
            let args = try JSONSerialization.data(withJSONObject: ["name": "\(n).txt", "content": String(repeating: "x", count: 65536)])
            _ = try AIGeneratedFile.receive(String(decoding: args, as: UTF8.self), files: &files)
        }
        precondition(files.count == 4)
        let legacy = try JSONEncoder().encode(AIMessage(role: "assistant", text: "old"))
        let decoded = try JSONDecoder().decode(AIMessage.self, from: legacy)
        precondition(decoded.generatedFiles == nil)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AIGeneratedFileCard(file: example!).padding(20).background(Style.paper))
        SelfTests.prepareAccessibility()
        window.contentView = host; window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(nanoseconds: 250_000_000)
        host.layoutSubtreeIfNeeded()
        precondition(host.bounds.width == 420)
        if let path = ProcessInfo.processInfo.environment["PERCH_LAYOUT_EVIDENCE"],
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent("generated-file.png"))
        }
        func element(_ node: Any, label: String) -> NSObject? {
            guard let object = node as? NSObject else { return nil }
            for key in ["accessibilityLabel", "accessibilityTitle"] {
                if object.responds(to: NSSelectorFromString(key)), object.value(forKey: key) as? String == label { return object }
            }
            guard object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return nil }
            return (object.value(forKey: "accessibilityChildren") as? [Any] ?? []).lazy.compactMap { element($0, label: label) }.first
        }
        try await wait { element(host, label: "下载") != nil && element(host, label: "查看源码") != nil }
        let disclosure = element(host, label: "查看源码")!
        let press = NSSelectorFromString("accessibilityPerformPress")
        precondition(disclosure.responds(to: press))
        _ = disclosure.perform(press)
        window.setContentSize(NSSize(width: 420, height: 400))
        try await Task.sleep(nanoseconds: 150_000_000)
        func hasScroll(_ view: NSView) -> Bool { view is NSScrollView || view.subviews.contains(where: hasScroll) }
        precondition(hasScroll(host))
        var saveCalled = false
        example!.saveAs(window: window) { _ in saveCalled = true }
        try await wait { window.attachedSheet is NSSavePanel }
        let panel = window.attachedSheet as! NSSavePanel
        precondition(panel.nameFieldStringValue == example!.name)
        panel.cancel(nil)
        try await wait { window.attachedSheet == nil }
        precondition(!saveCalled)
        print("PASS: filename/content/count/total limits, byte-exact non-overwriting download, legacy decode, native file-card/source interaction and Save As cancellation")
    }
    static func reasoningCapabilities(baseURL: String) async throws {
        let suite = "dev.perch.effort.selftest.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perch-effort-\(UUID())")
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let ai = AIController(defaults: defaults, conversationDirectory: directory)
        defer { ai.shutdown() }
        var config = AIConfiguration(provider: .custom, baseURL: baseURL + "/reasoning", model: "fixture")
        func check(_ condition: @autoclosure () -> Bool, line: UInt = #line) throws {
            guard condition() else { throw PerchError("Reasoning capability assertion failed at line \(line) (\(config.apiProtocol.rawValue))") }
        }
        try check(ai.save(config, key: "synthetic-key"))
        let names = try await ai.models(for: config, key: "")
        guard names == ["fixture", "alternate"] else { throw PerchError("Unexpected reasoning catalog: \(names)") }
        let discovered = ai.providers.first(where: { $0.id == config.id })!.reasoningOptions
        guard discovered["fixture"]?.levels == ["low", "high"] && discovered["alternate"] == nil else {
            throw PerchError("Unexpected reasoning capabilities: \(discovered)")
        }
        config.baseURL = baseURL + "/v1"; config.models = names; config.reasoningOptions = discovered
        for apiProtocol in AIProtocol.allCases {
            config.apiProtocol = apiProtocol
            try check(ai.save(config))
            let tab = UUID()
            ai.selectModel("fixture", provider: config.id, tab: tab)
            ai.selectReasoningEffort("high", tab: tab)
            try check(ai.send("Effort high fixture", tab: tab, browser: nil, usePage: false))
            ai.selectReasoningEffort("low", tab: tab)
            try check(ai.send("Effort low fixture", tab: tab, browser: nil, usePage: false))
            try check(ai.queuedMessages[tab]?.first?.record.reasoningEffort == "low")
            ai.selectReasoningEffort("invalid", tab: tab)
            try check(ai.reasoningEffort(for: tab) == "low")
            ai.selectReasoningEffort("high", tab: tab)
            try await wait { ai.sessions[tab]?.requestID == nil && (ai.queuedMessages[tab] ?? []).isEmpty }
            try check(ai.sessions[tab]?.error == nil && ai.sessions[tab]?.messages.last?.text == "Effort verified")
            let restored = AIController(defaults: defaults, conversationDirectory: directory)
            try check(restored.reasoningEffort(for: tab) == "low")
            let fork = ai.forkConversation(ai.sessions[tab]!.id)!
            try check(ai.conversations[fork]?.reasoningEffort == "low")
            let newTab = UUID()
            guard restored.reasoningEffort(for: newTab) == "high" else {
                throw PerchError("New draft effort: \(restored.reasoningEffort(for: newTab) ?? "nil")")
            }
            restored.shutdown()
            ai.selectReasoningEffort("high", tab: tab)
            ai.selectReasoningEffort("", tab: tab)
            try check(ai.reasoningEffort(for: tab) == "high")
            try check(ai.send("Effort high fixture", tab: tab, browser: nil, usePage: false))
            try await wait { ai.sessions[tab]?.requestID == nil }
            try check(ai.sessions[tab]?.error == nil)
            ai.selectModel("alternate", provider: config.id, tab: tab)
            ai.selectReasoningEffort("high", tab: tab)
            try check(ai.reasoningEffort(for: tab) == nil)
            try check(ai.send("Effort unsupported fixture", tab: tab, browser: nil, usePage: false))
            try await wait { ai.sessions[tab]?.requestID == nil }
            try check(ai.sessions[tab]?.error == nil)
        }
        print("PASS: standard catalog effort discovery, three protocol request fields, queued effort snapshot, persistence, fork, invalid choice rejection and unsupported omission")
    }
    static func draftReuse(baseURL: String) async throws {
        let suite = "dev.perch.draft-reuse.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perch-draft-reuse-\(UUID())")
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let ai = AIController(defaults: defaults, conversationDirectory: directory)
        defer { ai.shutdown() }
        let config = AIConfiguration(provider: .custom, baseURL: baseURL + "/v1", model: "fixture")
        precondition(ai.save(config, key: "synthetic-key"))
        let context = AIController.homeID
        let owner = ai.newChatOwner(context: context, previous: UUID(), group: .chat)
        let originalID = ai.sessions[owner]!.id
        let attachment = AIAttachment(name: "fixture.txt", data: Data("fixture".utf8), text: "fixture", mime: nil)
        let reference = UUID(), quote = AIQuote(messageID: UUID(), text: "Fixture quote")
        ai.updateUserDraft("Keep the original draft", owner: owner)
        ai.draftFiles[owner] = [attachment]; ai.draftReferences[owner] = [reference]
        ai.draftQuotes[owner] = quote; ai[composerSelection: owner] = (2, 5, 10, true)
        let webOwner = ai.newChatOwner(context: context, previous: owner, group: .web)
        ai.updateUserDraft("Separate web draft", owner: webOwner, origin: .web)
        for _ in 0..<10 {
            precondition(ai.newChatOwner(context: context, previous: webOwner, group: .chat) == owner)
            precondition(ai.newChatOwner(context: context, previous: owner, group: .web) == webOwner)
        }
        precondition(ai.conversations.isEmpty && ai.activeConversations.isEmpty && ai.sessions[owner]?.id == originalID)
        precondition(ai.drafts[owner] == "Keep the original draft" && ai.drafts[webOwner] == "Separate web draft")
        precondition(ai.draftFiles[owner]?.first?.id == attachment.id && ai.draftReferences[owner] == [reference])
        precondition(ai.draftQuotes[owner] == quote && ai[composerSelection: owner]?.start == 2)
        var draftPublishes = 0
        let draftObservation = ai.objectWillChange.sink { draftPublishes += 1 }
        let finalDraft = "Keep the original draft after typing"
        ai.updateUserDraft("Keep the original draft 2", owner: owner)
        ai.updateUserDraft(finalDraft, owner: owner)
        let indexURL = directory.appendingPathComponent("conversations.json")
        try await wait {
            (try? String(contentsOf: indexURL, encoding: .utf8))?.contains(finalDraft) == true
        }
        precondition(draftPublishes == 0 && ai.drafts[owner] == finalDraft)
        draftObservation.cancel()
        let restored = AIController(defaults: defaults, conversationDirectory: directory)
        defer { restored.shutdown() }
        precondition(restored.newChatOwner(context: context, previous: webOwner, group: .chat) == owner)
        precondition(restored.conversations.isEmpty && restored.recentConversations.isEmpty)
        precondition(restored.drafts[owner] == ai.drafts[owner] &&
                     restored.draftFiles[owner]?.first?.id == attachment.id && restored.draftQuotes[owner] == quote)
        precondition(restored.draftFiles[owner]?.first?.data == attachment.data &&
                     restored.draftFiles[owner]?.first?.text == attachment.text)
        let index = try String(contentsOf: indexURL, encoding: .utf8)
        precondition(index.contains("externalContent") && !index.contains(attachment.data.base64EncodedString()))
        let blobDirectory = directory.appendingPathComponent("attachments")
        let blob = blobDirectory.appendingPathComponent(attachment.id.uuidString + ".plist")
        let before = try FileManager.default.attributesOfItem(atPath: blob.path)
        let orphan = blobDirectory.appendingPathComponent(UUID().uuidString + ".plist")
        try FileManager.default.copyItem(at: blob, to: orphan)
        ai.saveConversations()
        let after = try FileManager.default.attributesOfItem(atPath: blob.path)
        guard let inode = before[.systemFileNumber] as? NSNumber,
              inode == after[.systemFileNumber] as? NSNumber else {
            throw PerchError("Unchanged attachment was rewritten")
        }
        guard !FileManager.default.fileExists(atPath: orphan.path) else {
            throw PerchError("Orphan attachment survived a successful archive save")
        }
        let originalBlob = try Data(contentsOf: blob)
        try FileManager.default.removeItem(at: blob)
        for corrupt in [false, true] {
            if corrupt { try Data("invalid plist".utf8).write(to: blob) }
            let recovered = AIController(defaults: defaults, conversationDirectory: directory)
            guard let file = recovered.draftFiles[owner]?.first else {
                throw PerchError("Missing attachment prevented loading its draft")
            }
            precondition(recovered.drafts[webOwner] == "Separate web draft" && recovered.drafts[owner] == finalDraft)
            precondition(file.contentUnavailable && file.id == attachment.id && file.name == attachment.name)
            precondition(!recovered.send("Try missing file", tab: owner, browser: nil, usePage: false, attachments: [file]))
            let exported = try JSONDecoder().decode(AIAttachment.self, from: JSONEncoder().encode(file))
            precondition(exported.contentUnavailable && exported.id == file.id)
            recovered.shutdown()
            precondition(FileManager.default.fileExists(atPath: blob.path) == corrupt)
            let savedIndex = try String(contentsOf: indexURL, encoding: .utf8)
            precondition(savedIndex.contains("externalContent") && savedIndex.contains(attachment.id.uuidString))
        }
        try originalBlob.write(to: blob, options: .atomic)
        print("PASS: missing and corrupt attachment blobs preserve unrelated drafts and attachment metadata")
        precondition(!ai.send("", tab: owner, browser: nil, usePage: false))
        precondition(ai.activeConversations.isEmpty)
        precondition(ai.newChatOwner(context: context, previous: owner, group: .chat) == owner)
        precondition(ai.send("Reasoning fixture", tab: owner, browser: nil, usePage: false))
        precondition(ai.activeConversations.map(\.id) == [originalID])
        let next = ai.newChatOwner(context: context, previous: owner, group: .chat)
        precondition(next != owner && ai.sessions[next]?.messages.isEmpty == true)
        for _ in 0..<10 {
            precondition(ai.newChatOwner(context: context, previous: owner, group: .chat) == next)
            precondition(ai.newChatOwner(context: context, previous: owner) == next)
        }
        precondition(ai.conversations.count == 1 && ai.activeConversations.map(\.id) == [originalID] &&
                     ai.sessions[owner]?.id == originalID)
        try await wait { ai.sessions[owner]?.requestID == nil }
        precondition(ai.sessions[owner]?.error == nil)
        ai.archiveConversations([ai.sessions[next]!.id])
        let afterArchive = ai.newChatOwner(context: context, previous: next, group: .chat)
        precondition(afterArchive != next && ai.sessions[afterArchive]?.isArchived != true)
        print("PASS: repeated group plus reuses unsent drafts, preserves content and selection, restores after restart and advances only after accepted send")
    }
    static func activityChecks() async throws {
        var message = AIMessage(role: "assistant", text: "")
        for status in [nil, "已允许联网，等待模型调用", "本轮未调用搜索"] as [String?] {
            message.searchStatus = status
            precondition(!AISearchEvidence.isVisible(message))
        }
        message.searchStatus = "正在搜索…"
        precondition(AISearchEvidence.isVisible(message))
        message.searchStatus = "搜索完成"
        message.searchSources = [AISearchSource(title: "Fixture source", url: URL(string: "https://fixture.invalid/source")!)]
        SelfTests.prepareAccessibility()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 360, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        window.contentView = host; window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        func element(_ node: Any, label: String) -> NSObject? {
            guard let object = node as? NSObject else { return nil }
            for key in ["accessibilityLabel", "accessibilityTitle"] {
                if object.responds(to: NSSelectorFromString(key)), object.value(forKey: key) as? String == label { return object }
            }
            guard object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return nil }
            return (object.value(forKey: "accessibilityChildren") as? [Any] ?? []).lazy.compactMap { element($0, label: label) }.first
        }
        for phase in [AIResponsePhase.waiting, .creatingFile, .fileReady, .thinking, .answering, .tools] {
            host.rootView = AnyView(AIReasoningView(text: "", phase: phase)
                .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
            try await wait { element(host, label: phase.title) != nil }
            precondition(element(host, label: "已停止") == nil)
        }
        var openedSources: [URL] = []
        for (title, view) in [
            ("搜索完成 · 1 个来源", AnyView(AISearchEvidence(message: message, openURL: { openedSources.append($0) }))),
            ("思考过程", AnyView(AIReasoningView(text: "Fixture reasoning")))
        ] {
            host.rootView = AnyView(view.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
            try await wait { element(host, label: title) != nil }
            func expanded() -> Bool {
                guard let button = element(host, label: title),
                      button.responds(to: NSSelectorFromString("accessibilityValue")) else { return false }
                return button.value(forKey: "accessibilityValue") as? String == "已展开"
            }
            precondition(!expanded())
            // Exercise physical hit areas for the arrow, symbol, title and empty trailing area.
            for offset in [6.0, 29.0, 66.0, 250.0] {
                for expected in [true, false] {
                    host.layoutSubtreeIfNeeded()
                    let button = element(host, label: title)!
                    let frame = (button.value(forKey: "accessibilityFrame") as! NSValue).rectValue
                    precondition(frame.width > 280)
                    let point = window.convertPoint(fromScreen: NSPoint(x: frame.minX + offset, y: frame.midY))
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
                    }
                    try await wait { expanded() == expected }
                }
            }
            if title == "搜索完成 · 1 个来源" {
                let header = element(host, label: title)!
                let frame = (header.value(forKey: "accessibilityFrame") as! NSValue).rectValue
                let headerPoint = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(with: type, location: headerPoint, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!)
                }
                try await wait { expanded() && element(host, label: "Fixture source") != nil }
                let sourceButton = element(host, label: "Fixture source")!
                let sourceFrame = (sourceButton.value(forKey: "accessibilityFrame") as! NSValue).rectValue
                let sourcePoint = window.convertPoint(fromScreen: NSPoint(x: sourceFrame.midX, y: sourceFrame.midY))
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(with: type, location: sourcePoint, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 3, clickCount: 1, pressure: 1)!)
                }
                try await wait { openedSources == message.searchSources!.map(\.url) }
            }
        }
        print("PASS: idle and legacy search hints hidden; search and reasoning expand/collapse from arrow, icon, text and trailing row")
        func reasoningScroll(_ node: NSView) -> AIReasoningScrollView? {
            if let scroll = node as? AIReasoningScrollView { return scroll }
            return node.subviews.lazy.compactMap(reasoningScroll).first
        }
        func renderDisclosure(text: String, phase: AIResponsePhase?, hasBody: Bool) {
            host.rootView = AnyView(AIReasoningView(text: text, phase: phase, hasBody: hasBody)
                .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
            host.layoutSubtreeIfNeeded()
        }
        func disclosureExpanded() -> Bool {
            host.layoutSubtreeIfNeeded()
            return reasoningScroll(host) != nil
        }
        renderDisclosure(text: "", phase: .thinking, hasBody: false)
        try await wait { element(host, label: AIResponsePhase.thinking.title) != nil }
        precondition(!disclosureExpanded())
        renderDisclosure(text: "Inspect fixture.", phase: .thinking, hasBody: false)
        try await wait { disclosureExpanded() }
        // The first body delta may arrive before the phase changes.
        renderDisclosure(text: "Inspect fixture.", phase: .thinking, hasBody: true)
        try await wait { !disclosureExpanded() }
        renderDisclosure(text: "Inspect fixture.", phase: .answering, hasBody: true)
        try await wait { element(host, label: AIResponsePhase.answering.title) != nil }
        let disclosure = element(host, label: AIResponsePhase.answering.title)!
        _ = disclosure.perform(NSSelectorFromString("accessibilityPerformPress"))
        try await wait { disclosureExpanded() }
        renderDisclosure(text: "Inspect fixture. More reasoning.", phase: .thinking, hasBody: true)
        try await wait { element(host, label: AIResponsePhase.thinking.title) != nil }
        precondition(disclosureExpanded())
        renderDisclosure(text: "Inspect fixture. More reasoning.", phase: nil, hasBody: true)
        try await wait { element(host, label: "思考过程") != nil }
        precondition(disclosureExpanded())
        _ = element(host, label: "思考过程")!.perform(NSSelectorFromString("accessibilityPerformPress"))
        try await wait { !disclosureExpanded() }
        renderDisclosure(text: "Inspect fixture. Tool reasoning.", phase: .thinking, hasBody: true)
        try await wait { element(host, label: AIResponsePhase.thinking.title) != nil }
        precondition(!disclosureExpanded())
        host.rootView = AnyView(EmptyView())
        try await wait { element(host, label: AIResponsePhase.thinking.title) == nil }
        renderDisclosure(text: "Saved reasoning.", phase: nil, hasBody: true)
        try await wait { element(host, label: "思考过程") != nil }
        precondition(!disclosureExpanded())
        print("PASS: reasoning expands before body, collapses at first body delta, preserves manual choice through later reasoning and defaults closed in history")
        var reasoningText = (0..<80).map { "Thought line \($0): inspecting the fixture." }.joined(separator: "\n")
        func renderReasoning(active: Bool) {
            host.rootView = AnyView(ScrollView {
                VStack(alignment: .leading) {
                    AIReasoningView(text: reasoningText, phase: active ? .thinking : nil)
                    AIMarkdownView(text: String(repeating: "Outer conversation fixture.\n\n", count: 40), openURL: { _ in })
                }.padding(16)
            })
        }
        renderReasoning(active: true)
        try await wait {
            host.layoutSubtreeIfNeeded()
            guard let scroll = reasoningScroll(host) else { return false }
            return scroll.bottom > 500 && abs(scroll.bottom - scroll.contentView.bounds.minY) < 4
        }
        var scroll = reasoningScroll(host)!
        precondition(scroll.frame.height <= 221)
        let initialBottom = scroll.bottom
        reasoningText += "\n" + String(repeating: "New reasoning line.\n", count: 10)
        renderReasoning(active: true)
        try await wait {
            host.layoutSubtreeIfNeeded()
            return scroll.bottom > initialBottom && abs(scroll.bottom - scroll.contentView.bounds.minY) < 4
        }
        func wheel(_ delta: Int32, in scroll: AIReasoningScrollView) {
            let event = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)!)!
            scroll.editor.scrollWheel(with: event)
        }
        wheel(90, in: scroll)
        try await wait { !scroll.followsBottom && scroll.bottom - scroll.contentView.bounds.minY > 80 }
        let readingY = scroll.contentView.bounds.minY
        precondition(readingY > 20, "Exercise a reader in the middle, not just the top")
        let priorHeight = scroll.bottom
        reasoningText += "\n" + String(repeating: "More reasoning line.\n", count: 10)
        renderReasoning(active: true)
        try await wait { host.layoutSubtreeIfNeeded(); return scroll.bottom > priorHeight }
        precondition(abs(scroll.contentView.bounds.minY - readingY) < 2, "New reasoning must not move a reader who scrolled up")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
        precondition(scroll.followsBottom)
        let resumedHeight = scroll.bottom
        reasoningText += "\n" + String(repeating: "Resumed reasoning line.\n", count: 10)
        renderReasoning(active: true)
        try await wait {
            host.layoutSubtreeIfNeeded()
            return scroll.bottom > resumedHeight && abs(scroll.bottom - scroll.contentView.bounds.minY) < 4
        }
        renderReasoning(active: false)
        try await wait { reasoningScroll(host)?.active == false }
        func toggleReasoning() {
            host.layoutSubtreeIfNeeded()
            let button = element(host, label: "思考过程")!
            let press = NSSelectorFromString("accessibilityPerformPress")
            precondition(button.responds(to: press))
            _ = button.perform(press)
        }
        toggleReasoning()
        try await wait { reasoningScroll(host) == nil }
        toggleReasoning()
        try await wait {
            host.layoutSubtreeIfNeeded()
            return reasoningScroll(host).map { $0.bottom > 500 && $0.frame.height > 200 && $0.frame.height <= 221 } == true
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        host.layoutSubtreeIfNeeded()
        scroll = reasoningScroll(host)!
        precondition(scroll.editor.isSelectable && !scroll.editor.isEditable)
        print("PASS: reasoning follows bottom and pauses/resumes; reopened reasoning retains its bounded height and selectable read-only text")
    }
    static func searchChecks(baseURL: String) async throws {
        try await activityChecks()
        let suite = "dev.perch.search.selftest.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perch-search-\(UUID())")
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let legacyOff = UUID()
        let legacy = AISession(messages: [AIMessage(role: "user", text: "legacy search fixture")], searchChoice: .off)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(AIConversationArchive(conversations: [legacy.id: legacy], tabs: [legacyOff: legacy.id]))
            .write(to: directory.appendingPathComponent("conversations.json"))
        let ai = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(!ai.searchEnabled(for: legacyOff) && ai.searchChoice(for: legacyOff) == .automatic)
        ai.setSearchSource(.native, tab: legacyOff)
        precondition(!ai.searchEnabled(for: legacyOff) && ai.searchRoute(for: legacyOff) == .off)
        ai.setSearchEnabled(true, tab: legacyOff)
        precondition(ai.searchEnabled(for: legacyOff) && ai.searchChoice(for: legacyOff) == .native)
        ai.clear(legacyOff)
        var model = AIConfiguration(provider: .custom, baseURL: baseURL + "/v1", model: "fixture")
        var search = AISearchConfiguration()
        search.baseURL = baseURL + "/v1"
        precondition(search.endpoint?.path == "/v1/tools/search")
        precondition(ai.save(model, key: "synthetic-key") && ai.saveSearch(search, key: "synthetic-search-key"))
        precondition(ai.automaticSearchTitle(for: UUID()) == search.name)
        let stored = String(data: defaults.data(forKey: "aiSearchProviders")!, encoding: .utf8)!
        precondition(!stored.contains("synthetic-search-key") && model.account != search.account)
        for args in ["not-json", "[]", "{}", "{\"query\":\"\"}", "{\"query\":\"q\",\"count\":true}", "{\"query\":\"q\",\"count\":1.2}", "{\"query\":\"q\",\"count\":11}", "{\"query\":\"q\",\"url\":\"https://example.com\"}",
                     "{\"query\":\"q\",\"num\":true}", "{\"query\":\"q\",\"num\":1.2}", "{\"query\":\"q\",\"num\":11}",
                     "{\"query\":\"q\",\"count\":3,\"num\":6}"] {
            do { _ = try AISearchResult.arguments(args); preconditionFailure("Invalid search arguments accepted") }
            catch {}
        }
        let (query, count) = try AISearchResult.arguments("{\"query\":\"fixture\",\"count\":3}")
        precondition(query == "fixture" && count == 3)
        let (aliasQuery, aliasCount) = try AISearchResult.arguments("{\"query\":\"合成供应商 最新 模型 官网\",\"num\":6}")
        precondition(aliasQuery == "合成供应商 最新 模型 官网" && aliasCount == 6)
        let (_, matchingCount) = try AISearchResult.arguments("{\"query\":\"fixture\",\"count\":3,\"num\":3}")
        precondition(matchingCount == 3)
        do {
            _ = try AISearchResult.arguments("{\"query\":\"valid query\",\"url\":\"https://example.com\"}")
            preconditionFailure("Unexpected search field accepted")
        } catch let error as PerchError { precondition(error.message.contains("仅支持") && !error.message.contains("query 必须")) }
        let (_, defaultCount) = try AISearchResult.arguments("{\"query\":\"fixture\"}")
        precondition(defaultCount == 5)
        precondition(AISearchSource.collect([["url": "javascript:alert(1)"], ["url": "https://user:secret@example.com"],
                                            ["url": "https://example.com", "title": "source"]]).count == 1)
        precondition(AINativeSearch.standard.effectiveProtocol(.openAI) == .responses)
        precondition(AINativeSearch.deepSeek.effectiveProtocol(.openAI) == .openAI)
        precondition(AINativeSearch.standard.definition(protocol: .openAI)?["type"] as? String == "web_search")
        var emptyNative = AIPageToolStream()
        try emptyNative.consume("{\"choices\":[{\"delta\":{\"server_tool_calls\":[]}}]}", protocol: .openAI)
        precondition(!emptyNative.searched)
        for protocolValue in AIProtocol.allCases {
            model.apiProtocol = protocolValue; model.nativeSearch = .deepSeek
            precondition(ai.save(model))
            let native = UUID()
            precondition(ai.searchRoute(for: native) == .native)
            precondition(ai.send("Search native fixture", tab: native, browser: nil, usePage: false))
            try await wait(timeout: 90) { ai.sessions[native]?.requestID == nil }
            let nativeAnswer = ai.sessions[native]!.messages.last!
            precondition(ai.sessions[native]?.error == nil && nativeAnswer.text.hasPrefix("Search verified"))
            precondition(nativeAnswer.searchSources?.first?.url.absoluteString == "https://search.fixture.invalid/source")
            precondition(nativeAnswer.searchEvents?.isEmpty == false && nativeAnswer.usage?.isEmpty == false)
            precondition(AISearchEvidence.isVisible(nativeAnswer))
            precondition((nativeAnswer.searchEvents ?? []).reduce(0) { $0 + $1.count } < 8192)
            if protocolValue != .openAI {
                precondition(nativeAnswer.toolRounds?.last?.calls.isEmpty == true && nativeAnswer.responseText == "")
            }
            if protocolValue == .responses {
                let overflow = UUID()
                precondition(ai.send("Search native overflow fixture", tab: overflow, browser: nil, usePage: false))
                try await wait(timeout: 30) { ai.sessions[overflow]?.requestID == nil }
                precondition(ai.sessions[overflow]?.error == "原生搜索记录超过大小限制。")
                print("PASS: >1 MiB reasoning excluded from search records, completion reasoning omitted, sources/usage retained, actual search overflow rejected")
            }
            precondition(ai.send("Search native followup fixture", tab: native, browser: nil, usePage: false))
            try await wait { ai.sessions[native]?.requestID == nil }
            precondition(ai.sessions[native]?.error == nil)
            ai.setSearchChoice(.off, tab: native)
            precondition(ai.searchRoute(for: native) == .off)
            precondition(ai.send("Search off fixture", tab: native, browser: nil, usePage: false))
            try await wait { ai.sessions[native]?.requestID == nil }
            precondition(ai.sessions[native]?.error == nil && ai.sessions[native]?.messages.last?.searchStatus == nil)
            let external = UUID()
            ai.setSearchChoice(.deepSeek, tab: external)
            precondition(ai.send("Search external fixture", tab: external, browser: nil, usePage: false))
            try await wait { ai.sessions[external]?.requestID == nil }
            let answer = ai.sessions[external]!.messages.last!
            precondition(ai.sessions[external]?.error == nil && answer.text == "Search verified" && answer.searchStatus == "搜索完成")
            precondition(answer.toolRounds?.first?.calls.first?.name == "web_search" && answer.searchSources?.count == 1)
            precondition(ai.sessions[external]!.markdown.contains("搜索来源") && ai.sessions[external]!.markdown.contains("https://search.fixture.invalid/source"))
            precondition(ai.send("Search external followup fixture", tab: external, browser: nil, usePage: false))
            try await wait { ai.sessions[external]?.requestID == nil }
            precondition(ai.sessions[external]?.error == nil)
            let alias = UUID()
            ai.setSearchChoice(.deepSeek, tab: alias)
            precondition(ai.send("Search external num fixture", tab: alias, browser: nil, usePage: false))
            try await wait { ai.sessions[alias]?.requestID == nil }
            let aliasAnswer = ai.sessions[alias]!.messages.last!
            precondition(ai.sessions[alias]?.error == nil && aliasAnswer.searchStatus == "搜索完成")
            precondition(aliasAnswer.toolRounds?.first?.calls.first?.arguments.contains("\"num\"") == true)
            precondition(aliasAnswer.toolRounds?.count == 1 && aliasAnswer.toolRounds?.first?.results.first?.contains("\"error\"") == false)
            let idle = UUID()
            precondition(ai.send("Search idle fixture", tab: idle, browser: nil, usePage: false))
            try await wait { ai.sessions[idle]?.requestID == nil }
            precondition(ai.sessions[idle]?.messages.last?.searchStatus == nil)
            precondition(!AISearchEvidence.isVisible(ai.sessions[idle]!.messages.last!))
            search.baseURL = baseURL + "/search-slow"
            precondition(ai.saveSearch(search))
            let cancelled = UUID()
            ai.setSearchChoice(.deepSeek, tab: cancelled)
            precondition(ai.send("Search external fixture", tab: cancelled, browser: nil, usePage: false))
            try await wait { ai.sessions[cancelled]?.messages.last?.searchStatus == "正在搜索…" }
            precondition(ai.sessions[cancelled]?.phase == .tools)
            ai.stop(cancelled)
            precondition(ai.sessions[cancelled]?.phase == nil && ai.sessions[cancelled]?.requestID == nil)
            precondition(ai.sessions[cancelled]?.messages.last?.searchStatus == "搜索已停止")
            let stopped = AIController(defaults: defaults, conversationDirectory: directory)
            precondition(stopped.sessions[cancelled]?.messages.last?.searchStatus == "搜索已停止" && stopped.sessions[cancelled]?.phase == nil)
            search.baseURL = baseURL + "/v1"
            precondition(ai.saveSearch(search))
            print("PASS: \(protocolValue.rawValue) search cancellation ends activity and persists stopped status")
        }
        model.apiProtocol = .responses; model.nativeSearch = .standard
        precondition(ai.save(model))
        let standard = UUID()
        precondition(ai.send("Search standard fixture", tab: standard, browser: nil, usePage: false))
        try await wait { ai.sessions[standard]?.requestID == nil }
        precondition(ai.sessions[standard]?.error == nil && ai.sessions[standard]?.messages.last?.searchSources?.count == 1)
        for (mode, paths) in [("sparse", ["source"]), ("multiple", ["source", "second", "citation"])] {
            let tab = UUID()
            precondition(ai.send("Search standard \(mode) fixture", tab: tab, browser: nil, usePage: false))
            try await wait { ai.sessions[tab]?.requestID == nil }
            let answer = ai.sessions[tab]!.messages.last!
            precondition(ai.sessions[tab]?.error == nil &&
                         Set(answer.searchSources!.map { $0.url.lastPathComponent }) == Set(paths))
        }
        model.apiProtocol = .openAI
        let originalAccount = model.account
        precondition(ai.save(model))
        let standardChat = UUID()
        precondition(ai.searchRoute(for: standardChat) == .native)
        for question in ["Search standard chat fixture", "Search standard chat followup fixture"] {
            precondition(ai.send(question, tab: standardChat, browser: nil, usePage: false))
            try await wait { ai.sessions[standardChat]?.requestID == nil }
            precondition(ai.sessions[standardChat]?.error == nil)
            precondition(ai.sessions[standardChat]?.messages.last?.toolRounds?.last?.apiProtocol == .responses ||
                         question.contains("followup"))
        }
        precondition(ai.configuration.apiProtocol == .openAI && ai.configuration.account == originalAccount)
        ai.setSearchChoice(.off, tab: standardChat)
        ai.setSearchSource(.native, tab: standardChat)
        precondition(!ai.searchEnabled(for: standardChat) && ai.searchChoice(for: standardChat) == .native &&
                     ai.searchRoute(for: standardChat) == .off)
        precondition(ai.send("Search standard chat off fixture", tab: standardChat, browser: nil, usePage: false))
        try await wait { ai.sessions[standardChat]?.requestID == nil }
        precondition(ai.sessions[standardChat]?.error == nil && ai.sessions[standardChat]?.messages.last?.searchStatus == nil)
        ai.setSearchEnabled(true, tab: standardChat)
        precondition(ai.searchRoute(for: standardChat) == .native && ai.searchChoice(for: standardChat) == .native)
        ai.setSearchEnabled(false, tab: standardChat)
        let nativeQueue = UUID()
        ai.setSearchChoice(.off, tab: nativeQueue)
        precondition(ai.send("queue first fixture", tab: nativeQueue, browser: nil, usePage: false))
        ai.setSearchChoice(.native, tab: nativeQueue)
        precondition(ai.send("Search standard chat fixture", tab: nativeQueue, browser: nil, usePage: false))
        precondition(ai.queuedMessages[nativeQueue]?.first?.record.searchChoice == .native)
        ai.setSearchChoice(.off, tab: nativeQueue)
        try await wait { ai.sessions[nativeQueue]?.requestID == nil && (ai.queuedMessages[nativeQueue] ?? []).isEmpty }
        precondition(ai.sessions[nativeQueue]?.error == nil && ai.sessions[nativeQueue]?.messages.last?.searchSources?.count == 1)
        model.apiProtocol = .openAI; model.nativeSearch = .none
        precondition(ai.save(model) && ai.searchRoute(for: UUID()) == .deepSeek)
        precondition(ai.automaticSearchTitle(for: UUID()) == search.name)
        let queued = UUID()
        ai.setSearchChoice(.off, tab: queued)
        precondition(ai.send("queue first fixture", tab: queued, browser: nil, usePage: false))
        ai.setSearchChoice(.deepSeek, tab: queued)
        precondition(ai.send("Search external fixture", tab: queued, browser: nil, usePage: false))
        precondition(ai.queuedMessages[queued]?.first?.record.searchChoice == .deepSeek)
        var alternative = AISearchConfiguration()
        alternative.baseURL = baseURL + "/search-error"
        precondition(ai.saveSearch(alternative, key: "synthetic-alternative-key"))
        ai.selectSearch(alternative.id)
        precondition(ai.queuedMessages[queued]?.first?.record.searchConfiguration?.id == search.id)
        ai.setSearchChoice(.off, tab: queued)
        try await wait { ai.sessions[queued]?.requestID == nil && (ai.queuedMessages[queued] ?? []).isEmpty }
        precondition(ai.sessions[queued]?.messages.last?.searchStatus == "搜索完成")
        ai.deleteSearch(alternative.id)
        let changedSearchQueue = UUID()
        ai.setSearchChoice(.off, tab: changedSearchQueue)
        precondition(ai.send("queue first fixture", tab: changedSearchQueue, browser: nil, usePage: false))
        ai.setSearchChoice(.deepSeek, tab: changedSearchQueue)
        precondition(ai.send("Search external fixture", tab: changedSearchQueue, browser: nil, usePage: false))
        let originalSearch = search
        let searchQueueID = ai.queuedMessages[changedSearchQueue]!.first!.id
        search.baseURL = baseURL + "/search-error"
        precondition(ai.saveSearch(search, key: "synthetic-rotated-key"))
        try await wait { ai.sessions[changedSearchQueue]?.requestID == nil }
        precondition(ai.pausedQueues.contains(changedSearchQueue) &&
                     ai.queuedMessages[changedSearchQueue]?.first?.id == searchQueueID &&
                     ai.sessions[changedSearchQueue]?.messages.filter { $0.role == "user" }.count == 1)
        precondition(ai.saveSearch(originalSearch, key: "synthetic-search-key"))
        ai.resumeQueue(changedSearchQueue)
        try await wait { ai.sessions[changedSearchQueue]?.requestID == nil && ai.queuedMessages[changedSearchQueue]?.isEmpty != false }
        precondition(ai.sessions[changedSearchQueue]?.messages.last?.searchStatus == "搜索完成")
        search.baseURL = baseURL + "/search-error"
        precondition(ai.saveSearch(search))
        let failed = UUID()
        ai.setSearchChoice(.deepSeek, tab: failed)
        precondition(ai.send("Search external fixture", tab: failed, browser: nil, usePage: false))
        try await wait { ai.sessions[failed]?.requestID == nil }
        precondition(ai.sessions[failed]?.messages.last?.searchStatus?.contains("失败") == true)
        precondition(ai.sessions[failed]?.messages.last?.toolRounds?.first?.results.first?.contains("error") == true)
        ai.saveConversations()
        let restored = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(restored.searchConfiguration == search && restored.searchChoice(for: failed) == .deepSeek)
        precondition(!restored.searchEnabled(for: standardChat) && restored.searchChoice(for: standardChat) == .native &&
                     restored.searchRoute(for: standardChat) == .off)
        precondition(restored.sessions[standard]?.messages.last?.searchSources?.count == 1)
        precondition(restored.sessions[nativeQueue]?.messages.last?.toolRounds?.last?.apiProtocol == .responses)
        ai.removeSearchKey()
        precondition(ai.searchRoute(for: UUID()) == .off && ai.ready)
        ai.deleteSearch()
        precondition(ai.searchProviders.isEmpty && AIController(defaults: defaults).searchProviders.isEmpty)
        defaults.removeObject(forKey: "aiSearchProviders")
        let damaged = Data("damaged".utf8)
        defaults.set(damaged, forKey: "aiSearchProvider")
        let protected = AIController(defaults: defaults)
        precondition(!protected.saveSearch(search, key: "synthetic-search-key"))
        protected.deleteSearch()
        precondition(defaults.data(forKey: "aiSearchProvider") == damaged)
        print("PASS: native/standard search, direct HTTP in all protocols, independent keys, sources/usage/history/export, off/idle/error and frozen queue route")
    }
    private static func modelContextChecks(baseURL: String) async throws {
        let permissive = AIModelLimits.discover(["id": "auto", "metadata": ["context_window": 100_000]])
        precondition(!permissive.hasWindow &&
            !permissive.fillingMissing(from: AIModelLimits(context: 100_000)).hasWindow)
        let dynamic = AIModelLimits.discover(["id": "auto", "effective_input_limit": 24_000])
        precondition(dynamic.inputBudget(reserving: 4096) == 21_600)
        let conflicting = AIModelLimits.discover(["context_length": 32_000, "max_input_tokens": 64_000,
                                                 "limit": ["context": 64_000, "output": 4096]])
        precondition(conflicting.inputBudget(reserving: 4096) == 25_114)
        precondition(!AIModelLimits.discover(["context_window": true, "max_input_tokens": 1.5]).hasWindow)
        precondition(AIModelLimits.catalog(for: URL(string: "https://api.deepseek.com/v1/models")!,
                                           model: "deepseek-flash")?.hasWindow == true)
        precondition(AIModelLimits.catalog(for: URL(string: "https://gateway.fixture.invalid/v1/models")!,
                                           model: "deepseek-flash") == nil)

        let runtime = AIModelRuntime()
        let provider = AIConfiguration(provider: .custom, baseURL: baseURL + "/context")
        let history = [AIMessage(role: "user", text: "older question"),
                       AIMessage(role: "assistant", text: String(repeating: "界", count: 30_000)),
                       AIMessage(role: "user", text: "recent question"),
                       AIMessage(role: "assistant", text: "recent answer")]
        for (model, prompt) in [("short", "budget fixture"), ("long", "budget fixture"),
                                ("auto", "budget fixture"), ("long", "overflow fixture")] {
            let input = AITurnInput(configuration: provider, model: model, key: "synthetic-key", search: nil,
                searchKey: nil, route: .off, history: history, content: prompt, attachments: [],
                pages: AIBrowserAccess(references: [], referenceIDs: [], available: []),
                assistant: AIMessage(role: "assistant", text: ""))
            var answer = ""
            try await runtime.run(input) { if case .message(let message, _) = $0 { answer = message.text } }
            precondition(answer == "Search verified")
        }
        print("PASS: discovered input windows alter real payloads, unknown routes fall back, and explicit overflow trims history once")
    }

    static func run(baseURL: String, desktop: Bool) async throws {
        try await quoteRequests(baseURL: baseURL)
        setbuf(stdout, nil)
        guard URL(string: baseURL)?.host == "127.0.0.1" else { throw PerchError("AI self-check requires a loopback fixture") }
        try await modelContextChecks(baseURL: baseURL)
        let suite = "dev.perch.ai.selftest.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perch-ai-conversations-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let ai = AIController(defaults: defaults, conversationDirectory: directory)
        var config = AIConfiguration(provider: .custom, baseURL: baseURL + "/v1", model: "fixture")
        let uiConfiguration = config
        precondition(config.endpoint?.path == "/v1/chat/completions")
        var remote = AIConfiguration(provider: .custom, baseURL: "http://192.0.2.1/v1", model: "fixture")
        precondition(remote.endpoint?.scheme == "http" && remote.modelsURL?.path == "/v1/models")
        remote.baseURL = "https://example.com/v1/chat/completions"
        precondition(remote.modelsURL?.absoluteString == "https://example.com/v1/models")
        let legacy = try JSONSerialization.data(withJSONObject: ["provider": AIProvider.custom.rawValue, "baseURL": baseURL + "/v1", "model": "fixture"])
        let migrated = try JSONDecoder().decode(AIConfiguration.self, from: legacy)
        precondition(migrated.keyEnvironment == nil && migrated.endpoint == config.endpoint && migrated.models == ["fixture"] && migrated.legacyAccount != nil && migrated.nativeSearch == .none)
        precondition(!migrated.automaticProtocol && !migrated.automaticSearch)
        precondition(!AICapabilityProbe.searchCompleted(["type": "response.web_search_call.in_progress"]))
        precondition(!AICapabilityProbe.searchCompleted(["text": "Searched https://example.com"]))
        precondition(AICapabilityProbe.searchCompleted(["type": "web_search_call", "status": "completed"]))
        precondition(!AICapabilityProbe.searchFailed(["type": "web_search_call", "status": "completed", "error": NSNull()]))
        let nullErrorDelta = try AIStream.text(#"{"error":null,"choices":[{"delta":{"content":"OK"}}]}"#)
        precondition(nullErrorDelta == "OK")
        precondition(AICapabilityProbe.searchFailed(["content": [["type": "web_search_tool_result_error"]]]))
        func probeEvent(_ json: String) -> [String: Any] {
            try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        }
        precondition(AICapabilityProbe.searchCompleted(probeEvent(#"{"choices":[{"server_tool_event":{"type":"call_completed","call":{"type":"deepseek_web_search","status":"completed"}}}]}"#)))
        precondition(AICapabilityProbe.searchCompleted(probeEvent(#"{"choices":[{"delta":{"server_tool_calls":[{"calls":[{"type":"deepseek_web_search","status":"completed"}]}]}}]}"#)))
        precondition(!AICapabilityProbe.searchCompleted(probeEvent(#"{"choices":[{"server_tool_event":{"type":"call_started","call":{"type":"deepseek_web_search"}}}]}"#)))
        precondition(!AICapabilityProbe.searchCompleted(probeEvent(#"{"choices":[{"delta":{"server_tool_calls":[{"calls":[{"type":"deepseek_read_url","status":"completed"}]}]}}]}"#)))
        precondition(AICapabilityProbe.searchFailed(probeEvent(#"{"choices":[{"server_tool_event":{"call":{"type":"deepseek_web_search","status":"failed"}}}]}"#)))
        var detectedModel = config
        detectedModel.automaticProtocol = true; detectedModel.automaticSearch = true
        detectedModel.capabilities["fixture"] = AIModelCapability(connection: detectedModel.capabilityConnection,
            credential: AIModelCapability.credentialID("synthetic-key"), chatProtocol: .openAI,
            search: .standard, searchProtocol: .responses)
        precondition(detectedModel.resolved(for: "fixture", searching: true).apiProtocol == .responses)
        precondition(detectedModel.resolved(for: "other").nativeSearch == .none)
        detectedModel.baseURL = "https://changed-fixture.invalid/v1"
        precondition(detectedModel.capability(for: "fixture") == nil)
        for value in ["https://user:pass@example.com", "https://example.com/v1?key=secret",
                      "https://example.com/#secret", "file:///tmp", "https:///"] {
            precondition(AIConfiguration(provider: .custom, baseURL: value, model: "fixture").endpoint == nil)
        }
        precondition(ai.save(config, key: "synthetic-key"))
        precondition(ai.ready && !String(data: defaults.data(forKey: "aiProviders")!, encoding: .utf8)!.contains("synthetic-key"))
        let catalog = try await ai.models(for: config, key: "")
        precondition(catalog == ["fixture", "alternate"])
        let variable = "PERCH_SYNTHETIC_AI_KEY"
        setenv(variable, "synthetic-key", 1)
        defer { unsetenv(variable) }
        let imported = try AIEnvironment.key(variable)
        precondition(imported == "synthetic-key")
        do { _ = try AIEnvironment.key("INVALID;NAME"); preconditionFailure() }
        catch { precondition(!error.localizedDescription.contains("synthetic-key")) }
        let original = config.id
        ai.addProvider(.custom)
        var other = ai.configuration
        other.baseURL = config.baseURL; other.model = "fixture"; other.models = ["fixture", "alternate"]
        precondition(ai.save(other) && !ai.ready && ai.providers.count == 2)
        precondition(ai.save(other, key: "synthetic-key"))
        ai.select(original)
        let chosen = UUID()
        ai.selectModel("alternate", provider: other.id, tab: chosen)
        precondition(ai.provider(for: chosen).id == other.id && ai.model(for: chosen) == "alternate" && ai.ready(for: chosen))
        ai.deleteProvider(other.id)
        precondition(ai.provider(for: chosen).id == original && ai.model(for: chosen) == "fixture")
        let restored = AIController(defaults: defaults)
        precondition(restored.providers.map(\.id) == ai.providers.map(\.id))
        var renamed = config
        renamed.providerID = "fixture-provider"
        precondition(ai.save(renamed) && ai.ready)
        var duplicate = AIConfiguration(provider: .custom, baseURL: config.baseURL, model: "fixture")
        duplicate.providerID = renamed.providerID
        precondition(!ai.save(duplicate))
        duplicate.providerID = "INVALID ID"
        precondition(!ai.save(duplicate))
        precondition(ai.save(config))
        print("PASS: HTTP connectivity, legacy configuration, independent Provider keys, model selection and persistence")
        try await searchChecks(baseURL: baseURL)
        try await fileChecks(baseURL: baseURL)
        let parsed = try AIStream.text("{\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}")
        let done = try AIStream.text("[DONE]")
        precondition(parsed == "你好" && done == nil)
        do { _ = try AIStream.text("{\"error\":{\"message\":\"synthetic-key\"}}"); preconditionFailure() }
        catch { precondition(!error.localizedDescription.contains("synthetic-key")) }
        var metadataStream = AIPageToolStream()
        for (name, args) in [("get_", "{\"reference_id\":"), ("page_html", "1,"), ("get_page_html", "\"offset\":0}") ] {
            let event = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["tool_calls": [
                ["index": 0, "id": "call-metadata", "function": ["name": name, "arguments": args]]
            ]]]]])
            try metadataStream.consume(String(data: event, encoding: .utf8)!, protocol: .openAI)
        }
        precondition(metadataStream.orderedCalls.first?.id == "call-metadata" &&
                     metadataStream.orderedCalls.first?.name == "get_page_html" &&
                     metadataStream.orderedCalls.first?.arguments == "{\"reference_id\":1,\"offset\":0}")
        let legacyRound = AIPageToolRound(calls: [AIPageToolCall(id: "call-oldcall-old",
            name: "get_page_htmlget_page_html", arguments: "{\"reference_id\":1}")],
            results: ["{\"error\":\"previous failure\"}"], text: "", apiProtocol: .openAI, output: Data("[]".utf8))
        for target in AIProtocol.allCases {
            var replay: [[String: Any]] = []
            try legacyRound.append(to: &replay, protocol: target)
            let json = String(data: try JSONSerialization.data(withJSONObject: replay), encoding: .utf8)!
            precondition(json.contains("call-old") && !json.contains("call-oldcall-old") &&
                         json.contains("get_page_html") && !json.contains("get_page_htmlget_page_html"))
        }
        print("PASS: repeated tool metadata is idempotent, split names/arguments remain incremental, and legacy duplicated call history replays in all protocols")
        let largeRound = AIPageToolRound(calls: [AIPageToolCall(id: "large-call", name: "web_search", arguments: "{}")],
            results: [String(repeating: "x", count: 300_000)], text: "", apiProtocol: .openAI, output: Data("[]".utf8))
        let smallRound = AIPageToolRound(calls: [AIPageToolCall(id: "small-call", name: "web_search", arguments: "{}")],
            results: [String(repeating: "y", count: 40_000)], text: "", apiProtocol: .openAI, output: Data("[]".utf8))
        let replay = try AIModelRuntime.replayHistory([
            AIMessage(role: "user", text: "original question", sentContent: "original question\n<page_reference>PAGE-KEEP</page_reference>"),
            AIMessage(role: "assistant", text: "original answer", toolRounds: [largeRound], responseText: "original answer"),
            AIMessage(role: "user", text: "second question"),
            AIMessage(role: "assistant", text: "second answer", toolRounds: [smallRound], responseText: "second answer"),
            AIMessage(role: "user", text: "follow up")
        ], protocol: .openAI)
        let replayJSON = String(data: try JSONSerialization.data(withJSONObject: replay), encoding: .utf8)!
        precondition(replayJSON.contains("original question") && replayJSON.contains("original answer") &&
                     replayJSON.contains("PAGE-KEEP") && replayJSON.contains("second question") &&
                     replayJSON.contains("second answer") && replayJSON.contains("small-call") &&
                     !replayJSON.contains("large-call") && !replayJSON.contains(String(repeating: "x", count: 1000)))
        for target in AIProtocol.allCases {
            let searchOutput: [[String: Any]] = target == .anthropic ? [
                ["type": "web_search_tool_result", "tool_use_id": "hosted-call",
                 "content": String(repeating: "z", count: 300_000)],
                ["type": "text", "text": "native final answer"]
            ] : [
                ["type": "web_search_call", "id": "hosted-call", "action": ["evidence": String(repeating: "z", count: 300_000)]],
                ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "native final answer"]]]
            ]
            let nativeRound = AIPageToolRound(calls: [], results: [], text: "native final answer",
                apiProtocol: target == .anthropic ? .anthropic : .responses,
                output: try JSONSerialization.data(withJSONObject: searchOutput))
            let storedAnswer = AIMessage(role: "assistant", text: "native final answer",
                toolRounds: target == .openAI ? [largeRound, smallRound, nativeRound] : [smallRound, nativeRound],
                responseText: "")
            let replay = try AIModelRuntime.replayHistory([
                AIMessage(role: "user", text: "too old"),
                AIMessage(role: "user", text: String(repeating: "界", count: 81_000)),
                AIMessage(role: "assistant", text: "old answer"),
                AIMessage(role: "user", text: "recent question"),
                storedAnswer,
                AIMessage(role: "user", text: "follow up")
            ], protocol: target)
            precondition(replay.compactMap { $0["content"] as? String } ==
                         ["recent question", "native final answer", "follow up"])
        }
        let attachedText = String(repeating: "界", count: 22_000)
        let document = AIAttachment(name: "fixture.txt", data: Data(attachedText.utf8), text: attachedText, mime: nil)
        let otherDocument = AIAttachment(name: "fixture-2.txt", data: document.data, text: document.text, mime: nil)
        let attachmentReplay = try AIModelRuntime.replayHistory([
            AIMessage(role: "user", text: "old attachment", attachments: [document, otherDocument]),
            AIMessage(role: "assistant", text: "old answer"),
            AIMessage(role: "user", text: "recent attachment", attachments: [document, otherDocument]),
            AIMessage(role: "assistant", text: "recent answer")
        ], protocol: .openAI)
        precondition(attachmentReplay.count == 4 &&
                     (attachmentReplay.first?["content"] as? String)?.contains("历史附件未在本次请求中重新发送：fixture.txt") == true &&
                     attachmentReplay[2]["content"] is [[String: Any]] &&
                     attachmentReplay.last?["content"] as? String == "recent answer")
        print("PASS: history keeps complete recent turns, preserves native search answers when tools are omitted, and budgets text attachments")
        let first = UUID(), second = UUID()
        ai.send("hello fixture", tab: first, browser: nil, usePage: false)
        try await wait { ai.sessions[first]?.requestID == nil }
        precondition(ai.sessions[first]?.messages.last?.text == "你好，Perch!" && ai.sessions[first]?.error == nil)
        precondition(ai.sessions[first]?.summaryTitle?.hasPrefix("合成标题") == true && ai.sessions[first]?.title.count == 20)
        let firstTitle = ai.sessions[first]?.summaryTitle
        ai.send("title should stay unchanged", tab: first, browser: nil, usePage: false)
        try await wait { ai.sessions[first]?.requestID == nil }
        precondition(ai.sessions[first]?.summaryTitle == firstTitle && ai.sessions[first]?.titleAttempted == true)
        for index in 0..<9 {
            ai.send("history retention fixture \(index)", tab: first, browser: nil, usePage: false)
            try await wait { ai.sessions[first]?.requestID == nil }
            precondition(ai.sessions[first]?.error == nil)
        }
        let titleFailure = UUID()
        ai.send("title failure fixture", tab: titleFailure, browser: nil, usePage: false)
        try await wait { ai.sessions[titleFailure]?.requestID == nil }
        precondition(ai.sessions[titleFailure]?.title == String("title failure fixture".prefix(20)) && ai.sessions[titleFailure]?.error == nil)
        let fallbackTitle = ai.sessions[titleFailure]?.title
        ai.send("follow up after title failure", tab: titleFailure, browser: nil, usePage: false)
        try await wait { ai.sessions[titleFailure]?.requestID == nil }
        precondition(ai.sessions[titleFailure]?.title == fallbackTitle)
        let canceledTitle = UUID()
        ai.send("title cancellation fixture", tab: canceledTitle, browser: nil, usePage: false)
        try await Task.sleep(nanoseconds: 50_000_000)
        ai.stop(canceledTitle)
        ai.send("replacement title fixture", tab: canceledTitle, browser: nil, usePage: false)
        try await wait { ai.sessions[canceledTitle]?.requestID == nil }
        precondition(ai.sessions[canceledTitle]?.messages.count == 4 && ai.sessions[canceledTitle]?.error == nil)
        print("PASS: first-send title runs once, stays unchanged on follow-up, caps at 20 characters and falls back on failure")
        ai.send("other tab", tab: second, browser: nil, usePage: false)
        try await wait { ai.sessions[second]?.requestID == nil }
        precondition(ai.sessions[first]?.messages.first?.text == "hello fixture")
        precondition(ai.sessions[second]?.messages.first?.text == "other tab")
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("perch-fixture-\(UUID()).txt")
        try "Synthetic attachment: the verification code is FILE-4729.".write(to: fileURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let file = try AIAttachment.read(fileURL)
        var attached = UUID()
        ai.send("Read attachment fixture", tab: attached, browser: nil, usePage: false, attachments: [file])
        try await wait { ai.sessions[attached]?.requestID == nil }
        precondition(ai.sessions[attached]?.error == nil && ai.sessions[attached]?.messages.first?.attachments.count == 1)
        ai.send("Remember attachment fixture", tab: attached, browser: nil, usePage: false)
        try await wait { ai.sessions[attached]?.requestID == nil }
        precondition(ai.sessions[attached]?.error == nil)
        try await keyDisplay(ai: ai, config: config)
        var anthropic = config
        anthropic.apiProtocol = .anthropic
        precondition(anthropic.endpoint?.path == "/v1/messages" && anthropic.modelsURL?.path == "/v1/models")
        anthropic.baseURL = config.baseURL + "/chat/completions"
        precondition(anthropic.endpoint?.path == "/v1/messages")
        anthropic.baseURL = config.baseURL
        precondition(ai.save(anthropic))
        let anthropicCatalog = try await ai.models(for: anthropic, key: "")
        precondition(anthropicCatalog == ["fixture", "alternate"])
        let anthropicTab = UUID()
        ai.send("Read attachment fixture", tab: anthropicTab, browser: nil, usePage: false, attachments: [file])
        try await wait { ai.sessions[anthropicTab]?.requestID == nil }
        precondition(ai.sessions[anthropicTab]?.error == nil && ai.sessions[anthropicTab]?.messages.last?.text == "你好，Perch!")
        precondition(ai.sessions[anthropicTab]?.summaryTitle?.hasPrefix("合成标题") == true)
        precondition(ai.save(config))
        print("PASS: text attachment round-trip and Anthropic authentication/request/stream")
        var responses = config
        responses.apiProtocol = .responses
        responses.baseURL = config.baseURL + "/chat/completions"
        precondition(responses.endpoint?.path == "/v1/responses" && responses.modelsURL?.path == "/v1/models")
        precondition(ai.save(responses))
        let responsesTab = UUID()
        ai.send("Read attachment fixture", tab: responsesTab, browser: nil, usePage: false, attachments: [file])
        try await wait { ai.sessions[responsesTab]?.requestID == nil }
        precondition(ai.sessions[responsesTab]?.error == nil && ai.sessions[responsesTab]?.messages.last?.text == "你好，Perch!")
        precondition(ai.sessions[responsesTab]?.summaryTitle?.hasPrefix("合成标题") == true)
        ai.send("Remember attachment fixture", tab: responsesTab, browser: nil, usePage: false)
        try await wait { ai.sessions[responsesTab]?.requestID == nil }
        precondition(ai.sessions[responsesTab]?.error == nil)
        do { _ = try AIStream.text("{\"type\":\"response.incomplete\"}", protocol: .responses); preconditionFailure() }
        catch { precondition(error.localizedDescription.contains("未完成")) }
        precondition(ai.save(config))
        print("PASS: Responses endpoint, instructions/input, file context, follow-up and completion/error events")

        let browser = Browser(url: URL(string: "about:blank")!, dataStore: .nonPersistent(), previewDefaults: defaults)
        let pageWindow = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 500, height: 400),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        pageWindow.contentView = browser.webView
        pageWindow.orderFront(nil)
        defer { pageWindow.orderOut(nil) }
        browser.webView.loadHTMLString("""
        <html><head><title>AI synthetic page</title></head><body>
        <h1>Readable fixture</h1><div contenteditable="false"><p id="selected">Selected excerpt only</p><p>Other paragraph</p></div>
        <input type="password" value="PASSWORD_SECRET"><input value="FORM_SECRET">
        <textarea>TEXTAREA_SECRET</textarea><div contenteditable>EDIT_SECRET</div>
        <div hidden>HIDDEN_SECRET</div><div style="display:none">DISPLAY_SECRET</div>
        <a href="/relative?page=2&amp;sort=new" onclick="alert('EVENT_SECRET')" data-secret="DATA_SECRET">Relative link</a>
        <a href="https://user:AUTH_SECRET@target.invalid/item">Credential link</a>
        <a href="javascript:alert('URL_SECRET')">Unsafe link</a>
        <a hidden href="https://hidden.invalid/HIDDEN_URL_SECRET">Hidden link</a>
        <img src="/assets/chart.png" srcset="/assets/small.png 1x, /assets/large.png 2x" alt="Chart">
        <script>const secret = 'SCRIPT_SECRET';</script></body></html>
        """, baseURL: URL(string: "https://fixture.invalid/article?token=QUERY_SECRET#FRAGMENT_SECRET"))
        try await wait { browser.webView.title == "AI synthetic page" && !browser.webView.isLoading }
        _ = try await browser.webView.evaluateJavaScript("""
        const dynamic = document.createElement('a');
        dynamic.href = '/dynamic?from=rendered'; dynamic.textContent = 'Rendered link';
        document.body.appendChild(dynamic); true;
        """)
        let (body, source) = try await AIBrowserContext.context(browser)
        guard body.contains("Readable fixture") && source == "当前网页" else { throw PerchError("Rendered text fixture failed: \(source)") }
        for secret in ["PASSWORD_SECRET", "FORM_SECRET", "TEXTAREA_SECRET", "EDIT_SECRET",
                       "HIDDEN_SECRET", "DISPLAY_SECRET", "SCRIPT_SECRET", "QUERY_SECRET", "FRAGMENT_SECRET",
                       "EVENT_SECRET", "DATA_SECRET", "AUTH_SECRET", "URL_SECRET", "HIDDEN_URL_SECRET"] {
            guard !body.contains(secret) else { throw PerchError("Default page text leaked synthetic field: \(secret)") }
        }
        precondition(!body.contains("<h1>") && !body.contains("https://fixture.invalid/dynamic?from=rendered"),
                     "Default references must remain text-only")
        let rendered = try await AIBrowserContext.htmlContext(browser, expectedURL: browser.webView.url!)
        let renderedJSON = try JSONSerialization.jsonObject(with: Data(rendered.utf8)) as! [String: Any]
        guard (renderedJSON["html"] as? String)?.contains("<h1>Readable fixture</h1>") == true else { throw PerchError("Rendered HTML fixture missing heading") }
        for secret in ["PASSWORD_SECRET", "FORM_SECRET", "TEXTAREA_SECRET", "EDIT_SECRET", "HIDDEN_SECRET",
                       "DISPLAY_SECRET", "SCRIPT_SECRET", "EVENT_SECRET", "DATA_SECRET", "AUTH_SECRET", "URL_SECRET", "HIDDEN_URL_SECRET"] {
            guard !rendered.contains(secret) else { throw PerchError("HTML leaked synthetic field: \(secret)") }
        }
        for url in ["https://fixture.invalid/relative?page=2&sort=new", "https://target.invalid/item",
                    "https://fixture.invalid/assets/chart.png", "https://fixture.invalid/assets/small.png",
                    "https://fixture.invalid/assets/large.png", "https://fixture.invalid/dynamic?from=rendered"] {
            guard (renderedJSON["urls"] as! [String]).contains(url) else { throw PerchError("HTML fixture missing URL: \(url)") }
        }
        _ = try await browser.webView.callAsyncJavaScript("""
        const range = document.createRange(); range.selectNodeContents(document.getElementById('selected'));
        const s = getSelection(); s.removeAllRanges(); s.addRange(range); return true;
        """, arguments: [:], in: nil, contentWorld: .defaultClient)
        let (selection, selectedSource) = try await AIBrowserContext.context(browser)
        precondition(selection.contains("Selected excerpt only") && !selection.contains("Other paragraph") && selectedSource == "选中文字")
        let pageTab = UUID()
        ai.send("summarize fixture", tab: pageTab, browser: browser, usePage: true, origin: .web)
        try await wait { ai.sessions[pageTab]?.requestID == nil }
        precondition(ai.sessions[pageTab]?.error == nil && ai.sessions[pageTab]?.messages.first?.source == "选中文字")
        precondition(ai.sessions[pageTab]?.messages.first?.sentContent?.contains("<page_tool_result>") == false)
        for apiProtocol in AIProtocol.allCases {
            var toolConfig = config
            toolConfig.apiProtocol = apiProtocol
            precondition(ai.save(toolConfig))
            let continued = UUID()
            ai.send("summarize fixture", tab: continued, browser: browser, usePage: true)
            try await wait { ai.sessions[continued]?.requestID == nil }
            ai.send("HTML tool fixture", tab: continued, browser: nil, usePage: false, availablePages: [browser])
            try await wait { ai.sessions[continued]?.requestID == nil }
            guard ai.sessions[continued]?.error == nil && ai.sessions[continued]?.messages.last?.text == "HTML tool verified" else {
                throw PerchError("Previously referenced HTML tool unavailable on follow-up: \(apiProtocol.rawValue)")
            }
            ai.send("HTML followup fixture", tab: continued, browser: nil, usePage: false, availablePages: [browser])
            try await wait { ai.sessions[continued]?.requestID == nil }
            precondition(ai.sessions[continued]?.error == nil)
            ai.saveConversations()
            for targetProtocol in AIProtocol.allCases {
                let restoredTools = AIController(defaults: defaults, conversationDirectory: directory)
                var targetConfig = toolConfig
                targetConfig.apiProtocol = targetProtocol
                precondition(restoredTools.save(targetConfig, key: "synthetic-key"))
                let before = restoredTools.sessions[continued]!.messages.count
                precondition(restoredTools.send("HTML followup fixture", tab: continued, browser: nil, usePage: false, availablePages: [browser]))
                try await wait { restoredTools.sessions[continued]?.requestID == nil }
                precondition(restoredTools.sessions[continued]?.error == nil &&
                             restoredTools.sessions[continued]?.messages.count == before + 2 &&
                             restoredTools.sessions[continued]?.pageReferences?.count == 1)
            }
            for question in ["HTML tool fixture", "HTML bad tool fixture"] {
                let toolTab = UUID()
                ai.send(question, tab: toolTab, browser: browser, usePage: true)
                try await wait { ai.sessions[toolTab]?.requestID == nil }
                guard ai.sessions[toolTab]?.error == nil && ai.sessions[toolTab]?.messages.last?.text == "HTML tool verified" else {
                    throw PerchError("HTML tool \(apiProtocol.rawValue) / \(question): \(ai.sessions[toolTab]?.error ?? ai.sessions[toolTab]?.messages.last?.text ?? "missing")")
                }
                let result = ai.sessions[toolTab]?.messages.last?.toolRounds?.first?.results.first ?? ""
                guard !result.isEmpty,
                      question.contains("bad") ? !result.contains("<h1>") : result.contains("<h1>Readable fixture</h1>") else {
                    throw PerchError("Tool history did not preserve its HTML result: \(apiProtocol.rawValue)")
                }
                if !question.contains("bad") {
                    ai.send("HTML followup fixture", tab: toolTab, browser: nil, usePage: false)
                    try await wait { ai.sessions[toolTab]?.requestID == nil }
                    guard ai.sessions[toolTab]?.error == nil && ai.sessions[toolTab]?.messages.last?.text == "你好，Perch!" else {
                        throw PerchError("HTML follow-up failed: \(apiProtocol.rawValue) / \(ai.sessions[toolTab]?.error ?? "missing text")")
                    }
                }
            }
        }
        precondition(ai.save(config))
        print("PASS: optional HTML tools stream and return results in all three protocols; invalid reference returns an error without HTML")
        let secondPage = Browser(url: URL(string: "about:blank")!, dataStore: .nonPersistent())
        secondPage.webView.loadHTMLString("<html><title>Second page</title><body>SECOND-PAGE-7391</body></html>",
                                         baseURL: URL(string: "https://second.invalid"))
        try await wait { secondPage.webView.title == "Second page" && !secondPage.webView.isLoading }
        let multi = UUID()
        ai.send("multiple pages fixture", tab: multi, browser: nil, usePage: false, pages: [browser, secondPage])
        try await wait { ai.sessions[multi]?.requestID == nil }
        precondition(ai.sessions[multi]?.error == nil && ai.sessions[multi]?.messages.first?.references.count == 2)
        precondition(ai.sessions[multi]?.messages.first?.sentContent?.contains("SECOND-PAGE-7391") == true)
        ai.saveConversations()
        let reloaded = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(reloaded.sessions[multi]?.messages.first?.references.count == 2)
        precondition(reloaded.sessions[attached]?.messages.first?.attachments.first?.data == file.data)
        precondition(reloaded.sessions[multi]?.requestID == nil)
        precondition(reloaded.sessions[multi]?.summaryTitle == ai.sessions[multi]?.summaryTitle)
        precondition(reloaded.sessions[multi]?.messages.first?.sentContent?.contains("https://fixture.invalid/dynamic?from=rendered") == false)
        precondition(reloaded.sessions[pageTab]?.origin == .web && reloaded.sessions[attached]?.origin == .chat)
        let noReferenceTab = UUID()
        let sidebarPage = URL(string: "https://example.com/sidebar?private=value#section")!
        precondition(ai.send("sidebar without page reference", tab: noReferenceTab, browser: nil, usePage: false,
                             origin: .web, sidebarURL: sidebarPage))
        try await wait { ai.sessions[noReferenceTab]?.requestID == nil }
        let noReferenceID = ai.sessions[noReferenceTab]!.id
        ai.clear(noReferenceTab)
        let sourceReload = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(sourceReload.conversations(for: sidebarPage).map(\.id) == [noReferenceID])
        precondition(sourceReload.conversations[noReferenceID]?.webPageURLs == [URL(string: "https://example.com/sidebar")!])
        print("PASS: sidebar history association persists after removing the page reference and closing its tab")
        ai.send("continue web conversation in full Chat", tab: pageTab, browser: nil, usePage: false)
        try await wait { ai.sessions[pageTab]?.requestID == nil }
        precondition(ai.sessions[pageTab]?.origin == .web)
        var legacyConversation = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ai.sessions[pageTab]!)) as! [String: Any]
        legacyConversation.removeValue(forKey: "origin")
        legacyConversation.removeValue(forKey: "summaryTitle")
        let legacySession = try JSONDecoder().decode(AISession.self, from: JSONSerialization.data(withJSONObject: legacyConversation))
        precondition(legacySession.origin == nil && legacySession.summaryTitle == nil && legacySession.messages.count == ai.sessions[pageTab]?.messages.count)
        let legacyArchiveURL = directory.appendingPathComponent("conversations.json")
        try JSONEncoder().encode(AIConversationArchive(conversations: [legacySession.id: legacySession], tabs: [pageTab: legacySession.id])).write(to: legacyArchiveURL)
        let legacyController = AIController(defaults: defaults, conversationDirectory: directory)
        legacyController.classifyWebConversations(owners: [pageTab])
        precondition(legacyController.conversations[legacySession.id]?.origin == .web)
        ai.saveConversations()
        print("PASS: persisted Chat/web folders, legacy conversation migration and preserved web origin in full Chat")
        let archived = ai.sessions[multi]!.id
        ai.clear(multi)
        precondition(ai.sessions[multi] == nil && ai.conversations[archived] != nil)
        ai.resumeConversation(archived, tab: multi)
        precondition(ai.sessions[multi]?.messages.last?.text == "你好，Perch!")
        let attachmentConversation = ai.sessions[attached]!.id
        let roundFork = ai.forkConversation(attachmentConversation, through: ai.sessions[attached]!.messages[0].id)!
        precondition(ai.conversations[roundFork]?.messages.count == 2 && ai.sessions[attached]?.messages.count == 4)
        precondition(ai.conversations[roundFork]?.messages.last?.text == ai.sessions[attached]?.messages[1].text)
        ai.archiveConversations([roundFork])
        let archiveReload = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(archiveReload.archivedConversations.contains { $0.id == roundFork })
        ai.deleteConversations([roundFork])
        ai.drafts[attached] = "Prior unsent draft"
        ai.draftReferences[attached] = [second]
        let beforeEdit = try Data(contentsOf: directory.appendingPathComponent("conversations.json"))
        let secondQuestion = ai.sessions[attached]!.messages[2]
        precondition(ai.editMessage(secondQuestion.id, tab: attached)?.text == secondQuestion.text)
        precondition(ai.sessions[attached]?.messages.count == 4 && ai.drafts[attached] == secondQuestion.text)
        let firstQuestion = ai.sessions[attached]!.messages[0]
        precondition(ai.editMessage(firstQuestion.id, tab: attached)?.attachments.first?.data == file.data)
        precondition(ai.sessions[attached]?.messages.count == 4 && ai.draftFiles[attached]?.first?.data == file.data)
        let editedReload = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(editedReload.conversations[attachmentConversation]?.messages.count == 4)
        precondition(editedReload.sessions[attached]?.id == attachmentConversation)
        let unchangedEditData = try Data(contentsOf: directory.appendingPathComponent("conversations.json"))
        precondition(unchangedEditData == beforeEdit)
        precondition(!ai.send("", tab: attached, browser: nil, usePage: false))
        precondition(ai.pendingEdits[attached] != nil && ai.sessions[attached]?.messages.count == 4)
        ai.cancelEditing(attached)
        precondition(ai.drafts[attached] == "Prior unsent draft" && ai.draftReferences[attached] == [second])
        precondition(ai.sessions[attached]?.messages.count == 4 && ai.pendingEdits[attached] == nil)
        let originalIDs = ai.sessions[attached]!.messages.map(\.id)
        let originalTitle = ai.sessions[attached]!.summaryTitle
        let beforeFork = try Data(contentsOf: directory.appendingPathComponent("conversations.json"))
        _ = ai.editMessage(firstQuestion.id, tab: attached, fork: true)
        precondition(ai.pendingEdits[attached]?.fork == true && ai.draftFiles[attached]?.first?.data == file.data)
        precondition(!ai.send("", tab: attached, browser: nil, usePage: false))
        let pendingForkData = try Data(contentsOf: directory.appendingPathComponent("conversations.json"))
        precondition(pendingForkData == beforeFork && ai.sessions[attached]!.messages.map(\.id) == originalIDs)
        ai.cancelEditing(attached)
        precondition(ai.drafts[attached] == "Prior unsent draft" && ai.draftReferences[attached] == [second])
        _ = ai.editMessage(secondQuestion.id, tab: attached, fork: true)
        precondition(ai.send("Pending fork fixture", tab: attached, browser: nil, usePage: false))
        let pendingForkID = ai.sessions[attached]!.id
        precondition(pendingForkID != attachmentConversation && ai.sessions[attached]!.messages.count == 4)
        precondition(ai.sessions[attached]!.messages[0].id != originalIDs[0])
        precondition(ai.conversations[attachmentConversation]!.messages.map(\.id) == originalIDs)
        try await wait { ai.sessions[attached]?.requestID == nil }
        precondition(ai.sessions[attached]?.error == nil && ai.conversations[attachmentConversation]?.summaryTitle == originalTitle)
        let forkReload = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(forkReload.conversations[attachmentConversation]!.messages.map(\.id) == originalIDs)
        precondition(forkReload.conversations[pendingForkID]?.messages[2].text == "Pending fork fixture")
        attached = ai.resumeConversation(attachmentConversation, tab: attached)
        ai.archiveConversations([pendingForkID]); ai.deleteConversations([pendingForkID])
        ai.drafts[attached] = "Prior unsent draft"; ai.draftReferences[attached] = [second]
        print("PASS: pending Fork leaves original unchanged until accepted send, cancel restores draft, independent branch persists original history")
        _ = ai.editMessage(firstQuestion.id, tab: attached)
        ai.referenceClosed(second, reference: AIPageReference(title: "Closed prior draft page", url: URL(string: "https://closed.invalid/")))
        ai.cancelEditing(attached)
        precondition(ai.draftReferences[attached]?.isEmpty == true && ai.draftClosedReferences[attached]?.last?.title == "Closed prior draft page")
        _ = ai.editMessage(firstQuestion.id, tab: attached)
        precondition(ai.send("Replacement attachment fixture", tab: attached, browser: nil, usePage: false, attachments: [file]))
        precondition(ai.sessions[attached]?.messages.count == 2 && ai.pendingEdits[attached] == nil)
        try await wait { ai.sessions[attached]?.requestID == nil }
        precondition(ai.sessions[attached]?.messages.first?.text == "Replacement attachment fixture")
        let forked = ai.forkConversation(attachmentConversation)!
        let forkSession = ai.conversations[forked]!
        precondition(forkSession.id != attachmentConversation && forkSession.messages.map(\.id) != ai.sessions[attached]!.messages.map(\.id))
        precondition(forkSession.messages.first?.attachments.first?.data == file.data && forkSession.title.hasSuffix("副本"))
        ai.resumeConversation(forked, tab: UUID())
        ai.deleteConversations([forked])
        precondition(ai.conversations[forked] != nil, "Active conversations must be archived before permanent deletion")
        ai.archiveConversations([forked, attachmentConversation])
        precondition(ai.archivedConversations.contains { $0.id == attachmentConversation })
        precondition(!ai.send("Archived cannot send", tab: attached, browser: nil, usePage: false))
        ai.restoreConversations([attachmentConversation])
        precondition(ai.activeConversations.contains { $0.id == attachmentConversation })
        ai.archiveConversations([attachmentConversation])
        ai.deleteConversations([forked, attachmentConversation])
        let deletedReload = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(deletedReload.conversations[forked] == nil && deletedReload.conversations[attachmentConversation] == nil)
        precondition(deletedReload.sessions.values.allSatisfy { $0.id != forked && $0.id != attachmentConversation })
        precondition(ai.editMessage(UUID(), tab: attached) == nil)
        let exportFixture = AISession(messages: [
            AIMessage(role: "user", text: "Export fixture", attachments: [
                AIAttachment(name: "code.txt", data: Data(), text: "```\ncode\n```", mime: nil),
                AIAttachment(name: "image.jpg", data: Data([1, 2, 3]), text: nil, mime: "image/jpeg")
            ], references: [AIPageReference(title: "Fixture [page]", url: URL(string: "https://fixture.invalid/"))]),
            AIMessage(role: "assistant", text: "```mermaid\nflowchart LR\nA --> B\n```", providerName: "Fixture · model")
        ])
        let exportURL = directory.appendingPathComponent("chat-export.md")
        try exportFixture.markdown.write(to: exportURL, atomically: true, encoding: .utf8)
        let exported = try String(contentsOf: exportURL)
        precondition(exported.contains("## 你") && exported.contains("## Fixture · model") &&
                     exported.contains("```mermaid\nflowchart LR") && exported.contains("````text") &&
                     exported.contains("data:image/jpeg;base64,AQID") && exported.contains("Fixture \\[page\\]"))
        print("PASS: edit preserves history until accepted send, cancel restores draft, fork isolates IDs, bulk delete persists and Markdown exports")
        let archiveURL = directory.appendingPathComponent("conversations.json")
        let originalData = try Data(contentsOf: archiveURL)
        precondition(!String(data: originalData, encoding: .utf8)!.contains("synthetic-key"))
        try Data("broken fixture".utf8).write(to: archiveURL)
        let brokenArchive = AIController(defaults: defaults, conversationDirectory: directory)
        brokenArchive.saveConversations()
        let preserved = try Data(contentsOf: archiveURL)
        precondition(preserved == Data("broken fixture".utf8) && brokenArchive.storageError != nil)
        try originalData.write(to: archiveURL)
        let navigation = Store(defaults: defaults)
        navigation.newTab(address: "about:blank")
        let owner = navigation.chatOwner
        navigation.ai.drafts[owner] = "Shared draft"
        navigation.openChat()
        precondition(navigation.isChatPage && navigation.chatOwner == owner && navigation.ai.drafts[navigation.chatOwner] == "Shared draft")
        let chatTab = navigation.tabs.last!
        let savedTab = try JSONDecoder().decode(Tab.self, from: JSONEncoder().encode(chatTab))
        precondition(savedTab.isChat && savedTab.address == "perch://chat" && savedTab.chatOwner == nil)
        navigation.close(owner)
        precondition(navigation.isChatPage && navigation.chatOwner == owner)
        let recoveredNavigation = Store(defaults: defaults)
        precondition(recoveredNavigation.isChatPage && recoveredNavigation.chatOwner == owner)
        navigation.newTab()
        let count = navigation.tabs.count
        navigation.openChat()
        precondition(navigation.isChatPage && navigation.tabs.count == count)
        print("PASS: multiple explicit page references, disk conversation/attachment restore, archive recovery protection and shared full-page chat")
        _ = try await browser.webView.callAsyncJavaScript("""
        getSelection().removeAllRanges(); document.body.innerHTML = '<p>' + 'x'.repeat(14000) + '</p>'; return true;
        """, arguments: [:], in: nil, contentWorld: .defaultClient)
        let (largeBody, largeSource) = try await AIBrowserContext.context(browser)
        precondition(largeSource.contains("已截断") && largeBody.count < 12200)
        _ = try await browser.webView.evaluateJavaScript("""
        document.body.innerHTML = '<p>' + 'x'.repeat(70000) + '</p><a href="/after-html-limit">Tail link</a>';
        """)
        var snapshots: [Int: [String: Any]] = [:]
        let toolReferences = [(browser, browser.webView.url!)]
        let firstChunk = try await AIBrowserContext.pageToolResult(AIPageToolCall(id: "1", name: "get_page_html", arguments: "{\"reference_id\":1}"), references: toolReferences, snapshots: &snapshots)
        let firstJSON = try JSONSerialization.jsonObject(with: Data(firstChunk.utf8)) as! [String: Any]
        guard (firstJSON["html"] as? String)?.utf16.count == 64000 && firstJSON["next_offset"] as? Int == 64000 else {
            throw PerchError("First HTML chunk invalid: \(firstJSON["error"] ?? firstJSON["next_offset"] ?? "missing")")
        }
        _ = try await browser.webView.evaluateJavaScript("document.body.innerHTML = '<p>Modified after snapshot</p>'")
        let secondChunk = try await AIBrowserContext.pageToolResult(AIPageToolCall(id: "2", name: "get_page_html", arguments: "{\"reference_id\":1,\"offset\":64000}"), references: toolReferences, snapshots: &snapshots)
        let secondJSON = try JSONSerialization.jsonObject(with: Data(secondChunk.utf8)) as! [String: Any]
        guard (secondJSON["html"] as? String)?.contains("Tail link") == true && secondJSON["next_offset"] is NSNull,
              !secondChunk.contains("Modified after snapshot") else { throw PerchError("Second HTML chunk did not reuse its snapshot") }
        let stableIDResult = try await AIBrowserContext.pageToolResult(
            AIPageToolCall(id: "stable", name: "get_page_html", arguments: "{\"reference_id\":\"7\",\"offset\":\"0\"}"),
            references: toolReferences, referenceIDs: [7], snapshots: &snapshots)
        guard stableIDResult.contains("\"reference_id\":7") && !stableIDResult.contains("\"error\"") else {
            throw PerchError("Non-contiguous stable reference ID failed")
        }
        for args in ["{}", "{\"reference_id\":true}", "{\"reference_id\":1,\"offset\":-1}", "{\"reference_id\":1,\"offset\":9999999}", "{\"reference_id\":1,\"url\":\"https://other.invalid\"}"] {
            let result = try await AIBrowserContext.pageToolResult(AIPageToolCall(id: "3", name: "get_page_html", arguments: args), references: toolReferences, snapshots: &snapshots)
            guard result.contains("\"error\"") && !result.contains("\"html\"") else { throw PerchError("Invalid tool argument accepted: \(args)") }
        }
        let emptyResult = try await AIBrowserContext.pageToolResult(AIPageToolCall(id: "4", name: "get_page_html", arguments: "{\"reference_id\":1}"), references: [], snapshots: &snapshots)
        guard emptyResult.contains("\"error\"") else { throw PerchError("Tool accepted a page without a reference") }
        let changedResult = try await AIBrowserContext.pageToolResult(AIPageToolCall(id: "5", name: "get_page_html", arguments: "{\"reference_id\":1}"), references: [(browser, URL(string: "https://changed.invalid")!)], snapshots: &snapshots)
        guard changedResult.contains("\"error\"") && !changedResult.contains("\"html\"") else { throw PerchError("Tool accepted a changed reference URL") }
        _ = try await browser.webView.evaluateJavaScript("""
        document.body.innerHTML = '<p>' + 'x'.repeat(2100000) + '</p><a href="/after-html-limit">Tail link</a>';
        """)
        let largeHTML = try await AIBrowserContext.htmlContext(browser, expectedURL: browser.webView.url!)
        let largeJSON = try JSONSerialization.jsonObject(with: Data(largeHTML.utf8)) as! [String: Any]
        guard largeJSON["htmlTruncated"] as? Bool == true else { throw PerchError("Oversized HTML missing truncation flag") }
        guard (largeJSON["urls"] as? [String])?.contains("https://fixture.invalid/after-html-limit") == true else {
            throw PerchError("URL collection stopped at HTML truncation")
        }
        _ = try await browser.webView.evaluateJavaScript("""
        document.body.innerHTML = '<img src="/image-only.png" alt="">';
        """)
        let imageOnly = try await AIBrowserContext.htmlContext(browser, expectedURL: browser.webView.url!)
        guard imageOnly.contains("https://fixture.invalid/image-only.png") else { throw PerchError("Image-only page missing its resource URL") }
        print("PASS: live rendered HTML, dynamic/relative/resource URLs, selected text priority, secret exclusions and URLs beyond HTML truncation")
        print("PASS: AI page/selection extraction, secret exclusions, context truncation, streamed Unicode and tab isolation")

        config.baseURL = baseURL + "/slow"
        precondition(ai.save(config) && ai.ready)
        precondition(ai.save(config, key: "synthetic-key"))
        let slowTab = UUID()
        ai.send("stop fixture", tab: slowTab, browser: nil, usePage: false)
        try await wait { ai.sessions[slowTab]?.messages.last?.text.isEmpty == false }
        ai.stop(slowTab)
        let stoppedText = ai.sessions[slowTab]?.messages.last?.text
        ai.send("restart fixture", tab: slowTab, browser: nil, usePage: false)
        try await wait { ai.sessions[slowTab]?.requestID == nil }
        precondition(ai.sessions[slowTab]?.messages[1].text == stoppedText)
        precondition(ai.sessions[slowTab]?.messages.last?.text == "开始结束")
        let queuedTab = UUID()
        precondition(ai.send("queue start fixture", tab: queuedTab, browser: nil, usePage: false))
        try await wait { ai.sessions[queuedTab]?.messages.last?.text.isEmpty == false }
        precondition(ai.send("queued fixture one", tab: queuedTab, browser: nil, usePage: false))
        precondition(ai.send("queued fixture two", tab: queuedTab, browser: nil, usePage: false))
        precondition(ai.queuedMessages[queuedTab]?.count == 2 && ai.sessions[queuedTab]?.messages.count == 2)
        try await wait { ai.sessions[queuedTab]?.requestID == nil && (ai.queuedMessages[queuedTab] ?? []).isEmpty }
        precondition(ai.sessions[queuedTab]?.error == nil)
        precondition(ai.sessions[queuedTab]?.messages.filter { $0.role == "user" }.map(\.text) ==
                     ["queue start fixture", "queued fixture one", "queued fixture two"])
        precondition(ai.sessions[queuedTab]?.messages.filter { $0.role == "assistant" }.allSatisfy { $0.text == "开始结束" } == true)
        let pausedTab = UUID()
        ai.send("pause queue fixture", tab: pausedTab, browser: nil, usePage: false)
        try await wait { ai.sessions[pausedTab]?.messages.last?.text.isEmpty == false }
        ai.send("resume queue fixture", tab: pausedTab, browser: nil, usePage: false, attachments: [file])
        ai.send("removed queue fixture", tab: pausedTab, browser: nil, usePage: false)
        let removed = ai.queuedMessages[pausedTab]!.last!.id
        ai.removeQueuedMessage(removed, tab: pausedTab)
        ai.stop(pausedTab)
        precondition(ai.pausedQueues.contains(pausedTab) && ai.queuedMessages[pausedTab]?.count == 1)
        precondition(ai.queuedMessages[pausedTab]?.first?.attachments.first?.id == file.id)
        let queuedID = ai.queuedMessages[pausedTab]!.first!.id
        precondition(ai.updateQueuedMessage(queuedID, question: "  edited queue fixture  ", tab: pausedTab))
        precondition(ai.queuedMessages[pausedTab]?.first?.question == "edited queue fixture")
        precondition(!ai.updateQueuedMessage(queuedID, question: "   ", tab: pausedTab))
        precondition(!ai.updateQueuedMessage(UUID(), question: "missing", tab: pausedTab))
        let beforeEditedSend = ai.sessions[pausedTab]!.messages.count
        ai.beginEditingQueuedMessage(queuedID, tab: pausedTab)
        ai.resumeQueue(pausedTab)
        try await Task.sleep(nanoseconds: 150_000_000)
        precondition(ai.sessions[pausedTab]?.requestID == nil && ai.queuedMessages[pausedTab]?.count == 1)
        precondition(ai.sessions[pausedTab]?.messages.count == beforeEditedSend)
        precondition(ai.updateQueuedMessage(queuedID, question: "edited queue fixture", tab: pausedTab))
        try await wait { ai.sessions[pausedTab]?.requestID == nil && (ai.queuedMessages[pausedTab] ?? []).isEmpty }
        precondition(ai.sessions[pausedTab]?.messages.count == 4 && ai.sessions[pausedTab]?.error == nil)
        precondition(ai.sessions[pausedTab]?.messages.filter { $0.role == "user" }.last?.text == "edited queue fixture")
        let deleteEditTab = UUID()
        ai.send("queue start fixture", tab: deleteEditTab, browser: nil, usePage: false)
        try await wait { ai.sessions[deleteEditTab]?.messages.last?.text.isEmpty == false }
        precondition(ai.send("queued before delete", tab: deleteEditTab, browser: nil, usePage: false))
        let deleteID = ai.queuedMessages[deleteEditTab]!.first!.id
        let deleteCount = ai.sessions[deleteEditTab]!.messages.count
        ai.stop(deleteEditTab)
        ai.beginEditingQueuedMessage(deleteID, tab: deleteEditTab)
        ai.resumeQueue(deleteEditTab)
        try await Task.sleep(nanoseconds: 150_000_000)
        precondition(ai.queuedMessages[deleteEditTab]?.count == 1 && ai.sessions[deleteEditTab]?.requestID == nil)
        precondition(ai.sessions[deleteEditTab]?.messages.count == deleteCount)
        ai.removeQueuedMessage(deleteID, tab: deleteEditTab)
        try await Task.sleep(nanoseconds: 150_000_000)
        precondition(ai.queuedMessages[deleteEditTab] == nil && ai.sessions[deleteEditTab]?.error == nil)
        precondition(ai.sessions[deleteEditTab]?.messages.filter { $0.role == "user" }.map(\.text) == ["queue start fixture"])
        let clearedTab = UUID()
        ai.send("clear queue fixture", tab: clearedTab, browser: nil, usePage: false)
        ai.send("never sent fixture", tab: clearedTab, browser: nil, usePage: false)
        ai.clear(clearedTab)
        precondition(ai.queuedMessages[clearedTab] == nil && ai.sessions[clearedTab] == nil)
        print("PASS: queued sends preserve FIFO and completed context; stop pauses, resume retains attachments, removal and explicit session clear discard pending work")
        let reloadURL = URL(string: baseURL + "/nav/a")!
        browser.webView.load(URLRequest(url: reloadURL))
        try await wait { browser.webView.url == reloadURL && browser.webView.title == "a" &&
            !browser.webView.isLoading && browser.pageFrames.mainToken != nil }
        let queueDirectory = directory.appendingPathComponent("restart-queue", isDirectory: true)
        let beforeRestart = AIController(defaults: defaults, conversationDirectory: queueDirectory)
        precondition(beforeRestart.save(config, key: "synthetic-key"))
        let restartTab = UUID()
        precondition(beforeRestart.send("queue restart source", tab: restartTab, browser: nil, usePage: false))
        precondition(beforeRestart.send("queue restart attachment", tab: restartTab, browser: nil, usePage: false, attachments: [file]))
        precondition(beforeRestart.send("queue restart webpage", tab: restartTab, browser: browser, usePage: true))
        precondition(beforeRestart.send("queue restart removed", tab: restartTab, browser: nil, usePage: false))
        let restartQueue = beforeRestart.queuedMessages[restartTab]!
        precondition(!restartQueue[1].needsPageRemoval)
        beforeRestart.removeQueuedMessage(restartQueue[2].id, tab: restartTab)
        precondition(beforeRestart.updateQueuedMessage(restartQueue[0].id, question: "queue restart edited", tab: restartTab))
        beforeRestart.stop(restartTab)
        let originalDocument = browser.pageFrames.mainToken, originalURL = browser.webView.url
        browser.webView.reload()
        try await wait {
            !browser.webView.isLoading && browser.pageFrames.mainToken != nil && browser.pageFrames.mainToken != originalDocument
        }
        precondition(browser.webView.url == originalURL && beforeRestart.queuedMessages[restartTab]?[1].needsPageRemoval == true)
        beforeRestart.shutdown()
        let afterRestart = AIController(defaults: defaults, conversationDirectory: queueDirectory)
        precondition(afterRestart.save(config, key: "synthetic-key"))
        precondition(afterRestart.pausedQueues.contains(restartTab) && afterRestart.sessions[restartTab]?.requestID == nil)
        precondition(afterRestart.queuedMessages[restartTab]?.map(\.id) == Array(restartQueue.prefix(2).map(\.id)))
        precondition(afterRestart.queuedMessages[restartTab]?.first?.attachments.first?.data == file.data)
        afterRestart.resumeQueue(restartTab)
        try await wait { afterRestart.pausedQueues.contains(restartTab) && afterRestart.sessions[restartTab]?.requestID == nil }
        precondition(afterRestart.queuedMessages[restartTab]?.first?.needsPageRemoval == true)
        precondition(afterRestart.sessions[restartTab]?.messages.filter { $0.role == "user" }.map(\.text) ==
                     ["queue restart source", "queue restart edited"])
        afterRestart.removeUnavailableQueuedPages(restartQueue[1].id, tab: restartTab)
        precondition(afterRestart.pausedQueues.contains(restartTab))
        afterRestart.resumeQueue(restartTab)
        try await wait { afterRestart.sessions[restartTab]?.requestID == nil && afterRestart.queuedMessages[restartTab]?.isEmpty != false }
        let afterSending = AIController(defaults: defaults, conversationDirectory: queueDirectory)
        precondition(afterSending.queuedMessages[restartTab] == nil)
        precondition(afterSending.sessions[restartTab]?.messages.filter { $0.role == "user" }.map(\.text) ==
                     ["queue restart source", "queue restart edited", "queue restart webpage"])
        print("PASS: restart restores the paused queue, edits and attachments; unavailable webpage references require explicit removal")
        precondition(afterSending.save(config, key: "synthetic-key"))
        let forkOwner = UUID()
        precondition(afterSending.send("queue fork source", tab: forkOwner, browser: nil, usePage: false))
        precondition(afterSending.send("queue fork attachment", tab: forkOwner, browser: nil, usePage: false, attachments: [file]))
        let queueSource = afterSending.sessions[forkOwner]!
        let queueID = afterSending.queuedMessages[forkOwner]!.first!.id
        precondition(afterSending.editMessage(queueSource.messages[0].id, tab: forkOwner, fork: true) != nil)
        precondition(afterSending.send("queue fork copy", tab: forkOwner, browser: nil, usePage: false))
        precondition(afterSending.sessions[forkOwner]?.id != queueSource.id && afterSending.queuedMessages[forkOwner] == nil)
        let sourceOwner = afterSending.resumeConversation(queueSource.id, tab: forkOwner)
        precondition(sourceOwner != forkOwner && afterSending.pausedQueues.contains(sourceOwner))
        precondition(afterSending.queuedMessages[sourceOwner]?.first?.id == queueID)
        afterSending.archiveConversations([queueSource.id])
        afterSending.resumeQueue(sourceOwner)
        precondition(afterSending.pausedQueues.contains(sourceOwner) && afterSending.sessions[sourceOwner]?.requestID == nil)
        try await wait { afterSending.sessions[forkOwner]?.requestID == nil }
        afterSending.shutdown()
        let archivedQueue = AIController(defaults: defaults, conversationDirectory: queueDirectory)
        precondition(archivedQueue.sessions[sourceOwner]?.isArchived == true &&
                     archivedQueue.queuedMessages[sourceOwner]?.first?.attachments.first?.data == file.data)
        archivedQueue.restoreConversations([queueSource.id])
        precondition(archivedQueue.pausedQueues.contains(sourceOwner) &&
                     archivedQueue.queuedMessages[sourceOwner]?.first?.id == queueID)
        precondition(archivedQueue.save(config, key: "synthetic-key"))
        archivedQueue.resumeQueue(sourceOwner)
        try await wait { archivedQueue.sessions[sourceOwner]?.requestID == nil && archivedQueue.queuedMessages[sourceOwner]?.isEmpty != false }
        precondition(archivedQueue.sessions[sourceOwner]?.messages.filter { $0.role == "user" }.map(\.text) ==
                     ["queue fork source", "queue fork attachment"])
        print("PASS: fork and archive preserve the original queue through restart and explicit resume")
        let editingStream = UUID()
        ai.send("edit streaming fixture", tab: editingStream, browser: nil, usePage: false)
        try await wait { ai.sessions[editingStream]?.messages.last?.text.isEmpty == false }
        let editingQuestion = ai.sessions[editingStream]!.messages[0]
        _ = ai.editMessage(editingQuestion.id, tab: editingStream)
        precondition(ai.sessions[editingStream]?.requestID != nil && ai.sessions[editingStream]?.messages.count == 2)
        ai.cancelEditing(editingStream)
        precondition(ai.sessions[editingStream]?.requestID != nil && ai.pendingEdits[editingStream] == nil)
        _ = ai.editMessage(editingQuestion.id, tab: editingStream)
        ai.send("revised streaming fixture", tab: editingStream, browser: nil, usePage: false)
        try await wait { ai.sessions[editingStream]?.requestID == nil }
        precondition(ai.sessions[editingStream]?.messages.count == 2 && ai.sessions[editingStream]?.messages.last?.text == "开始结束")
        print("PASS: editing a streaming round cancels the old request and isolates the replacement reply")
        config.baseURL = baseURL + "/broken"
        precondition(ai.save(config, key: "synthetic-key"))
        let failedQueue = UUID()
        ai.send("queue failure fixture", tab: failedQueue, browser: nil, usePage: false)
        ai.send("queue recovery fixture", tab: failedQueue, browser: nil, usePage: false)
        try await wait { ai.sessions[failedQueue]?.requestID == nil }
        precondition(ai.pausedQueues.contains(failedQueue) && ai.queuedMessages[failedQueue]?.count == 1)
        config.baseURL = baseURL + "/v1"
        precondition(ai.save(config, key: "synthetic-key"))
        ai.resumeQueue(failedQueue)
        try await wait { ai.sessions[failedQueue]?.requestID == nil && (ai.queuedMessages[failedQueue] ?? []).isEmpty }
        precondition(ai.sessions[failedQueue]?.error == nil && ai.sessions[failedQueue]?.messages.last?.text == "你好，Perch!")
        print("PASS: failed generation pauses the queue, and corrected provider configuration resumes it")
        for (path, expected) in [("unauthorized", "认证失败"), ("rate", "请求受限"), ("redirect", "重定向"),
                                  ("broken", "连接中断"), ("invalid", "无效"), ("json", "未返回流式响应")] {
            config.baseURL = baseURL + "/" + path
            precondition(ai.save(config, key: "synthetic-key"))
            let id = UUID()
            ai.send("failure fixture", tab: id, browser: nil, usePage: false)
            try await wait { ai.sessions[id]?.requestID == nil }
            precondition(ai.sessions[id]?.error?.contains(expected) == true)
            precondition(ai.sessions[id]?.error?.contains("synthetic-key") == false)
        }
        let retainedIDs = ai.sessions.mapValues(\.id)
        ai.retainTabs([first])
        precondition(ai.sessions.mapValues(\.id) == retainedIDs, "Removing views must preserve conversation owners")
        ai.removeKey(); precondition(!ai.ready)
        let damaged = Data("damaged".utf8)
        defaults.set(damaged, forKey: "aiProviders")
        let protected = AIController(defaults: defaults)
        precondition(!protected.save(config, key: "synthetic-key"))
        precondition(defaults.data(forKey: "aiProviders") == damaged)
        protected.resetConfiguration()
        precondition(protected.save(config, key: "synthetic-key"))
        print("PASS: AI cancellation/restart isolation, Provider-key isolation, HTTP/stream errors, key removal and damaged-config preservation")
        if desktop {
            try await chatUI(config: uiConfiguration)
            try await markdown()
        }
    }
    static func mathSyntaxChecks(web: WKWebView, world: WKContentWorld) async throws {
        let result = try await web.callAsyncJavaScript(#"""
        const root=document.createElement('div');
        root.style.cssText='width:260px;font-size:13px';
        document.body.append(root);
        const check=(value,message)=>{if(!value)throw new Error(message)};
        const render=text=>perchRenderMarkdown(root,text,{gfm:true,breaks:true},
          {USE_PROFILES:{html:true},FORBID_TAGS:['style','form','iframe','img','button'],FORBID_ATTR:['style','id']});
        try {
          render(String.raw`Inline $x_i^2$ and \(\lambda=\frac{h}{p}\).

        $$\sum_{i=1}^n x_i$$

        \[
        \begin{pmatrix}1&2\\3&4\end{pmatrix}
        \]`);
          check(root.querySelectorAll('math').length===4,'All four TeX delimiters');
          const fraction=root.querySelector('mfrac'),cells=root.querySelectorAll('mtd');
          check(fraction.children[0].getBoundingClientRect().bottom<fraction.children[1].getBoundingClientRect().top,'Fraction layout');
          check(cells.length===4 && cells[0].getBoundingClientRect().y<cells[2].getBoundingClientRect().y,'Matrix layout');
          check(!root.querySelector('annotation'),'No hidden source duplication');
          const selection=getSelection();
          const copy=(start,startOffset,end,endOffset)=>{
            selection.setBaseAndExtent(start,startOffset,end,endOffset);
            const clipboardData=new DataTransfer();
            const event=new ClipboardEvent('copy',{clipboardData,bubbles:true,cancelable:true});
            root.dispatchEvent(event);
            return {handled:event.defaultPrevented,plain:clipboardData.getData('text/plain'),html:clipboardData.getData('text/html')};
          };
          const numerator=fraction.querySelector('mi').firstChild;
          const partial=copy(numerator,0,numerator,1);
          check(partial.handled && partial.plain===String.raw`\(\lambda=\frac{h}{p}\)`,'Partial fraction copies one complete LaTeX formula');
          const lead=root.querySelector('p').firstChild;
          check(!copy(lead,0,lead,6).handled,'Plain selection keeps native copy');
          const mixed=copy(root,0,root,root.childNodes.length);
          check(mixed.handled && mixed.plain.startsWith(String.raw`Inline $x_i^2$ and \(\lambda=\frac{h}{p}\).`) &&
            mixed.plain.includes(String.raw`$$\sum_{i=1}^n x_i$$`+'\n') &&
            mixed.plain.includes(String.raw`\begin{pmatrix}1&2\\3&4\end{pmatrix}`) &&
            !mixed.html.includes('<math') && mixed.html.includes('1&amp;2'),'Mixed selection preserves text, block breaks and source in both clipboard formats');
          selection.removeAllRanges();
          render('<span data-perch-tex="hidden payload">Visible text</span>');
          check(!root.querySelector('[data-perch-tex]'),'Model HTML cannot set clipboard source');
          render(String.raw`Prices $5 and $10, escaped \$x\$, and `+'`$x$ \\(y\\)`'+`

        \`\`\`latex
        $z$ \\[x\\]
        \`\`\``);
          check(!root.querySelector('math') && root.querySelectorAll('code').length===2,'Prices, escaped dollars and code stay literal');
          check(root.querySelector('pre code').textContent.includes('$z$'),'Fenced TeX source stays copyable');
          render(String.raw`**Value $x_1$**.

        > Quoted \(\frac{1}{2}\).

        | Name | Value |
        |---|---|
        | Formula | $y^2$ |`);
          check(root.querySelector('strong math') && root.querySelector('blockquote math') && root.querySelector('td math'),'Markdown nesting');
          render('_The formula is $a_ b=c_ d$._');
          check(root.querySelector('em math msub') && root.querySelectorAll('math').length===1,'Outer emphasis cannot consume TeX underscores');
          const unfinished=String.raw`\[\frac{h}{`;
          render(unfinished);
          check(!root.querySelector('math') && root.textContent.trim()===unfinished,'Incomplete stream preserves original TeX');
          const inlineUnfinished=String.raw`$x_i_`;
          render(inlineUnfinished);
          check(!root.querySelector('math,em') && root.textContent.trim()===inlineUnfinished,'Incomplete inline TeX is not Markdown emphasis');
          render(String.raw`\[\frac{h}{p}\]`);
          check(root.querySelector('mfrac'),'Completed stream renders');
          const invalid=String.raw`\(\notARealCommand{x}\)`;
          render(invalid);
          check(!root.querySelector('math') && root.textContent.trim()===invalid,'Invalid TeX preserves original source');
          render(String.raw`$\href{javascript:alert(1)}{x}$ $\includegraphics{https://fixture.invalid/image}$`);
          check(!root.querySelector('a,img,iframe,style,script'),'TeX cannot introduce links or external resources');
          render(String.raw`$\gdef\sharedMacro{x}\sharedMacro$`);
          check(root.querySelector('math'),'Message-local macro works');
          render(String.raw`$\sharedMacro$`);
          check(!root.querySelector('math'),'Macros cannot escape a message render');
          render(String.raw`$$`+Array(80).fill('x_i').join('+')+String.raw`$$`);
          const display=root.querySelector('.perch-math-display');
          check(display && display.scrollWidth>display.clientWidth && display.clientWidth<=260,'Long formula scrolls within message width');
          display.scrollLeft=30;
          check(display.scrollLeft>0,'Formula supports horizontal scrolling');
          return true;
        } finally {root.remove();}
        """#, arguments: [:], in: nil, contentWorld: world)
        guard result as? Bool == true else { throw PerchError("Math syntax checks failed") }
        print("PASS: local TeX delimiters, native fractions/matrices, Markdown nesting, code/currency, stream completion, invalid source, trust boundary, macro isolation and long-formula scrolling")
    }
    private static func mathDragChecks(web: WKWebView, window: NSWindow) async throws {
        let source = #"$$\frac{x_i}{y}+z=w^2$$"#
        let setup = try await web.callAsyncJavaScript("""
            const fixture=document.createElement('div');
            fixture.id='math-drag-fixture';
            fixture.style.cssText='position:fixed;inset:24px 24px auto;background:Canvas;font-size:18px;z-index:1';
            document.body.append(fixture);
            perchRenderMarkdown(fixture,'Above fixture\\n\\n'+source+'\\n\\nBelow fixture',
                {gfm:true},{USE_PROFILES:{html:true}});
            const glyphs=fixture.querySelector('math').firstElementChild.getBoundingClientRect();
            return [glyphs.left-10,glyphs.right+10,glyphs.top+glyphs.height/2];
            """, arguments: ["source": source], in: nil, contentWorld: .page)
        defer { web.evaluateJavaScript("getSelection().removeAllRanges(); document.getElementById('math-drag-fixture').remove()") }
        guard let coordinates = setup as? [Double], coordinates.count == 3, window.makeFirstResponder(web) else {
            throw PerchError("Formula drag fixture did not receive focus")
        }
        try await wait { NSApp.isActive && window.isKeyWindow }
        let (left, right, y) = (coordinates[0], coordinates[1], coordinates[2])
        func mouse(_ type: NSEvent.EventType, x: Double) {
            let point = web.convert(NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), to: nil)
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
        }
        for (start, end) in [(left, right), (right, left)] {
            _ = try await web.evaluateJavaScript("getSelection().removeAllRanges()")
            mouse(.leftMouseDown, x: start)
            try await Task.sleep(nanoseconds: 50_000_000)
            for step in 1...6 {
                mouse(.leftMouseDragged, x: start + (end - start) * Double(step) / 6)
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            mouse(.leftMouseUp, x: end)
            try await Task.sleep(nanoseconds: 50_000_000)
            let copied = try await web.callAsyncJavaScript("""
                const data=new DataTransfer();
                document.dispatchEvent(new ClipboardEvent('copy',{clipboardData:data,cancelable:true}));
                return data.getData('text/plain');
                """, arguments: [:], in: nil, contentWorld: .page)
            guard copied as? String == source else {
                throw PerchError("Native formula drag did not select the complete TeX (\(start < end ? "left to right" : "right to left"))")
            }
        }
        print("PASS: native bidirectional drag from outside display-formula glyphs selects the original TeX")
    }
    static func markdown() async throws {
        let coordinator = AIMarkdownView.Coordinator(height: .constant(100))
        // Use the initial-render path so didFinish cannot overwrite the fixture with empty text.
        coordinator.text = """
        ## Markdown fixture
        **Bold** and [link](https://example.com)

        > A reference

        ```swift
        let value = 42
        ```

        | A | B |
        |---|---|
        | 1 | 2 |

        <script>window.unwanted = true</script>
        """ + #"""

        行内公式 \(\lambda = \frac{h}{p}\) 与 $x_i^2$。

        \[
        \int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}
        \]
        """#
        let web = AIMarkdownView.webView(handler: coordinator)
        web.navigationDelegate = coordinator
        let window = Panel(contentRect: NSRect(x: 100, y: 100, width: 320, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = web; window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil); web.configuration.userContentController.removeScriptMessageHandler(forName: "markdown") }
        try await wait { coordinator.loaded }
        try await AIChatPageSelfCheck.waitFor(web, "!!document.querySelector('#content table td')")
        let result = try await web.callAsyncJavaScript("""
        return !!document.querySelector('h2') && !!document.querySelector('strong') &&
          !!document.querySelector('blockquote') && document.querySelectorAll('pre button').length === 2 &&
          document.querySelectorAll('pre button')[1].textContent === '另存为' &&
          !!document.querySelector('table td') && !window.unwanted &&
          document.querySelector('#content').getBoundingClientRect().height > 100;
        """, arguments: [:], in: nil, contentWorld: .page)
        precondition(result as? Bool == true)
        let math = try await web.callAsyncJavaScript("""
        const fraction=document.querySelector('mfrac');
        return document.querySelectorAll('math').length===3 &&
          fraction.children[0].getBoundingClientRect().bottom < fraction.children[1].getBoundingClientRect().top &&
          document.querySelectorAll('math annotation').length===0 &&
          document.querySelector('math').getBoundingClientRect().width>0;
        """, arguments: [:], in: nil, contentWorld: .page)
        precondition(math as? Bool == true, "Native MathML must render fractions and integrals in the Markdown view")
        try await mathSyntaxChecks(web: web, world: .page)
        try await mathDragChecks(web: web, window: window)
        print("PASS: bundled Markdown heading, bold, citation, code copy, table, HTML sanitization and layout")
        let initialScripts = try await web.callAsyncJavaScript("return {bytes:Array.from(document.scripts).reduce((n,s)=>n+s.textContent.length,0),loaded:!!window.mermaid}", arguments: [:], in: nil, contentWorld: .page) as! [String: Any]
        precondition(initialScripts["loaded"] as? Bool == false && (initialScripts["bytes"] as! Int) < 500000)
        AIMarkdownView.render("""
        ```mermaid
        flowchart LR
        A[开始] --> B[完成]
        ```
        ```mermaid
        sequenceDiagram
        Alice->>Bob: Hello
        Bob-->>Alice: Hi
        ```
        """, web: web)
        try await wait { (web as! AIMarkdownWebView).mermaidLoaded }
        let diagrams = try await web.callAsyncJavaScript("""
        return document.querySelectorAll('#content .diagram-image > svg').length === 2 &&
          document.querySelector('#content').textContent.includes('开始') &&
          !document.querySelector('#content foreignObject') &&
          document.querySelector('.diagram-image > svg').getBoundingClientRect().width > 0;
        """, arguments: [:], in: nil, contentWorld: .page)
        precondition(diagrams as? Bool == true, "Mermaid flowchart and sequence must render locally under the CSP")
        print("PASS: local Mermaid rendering before inline viewport checks"); fflush(stdout)
        _ = try await web.evaluateJavaScript("""
        window.themeNode = document.querySelector('.mermaid-diagram');
        window.themeSVG = themeNode.querySelector('.diagram-image > svg');
        window.themeHeight = document.getElementById('content').getBoundingClientRect().height;
        window.themeTransform = themeSVG.style.transform;
        window.themeIdentity = Math.random();
        """)
        let initialTheme = PerchTheme.shared.selection
        for color in ThemeColor.allCases {
            PerchTheme.shared.selection = color
            PerchTheme.shared.update(web)
            let preserved = try await web.callAsyncJavaScript("""
            return document.documentElement.dataset.perchTheme === name &&
              document.querySelector('.mermaid-diagram') === themeNode &&
              themeNode.querySelector('.diagram-image > svg') === themeSVG && themeSVG.style.transform === themeTransform &&
              document.getElementById('content').getBoundingClientRect().height === themeHeight &&
              getComputedStyle(document.documentElement).getPropertyValue('--perch-mint').trim() === mint &&
              getComputedStyle(document.documentElement).getPropertyValue('--perch-ink').trim() === ink &&
              getComputedStyle(document.documentElement).getPropertyValue('--perch-muted').trim() === muted &&
              getComputedStyle(themeNode.querySelector('.diagram-toolbar')).backgroundColor ===
                (() => {const e=document.createElement('span');e.style.color=sidebar;document.body.append(e);
                  const c=getComputedStyle(e).color;e.remove();return c;})() &&
              typeof window.themeIdentity === 'number';
            """, arguments: ["name": color.rawValue, "mint": color.webColors["mint"]!, "sidebar": color.webColors["sidebar"]!,
                            "ink": color.webColors["ink"]!, "muted": color.webColors["muted"]!], in: nil, contentWorld: .page)
            precondition(preserved as? Bool == true, "Theme updates must recolor Markdown without replacing SVG, viewport or message height")
            let exported = try await web.callAsyncJavaScript("""
            const roles=Object.keys(colors);
            const svg='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 80 10">'+
              roles.map((role,i)=>'<rect x="'+i*10+'" width="10" height="10" fill="var(--perch-'+role+')"/>').join('')+'</svg>';
            const image=new Image();image.src=await diagramPNG(svg);await image.decode();
            const canvas=document.createElement('canvas');canvas.width=image.width;canvas.height=image.height;
            const context=canvas.getContext('2d');context.drawImage(image,0,0);
            return roles.every((role,i)=>{
              const pixel=context.getImageData((i+.5)*image.width/8,image.height/2,1,1).data;
              const hex=colors[role].slice(1);
              return [0,1,2].every(c=>Math.abs(pixel[c]-parseInt(hex.slice(c*2,c*2+2),16))<=1);
            });
            """, arguments: ["colors": color.webColors], in: nil, contentWorld: .page)
            precondition(exported as? Bool == true, "PNG export must resolve all current theme roles")
        }
        PerchTheme.shared.selection = initialTheme
        PerchTheme.shared.update(web)
        print("PASS: all Markdown/diagram palettes change in place, preserving DOM identity, geometry and pan/zoom")
        try await AIChatPageSelfCheck.reduceMotion(web, world: .page)
        func diagramScript(_ script: String, in view: WKWebView) async throws -> Any? {
            do {
                return try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
            } catch let error as NSError {
                let detail = error.userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                throw PerchError("Diagram interaction: \(detail)")
            }
        }
        let interaction = try await diagramScript("""
        const card = document.querySelector('.mermaid-diagram'), source = card.querySelector('.diagram-source');
        const image = card.querySelector('.diagram-image');
        const toolbar = card.querySelector('.diagram-toolbar'), open = toolbar.querySelector('[data-action=open]');
        if ([...toolbar.querySelectorAll('button')].map(button => button.dataset.action).join() !== 'mode,reset,open' ||
            open.getAttribute('aria-label') !== '在窗口中打开' ||
            getComputedStyle(open).cursor !== 'default' ||
            toolbar.getBoundingClientRect().right - open.getBoundingClientRect().right > 12 ||
            card.querySelector('[data-action=save]')) throw new Error('Inline toolbar must show the window icon on the right');
        if (typeof image.oncontextmenu !== 'function') throw new Error('Image context menu missing');
        if (!source.hidden || image.hidden) throw new Error('Default mode must be image');
        const mode = toolbar.querySelector('[data-action=mode]'), [imageMode, codeMode] = mode.children;
        if (mode.getAttribute('aria-checked') !== 'false' ||
            imageMode.textContent !== '图片' || codeMode.textContent !== '代码') throw new Error('Default segment state missing');
        imageMode.click();
        if (mode.getAttribute('aria-checked') !== 'true' ||
            codeMode.getBoundingClientRect().left < imageMode.getBoundingClientRect().right) throw new Error('Clicking the selected segment must switch modes');
        if (source.hidden || !image.hidden || !source.textContent.includes('A[开始]')) throw new Error('Source switch failed');
        const code = source.querySelector('code'), copy = source.querySelector('[data-action=copy]');
        if (!copy || copy.getBoundingClientRect().right > source.getBoundingClientRect().right) throw new Error('Source copy must be inside the upper right');
        card.querySelector('[data-action=copy]').click();
        const png = await diagramPNG(image.querySelector('svg').outerHTML);
        const raster = new Image(); raster.src = png; await raster.decode();
        if (raster.width < 100 || raster.height < 20) throw new Error('PNG dimensions missing');
        const canvas = document.createElement('canvas'); canvas.width = raster.width; canvas.height = raster.height;
        const context = canvas.getContext('2d'); context.drawImage(raster, 0, 0);
        const pixels = context.getImageData(0, 0, canvas.width, canvas.height).data;
        let ink = 0; for (let i = 0; i < pixels.length; i += 4) if (pixels[i] < 220 || pixels[i+1] < 220 || pixels[i+2] < 220) ink++;
        if (ink < 100) throw new Error('Exported PNG is blank');
        codeMode.click();
        if (mode.getAttribute('aria-checked') !== 'false') throw new Error('Image segment state missing');
        if (image.hidden || !source.hidden) throw new Error('Image switch failed');
        const reset = toolbar.querySelector('[data-action=reset]'), svg = image.querySelector('svg');
        reset.click();
        const fitted = Number(card.dataset.scale), defaultTransform = svg.style.transform, defaultHeight = image.clientHeight;
        if (reset.hidden || reset.textContent !== '100%') throw new Error('Toolbar must always show zoom');
        image.dispatchEvent(new WheelEvent('wheel', {deltaX:24,deltaY:-30,cancelable:true}));
        if (svg.style.transform !== defaultTransform) throw new Error('Panning must stay within fitted bounds');
        image.dispatchEvent(new WheelEvent('wheel', {deltaY:-500,ctrlKey:true,cancelable:true}));
        const zoomed = Number(card.dataset.scale), beforeDrag = svg.style.transform;
        if (!(zoomed > fitted) || reset.textContent === '100%' || image.clientHeight !== defaultHeight)
            throw new Error('Inline wheel zoom must update the toolbar without resizing Chat layout');
        const capture = image.setPointerCapture; image.setPointerCapture = () => {};
        image.dispatchEvent(new PointerEvent('pointerdown', {pointerId:2,button:0,clientX:100,clientY:100}));
        image.dispatchEvent(new PointerEvent('pointermove', {pointerId:2,clientX:160,clientY:135}));
        image.dispatchEvent(new PointerEvent('pointerup', {pointerId:2}));
        image.setPointerCapture = capture;
        if (svg.style.transform === beforeDrag || Number(card.dataset.scale) !== zoomed) throw new Error('Dragging must pan without scaling');
        const beforePan = svg.style.transform;
        image.dispatchEvent(new WheelEvent('wheel', {deltaX:24,deltaY:30,cancelable:true}));
        if (svg.style.transform === beforePan || Number(card.dataset.scale) !== zoomed) throw new Error('Wheel pan must move without scaling');
        const movedTransform = svg.style.transform;
        mode.click(); mode.click();
        if (svg.style.transform !== movedTransform || reset.hidden) throw new Error('Source switching must preserve viewport');
        reset.click();
        if (reset.hidden || reset.textContent !== '100%' || svg.style.transform !== defaultTransform)
            throw new Error('Toolbar zoom must restore the default and remain visible');
        return {svg:image.querySelector('svg').outerHTML, source:code.textContent, png};
        """, in: web) as! [String: Any]
        let diagramSource = interaction["source"] as! String
        try await wait { NSPasteboard.general.string(forType: .string) == diagramSource }
        precondition(!NSApp.windows.contains { $0.title == "Mermaid 图表" && $0.isVisible },
                     "Dragging or resetting inline must not open the diagram window")
        try await wait { !(web as! AIMarkdownWebView).diagramRects.isEmpty }
        print("PASS: inline Mermaid bounds, pan, wheel zoom, stable height, mode preservation and reset")
        let png = AIDiagram.pngData(interaction["png"] as! String)!
        precondition((NSBitmapImageRep(data: png)?.pixelsWide ?? 0) > 100)
        precondition(AIDiagram.pngData("data:image/png;base64,invalid") == nil &&
                     AIDiagram.pngData("data:text/plain;base64,aGVsbG8=") == nil)
        let exported = FileManager.default.temporaryDirectory.appendingPathComponent("perch-diagram-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: exported) }
        try png.write(to: exported, options: .atomic)
        let savedPNG = try Data(contentsOf: exported)
        precondition(savedPNG == png)
        print("PASS: inline PNG disk round trip"); fflush(stdout)
        _ = try await web.callAsyncJavaScript("document.querySelector('.diagram-image').click();",
            arguments: [:], in: nil, contentWorld: .page)
        try await Task.sleep(nanoseconds: 120_000_000)
        precondition(!NSApp.windows.contains { $0.title == "Mermaid 图表" && $0.isVisible },
                     "Single click must not open the diagram window")
        window.level = .floating; window.makeKeyAndOrderFront(nil)
        _ = try await web.callAsyncJavaScript("document.querySelector('.diagram-open').click();",
            arguments: [:], in: nil, contentWorld: .page)
        try await wait { NSApp.windows.contains { $0.title == "Mermaid 图表" && $0.isVisible } }
        let iconWindow = NSApp.windows.first { $0.title == "Mermaid 图表" && $0.isVisible }!
        precondition(iconWindow.level == .floating, "The window icon must preserve the source window level")
        iconWindow.close()
        let openMenu = AIDiagram.imageMenu(svg: interaction["svg"] as! String, source: diagramSource,
                                           canOpen: true, web: web)
        let openItem = openMenu.items.first { $0.title == "在窗口中打开" }!
        precondition(NSApp.sendAction(openItem.action!, to: openItem.target, from: openItem))
        try await wait { NSApp.windows.contains { $0.title == "Mermaid 图表" && $0.isVisible } }
        let viewerWindow = NSApp.windows.first { $0.title == "Mermaid 图表" && $0.isVisible }!
        precondition(viewerWindow.level == .floating, "The diagram must remain above a pinned conversation")
        let viewerWeb = viewerWindow.contentView as! WKWebView
        defer { if viewerWindow.isVisible { viewerWindow.close() } }
        try await wait { (viewerWeb.navigationDelegate as? AIDiagram)?.loaded == true }
        try await AIChatPageSelfCheck.reduceMotion(viewerWeb, world: .page)
        precondition(!(viewerWeb is AIMarkdownWebView), "Diagram wheels must not use conversation scroll forwarding")
        try await AIChatPageSelfCheck.check(viewerWeb, """
            getComputedStyle(document.querySelector('.diagram-scale')).borderTopWidth==='1px' &&
            [...document.querySelectorAll('button:not(.diagram-scale)')].every(button=>
                ['Top','Right','Bottom','Left'].every(side=>getComputedStyle(button)['border'+side+'Width']==='0px'))
            """, "独立图表窗口的边框应仅出现在缩放百分比按钮")
        let viewerInteraction = try await diagramScript("""
        const card = document.querySelector('.diagram-viewer'), image = card.querySelector('.diagram-image');
        card.querySelector('[data-action=reset]').click();
        const fitted = Number(card.dataset.scale);
        card.querySelector('[data-action=zoom-in]').click();
        if (!(Number(card.dataset.scale) > fitted)) throw new Error('Zoom in failed');
        card.querySelector('[data-action=zoom-out]').click();
        if (Math.abs(Number(card.dataset.scale) - fitted) > 0.001) throw new Error('Zoom out failed');
        image.dispatchEvent(new WheelEvent('wheel', {deltaY:-350,ctrlKey:true,cancelable:true}));
        const zoomed = Number(card.dataset.scale);
        const svg = image.querySelector('svg'), before = svg.style.transform;
        // Synthetic pointer events cannot own browser pointer capture; verify the drag handlers with capture stubbed.
        const capture = image.setPointerCapture; image.setPointerCapture = () => {};
        image.dispatchEvent(new PointerEvent('pointerdown', {pointerId:1,button:0,clientX:100,clientY:100}));
        image.dispatchEvent(new PointerEvent('pointermove', {pointerId:1,clientX:170,clientY:135}));
        image.dispatchEvent(new PointerEvent('pointerup', {pointerId:1}));
        image.setPointerCapture = capture;
        if (svg.style.transform === before || image.classList.contains('dragging')) throw new Error('Drag failed');
        const beforePan = svg.style.transform;
        image.dispatchEvent(new WheelEvent('wheel', {deltaX:24,deltaY:30,cancelable:true}));
        if (svg.style.transform === beforePan || Math.abs(Number(card.dataset.scale) - zoomed) > .001) throw new Error('Viewer wheel pan failed');
        for (const [type, scale] of [['gesturestart', 1], ['gesturechange', 1.25], ['gestureend', 1.25]]) {
            const event = new MouseEvent(type, {cancelable:true});
            Object.defineProperty(event, 'scale', {value:scale});
            image.dispatchEvent(event);
        }
        if (Math.abs(Number(card.dataset.scale) - zoomed * 1.25) > .001) throw new Error('Viewer WebKit pinch failed');
        card.querySelector('[data-action=reset]').click();
        if (Math.abs(Number(card.dataset.scale) - fitted) > 0.001) throw new Error('Reset failed');
        card.querySelector('[data-action=mode]').click();
        if (!image.hidden || card.querySelector('.diagram-source').hidden) throw new Error('Viewer source switch failed');
        const png = await diagramPNG(svg.outerHTML);
        card.querySelector('[data-action=mode]').click();
        return png;
        """, in: viewerWeb) as! String
        precondition(AIDiagram.pngData(viewerInteraction) != nil)
        if let directory = ProcessInfo.processInfo.environment["PERCH_LAYOUT_EVIDENCE"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let snapshot: NSImage = try await withCheckedThrowingContinuation { continuation in
                viewerWeb.takeSnapshot(with: nil) { image, error in
                    if let image { continuation.resume(returning: image) }
                    else { continuation.resume(throwing: error ?? PerchError("Diagram snapshot failed")) }
                }
            }
            if let bitmap = snapshot.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) {
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("diagram.png"))
            }
        }
        print("PASS: segmented image/code switch, corner copy, image menu open/PNG export, drag, zoom and reset")
        _ = try await web.callAsyncJavaScript("window.quoteEnabled=true; return await renderMarkdown(text)", arguments: ["text": "```mermaid\nflowchart LR\nA -->\n```"], in: nil, contentWorld: .page)
        let incomplete = try await web.callAsyncJavaScript("return !!document.querySelector('#content pre code.language-mermaid') && !!document.querySelector('#content pre button')", arguments: [:], in: nil, contentWorld: .page)
        precondition(incomplete as? Bool == true, "Incomplete Mermaid must preserve its source and copy button")
        let replacement = try await web.callAsyncJavaScript("""
        const previous = renderMarkdown('```mermaid\\nflowchart LR\\nA --> B\\n```');
        await renderMarkdown('Updated plain answer'); await previous;
        return document.querySelector('#content').textContent.trim() === 'Updated plain answer' &&
          !document.querySelector('#content svg');
        """, arguments: [:], in: nil, contentWorld: .page)
        precondition(replacement as? Bool == true, "A stale Mermaid render must not overwrite the latest Markdown")
        let independent = try await viewerWeb.callAsyncJavaScript("return !!document.querySelector('.diagram-viewer svg') && !document.querySelector('.diagram-image').hidden",
            arguments: [:], in: nil, contentWorld: .page)
        precondition(independent as? Bool == true, "Replacing the Markdown must not discard the enlarged diagram")
        viewerWindow.close()
        window.level = .normal
        print("PASS: local Mermaid flowchart/sequence SVG, incomplete-stream code fallback and stale render cancellation")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
        scroll.hasVerticalScroller = true
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 1500))
        window.contentView = scroll; scroll.documentView = document
        web.frame = NSRect(x: 0, y: 0, width: 300, height: 1500); document.addSubview(web)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 600)); scroll.reflectScrolledClipView(scroll.contentView)
        let markdownWeb = web as! AIMarkdownWebView
        let before = scroll.contentView.bounds.origin.y
        let wheel = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -90, wheel2: 0, wheel3: 0)!)!
        let overText = NSPoint(x: markdownWeb.visibleRect.midX, y: markdownWeb.visibleRect.midY)
        let visibleImage = NSRect(x: overText.x - 40,
            y: (markdownWeb.isFlipped ? overText.y : markdownWeb.bounds.height - overText.y) - 40, width: 80, height: 80)
        markdownWeb.diagramRects = [visibleImage]
        precondition(!markdownWeb.forwardVerticalScroll(wheel, at: overText), "Image wheels must reach inline zoom")
        precondition(scroll.contentView.bounds.origin.y == before, "Image zoom must not scroll Chat")
        markdownWeb.diagramRects = []
        precondition(markdownWeb.forwardVerticalScroll(wheel, at: overText))
        try await Task.sleep(nanoseconds: 150_000_000)
        precondition(abs(scroll.contentView.bounds.origin.y - before) > 10, "Vertical wheels over Markdown text must move the outer conversation")
        let horizontal = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -90, wheel3: 0)!)!
        precondition(!markdownWeb.forwardVerticalScroll(horizontal, at: overText), "Horizontal code/table scrolling must remain in WebKit")
        precondition(!markdownWeb.forwardVerticalScroll(wheel, at: NSPoint(x: -10, y: -10)))
        print("PASS: vertical scrolling over Markdown text reaches the conversation, horizontal wheels and outside regions remain untouched")
    }
    static func keyDisplay(ai: AIController, config: AIConfiguration) async throws {
        let state = SettingsPageBridge().aiState(ai)
        let serialized = try JSONSerialization.data(withJSONObject: state)
        precondition(!String(decoding: serialized, as: UTF8.self).contains("synthetic-key"))
        let models = try await ai.models(for: config, key: "")
        precondition(models == ["fixture", "alternate"])
        print("PASS: HTML settings state excludes saved API keys and model discovery still uses Keychain")
    }

    static func preview() -> NSWindow {
        let defaults = UserDefaults(suiteName: "dev.perch.ai.preview")!
        defaults.removePersistentDomain(forName: "dev.perch.ai.preview")
        let store = Store(defaults: defaults)
        var config = AIConfiguration(provider: .custom, baseURL: "http://127.0.0.1:9999/v1", model: "chat-model")
        config.name = "个人助手"; config.models = ["chat-model", "vision-model", "reasoning-model"]
        precondition(store.ai.save(config, key: "synthetic-key"))
        store.ai.addProvider(.custom)
        var another = store.ai.configuration
        another.name = "工作助手"; another.baseURL = config.baseURL; another.model = "fast-model"; another.models = ["fast-model", "code-model"]
        precondition(store.ai.save(another, key: "synthetic-key"))
        store.ai.select(config.id)
        let window = NSWindow(contentRect: NSRect(x: 150, y: 200, width: 1000, height: 650),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Perch AI · 隔离预览"
        if CommandLine.arguments.contains("--ai-settings-preview") {
            window.setContentSize(NSSize(width: 780, height: 580))
            store.openSettings(.ai)
            window.contentView = NSHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        } else {
            store.aiVisible = true
            window.setContentSize(NSSize(width: 360, height: 720))
            store.ai.seedPreview()
            store.tabs = [
                Tab(title: "Design notes", address: "https://example.com/notes"),
                Tab(title: "Weekly plan", address: "https://example.com/plan"),
                Tab(title: "Documentation", address: "https://example.com/docs")
            ]
            if CommandLine.arguments.contains("--preview-mentions") { store.ai.drafts[AIController.homeID] = "@" }
            if CommandLine.arguments.contains("--preview-references") { store.ai.draftReferences[AIController.homeID] = store.tabs.map(\.id) }
            if CommandLine.arguments.contains("--preview-chat-page") {
                window.setContentSize(NSSize(width: 1100, height: 720))
                store.openChat(owner: AIController.homeID)
                if CommandLine.arguments.contains("--preview-history") {
                    store.chatHistoryVisible = true
                    store.ai.saveConversations()
                }
                window.contentView = NSHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
            } else {
                window.contentView = NSHostingView(rootView: AIChatSidebar(store: store, ai: store.ai, close: {}).defaultAppStorage(defaults))
            }
        }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        return window
    }
    static func conversationPreferences() throws {
        let suite = "dev.perch.ai.preferences.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perch-ai-preferences-\(UUID())")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let historyPage = URL(string: "https://fixture.invalid/chat/previous")!
        let differentPage = URL(string: "https://fixture.invalid/chat/current")!
        let legacy = AISession(messages: [AIMessage(role: "user", text: "Legacy")], webPageURLs: [historyPage])
        let second = AISession(messages: [AIMessage(role: "user", text: "Second")])
        var copied = legacy
        copied.id = UUID(); copied.updated = legacy.updated.addingTimeInterval(1); copied.providerID = UUID()
        var forked = copied
        forked.id = UUID(); forked.messages[0].id = UUID()
        let copyOwner = UUID(), untouchedOwner = UUID()
        let damaged = AIConversationArchive(conversations: [legacy.id: legacy, copied.id: copied, forked.id: forked],
            tabs: [copyOwner: copied.id, untouchedOwner: forked.id])
        let repaired = try damaged.repairingModelSwitchCopies()
        precondition(repaired.removed == 1 && repaired.archive.conversations.count == 2)
        precondition(repaired.archive.tabs[copyOwner] == legacy.id && repaired.archive.tabs[untouchedOwner] == forked.id)
        let repeatedRepair = try repaired.archive.repairingModelSwitchCopies()
        precondition(repeatedRepair.removed == 0)
        let repairDirectory = directory.appendingPathComponent("copy-repair")
        try FileManager.default.createDirectory(at: repairDirectory, withIntermediateDirectories: true)
        let originalData = try JSONEncoder().encode(damaged)
        try originalData.write(to: repairDirectory.appendingPathComponent("conversations.json"))
        let repairController = AIController(defaults: defaults, conversationDirectory: repairDirectory)
        precondition(repairController.storageError == nil && repairController.conversations.count == 2)
        precondition(repairController.sessions[copyOwner]?.id == legacy.id && repairController.sessions[untouchedOwner]?.id == forked.id)
        let backups = try FileManager.default.contentsOfDirectory(at: repairDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("conversations-before-copy-repair-") }
        precondition(backups.count == 1)
        let backupData = try Data(contentsOf: backups[0])
        precondition(backupData == originalData)
        repairController.shutdown()
        print("PASS: executor-switch copies merge once, redirect owners, preserve real forks and back up byte-exact original archive")
        let owner = UUID(), otherOwner = UUID(), legacyAlias = UUID()
        let file = directory.appendingPathComponent("conversations.json")
        try JSONEncoder().encode(AIConversationArchive(conversations: [legacy.id: legacy, second.id: second],
            tabs: [owner: legacy.id, legacyAlias: legacy.id, otherOwner: second.id])).write(to: file)
        let ai = AIController(defaults: defaults, conversationDirectory: directory)
        var provider = AIConfiguration(provider: .custom, baseURL: "https://fixture.invalid/v1", model: "first")
        provider.models = ["first", "second"]
        precondition(ai.save(provider, key: "synthetic-key"))
        ai.addProvider(.custom)
        var otherProvider = ai.configuration
        otherProvider.baseURL = provider.baseURL; otherProvider.model = "first"; otherProvider.models = provider.models
        precondition(ai.save(otherProvider, key: "synthetic-key"))
        ai.selectModel("second", provider: provider.id, tab: owner)
        ai.selectModel("first", provider: otherProvider.id, tab: otherOwner)
        var restored = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(restored.model(for: owner) == "second" && restored.model(for: otherOwner) == "first")
        precondition(restored.provider(for: owner).id == provider.id && restored.provider(for: otherOwner).id == otherProvider.id)
        precondition(restored.provider(for: legacyAlias).id == provider.id && restored.model(for: legacyAlias) == "second")
        ai.selectModel("first", provider: provider.id, tab: owner)
        restored = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(restored.model(for: owner) == "first" && restored.model(for: legacyAlias) == "first",
                     "Selecting without sending must save immediately across legacy duplicate owners")

        let draft = ai.newChatOwner(context: AIController.homeID, previous: owner)
        precondition(ai.provider(for: draft).id == otherProvider.id && ai.model(for: draft) == "first",
                     "Without a new-chat preference, new chats use the configured default, not the previous conversation")
        let page = UUID()
        let attachment = AIAttachment(name: "draft.txt", data: Data("fixture".utf8), text: "fixture", mime: nil)
        ai.drafts[draft] = "尚未发送\n多行草稿 🙂"
        ai.draftFiles[draft] = [attachment]
        ai.draftReferences[draft] = [page]
        ai.draftClosedReferences[draft] = [AIPageReference(title: "Closed", url: URL(string: "https://fixture.invalid/"))]
        ai.draftQuotes[draft] = AIQuote(messageID: UUID(), text: "Quoted fixture")
        ai.selectModel("second", provider: provider.id, tab: draft)
        ai.setSearchEnabled(false, tab: draft)
        ai.saveConversations()
        precondition(ai.newChatOwner(context: AIController.homeID, previous: otherOwner) == draft)
        precondition(ai.activeConversations.count == 2, "Unsent drafts must stay out of history")
        restored = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(restored.newChatOwner(context: AIController.homeID, previous: owner) == draft)
        precondition(restored.drafts[draft] == ai.drafts[draft] && restored.draftFiles[draft]?.first?.data == attachment.data)
        precondition(restored.draftReferences[draft] == [page] && restored.draftClosedReferences[draft]?.first?.title == "Closed")
        precondition(restored.draftQuotes[draft]?.text == "Quoted fixture" && restored.model(for: draft) == "second")
        precondition(!restored.searchEnabled(for: draft) && restored.activeConversations.count == 2)
        precondition(restored.conversations(for: historyPage).map(\.id) == [legacy.id] &&
                     restored.conversations(for: differentPage).isEmpty &&
                     restored.activeConversations.contains { $0.id == legacy.id },
                     "After new chat and restart, a previous page's conversation remains in all history while page history stays scoped")
        print("PASS: previous conversation survives new chat and restart; URL changes only filter page history")
        let sidebar = restored.newChatOwner(context: page, previous: otherOwner)
        precondition(sidebar != draft && restored.newChatOwner(context: page, previous: owner) == sidebar)
        precondition(restored.provider(for: sidebar).id == provider.id && restored.model(for: sidebar) == "second",
                     "A new chat must restore its own last selection across restart")
        let resumed = restored.resumeConversation(legacy.id, tab: UUID())
        precondition(restored.sessions[resumed]?.id == legacy.id && restored.model(for: resumed) == "first")
        precondition(restored.configuration.id == otherProvider.id && restored.configuration.model == "first",
                     "Chat model selections must not change provider settings")
        restored.selectModel("first", provider: otherProvider.id, tab: otherOwner)
        precondition(restored.newChatOwner(context: AIController.homeID, previous: otherOwner) == draft
                     && restored.provider(for: draft).id == provider.id && restored.model(for: draft) == "second",
                     "Returning to an existing unsent draft must preserve its own model")
        let next = restored.newChatOwner(context: UUID(), previous: resumed)
        precondition(restored.provider(for: next).id == provider.id && restored.model(for: next) == "second",
                     "Changing an existing conversation must not change the new-chat preference")
        let unopened = UUID()
        precondition(restored.provider(for: unopened).id == provider.id && restored.model(for: unopened) == "second",
                     "The initial blank chat must use the new-chat preference before an owner is registered")
        restored.selectModel("missing", provider: provider.id, tab: owner)
        precondition(restored.model(for: owner) == "first")
        precondition(restored.configuration.id == otherProvider.id && restored.configuration.model == "first",
                     "Invalid model choices must not change provider settings")
        let carriedQuote = AIQuote(messageID: nil, text: "网页选中文字",
            page: AIPageReference(title: "网页来源", url: URL(string: "https://fixture.invalid/article")))
        let closedPage = AIPageReference(title: "已关闭网页", url: URL(string: "https://closed.invalid/"))
        restored.drafts[resumed] = "已有会话里尚未发送的问题 🙂"
        restored.draftFiles[resumed] = [attachment]
        restored.draftReferences[resumed] = [page]
        restored.draftClosedReferences[resumed] = [closedPage]
        restored.draftQuotes[resumed] = carriedQuote
        precondition(restored.newChatOwner(context: AIController.homeID, previous: resumed) == draft &&
                     restored.drafts[draft] == "尚未发送\n多行草稿 🙂" &&
                     restored.drafts[resumed] == "已有会话里尚未发送的问题 🙂",
                     "New-chat must return the saved draft without overwriting either input")
        let carriedContext = UUID()
        let carried = restored.newChatOwner(context: carriedContext, previous: resumed)
        precondition(carried != resumed && carried != draft && restored.sessions[carried]?.messages.isEmpty == true)
        precondition(restored.drafts[carried] == restored.drafts[resumed] &&
                     restored.draftFiles[carried]?.map(\.id) == [attachment.id] &&
                     restored.draftFiles[carried]?.first?.data == attachment.data && restored.draftReferences[carried] == [page] &&
                     restored.draftClosedReferences[carried] == [closedPage] && restored.draftQuotes[carried] == carriedQuote)
        precondition(restored.sessions[resumed]?.messages.map(\.id) == legacy.messages.map(\.id))
        precondition(restored.drafts[draft] == "尚未发送\n多行草稿 🙂" &&
                     restored.newChatOwner(context: carriedContext, previous: carried) == carried &&
                     restored.newChatOwner(context: AIController.homeID, previous: otherOwner) == draft,
                     "Carrying the current input must preserve the saved draft and repeated new-chat clicks")
        let carriedRestored = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(carriedRestored.drafts[carried] == restored.drafts[carried] &&
                     carriedRestored.draftFiles[carried]?.map(\.id) == [attachment.id] &&
                     carriedRestored.draftFiles[carried]?.first?.data == attachment.data &&
                     carriedRestored.draftReferences[carried] == [page] &&
                     carriedRestored.draftClosedReferences[carried] == [closedPage] &&
                     carriedRestored.draftQuotes[carried] == carriedQuote)
        restored.drafts[resumed] = ""; restored.draftFiles[resumed] = []
        restored.draftQuotes[resumed] = nil; restored.draftClosedReferences[resumed] = []
        let referenceOnly = restored.newChatOwner(context: UUID(), previous: resumed)
        precondition(referenceOnly != resumed && restored.draftReferences[referenceOnly] == [page],
                     "A page reference alone must also survive starting a new conversation")
        print("PASS: new conversations carry unsent text/files/page and selection references, preserve old history/saved drafts, repeat safely and restore after restart")
        let stored = try String(contentsOf: file)
        precondition(!stored.contains("synthetic-key"))
        var reduced = provider
        reduced.models = ["first"]
        precondition(restored.save(reduced))
        precondition(restored.model(for: UUID()) == "first", "Removed new-chat models must fall back to a valid provider default")
        restored.deleteProvider(provider.id)
        let fallback = UUID()
        precondition(restored.provider(for: fallback).id == restored.configuration.id
                     && restored.model(for: fallback) == restored.configuration.model)
        print("PASS: legacy archives/duplicate owners, independent per-chat/new-chat model persistence and unsent draft restart with attachments/references/quotes/search")
    }
    static func composerReturnChecks() {
        var draft = ""
        var acceptsSend = true
        var sent = 0
        for command in [false, true] {
            let composer = AIComposerInput(text: Binding(get: { draft }, set: { draft = $0 }),
                enabled: true, mentionChanged: { _, _ in }, mentionCommand: { _ in false },
                sendWithCommand: command, send: {
                    guard acceptsSend else { return }
                    sent += 1
                    draft = ""
                })
            let coordinator = AIComposerInput.Coordinator(composer)
            let editor = AIComposerTextView()
            editor.delegate = coordinator
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: command ? [.command] : [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            acceptsSend = true
            editor.string = "快速中文提交"
            precondition(coordinator.handleReturn(event, editor: editor))
            precondition(draft.isEmpty && editor.string.isEmpty && editor.showsPlaceholder,
                         "Accepted Return must clear both draft and native text synchronously")
            editor.didChangeText()
            precondition(draft.isEmpty && editor.string.isEmpty,
                         "A late text-change notification must not restore submitted text")

            acceptsSend = false
            let acceptedCount = sent
            editor.string = "拒绝发送保留草稿"
            precondition(coordinator.handleReturn(event, editor: editor))
            precondition(draft == editor.string && draft == "拒绝发送保留草稿" && sent == acceptedCount)
            editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            precondition(!coordinator.handleReturn(event, editor: editor))
            precondition(editor.hasMarkedText() && editor.string == "ni" &&
                         draft == "拒绝发送保留草稿" && sent == acceptedCount)
            editor.unmarkText()
        }
        precondition(sent == 2)
        var coordinator: AIComposerInput.Coordinator!
        let submitted = "同步发送触发界面更新"
        draft = ""
        let snapshot = AIComposerInput(text: Binding(get: { submitted }, set: { draft = $0 }),
            enabled: true, mentionChanged: { _, _ in }, mentionCommand: { _ in false })
        let composer = AIComposerInput(text: Binding(get: { draft }, set: { draft = $0 }),
            enabled: true, mentionChanged: { _, _ in }, mentionCommand: { _ in false }, send: {
                // Model a SwiftUI update while the synchronous Keychain helper waits.
                coordinator.parent = snapshot
                draft = ""
            })
        coordinator = AIComposerInput.Coordinator(composer)
        let editor = AIComposerTextView()
        editor.delegate = coordinator
        editor.string = submitted
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: 256), timestamp: 0, windowNumber: 0, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        precondition(coordinator.handleReturn(event, editor: editor))
        precondition(draft.isEmpty && editor.string.isEmpty,
                     "A reentrant view update must not replace the active send callback or binding")
        editor.didChangeText()
        precondition(draft.isEmpty)
        coordinator.parent = snapshot
        print("PASS: Return preserves its original callback and binding across synchronous view updates")
        print("PASS: Return/Cmd+Return clear native text before late notifications; rejected sends and IME retain drafts")
    }
    static func composerUI(baseURL: String) async throws {
        try await historyManagementUI(baseURL: baseURL)
        composerReturnChecks()
        SelfTests.prepareAccessibility()
        let suite = "dev.perch.ai.composer-ui.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        var config = AIConfiguration(provider: .custom, baseURL: baseURL + "/v1", model: "fixture")
        precondition(store.ai.save(config, key: "synthetic-key"))
        var owner = AIController.homeID
        precondition(store.ai.send("Previous conversation fixture", tab: owner, browser: nil, usePage: false))
        try await wait { store.ai.sessions[owner]?.requestID == nil }
        let previous = store.ai.sessions[owner]!
        store.openChat(owner: owner)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 160, width: 1000, height: 650),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AIChatSidebar(store: store, ai: store.ai, fullPage: true, close: {}).defaultAppStorage(defaults))
        window.acceptsMouseMovedEvents = true
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        window.contentView = host; window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        func table(in view: NSView) -> AIHistoryTable? {
            (view as? AIHistoryTable) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        func element(in node: Any, label: String) -> NSObject? {
            guard let value = node as? NSObject else { return nil }
            for key in ["accessibilityLabel", "accessibilityTitle"] {
                if value.responds(to: NSSelectorFromString(key)),
                   value.value(forKey: key) as? String == label { return value }
            }
            guard value.responds(to: NSSelectorFromString("accessibilityChildren")) else { return nil }
            return (value.value(forKey: "accessibilityChildren") as? [Any] ?? []).lazy.compactMap { element(in: $0, label: label) }.first
        }
        func frame(_ label: String) async throws -> NSRect {
            guard let web = AIChatPageSelfCheck.find(host) else { throw PerchError("Missing Chat WebView") }
            return try await AIChatPageSelfCheck.frame(label, web: web)
        }
        func frames(_ labels: [String]) async throws -> [NSRect] {
            var result: [NSRect] = []
            for label in labels { result.append(try await frame(label)) }
            return result
        }
        func snapshot(_ name: String) throws {
            guard let path = ProcessInfo.processInfo.environment["PERCH_LAYOUT_EVIDENCE"] else { return }
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
        try await wait { table(in: host)?.selectedRowIndexes.isEmpty == false }
        let history = table(in: host)!
        func selected() -> Set<UUID> {
            Set(history.selectedRowIndexes.compactMap { history.conversationIDs[$0] })
        }
        precondition(selected() == [previous.id])
        store.newChat()
        owner = store.chatOwner
        try await wait { selected().isEmpty }
        try await Task.sleep(nanoseconds: 100_000_000)
        precondition(selected().isEmpty, "An empty new conversation must not highlight the old row")
        precondition(store.ai.send("Current conversation fixture", tab: owner, browser: nil, usePage: false))
        let current = store.ai.sessions[owner]!
        try await wait { selected() == [current.id] }
        host.layoutSubtreeIfNeeded()
        precondition(history.visibleRect.intersects(history.rect(ofRow: history.selectedRow)))
        try await wait { store.ai.sessions[owner]?.requestID == nil && store.ai.sessions[owner]?.summaryTitle != nil }
        precondition(selected() == [current.id], "Title updates must retain the active selection")
        let previousRow = history.conversationIDs.firstIndex(of: previous.id)!
        history.choose(previousRow, modifiers: .command)
        precondition(store.ai.send("Followup conversation fixture", tab: owner, browser: nil, usePage: false))
        try await wait { store.ai.sessions[owner]?.requestID == nil }
        precondition(selected() == [previous.id, current.id], "Refreshing the current conversation must preserve manual multi-selection")
        store.openChat(conversation: previous.id)
        try await wait { selected() == [previous.id] }
        store.openChat(conversation: current.id)
        try await wait { selected() == [current.id] }
        print("PASS: new/empty/first-message selection, title refresh, manual multi-selection and conversation switching")

        config.baseURL = baseURL + "/slow"
        precondition(store.ai.save(config))
        for fullPage in [true, false] {
            host.rootView = AIChatSidebar(store: store, ai: store.ai, fullPage: fullPage, close: {}).defaultAppStorage(defaults)
            window.setContentSize(NSSize(width: fullPage ? 1000 : 360, height: 650))
            store.ai.drafts[owner] = "native queue start fixture"
            do {
                try await wait { AIChatPageSelfCheck.find(host)?.controller?.ready == true }
                try await AIChatPageSelfCheck.waitFor(AIChatPageSelfCheck.find(host)!,
                    "!document.getElementById('send').hidden && document.getElementById('composer').textContent==='native queue start fixture'")
            } catch {
                try snapshot("missing-controls")
                throw PerchError("Composer controls unavailable: ready=\(store.ai.ready(for: owner)), busy=\(store.ai.sessions[owner]?.requestID != nil), error=\(store.ai.sessions[owner]?.error ?? "none")")
            }
            try await Task.sleep(nanoseconds: 150_000_000)
            host.layoutSubtreeIfNeeded()
            let labels = ["添加附件", "联网搜索", "选择模型"]
            let before = try await frames(labels)
            let send = try await frame("发送")
            let inputRect = try await frame("向 AI 提问，输入 @ 引用图片或标签页，输入 / 调用指令")
            for rect in before + [send] {
                precondition(!inputRect.contains(NSPoint(x: rect.midX, y: rect.midY)),
                             "Icon controls must remain outside the text input")
            }
            let prefix = fullPage ? "full" : "sidebar"
            try snapshot(prefix + "-idle")
            for offset in [NSPoint.zero, NSPoint(x: 8, y: -9),
                           NSPoint(x: -15, y: 0), NSPoint(x: 15, y: 0),
                           NSPoint(x: 0, y: -15), NSPoint(x: 0, y: 15),
                           NSPoint(x: -15, y: -15), NSPoint(x: 15, y: -15),
                           NSPoint(x: -15, y: 15), NSPoint(x: 15, y: 15)] {
                store.ai.drafts[owner] = "button hit fixture"
                try await AIChatPageSelfCheck.waitFor(AIChatPageSelfCheck.find(host)!,
                    "!document.getElementById('send').hidden && !document.getElementById('send').disabled && document.getElementById('stop').hidden && document.getElementById('composer').textContent==='button hit fixture'")
                host.layoutSubtreeIfNeeded()
                let rect = try await frame("发送")
                precondition(abs(rect.width - 34) < 1 && abs(rect.height - 34) < 1,
                             "Send accessibility frame must cover the complete button label")
                let count = store.ai.sessions[owner]?.messages.count ?? 0
                let point = window.convertPoint(fromScreen: NSPoint(x: rect.midX + offset.x, y: rect.midY + offset.y))
                let web = AIChatPageSelfCheck.find(host)!
                let local = web.convert(point, from: nil)
                let target = try await web.callAsyncJavaScript("""
                    window.composerHitEvents=[];
                    for(const type of ['mousedown','mouseup','click'])document.addEventListener(type,e=>{
                        composerHitEvents.push({type,target:e.target.id,trusted:e.isTrusted});
                    },{once:true});
                    return document.elementFromPoint(x,y)?.closest('button')?.id;
                    """, arguments: ["x": local.x, "y": web.isFlipped ? local.y : web.bounds.height-local.y],
                    in: nil, contentWorld: .defaultClient) as? String
                guard target == "send" else { throw PerchError("Send edge hits \(target ?? "nothing") at \(offset)") }
                NSApp.sendEvent(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!)
                try await Task.sleep(nanoseconds: 40_000_000)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
                    try await Task.sleep(nanoseconds: 40_000_000)
                }
                do {
                    try await wait {
                        (store.ai.sessions[owner]?.messages.count ?? 0) > count && store.ai.drafts[owner] == ""
                    }
                } catch {
                    let events = try? await web.callAsyncJavaScript("return JSON.stringify({events:composerHitEvents,disabled:document.getElementById('send').disabled,draft:document.getElementById('composer').textContent})",
                        arguments: [:], in: nil, contentWorld: .defaultClient)
                    throw PerchError("\(prefix) send click missed at \(offset): \(error.localizedDescription), events=\(events ?? "")")
                }
                try await wait { store.ai.sessions[owner]?.requestID == nil }
            }
            print("PASS: \(prefix) send button accepts center, arrow edge, four sides and four corners")
            store.ai.drafts[owner] = "native queue start fixture"
            precondition(store.ai.send(store.ai.drafts[owner]!, tab: owner, browser: nil, usePage: false))
            store.ai.drafts[owner] = ""
            try await AIChatPageSelfCheck.waitFor(AIChatPageSelfCheck.find(host)!,
                "!document.getElementById('stop').hidden && document.getElementById('send').hidden")
            for _ in 0..<12 {
                try await Task.sleep(nanoseconds: 20_000_000)
                host.layoutSubtreeIfNeeded()
                let after = try await frames(labels)
                for (a, b) in zip(before, after) {
                    precondition(abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 &&
                                 abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1,
                                 "Starting generation must not move or resize the composer controls: \(a) -> \(b)")
                }
                let stop = try await frame("停止生成")
                precondition(abs(send.midX - stop.midX) < 1 && abs(send.midY - stop.midY) < 1,
                             "Send and stop must occupy the same position")
            }
            try snapshot(prefix + "-busy")
            try await wait { store.ai.sessions[owner]?.requestID == nil }
            try await AIChatPageSelfCheck.waitFor(AIChatPageSelfCheck.find(host)!,
                "!document.getElementById('send').hidden && document.getElementById('stop').hidden")
            host.layoutSubtreeIfNeeded()
            for (a, b) in zip(before, try await frames(labels)) {
                precondition(abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1)
            }
            print("PASS: \(prefix) composer control frames remain stable before, during rotation and after generation")
        }
        config.nativeSearch = .standard
        precondition(store.ai.save(config))
    }

    static func chatUI(config: AIConfiguration) async throws {
        let suite = "dev.perch.ai.chat-ui.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        let restoredWeb = Tab(title: "Web fixture", address: "about:blank")
        let duplicateChats = [Tab(title: "Chat", address: "", chatOwner: UUID()),
                              Tab(title: "Chat", address: "", chatOwner: UUID())]
        defaults.set(try JSONEncoder().encode([restoredWeb] + duplicateChats), forKey: "tabs")
        defaults.set(duplicateChats[1].id.uuidString, forKey: "selectedTab")
        defaults.removeObject(forKey: "fullChatOwner")
        let restoredStore = Store(defaults: defaults)
        guard restoredStore.tabs.filter(\.isChat).map(\.id) == duplicateChats.map(\.id),
              restoredStore.fullChatOwner == duplicateChats[1].chatOwner else {
            throw PerchError("Legacy Chat tabs lost their identities or selected conversation during migration")
        }
        precondition(restoredStore.selected == duplicateChats[1].id)
        precondition(restoredStore.chatHistoryVisible, "Restoring Chat must open its history sidebar")
        let originalID = restoredStore.selected
        restoredStore.chatHistoryVisible = false
        restoredStore.selected = restoredWeb.id
        restoredStore.activate(originalID!)
        precondition(!restoredStore.chatHistoryVisible, "Switching Chat tabs must retain its history sidebar state")
        restoredStore.chatHistoryVisible = false
        restoredStore.openChat(owner: UUID())
        precondition(!restoredStore.chatHistoryVisible, "Changing conversations must retain its history sidebar state")
        restoredStore.openChat(owner: UUID())
        precondition(restoredStore.selected == originalID && restoredStore.tabs.count == 3)
        restoredStore.close(originalID!)
        restoredStore.openChat(owner: UUID())
        let reopenedID = restoredStore.selected
        restoredStore.reopen()
        precondition(restoredStore.tabs.filter(\.isChat).count == 3 && restoredStore.selected != reopenedID)
        let sharedOwner = restoredStore.chatOwner
        for tab in restoredStore.tabs.filter(\.isChat) {
            restoredStore.activate(tab.id)
            precondition(restoredStore.chatOwner == sharedOwner)
        }
        print("PASS: multiple Chat tabs survive legacy restore/reopen and share owner and sidebar state")
        let legacyDraftOwner = UUID(), blankDraftOwner = UUID()
        restoredStore.ai.drafts[legacyDraftOwner] = "Recovered legacy draft"
        restoredStore.ai.drafts[blankDraftOwner] = "Independent blank draft"
        restoredStore.ai.recoverLegacyChatDrafts([legacyDraftOwner])
        let recovered = restoredStore.ai.sessions[legacyDraftOwner]!
        precondition(!restoredStore.ai.activeConversations.contains { $0.id == recovered.id },
                     "A legacy draft-only Chat must remain hidden from history")
        restoredStore.ai.seedPreview()
        let entry = restoredStore.ai.activeConversations.first { $0.messages.first?.text == "整理下一周的计划" }!
        restoredStore.openChat(owner: blankDraftOwner)
        restoredStore.openChat(conversation: entry.id)
        precondition(restoredStore.chatOwner != blankDraftOwner && restoredStore.ai.drafts[restoredStore.chatOwner] == nil &&
                     restoredStore.ai.drafts[blankDraftOwner] == "Independent blank draft")
        restoredStore.openChat(conversation: recovered.id)
        precondition(restoredStore.chatOwner == legacyDraftOwner && restoredStore.ai.drafts[legacyDraftOwner] == "Recovered legacy draft")
        print("PASS: migrated draft-only Chat remains accessible and opening history does not inherit another draft")
        precondition(store.ai.save(config, key: "synthetic-key"))
        let legacySettings = try JSONDecoder().decode(BrowserSettings.self, from: Data("{}".utf8))
        precondition(!legacySettings.aiSendWithCommand)
        var shortcutSettings = legacySettings
        shortcutSettings.aiSendWithCommand = true
        let restoredShortcutSettings = try JSONDecoder().decode(BrowserSettings.self, from: JSONEncoder().encode(shortcutSettings))
        precondition(restoredShortcutSettings.aiSendWithCommand)
        let firstPage = Tab(title: "First page", address: "https://example.com/first")
        let secondPage = Tab(title: "Second page", address: "https://example.com/second")
        store.tabs = [firstPage, secondPage]; store.selected = firstPage.id
        store.aiVisible = true
        precondition(store.ai.draftReferences[firstPage.id] == [firstPage.id])
        store.ai.drafts[firstPage.id] = "unfinished question"
        store.selected = secondPage.id
        precondition(!store.aiVisible)
        store.aiVisible = true
        precondition(store.ai.draftReferences[secondPage.id] == [secondPage.id])
        store.selected = firstPage.id
        precondition(store.aiVisible && store.ai.drafts[firstPage.id] == "unfinished question")
        store.aiVisible = false; store.selected = secondPage.id
        precondition(store.aiVisible)
        store.selected = firstPage.id; store.aiVisible = true; store.newChat()
        precondition(store.ai.draftReferences[firstPage.id] == [firstPage.id])
        let sidebarRecord = AISession(messages: [AIMessage(role: "user", text: "sidebar")], origin: .web,
                                      webPageURLs: [URL(string: firstPage.address)!])
        let referencedRecord = AISession(messages: [AIMessage(role: "user", text: "chat reference",
                                        references: [AIPageReference(title: "First", url: URL(string: firstPage.address))])], origin: .chat)
        let unrelatedRecord = AISession(messages: [AIMessage(role: "user", text: "unrelated")], origin: .web,
                                        webPageURLs: [URL(string: secondPage.address)!])
        let archivedRecord = AISession(messages: [AIMessage(role: "user", text: "archived")], isArchived: true,
                                       webPageURLs: [URL(string: firstPage.address)!])
        let legacyRecord = AISession(messages: [AIMessage(role: "user", text: "legacy", sourceURL: URL(string: firstPage.address))])
        let historyDirectory = URL(fileURLWithPath: "/tmp").appendingPathComponent("perch-page-history-\(UUID())")
        try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: historyDirectory) }
        let records = [sidebarRecord, referencedRecord, unrelatedRecord, archivedRecord, legacyRecord]
        let historyArchive = AIConversationArchive(conversations: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }), tabs: [:])
        try JSONEncoder().encode(historyArchive).write(to: historyDirectory.appendingPathComponent("conversations.json"))
        let historyController = AIController(defaults: defaults, conversationDirectory: historyDirectory)
        precondition(Set(historyController.conversations(for: URL(string: firstPage.address + "?secret=ignored#fragment")).map(\.id)) ==
                     Set([sidebarRecord.id, referencedRecord.id, legacyRecord.id]))
        let matchingHistory = Set([sidebarRecord.id, referencedRecord.id, legacyRecord.id])
        for address in [firstPage.address, "https://EXAMPLE.COM/first?different=query#new-fragment"] {
            precondition(Set(historyController.conversations(for: URL(string: address)).map(\.id)) == matchingHistory)
        }
        precondition(historyController.conversations(for: URL(string: "https://example.com/first/other-conversation")).isEmpty)
        let reloadedHistory = AIController(defaults: defaults, conversationDirectory: historyDirectory)
        precondition(Set(reloadedHistory.conversations(for: URL(string: firstPage.address)).map(\.id)) == matchingHistory)
        precondition(Set(reloadedHistory.conversations(for: URL(string: secondPage.address)).map(\.id)) == Set([unrelatedRecord.id]))
        let roundTrip = try JSONDecoder().decode(AISession.self, from: JSONEncoder().encode(sidebarRecord))
        precondition(roundTrip.webPageURLs == sidebarRecord.webPageURLs && roundTrip.readingPosition == nil)
        let persistedStore = Store(defaults: defaults)
        precondition(persistedStore.tabs.first { $0.id == firstPage.id }?.aiSidebarOpen == true)
        precondition(persistedStore.tabs.first { $0.id == secondPage.id }?.aiSidebarOpen == true)
        store.ai.drafts = [:]; store.ai.draftReferences = [:]
        store.selected = nil
        print("PASS: per-tab sidebar state, current-page reference, filtered history and legacy settings migration")
        try await AIChatPageSelfCheck.run(baseURL: config.baseURL.replacingOccurrences(of: "/v1", with: ""))
        store.tabs = [Tab(title: "First fixture", address: "about:blank"), Tab(title: "Second fixture", address: "about:blank")]
        let window = Panel(contentRect: NSRect(x: 120, y: 200, width: 1000, height: 650),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        window.contentView = root; window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(nanoseconds: 100_000_000)
        precondition(AIChatPageSelfCheck.find(root) == nil, "Closed AI sidebar must not construct a hidden composer")
        root.layoutSubtreeIfNeeded()
        let closedX = root.bounds.maxX
        store.aiVisible = true
        try await wait { AIChatPageSelfCheck.find(root) != nil }
        let sideInput = AIChatPageSelfCheck.find(root)!
        try await wait {
            root.layoutSubtreeIfNeeded()
            return closedX - sideInput.convert(sideInput.bounds, to: root).minX > 250
        }
        store.aiVisible = false
        try await wait { AIChatPageSelfCheck.find(root) == nil && sideInput.window == nil }
        print("PASS: native right sidebar opens and removes its composer when closed")
        store.ai.drafts[AIController.homeID] = "Continue here"
        store.openChat(owner: AIController.homeID)
        window.contentView = NSHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        let fullInput = try await AIChatPageSelfCheck.ready(window)
        let fixture = HomePageFixture(store: store, panel: window)
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').textContent==='Continue here'")
        precondition(store.chatOwner == AIController.homeID)
        func composers(in view: NSView) -> Int {
            (view is AIChatWebView ? 1 : 0) + view.subviews.reduce(0) { $0 + composers(in: $1) }
        }
        precondition(composers(in: window.contentView!) == 1, "Full Chat must not construct a duplicate hidden composer")
        precondition(store.ai.searchRoute(for: store.chatOwner) == .off)
        func addressFields(in view: NSView) -> Int {
            let current = (view as? NSTextField)?.delegate is AddressTextField.Coordinator ? 1 : 0
            return current + view.subviews.reduce(0) { $0 + addressFields(in: $1) }
        }
        precondition(addressFields(in: window.contentView!) == 1, "Full Chat must expose its address row")
        if let directory = ProcessInfo.processInfo.environment["PERCH_LAYOUT_EVIDENCE"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let root = window.contentView!
            root.layoutSubtreeIfNeeded()
            if let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("chat.png"))
            }
        }
        let historyRoot = window.contentView!
        historyRoot.layoutSubtreeIfNeeded()
        precondition(store.chatHistoryVisible, "Entering full Chat must show history by default")
        let globe = try await AIChatPageSelfCheck.frame("联网搜索", web: fullInput)
        let modelPicker = try await AIChatPageSelfCheck.frame("选择模型", web: fullInput)
        precondition(!globe.intersects(modelPicker),
                     "Search menu must not overlap the model picker")
        print("PASS: labeled HTML search and model controls do not overlap")
        let expandedInputX = fullInput.convert(fullInput.bounds, to: historyRoot).minX
        store.chatHistoryVisible = false
        try await wait {
            historyRoot.layoutSubtreeIfNeeded()
            return !store.chatHistoryVisible && abs(fullInput.convert(fullInput.bounds, to: historyRoot).minX - (expandedInputX - 201)) < 2
        }
        store.chatHistoryVisible = true
        do {
            try await wait {
                historyRoot.layoutSubtreeIfNeeded()
                return store.chatHistoryVisible && abs(fullInput.convert(fullInput.bounds, to: historyRoot).minX - expandedInputX) < 2
            }
        } catch {
            throw PerchError("Reopening history failed: visible=\(store.chatHistoryVisible), inputX=\(fullInput.convert(fullInput.bounds, to: historyRoot).minX), expected=\(expandedInputX)")
        }
        print("PASS: Chat history collapses and restores the composer layout")
        func historyResizeHandle(in view: NSView) -> SidebarResizeHandle.ResizeView? {
            if let handle = view as? SidebarResizeHandle.ResizeView { return handle }
            return view.subviews.compactMap { historyResizeHandle(in: $0) }.max {
                $0.convert($0.bounds, to: historyRoot).midX < $1.convert($1.bounds, to: historyRoot).midX
            }
        }
        try await wait { historyResizeHandle(in: historyRoot) != nil }
        let historyHandle = historyResizeHandle(in: historyRoot)!
        precondition(abs(historyHandle.bounds.width - 7) < 0.5)
        for y in [CGFloat(2), historyHandle.bounds.midY, historyHandle.bounds.height - 2] {
            let point = historyHandle.convert(NSPoint(x: historyHandle.bounds.midX, y: y), to: historyRoot.superview)
            precondition(historyRoot.hitTest(point) === historyHandle, "History divider must receive events across its full height")
        }
        func dragHistory(_ delta: CGFloat) {
            let handle = historyResizeHandle(in: historyRoot)!
            let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x + delta, y: start.y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!,
                    atStart: false)
            }
            handle.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: start, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        dragHistory(80)
        do {
            try await wait {
                historyRoot.layoutSubtreeIfNeeded()
                return abs(defaults.double(forKey: "chatHistoryWidth") - 320) < 1
                    && abs(fullInput.convert(fullInput.bounds, to: historyRoot).minX - expandedInputX - 80) < 2
            }
        } catch {
            throw PerchError("Dragging history failed: width=\(defaults.double(forKey: "chatHistoryWidth")), inputX=\(fullInput.convert(fullInput.bounds, to: historyRoot).minX), expected=\(expandedInputX + 80)")
        }
        print("PASS: native history drag saves 320pt width")
        store.chatHistoryVisible = false
        do {
            try await wait {
                historyRoot.layoutSubtreeIfNeeded()
                return !store.chatHistoryVisible && abs(fullInput.convert(fullInput.bounds, to: historyRoot).minX - (expandedInputX - 201)) < 2
            }
        } catch {
            throw PerchError("Collapsing resized history failed: visible=\(store.chatHistoryVisible), inputX=\(fullInput.convert(fullInput.bounds, to: historyRoot).minX), expected=\(expandedInputX - 201)")
        }
        store.chatHistoryVisible = true
        do {
            try await wait {
                historyRoot.layoutSubtreeIfNeeded()
                return store.chatHistoryVisible && abs(fullInput.convert(fullInput.bounds, to: historyRoot).minX - expandedInputX - 80) < 2
            }
        } catch {
            throw PerchError("Restoring resized history failed: visible=\(store.chatHistoryVisible), width=\(defaults.double(forKey: "chatHistoryWidth")), inputX=\(fullInput.convert(fullInput.bounds, to: historyRoot).minX), expected=\(expandedInputX + 80)")
        }
        print("PASS: resized history width survives collapse and reopen")
        dragHistory(10000)
        try await wait { abs(defaults.double(forKey: "chatHistoryWidth") - 360) < 1 }
        print("PASS: history maximum width")
        dragHistory(-10000)
        try await wait { abs(defaults.double(forKey: "chatHistoryWidth") - 180) < 1 }
        print("PASS: history minimum width")
        dragHistory(60)
        try await wait {
            historyRoot.layoutSubtreeIfNeeded()
            return abs(fullInput.convert(fullInput.bounds, to: historyRoot).minX - expandedInputX) < 2
        }
        store.chatHistoryVisible = false
        store.ai.drafts[store.chatOwner] = ""
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').matches(':empty')")
        try await fixture.click("#composer", web: fullInput)
        let nativeInput = window.firstResponder as! NSTextInputClient
        nativeInput.setMarkedText("a", selectedRange: NSRange(location: 1, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
        try await AIChatPageSelfCheck.waitFor(fullInput, "!document.getElementById('composer').matches(':empty')")
        guard store.ai.drafts[store.chatOwner]?.isEmpty == true else { throw PerchError("First IME letter prematurely changed the draft") }
        store.ai.draftFiles[store.chatOwner] = []
        try await Task.sleep(nanoseconds: 150_000_000)
        try await AIChatPageSelfCheck.check(fullInput, "document.getElementById('composer').textContent==='a'", "刷新丢失未提交的组合输入")
        nativeInput.setMarkedText("adai", selectedRange: NSRange(location: 4, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
        try await AIChatPageSelfCheck.check(fullInput, "!document.getElementById('composer').matches(':empty')", "组合输入期间显示占位符")
        nativeInput.insertText("阿黛", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait { store.ai.drafts[store.chatOwner] == "阿黛" }
        try await AIChatPageSelfCheck.type("", fixture: fixture, web: fullInput)
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').matches(':empty')")
        nativeInput.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
        nativeInput.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
        nativeInput.unmarkText()
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').matches(':empty')")
        print("PASS: placeholder hides on the first IME letter, survives redraw, and returns after deletion or composition cancellation")
        store.ai.seedPreview()
        store.ai.saveConversations()
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.querySelectorAll('.message').length===2 && document.getElementById('scroll').scrollTop>50")
        let editOwner = store.chatOwner
        let editMessage = store.ai.sessions[editOwner]!.messages[0]
        let preservedIDs = store.ai.sessions[editOwner]!.messages.map(\.id)
        let priorDraft = store.ai.drafts[editOwner]
        _ = store.ai.editMessage(editMessage.id, tab: editOwner)
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').textContent===text && document.getElementById('scroll').scrollTop<30",
                                            arguments: ["text": editMessage.text])
        try await fixture.click("#composer", web: fullInput)
        try await fixture.key(53, "\u{1b}")
        try await wait { store.ai.pendingEdits[editOwner] == nil && store.ai.drafts[editOwner] == priorDraft }
        precondition(store.ai.sessions[editOwner]!.messages.map(\.id) == preservedIDs)
        _ = store.ai.editMessage(editMessage.id, tab: editOwner, fork: true)
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').textContent===text", arguments: ["text": editMessage.text])
        precondition(store.ai.pendingEdits[editOwner]?.fork == true && store.ai.sessions[editOwner]!.messages.map(\.id) == preservedIDs)
        try await fixture.click("#composer", web: fullInput)
        try await fixture.key(53, "\u{1b}")
        try await wait { store.ai.pendingEdits[editOwner] == nil && store.ai.drafts[editOwner] == priorDraft }
        func historyTables(in view: NSView) -> [AIHistoryTable] {
            (view as? AIHistoryTable).map { [$0] } ?? view.subviews.flatMap { historyTables(in: $0) }
        }
        store.chatHistoryVisible = true
        try await wait {
            Set(historyTables(in: historyRoot).first?.conversationIDs.compactMap { $0 } ?? []) ==
                Set(store.ai.activeConversations.map(\.id))
        }
        let table = historyTables(in: historyRoot).first!
        func chatHeader() -> Int {
            table.rowIdentities.firstIndex(of: "chat:header")!
        }
        table.scrollRowToVisible(chatHeader())
        let originalHistoryIDs = table.conversationIDs
        let chatGroupCell = table.view(atColumn: 0, row: chatHeader(), makeIfNecessary: true) as! AIHistoryCell
        let initialArrows = chatGroupCell.disclosure?.layer?.sublayers ?? []
        let initialArrowOpacity = initialArrows.map(\.opacity)
        guard initialArrows.count == 2,
              initialArrows.allSatisfy({ ($0.mask as? CAShapeLayer)?.path != nil }),
              Set(initialArrowOpacity) == [0, 1] else { throw PerchError("History group chevron missing") }
        table.choose(chatHeader(), modifiers: [])
        guard table.conversationIDs == originalHistoryIDs,
              table.numberOfRows == table.conversationIDs.count else {
            throw PerchError("History collapse must retain its rows until the height transition finishes")
        }
        guard table.view(atColumn: 0, row: chatHeader(), makeIfNecessary: true) === chatGroupCell else {
            throw PerchError("History collapse replaced its header")
        }
        // Reverse while the native row transition is still running.
        table.choose(chatHeader(), modifiers: [])
        table.choose(chatHeader(), modifiers: [])
        table.choose(chatHeader(), modifiers: [])
        try await Task.sleep(nanoseconds: 300_000_000)
        guard table.conversationIDs == originalHistoryIDs, table.numberOfRows == originalHistoryIDs.count else {
            throw PerchError("History reversal rows: \(table.conversationIDs), count=\(table.numberOfRows)")
        }
        guard chatGroupCell.disclosure?.layer?.sublayers?.map(\.opacity) == initialArrowOpacity else {
            throw PerchError("History reversal chevron rotation")
        }
        let headerLabel = chatGroupCell.subviews.compactMap { $0 as? NSTextField }.first!
        guard abs(chatGroupCell.disclosure!.frame.midY - headerLabel.frame.midY) < 1 else {
            throw PerchError("History chevron must remain beside its title")
        }
        print("PASS: history group chevrons, collapse/reopen and rapid reversal preserve both groups and conversation")
        let conversationRows = table.conversationIDs.indices.filter { table.conversationIDs[$0] != nil }
        let selectionIDs = Array(conversationRows.prefix(2).compactMap { table.conversationIDs[$0] })
        let firstHoverRow = table.rowView(atRow: conversationRows[0], makeIfNecessary: true) as! AIHistoryRow
        let nextHoverRow = table.rowView(atRow: conversationRows[1], makeIfNecessary: true) as! AIHistoryRow
        let hoverMove = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
        firstHoverRow.setHovered(false, animated: false)
        nextHoverRow.setHovered(false, animated: false)
        let firstHoverCell = table.view(atColumn: 0, row: conversationRows[0], makeIfNecessary: true) as! AIHistoryCell
        firstHoverRow.mouseEntered(with: hoverMove)
        precondition(firstHoverRow.hovered && firstHoverCell.archiveButton!.isEnabled)
        firstHoverRow.mouseExited(with: hoverMove)
        nextHoverRow.mouseEntered(with: hoverMove)
        precondition(!firstHoverRow.hovered && nextHoverRow.hovered && !firstHoverCell.archiveButton!.isEnabled)
        try await Task.sleep(nanoseconds: 220_000_000)
        precondition(firstHoverCell.archiveButton!.alphaValue == 0)
        nextHoverRow.mouseExited(with: hoverMove)
        print("PASS: history hover follows rows and archive fade-out immediately disables its click target")
        let exportID = selectionIDs[0]
        guard let exportRow = table.conversationIDs.firstIndex(of: exportID),
              let exportedSession = store.ai.recentConversations.first(where: { $0.id == exportID }) else {
            throw PerchError("History export fixture missing")
        }
        table.deselectAll(nil)
        let exportPoint = table.convert(NSPoint(x: 20, y: table.rect(ofRow: exportRow).midY), to: nil)
        let exportEvent = NSEvent.mouseEvent(with: .rightMouseDown, location: exportPoint, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
        guard let exportMenu = table.menu(for: exportEvent),
              let exportItem = exportMenu.items.first(where: { $0.title == "导出为 Markdown" }) else {
            throw PerchError("History right click must offer Markdown export")
        }
        let exportOwner = store.chatOwner, exportDraft = store.ai.drafts[exportOwner]
        precondition(NSApp.sendAction(exportItem.action!, to: exportItem.target, from: exportItem))
        try await wait { window.attachedSheet is NSSavePanel }
        let exportPanel = window.attachedSheet as! NSSavePanel
        let exportName = exportedSession.title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n\r")).joined(separator: "-")
        precondition(exportPanel.nameFieldStringValue == (exportName.isEmpty ? "Chat" : exportName) + ".md")
        exportPanel.cancel(nil)
        try await wait { window.attachedSheet == nil }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await wait { window.isKeyWindow }
        precondition(store.chatOwner == exportOwner && store.ai.drafts[exportOwner] == exportDraft)
        print("PASS: history right click exports the targeted conversation without switching owners or changing drafts")
        table.deselectAll(nil)
        // Native mouseDown handles Control before AppKit can turn it into a context click.
        for id in selectionIDs {
            guard let row = table.conversationIDs.firstIndex(of: id) else { throw PerchError("History selection fixture disappeared") }
            let point = table.convert(NSPoint(x: 20, y: table.rect(ofRow: row).midY), to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: .control,
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 1, clickCount: 1, pressure: 1)!
            table.mouseDown(with: event)
        }
        guard table.selectedRowIndexes.count == 2 && store.chatOwner == editOwner else {
            throw PerchError("History Ctrl selection: expected 2 rows without changing owner, got \(table.selectedRowIndexes), ownerUnchanged=\(store.chatOwner == editOwner)")
        }
        guard let menuRow = table.conversationIDs.firstIndex(of: selectionIDs[0]),
              let menu = table.contextMenu(at: menuRow) else { throw PerchError("History context menu missing") }
        precondition(menu.items.last?.title == "归档 2 个会话" && table.selectedRowIndexes.count == 2)
        let copy = menu.items.first { $0.title == "复制会话" }!
        let chatTabBeforeFork = store.selected
        let tabsBeforeFork = store.tabs.count
        let conversationsBeforeFork = store.ai.recentConversations.count
        _ = copy.target?.perform(copy.action!)
        try await wait { store.ai.recentConversations.count == conversationsBeforeFork + 1 && store.chatOwner != editOwner }
        try await wait { Set(table.conversationIDs.compactMap { $0 }) == Set(store.ai.activeConversations.map(\.id)) }
        precondition(store.selected == chatTabBeforeFork && store.tabs.count == tabsBeforeFork &&
                     store.tabs.filter(\.isChat).count == 1)
        let forkOwner = store.chatOwner
        precondition(store.ai.sessions[editOwner]!.messages.map(\.id) == preservedIDs)
        let allRows = table.conversationIDs.indices.filter { table.conversationIDs[$0] != nil }
        table.deselectAll(nil)
        table.choose(allRows.first!, modifiers: .control)
        table.choose(allRows[1], modifiers: .shift)
        precondition(table.selectedRowIndexes.count == 2)
        let deleteMenu = table.contextMenu(at: allRows[1])!
        let selectedIDs = Set(table.selectedRowIndexes.compactMap { table.conversationIDs[$0] })
        let remove = deleteMenu.items.last!
        _ = remove.target?.perform(remove.action!)
        try await wait { selectedIDs.allSatisfy { store.ai.conversations[$0]?.isArchived == true } }
        precondition(store.ai.activeConversations.allSatisfy { !selectedIDs.contains($0.id) })
        let archiveController = AIHistoryList(conversations: store.ai.archivedConversations, active: UUID(), open: { _ in },
                                            delete: { store.ai.deleteConversations($0) }, fork: { _ in }, archived: true,
                                            restore: { store.ai.restoreConversations($0) }).makeCoordinator()
        let archiveTable = AIHistoryTable()
        archiveController.table = archiveTable; archiveTable.dataSource = archiveController; archiveTable.delegate = archiveController
        archiveTable.makeMenu = { archiveController.menu($0) }; archiveController.refresh()
        let archiveRow = archiveTable.conversationIDs.firstIndex(where: { $0 != nil })!
        let archivedMenu = archiveTable.contextMenu(at: archiveRow)!
        precondition(archivedMenu.items.last?.title == "彻底删除会话")
        let restoreItem = archivedMenu.items.first { $0.title == "恢复对话" }!
        _ = restoreItem.target?.perform(restoreItem.action!)
        precondition(store.ai.archivedConversations.count == selectedIDs.count - 1)
        store.ai.deleteConversations(Set(store.ai.archivedConversations.map(\.id)))
        precondition(store.ai.archivedConversations.isEmpty)
        precondition(store.ai.sessions[editOwner]!.messages.map(\.id) == preservedIDs)
        try await wait { Set(table.conversationIDs.compactMap { $0 }) == Set(store.ai.activeConversations.map(\.id)) }
        table.scrollRowToVisible(chatHeader())
        (table.rowView(atRow: chatHeader(), makeIfNecessary: true) as? AIHistoryRow)?.setHovered(true, animated: false)
        let groupCell = table.view(atColumn: 0, row: chatHeader(), makeIfNecessary: true) as! AIHistoryCell
        let plus = groupCell.archiveButton!
        historyRoot.layoutSubtreeIfNeeded()
        groupCell.layoutSubtreeIfNeeded()
        precondition(groupCell.bounds.contains(plus.frame), "Chat group plus must fit completely inside its row")
        try await wait {
            historyRoot.layoutSubtreeIfNeeded()
            return table.visibleRect.contains(plus.convert(plus.bounds, to: table))
        }
        let plusPoint = plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: groupCell.superview)
        let plusHit = groupCell.hitTest(plusPoint)
        precondition(plusHit === plus,
                     "Chat group plus must receive the click")
        let tabCountBeforeNew = store.tabs.count
        let tabBeforeNew = store.selected
        func currentPlus() -> NSButton? {
            (table.rowView(atRow: chatHeader(), makeIfNecessary: true) as? AIHistoryRow)?.setHovered(true, animated: false)
            return (table.view(atColumn: 0, row: chatHeader(), makeIfNecessary: true) as? AIHistoryCell)?.archiveButton
        }
        func clickPlus() async throws {
            table.scrollRowToVisible(chatHeader())
            try await wait {
                historyRoot.layoutSubtreeIfNeeded()
                guard let button = currentPlus() else { return false }
                return button.window === window && !button.isHidden && button.isEnabled &&
                    table.visibleRect.contains(button.convert(button.bounds, to: table))
            }
            let button = currentPlus()!, group = button.superview!
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: group.superview)
            let root = window.contentView!
            let location = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let rootPoint = root.superview?.convert(location, from: nil) ?? location
            guard group.hitTest(point) === button,
                  root.hitTest(rootPoint) === button else {
                throw PerchError("Chat plus missed its hit region: enabled=\(button.isEnabled), hidden=\(button.isHidden), hit=\(String(describing: root.hitTest(rootPoint))), point=\(rootPoint), frame=\(button.convert(button.bounds, to: nil))")
            }
            button.performClick(nil)
        }
        try await clickPlus()
        try await wait { store.ai.sessions[store.chatOwner]?.messages.isEmpty == true }
        var newOwner = store.chatOwner
        precondition(newOwner != forkOwner && store.tabs.count == tabCountBeforeNew && store.selected == tabBeforeNew)
        precondition((store.ai.drafts[newOwner] ?? "").isEmpty && store.ai.pendingEdits[newOwner] == nil)
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.activeElement.id==='composer' && document.getElementById('composer').textContent===''", timeout: 8)
        try await AIChatPageSelfCheck.type("加号未发送的草稿 🙂", fixture: fixture, web: fullInput)
        try await wait { store.ai.drafts[newOwner] == "加号未发送的草稿 🙂" }
        let draftFile = AIAttachment(name: "unsent.txt", data: Data("FILE-4729".utf8), text: "FILE-4729", mime: nil)
        store.ai.draftFiles[newOwner] = [draftFile]
        var pickerConfiguration = config
        pickerConfiguration.models = ["fixture", "alternate"]
        precondition(store.ai.save(pickerConfiguration))
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: fullInput)
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='model']", web: fullInput)
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.querySelectorAll('#model-list button').length===2")
        try await AIChatPageSelfCheck.clickDOM("#model-list button", label: "alternate", web: fullInput)
        try await wait { store.ai.model(for: newOwner) == "alternate" }
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('models').dataset.pane==='root' && !document.getElementById('models').hidden")
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: fullInput)
        store.openChat(owner: editOwner)
        try await wait {
            Set(table.selectedRowIndexes.compactMap { table.conversationIDs[$0] }) == [store.ai.sessions[editOwner]!.id]
        }
        try await clickPlus()
        try await wait { store.chatOwner == newOwner }
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').textContent==='加号未发送的草稿 🙂'")
        precondition(store.ai.draftFiles[newOwner]?.first?.id == draftFile.id && store.ai.model(for: newOwner) == "alternate")
        try await clickPlus()
        precondition(store.chatOwner == newOwner && store.ai.drafts[newOwner] == "加号未发送的草稿 🙂")
        try await wait { !table.conversationIDs.contains(store.ai.sessions[newOwner]!.id) }
        precondition(!store.ai.activeConversations.contains { $0.id == store.ai.sessions[newOwner]!.id })
        print("PASS: native plus returns to the unsent draft with text, attachment and model selected through the picker")
        store.ai.selectModel("fixture", provider: config.id, tab: newOwner)
        try await fixture.click("#send", web: fullInput)
        try await wait { store.ai.sessions[newOwner]?.messages.isEmpty == false && store.ai.drafts[newOwner] == "" }
        try await wait { table.conversationIDs.contains(store.ai.sessions[newOwner]!.id) }
        try await wait { store.ai.sessions[newOwner]?.requestID == nil }
        precondition(store.ai.sessions[newOwner]?.error == nil && store.ai.sessions[newOwner]?.messages.last?.text.isEmpty == false)
        store.ai.selectModel("alternate", provider: config.id, tab: newOwner)
        try await clickPlus()
        let sentOwner = newOwner
        try await wait { store.chatOwner != sentOwner }
        newOwner = store.chatOwner
        precondition(store.ai.sessions[newOwner]?.messages.isEmpty == true && (store.ai.drafts[newOwner] ?? "").isEmpty)
        try await wait { !table.conversationIDs.contains(store.ai.sessions[newOwner]!.id) }
        precondition((store.ai.draftFiles[newOwner] ?? []).isEmpty && store.ai.model(for: newOwner) == "fixture")
        precondition(store.ai.model(for: sentOwner) == "alternate",
                     "The fresh chat and the sent conversation must retain independent model choices")
        print("PASS: accepted send consumes the new-chat draft; the next native plus starts a fresh draft")
        store.ai.drafts[sentOwner] = "新会话继续这份输入 🙂"
        store.ai.draftFiles[sentOwner] = [draftFile]
        let carriedPage = AIPageReference(title: "合成网页", url: URL(string: "https://draft.invalid/article"))
        let carriedQuote = AIQuote(messageID: nil, text: "合成网页选中文字", page: carriedPage)
        store.ai.draftClosedReferences[sentOwner] = [carriedPage]
        store.ai.draftQuotes[sentOwner] = carriedQuote
        store.openChat(owner: sentOwner)
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').textContent==='新会话继续这份输入 🙂'")
        let countBeforeReturn = store.ai.conversations.count
        try await clickPlus()
        let carriedOwner = store.chatOwner
        guard carriedOwner == newOwner && store.ai.conversations.count == countBeforeReturn else {
            throw PerchError("Draft return changed its owner or history: ownerMatches=\(carriedOwner == newOwner), stayedOnSource=\(carriedOwner == sentOwner), messages=\(store.ai.sessions[carriedOwner]?.messages.count ?? -1), group=\(table.rowIdentities.first ?? ""), count=\(store.ai.conversations.count), before=\(countBeforeReturn)")
        }
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').textContent===''")
        guard store.ai.sessions[carriedOwner]?.messages.isEmpty == true &&
                     store.ai.sessions[carriedOwner]?.requestID == nil &&
                     (store.ai.draftFiles[carriedOwner] ?? []).isEmpty &&
                     (store.ai.draftClosedReferences[carriedOwner] ?? []).isEmpty &&
                     store.ai.draftQuotes[carriedOwner] == nil else {
            throw PerchError("Draft return overwrote its content: messages=\(store.ai.sessions[carriedOwner]?.messages.count ?? -1), files=\(store.ai.draftFiles[carriedOwner]?.count ?? 0), pages=\(store.ai.draftClosedReferences[carriedOwner]?.count ?? 0), quote=\(store.ai.draftQuotes[carriedOwner] != nil)")
        }
        guard store.ai.drafts[sentOwner] == "新会话继续这份输入 🙂" &&
                     store.ai.draftFiles[sentOwner]?.first?.id == draftFile.id &&
                     store.ai.draftClosedReferences[sentOwner] == [carriedPage] &&
                     store.ai.draftQuotes[sentOwner] == carriedQuote &&
                     (store.ai.drafts[newOwner] ?? "").isEmpty else {
            throw PerchError("Draft return changed its source: textMatches=\(store.ai.drafts[sentOwner] == "新会话继续这份输入 🙂"), fileMatches=\(store.ai.draftFiles[sentOwner]?.first?.id == draftFile.id), pagesMatch=\(store.ai.draftClosedReferences[sentOwner] == [carriedPage]), quoteMatches=\(store.ai.draftQuotes[sentOwner] == carriedQuote)")
        }
        try await clickPlus()
        guard store.chatOwner == carriedOwner && store.ai.conversations.count == countBeforeReturn else {
            throw PerchError("Repeated draft return added another conversation")
        }
        print("PASS: native new-chat button returns to the existing draft without replacing either draft or duplicating history")
        precondition(store.ai.sessions[editOwner]!.messages.map(\.id) == preservedIDs)
        let hoverRow = table.conversationIDs.firstIndex { $0 == store.ai.sessions[editOwner]?.id }!
        let hoverCell = table.view(atColumn: 0, row: hoverRow, makeIfNecessary: true) as! AIHistoryCell
        hoverCell.layoutSubtreeIfNeeded()
        let hoveredID = table.conversationIDs[hoverRow]!
        let hoverEvent = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
        let hoverRowView = table.rowView(atRow: hoverRow, makeIfNecessary: true) as! AIHistoryRow
        hoverRowView.mouseEntered(with: hoverEvent)
        try await Task.sleep(nanoseconds: 220_000_000)
        precondition(hoverCell.archiveButton?.alphaValue == 1 && hoverCell.archiveButton?.isEnabled == true)
        let archiveButton = hoverCell.archiveButton!
        table.scrollRowToVisible(hoverRow)
        try await wait {
            historyRoot.layoutSubtreeIfNeeded()
            return table.visibleRect.contains(archiveButton.convert(archiveButton.bounds, to: table))
        }
        let archivePoint = archiveButton.convert(NSPoint(x: archiveButton.bounds.midX, y: archiveButton.bounds.midY), to: hoverCell.superview)
        let archiveHit = hoverCell.hitTest(archivePoint)
        precondition(archiveHit === archiveButton)
        hoverCell.archiveButton!.performClick(nil)
        try await wait { store.ai.conversations[hoveredID]?.isArchived == true }
        precondition(store.selected == tabBeforeNew && store.chatOwner == carriedOwner, "Hover archive must not activate a conversation")
        store.ai.restoreConversations([hoveredID])
        store.openChat(owner: editOwner)
        store.chatHistoryVisible = false
        let closedPage = Tab(title: "Reopen fixture", address: "https://reopen.invalid/article")
        store.tabs.append(closedPage)
        store.ai.draftReferences[editOwner] = [closedPage.id]
        store.close(closedPage.id)
        precondition(store.ai.draftClosedReferences[editOwner]?.last?.title == "Reopen fixture")
        let closedReference = store.ai.draftClosedReferences[editOwner]!.last!
        precondition(store.referenceBrowser(closedPage.id) == nil && !store.loadedReferencePages.contains(where: closedReference.matches))
        precondition(forkOwner != editOwner)
        print("PASS: rewind/Fork preview and native Esc, Ctrl/Shift selection, same-tab new conversation, contained plus, hover archive and closed reference remains unavailable")
        // Long-answer native wheel coverage runs in readingUI below against this same page.
        var queueConfig = config
        queueConfig.baseURL = config.baseURL.replacingOccurrences(of: "/v1", with: "/slow")
        precondition(store.ai.save(queueConfig, key: "synthetic-key"))
        let queueOwner = store.chatOwner
        store.ai.cancelEditing(queueOwner)
        store.ai.draftReferences[queueOwner] = []; store.ai.draftClosedReferences[queueOwner] = []
        store.ai.draftFiles[queueOwner] = []
        store.ai.drafts[queueOwner] = ""
        precondition(store.ai.send("native queue start fixture", tab: queueOwner, browser: nil, usePage: false))
        try await wait { store.ai.sessions[queueOwner]?.messages.last?.text.isEmpty == false }
        try await AIChatPageSelfCheck.type("queued fixture native", fixture: fixture, web: fullInput)
        try await fixture.key(36, "\r")
        try await wait { store.ai.queuedMessages[queueOwner]?.count == 1 && store.ai.drafts[queueOwner]?.isEmpty == true }
        try await AIChatPageSelfCheck.waitFor(fullInput, "document.getElementById('composer').textContent==='' && !document.getElementById('queue').hidden")
        if let directory = ProcessInfo.processInfo.environment["PERCH_LAYOUT_EVIDENCE"] {
            try await Task.sleep(nanoseconds: 100_000_000)
            let root = window.contentView!
            root.layoutSubtreeIfNeeded()
            if let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("queue.png"))
            }
        }
        try await fixture.click("#stop", web: fullInput)
        try await wait { store.ai.pausedQueues.contains(queueOwner) }
        try await fixture.click("#queue-list [aria-label='移除待发送消息']", web: fullInput)
        try await wait { store.ai.queuedMessages[queueOwner]?.isEmpty != false }
        print("PASS: busy native composer remains editable; Return queues the message and clears the draft")
        try await readingUI(config: config)
    }
    static func readingUI(config: AIConfiguration) async throws {
        let suite = "dev.perch.ai.reading-ui.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = URL(fileURLWithPath: "/tmp").appendingPathComponent("perch-reading-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        var record = AISession(origin: .chat)
        for index in 0..<8 {
            record.messages.append(AIMessage(role: "user", text: "Question \(index)"))
            record.messages.append(AIMessage(role: "assistant", text: "## Answer \(index)\n\n" +
                (0..<70).map { "Paragraph \($0): a long answer that wraps differently in the sidebar and full Chat." }.joined(separator: "\n\n")))
        }
        let other = AISession(messages: [AIMessage(role: "user", text: "Another conversation")], origin: .chat)
        let archive = AIConversationArchive(conversations: [record.id: record, other.id: other], tabs: [AIController.homeID: record.id])
        try JSONEncoder().encode(archive).write(to: directory.appendingPathComponent("conversations.json"))
        let ai = AIController(defaults: defaults, conversationDirectory: directory)
        let bookmark = AIReadingPosition(messageID: record.messages.last!.id, offset: 170)
        ai.rememberReadingPosition(bookmark, conversation: record.id)
        ai.saveConversations()
        let reloaded = AIController(defaults: defaults, conversationDirectory: directory)
        precondition(reloaded.readingPosition(for: record.id) == bookmark)
        precondition(reloaded.save(config, key: "synthetic-key"))
        let store = Store(defaults: defaults)
        store.openChat(owner: AIController.homeID)
        let window = Panel(contentRect: NSRect(x: 160, y: 150, width: 850, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = .floating
        window.contentView = NSHostingView(rootView: AIChatSidebar(store: store, ai: reloaded, fullPage: true, close: {}))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        var web = try await AIChatPageSelfCheck.ready(window)
        let restored = """
            Math.abs(document.querySelector('.message:last-of-type').getBoundingClientRect().top-
                document.getElementById('scroll').getBoundingClientRect().top+170)<2
            """
        try await AIChatPageSelfCheck.waitFor(web, restored)
        let otherOwner = reloaded.resumeConversation(other.id, tab: AIController.homeID)
        window.contentView = NSHostingView(rootView: AIChatSidebar(store: store, ai: reloaded, fullPage: true, owner: otherOwner, close: {}).defaultAppStorage(defaults))
        web = try await AIChatPageSelfCheck.ready(window)
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelectorAll('.message').length===1")
        let recordOwner = reloaded.resumeConversation(record.id, tab: AIController.homeID)
        window.contentView = NSHostingView(rootView: AIChatSidebar(store: store, ai: reloaded, fullPage: true, owner: recordOwner, close: {}).defaultAppStorage(defaults))
        web = try await AIChatPageSelfCheck.ready(window)
        try await AIChatPageSelfCheck.waitFor(web, restored)
        store.chatHistoryVisible = false
        window.setContentSize(NSSize(width: 390, height: 600))
        do { try await AIChatPageSelfCheck.waitFor(web, "innerWidth<430 && (\(restored))") }
        catch {
            let state = try await web.evaluateJavaScript("""
                JSON.stringify({width:innerWidth,height:innerHeight,visibility:document.visibilityState,
                    top:document.getElementById('scroll').scrollTop,
                    offset:document.getElementById('scroll').getBoundingClientRect().top-
                        document.querySelector('.message:last-of-type').getBoundingClientRect().top})
                """)
            throw PerchError("Resized reading anchor: stored=\(String(describing: reloaded.readingPosition(for: record.id))), DOM=\(String(describing: state)), key=\(window.isKeyWindow), occlusion=\(window.occlusionState.rawValue); \(error)")
        }
        _ = try await web.evaluateJavaScript("""
            const earlier=document.querySelector('.message.assistant .markdown');
            for(let i=0;i<10;i++){const p=document.createElement('p');p.textContent='A newly rendered paragraph.';earlier.append(p);}
            """)
        try await AIChatPageSelfCheck.waitFor(web, restored)
        let saved = reloaded.readingPosition(for: record.id)!
        reloaded.saveConversations()
        let fork = reloaded.forkConversation(record.id)!
        precondition(reloaded.readingPosition(for: fork) == nil)
        precondition(reloaded.readingPosition(for: record.id) == saved)
        print("PASS: reading position survives restart, conversation switching, sidebar resizing and answer growth; Fork starts without a bookmark")
    }

    static func keychain() throws {
        let store = AIKeyStore(memoryOnly: false, service: "dev.perch.synthetic-ai.\(UUID())")
        let account = "fixture|https://fixture.invalid/v1/chat/completions"
        defer { try? store.write(nil, account: account) }
        let absent = try store.read(account)
        precondition(absent == nil)
        try store.write("synthetic-key-one", account: account)
        let first = try store.read(account)
        precondition(first == "synthetic-key-one")
        try store.write("synthetic-key-two", account: account)
        let second = try store.read(account)
        precondition(second == "synthetic-key-two")
        try store.write(nil, account: account)
        let removed = try store.read(account)
        precondition(removed == nil)
        print("PASS: stable AI Keychain helper, synthetic write/read/update/delete without prompts")
    }
    // Only invoked explicitly, with a caller-supplied endpoint and credential variable.
    static func connection() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let base = environment["PERCH_AI_TEST_URL"], let variable = environment["PERCH_AI_TEST_KEY_VARIABLE"] else {
            throw PerchError("Provide the connectivity check endpoint and credential variable through the environment.")
        }
        let key = try await Task.detached { try AIEnvironment.key(variable) }.value
        let suite = "dev.perch.ai.connection.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let ai = AIController(defaults: defaults)
        var config = AIConfiguration(provider: .custom, baseURL: base, model: "pending")
        if let name = environment["PERCH_AI_TEST_PROTOCOL"], let value = AIProtocol(rawValue: name) { config.apiProtocol = value }
        let models = try await ai.models(for: config, key: key)
        config.model = environment["PERCH_AI_TEST_MODEL"] ?? models[0]
        guard models.contains(config.model) else { throw PerchError("Requested model was not discovered.") }
        config.models = [config.model]
        guard ai.save(config, key: key) else { throw PerchError("Unable to configure the isolated connectivity check.") }
        let tab = UUID()
        var files: [AIAttachment] = []
        if let path = environment["PERCH_AI_TEST_FILE"] { files = [try AIAttachment.read(URL(fileURLWithPath: path))] }
        ai.send(files.isEmpty ? "Reply with exactly OK." : "Read the attached file and reply with its verification code only.", tab: tab, browser: nil, usePage: false, attachments: files)
        try await wait(timeout: 90) { ai.sessions[tab]?.requestID == nil }
        guard ai.sessions[tab]?.error == nil, ai.sessions[tab]?.messages.last?.text.isEmpty == false else {
            throw PerchError(ai.sessions[tab]?.error ?? "No response received.")
        }
        if let expected = environment["PERCH_AI_TEST_EXPECTED"] {
            guard ai.sessions[tab]?.messages.last?.text.contains(expected) == true else { throw PerchError("Model response did not contain the file verification code.") }
        }
        print("PASS: environment Key import, \(models.count) models, real \(config.model) stream and \(files.count) attachment(s); no production configuration changed")
    }
}
