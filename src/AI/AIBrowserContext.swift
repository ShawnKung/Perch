import Foundation
import WebKit

/// Frame handles come from WebKit, while the parent DOM decides which are readable.
@MainActor
final class AIPageFrames: NSObject, WKScriptMessageHandler {
    private(set) var frames: [String: WKFrameInfo] = [:]
    private(set) var mainToken: String?

    func install(in configuration: WKWebViewConfiguration) {
        configuration.userContentController.add(self, contentWorld: .defaultClient, name: "perchAIFrame")
        configuration.userContentController.addUserScript(WKUserScript(source: Self.script,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: String], let token = body["token"], token.count == 36 else { return }
        if body["event"] == "leave" {
            frames.removeValue(forKey: token)
            if mainToken == token { mainToken = nil }
            return
        }
        if message.frameInfo.isMainFrame, mainToken != token {
            // Subframes receive pageshow before their parent when restored from WebKit's page cache.
            if mainToken != nil { frames.removeAll() }
            mainToken = token
        }
        if frames.count < 128 || frames[token] != nil { frames[token] = message.frameInfo }
    }

    static let script = """
    (() => {
      const bytes = crypto.getRandomValues(new Uint8Array(16));
      bytes[6] = (bytes[6] & 15) | 64; bytes[8] = (bytes[8] & 63) | 128;
      const hex = Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
      const token = [hex.slice(0,8), hex.slice(8,12), hex.slice(12,16), hex.slice(16,20), hex.slice(20)].join('-');
      const children = new WeakMap();
      function frameElements(root, result = []) {
        for (const el of root.querySelectorAll('*')) {
          if (el.localName === 'iframe' || el.localName === 'frame') result.push(el);
          if (el.shadowRoot) frameElements(el.shadowRoot, result);
        }
        return result;
      }
      window.__perchAIFrame = {token, children};
      window.addEventListener('message', event => {
        const data = event.data;
        if (!data || data.kind !== 'perch-frame-identify' || typeof data.token !== 'string') return;
        const el = frameElements(document).find(el => el.contentWindow === event.source);
        if (el) {
          children.set(el, data.token);
          event.source.postMessage({kind: 'perch-frame-ack', token: data.token}, '*');
        }
      });
      const announce = () => window.webkit.messageHandlers.perchAIFrame.postMessage({token, event: 'enter'});
      announce();
      window.addEventListener('pageshow', announce);
      window.addEventListener('pagehide', () =>
        window.webkit.messageHandlers.perchAIFrame.postMessage({token, event: 'leave'}));
    })();
    """

    static let identifyScript = """
    if (window.__perchAIFrame?.token !== expected) return false;
    if (window === parent) return true;
    return await new Promise(resolve => {
      const finish = value => { clearTimeout(timer); window.removeEventListener('message', ack); resolve(value); };
      const ack = event => {
        if (event.source === parent && event.data?.kind === 'perch-frame-ack' && event.data.token === expected) finish(true);
      };
      const timer = setTimeout(() => finish(false), 300);
      window.addEventListener('message', ack);
      parent.postMessage({kind: 'perch-frame-identify', token: expected}, '*');
    });
    """
}

/// Per-turn authority: only explicitly referenced pages at their captured URLs.
@MainActor
final class AIBrowserAccess {
    let references: [(Browser, URL)]
    let referenceIDs: [Int]
    let available: [[String: Any]]
    private var snapshots: [Int: [String: Any]] = [:]
    private var active = true

