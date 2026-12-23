import SwiftUI
import WebKit

extension Notification.Name {
    static let aiChatUserScroll = Notification.Name("PerchChatUserScroll")
}

private struct AICitationPreviewContent: View {
    @ObservedObject private var theme = PerchTheme.shared
    let source: AISearchSource
    let hover: (Bool) -> Void
    let open: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(source.title).font(.system(size: theme.chatDetailFontSize, weight: .semibold)).lineLimit(3)
            Text(source.url.host ?? "").font(.system(size: theme.chatFontSize(relativeTo: 10))).foregroundStyle(Style.muted)
            Text(source.excerpt ?? "来源未提供摘要").font(.system(size: theme.chatDetailFontSize)).lineLimit(8).textSelection(.enabled)
            Button(action: open) {
                Label("打开原链接", systemImage: "arrow.up.right.square").font(.system(size: theme.chatFontSize(relativeTo: 11)))
            }.buttonStyle(.plain).foregroundStyle(Style.accent).arrowCursor()
        }.foregroundStyle(Style.ink).padding(12).frame(width: 320, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true).background(Style.paper)
            .onHover(perform: hover)
    }
}

final class AICitationPreview: NSObject, NSPopoverDelegate {
    let popover = NSPopover()
    var openURL: ((URL) -> Void)?
    private var showTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var sourceURL: URL?
    private var overLink = false
    private var overPopover = false
    override init() {
        super.init()
        popover.behavior = .semitransient; popover.delegate = self
    }
    func enter(source: AISearchSource, rect: NSRect, web: NSView) {
        guard ["http", "https"].contains(source.url.scheme?.lowercased() ?? ""),
              source.url.user == nil, source.url.password == nil else { close(); return }
        closeTask?.cancel()
        if sourceURL == source.url && popover.isShown { overLink = true; return }
        close()
        sourceURL = source.url; overLink = true
        showTask = Task { @MainActor [weak self, weak web] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, let web, web.window != nil,
                  self.sourceURL == source.url, self.overLink,
                  web.bounds.intersection(web.visibleRect).intersects(rect) else { return }
            let content = AICitationPreviewContent(source: source, hover: { [weak self] in self?.hover($0) },
                open: { [weak self] in self?.openOriginal() })
            let host = NSHostingController(rootView: content)
            self.popover.contentViewController = host
            self.popover.contentSize = host.view.fittingSize
            self.popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            self.popover.show(relativeTo: rect.intersection(web.visibleRect), of: web, preferredEdge: .maxY)
        }
    }
    func leave(url: URL) {
        guard sourceURL == url else { return }
        overLink = false; showTask?.cancel()
        scheduleClose()
    }
    func hover(_ value: Bool) {
        overPopover = value
        if value { closeTask?.cancel() } else { scheduleClose() }
    }
    func openOriginal() {
        guard let sourceURL, popover.isShown else { return }
        openURL?(sourceURL); close()
    }
    private func scheduleClose() {
        closeTask?.cancel()
        closeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let self, !self.overLink, !self.overPopover else { return }
            self.close()
        }
    }
    func close() {
        showTask?.cancel(); showTask = nil
        closeTask?.cancel(); closeTask = nil
        sourceURL = nil; overLink = false; overPopover = false
        popover.close()
    }
    func popoverWillClose(_ notification: Notification) {
        showTask?.cancel(); closeTask?.cancel()
        sourceURL = nil; overLink = false; overPopover = false
    }
    deinit { showTask?.cancel(); closeTask?.cancel(); popover.close() }
}

