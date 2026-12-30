import Foundation
import WebKit

/// Frame handles come from WebKit, while the parent DOM decides which are readable.
@MainActor
final class PageFrames: NSObject, WKScriptMessageHandler {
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

@MainActor
enum PageSnapshot {
    static let htmlScript = """
    if (window.__perchAIFrame?.token !== expected) throw new Error('Page changed');
    const excluded = (exporting ? 'script,noscript,template,input,textarea,select,' : 'script,style,noscript,template,input,textarea,select,button,')
      + '[hidden]';
    if (exporting && document.contentType !== 'text/html') throw new Error('当前页面不是 HTML 网页。');
    // Read the live rendered DOM; do not fetch source HTML or serialize form values and script data.
    const htmlLimit = htmlBudget, urlLimit = 64000, nodeLimit = nodeBudget;
    const urls = new Set(), blobs = new Set();
    const frames = [], selection = getSelection();
    let text = '', selectedText = '';
    let html = '', htmlTruncated = false, urlsTruncated = false, urlLength = 0, nodes = 0;
    const escape = value => value.replace(/&/g, '&amp;').replace(/</g, '&lt;')
      .replace(/>/g, '&gt;').replace(/"/g, '&quot;');
    function append(value) {
      if (viewportOnly) return;
      if (html.length + value.length > htmlLimit) htmlTruncated = true;
      html += value.slice(0, Math.max(0, htmlLimit - html.length));
    }
    const localPath = exporting && localRoot && location.protocol === 'file:' &&
      location.pathname.startsWith(new URL(localRoot).pathname) ? new URL(localRoot).pathname : '';
    function absoluteURL(value) {
      try {
        if (!value || !value.trim()) return null;
        const url = new URL(value, document.baseURI);
        if (url.protocol === 'file:') {
          return localPath && !url.host && url.pathname.startsWith(localPath) &&
            !/%(?:2f|5c|00)/i.test(url.pathname) && url.href.length <= 16384 ? url.href : null;
        }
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
    const attributes = ['id', 'class', 'style', 'title', 'role', 'aria-label', 'alt', 'rel', 'width', 'height', 'colspan', 'rowspan'];
    if (exporting) attributes.push('lang', 'dir', 'start', 'type', 'reversed');
    const urlAttributes = ['href', 'src', 'poster', 'cite'];
    const voidTags = new Set(['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'link', 'meta', 'param', 'source', 'track', 'wbr']);
    function intersects(rect, clip) {
      return rect.right > clip.left && rect.left < clip.right && rect.bottom > clip.top && rect.top < clip.bottom;
    }
    const viewport = viewportOnly ? {left: 0, top: 0, right: innerWidth, bottom: innerHeight} : null;
    function snapshot(node, depth = 0, shadow = false, clip = viewport) {
      if (++nodes > nodeLimit || depth > 128) { htmlTruncated = true; urlsTruncated = true; return; }
      if (node.nodeType === Node.TEXT_NODE) {
        if (validation) return;
        const rendered = document.createRange(); rendered.selectNodeContents(node);
        const rects = rendered.getClientRects();
        if (!rects.length || (clip && !Array.from(rects).some(rect => intersects(rect, clip)))) return;
        if (!htmlTruncated) append(escape(node.textContent.slice(0, htmlLimit + 1)));
        {
          if (text.length < 12001) text += node.textContent.trim().slice(0, 12001 - text.length) + '\\n';
        if (!viewportOnly && selection && !selection.isCollapsed && selectedText.length < 12001) {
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
      // aria-hidden controls screen-reader exposure, not visual rendering (including math glyphs).
      const style = getComputedStyle(node);
      if (style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse' || style.opacity === '0') return;
      if (!node.getClientRects().length && style.display !== 'contents') return;
      const originalTag = node.localName;
      const isFrame = originalTag === 'iframe' || originalTag === 'frame';
      if (clip) {
        const bounds = node.getBoundingClientRect();
        if (isFrame && !intersects(bounds, clip)) return;
        if (node !== document.scrollingElement && node !== document.body && style.display !== 'contents') {
          const clipX = /^(auto|scroll|hidden|clip)$/.test(style.overflowX);
          const clipY = /^(auto|scroll|hidden|clip)$/.test(style.overflowY);
          if (clipX || clipY) {
            clip = {
              left: clipX ? Math.max(clip.left, bounds.left) : clip.left,
              right: clipX ? Math.min(clip.right, bounds.right) : clip.right,
              top: clipY ? Math.max(clip.top, bounds.top) : clip.top,
              bottom: clipY ? Math.min(clip.bottom, bounds.bottom) : clip.bottom
            };
            if (clip.right <= clip.left || clip.bottom <= clip.top) return;
          }
        }
      }
      // Custom elements have no definitions in the saved document; preserve their rendered box.
      const tag = exporting && originalTag.includes('-') ? 'div' : (exporting && originalTag === 'frame' ? 'iframe' : originalTag);
      shadow = shadow || !!node.shadowRoot;
      let attrs = '';
      for (const name of (validation ? [] : attributes)) {
        if (exporting && shadow && name === 'style') continue;
        if (node.hasAttribute(name)) attrs += ' ' + name + '="' + escape(node.getAttribute(name).slice(0, exporting ? htmlLimit : 2048)) + '"';
      }
      if (exporting && shadow && !validation) {
        let css = '';
        for (const name of style) css += name + ':' + style.getPropertyValue(name) + ';';
        attrs += ' style="' + escape(css) + '"';
      }
      for (const name of (validation ? [] : urlAttributes)) {
        if (exporting && isFrame) continue;
        if (node.hasAttribute(name) || (exporting && tag === 'img' && name === 'src' && node.currentSrc)) {
          const source = exporting && tag === 'img' && name === 'src' ? (node.currentSrc || node.src) : node.getAttribute(name);
          if (exporting && tag === 'img' && name === 'src' && (/^data:image\\//i.test(source) || source.startsWith('blob:'))) {
            attrs += ' src="' + escape(source) + '"';
            if (source.startsWith('blob:')) blobs.add(source);
            continue;
          }
          const url = !clip || intersects(node.getBoundingClientRect(), clip) ? recordURL(source) : null;
          if (url) attrs += ' ' + name + '="' + escape(url) + '"';
        }
      }
      if (!exporting && !validation && node.hasAttribute('srcset') && !/data:/i.test(node.getAttribute('srcset')) &&
          (!clip || intersects(node.getBoundingClientRect(), clip))) {
        const sources = [];
        for (const item of node.getAttribute('srcset').split(',')) {
          const parts = item.trim().split(/\\s+/);
          const url = recordURL(parts[0]);
          if (url) sources.push(url + (parts[1] && /^\\d+(?:\\.\\d+)?[wx]$/.test(parts[1]) ? ' ' + parts[1] : ''));
        }
        if (sources.length) attrs += ' srcset="' + escape(sources.join(', ')) + '"';
      }
      if (!validation && !htmlTruncated && !isFrame) append('<' + tag + attrs + '>');
      if (isFrame) {
        if (Array.from(node.getClientRects()).some(rect => rect.width > 0 && rect.height > 0)) {
          const token = window.__perchAIFrame.children.get(node);
          const marker = '<!--perch-frame-' + frames.length + '-' + expected + '-->';
          frames.push({token: token || '', marker});
          if (!validation && !htmlTruncated) append(exporting
            ? '<iframe' + attrs + ' sandbox="" srcdoc="' + marker + '"></iframe>'
            : '<' + tag + attrs + '>' + marker + '</' + tag + '>');
          text += marker;
        }
      }
      const children = node.shadowRoot ? node.shadowRoot.childNodes
        : (tag === 'slot' && node.assignedNodes().length ? node.assignedNodes() : node.childNodes);
      for (const child of (isFrame ? [] : children)) {
        if (nodes >= nodeLimit) { htmlTruncated = true; urlsTruncated = true; break; }
        snapshot(child, depth + 1, shadow, clip);
      }
      if (!validation && !isFrame && !voidTags.has(tag) && !htmlTruncated) append('</' + tag + '>');
    }
    if (exporting && !validation) {
      const doctype = document.doctype ? new XMLSerializer().serializeToString(document.doctype) : '<!doctype html>';
      let rootAttrs = '';
      for (const name of ['id','class','style','lang','dir']) {
        if (document.documentElement.hasAttribute(name))
          rootAttrs += ' ' + name + '="' + escape(document.documentElement.getAttribute(name)) + '"';
      }
      append(doctype + '\\n<html' + rootAttrs + '><head><meta charset="utf-8"><title>' + escape(document.title) + '</title>');
      const base = absoluteURL(document.baseURI);
      if (base) append('<base href="' + escape(base) + '">');
      for (const node of document.head?.querySelectorAll('style,link[rel~="stylesheet"]') || []) {
        if (node.localName === 'style') append('<style>' + node.textContent.replace(/<\\/style/gi, '<\\\\/style') + '</style>');
        else {
          const url = absoluteURL(node.href);
          if (url) append('<link rel="stylesheet" href="' + escape(url) + '"' +
            (node.media ? ' media="' + escape(node.media) + '"' : '') + '>');
        }
      }
      append('</head>');
    }
    snapshot(document.body || document.documentElement);
    if (exporting && !validation) append('</html>');
    // Blob URLs are local to this loaded document and will not survive reopening the file.
    for (const source of blobs) {
      const response = await fetch(source);
      const blob = await response.blob();
      if (!blob.type.startsWith('image/') || blob.size > htmlLimit) throw new Error('内嵌图片无法完整保存。');
      const data = await new Promise((resolve, reject) => {
        const reader = new FileReader(); reader.onload = () => resolve(reader.result);
        reader.onerror = reject; reader.readAsDataURL(blob);
      });
      html = html.split('src="' + escape(source) + '"').join('src="' + escape(data) + '"');
      if (html.length > htmlLimit) htmlTruncated = true;
    }
    return {title: document.title, html, htmlTruncated, urls: Array.from(urls), urlsTruncated, text, selectedText, frames, nodes};
    """