    init(references: [(Browser, URL)], referenceIDs: [Int], available: [[String: Any]]) {
        self.references = references; self.referenceIDs = referenceIDs; self.available = available
    }
    func invalidate() { active = false; snapshots.removeAll() }
    func result(_ call: AIPageToolCall) async throws -> String {
        guard active else { throw CancellationError() }
        var captured = snapshots
        let result = try await AIBrowserContext.pageToolResult(call, references: references,
            referenceIDs: referenceIDs, snapshots: &captured)
        guard active else { throw CancellationError() }
        snapshots = captured
        return result
    }
}

@MainActor
enum AIBrowserContext {
    static let htmlScript = """
    if (window.__perchAIFrame?.token !== expected) throw new Error('Page changed');
    const excluded = 'script,style,noscript,template,input,textarea,select,button,[hidden],[aria-hidden="true"]';
    // Read the live rendered DOM; do not fetch source HTML or serialize form values and script data.
    const htmlLimit = htmlBudget, urlLimit = 64000, nodeLimit = nodeBudget;
    const urls = new Set();
    const frames = [], selection = getSelection();
    let text = '', selectedText = '';
    let html = '', htmlTruncated = false, urlsTruncated = false, urlLength = 0, nodes = 0;
    const escape = value => value.replace(/&/g, '&amp;').replace(/</g, '&lt;')
      .replace(/>/g, '&gt;').replace(/"/g, '&quot;');
    function append(value) {
      if (html.length + value.length > htmlLimit) htmlTruncated = true;
      html += value.slice(0, Math.max(0, htmlLimit - html.length));
    }
    function absoluteURL(value) {
      try {
        if (!value || !value.trim()) return null;
        const url = new URL(value, document.baseURI);
        if (!['http:', 'https:'].includes(url.protocol)) return null;
        url.username = ''; url.password = '';
        return url.href.length <= 16384 ? url.href : null;
      } catch { return null; }
    }
    function recordURL(value) {
      const url = absoluteURL(value);
      if (!url || urls.has(url)) return url;
      if (urlLength + url.length + 1 > urlLimit) { urlsTruncated = true; return url; }
      urls.add(url); urlLength += url.length + 1;
      return url;
    }
    const attributes = ['id', 'class', 'title', 'role', 'aria-label', 'alt', 'rel', 'width', 'height', 'colspan', 'rowspan'];
    const urlAttributes = ['href', 'src', 'poster', 'cite'];
    const voidTags = new Set(['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'link', 'meta', 'param', 'source', 'track', 'wbr']);
    function snapshot(node, depth = 0) {
      if (++nodes > nodeLimit || depth > 128) { htmlTruncated = true; urlsTruncated = true; return; }
      if (node.nodeType === Node.TEXT_NODE) {
        if (validation) return;
        const rendered = document.createRange(); rendered.selectNodeContents(node);
        if (!rendered.getClientRects().length) return;
        if (!htmlTruncated) append(escape(node.textContent.slice(0, htmlLimit + 1)));
        {
          if (text.length < 12001) text += node.textContent.trim().slice(0, 12001 - text.length) + '\\n';
          if (selection && !selection.isCollapsed && selectedText.length < 12001) {
            for (let i = 0; i < selection.rangeCount; i++) {
              const range = selection.getRangeAt(i);
              if (range.intersectsNode(node)) {
                const start = range.startContainer === node ? range.startOffset : 0;
                const end = range.endContainer === node ? range.endOffset : node.textContent.length;
                selectedText += node.textContent.slice(start, end).slice(0, 12001 - selectedText.length) + '\\n';
              }
            }
          }
        }
        return;
      }
      if (node.nodeType !== Node.ELEMENT_NODE || node.matches(excluded) || node.isContentEditable) return;
      const style = getComputedStyle(node);
      if (style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse' || style.opacity === '0') return;
      if (!node.getClientRects().length && style.display !== 'contents') return;
      const tag = node.localName;
      let attrs = '';
      for (const name of (validation ? [] : attributes)) {
        if (node.hasAttribute(name)) attrs += ' ' + name + '="' + escape(node.getAttribute(name).slice(0, 2048)) + '"';
      }
      for (const name of (validation ? [] : urlAttributes)) {
        if (node.hasAttribute(name)) {
          const url = recordURL(node.getAttribute(name));
          if (url) attrs += ' ' + name + '="' + escape(url) + '"';
        }
      }
      if (!validation && node.hasAttribute('srcset') && !/data:/i.test(node.getAttribute('srcset'))) {
        const sources = [];
        for (const item of node.getAttribute('srcset').split(',')) {
          const parts = item.trim().split(/\\s+/);
          const url = recordURL(parts[0]);
          if (url) sources.push(url + (parts[1] && /^\\d+(?:\\.\\d+)?[wx]$/.test(parts[1]) ? ' ' + parts[1] : ''));
        }
        if (sources.length) attrs += ' srcset="' + escape(sources.join(', ')) + '"';
      }
      if (!validation && !htmlTruncated) append('<' + tag + attrs + '>');
      if (tag === 'iframe' || tag === 'frame') {
        if (Array.from(node.getClientRects()).some(rect => rect.width > 0 && rect.height > 0)) {
          const token = window.__perchAIFrame.children.get(node);
          const marker = '<!--perch-frame-' + frames.length + '-' + expected + '-->';
          frames.push({token: token || '', marker});
          if (!validation && !htmlTruncated) append(marker);
          text += marker;
        }
      }
      const children = node.shadowRoot ? node.shadowRoot.childNodes
        : (tag === 'slot' && node.assignedNodes().length ? node.assignedNodes() : node.childNodes);
      for (const child of (tag === 'iframe' || tag === 'frame' ? [] : children)) {
        if (nodes >= nodeLimit) { htmlTruncated = true; urlsTruncated = true; break; }
        snapshot(child, depth + 1);
      }
      if (!validation && !voidTags.has(tag) && !htmlTruncated) append('</' + tag + '>');
    }
    snapshot(document.body || document.documentElement);
    return {html, htmlTruncated, urls: Array.from(urls), urlsTruncated, text, selectedText, frames, nodes};
    """