// Embedded WebKit can miss DOM hover updates despite a correct native hit.
final class AIWebHoverTracker {
    private weak var web: WKWebView?
    private let world: WKContentWorld
    private let applyCursor: (NSCursor) -> Void
    private var inside = false
    private var revision = 0
    private var monitor: Any?
    init(web: WKWebView, world: WKContentWorld, applyCursor: @escaping (NSCursor) -> Void = { $0.set() }) {
        self.web = web; self.world = world; self.applyCursor = applyCursor
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseExited,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.update(event); return event
        }
    }
    private func update(_ event: NSEvent) {
        revision += 1
        let revision = revision
        guard let web, let window = web.window, let content = window.contentView else { return }
        let point = web.convert(event.locationInWindow, from: nil)
        let hovering = event.type == .mouseMoved || event.type == .mouseExited || event.type == .leftMouseUp
        let parentPoint = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        let hit = content.hitTest(parentPoint)
        let next = hovering && event.window === window && !web.isHiddenOrHasHiddenAncestor &&
            web.bounds.intersection(web.visibleRect).contains(point) &&
            (hit === web || hit?.isDescendant(of: web) == true)
        guard next || inside else { return }
        inside = next
        web.callAsyncJavaScript("""
            window.updateCitationHover?.(x,y);
            if (await window.updateChatHover?.(x,y)) return 'default';
            if (x == null || y == null) return null;
            const target = document.elementFromPoint(x,y);
            if (!target) return null;
            const style = getComputedStyle(target);
            if (style.cursor !== 'auto') return style.cursor;
            if (target.closest('textarea,input:not([type]),input:is([type="text"],[type="search"],[type="password"],[type="url"],[type="email"],[type="tel"])') ||
                target.isContentEditable) return 'text';
            if (target.closest('a[href],summary')) return 'pointer';
            if (style.webkitUserSelect === 'none') return 'default';
            // A caret can resolve to nearby text even when the pointer is in the margin.
            const range = document.caretRangeFromPoint?.(x,y);
            const text = range?.startContainer;
            if (text?.nodeType === Node.TEXT_NODE && target.contains(text)) {
              range.selectNodeContents(text);
              if (Array.from(range.getClientRects()).some(r=>x>=r.left && x<r.right && y>=r.top && y<r.bottom))
                return 'text';
            }
            return 'default';
            """,
            arguments: ["x": next ? (point.x / web.pageZoom) as Any : NSNull(),
                        "y": next ? ((web.isFlipped ? point.y : web.bounds.height-point.y) / web.pageZoom) as Any : NSNull()],
            in: nil, in: world) { [weak self, weak web] result in
                // A late result must not override the cursor at a newer position or in another view.
                guard let self, self.revision == revision, self.inside,
                      let web, web.window?.isKeyWindow == true, !web.isHiddenOrHasHiddenAncestor,
                      case .success(let value) = result, let style = value as? String,
                      let cursor = Self.cursor(for: style) else { return }
                self.applyCursor(cursor)
            }
    }
    private static func cursor(for style: String) -> NSCursor? {
        switch style {
        case "default": return .arrow
        case "text": return .iBeam
        case "vertical-text": return .iBeamCursorForVerticalLayout
        case "pointer": return .pointingHand
        case "grab": return .openHand
        case "grabbing": return .closedHand
        case "ns-resize", "row-resize": return .resizeUpDown
        case "ew-resize", "col-resize": return .resizeLeftRight
        case "crosshair": return .crosshair
        case "not-allowed", "no-drop": return .operationNotAllowed
        default: return nil
        }
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

struct AICitationHoverAnchor: NSViewRepresentable {
    let source: AISearchSource
    let openURL: (URL) -> Void
    final class Anchor: NSView {
        let preview = AICitationPreview()
        var source: AISearchSource?
        private var tracking: NSTrackingArea?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area); tracking = area
        }
        override func mouseEntered(with event: NSEvent) {
            if let source { preview.enter(source: source, rect: bounds, web: self) }
        }
        override func mouseExited(with event: NSEvent) {
            if let source { preview.leave(url: source.url) }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { preview.close() }
        }
    }
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        if view.source != source { view.preview.close() }
        view.source = source; view.preview.openURL = openURL
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.preview.close() }
}

final class AIMarkdownWindowWebView: WKWebView {
    var extendMenu: ((NSMenu) -> Void)?
    private var hoverTracker: AIWebHoverTracker?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        hoverTracker = window == nil ? nil : AIWebHoverTracker(web: self, world: .page)
    }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        extendMenu?(menu)
    }
}

final class AIMarkdownMenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func activate(_ sender: Any?) { run() }
}

