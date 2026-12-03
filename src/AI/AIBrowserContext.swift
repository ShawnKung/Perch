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
    static func snapshot(_ browser: Browser, expectedURL: URL) async throws -> [String: Any] {
        var page = try await PageSnapshot.capture(browser, expectedURL: expectedURL)
        page.removeValue(forKey: "title")
        return page
    }

    static func context(_ browser: Browser) async throws -> (String, String) {
        let url = browser.webView.url
        guard ["http", "https"].contains(url?.scheme ?? "") else { throw PerchError("此页面无法提取正文，请移除这条页面引用后聊天。") }
        let page = try await snapshot(browser, expectedURL: url!)
        try Task.checkCancellation()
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