    static func capture(_ browser: Browser, expectedURL: URL, exporting: Bool = false, viewportOnly: Bool = false) async throws -> [String: Any] {
        let bridge = browser.pageFrames, web = browser.webView
        guard web.url == expectedURL, let main = bridge.mainToken else { throw PerchError("网页尚未就绪或已切换，请重试。") }
        let registered = bridge.frames
        let localRoot = exporting && expectedURL.isFileURL ?
            expectedURL.deletingLastPathComponent().absoluteString : ""
        for (token, frame) in registered where !frame.isMainFrame {
            try Task.checkCancellation()
            _ = try? await web.callAsyncJavaScript(PageFrames.identifyScript,
                arguments: ["expected": token], in: frame, contentWorld: .defaultClient)
        }
        let htmlLimit = exporting ? 16777216 : viewportOnly ? 0 : 2097152
        var remainingNodes = exporting ? 500000 : 100000, remainingHTML = htmlLimit, visited = Set<String>()
        var validations: [(String, WKFrameInfo?, [String], Int)] = []
        func read(_ token: String, frame: WKFrameInfo?, depth: Int) async throws -> [String: Any] {
            guard visited.insert(token).inserted, depth <= 16, remainingNodes > 0 else {
                return ["html": "", "text": "", "htmlTruncated": true, "urlsTruncated": true]
            }
            try Task.checkCancellation()
            let nodeBudget = remainingNodes
            guard var page = try await web.callAsyncJavaScript(htmlScript,
                arguments: ["expected": token, "nodeBudget": nodeBudget, "htmlBudget": remainingHTML, "validation": false,
                            "exporting": exporting, "viewportOnly": viewportOnly, "localRoot": localRoot],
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
                    catch {
                        if exporting { throw PerchError("无法读取已加载的网页框架，请等待页面就绪后重试。") }
                        childPage = ["htmlTruncated": true, "urlsTruncated": true]
                    }
                } else { childPage = ["htmlTruncated": true, "urlsTruncated": true] }
                let childHTML = childPage["html"] as? String ?? "<!--已加载框架暂不可读取-->"
                html = html.replacingOccurrences(of: marker, with: exporting ? attributeEscape(childHTML) : childHTML)
                if exporting && html.utf16.count > htmlLimit {
                    throw PerchError("页面内容过大，无法完整保存网页。")
                }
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
                arguments: ["expected": token, "nodeBudget": nodeBudget, "htmlBudget": 0, "validation": true,
                            "exporting": exporting, "viewportOnly": viewportOnly, "localRoot": localRoot],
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
        if html.utf16.count > htmlLimit { page["htmlTruncated"] = true }
        if exporting && page["htmlTruncated"] as? Bool == true {
            throw PerchError("页面内容过大或部分框架无法读取，未保存不完整的网页。")
        }
        page["html"] = utf16Prefix(html, limit: htmlLimit); page["urls"] = urls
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

    private static func attributeEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