final class AIMarkdownWebView: WKWebView {
    var mermaidLoaded = false
    var diagramRects: [NSRect] = []
    var extendMenu: ((NSMenu) -> Void)?
    private var eventMonitor: Any?
    private var hoverTracker: AIWebHoverTracker?
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        extendMenu?(menu)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        hoverTracker = nil
        guard window != nil else { return }
        hoverTracker = AIWebHoverTracker(web: self, world: .page)
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            guard let self, let window = self.window else { return event }
            let screenPoint = NSEvent.mouseLocation
            guard NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber else { return event }
            let point = window.convertPoint(fromScreen: screenPoint)
            guard self.forwardVerticalScroll(event, at: self.convert(point, from: nil)) else { return event }
            return nil
        }
    }
    override func scrollWheel(with event: NSEvent) {
        let viewport = bounds.intersection(visibleRect)
        let point = event.window === window && event.window != nil
            ? convert(event.locationInWindow, from: nil) : NSPoint(x: viewport.midX, y: viewport.midY)
        if !forwardVerticalScroll(event, at: point) {
            super.scrollWheel(with: event)
        }
    }
    deinit { if let eventMonitor { NSEvent.removeMonitor(eventMonitor) } }
    private func isContentHit(at point: NSPoint) -> Bool {
        guard !isHiddenOrHasHiddenAncestor, bounds.intersection(visibleRect).contains(point),
              let window, let content = window.contentView else { return false }
        let windowPoint = convert(point, to: nil)
        let parentPoint = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
        guard let hit = content.hitTest(parentPoint) else { return false }
        return hit === self || hit.isDescendant(of: self)
    }
    @discardableResult
    func forwardVerticalScroll(_ event: NSEvent, at point: NSPoint) -> Bool {
        guard isContentHit(at: point),
              abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return false }
        let pagePoint = NSPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
        guard !diagramRects.contains(where: { $0.contains(pagePoint) }) else { return false }
        var parent = superview
        while let view = parent {
            if let scroll = view as? NSScrollView {
                NotificationCenter.default.post(name: .aiChatUserScroll, object: scroll)
                if event.momentumPhase.isEmpty { scroll.scrollWheel(with: event) }
                else { scroll.scrollAIWheelContents(with: event) }
                return true
            }
            parent = view.superview
        }
        return false
    }
}

