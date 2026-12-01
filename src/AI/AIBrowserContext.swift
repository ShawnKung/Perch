import Foundation
import WebKit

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
    static let pageScript = """
    const excluded = 'script,style,noscript,template,input,textarea,select,button,[contenteditable],[hidden],[aria-hidden="true"]';
    function allowed(node) {
      const el = node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
      if (!el || el.closest(excluded)) return false;
      const style = getComputedStyle(el);
      return style.display !== 'none' && style.visibility !== 'hidden' && el.getClientRects().length > 0;
    }
    const selection = getSelection();
    let selected = '';
    const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT);
    let node, body = '', bodyTruncated = false, visited = 0;
    while ((node = walker.nextNode())) {
      if (++visited > 50000) { bodyTruncated = true; break; }
      if (!allowed(node)) continue;
      const text = node.textContent.trim();
      if (!text) continue;
      if (selection && !selection.isCollapsed) {
        for (let i = 0; i < selection.rangeCount; i++) {
          const range = selection.getRangeAt(i);
          if (range.intersectsNode(node)) {
            const start = range.startContainer === node ? range.startOffset : 0;
            const end = range.endContainer === node ? range.endOffset : node.textContent.length;
            selected += node.textContent.slice(start, end) + '\\n';
          }
        }
      }
      if (body.length < 12001) body += text + '\\n'; else bodyTruncated = true;
      if ((!selection || selection.isCollapsed) && body.length > 12000) break;
      if (selected.length > 12000) break;
    }
    const content = selected.trim() || body.trim();
    return {text: content.slice(0, 12000), selected: !!selected.trim(), truncated: content.length > 12000 || (!selected.trim() && bodyTruncated)};
    """

    static let htmlScript = """
    const excluded = 'script,style,noscript,template,input,textarea,select,button,[contenteditable],[hidden],[aria-hidden="true"]';
    // Read the live rendered DOM; do not fetch source HTML or serialize form values and script data.
    const htmlLimit = 2097152, urlLimit = 64000, nodeLimit = 100000;
    const urls = new Set();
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
        if (!htmlTruncated) append(escape(node.textContent.slice(0, htmlLimit + 1)));
        return;
      }
      if (node.nodeType !== Node.ELEMENT_NODE || node.matches(excluded)) return;
      const style = getComputedStyle(node);
      if (style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse') return;
      const tag = node.localName;
      let attrs = '';
      for (const name of attributes) {
        if (node.hasAttribute(name)) attrs += ' ' + name + '="' + escape(node.getAttribute(name).slice(0, 2048)) + '"';
      }
      for (const name of urlAttributes) {
        if (node.hasAttribute(name)) {
          const url = recordURL(node.getAttribute(name));
          if (url) attrs += ' ' + name + '="' + escape(url) + '"';
        }
      }
      if (node.hasAttribute('srcset') && !/data:/i.test(node.getAttribute('srcset'))) {
        const sources = [];
        for (const item of node.getAttribute('srcset').split(',')) {
          const parts = item.trim().split(/\\s+/);
          const url = recordURL(parts[0]);
          if (url) sources.push(url + (parts[1] && /^\\d+(?:\\.\\d+)?[wx]$/.test(parts[1]) ? ' ' + parts[1] : ''));
        }
        if (sources.length) attrs += ' srcset="' + escape(sources.join(', ')) + '"';
      }
      if (!htmlTruncated) append('<' + tag + attrs + '>');
      for (const child of node.childNodes) {
        if (nodes >= nodeLimit) { htmlTruncated = true; urlsTruncated = true; break; }
        snapshot(child, depth + 1);
      }
      if (!voidTags.has(tag) && !htmlTruncated) append('</' + tag + '>');
    }
    snapshot(document.body || document.documentElement);
    return {html, htmlTruncated, urls: Array.from(urls), urlsTruncated};
    """

    static func context(_ browser: Browser) async throws -> (String, String) {
        let url = browser.webView.url
        guard ["http", "https"].contains(url?.scheme ?? "") else { throw PerchError("此页面无法提取正文，请移除这条页面引用后聊天。") }
        let result = try await browser.webView.callAsyncJavaScript(pageScript, arguments: [:], in: nil, contentWorld: .defaultClient)
        try Task.checkCancellation()
        guard browser.webView.url == url, let page = result as? [String: Any],
              let text = page["text"] as? String else {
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
        let result = try await browser.webView.callAsyncJavaScript(htmlScript, arguments: [:], in: nil, contentWorld: .defaultClient)
        try Task.checkCancellation()
        guard browser.webView.url == expectedURL, let page = result as? [String: Any] else {
            throw PerchError("网页已切换或无法读取 HTML，请重新引用。")
        }
        return String(data: try JSONSerialization.data(withJSONObject: page, options: [.sortedKeys, .withoutEscapingSlashes]), encoding: .utf8)!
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
                "scope": "当前已加载且可见的 DOM；排除脚本、表单输入、隐藏内容和 iframe 内部。urls 仅在第一页返回，截断标记为 true 时不能声称完整。"]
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
