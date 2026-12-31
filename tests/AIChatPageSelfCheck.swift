import AppKit
import SwiftUI
import WebKit

@MainActor
enum AIChatPageSelfCheck {
    final class BridgeRecorder: NSObject, WKScriptMessageHandler {
        weak var target: AIChatPageController?
        var actions: [[String: Any]] = []
        init(_ web: AIChatWebView) {
            target = web.controller
            super.init()
            let content = web.configuration.userContentController
            content.removeScriptMessageHandler(forName: "perchInternal", contentWorld: .defaultClient)
            content.add(self, contentWorld: .defaultClient, name: "perchInternal")
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if let body = message.body as? [String: Any] {
                actions.append(body); if actions.count > 20 { actions.removeFirst() }
            }
            target?.userContentController(userContentController, didReceive: message)
        }
    }
    static func find(_ view: NSView) -> AIChatWebView? {
        if let web = view as? AIChatWebView, web.window != nil, !web.isHiddenOrHasHiddenAncestor { return web }
        return view.subviews.lazy.compactMap(find).first
    }
    static func ready(_ panel: Panel) async throws -> AIChatWebView {
        try await AISelfCheck.wait {
            panel.contentView?.layoutSubtreeIfNeeded()
            guard let web = panel.contentView.flatMap(find), web.controller?.ready == true,
                  web.bounds.width > 100, web.bounds.height > 100 else { return false }
            var ancestor = web.superview
            while let view = ancestor {
                if let container = view as? ChatContentContainer {
                    return container.tabID == container.store?.selected
                }
                ancestor = view.superview
            }
            return true
        }
        let web = find(panel.contentView!)!
        _ = try await web.callAsyncJavaScript("""
            for(let i=0;!document.querySelector('#composer');i++){
                if(i>100)throw new Error('Chat composer missing');
                await new Promise(resolve=>setTimeout(resolve,20));
            }
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        return web
    }
    static let composerSelectionJS = """
    function composerOffsets() {
      const editor=document.getElementById('composer'), selection=getSelection();
      if (!editor || !selection?.rangeCount) return [];
      const range=selection.getRangeAt(0);
      if (!editor.contains(range.startContainer) || !editor.contains(range.endContainer)) return [];
      const prefix=document.createRange(); prefix.selectNodeContents(editor);
      prefix.setEnd(range.startContainer,range.startOffset); const start=prefix.toString().length;
      prefix.setEnd(range.endContainer,range.endOffset); return [start,prefix.toString().length];
    }
    """ + "\n"
    static func selectComposer(_ web: WKWebView, start: Int = 0, end: Int? = nil) async throws {
        _ = try await web.callAsyncJavaScript("""
        const editor=document.getElementById('composer'), range=document.createRange();
        range.selectNodeContents(editor);
        if (end !== null) {
          const text=editor.firstChild;
          range.setStart(text,start); range.setEnd(text,end);
        }
        const selection=getSelection(); selection.removeAllRanges(); selection.addRange(range);
        """, arguments: ["start": start, "end": end.map { $0 as Any } ?? NSNull()], in: nil, contentWorld: .page)
    }
    static func check(_ web: WKWebView, _ expression: String, _ message: String,
                      arguments: [String: Any] = [:], line: UInt = #line) async throws {
        guard try await web.callAsyncJavaScript(composerSelectionJS + "return (" + expression + ");", arguments: arguments,
                                                in: nil, contentWorld: .defaultClient) as? Bool == true else {
            let focus = try? await web.evaluateJavaScript("""
                JSON.stringify({active:document.activeElement.id,focused:document.hasFocus(),
                    visible:document.activeElement.matches(':focus-visible')})
                """)
            throw PerchError("HTML Chat \(line): \(message); key=\(web.window?.isKeyWindow == true), focus=\(focus ?? "nil")")
        }
    }
    static func waitFor(_ web: WKWebView, _ expression: String, arguments: [String: Any] = [:],
                        timeout: TimeInterval = 8, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (try? await web.callAsyncJavaScript(composerSelectionJS + "return (" + expression + ");", arguments: arguments,
                                                  in: nil, contentWorld: .defaultClient)) as? Bool == true { return }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        throw PerchError("HTML Chat \(line): timed out waiting for \(expression)")
    }
    static func clickDOM(_ selector: String, label: String? = nil, web: WKWebView) async throws {
        let target = """
            [...document.querySelectorAll(selector)].find(e=>
                (label===null || e.textContent===label) && !e.matches(':disabled') && !e.closest('[hidden],[inert]'))
            """
        let arguments: [String: Any] = ["selector": selector, "label": label.map { $0 as Any } ?? NSNull()]
        try await waitFor(web, "Boolean(\(target))", arguments: arguments)
        _ = try await web.callAsyncJavaScript("""
            const control=\(target);
            if(!control)throw new Error('Inactive control: '+selector);
            control.click();
            """, arguments: arguments, in: nil, contentWorld: .page)
    }
    static func reduceMotion(_ web: WKWebView, world: WKContentWorld? = nil) async throws {
        _ = try await web.callAsyncJavaScript("""
            const original=Object.getOwnPropertyDescriptor(MediaQueryList.prototype,'matches');
            Object.defineProperty(MediaQueryList.prototype,'matches',{configurable:true,get() {
                return this.media==='(prefers-reduced-motion: reduce)' || original.get.call(this);
            }});
            """, arguments: [:], in: nil, contentWorld: world ?? .defaultClient)
    }
    static func type(_ value: String, fixture: HomePageFixture, web: WKWebView) async throws {
        try await fixture.click("#composer", web: web)
        try await selectComposer(web)
        guard let input = fixture.panel.firstResponder as? NSTextInputClient else { throw PerchError("Chat input lost native focus") }
        input.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitFor(web, "document.getElementById('composer').textContent===value", arguments: ["value": value])
    }
    static func resizeTable(_ web: WKWebView, world: WKContentWorld) async throws {
        guard let window = web.window else { throw PerchError("Table resize window missing") }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        try await AISelfCheck.wait { window.isKeyWindow && NSApp.isActive }
        let point = try await web.callAsyncJavaScript("""
            const table=document.querySelector('table'), handle=table.querySelectorAll('.table-resize')[1];
            handle.scrollIntoView({block:'center',inline:'nearest'});
            window.resizeBefore={widths:[...table.tHead.rows[0].cells].map(c=>c.getBoundingClientRect().width),
              sort:table.tHead.rows[0].cells[1].getAttribute('aria-sort'),text:table.textContent};
            const r=handle.getBoundingClientRect(), x=r.x+r.width/2, y=r.y+r.height/2;
            return {x,y,hit:document.elementFromPoint(x,y)===handle};
            """, arguments: [:], in: nil, contentWorld: world) as! [String: Any]
        guard point["hit"] as? Bool == true else { throw PerchError("Column resize handle cannot receive mouse events") }
        let x = point["x"] as! Double, y = point["y"] as! Double
        for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 70.0),
                               (.leftMouseDragged, 140.0), (.leftMouseUp, 140.0)] {
            let location = web.convert(NSPoint(x: x + offset, y: web.isFlipped ? y : web.bounds.height - y), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        let valid = try await web.callAsyncJavaScript("""
            const table=document.querySelector('table'), cells=[...table.tHead.rows[0].cells];
            const widths=cells.map(c=>c.getBoundingClientRect().width);
            return Math.abs(widths[1]-resizeBefore.widths[1]-140)<2 &&
              Math.abs(widths[0]-resizeBefore.widths[0])<2 &&
              Math.abs(table.tBodies[0].rows[0].cells[1].getBoundingClientRect().width-widths[1])<1 &&
              cells[1].getAttribute('aria-sort')===resizeBefore.sort && table.textContent===resizeBefore.text &&
              !document.querySelector('.table-resizing,.table-resize.dragging');
            """, arguments: [:], in: nil, contentWorld: world) as? Bool
        guard valid == true else { throw PerchError("Native column drag changed another column, sorting, content or drag cleanup") }
        let keyboard = try await web.callAsyncJavaScript("""
            const table=document.querySelector('table'), handle=table.querySelectorAll('.table-resize')[1];
            for(let i=0;i<150;i++)handle.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowLeft',bubbles:true}));
            const minimum=table.tHead.rows[0].cells[1].getBoundingClientRect().width;
            const row=table.tBodies[0].rows[0], narrowHeight=row.getBoundingClientRect().height;
            for(let i=0;i<150;i++)handle.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',bubbles:true}));
            handle.dispatchEvent(new KeyboardEvent('keyup',{key:'ArrowRight',bubbles:true}));
            const wrap=table.closest('.table-wrap');
            return Math.abs(minimum-64)<2 && wrap.scrollWidth>wrap.clientWidth &&
              table.tHead.rows[0].cells[1].getAttribute('aria-sort')===resizeBefore.sort &&
              (row.cells[1].textContent.length<20 || row.getBoundingClientRect().height<narrowHeight);
            """, arguments: [:], in: nil, contentWorld: world) as? Bool
        guard keyboard == true else { throw PerchError("Table minimum width, keyboard adjustment or horizontal overflow failed") }
        print("PASS: native table column drag, independent widths, sort/content preservation, minimum width and horizontal scrolling")
    }
    static func tablePersistence(_ original: AISession) async throws {
        let storageOnly = CommandLine.arguments.contains("--table-storage-only")
        func adjust(_ web: WKWebView) async throws {
            if !storageOnly { try await resizeTable(web, world: .page); return }
            _ = try await web.callAsyncJavaScript("""
                const handle=document.querySelectorAll('.table-resize')[1];
                for(let i=0;i<150;i++)handle.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowLeft',bubbles:true}));
                for(let i=0;i<150;i++)handle.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',bubbles:true}));
                handle.dispatchEvent(new KeyboardEvent('keyup',{key:'ArrowRight',bubbles:true}));
                """, arguments: [:], in: nil, contentWorld: .page)
        }
        let suite = "dev.perch.table-storage.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("conversations.json"), owner = AIController.homeID
        let other = AISession(messages: [AIMessage(role: "assistant", text: "另一个对话")])
        var legacy = original
        for index in legacy.messages.indices { legacy.messages[index].tableWidths = nil }
        let assistant = legacy.messages.firstIndex(where: { $0.role == "assistant" })!
        legacy.messages[assistant].text += "\n\n| 名称 | 数值 |\n| --- | --- |\n| Gamma | 3 |"
        try JSONEncoder().encode(AIConversationArchive(conversations: [legacy.id: legacy, other.id: other],
            tabs: [owner: legacy.id])).write(to: file)
        let ai = AIController(defaults: defaults, conversationDirectory: directory), store = Store(defaults: defaults)
        precondition(ai.save(AIConfiguration(provider: .custom, baseURL: "http://127.0.0.1:9/v1", model: "fixture"), key: "synthetic-key"))
        let target = legacy.messages.first(where: { $0.role == "assistant" })!
        let key = #"[0,["名称","数值"]]"#, secondKey = #"[1,["名称","数值"]]"#
        guard ai.sessions[owner]?.messages.first(where: { $0.id == target.id })?.tableWidths == nil else {
            throw PerchError("Old conversation archive did not load")
        }
        ai.rememberTableWidths(conversationID: legacy.id, messageID: target.id, key: key, widths: [180,240])
        ai.rememberTableWidths(conversationID: legacy.id, messageID: target.id, key: secondKey, widths: [220,320])
        ai.rememberTableWidths(conversationID: legacy.id, messageID: target.id, key: key, widths: [64, .infinity])
        let panel = Panel(contentRect: NSRect(x: 140, y: 100, width: 950, height: 760),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false; panel.level = .floating
        let host = NSHostingView(rootView: AIChatSidebar(store: store, ai: ai, fullPage: true, owner: owner, close: {}).defaultAppStorage(defaults))
        panel.contentView = host; panel.makeKeyAndOrderFront(nil)
        defer {
            panel.orderOut(nil); panel.contentView = nil
            defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory)
        }
        let web = try await ready(panel)
        try await waitFor(web, "document.querySelector('col')?.style.width==='180px'")
        try await check(web, "document.querySelectorAll('col')[1].style.width==='240px'", "存档列宽没有恢复")
        try await check(web, """
            document.querySelectorAll('table').length===2 &&
            document.querySelectorAll('table')[1].querySelector('col').style.width==='220px' &&
            document.querySelectorAll('table')[1].querySelectorAll('col')[1].style.width==='320px'
            """, "相同表头的多个表格串用了列宽")
        _ = try await web.callAsyncJavaScript("""
            const table=document.querySelector('.markdown table');
            window.perchTableAction?.(table?.dataset.perchTable, 'expand');
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AISelfCheck.wait { NSApp.windows.contains(where: { ($0.delegate as? AITable)?.loaded == true }) }
        let viewer = NSApp.windows.compactMap { $0.delegate as? AITable }.first(where: { $0.loaded })!
        defer { viewer.window.close() }
        guard try await viewer.web.evaluateJavaScript("document.querySelectorAll('col')[1].style.width==='240px'") as? Bool == true else {
            throw PerchError("Expanded viewer did not inherit saved widths")
        }
        let otherOwner = ai.resumeConversation(other.id, tab: owner)
        host.rootView = AIChatSidebar(store: store, ai: ai, fullPage: true, owner: otherOwner, close: {}).defaultAppStorage(defaults)
        try await waitFor(web, "document.querySelector('.markdown')?.textContent.includes('另一个对话')")
        try await adjust(viewer.web)
        try await AISelfCheck.wait {
            ai.conversations[legacy.id]?.messages.first(where: { $0.id == target.id })?.tableWidths?[key]?[1] == 1564
        }
        let restored = AIController(defaults: defaults, conversationDirectory: directory)
        guard let saved = restored.conversations[legacy.id]?.messages.first(where: { $0.id == target.id })?.tableWidths,
              saved[key] == [180,1564], saved[secondKey] == [220,320],
              restored.conversations[other.id]?.messages.first?.tableWidths == nil,
              restored.conversations[legacy.id]?.updated == legacy.updated else {
            throw PerchError("Disk restart lost widths, mixed tables/conversations or reordered history")
        }
        host.rootView = AIChatSidebar(store: store, ai: ai, fullPage: true, owner: owner, close: {}).defaultAppStorage(defaults)
        try await waitFor(web, "document.querySelectorAll('col')[1]?.style.width==='1564px'")
        ai.archiveConversations([legacy.id]); ai.deleteConversations([legacy.id])
        try await adjust(viewer.web)
        let deleted = AIController(defaults: defaults, conversationDirectory: directory)
        guard deleted.conversations[legacy.id] == nil, deleted.conversations[other.id] != nil else {
            throw PerchError("Expanded resize resurrected a deleted conversation")
        }
        print("PASS: legacy archive, disk restart, independent tables, switch-away expanded persistence, switch-back restore and deletion")
    }
    static func click(_ label: String, within selector: String, fixture: HomePageFixture, web: WKWebView) async throws {
        _ = try await web.callAsyncJavaScript("""
            document.querySelectorAll('[data-test-target]').forEach(e=>e.removeAttribute('data-test-target'));
            const button=[...document.querySelectorAll(selector+' button')].find(b=>b.textContent===label);
            if(!button)throw new Error('Missing button: '+label);
            button.dataset.testTarget='true';button.scrollIntoView({block:'center'});
            """, arguments: ["label": label, "selector": selector], in: nil, contentWorld: .defaultClient)
        try await fixture.click("[data-test-target]", web: web)
    }
    static func frame(_ label: String, web: WKWebView) async throws -> NSRect {
        let result = try await web.callAsyncJavaScript("""
            const element=[...document.querySelectorAll('[aria-label]')].find(e=>e.getAttribute('aria-label')===label && e.getClientRects().length);
            if(!element)throw new Error('Missing visible control: '+label);
            const r=element.getBoundingClientRect();return {x:r.x,y:r.y,width:r.width,height:r.height};
            """, arguments: ["label": label], in: nil, contentWorld: .defaultClient) as! [String: Double]
        let rect = NSRect(x: result["x"]!, y: web.isFlipped ? result["y"]! : web.bounds.height-result["y"]!-result["height"]!,
                          width: result["width"]!, height: result["height"]!)
        return web.window!.convertToScreen(web.convert(rect, to: nil))
    }
    static func wheel(_ delta: Int32, at point: NSPoint, web: WKWebView, window: NSWindow) async throws {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                            wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)!
        // CG-created NSEvents have no NSWindow; WebKit expects window coordinates.
        event.location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.height - point.y)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        web.scrollWheel(with: NSEvent(cgEvent: event)!)
        try await Task.sleep(nanoseconds: 60_000_000)
    }
    static func quoteControl(_ web: WKWebView, world: WKContentWorld? = nil) async throws {
        try await waitFor(web, """
            (()=>{const button=document.getElementById('quote-selection'),style=button&&getComputedStyle(button);
                return style && !button.hidden && style.visibility==='visible' && style.pointerEvents!=='none';
            })()
            """)
        let valid = try await web.callAsyncJavaScript("""
            const button=document.getElementById('quote-selection');
            if(button.hidden || !getSelection()?.toString())return false;
            const rect=button.getBoundingClientRect();
            return button.querySelector('svg[aria-hidden="true"]') && button.textContent==='引用到对话' &&
                [[rect.x+2,rect.y+rect.height/2],[rect.right-2,rect.y+rect.height/2],
                 [rect.x+rect.width/2,rect.y+2],[rect.x+rect.width/2,rect.bottom-2]]
                    .every(([x,y])=>document.elementFromPoint(x,y)===button);
            """, arguments: [:], in: nil, contentWorld: world ?? .defaultClient) as? Bool
        guard valid == true else { throw PerchError("Quote control lost selection, decorative icon or button hit area") }
        print("PASS: quote control retains selection, decorative icon and button hit area")
    }
    #if !PERCH_RELEASE_CHECK
    static func run(baseURL: String? = nil, styleOnly: Bool = false, quoteOnly: Bool = false) async throws {
        if let baseURL, URL(string: baseURL)?.host != "127.0.0.1" {
            throw PerchError("HTML Chat self-check requires a loopback fixture")
        }
        if CommandLine.arguments.contains("--table-storage-only") {
            try await tablePersistence(AISession(messages: [
                AIMessage(role: "assistant", text: "| 名称 | 数值 |\n| --- | --- |\n| Beta | 2 |\n| Alpha | 1 |")
            ]))
            return
        }
        let suite = "dev.perch.chat-html.selftest.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        let store = Store(defaults: defaults), owner = AIController.homeID
        let panel = Panel(contentRect: NSRect(x: 120, y: 100, width: 1000, height: 760),
                          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        defer { panel.orderOut(nil); panel.contentView = nil; defaults.removePersistentDomain(forName: suite) }
        let config = AIConfiguration(provider: .custom, baseURL: (baseURL ?? "http://127.0.0.1:9") + "/v1", model: "fixture")
        precondition(store.ai.save(config, key: "synthetic-key"))
        let referenceURL = URL(string: "http://127.0.0.1:9/reference-fixture")!
        store.ai.seedPreview(answer: """
        ## HTML Chat 回归
        **中文句子。**后续中文

        | 名称 | 数值 |
        | --- | --- |
        | Beta | 2 |
        | Alpha | 1 |

        ```python
        print("fixture")
        ```

        [引用来源](https://fixture.invalid/source)

        <script>window.untrustedChatScript=true</script><button id="send">伪造发送</button>
        """ + #"""

        行内公式 \(\lambda=\frac{h}{p}\)。

        $$\int_0^1 x^2\,dx=\frac{1}{3}$$
        """#, sources: [AISearchSource(title: "合成来源", url: URL(string: "https://fixture.invalid/source")!, excerpt: "合成摘要")] +
            (1...24).map { AISearchSource(title: "合成搜索结果 \($0)", url: URL(string: "https://fixture.invalid/result-\($0)")!, excerpt: "") },
        references: [
            AIPageReference(title: "热量高低判断依据", url: referenceURL),
            AIPageReference(title: "无网址的来源", url: nil)
        ], researchTasks: [
            AIResearchTaskSummary(title: "官方限制", status: "completed", findings: "已核对公开资料。",
                events: [AIResearchEvent(elapsed: 2, title: "已发起搜索", detail: "官方限制 查询")],
                thread: AISubagentThread(providerID: UUID(), model: "fixture", effort: nil, route: .off, searchID: nil,
                    messages: [AIMessage(role: "user", text: "完整的派发指令", providerName: "主对话派发"),
                               AIMessage(role: "assistant", text: "这里是完整回答。", reasoning: "先核对公开资料。")])),
            AIResearchTaskSummary(title: "维护状态", status: "cancelled",
                thread: AISubagentThread(providerID: UUID(), model: "fixture", effort: nil, route: .off, searchID: nil,
                    messages: [AIMessage(role: "user", text: "另一条派发指令")])),
            AIResearchTaskSummary(title: "迁移成本", status: "running")
        ])
        store.newTab()
        panel.contentView = RootHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        panel.bindTabFocus(to: store); panel.makeKeyAndOrderFront(nil)
        let fixture = HomePageFixture(store: store, panel: panel)
        let home = try await fixture.home()
        try await fixture.click("[data-action='chat']", web: home)
        let web = try await ready(panel)
        if CommandLine.arguments.contains("--table-resize-only") {
            try await waitFor(web, "document.querySelectorAll('.table-resize').length===2")
            try await click("名称", within: ".markdown table", fixture: fixture, web: web)
            try await check(web, "document.querySelector('tbody tr td').textContent==='Beta'", "拖动前表格排序失效")
            try await resizeTable(web, world: .defaultClient)
            let widths = try await web.callAsyncJavaScript("""
                return [...document.querySelectorAll('col')].map(col=>col.style.width);
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as! [String]
            _ = try await web.callAsyncJavaScript("""
                const update=window.perchUpdate;
                window.perchUpdate=value=>{window.tableFixtureState=value;update(value);};
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            web.controller?.update()
            try await waitFor(web, "!!window.tableFixtureState")
            _ = try await web.callAsyncJavaScript("""
                const value=JSON.parse(JSON.stringify(window.tableFixtureState));
                value.messages.find(message=>message.role==='assistant').text+='\\n\\n流式正文更新';
                window.perchUpdate(value);
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            try await waitFor(web, "document.querySelector('.markdown').textContent.includes('流式正文更新')")
            try await check(web, """
                JSON.stringify([...document.querySelectorAll('col')].map(col=>col.style.width))===JSON.stringify(widths)
                """, "聊天正文更新丢失列宽", arguments: ["widths": widths])
            _ = try await web.callAsyncJavaScript("""
                const table=document.querySelector('.markdown table');
                window.perchTableAction?.(table?.dataset.perchTable, 'copyTable');
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            try await AISelfCheck.wait { NSPasteboard.general.string(forType: .string)?.contains("Beta\t2") == true }
            print("PASS: actual Chat message rerender retains column widths and table copy data")
            try await AISelfCheck.wait {
                store.ai.sessions[owner]?.messages.first(where: { $0.role == "assistant" })?.tableWidths?.isEmpty == false
            }
            try await tablePersistence(store.ai.sessions[owner]!)
            return
        }
        _ = try await web.callAsyncJavaScript("""
            const style=document.createElement('style');
            style.textContent='.chev path{transition:none!important}';
            document.head.append(style);
            return true;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        _ = try await web.evaluateJavaScript("document.querySelector('.assistant .task-process-header').click()")
        try await waitFor(web, "document.querySelector('.assistant .task-process').classList.contains('open')")
        try await waitFor(web, """
            (()=>{const chev=document.querySelector('.assistant .task-process-header .chev');
                return !!chev && getComputedStyle(chev.querySelector('.arrow-right')).opacity==='0'
                    && getComputedStyle(chev.querySelector('.arrow-down')).opacity==='1';})()
            """)
        try await waitFor(web, "document.querySelector('.research:not([hidden]) > summary')?.textContent.includes('并行子任务 · 2/3 执行中')")
        try await check(web, "!document.querySelector('.research:not([hidden])').open", "并行子任务应默认折叠")
        try await check(web, """
            (()=>{const chev=document.querySelector('.research:not([hidden]) > summary .chev');
                return !!chev && getComputedStyle(chev.querySelector('.arrow-right')).opacity==='1'
                    && getComputedStyle(chev.querySelector('.arrow-down')).opacity==='0';})()
            """, "任务过程展开时，内部折叠项仍应显示向右箭头")
        _ = try await web.evaluateJavaScript("document.querySelector('.research:not([hidden]) > summary').click()")
        try await check(web, "document.querySelectorAll('.research[open] .research-row[open]').length===0", "每路子任务应默认折叠")
        _ = try await web.evaluateJavaScript("document.querySelector('.research-row[data-status=completed] > summary').click()")
        try await waitFor(web, """
            document.querySelector('.research[open] .research-row[open] .research-findings')?.textContent==='已核对公开资料。'
            && document.querySelector('.research-row[open] .research-time')?.textContent==='00:02'
            && document.querySelector('.research-row[open] .research-detail')?.textContent==='官方限制 查询'
            && document.querySelector('.research[open] [data-status="cancelled"] .research-status')?.textContent==='已取消'
            && document.querySelector('.research[open] [data-status="running"] .research-status')?.textContent==='执行中'
            && (matchMedia('(prefers-reduced-motion: reduce)').matches ||
                getComputedStyle(document.querySelector('.research-row[data-status=running] .research-status'),'::after').animationName==='research-sweep')
            """)
        if CommandLine.arguments.contains("--chat-research-only") {
            let tabIDs = store.tabs.map(\.id)
            let conversationIDs = Set(store.ai.recentConversations.map(\.id))
            try await clickDOM(".research-row[data-status=completed] .research-open", web: web)
            try await waitFor(web, "document.querySelector('#chat-path').hasAttribute('data-child') && location.hash.startsWith('#subagent/')")
            try await waitFor(web, """
                document.querySelector('#chat-path [aria-current=page]:not([hidden])')?.textContent==='官方限制' &&
                document.querySelector('#messages').textContent.includes('完整的派发指令') &&
                document.querySelector('#messages').textContent.includes('这里是完整回答。') &&
                document.querySelector('.message.assistant .reasoning-text')?.textContent==='先核对公开资料。'
                """)
            try await check(web, """
                (()=>{const style=getComputedStyle(document.querySelector('#chat-child .truncate'));
                    return parseFloat(style.lineHeight)>=parseFloat(style.fontSize)*1.2;})()
                """, "子 Agent 按钮文字被裁切")
            try await clickDOM("#chat-child", web: web)
            try await clickDOM("#chat-children button:not([aria-current])", web: web)
            try await waitFor(web, "document.querySelector('#messages').textContent.includes('另一条派发指令')")
            try await clickDOM("#chat-parent", web: web)
            try await waitFor(web, "location.hash==='' && !document.querySelector('#chat-path').hasAttribute('data-child')")
            try await clickDOM("#chat-child", web: web)
            try await waitFor(web, "!document.querySelector('#chat-children').hidden && document.querySelectorAll('#chat-children > button').length===2")
            try await clickDOM("#chat-children button:first-child", web: web)
            try await waitFor(web, "document.querySelector('#messages').textContent.includes('完整的派发指令')")
            _ = try await web.callAsyncJavaScript("history.back(); return true;", arguments: [:], in: nil, contentWorld: .defaultClient)
            try await waitFor(web, "location.hash==='' && !document.querySelector('#chat-path').hasAttribute('data-child')")
            guard store.tabs.map(\.id) == tabIDs, Set(store.ai.recentConversations.map(\.id)) == conversationIDs else {
                throw PerchError("子 Agent 跳转增添了标签或历史条目")
            }
            print("PASS: research disclosures, title menu, sibling switching, and no new tab or conversation")
            return
        }
        guard fixture.toolbar().currentEditor() == nil else {
            throw PerchError("Opening Chat from home automatically focused the address")
        }
        let expandedChatWidth = web.bounds.width
        let firstChat = store.selected!
        store.newTab(address: "perch://chat")
        let secondChat = store.selected!
        guard try await ready(panel) === web else { throw PerchError("Chat tabs created duplicate renderers") }
        guard fixture.toolbar().currentEditor() == nil else {
            throw PerchError("Opening a new Chat tab automatically focused the address")
        }
        NotificationCenter.default.post(name: .focusAddress, object: nil)
        guard let editor = fixture.toolbar().currentEditor() as? NSTextView,
              editor.selectedRange().length == "perch://chat".utf16.count else {
            throw PerchError("Explicit address focus must still select the Chat URL")
        }
        print("PASS: home and new-tab Chat opening leave the address unfocused; explicit address shortcut selects its URL")
        try await type("跨标签共享草稿", fixture: fixture, web: web)
        try await AISelfCheck.wait { store.ai.drafts[owner] == "跨标签共享草稿" }
        _ = try await web.evaluateJavaScript("document.documentElement.dataset.fixtureShared='true'")
        store.chatHistoryVisible = false
        for id in [firstChat, secondChat, firstChat, secondChat] {
            store.activate(id)
            guard try await ready(panel) === web, store.chatOwner == owner, !store.chatHistoryVisible else {
                throw PerchError("Switching Chat tabs replaced shared presentation state")
            }
            try await waitFor(web, """
                document.documentElement.dataset.fixtureShared==='true' && document.getElementById('composer').textContent==='跨标签共享草稿'
                """)
        }
        let routeBrowser = store.cachedBrowser(for: secondChat)!
        try await AISelfCheck.wait { !routeBrowser.loading && ChatPage.matches(routeBrowser.webView.url) }
        guard routeBrowser.address == "perch://chat" else { throw PerchError("Chat address bar lacks its route") }
        if let baseURL {
            _ = try await web.callAsyncJavaScript("""
                const update=window.perchUpdate;window.fixtureUpdates=0;
                window.perchUpdate=state=>{window.fixtureUpdates++;update(state)};
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            store.navigate(baseURL + "/nav/chat-route")
            try await AISelfCheck.wait { !routeBrowser.loading && routeBrowser.webView.url?.path == "/nav/chat-route" }
            guard !store.isChatPage else { throw PerchError("Chat address bar cannot leave Chat") }
            try await AISelfCheck.wait { web.window == nil }
            _ = try await web.callAsyncJavaScript("window.fixtureUpdates=0", arguments: [:], in: nil, contentWorld: .defaultClient)
            store.ai.drafts[owner] = "后台更新的共享草稿"
            web.controller?.update()
            try await check(web, "window.fixtureUpdates===0", "离窗 Chat 仍在重复渲染")
            routeBrowser.goBack()
            try await AISelfCheck.wait { store.isChatPage && !routeBrowser.loading }
            guard try await ready(panel) === web else { throw PerchError("Back navigation replaced shared Chat") }
            try await waitFor(web, "document.getElementById('composer').textContent==='后台更新的共享草稿'")
            try await type("跨标签共享草稿", fixture: fixture, web: web)
            try await AISelfCheck.wait { store.ai.drafts[owner] == "跨标签共享草稿" }
        }
        store.close(firstChat)
        guard try await ready(panel) === web, store.ai.drafts[owner] == "跨标签共享草稿" else {
            throw PerchError("Closing another Chat tab lost its draft")
        }
        store.chatHistoryVisible = true
        try await AISelfCheck.wait {
            panel.contentView?.layoutSubtreeIfNeeded()
            return abs(web.bounds.width - expandedChatWidth) < 1
        }
        try await type("", fixture: fixture, web: web)
        if let root = panel.contentView, let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/perch-chat-tabs.png"))
        }
        print("PASS: Chat tabs share one renderer, draft and history state; address navigation/back preserve Chat")
        if quoteOnly {
            try await fixture.click("#composer", web: web)
            _ = try await web.evaluateJavaScript("""
                document.querySelector('.markdown').scrollIntoView({block:'start'});
                const range=document.createRange();range.selectNodeContents(document.querySelector('.markdown strong'));
                getSelection().removeAllRanges();getSelection().addRange(range);
                """)
            try await waitFor(web, "!document.getElementById('quote-selection').hidden")
            try await quoteControl(web)
            let point = try await web.callAsyncJavaScript("""
                const r=document.getElementById('quote-selection').getBoundingClientRect();
                return {x:r.right-3,y:r.y+r.height/2};
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as! [String: Double]
            let location = web.convert(NSPoint(x: point["x"]!,
                y: web.isFlipped ? point["y"]! : web.bounds.height-point["y"]!), to: nil)
            fixture.mouse(.leftMouseDown, at: location); fixture.mouse(.leftMouseUp, at: location)
            try await AISelfCheck.wait { store.ai.draftQuotes[owner]?.text == "中文句子。" }
            try await waitFor(web, "document.querySelector('.quoted-text')?.textContent==='中文句子。'")
            guard let quote = store.ai.draftQuotes[owner], quote.sourceRange != nil,
                  try JSONDecoder().decode(AIQuote.self, from: JSONEncoder().encode(quote)) == quote else {
                throw PerchError("Quoted answer source range was not persisted")
            }
            store.ai.drafts[owner] = "保留这份问题草稿"
            web.controller?.update()
            try await waitFor(web, "document.getElementById('composer').textContent==='保留这份问题草稿'")
            try await fixture.click(".quoted-text", web: web)
            try await waitFor(web, "!document.getElementById('quote-selection').hidden && document.getElementById('quote-selection').textContent==='取消引用'")
            try await check(web, """
                [...document.querySelectorAll('.quoted-text')].every(m=>m.classList.contains('quoted-active') &&
                    getComputedStyle(m).backgroundColor!=='rgba(0, 0, 0, 0)')
                """, "点击引用原文没有高亮整组文字")
            let cancel = try await web.callAsyncJavaScript("""
                const r=document.getElementById('quote-selection').getBoundingClientRect();
                return {x:r.right-3,y:r.y+r.height/2};
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as! [String: Double]
            let cancelLocation = web.convert(NSPoint(x: cancel["x"]!,
                y: web.isFlipped ? cancel["y"]! : web.bounds.height-cancel["y"]!), to: nil)
            fixture.mouse(.leftMouseDown, at: cancelLocation); fixture.mouse(.leftMouseUp, at: cancelLocation)
            try await AISelfCheck.wait { store.ai.draftQuotes[owner] == nil }
            try await waitFor(web, "!document.querySelector('.quoted-text')")
            guard store.ai.drafts[owner] == "保留这份问题草稿" else { throw PerchError("Removing quote changed the draft") }
            try await check(web, """
                (()=>{
                    const root=document.createElement('div');root.innerHTML='<p>重复文字 <strong>重复文字</strong> 😀<em>跨格式</em>尾部</p>';
                    document.getElementById('messages').append(root);
                    const id='fixture', roots=[{id,root}], value=root.textContent,
                        start=value.lastIndexOf('重复文字'), sourceRange={start,end:start+4},
                        quote={messageID:id,text:'重复文字',sourceRange};
                    window.updateQuotedText(roots,quote);
                    if(root.querySelectorAll('.quoted-text').length!==1 || !root.querySelector('strong .quoted-text'))return false;
                    const marker=root.querySelector('.quoted-text');
                    const range=document.createRange();range.selectNodeContents(root.querySelector('em'));
                    getSelection().removeAllRanges();getSelection().addRange(range);
                    window.updateQuotedText(roots,quote);
                    if(root.querySelector('.quoted-text')!==marker || getSelection().toString()!=='跨格式')return false;
                    const crossStart=value.indexOf('😀'), cross={messageID:id,text:'😀跨格式尾部',sourceRange:{start:crossStart,end:value.length}};
                    window.updateQuotedText(roots,cross);
                    if([...root.querySelectorAll('.quoted-text')].map(m=>m.textContent).join('')!==cross.text ||
                       getSelection().toString()!=='跨格式' ||
                       getComputedStyle(root.querySelector('.quoted-text')).textDecorationStyle!=='dashed')return false;
                    window.highlightQuotedText();
                    if(![...root.querySelectorAll('.quoted-text')].every(m=>m.classList.contains('quoted-active')) ||
                       getSelection().toString()!=='跨格式')return false;
                    root.innerHTML='<p>重复文字 <strong>重复文字</strong> 😀<em>跨格式</em>尾部</p>';
                    window.updateQuotedText(roots,cross);
                    if([...root.querySelectorAll('.quoted-text')].map(m=>m.textContent).join('')!==cross.text ||
                       ![...root.querySelectorAll('.quoted-text')].every(m=>m.classList.contains('quoted-active')))return false;
                    window.updateQuotedText(roots,{messageID:id,text:'重复文字'});
                    if(root.querySelector('.quoted-text'))return false;
                    window.updateQuotedText(roots,{messageID:id,text:'跨格式'});
                    if(root.querySelector('.quoted-text')?.textContent!=='跨格式')return false;
                    window.updateQuotedText(roots,null);root.remove();getSelection().removeAllRanges();return true;
                })()
                """, "Quoted text lost exact range, Unicode, selection, refresh or legacy compatibility")
            store.ai.draftQuotes[owner] = quote; web.controller?.update()
            try await waitFor(web, "!!document.querySelector('.quoted-text')")
            _ = try await web.evaluateJavaScript("""
                document.querySelector('.markdown').style.paddingBottom='1000px';
                const scroll=document.getElementById('scroll');scroll.scrollTop=scroll.scrollHeight;
                """)
            try await fixture.click("#draft-quote .quote-source", web: web)
            try await waitFor(web, """
                (()=>{const marker=document.querySelector('.quoted-active'),r=marker?.getBoundingClientRect(),
                    viewport=document.getElementById('scroll').getBoundingClientRect();
                    return r && r.top>=viewport.top && r.bottom<=viewport.bottom &&
                        document.getElementById('quote-selection').hidden;})()
                """)
            guard store.ai.drafts[owner] == "保留这份问题草稿" else { throw PerchError("Locating quote changed draft") }
            web.controller?.update()
            try await waitFor(web, "!!document.querySelector('.quoted-active')")
            try await fixture.click("#composer", web: web)
            try await waitFor(web, "!document.querySelector('.quoted-active') && !!document.querySelector('.quoted-text')")
            try await fixture.click("#draft-quote .quote-source", web: web)
            try await fixture.key(53, "\u{1b}")
            try await waitFor(web, "!document.querySelector('.quoted-active')")
            try await fixture.click("#composer", web: web)
            for _ in 0..<8 {
                try await fixture.key(48, "\t", flags: [.shift, .option])
                if try await web.evaluateJavaScript("document.activeElement.classList.contains('quote-source')") as? Bool == true { break }
            }
            try await check(web, "document.activeElement.classList.contains('quote-source')",
                            "原生键盘导航未聚焦引用原文按钮")
            try await fixture.key(36, "\r")
            try await waitFor(web, "!!document.querySelector('.quoted-active')")
            try await fixture.click("#draft-items button[aria-label='移除引用']", web: web)
            try await AISelfCheck.wait { store.ai.draftQuotes[owner] == nil }
            try await waitFor(web, "!document.querySelector('.quoted-text')")
            guard store.ai.drafts[owner] == "保留这份问题草稿" else { throw PerchError("Quote highlighting or keyboard activation changed the draft") }
            print("PASS: exact quote underline, native source/cancel padding clicks, Unicode/multi-node ranges, selection, refresh, legacy quotes and composer removal")
            print("PASS: native quote-button padding click delivers the exact selected excerpt")
            print("PASS: native source/card clicks and keyboard activation highlight the full quote, reveal its source, preserve draft and clear on dismissal")
            return
        }
        let recorder = BridgeRecorder(web)
        var nativeHoverEvents: [String] = []
        let hoverMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseExited, .leftMouseDragged]) {
            nativeHoverEvents.append("\($0.type.rawValue):window=\($0.windowNumber):point=\($0.locationInWindow)")
            if nativeHoverEvents.count > 12 { nativeHoverEvents.removeFirst() }
            return $0
        }
        defer { if let hoverMonitor { NSEvent.removeMonitor(hoverMonitor) } }
        try await Task.sleep(nanoseconds: 300_000_000)
        try await check(web, "document.querySelectorAll('.message').length===2 && !!document.querySelector('.markdown table')",
                        "消息和 Markdown 表格未显示")
        try await check(web, "!window.untrustedChatScript && document.querySelectorAll('#send').length===1 && !document.querySelector('.markdown button#send')",
                        "模型 HTML 必须净化，不能创建操作控件")
        _ = try await web.callAsyncJavaScript("""
            const update=window.perchUpdate;
            window.perchUpdate=state=>{window.fixtureState=state;update(state)};
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        web.controller?.update()
        try await waitFor(web, "!!window.fixtureState")
        _ = try await web.callAsyncJavaScript(#"""
            const saved=window.fixtureState, state=JSON.parse(JSON.stringify(saved));
            const answer={...state.messages.find(m=>m.role==='assistant'),id:'thought-gap-fixture'};
            state.messages.push(answer);
            const first='第一段思考', second='\n\n第二段思考\n保留段内换行';
            answer.reasoning=first+second;
            answer.agentTools=[{id:'read',title:'读取网页',status:'completed'}];
            answer.agentBlocks=[{id:'first',kind:'thought',start:0,end:first.length},
                {id:'tool',kind:'tool',toolID:'read'},
                {id:'second',kind:'thought',start:first.length,end:answer.reasoning.length},
                {id:'answer',kind:'text',start:0,end:answer.text.length}];
            try {
              window.perchUpdate(state);
              const steps=document.querySelectorAll('[data-id="thought-gap-fixture"] .message-timeline [data-block="thought"]');
              steps[1].open=true;
              const text=steps[1].querySelector('.reasoning-text');
              if(text.textContent!=='第二段思考\n保留段内换行')throw new Error('Thought after tool displays a leading blank line');
            } finally {window.perchUpdate(saved);}
            """#, arguments: [:], in: nil, contentWorld: .defaultClient)
        _ = try await web.callAsyncJavaScript(#"""
            const saved=window.fixtureState, template=saved.messages.find(m=>m.role==='assistant');
            const state=JSON.parse(JSON.stringify(saved)), message={...JSON.parse(JSON.stringify(template)),
                id:'thinking-collapse-fixture',text:'',reasoning:'推理内容',phase:'正在思考…',agentBlocks:null,agentTools:[]};
            state.busy=true; state.messages=[...state.messages,message];
            try {
              window.perchUpdate(state);
              const reasoning=document.querySelector('[data-id="thinking-collapse-fixture"] .reasoning-text').parentElement;
              const box=reasoning.closest('.task-process');
              if(!reasoning.open || !box.classList.contains('open'))throw new Error('Reasoning and running process box should start expanded');
              message.phase='正在处理工具…';
              window.perchUpdate(state);
              if(!reasoning.open)throw new Error('Reasoning should stay expanded by default');
              message.phase='正在思考…';
              window.perchUpdate(state);
              if(!reasoning.open)throw new Error('Reasoning should stay expanded for thinking before body');
              message.text='开始回答'; message.phase='正在生成…';
              window.perchUpdate(state);
              if(!reasoning.open)throw new Error('Reasoning should stay expanded inside the collapsed task box');
              if(box.classList.contains('open'))throw new Error('Task process box should collapse when body starts');

              const timeline={...JSON.parse(JSON.stringify(template)),id:'timeline-collapse-fixture',text:'',reasoning:'思考',
                  phase:'正在思考…',agentTools:[],agentBlocks:[{id:'thought',kind:'thought',start:0,end:2}]};
              state.messages=[...saved.messages,timeline];
              window.perchUpdate(state);
              const thought=document.querySelector('[data-id="timeline-collapse-fixture"] [data-block="thought"]');
              const timelineBox=thought.closest('.task-process');
              if(!thought.open || !timelineBox.classList.contains('open'))throw new Error('Active thought block and process box should start expanded');
              timeline.text='正文'; timeline.phase='正在生成…';
              timeline.agentBlocks=[...timeline.agentBlocks,{id:'answer',kind:'text',start:0,end:2}];
              window.perchUpdate(state);
              if(!thought.open)throw new Error('Thought block should stay expanded inside the collapsed process box');
              if(timelineBox.classList.contains('open'))throw new Error('Timeline process box should collapse when body starts');
            } finally {window.perchUpdate(saved);}
            """#, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await check(web, """
            document.querySelectorAll('.markdown math').length===2 &&
            document.querySelector('.markdown mfrac').children[0].getBoundingClientRect().bottom <
              document.querySelector('.markdown mfrac').children[1].getBoundingClientRect().top
            """, "Chat 公式必须通过原生 MathML 显示分数和积分")
        try await AISelfCheck.mathSyntaxChecks(web: web, world: .defaultClient)
        _ = try await web.callAsyncJavaScript(#"""
            const saved=JSON.parse(JSON.stringify(window.fixtureState));
            const streaming=JSON.parse(JSON.stringify(saved)),answer=streaming.messages.find(m=>m.role==='assistant');
            streaming.busy=true;answer.text=String.raw`流式公式 \(\frac{h}{`;answer.phase='正在回答…';
            window.perchUpdate(streaming);
            if(document.querySelector('.markdown math'))throw new Error('Incomplete formula rendered');
            answer.text=String.raw`流式公式 \(\frac{h}{p}\) 后续文字`;
            window.perchUpdate(streaming);
            const math=document.querySelector('.markdown math');
            if(!math || !math.querySelector('mfrac') || math.querySelector('.chat-reveal-glyph'))
              throw new Error('Completed streaming math lost its structure');
            window.perchUpdate(saved);
            """#, arguments: [:], in: nil, contentWorld: .defaultClient)
        print("PASS: actual Chat state updates render TeX after stream completion and keep native math outside glyph animation")
        try await check(web, """
            (() => {
                const table=document.querySelector('.markdown table'), link=document.querySelector('.source-citation');
                const reverse=value=>Array.isArray(value) ? value.map(reverse) :
                    value && typeof value==='object' ? Object.fromEntries(Object.keys(value).reverse().map(k=>[k,reverse(value[k])])) : value;
                window.perchUpdate(reverse(window.fixtureState));
                return table===document.querySelector('.markdown table') && link===document.querySelector('.source-citation');
            })()
            """, "桥接对象字段重排重建了未变化的 Markdown")
        guard try await web.evaluateJavaScript("!!window.webkit?.messageHandlers?.perchInternal") as? Bool == false else {
            throw PerchError("Chat page world exposes the host bridge")
        }
        try await check(web, "document.getElementById('composer').getBoundingClientRect().height===64",
                        "完整聊天输入框没有收紧")
        try await check(web, """
            (()=>{
                const scroll=document.getElementById('scroll'), messages=document.getElementById('messages'),
                    composer=document.getElementById('composer'), text=composer.textContent, padding=messages.style.paddingBottom;
                messages.style.paddingBottom='3000px';scroll.scrollTop=scroll.scrollHeight;
                const bottom=scroll.scrollHeight-scroll.clientHeight-scroll.scrollTop;
                composer.textContent=text+'字';
                composer.dispatchEvent(new Event('input',{bubbles:true}));
                const moved=scroll.scrollHeight-scroll.clientHeight-scroll.scrollTop;
                composer.textContent=text;
                composer.dispatchEvent(new Event('input',{bubbles:true}));
                messages.style.paddingBottom=padding;scroll.scrollTop=scroll.scrollHeight;
                return Math.abs(bottom)<1 && moved<1;
            })()
            """, "输入文字改变了聊天底部滚动位置")
        try await check(web, """
            (()=>{const message=document.querySelector('.message.user'),body=message.querySelector('.plain-text');
                const footer=message.querySelector('footer');
                const frame=message.getBoundingClientRect(),text=body.getBoundingClientRect();
                return !message.querySelector('header') && footer.querySelector('time') &&
                    Math.abs(footer.getBoundingClientRect().top-frame.bottom)<1 &&
                    text.top>=frame.top && text.bottom<=frame.bottom;
            })()
            """, "用户气泡仅包住消息内容，时间应位于气泡外")
        try await check(web, """
            (()=>{const control=document.getElementById('search-source-control'),button=document.getElementById('search-source'),
                r=control.getBoundingClientRect(),icon=control.querySelector('svg').getBoundingClientRect(),
                toggle=document.getElementById('search-enabled').getBoundingClientRect(),
                model=document.getElementById('model-button');
                return button.tagName==='SELECT' && getComputedStyle(button).outlineStyle==='none' &&
                    Math.abs(r.left-toggle.right-(matchMedia('(max-width:330px)').matches?2:4))<.5 &&
                    model.querySelector('.model-name') &&
                    Array.from(model.children).every(child=>child.matches('.perch-model-icon,.model-name,.model-effort')) &&
                    Math.abs(r.x+r.width/2-icon.x-icon.width/2)<.5 &&
                    Math.abs(r.y+r.height/2-icon.y-icon.height/2)<.5 &&
                    document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)===button;
            })()
            """, "联网方式间距、居中、点击区域或模型按钮内容不符合预期")
        try await check(web, """
            (()=>{ const select=document.getElementById('search-source');
                select.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowDown',bubbles:true,cancelable:true}));
                const items=document.getElementById('perch-select-options')?.children;
                const title=items?.[0]?.firstElementChild, detail=items?.[0]?.querySelector('.option-detail');
                if(items?.length!==3 || title?.textContent!=='自动' || detail?.textContent!==expected)return false;
                const a=title.getBoundingClientRect(),b=detail.getBoundingClientRect();
                select.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}));
                return b.left>a.left && Math.abs(a.top+a.height/2-b.top-b.height/2)<1;
            })()
            """, "联网方式下拉列表没有显示且对齐自动选择的说明",
                       arguments: ["expected": store.ai.automaticSearchTitle(for: web.controller!.owner)])
        try await waitFor(web, "!document.querySelector('.perch-select-options')")
        print("PASS: search dropdown keyboard handler, aligned options and borderless hit area")
        try await check(web, """
            (()=>{const search=document.getElementById('model-search'),style=getComputedStyle(search);
                return style.outlineStyle==='none' && style.borderTopWidth==='0px';
            })()
            """, "模型搜索框仍显示边框或描边")
        _ = try await web.callAsyncJavaScript("""
            const sources=document.querySelector('.assistant .sources');
            sources.closest('.task-process').querySelector('[aria-expanded="false"]')?.click();
            sources.parentElement.open=true;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await check(web, """
            (()=>{const sources=document.querySelector('.assistant .sources'),task=sources.closest('.task-process');
                return sources.parentElement.open && sources.clientHeight>0 && sources.clientHeight<sources.scrollHeight &&
                    getComputedStyle(sources.parentElement).borderTopWidth==='0px' &&
                    task.querySelector('.process-state').textContent==='' &&
                    !!sources.previousElementSibling.querySelector('svg.chev .arrow-down');
            })()
            """, "联网搜索结果缺少高度限制、空心折叠箭头或多余分隔线")
        _ = try await web.evaluateJavaScript("document.querySelector('.assistant .sources').scrollTop=100")
        try await waitFor(web, "document.querySelector('.assistant .sources').scrollTop>0")
        try await check(web, """
            (()=>{const details=document.querySelector('.assistant .sources').parentElement;
                details.querySelector('summary').click();
                if(document.hidden || matchMedia('(prefers-reduced-motion: reduce)').matches)
                    return !details.open && !details.classList.contains('disclosure-closing');
                return details.open && details.classList.contains('disclosure-closing');})()
            """, "折叠动画期间箭头应先切回向右状态")
        try await waitFor(web, """
            (()=>{const details=document.querySelector('.assistant .sources').parentElement;
                return !details.open && !details.classList.contains('disclosure-closing');})()
            """)
        print("PASS: search results use a bounded, independently scrollable list")
        try await check(web, """
            (()=>{const code=document.querySelector('.markdown pre'),tools=code.querySelector('.code-tools');
                window.updateChatHover(null,null);
                const height=code.getBoundingClientRect().height;
                const hidden=getComputedStyle(tools).pointerEvents==='none';
                code.classList.add('hovered');
                const visible=getComputedStyle(tools).pointerEvents!=='none';
                code.classList.remove('hovered');
                return hidden && visible && code.getBoundingClientRect().height===height;
            })()
            """, "代码操作显隐改变了命中范围或布局")
        try await check(web, """
            [...document.querySelectorAll('#toolbar button:not([hidden]),.code-tools button')].every(button=>{
                const style=getComputedStyle(button);
                return style.outlineStyle==='none' &&
                    ['Top','Right','Bottom','Left'].every(side=>style['border'+side+'Width']==='0px');
            })
            """, "聊天或 Markdown 工具按钮仍有边框/焦点描边")
        print("PASS: code actions do not affect layout and hidden controls do not intercept clicks")
        let copySelector = ".message.user [aria-label='复制内容']"
        _ = try await web.callAsyncJavaScript("document.querySelector(selector).click()",
                                             arguments: ["selector": copySelector], in: nil, contentWorld: .defaultClient)
        do {
            try await AISelfCheck.wait { NSPasteboard.general.string(forType: .string) == store.ai.sessions[owner]?.messages.first?.text }
        } catch {
            throw PerchError("Message copy missed the native bridge")
        }
        print("PASS: message copy reaches the native clipboard")
        if styleOnly {
            try await richContent(fixture: fixture, web: web, owner: owner)
            return
        }
        try await check(web, """
            [...document.querySelectorAll('.message.user .source-chip')].every(chip=>{
                const style=getComputedStyle(chip);
                const icon=chip.querySelector('svg,img');
                return icon && style.textDecorationLine==='none' &&
                    icon.getBoundingClientRect().height<=chip.getBoundingClientRect().height+1;
            }) && document.querySelectorAll('.message.user .source-chip').length===2 &&
                !document.querySelector('.message.user .source-chip:last-child').hasAttribute('href')
            """, "消息来源未恢复紧凑图标标签，或无网址来源被错误链接")
        let sourceChatTab = store.selected!
        try await clickDOM(".message.user .source-chip[href]", web: web)
        try await AISelfCheck.wait { store.tabs.contains(where: { $0.address == referenceURL.absoluteString }) && store.selected != sourceChatTab }
        let openedSourceTab = store.selected!
        store.activate(sourceChatTab)
        store.close(openedSourceTab)
        _ = try await ready(panel)
        print("PASS: source chips retain icons, compact bounds and open valid destinations through the bridge")
        try await fixture.click("#composer", web: web)
        guard let client = panel.firstResponder as? NSTextInputClient else { throw PerchError("Chat lacks native text input client") }
        client.insertText("草稿 fixture", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await AISelfCheck.wait { store.ai.drafts[owner] == "草稿 fixture" }
        try await selectComposer(web, start: 2, end: 4)
        _ = try await web.evaluateJavaScript("""
            document.documentElement.dataset.composing='false';
            document.getElementById('composer').addEventListener('compositionstart',()=>document.documentElement.dataset.composing='true');
            document.getElementById('composer').addEventListener('compositionend',()=>document.documentElement.dataset.composing='false');
            """)
        client.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await check(web,"document.documentElement.dataset.composing==='true'","原生组合输入未开始")
        let draft = store.ai.drafts[owner]
        web.controller?.update()
        try await Task.sleep(nanoseconds: 100_000_000)
        try await check(web,"document.documentElement.dataset.composing==='true' && document.getElementById('composer').textContent.includes('ni')","刷新丢失组合输入")
        guard store.ai.drafts[owner] == draft else { throw PerchError("Uncommitted composition leaked into draft") }
        let messageCount = store.ai.sessions[owner]!.messages.count
        try await fixture.key(36, "\r")
        guard store.ai.sessions[owner]!.messages.count == messageCount, store.ai.queuedMessages[owner]?.isEmpty != false else {
            throw PerchError("IME Return must not send or queue a message")
        }
        client.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(nanoseconds: 150_000_000)
        try await check(web,"document.documentElement.dataset.composing==='false'","原生组合输入未提交")
        print("PASS: HTML Chat native insertion/IME, isolated bridge, sanitized Markdown, code and table controls")

        try await selectComposer(web)
        client.insertText("换行", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await fixture.key(36, "\r", flags: .shift)
        try await AISelfCheck.wait { store.ai.drafts[owner] == "换行\n" }
        var settings = store.settings; settings.aiSendWithCommand = true; try store.saveSettings(settings)
        try await Task.sleep(nanoseconds: 100_000_000)
        try await fixture.key(36, "\r")
        try await AISelfCheck.wait { store.ai.drafts[owner] == "换行\n\n" }
        settings.aiSendWithCommand = false; try store.saveSettings(settings)
        let chatTab = store.selected!
        let draftBeforeSwitch = store.ai.drafts[owner]
        store.newTab()
        _ = try await fixture.home()
        store.activate(chatTab)
        let returned = try await ready(panel)
        guard returned === web else { throw PerchError("Tab switch recreated Chat WebView") }
        guard store.ai.drafts[owner] == draftBeforeSwitch else { throw PerchError("Tab switch lost the Chat draft") }
        let originalFont = store.settings.chatFontSize
        settings = store.settings; settings.chatFontSize = 22; try store.saveSettings(settings)
        try await waitFor(web,"parseFloat(getComputedStyle(document.getElementById('composer')).fontSize)===22")
        settings.chatFontSize = originalFont; try store.saveSettings(settings)
        let originalWidth = store.settings.chatContentWidth
        settings = store.settings; settings.chatContentWidth = 920; try store.saveSettings(settings)
        try await waitFor(web,"getComputedStyle(document.documentElement).getPropertyValue('--perch-chat-width').trim()==='920px'")
        settings.chatContentWidth = BrowserSettings.chatFullWidth; try store.saveSettings(settings)
        try await waitFor(web,"getComputedStyle(document.documentElement).getPropertyValue('--perch-chat-width').trim()==='100%'")
        settings.chatContentWidth = originalWidth; try store.saveSettings(settings)
        try await waitFor(web,"getComputedStyle(document.documentElement).getPropertyValue('--perch-chat-width').trim()==='720px'")
        print("PASS: native Shift/Return shortcuts, retained Chat WebView and draft, and font and width changes")

        let beforeSearch = store.ai.searchEnabled(for: owner)
        try await fixture.click("#search-enabled", web: web)
        try await AISelfCheck.wait { store.ai.searchEnabled(for: owner) != beforeSearch }
        try await fixture.click("#search-enabled", web: web)
        try await AISelfCheck.wait { store.ai.searchEnabled(for: owner) == beforeSearch }
        try await clickDOM("#model-button", web: web)
        try await check(web, """
            document.getElementById('models').dataset.pane==='root' &&
                document.querySelectorAll('#model-list .model-setting').length===1 &&
                document.getElementById('model-search').hidden
            """, "模型选择一级菜单不符合能力声明")
        let modelRow = try await fixture.point("[data-model-pane='model']", web: web)
        fixture.mouse(.mouseMoved, at: modelRow)
        try await waitFor(web, "document.querySelector('#model-list button.hovered')?.dataset.modelPane==='model'")
        fixture.mouse(.mouseMoved, at: NSPoint(x: -12, y: -12))
        try await waitFor(web, "!document.querySelector('#model-list button.hovered')")
        fixture.mouse(.mouseMoved, at: modelRow)
        try await waitFor(web, "document.querySelector('#model-list button.hovered')?.dataset.modelPane==='model'")
        try await clickDOM("[data-model-pane='model']", web: web)
        try await waitFor(web, """
            document.getElementById('models').dataset.pane==='model' &&
                !document.getElementById('models').hidden &&
                !document.getElementById('model-search').hidden
            """)
        try await clickDOM("#model-list button", web: web)
        try await waitFor(web,"document.getElementById('models').dataset.pane==='root' && !document.getElementById('models').hidden")
        try await clickDOM("#model-button", web: web)
        try await waitFor(web,"document.getElementById('models').hidden")
        let retainedDraft = store.ai.drafts[owner]
        _ = try await web.callAsyncJavaScript("""
            window.webkit.messageHandlers.perchInternal.postMessage({action:'draft',owner:'wrong-owner',
                conversation:document.documentElement.dataset.conversation,text:'must-not-write',revision:999});
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await Task.sleep(nanoseconds: 100_000_000)
        guard store.ai.drafts[owner] == retainedDraft else { throw PerchError("Cross-owner bridge action was accepted") }
        print("PASS: model picker, native search toggle and cross-owner bridge rejection")

        let referencedPage = Tab(title: "Reference fixture", address: "http://127.0.0.1:9/reference")
        store.tabs.append(referencedPage)
        store.activate(referencedPage.id, select: false)
        try await type("请查看@Reference", fixture: fixture, web: web)
        try await waitFor(web, "!document.getElementById('mentions').hidden && document.querySelectorAll('#mention-list button').length===1")
        try await fixture.key(36, "\r")
        try await AISelfCheck.wait { store.ai.draftReferences[owner] == [referencedPage.id] && store.ai.drafts[owner] == "请查看" }
        guard store.ai.sessions[owner]!.messages.count == messageCount else { throw PerchError("@ selection sent a message") }
        store.close(referencedPage.id)
        try await waitFor(web, "document.getElementById('draft-items').textContent.includes('原页面不可用')")
        _ = try await web.evaluateJavaScript("""
            document.addEventListener('click',event=>{window.lastFixtureClick={tag:event.target.outerHTML,trusted:event.isTrusted}},true);
            const hover=window.updateChatHover;
            window.updateChatHover=(x,y)=>{
                const arrow=hover(x,y);
                const target=Number.isFinite(x)&&Number.isFinite(y)?document.elementFromPoint(x,y):null;
                (window.fixtureHoverEvents ||= []).push({x,y,target:target?.tagName,cls:target?.className});
                if(window.fixtureHoverEvents.length>12)window.fixtureHoverEvents.shift();
                return arrow;
            };
            void 0;
            """)
        try await fixture.click("#draft-items [aria-label='移除引用']", web: web)
        do { try await AISelfCheck.wait { store.ai.draftClosedReferences[owner]?.isEmpty != false } }
        catch {
            let diagnostic = try await web.evaluateJavaScript("JSON.stringify({click:window.lastFixtureClick,items:document.getElementById('draft-items').innerHTML,owner:document.documentElement.dataset.owner})")
            throw PerchError("Closed-reference removal: \(diagnostic ?? "none"); remaining=\(String(describing: store.ai.draftClosedReferences[owner])), active=\(NSApp.isActive), key=\(panel.isKeyWindow)")
        }
        if let baseURL {
            var stream = config
            stream.baseURL = baseURL + "/streaming"
            guard store.ai.send("Thinking streaming fixture", tab: owner, browser: nil, usePage: false,
                                configurationOverride: stream, searchOverride: .off) else {
                throw PerchError("Could not start the stop/edit fixture")
            }
            try await waitFor(web, "!document.getElementById('stop').hidden && !!document.querySelector('.assistant:last-of-type .reasoning-text')?.textContent")
            try await fixture.click("#stop", web: web)
            try await waitFor(web, "document.getElementById('stop').hidden")
            guard store.ai.sessions[owner]?.requestID == nil,
                  store.ai.sessions[owner]?.messages.last?.text.isEmpty == true else {
                throw PerchError("Stop did not interrupt the fixture while thinking")
            }
        }
        let draftBeforeEdit = store.ai.drafts[owner], originalMessages = store.ai.sessions[owner]!.messages
        for action in ["重新编辑这条消息", "从这轮 Fork 新对话"] {
            _ = try await web.evaluateJavaScript("document.querySelector('.message.user').scrollIntoView({block:'start'})")
            let target = ".message.user [aria-label='\(action)']"
            try await waitFor(web, "!document.querySelector('.message.user').classList.contains('hovered')")
            // A fast click can arrive before the native hover callback updates WebKit.
            let point = try await fixture.point(target, web: web)
            fixture.mouse(.leftMouseDown, at: point)
            try await Task.sleep(nanoseconds: 40_000_000)
            fixture.mouse(.leftMouseUp, at: point)
            do { try await AISelfCheck.wait { store.ai.pendingEdits[owner] != nil } }
            catch {
                let diagnostic = try await web.evaluateJavaScript("""
                    JSON.stringify({click:window.lastFixtureClick,classes:document.querySelector('.message.user').className,
                        actions:getComputedStyle(document.querySelector('.message-actions')).pointerEvents,
                        top:document.getElementById('scroll').scrollTop,hover:window.fixtureHoverEvents})
                    """)
                throw PerchError("Edit click \(action): \(diagnostic ?? "none"), events=\(nativeHoverEvents), bridge=\(recorder.actions)")
            }
            try await waitFor(web, "document.getElementById('composer').textContent===text && !!document.querySelector('.message.editing')",
                              arguments: ["text": originalMessages[0].text])
            guard store.ai.pendingEdits[owner]?.fork == action.contains("Fork") else { throw PerchError("Wrong edit mode") }
            try await fixture.click("#composer", web: web)
            try await fixture.key(53, "\u{1b}")
            try await AISelfCheck.wait { store.ai.pendingEdits[owner] == nil && store.ai.drafts[owner] == draftBeforeEdit }
            guard store.ai.sessions[owner]!.messages.map(\.id) == originalMessages.map(\.id) else {
                throw PerchError("Cancel edit changed conversation history")
            }
        }
        print("PASS: native @ filtering/Return, closed-reference removal, rewind/Fork without a hover update and Escape preserve drafts/history")

        _ = try await web.evaluateJavaScript("""
            document.querySelector('.markdown').scrollIntoView({block:'start'});
            const range=document.createRange();range.selectNodeContents(document.querySelector('.markdown strong'));
            getSelection().removeAllRanges();getSelection().addRange(range);
            """)
        try await waitFor(web, "!document.getElementById('quote-selection').hidden")
        try await quoteControl(web)
        try await fixture.click("#quote-selection", web: web)
        try await AISelfCheck.wait { store.ai.draftQuotes[owner]?.text == "中文句子。" }
        try await fixture.click("#draft-quote [aria-label='移除引用']", web: web)
        try await AISelfCheck.wait { store.ai.draftQuotes[owner] == nil }
        print("PASS: selected Markdown quote uses the native button path and can be removed")

        let referencePages = (1...4).map { Tab(title: "引用网页 \($0)", address: "https://fixture.invalid/\($0)") }
        store.tabs.append(contentsOf: referencePages)
        store.ai.draftReferences[owner] = referencePages.map(\.id)
        try await waitFor(web, "document.getElementById('more-references')?.textContent==='+2'")
        try await fixture.click("#more-references", web: web)
        try await check(web, "!document.getElementById('references').hidden && document.querySelectorAll('#references .chip').length===4",
                        "折叠网页引用没有展开全部条目")
        try await fixture.click("#references .chip:last-child [aria-label='移除引用']", web: web)
        try await AISelfCheck.wait { store.ai.draftReferences[owner]?.count == 3 }
        try await waitFor(web, "document.querySelectorAll('#references .chip').length===3")
        try await fixture.key(53, "\u{1b}")
        try await check(web, "document.getElementById('references').inert", "Escape 后网页引用仍可操作")
        try await waitFor(web, "document.getElementById('references').hidden")
        store.ai.draftReferences[owner] = []
        try await waitFor(web, "document.getElementById('draft-items').children.length===0")
        print("PASS: two visible webpage chips, +N expansion, native remove/Escape and empty draft spacing")

        let board = NSPasteboard.general
        let savedClipboard = (board.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        defer { board.clearContents(); if !savedClipboard.isEmpty { board.writeObjects(savedClipboard) } }
        let image = NSImage(size: NSSize(width: 40, height: 30))
        image.lockFocus(); NSColor.systemGreen.setFill(); NSRect(x: 0, y: 0, width: 40, height: 30).fill(); image.unlockFocus()
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        // Exercise the WebKit drop event, FileReader and native attachment bridge.
        func dropFiles(_ files: [[String: String]]) async throws {
            try await check(web, """
                (() => {
                    const transfer=new DataTransfer();
                    for(const file of files) {
                        const bytes=Uint8Array.from(atob(file.data),c=>c.charCodeAt(0));
                        transfer.items.add(new File([bytes],file.name,{type:file.type}));
                    }
                    const over=new DragEvent('dragover',{dataTransfer:transfer,bubbles:true,cancelable:true});
                    const drop=new DragEvent('drop',{dataTransfer:transfer,bubbles:true,cancelable:true});
                    const messages=document.getElementById('messages'), composer=document.getElementById('composer');
                    const hint=document.getElementById('attachment-drop-hint');
                    const outsideOver=new DragEvent('dragover',{dataTransfer:transfer,bubbles:true,cancelable:true});
                    const outsideDrop=new DragEvent('drop',{dataTransfer:transfer,bubbles:true,cancelable:true});
                    messages.dispatchEvent(outsideOver);messages.dispatchEvent(outsideDrop);
                    const outsideIgnored=hint.hidden && !outsideOver.defaultPrevented && !outsideDrop.defaultPrevented;
                    composer.dispatchEvent(over);
                    const visible=!hint.hidden && getComputedStyle(hint).pointerEvents==='none';
                    composer.dispatchEvent(new DragEvent('dragleave',{dataTransfer:transfer,bubbles:true,relatedTarget:document.getElementById('attach')}));
                    const staysVisible=!hint.hidden;
                    composer.dispatchEvent(new DragEvent('dragleave',{dataTransfer:transfer,bubbles:true,relatedTarget:messages}));
                    const hiddenOnExit=hint.hidden;
                    composer.dispatchEvent(new DragEvent('dragover',{dataTransfer:transfer,bubbles:true,cancelable:true}));
                    composer.dispatchEvent(drop);
                    return outsideIgnored && over.defaultPrevented && drop.defaultPrevented && visible && staysVisible && hiddenOnExit && hint.hidden;
                })()
                """, "Only the composer box accepts files and clears its drag hint on exit or drop", arguments: ["files": files])
        }
        try await type("保留拖入前的草稿", fixture: fixture, web: web)
        try await selectComposer(web, start: 2, end: 5)
        let droppedText = Data("合成文件正文\n".utf8)
        let droppedPNG = bitmap.representation(using: .png, properties: [:])!
        try await dropFiles([
            ["name": "drop-fixture.txt", "type": "text/plain", "data": droppedText.base64EncodedString()],
            ["name": "drop-fixture.png", "type": "image/png", "data": droppedPNG.base64EncodedString()]
        ])
        try await AISelfCheck.wait { store.ai.draftFiles[owner]?.count == 2 }
        let attached = store.ai.draftFiles[owner]!
        precondition(attached[0].text == "合成文件正文\n" && attached[0].data == droppedText)
        precondition(attached[1].mime == "image/jpeg" && attached[1].name == "drop-fixture.png")
        try await check(web, """
            document.getElementById('composer').textContent==='保留拖入前的草稿' &&
            composerOffsets().join(',')==='2,5'
            """, "Dropping attachments must retain composer text and selection")
        try await dropFiles(Array(repeating: ["name": "extra.txt", "type": "text/plain",
            "data": droppedText.base64EncodedString()], count: 4))
        try await waitFor(web, "document.getElementById('file-error').textContent.includes('5 个文件')")
        try await check(web, """
            (()=>{const box=document.getElementById('composer-box');
              return ['file-error','storage-error','length-error'].every(id=>{
                const error=document.getElementById(id);
                return !!(error.compareDocumentPosition(box)&Node.DOCUMENT_POSITION_FOLLOWING) &&
                  (!error.textContent || error.getBoundingClientRect().bottom<=box.getBoundingClientRect().top);
              });})()
            """, "输入校验、附件或存储错误未统一显示在输入框上方")
        precondition(store.ai.draftFiles[owner]?.count == 2)
        try await dropFiles([["name": "empty.txt", "type": "text/plain", "data": ""]])
        try await waitFor(web, "document.getElementById('file-error').textContent.includes('没有可提取')")
        precondition(store.ai.draftFiles[owner]?.count == 2)
        store.ai.draftFiles[owner] = []
        print("PASS: WebKit file drop attaches text/image, suppresses path insertion, preserves draft/selection and rejects invalid/excess files atomically")

        func pasteImage(_ data: Data, type: NSPasteboard.PasteboardType) async throws {
            board.clearContents()
            board.setData(data, forType: type)
            try await check(web, """
                (()=> {
                    const clipboardData=new DataTransfer();
                    clipboardData.items.add(new File([], 'fixture.png', {type:'image/png'}));
                    const event=new ClipboardEvent('paste',{clipboardData,bubbles:true,cancelable:true});
                    document.getElementById('composer').dispatchEvent(event);
                    return event.defaultPrevented;
                })()
                """, "Image paste must suppress WebKit insertion")
        }
        for (index, format) in [NSBitmapImageRep.FileType.png, .tiff, .jpeg].enumerated() {
            let pasteType: NSPasteboard.PasteboardType = [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg")][index]
            try await pasteImage(bitmap.representation(using: format, properties: [:])!, type: pasteType)
            try await AISelfCheck.wait { store.ai.draftFiles[owner]?.count == index + 1 }
        }
        for count in 4...6 {
            try await pasteImage(droppedPNG, type: .png)
            if count <= 5 { try await AISelfCheck.wait { store.ai.draftFiles[owner]?.count == count } }
            else { try await waitFor(web, "document.getElementById('file-error').textContent.includes('5 个文件')") }
        }
        guard store.ai.draftFiles[owner]?.count == 5 else { throw PerchError("Image paste must enforce five-file limit") }
        try await waitFor(web, "document.getElementById('file-error').textContent.includes('5 个文件')")
        try await waitFor(web, """
            (()=>{const previews=[...document.querySelectorAll('#draft-items .image-preview')];
                const size=previews[0]?.getBoundingClientRect().width;
                return previews.length===5 && size>0 && previews.every(button=>{
                    const rect=button.getBoundingClientRect(), image=button.querySelector('img');
                    return rect.width===size && rect.height===size && image?.naturalWidth===144 &&
                        image.naturalHeight===144 && getComputedStyle(image).objectFit==='cover' &&
                        button.getAttribute('aria-label').startsWith('查看图片：');
                });
            })()
            """)
        try await fixture.click("#draft-items [aria-label='移除图片']", web: web)
        try await AISelfCheck.wait { store.ai.draftFiles[owner]?.count == 4 }
        let storedImage = store.ai.draftFiles[owner]!.first!
        let imageMessage = try JSONDecoder().decode(AIMessage.self, from: JSONEncoder().encode(
            AIMessage(role: "user", text: "历史图片预览", attachments: [storedImage])))
        guard imageMessage.attachments.first?.data == storedImage.data else {
            throw PerchError("保存后的图片附件丢失内容")
        }
        let draftBeforePreview = store.ai.drafts[owner]
        let existingWindows = Set(NSApp.windows.map(\.windowNumber))
        func newImageWindow() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.title == "图片" && !existingWindows.contains($0.windowNumber) }
        }
        _ = try await web.evaluateJavaScript("document.querySelector('#draft-items .image-preview').click()")
        try await AISelfCheck.wait { newImageWindow() != nil }
        let imageWindow = newImageWindow()!
        guard (imageWindow.contentView as? NSImageView)?.image != nil,
              store.ai.drafts[owner] == draftBeforePreview, store.ai.draftFiles[owner]?.count == 4 else {
            throw PerchError("图片预览未显示附件或修改了草稿")
        }
        imageWindow.close()
        fixture.panel.makeKeyAndOrderFront(nil)
        store.ai.draftFiles[owner] = []
        print("PASS: PNG/TIFF/JPEG paste through WebKit and AppKit, thumbnail and file limits, image preview and archive round trip")

        try await type(String(repeating: "字", count: 8001), fixture: fixture, web: web)
        try await fixture.key(36, "\r")
        try await check(web, "document.getElementById('send').disabled && document.getElementById('composer').textContent.length===8001",
                        "超长输入必须保留草稿并拒绝发送")
        guard store.ai.sessions[owner]!.messages.count == originalMessages.count else { throw PerchError("Oversized draft was sent") }
        try await type("保留草稿", fixture: fixture, web: web)
        try await richContent(fixture: fixture, web: web, owner: owner)

        if let baseURL {
            _ = baseURL
            var settings = store.settings; settings.aiSendWithCommand = true; try store.saveSettings(settings)
            try await fixture.click("#composer", web: web)
            try await selectComposer(web)
            guard let input = panel.firstResponder as? NSTextInputClient else { throw PerchError("Chat input lost focus") }
            input.insertText("HTML send fixture", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await fixture.key(36, "\r", flags: .command)
            try await AISelfCheck.wait { store.ai.sessions[owner]?.messages.contains(where: { $0.role == "user" && $0.text == "HTML send fixture" }) == true }
            try await AISelfCheck.wait { store.ai.sessions[owner]?.requestID == nil }
            try await check(web,"document.getElementById('composer').textContent===''", "受理发送后没有清空输入")
            guard store.ai.sessions[owner]?.error == nil else { throw PerchError(store.ai.sessions[owner]!.error!) }
            print("PASS: native HTML composer Command-Return reaches synthetic API and clears only accepted drafts")
        }
        let snapshot = try await web.takeSnapshot(configuration: nil)
        if let data = snapshot.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) {
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/perch-chat-html.png"))
        }
    }

    static func richContent(fixture sourceFixture: HomePageFixture, web sourceWeb: AIChatWebView, owner: UUID) async throws {
        func clickControl(_ label: String, within selector: String, web: WKWebView) async throws {
            _ = try await web.callAsyncJavaScript("""
                const button=[...document.querySelectorAll(selector+' button')].find(b=>b.textContent===label);
                if(!button || button.disabled)throw new Error('Unavailable control: '+label);
                button.click();
                """, arguments: ["label": label, "selector": selector], in: nil, contentWorld: .defaultClient)
        }
        try await clickControl("名称", within: ".markdown table", web: sourceWeb)
        try await waitFor(sourceWeb, "document.querySelector('.markdown tbody tr td').textContent==='Beta'")
        try await clickControl("名称", within: ".markdown table", web: sourceWeb)
        try await waitFor(sourceWeb, "document.querySelector('.markdown tbody tr td').textContent==='Alpha'")
        try await clickControl("名称", within: ".markdown table", web: sourceWeb)
        try await waitFor(sourceWeb, "document.querySelector('.markdown tbody tr td').textContent==='Beta' && document.querySelector('.markdown th').getAttribute('aria-sort')==='none'")
        _ = try await sourceWeb.callAsyncJavaScript("""
            const table=document.querySelector('.markdown table');
            window.perchTableAction?.(table?.dataset.perchTable, 'copyTable');
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AISelfCheck.wait { NSPasteboard.general.string(forType: .string)?.contains("Beta\t2") == true }
        try await clickControl("复制代码", within: ".markdown", web: sourceWeb)
        try await AISelfCheck.wait { NSPasteboard.general.string(forType: .string)?.contains("print(\"fixture\")") == true }

        let old = AIGeneratedFile(name: "fixture.html", content: "<h1>Old fixture</h1>")
        let updated = AIGeneratedFile(name: "fixture.html", content: """
            <h1>New fixture</h1><script>
            let parentBlocked=false;try{parent.document.body.dataset.escaped='true'}catch(e){parentBlocked=true}
            parent.postMessage({fixtureSandbox:true,parentBlocked,bridge:!!window.webkit?.messageHandlers?.perchInternal},'*');
            </script>
            """)
        var first = AIMessage(role: "assistant", text: "旧文件"); first.generatedFiles = [old]
        first.reasoning = (0..<60).map { "合成思考步骤 \($0)" }.joined(separator: "\n")
        var last = AIMessage(role: "assistant", text: "```mermaid\nflowchart LR\nA --> B\n```")
        last.generatedFiles = [updated]; last.followups = ["继续解释"]
        let original = AISession(messages: [first, last], origin: .chat)
        var question = AIMessage(role: "assistant", text: "请选择输出形式")
        question.clarification = AIClarification(questions: [.init(label: "输出形式", options: ["简短", "详细"])])
        let clarification = AISession(messages: [question], origin: .chat)
        let suite = "dev.perch.chat-rich.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(AIConversationArchive(conversations: [original.id: original, clarification.id: clarification], tabs: [owner: original.id]))
            .write(to: directory.appendingPathComponent("conversations.json"))
        let ai = AIController(defaults: defaults, conversationDirectory: directory), store = Store(defaults: defaults)
        precondition(ai.save(sourceFixture.store.ai.provider(for: owner), key: "synthetic-key"))
        ai.drafts[owner] = "保留草稿"
        let panel = Panel(contentRect: NSRect(x: 140, y: 100, width: 950, height: 760),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.level = .floating
        let host = NSHostingView(rootView: AIChatSidebar(store: store, ai: ai, fullPage: true, owner: owner, close: {}).defaultAppStorage(defaults))
        panel.contentView = host
        panel.makeKeyAndOrderFront(nil)
        defer {
            panel.orderOut(nil); panel.contentView = nil
            defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory)
        }
        let web = try await ready(panel), fixture = HomePageFixture(store: store, panel: panel)
        web.configuration.userContentController.addUserScript(WKUserScript(source: """
            if(window===top)window.addEventListener('message',e=>{if(e.data?.fixtureSandbox)window.fixtureSandbox=e.data});
            else window.webkit?.messageHandlers?.perchInternal?.postMessage({
                action:'draft',owner:'\(owner)',conversation:'\(original.id)',text:'child-frame-forgery',revision:999999});
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        web.controller?.webViewWebContentProcessDidTerminate(web)
        _ = try await ready(panel)
        try await reduceMotion(web)
        try await waitFor(web, "document.querySelectorAll('.file').length===2 && !!document.querySelector('.mermaid-diagram')")
        try await waitFor(web, "window.fixtureSandbox?.parentBlocked===true && window.fixtureSandbox?.bridge===false")
        guard ai.drafts[owner] == "保留草稿" else { throw PerchError("Child frame changed the host draft") }
        try await check(web, "!document.body.dataset.escaped", "文件预览越过沙箱")
        try await check(web, "document.querySelector('.reasoning-text').parentElement.open && document.querySelector('.reasoning-text').clientHeight<=220",
                        "历史思考区应默认展开且有高度限制")
        _ = try await web.evaluateJavaScript("document.querySelector('.message:first-of-type .task-process-header').click()")
        try await waitFor(web, "document.querySelector('.message:first-of-type .task-process').classList.contains('open')")
        let reasoningToggle = "details:has(> .reasoning-text) > summary"
        try await clickDOM(reasoningToggle, web: web)
        try await check(web, "!document.querySelector('.reasoning-text').parentElement.open", "思考区无法折叠")
        try await clickDOM(reasoningToggle, web: web)
        try await check(web, "document.querySelector('.reasoning-text').parentElement.open && document.querySelector('.reasoning-text').clientHeight<=220",
                        "原生点击未展开有界思考区")
        _ = try await web.callAsyncJavaScript("window.reasoningFixture=document.querySelector('.reasoning-text');",
                                             arguments: [:], in: nil, contentWorld: .defaultClient)
        ai.drafts[owner] = "保留草稿并刷新"
        try await waitFor(web, "document.getElementById('composer').textContent==='保留草稿并刷新'")
        try await check(web, "reasoningFixture===document.querySelector('.reasoning-text') && reasoningFixture.parentElement.open",
                        "草稿刷新重建了思考内容或丢失展开状态")
        try await clickDOM(reasoningToggle, web: web)
        try await check(web, "!document.querySelector('.reasoning-text').parentElement.open", "思考区无法再次折叠")
        print("PASS: reasoning disclosure retains bounded height, content and manual state across draft updates")
        try await clickControl("变更", within: ".message:last-of-type .file", web: web)
        try await waitFor(web, "document.querySelector('.file-diff')?.textContent.includes('New fixture')")
        _ = try await web.evaluateJavaScript("""
            const select=document.querySelector('[aria-label="文件版本"]');
            select.selectedIndex=0;select.dispatchEvent(new Event('change',{bubbles:true}));
            """)
        try await check(web, "document.querySelector('.message:last-of-type .file pre')?.textContent.includes('Old fixture')",
                        "历史文件版本未切换")
        _ = try await web.evaluateJavaScript("document.querySelector('.mermaid-diagram').scrollIntoView({block:'start'})")
        try await fixture.click(".mermaid-diagram [data-action='mode']", web: web)
        try await check(web, "!document.querySelector('.diagram-source').hidden", "图表源码开关未命中")
        try await clickControl("复制源码", within: ".diagram-source", web: web)
        try await AISelfCheck.wait { NSPasteboard.general.string(forType: .string)?.contains("A --> B") == true }
        _ = try await web.evaluateJavaScript("document.querySelector('.followup').scrollIntoView({block:'center'})")
        try await check(web, """
            (()=>{const row=document.querySelector('.followup'),buttons=row.querySelectorAll('button'),
                send=buttons[0].getBoundingClientRect(),add=buttons[1].getBoundingClientRect();
                return buttons.length===2 && buttons[0].querySelector('svg') && buttons[1].querySelector('svg') &&
                    send.right<=add.left && add.width===26 && add.height===26 &&
                    buttons[0].title==='直接发送' && buttons[1].title==='添加到对话';})()
            """, "推荐问题缺少独立的发送箭头和添加到对话按钮")
        if let path = ProcessInfo.processInfo.environment["PERCH_LAYOUT_EVIDENCE"] {
            let image = try await web.takeSnapshot(configuration: nil)
            if let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) {
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: path).appendingPathComponent("followup-controls.png"))
            }
        }
        try await fixture.click("[aria-label='添加到对话：继续解释']", web: web)
        try await AISelfCheck.wait { ai.drafts[owner]?.contains("继续解释") == true }
        guard ai.sessions[owner]?.requestID == nil else { throw PerchError("Fill followup sent a request") }
        print("PASS: table sort/copy, code/diagram copy, file versions/diff, sandbox and child-frame bridge rejection, followup fill")

        ai.archiveConversations([original.id])
        try await waitFor(web, "!document.getElementById('composer').isContentEditable && !document.getElementById('archive').hidden")
        try await fixture.click("#restore", web: web)
        try await AISelfCheck.wait { ai.sessions[owner]?.isArchived != true }
        let draft = ai.drafts[owner]
        web.controller?.webViewWebContentProcessDidTerminate(web)
        _ = try await ready(fixture.panel)
        try await waitFor(web, "document.getElementById('composer').textContent===draft", arguments: ["draft": draft ?? ""])
        print("PASS: archive read-only/restore, oversized draft rejection and WebKit process recovery retain controller state")

        ai.drafts[owner] = "独立未发送草稿"
        try await waitFor(web, "document.getElementById('composer').textContent==='独立未发送草稿'")
        _ = try await web.evaluateJavaScript("document.querySelector('.followup').scrollIntoView({block:'center'})")
        try await fixture.click(".followup-send svg", web: web)
        try await AISelfCheck.wait { ai.sessions[owner]?.messages.contains(where: { $0.role == "user" && $0.text == "继续解释" }) == true }
        try await AISelfCheck.wait { ai.sessions[owner]?.requestID == nil }
        guard ai.drafts[owner] == "独立未发送草稿" else { throw PerchError("Direct followup send consumed independent draft") }
        print("PASS: native recommendation arrow directly sends while retaining an independent composer draft")

        let clarificationOwner = ai.resumeConversation(clarification.id, tab: owner)
        host.rootView = AIChatSidebar(store: store, ai: ai, fullPage: true, owner: clarificationOwner, close: {}).defaultAppStorage(defaults)
        try await AISelfCheck.wait { find(host)?.controller?.owner == clarificationOwner }
        let clarificationWeb = try await ready(panel)
        try await waitFor(clarificationWeb, "!!document.querySelector('.clarification input[type=radio]')")
        try await check(clarificationWeb, "document.querySelector('.clarification>button').disabled", "未回答问题不能提交")
        try await fixture.click(".clarification input[type=radio]", web: clarificationWeb)
        try await check(clarificationWeb, "document.querySelector('.clarification input[type=text]').value==='简短' && !document.querySelector('.clarification>button').disabled",
                        "澄清选项未填入答案")
        try await fixture.click(".clarification input[type=text]", web: clarificationWeb)
        _ = try await clarificationWeb.evaluateJavaScript("document.querySelector('.clarification input[type=text]').select()")
        guard let editor = panel.firstResponder as? NSTextInputClient else { throw PerchError("Clarification input lost native focus") }
        editor.insertText("详细说明", replacementRange: NSRange(location: NSNotFound, length: 0))
        ai.drafts[clarificationOwner] = "保持独立草稿"
        try await waitFor(clarificationWeb, "document.getElementById('composer').textContent==='保持独立草稿'")
        try await check(clarificationWeb, "document.querySelector('.clarification input[type=text]').value==='详细说明'", "刷新丢失澄清答案")
        try await clickControl("提交并继续", within: ".clarification", web: clarificationWeb)
        try await AISelfCheck.wait { ai.sessions[clarificationOwner]?.messages.first?.clarification?.answers == ["详细说明"] }
        guard ai.drafts[clarificationOwner] == "保持独立草稿" else { throw PerchError("Clarification consumed unrelated composer draft") }
        try await AISelfCheck.wait { ai.sessions[clarificationOwner]?.requestID == nil }
        print("PASS: native clarification choices/custom text/submit preserve answers across refresh and retain an unrelated draft")
    }
    #endif
}