struct AIMarkdownView: View {
    let text: String
    var sources: [AISearchSource] = []
    let openURL: (URL) -> Void
    var quote: ((String) -> Void)?
    @State private var height: CGFloat = 40
    static func asset(_ name: String) -> String? {
        let filename = name == "mermaid.js" ? "mermaid.lzma" : name + ".lzma"
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("markdown/" + filename),
              let packed = NSData(contentsOf: url), let data = try? packed.decompressed(using: .lzma) else { return nil }
        return String(data: data as Data, encoding: .utf8)
    }
    private static let scripts: (String, String)? = {
        guard let marked = asset("marked.js"), let purify = asset("purify.js") else { return nil }
        return (marked, purify)
    }()
    private static let mermaidSource = asset("mermaid.js") ?? ""
    private static let tableSource = asset("tables.js") ?? ""
    private static let chatSource = asset("chat.js") ?? ""
    private static let mathSource = (asset("katex.js") ?? "") + "\n" + (asset("math.js") ?? "")
    static func render(_ text: String, web: WKWebView, sources: [AISearchSource] = [], quoteEnabled: Bool = false) {
        Task { @MainActor in
            PerchTheme.shared.update(web)
            let needsMermaid = text.contains("mermaid") && (web as? AIMarkdownWebView)?.mermaidLoaded != true
            do {
                _ = try await web.callAsyncJavaScript("""
                if (source && !window.mermaid) {
                  const script = document.createElement('script'); script.textContent = source; document.head.append(script);
                }
                if (window.mermaid) {
                  window.perchDiagramColors = colors;
                  mermaid.initialize({startOnLoad:false,securityLevel:'strict',maxTextSize:32000,
                    theme:'base',themeVariables:{primaryColor:colors.mint,secondaryColor:colors.sidebar,
                      tertiaryColor:colors.mint,primaryTextColor:colors.ink,primaryBorderColor:colors.line,
                      lineColor:colors.accent,actorBkg:colors.mint,actorBorder:colors.line,
                      fontFamily:'-apple-system,sans-serif',fontSize:'13px'},flowchart:{htmlLabels:false}});
                }
                window.citationSources = sources;
                window.quoteEnabled = quoteEnabled;
                return await renderMarkdown(text);
                """, arguments: ["text": text, "source": needsMermaid ? mermaidSource : "",
                    "quoteEnabled": quoteEnabled,
                    "colors": PerchTheme.shared.selection.webColors,
                    "sources": sources.map { ["title": $0.title, "url": $0.url.absoluteString, "excerpt": $0.excerpt ?? ""] }], in: nil, contentWorld: .page)
                if needsMermaid { (web as? AIMarkdownWebView)?.mermaidLoaded = true }
            } catch {}
        }
    }
    static func webView(handler: WKScriptMessageHandler, embedded: Bool = true) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(handler, name: "markdown")
        let web: WKWebView = embedded ? AIMarkdownWebView(frame: .zero, configuration: config)
            : AIMarkdownWindowWebView(frame: .zero, configuration: config)
        if let coordinator = handler as? Coordinator {
            let extend: (NSMenu) -> Void = { [weak coordinator] menu in
                _ = coordinator?.extendTableMenu(menu, before: menu.items.count)
            }
            if let view = web as? AIMarkdownWebView { view.extendMenu = extend }
            else if let view = web as? AIMarkdownWindowWebView { view.extendMenu = extend }
        }
        web.setValue(false, forKey: "drawsBackground")
        PerchTheme.shared.register(web)
        guard let (marked, purify) = scripts else {
            web.loadHTMLString("<p>Markdown 组件缺失，请重新安装应用。</p>", baseURL: nil)
            return web
        }
        web.loadHTMLString("""
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:;">
        <style>
        :root {color-scheme:light;\(ThemeColor.blue.webColors.sorted { $0.key < $1.key }.map { "--perch-\($0.key):\($0.value);" }.joined())} *{box-sizing:border-box}
        html,body{margin:0;padding:0;background:transparent;color:var(--perch-ink);font:var(--perch-chat-font-size,14px)/1.65 -apple-system,BlinkMacSystemFont,sans-serif;overflow:hidden}
        #content{overflow-wrap:anywhere;padding-bottom:2px} #content>:first-child{margin-top:0} #content>:last-child{margin-bottom:0}
        h1,h2,h3{font-size:1.3em;line-height:1.4;margin:14px 0 8px} p,ul,ol{margin:8px 0}
        ul,ol{padding-left:22px} a{color:var(--perch-accent)} blockquote{margin:10px 0;padding:2px 12px;border-left:3px solid var(--perch-line);color:var(--perch-muted);background:var(--perch-hover)}
        code{font:calc(var(--perch-chat-font-size,14px) * 12 / 13)/1.6 ui-monospace,SFMono-Regular,Menlo,monospace;background:var(--perch-hover);border-radius:4px;padding:2px 4px;box-decoration-break:clone;-webkit-box-decoration-break:clone}
        pre{position:relative;overflow-x:auto;background:var(--perch-hover);padding:calc(34px + (var(--perch-chat-font-size,14px) - 14px) * 1.2) 12px 12px;border-radius:8px;margin:10px 0}
        pre[data-language]::before{content:attr(data-language);position:absolute;top:8px;left:12px;max-width:calc(100% - 152px);overflow:hidden;text-overflow:ellipsis;white-space:nowrap;color:var(--perch-muted);font-size:calc(var(--perch-chat-font-size,14px) * 11 / 13);line-height:1.5}
        .code-tools{position:absolute;right:8px;top:6px;display:flex;flex-direction:row-reverse;gap:6px}
        pre code{background:none;padding:0;white-space:pre;overflow-wrap:normal} pre button{border-radius:5px;background:white;color:var(--perch-accent);padding:2px 8px;font:calc(var(--perch-chat-font-size,14px) * 11 / 13) -apple-system;white-space:nowrap;cursor:pointer}
        .table-wrap{overflow-x:auto;-webkit-mask-image:linear-gradient(to right,#000 0,#000 100%);mask-image:linear-gradient(to right,#000 0,#000 100%)}
        .table-wrap.can-scroll-left{-webkit-mask-image:linear-gradient(to right,transparent 0,#000 18px,#000 100%);mask-image:linear-gradient(to right,transparent 0,#000 18px,#000 100%)}
        .table-wrap.can-scroll-right{-webkit-mask-image:linear-gradient(to right,#000 0,#000 calc(100% - 18px),transparent 100%);mask-image:linear-gradient(to right,#000 0,#000 calc(100% - 18px),transparent 100%)}
        .table-wrap.can-scroll-left.can-scroll-right{-webkit-mask-image:linear-gradient(to right,transparent 0,#000 18px,#000 calc(100% - 18px),transparent 100%);mask-image:linear-gradient(to right,transparent 0,#000 18px,#000 calc(100% - 18px),transparent 100%)}
        .table-frame{display:inline-block;min-width:100%;margin:8px 0;border:1px solid var(--perch-line);border-radius:10px;overflow:hidden;background:var(--perch-paper,#fff);vertical-align:top}
        table{border-collapse:collapse;font-size:calc(var(--perch-chat-font-size,14px) * 12 / 13);min-width:100%;margin:0}
        .table-tools{display:flex;flex-wrap:wrap;gap:6px;padding-top:5px} .table-tools button,th button{font:calc(var(--perch-chat-font-size,14px) * 11 / 13) -apple-system;color:var(--perch-accent);border-radius:5px;background:white;padding:3px 7px;cursor:pointer}
        th button{border:0;background:none;text-align:left;padding:0;width:100%;font:inherit;font-weight:600}
        th[aria-sort=ascending] button::after{content:' ↑'} th[aria-sort=descending] button::after{content:' ↓'}
        .source-citation{font-size:calc(var(--perch-chat-font-size,14px) * 11 / 13);padding:3px 0;color:var(--perch-muted);text-decoration:underline dashed;text-underline-offset:3px}
        #quote-selection{position:fixed;z-index:1000;border-radius:7px;background:white;color:var(--perch-accent);padding:5px 10px;font:12px -apple-system;box-shadow:0 2px 8px #0002;cursor:pointer}
        .table-frame th,.table-frame td{border:0;border-right:1px solid var(--perch-line);border-bottom:1px solid var(--perch-line);padding:6px 8px;text-align:left;overflow-wrap:break-word}
        .table-frame th{white-space:nowrap}
        .table-frame th:last-child,.table-frame td:last-child{border-right:0}
        .table-frame tbody tr:last-child td{border-bottom:0}
        th,td{border:1px solid var(--perch-line);padding:6px 8px;text-align:left} th{background:var(--perch-hover)} hr{border:0;border-top:1px solid var(--perch-line)}
        input[type=checkbox]{accent-color:var(--perch-accent)} img{max-width:100%}
        \(AIDiagram.assets.style)
        \(InternalPage.buttonStyle)
        </style></head><body><div id="content"></div>
        <script>\(marked)</script><script>\(purify)</script><script>\(mathSource)</script><script>\(AIDiagram.assets.script)</script>
        <script>\(tableSource)</script><script>\(chatSource)</script><script>
        window.nativeCitationHover = \(embedded ? "true" : "false");
        let renderRevision = 0, diagramID = 0;
        window.renderMarkdown = async text => {
          const revision = ++renderRevision;
          const root = document.getElementById('content');
          if (window.answerSelection?.()) {
            window.pendingMarkdown = text; return;
          }
          window.pendingMarkdown = null;
          window.webkit.messageHandlers.markdown.postMessage({citation:{action:'clear'}});
          perchRenderMarkdown(root, text, {gfm:true, breaks:true}, {USE_PROFILES:{html:true}, FORBID_TAGS:['style','form','iframe','img'], FORBID_ATTR:['style']});
          window.updateDiagramBounds?.();
          root.querySelectorAll('pre').forEach(pre => {
            const code = pre.querySelector('code'), button = document.createElement('button');
            const language = Array.from(code?.classList || []).find(x=>x.startsWith('language-'))?.slice(9) || '';
            if (language) pre.dataset.language = language;
            const tools = document.createElement('div'); tools.className = 'code-tools';
            button.textContent = '复制代码';
            button.onclick = () => { window.webkit.messageHandlers.markdown.postMessage({copy:code?.textContent || ''}); button.textContent='已复制'; };
            tools.append(button); pre.prepend(tools);
            if (code && !code.classList.contains('language-mermaid')) {
              const save = document.createElement('button');
              save.textContent = '另存为';
              save.onclick = () => window.webkit.messageHandlers.markdown.postMessage({saveCode:code.textContent, language});
              tools.append(save);
            }
          });
          root.querySelectorAll('table').forEach(enhanceTable);
          root.querySelectorAll('a').forEach(link => {if (!/^https?:/i.test(link.href)) link.removeAttribute('href')});
          enhanceCitations(root, window.citationSources || []);
          const diagrams = Array.from(root.querySelectorAll('pre code.language-mermaid'));
          if (diagrams.length) await new Promise(resolve => setTimeout(resolve, 180));
          for (const code of diagrams) {
            if (revision !== renderRevision || !code.isConnected) return;
            const id = 'perchDiagram' + (++diagramID);
            try {
              const result = await mermaid.render(id, code.textContent);
              if (revision !== renderRevision || !code.isConnected) return;
              const diagram = makeDiagram(result.svg, code.textContent);
              code.parentElement.replaceWith(diagram);
            } catch (_) {
              // Incomplete streamed diagrams remain readable and copyable as code.
            } finally { document.getElementById('d' + id)?.remove(); }
          }
        };
        window.updateDiagramBounds = () => window.webkit.messageHandlers.markdown.postMessage({
          diagramRects:Array.from(document.querySelectorAll('.diagram-image')).filter(image => !image.hidden)
            .map(image => {const r=image.getBoundingClientRect();return {x:r.x,y:r.y,width:r.width,height:r.height};})
        });
        new ResizeObserver(() => {
          window.webkit.messageHandlers.markdown.postMessage({height:document.getElementById('content').getBoundingClientRect().height});
          updateDiagramBounds();
        }).observe(document.getElementById('content'));
        </script></body></html>
        """, baseURL: nil)
        return web
    }
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private struct TableMenuContext {
            let id: String
            let cell: String
            let hasSelection: Bool
            let canExpand: Bool
            let recordedAt: TimeInterval
        }
        private var pendingTableContext: TableMenuContext?
        private weak var tableMenuWeb: WKWebView?
        var height: Binding<CGFloat>
        var text = ""
        var sources: [AISearchSource] = []
        var quote: ((String) -> Void)?
        var tableResize: ((String, [Double]) -> Void)?
        var openURL: ((URL) -> Void)? {
            didSet { citationPreview.openURL = openURL }
        }
        var loaded = false
        weak var container: MarkdownContainer?
        weak var scroll: NSScrollView?
        var web: WKWebView?
        var observers: [NSObjectProtocol] = []
        var scheduled = false
        var unloadTask: Task<Void, Never>?
        let citationPreview = AICitationPreview()
        init(height: Binding<CGFloat>) { self.height = height }
        func scheduleVisibility() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.refreshVisibility()
            }
        }
        func refreshVisibility() {
            guard let container, container.window != nil, container.bounds.width > 0 else { return }
            if scroll == nil {
                var parent = container.superview
                while let view = parent {
                    if let value = view as? NSScrollView { scroll = value; break }
                    parent = view.superview
                }
                if let scroll {
                    scroll.contentView.postsBoundsChangedNotifications = true
                    observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                        object: scroll.contentView, queue: .main) { [weak self] _ in
                            self?.citationPreview.close()
                            self?.web?.evaluateJavaScript("window.updateCitationHover?.(null,null);", completionHandler: nil)
                            self?.scheduleVisibility()
                        })
                    if let document = scroll.documentView {
                        document.postsFrameChangedNotifications = true
                        observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                            object: document, queue: .main) { [weak self] _ in self?.scheduleVisibility() })
                    }
                }
            }
            // Keep measured height when unloading; only render near the viewport.
            let visible = nearViewport()
            if visible { unloadTask?.cancel(); unloadTask = nil }
            if visible && web == nil {
                let view = AIMarkdownView.webView(handler: self)
                web = view; loaded = false
                view.navigationDelegate = self
                view.frame = container.bounds
                view.autoresizingMask = [.width, .height]
                container.addSubview(view)
            } else if !visible, web != nil, unloadTask == nil {
                // Let bookmark corrections settle before discarding a rendered answer.
                unloadTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.unloadTask = nil
                    if !self.nearViewport() { self.unload() }
                }
            }
            if let web, loaded {
                let rect = web.visibleRect
                let top = web.isFlipped ? rect.minY : web.bounds.height - rect.maxY
                web.callAsyncJavaScript("window.quoteViewport={top,bottom};window.updateQuoteSelection?.();",
                    arguments: ["top": top, "bottom": top + rect.height], in: nil, in: .page, completionHandler: nil)
            }
        }
        func nearViewport() -> Bool {
            guard let container, container.window != nil else { return false }
            guard let scroll, let document = scroll.documentView else { return true }
            return container.convert(container.bounds, to: document)
                .intersects(scroll.contentView.bounds.insetBy(dx: 0, dy: -600))
        }
        func unload() {
            citationPreview.close()
            web?.configuration.userContentController.removeScriptMessageHandler(forName: "markdown")
            web?.navigationDelegate = nil
            web?.stopLoading()
            web?.removeFromSuperview()
            web = nil; loaded = false
        }
        func stop() {
            unloadTask?.cancel(); unloadTask = nil
            unload()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            scroll = nil
        }
        deinit {
            unloadTask?.cancel()
            observers.forEach(NotificationCenter.default.removeObserver)
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
            handle(body, web: message.webView)
        }
        func handle(_ body: [String: Any], web: WKWebView?) {
            if let context = body["tableContext"] as? [String: Any],
               let id = context["id"] as? String, !id.isEmpty,
               let cell = context["cell"] as? String {
                pendingTableContext = TableMenuContext(id: id, cell: cell,
                    hasSelection: context["hasSelection"] as? Bool == true,
                    canExpand: context["canExpand"] as? Bool == true,
                    recordedAt: ProcessInfo.processInfo.systemUptime)
                tableMenuWeb = web
            }
            if let resize = body["tableResize"] as? [String: Any],
               let key = resize["key"] as? String, let widths = resize["widths"] as? [Double] {
                tableResize?(key, widths)
            }
            if let selected = body["quote"] as? String,
               !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, selected.count <= 12000 {
                quote?(selected)
            }
            if let citation = body["citation"] as? [String: Any] {
                if citation["action"] as? String == "clear" { citationPreview.close() }
                else if let address = citation["url"] as? String,
                        let url = URLInput.parse(address, search: false) {
                    let source = sources.first(where: { $0.url.absoluteString == address })
                        ?? AISearchSource(title: String((citation["title"] as? String ?? url.host ?? address).prefix(512)), url: url)
                    if citation["action"] as? String == "leave" { citationPreview.leave(url: source.url) }
                    else if citation["action"] as? String == "enter", let web,
                            let x = citation["x"] as? Double, let y = citation["y"] as? Double,
                            let width = citation["width"] as? Double, let height = citation["height"] as? Double,
                            [x, y, width, height].allSatisfy({ $0.isFinite }), width > 0, height > 0 {
                        let rect = InternalPage.nativeRect(NSRect(x: x, y: y, width: width, height: height), web: web)
                        citationPreview.enter(source: source, rect: rect, web: web)
                    }
                }
            }
            if let rects = body["diagramRects"] as? [[String: Double]], let web = web as? AIMarkdownWebView {
                web.diagramRects = rects.compactMap { rect in
                    guard let x = rect["x"], let y = rect["y"], let width = rect["width"], let height = rect["height"],
                          [x, y, width, height].allSatisfy({ $0.isFinite }), width > 0, height > 0 else { return nil }
                    return NSRect(x: x, y: y, width: width, height: height)
                }
            }
            if let value = body["height"] as? Double, value.isFinite {
                let value = CGFloat(max(24, min(value, 100000)))
                if abs(height.wrappedValue - value) > 1 { height.wrappedValue = value }
            }
            if let copy = body["copy"] as? String {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(copy, forType: .string)
            }
            if let rows = body["table"] as? [[String]] {
                let key = body["tableKey"] as? String
                let save = tableResize
                _ = AITable.open(rows: rows, from: web?.window, widths: body["tableWidths"] as? [Double],
                    onResize: { _, widths in if let key { save?(key, widths) } })
            }
            if let csv = body["csv"] as? String, csv.utf8.count <= 1024 * 1024 {
                AIGeneratedFile(name: "table.csv", content: "\u{FEFF}" + csv).saveAs(window: web?.window) { result in
                    if case .failure(let error) = result {
                        let alert = NSAlert(); alert.messageText = "导出失败"; alert.informativeText = error.localizedDescription; alert.runModal()
                    }
                }
            }
            if let code = body["saveCode"] as? String, code.utf8.count <= 256 * 1024 {
                let extensions = ["python": "py", "py": "py", "javascript": "js", "js": "js", "typescript": "ts",
                                  "bash": "sh", "shell": "sh", "sh": "sh", "zsh": "zsh", "html": "html", "css": "css",
                                  "json": "json", "yaml": "yaml", "yml": "yml", "markdown": "md", "md": "md",
                                  "csv": "csv", "sql": "sql", "swift": "swift", "go": "go", "rust": "rs"]
                let file = AIGeneratedFile(name: "code." + (extensions[body["language"] as? String ?? ""] ?? "txt"), content: code)
                file.saveAs(window: web?.window) { result in
                    if case .failure(let error) = result {
                        let alert = NSAlert(); alert.messageText = "保存失败"; alert.informativeText = error.localizedDescription
                        alert.runModal()
                    }
                }
            }
            if let svg = body["diagram"] as? String, let source = body["source"] as? String {
                _ = AIDiagram.open(svg: svg, source: source, from: web?.window)
            }
            if let web { AIDiagram.showContextMenu(body, web: web) }
        }
        @discardableResult
        func extendTableMenu(_ menu: NSMenu, before index: Int) -> Int {
            let recordedAt = ProcessInfo.processInfo.systemUptime
            guard let context = pendingTableContext, recordedAt - context.recordedAt <= 2 else {
                pendingTableContext = nil
                return index
            }
            pendingTableContext = nil
            var at = index
            if !menu.items.isEmpty {
                menu.insertItem(.separator(), at: at); at += 1
            }
            let header = NSMenuItem(title: "表格", action: nil, keyEquivalent: "")
            header.isEnabled = false
            header.attributedTitle = NSAttributedString(string: "表格", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            menu.insertItem(header, at: at); at += 1
            var actions: [(String, String, () -> Void)] = []
            if !context.hasSelection && !context.cell.isEmpty {
                actions.append(("复制单元格", "doc.on.doc", {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(context.cell, forType: .string)
                }))
            }
            actions.append(("复制表格", "tablecells", { [weak self] in
                self?.runTableAction("copyTable", id: context.id)
            }))
            actions.append(("导出 CSV", "square.and.arrow.up", { [weak self] in
                self?.runTableAction("csv", id: context.id)
            }))
            if context.canExpand {
                actions.append(("展开", "arrow.up.left.and.arrow.down.right", { [weak self] in
                    self?.runTableAction("expand", id: context.id)
                }))
            }
            for (title, symbol, run) in actions {
                menu.insertItem(tableMenuItem(title, symbol, run), at: at); at += 1
            }
            return at
        }
        private func tableMenuItem(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> NSMenuItem {
            let action = AIMarkdownMenuAction(run)
            let item = NSMenuItem(title: title, action: #selector(AIMarkdownMenuAction.activate(_:)), keyEquivalent: "")
            item.target = action; item.representedObject = action
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.showImageIfSupported()
            return item
        }
        private func runTableAction(_ action: String, id: String) {
            guard let web = tableMenuWeb else { return }
            let world: WKContentWorld = web is AIChatWebView ? .defaultClient : .page
            web.callAsyncJavaScript("window.perchTableAction?.(id, action);",
                arguments: ["id": id, "action": action], in: nil, in: world, completionHandler: nil)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            PerchTheme.shared.update(webView)
            loaded = true; AIMarkdownView.render(text, web: webView, sources: sources, quoteEnabled: quote != nil)
            scheduleVisibility()
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                if let safeURL = URLInput.parse(url.absoluteString, search: false) { openURL?(safeURL) }
                decisionHandler(.cancel)
            } else { decisionHandler(.allow) }
        }
    }
    final class MarkdownContainer: NSView {
        var refresh: (() -> Void)?
        override var isFlipped: Bool { true }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); refresh?() }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); refresh?() }
        override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); refresh?() }
    }
    var body: some View { SizedMarkdown(text: text, sources: sources, openURL: openURL, quote: quote, height: $height).frame(height: height) }
    struct SizedMarkdown: NSViewRepresentable {
        let text: String
        var sources: [AISearchSource] = []
        let openURL: (URL) -> Void
        var quote: ((String) -> Void)?
        @Binding var height: CGFloat
        func makeCoordinator() -> Coordinator { Coordinator(height: $height) }
        func makeNSView(context: Context) -> MarkdownContainer {
            let view = MarkdownContainer()
            context.coordinator.container = view
            context.coordinator.text = text
            context.coordinator.sources = sources
            context.coordinator.openURL = openURL
            context.coordinator.quote = quote
            view.refresh = { [weak coordinator = context.coordinator] in coordinator?.scheduleVisibility() }
            return view
        }
        func updateNSView(_ view: MarkdownContainer, context: Context) {
            let quoteChanged = (context.coordinator.quote != nil) != (quote != nil)
            context.coordinator.quote = quote
            context.coordinator.openURL = openURL
            if context.coordinator.text != text || context.coordinator.sources != sources || quoteChanged {
                context.coordinator.text = text
                context.coordinator.sources = sources
                context.coordinator.citationPreview.close()
                if context.coordinator.loaded, let web = context.coordinator.web {
                    AIMarkdownView.render(text, web: web, sources: sources, quoteEnabled: quote != nil)
                }
            }
            context.coordinator.scheduleVisibility()
        }
        static func dismantleNSView(_ view: MarkdownContainer, coordinator: Coordinator) {
            view.refresh = nil
            coordinator.stop()
        }
    }
}