    static func snapshot(_ browser: Browser, expectedURL: URL) async throws -> [String: Any] {
        let bridge = browser.aiFrames, web = browser.webView
        guard web.url == expectedURL, let main = bridge.mainToken else { throw PerchError("网页尚未就绪或已切换，请重试。") }
        let registered = bridge.frames
        for (token, frame) in registered where !frame.isMainFrame {
            try Task.checkCancellation()
            _ = try? await web.callAsyncJavaScript(AIPageFrames.identifyScript,
                arguments: ["expected": token], in: frame, contentWorld: .defaultClient)
        }
        var remainingNodes = 100000, remainingHTML = 2097152, visited = Set<String>()
        var validations: [(String, WKFrameInfo?, [String], Int)] = []
        func read(_ token: String, frame: WKFrameInfo?, depth: Int) async throws -> [String: Any] {
            guard visited.insert(token).inserted, depth <= 16, remainingNodes > 0 else {
                return ["html": "", "text": "", "htmlTruncated": true, "urlsTruncated": true]
            }
            try Task.checkCancellation()
            let nodeBudget = remainingNodes
            guard var page = try await web.callAsyncJavaScript(htmlScript,
                arguments: ["expected": token, "nodeBudget": nodeBudget, "htmlBudget": remainingHTML, "validation": false],
                in: frame, contentWorld: .defaultClient) as? [String: Any] else { throw PerchError("无法读取网页。") }
            remainingNodes -= page["nodes"] as? Int ?? remainingNodes
            var html = page["html"] as? String ?? "", text = page["text"] as? String ?? ""
            remainingHTML = max(0, remainingHTML - html.utf16.count)
            var urls = page["urls"] as? [String] ?? [], selected = page["selectedText"] as? String ?? ""
            let children = page["frames"] as? [[String: String]] ?? []
            validations.append((token, frame, children.map { $0["token"] ?? "" }, nodeBudget))
            for child in children {
                let childToken = child["token"] ?? "", marker = child["marker"] ?? ""
                var childPage: [String: Any] = [:]
                if let childFrame = registered[childToken] {
                    do { childPage = try await read(childToken, frame: childFrame, depth: depth + 1) }
                    catch is CancellationError { throw CancellationError() }
                    catch { childPage = ["htmlTruncated": true, "urlsTruncated": true] }
                } else { childPage = ["htmlTruncated": true, "urlsTruncated": true] }
                html = html.replacingOccurrences(of: marker, with: childPage["html"] as? String ?? "<!--已加载框架暂不可读取-->")
                text = text.replacingOccurrences(of: marker, with: childPage["text"] as? String ?? "")
                if selected.isEmpty { selected = childPage["selectedText"] as? String ?? "" }
                urls += childPage["urls"] as? [String] ?? []
                for key in ["htmlTruncated", "urlsTruncated"] where childPage[key] as? Bool == true { page[key] = true }
            }
            page["html"] = html; page["text"] = text; page["selectedText"] = selected; page["urls"] = urls
            return page
        }
        var page = try await read(main, frame: nil, depth: 0)
        // Reject snapshots whose document or visible frame tree changed during asynchronous reads.
        for (token, frame, children, nodeBudget) in validations {
            let current = try await web.callAsyncJavaScript(htmlScript,
                arguments: ["expected": token, "nodeBudget": nodeBudget, "htmlBudget": 0, "validation": true],
                in: frame, contentWorld: .defaultClient) as? [String: Any]
            let currentChildren = (current?["frames"] as? [[String: String]] ?? []).map { $0["token"] ?? "" }
            guard currentChildren == children else { throw PerchError("网页框架已变化，请重试。") }
        }
        try Task.checkCancellation()
        guard web.url == expectedURL, bridge.mainToken == main else { throw PerchError("网页已切换，请重新引用。") }
        var urls: [String] = [], seen = Set<String>(), urlLength = 0
        for url in page["urls"] as? [String] ?? [] where seen.insert(url).inserted {
            if urlLength + url.utf16.count + 1 > 64000 { page["urlsTruncated"] = true; continue }
            urls.append(url); urlLength += url.utf16.count + 1
        }
        let html = page["html"] as? String ?? ""
        if html.utf16.count > 2097152 { page["htmlTruncated"] = true }
        page["html"] = utf16Prefix(html, limit: 2097152); page["urls"] = urls
        let selected = (page["selectedText"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = selected.isEmpty ? (page["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : selected
        page["text"] = utf16Prefix(text, limit: 12000); page["selected"] = !selected.isEmpty
        page["truncated"] = text.utf16.count > 12000 || (selected.isEmpty && page["htmlTruncated"] as? Bool == true)
        for key in ["frames", "nodes", "selectedText"] { page.removeValue(forKey: key) }
        return page
    }

    private static func utf16Prefix(_ value: String, limit: Int) -> String {
        let string = value as NSString
        var end = min(limit, string.length)
        if end > 0, end < string.length, (0xD800...0xDBFF).contains(Int(string.character(at: end - 1))) { end -= 1 }
        return string.substring(to: end)
    }

    static func context(_ browser: Browser) async throws -> (String, String) {
        let url = browser.webView.url
        guard ["http", "https"].contains(url?.scheme ?? "") else { throw PerchError("此页面无法提取正文，请移除这条页面引用后聊天。") }
        let result = try await snapshot(browser, expectedURL: url!)
        try Task.checkCancellation()
        let page = result
        guard browser.webView.url == url, let text = page["text"] as? String else {
            throw PerchError("未能读取正文或页面已切换，请重试或移除这条页面引用。")
        }
        // Strip credentials, query and fragment from the citation URL.
        var parts = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        parts?.user = nil; parts?.password = nil; parts?.query = nil; parts?.fragment = nil
        let source = (page["selected"] as? Bool == true ? "选中文字" : "当前网页") +
            (page["truncated"] as? Bool == true ? " · 已截断" : "")
        return ("标题：\(browser.title)\n网址：\(parts?.string ?? "")\n\(text.isEmpty ? "页面没有可提取的正文，可按需获取 HTML。" : text)", source)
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

    static func pageToolResult(_ call: AIPageToolCall, references: [(Browser, URL)], referenceIDs: [Int]? = nil, snapshots: inout [Int: [String: Any]]) async throws -> String {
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
            guard let id = integer(args["reference_id"]), let referenceIndex = availableIDs.firstIndex(of: id) else {
                throw PerchError("网页引用 ID 无效或网页不可用，请使用 available_reference_ids 中的编号重试。")
            }
            guard let offset = integer(args["offset"] ?? 0), offset >= 0 else { throw PerchError("HTML 分页 offset 无效。") }
            let (browser, url) = references[referenceIndex]
            guard browser.webView.url == url else { throw PerchError("引用网页已切换，请重新引用后获取 HTML。") }
            if snapshots[id] == nil {
                let snapshot = try await htmlContext(browser, expectedURL: url)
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
            let result: [String: Any] = ["reference_id": id, "html": html.substring(with: NSRange(location: start, length: end - start)),
                "offset": start, "next_offset": end < html.length ? end as Any : NSNull(), "total_characters": html.length,
                "htmlTruncated": page["htmlTruncated"] ?? false, "urls": start == 0 ? page["urls"] ?? [] : [],
                "urlsTruncated": page["urlsTruncated"] ?? false,
                "scope": "当前已加载且可见的 DOM，包括开放 Shadow DOM 与可见 iframe 内部；排除脚本、表单输入、隐藏及未加载内容，不另行加载。urls 仅在第一页返回，截断标记为 true 时不能声称完整。"]
            return String(data: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes]), encoding: .utf8)!
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return String(data: try JSONSerialization.data(withJSONObject: [
                "error": (error as? PerchError)?.message ?? "未能读取引用网页 HTML。",
                "available_reference_ids": availableIDs
            ]), encoding: .utf8)!
        }
    }

}
