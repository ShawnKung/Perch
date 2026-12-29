import AppKit
import SwiftUI
import WebKit

@MainActor
enum SettingsPageSelfCheck {
    static func routes() {
        for route in SettingsRoute.allCases {
            precondition(URLInput.parseNavigation(route.url.absoluteString, search: false) == route.url)
            precondition(URLInput.parse(route.url.absoluteString, search: false) == nil)
        }
        precondition(URLInput.parseNavigation(" PERCH://Settings/ ", search: false) == SettingsRoute.general.url)
        for invalid in ["https://settings/ai", "perch://settings.invalid/ai", "perch://settings/ai/extra",
                        "perch://settings/%61i", "perch://settings/ai?q=1", "perch://settings/ai#x",
                        "perch://user@settings/ai", "perch://settings:80/ai"] {
            precondition(SettingsRoute(URL(string: invalid)) == nil)
        }
        print("PASS: settings deep links are canonical and limited to bundled routes")
    }

    static func markdownExport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let builtIn = AISubagentThread(providerID: UUID(), model: "fixture", effort: nil, route: .off, searchID: nil,
            messages: [AIMessage(role: "assistant", text: "内置回答", reasoning: "内置思考")])
        let external = ACPChildSession(remoteID: "fixture", parentID: nil, title: "Worker [A]",
            messages: [AIMessage(role: "assistant", text: "外部回答",
                agentTools: [AIAgentTool(id: "tool", title: "检查", status: "completed", detail: "工具结果")])])
        let nested = ACPChildSession(remoteID: "nested", parentID: external.id, title: "Nested",
            messages: [AIMessage(role: "assistant", text: "嵌套回答")])
        let session = AISession(messages: [
            AIMessage(role: "assistant", text: "主回答", reasoning: "先分派内置任务", researchTasks: [
                AIResearchTaskSummary(title: "Worker [A]", status: "completed", thread: builtIn)
            ]),
            AIMessage(role: "user", text: "再问一轮"),
            AIMessage(role: "assistant", text: "第二轮回答", reasoning: "再分派外部任务", agentTools: [
                AIAgentTool(id: "delegate", title: "派发", status: "completed", childLinks: [external.id, external.id])
            ])
        ], summaryTitle: "分析/核对", acpChildren: [external, nested])
        func read(_ root: URL, _ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw PerchError("Markdown export: \(message)") }
        }
        let single = AIConversationMarkdownExport(session, includeSubagents: false)
        try require(!single.isDirectory, "unchecked preference must keep a single file")
        try single.write(to: directory.appendingPathComponent("single.md"))
        let singleText = try read(directory, "single.md")
        try require(singleText == session.markdown && !singleText.contains("subagents/"), "single-file export changed")
        try require(!AIConversationMarkdownExport(AISession(messages: session.messages.map {
            AIMessage(role: $0.role, text: $0.text)
        }), includeSubagents: true).isDirectory, "conversation without children should not create a directory")
        let bundle = AIConversationMarkdownExport(session, includeSubagents: true)
        try require(bundle.isDirectory && bundle.name == "分析-核对", "folder name or enablement")
        try bundle.write(to: directory)
        try bundle.write(to: directory)
        let moved = directory.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: directory.appendingPathComponent(bundle.name), to: moved)
        let index = try read(moved, "README.md")
        let first = try read(moved, "subagents/1.md")
        let second = try read(moved, "subagents/2.md")
        let third = try read(moved, "subagents/3.md")
        let expectedOrder = ["先分派内置任务", "[Worker \\[A\\]](subagents/1.md)", "主回答", "再问一轮",
                             "再分派外部任务", "[Worker \\[A\\]](subagents/2.md)", "第二轮回答"]
        let positions = expectedOrder.compactMap { index.range(of: $0)?.lowerBound }
        try require(positions.count == expectedOrder.count && positions.sorted() == positions &&
            index.components(separatedBy: "subagents/2.md").count == 2 && !index.contains("[Nested]"),
            "child links should appear once between thinking and the corresponding reply")
        try require(first.contains("内置回答") && first.contains("内置思考") && first.contains("(../README.md)") &&
            second.contains("工具结果") && second.hasPrefix("# Worker [A]\n\n**子 Agent**\n\n- [Nested](3.md)") &&
            third.contains("(2.md)"), "child content, early fallback links or backlinks")
        let duplicate = try read(directory, "\(bundle.name) (2)/README.md")
        try require(duplicate == index, "repeated export should not overwrite the first folder")
        let branch = AISession(id: external.id, messages: external.messages, summaryTitle: external.displayTitle,
                                acpChildren: session.acpChildren)
        let branchExport = AIConversationMarkdownExport(branch, includeSubagents: true)
        try branchExport.write(to: directory)
        let branchIndex = try read(directory, "\(branchExport.name)/README.md")
        try require(branchIndex.contains("[Nested](subagents/1.md)") && !branchIndex.contains("主回答"),
            "exporting a selected child must only include its descendants")
        print("PASS: Markdown export preserves single-file mode, portable child links, nesting and collision handling")
    }

    static func ui() async throws {
        try markdownExport()
        let suite = "dev.perch.settings.ui.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        let store = Store(defaults: defaults)
        let panel = Panel(contentRect: NSRect(x: 120, y: 120, width: 1040, height: 760),
                          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close(); defaults.removePersistentDomain(forName: suite) }
        store.openSettings()
        let id = store.selected!
        let web = store.browser!.webView
        panel.contentView = RootHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        panel.bindTabFocus(to: store)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let fixture = HomePageFixture(store: store, panel: panel)
        try await AISelfCheck.wait { web.url == SettingsRoute.general.url && web.window === panel && !web.isLoading }
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('#showWindowOnLaunch')?.checked===false")
        _ = try await web.callAsyncJavaScript("""
            window.settingsFixtureDocument = document.querySelector('#navigation');
            const update=window.perchUpdate;
            window.perchUpdate=state=>{update(state);window.settingsFixtureState=state};
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        func scopeReady(_ scope: String) async throws {
            try await AIChatPageSelfCheck.waitFor(web, "window.settingsFixtureState?.library?.scope===scope",
                                                 arguments: ["scope": scope])
            precondition(store.settingsBookmarkScope == scope)
        }
        try await fixture.click("#showWindowOnLaunch", web: web)
        try await AISelfCheck.wait { store.settings.showWindowOnLaunch }
        precondition(store.settings.newTabPlacement == .afterCurrent)
        try await AIChatPageSelfCheck.waitFor(web, """
            (()=>{
                const control=document.getElementById('newTabPlacement');
                return control.value==='afterCurrent' &&
                    Array.from(control.options).map(option=>[option.value,option.textContent].join(':')).join(',')===
                        'afterCurrent:当前所选下方,bottom:底部';
            })()
            """)
        _ = try await web.callAsyncJavaScript("""
            const control=document.getElementById('newTabPlacement');
            control.value='bottom';control.dispatchEvent(new Event('change'));
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AISelfCheck.wait { store.settings.newTabPlacement == .bottom }
        precondition(Store(defaults: defaults).settings.newTabPlacement == .bottom)
        _ = try await web.callAsyncJavaScript("""
            const control=document.getElementById('newTabPlacement');
            control.value='afterCurrent';control.dispatchEvent(new Event('change'));
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AISelfCheck.wait { store.settings.newTabPlacement == .afterCurrent }
        try await fixture.click("a[href='perch://settings/ai']", web: web)
        try await AISelfCheck.wait { web.url == SettingsRoute.ai.url && !web.isLoading }
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('#aiSendWithCommand')?.value==='false'")
        try await AISelfCheck.wait { store.tabs.first?.address == SettingsRoute.ai.url.absoluteString }
        try await AIChatPageSelfCheck.check(web, """
            document.querySelector('[data-section=agents] .ai-providers').children.length===0 &&
            !document.body.innerText.includes('重新检测') &&
            !document.body.innerText.includes('DSH')
            """, "Agent templates must stay in the Add menu")
        _ = try await web.callAsyncJavaScript("""
            const menu=document.querySelector('[data-section=agents] .ai-add');
            const trigger=menu.querySelector('.ai-add-trigger');
            trigger.click();
            if(trigger.getAttribute('aria-expanded')!=='true')throw new Error('Agent templates did not open');
            [...menu.querySelectorAll('.controls button')].find(b=>b.textContent==='DSH').click();
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AIChatPageSelfCheck.waitFor(web, """
            !document.querySelector('.ai-overview').hidden &&
            document.querySelector('.ai-agent-setup')?.getAttribute('aria-label')==='添加 DSH' &&
            document.querySelector('.ai-agent-setup + .ai-add')!==null &&
            /已检测到|未检测到|需要 Node/.test(document.querySelector('.ai-agent-setup').innerText)
            """)
        precondition(store.ai.providers.allSatisfy { $0.agent == nil }, "Discovery must not save Agent configurations.")
        _ = try await web.callAsyncJavaScript("document.querySelector('.ai-agent-setup button').click()",
            arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.ai-agent-setup').hidden")
        try await AIChatPageSelfCheck.check(web, """
            (() => {
                const duration=document.querySelector('#aiRevealDuration'), width=document.querySelector('#aiRevealWidth');
                return duration.min==='0' && duration.max==='1000' && duration.value==='400' &&
                    width.min==='0' && width.max==='1000' && width.value==='600';
            })()
            """, "AI animation sliders must show defaults and allow the full range")
        _ = try await web.callAsyncJavaScript("""
            for (const [id,value] of [['aiRevealDuration',0],['aiRevealWidth',1000]]) {
                const slider=document.getElementById(id);
                slider.value=value;
                slider.dispatchEvent(new Event('change'));
            }
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AISelfCheck.wait { store.settings.aiRevealDuration == 0 && store.settings.aiRevealWidth == 1000 }
        let savedAnimation = Store(defaults: defaults).settings
        precondition(savedAnimation.aiRevealDuration == 0 && savedAnimation.aiRevealWidth == 1000)
        try await AIChatPageSelfCheck.check(web, """
            (() => {
                const control=document.querySelector('#aiHistoryPageSize');
                return control.value==='10' && Array.from(control.options).map(option=>option.value).join(',')==='10,20,all';
            })()
            """, "History page size must default to 10 and expose all three choices")
        _ = try await web.callAsyncJavaScript("""
            const control=document.getElementById('aiHistoryPageSize');
            control.value='20';
            control.dispatchEvent(new Event('change',{bubbles:true}));
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AISelfCheck.wait { store.settings.aiHistoryPageSize == .twenty }
        precondition(Store(defaults: defaults).settings.aiHistoryPageSize == .twenty)
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('#aiExportSubagents')?.checked===false")
        _ = try await web.callAsyncJavaScript("document.querySelector('#aiExportSubagents').scrollIntoView({block:'center'})",
            arguments: [:], in: nil, contentWorld: .defaultClient)
        try await fixture.click("#aiExportSubagents", web: web)
        try await AISelfCheck.wait { store.settings.aiExportSubagents }
        precondition(Store(defaults: defaults).settings.aiExportSubagents)
        store.openSettings()
        precondition(store.selected == id && store.tabs.count == 1 && panel.attachedSheet == nil)
        // Attempt a valid bridge command from the wrong category.
        _ = try await web.callAsyncJavaScript("""
            webkit.messageHandlers.perchSettings.postMessage({action:'change',key:'showWindowOnLaunch',value:false});
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        store.browser?.goBack()
        try await AISelfCheck.wait { web.url == SettingsRoute.general.url && !web.isLoading }
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('#showWindowOnLaunch')?.checked===true")
        try await AISelfCheck.wait { store.tabs.first?.address == SettingsRoute.general.url.absoluteString }
        store.browser?.goForward()
        try await AIChatPageSelfCheck.waitFor(web,
            "location.href===url && document.querySelector('main').dataset.route==='ai'",
            arguments: ["url": SettingsRoute.ai.url.absoluteString])
        try await AISelfCheck.wait { store.tabs.first?.address == SettingsRoute.ai.url.absoluteString }
        store.browser?.goBack()
        try await AIChatPageSelfCheck.waitFor(web,
            "location.href===url && document.querySelector('main').dataset.route==='general'",
            arguments: ["url": SettingsRoute.general.url.absoluteString])
        try await AISelfCheck.wait { store.tabs.first?.address == SettingsRoute.general.url.absoluteString }
        precondition(Store(defaults: defaults).settings.showWindowOnLaunch && store.history.isEmpty)
        let bounds = """
            (()=>{const {left,width}=document.querySelector('#content').getBoundingClientRect();return [left,width];})()
            """
        let standardBounds = try await web.evaluateJavaScript(bounds) as? [Double]
        func script(_ source: String) async throws {
            _ = try await web.callAsyncJavaScript(source, arguments: [:], in: nil, contentWorld: .defaultClient)
        }
        func route(_ route: SettingsRoute, _ ready: String) async throws {
            store.openSettings(route)
            try await AISelfCheck.wait { web.url == route.url && !web.isLoading }
            try await AIChatPageSelfCheck.waitFor(web, ready)
            try await AIChatPageSelfCheck.check(web, """
                window.settingsFixtureDocument === document.querySelector('#navigation') &&
                getComputedStyle(document.documentElement).getPropertyValue('--settings-width').trim()==='900px' &&
                document.querySelector('style').textContent.includes('--perch-accent:'+accent) &&
                [...document.querySelectorAll('button')].every(button=>
                    ['Top','Right','Bottom','Left'].every(side=>getComputedStyle(button)['border'+side+'Width']==='0px')) &&
                getComputedStyle(document.documentElement).backgroundColor===getComputedStyle(document.body).backgroundColor
                """, "Settings must share one themed document and a 900px maximum width (\(route.rawValue))",
                arguments: ["accent": store.settings.theme.webColors["accent"]!])
            precondition(store.selected == id && panel.attachedSheet == nil)
        }
        try await route(.appearance, "Boolean(document.querySelector('#chatFontSize'))")
        for key in ["mainBarIconMode", "defaultGroupBarIconMode"] {
            _ = try await web.callAsyncJavaScript("""
                const control = document.getElementById(key);
                control.value = 'defaultIcon';
                control.dispatchEvent(new Event('change', {bubbles:true}));
                """, arguments: ["key": key], in: nil, contentWorld: .defaultClient)
            try await AISelfCheck.wait {
                key == "mainBarIconMode" ? store.settings.mainBarIconMode == .defaultIcon :
                    store.settings.defaultGroupBarIconMode == .defaultIcon
            }
        }
        let iconSettings = Store(defaults: defaults).settings
        precondition(iconSettings.mainBarIconMode == .defaultIcon && iconSettings.defaultGroupBarIconMode == .defaultIcon)
        let originalTheme = store.settings.theme
        for color in ThemeColor.allCases {
            try await AIChatPageSelfCheck.clickDOM(".swatch[data-theme='\(color.rawValue)']", web: web)
            try await AISelfCheck.wait { store.settings.theme == color && PerchTheme.shared.selection == color }
            try await AIChatPageSelfCheck.waitFor(web,
                "document.querySelector('.swatch[aria-pressed=true]')?.dataset.theme===name && " +
                "getComputedStyle(document.documentElement).getPropertyValue('--perch-ink').trim()===ink",
                arguments: ["name": color.rawValue, "ink": color.webColors["ink"]!])
            precondition(Store(defaults: defaults).settings.theme == color)
            if let output = ProcessInfo.processInfo.environment["PERCH_PALETTE_SCREENSHOTS"] {
                let directory = URL(fileURLWithPath: output, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try await Task.sleep(nanoseconds: 250_000_000)
                if let root = panel.contentView, let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                    root.cacheDisplay(in: root.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])?.write(
                        to: directory.appendingPathComponent("settings-\(color.rawValue).png"))
                }
            }
        }
        try await AIChatPageSelfCheck.clickDOM(".swatch[data-theme='\(originalTheme.rawValue)']", web: web)
        try await AISelfCheck.wait { store.settings.theme == originalTheme }
        print("PASS: all eight theme swatches update shared text colors and persist")
        try await script("const x=document.querySelector('#chatFontSize'); x.value=18; x.dispatchEvent(new Event('change'));")
        try await AISelfCheck.wait { store.settings.chatFontSize == 18 }
        try await AIChatPageSelfCheck.clickDOM("#reset-chat-font", web: web)
        try await AISelfCheck.wait { store.settings.chatFontSize == 14 }
        try await AIChatPageSelfCheck.check(web, """
            (()=>{const style=getComputedStyle(document.querySelector('#reset-chat-font'));
              return style.outlineStyle==='none' && style.borderTopWidth==='0px' && style.boxShadow==='none';
            })() &&
                [...document.querySelectorAll('.swatch')].every(button=>getComputedStyle(button).outlineStyle==='none') &&
                getComputedStyle(document.querySelector('.swatch[aria-pressed=true]'),'::after').content.includes('✓')
            """, "字号重置按钮有多余边框，或主题选中标记丢失")
        print("PASS: font resets to default and theme selection uses a checkmark")
        try await AIChatPageSelfCheck.check(web, """
            [...document.querySelectorAll('section')].some(section=>
                section.querySelector('h2')?.textContent==='Chat 页' &&
                [...section.querySelectorAll('.row')].map(row=>row.firstElementChild.textContent).join(',')==='字号,页宽')
            """, "Chat 页设置分组或行文案不符合设计")
        try await script("""
            const width=document.querySelector('#chatContentWidth');
            width.value=1160; width.dispatchEvent(new Event('input')); width.dispatchEvent(new Event('change'));
            """)
        try await AISelfCheck.wait { store.settings.chatContentWidth == 1160 }
        precondition(Store(defaults: defaults).settings.chatContentWidth == 1160)
        try await AIChatPageSelfCheck.check(web,
            "document.querySelector('.chat-width-control output').textContent==='铺满'",
            "铺满宽度未显示为铺满")
        try await script("""
            const width=document.querySelector('#chatContentWidth');
            width.value=920; width.dispatchEvent(new Event('input')); width.dispatchEvent(new Event('change'));
            """)
        try await AISelfCheck.wait { store.settings.chatContentWidth == 920 }
        try await AIChatPageSelfCheck.check(web,
            "document.querySelector('.chat-width-control output').textContent==='920 px'",
            "Chat 页宽未显示所选数值")
        _ = try await web.callAsyncJavaScript("""
            const width=document.querySelector('#chatContentWidth');
            width.value=720; width.dispatchEvent(new Event('input')); width.dispatchEvent(new Event('change'));
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AISelfCheck.wait { store.settings.chatContentWidth == 720 }
        print("PASS: Chat page width slider, ticks, full width and persistence")
        let preview = store.settings.theme == .rose ? ThemeColor.blue : .rose
        _ = try await web.callAsyncJavaScript("""
            webkit.messageHandlers.perchSettings.postMessage({action:'previewTheme',theme});
            """, arguments: ["theme": preview.rawValue], in: nil, contentWorld: .defaultClient)
        try await AISelfCheck.wait { PerchTheme.shared.selection == preview }
        try await route(.bookmarks, "Boolean(document.querySelector('#bookmark-list'))")
        let bookmarksBounds = try await web.evaluateJavaScript(bounds) as? [Double]
        precondition(bookmarksBounds != nil && bookmarksBounds == standardBounds)
        precondition(PerchTheme.shared.selection == store.settings.theme)
        try await script("""
            const send = body => webkit.messageHandlers.perchSettings.postMessage(body);
            send({action:'folder',title:'Fixture folder'});
            send({action:'save',title:'Fixture bookmark',address:'https://settings-fixture.invalid/'});
            """)
        try await AISelfCheck.wait { store.bookmarkFolders.contains { $0.title == "Fixture folder" } &&
            store.sites.contains { $0.title == "Fixture bookmark" } }
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('#bookmark-list')?.textContent.includes('Fixture bookmark')")
        let folder = store.bookmarkFolders.first { $0.title == "Fixture folder" }!
        precondition(store.add(title: "Nested fixture", address: "https://nested-fixture.invalid/", folderID: folder.id))
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.bookmark-children[inert]')?.textContent.includes('Nested fixture')")
        try await AIChatPageSelfCheck.check(web, """
            document.querySelector('.folder-glyph path').getAttribute('d') === expected
            """, "Collapsed bookmark folder did not use the shared outline icon",
            arguments: ["expected": DirectoryIcon.svgPath(expanded: false)])
        try await AIChatPageSelfCheck.check(web, """
            document.querySelector('#bookmark-scope').getBoundingClientRect().right <
                document.querySelector('#bookmark-list').getBoundingClientRect().left
            """, "Bookmark categories must sit beside the list")
        try await script("""
            const selector='.bookmark-children';
            document.querySelector('.bookmark-disclosure').addEventListener('click',()=>{
                const branch=document.querySelector(selector), end=branch.firstElementChild.scrollHeight, start=performance.now();
                function sample(now){
                    const height=branch.getBoundingClientRect().height;
                    if(height>0 && height<end)document.body.dataset.sawFolderMotion='true';
                    if(now-start<260)requestAnimationFrame(sample);
                }
                requestAnimationFrame(sample);
            },{once:true});
            const bounds=()=>JSON.stringify([...document.querySelectorAll('#bookmark-scope,#bookmark-list,.bookmark-footer')].map(el=>{
                const r=el.getBoundingClientRect();return [r.x,r.y,r.width,r.height];
            }));
            document.body.dataset.bookmarkBounds=bounds();
            """)
        try await fixture.click(".bookmark-disclosure", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.bookmark-children[data-expanded]')?.textContent.includes('Nested fixture')")
        try await AIChatPageSelfCheck.check(web, """
            document.querySelector('.bookmark-disclosure').childElementCount === 0 &&
            document.querySelector('.folder-glyph').getAttribute('viewBox') === '0 0 16 16' &&
            document.querySelector('.folder-glyph path').getAttribute('d') === expected &&
            getComputedStyle(document.querySelector('.folder-glyph')).fill === 'none'
            """, "Expanded bookmark folder did not use the shared outline icon",
            arguments: ["expected": DirectoryIcon.svgPath(expanded: true)])
        try await AIChatPageSelfCheck.waitFor(web, "matchMedia('(prefers-reduced-motion: reduce)').matches || document.body.dataset.sawFolderMotion==='true'")
        try await fixture.click(".bookmark-branch .bookmark-item-name", web: web)
        try await AIChatPageSelfCheck.waitFor(web, """
            document.querySelector('.bookmark-branch .bookmark-item-name')?.getAttribute('aria-pressed') === 'true'
            """)
        try await fixture.click(".bookmark-branch .bookmark-open", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.bookmark-heading').textContent.includes('Fixture folder')")
        try await scopeReady("folder:" + folder.id.uuidString)
        let homeAction = ".bookmark-icon-action[aria-label='从首页移除 Nested fixture']"
        try await AIChatPageSelfCheck.waitFor(web, "Boolean(document.querySelector(selector))",
                                             arguments: ["selector": homeAction])
        _ = try await web.evaluateJavaScript("""
            document.addEventListener('click',event=>window.fixtureBookmarkClick={
                label:event.target.closest('button')?.getAttribute('aria-label'),
                trusted:event.isTrusted},true);
            """)
        try await fixture.click(homeAction, web: web)
        do {
            try await AISelfCheck.wait { store.sites.first { $0.title == "Nested fixture" }?.showOnHome == false }
        } catch {
            let state = try await web.evaluateJavaScript("""
                JSON.stringify({click:window.fixtureBookmarkClick,
                    heading:document.querySelector('.bookmark-heading').textContent,
                    actions:[...document.querySelectorAll('.bookmark-icon-action')].map(b=>b.getAttribute('aria-label'))})
                """)
            throw PerchError("Bookmark home action: \(state ?? "nil"); \(error)")
        }
        try await fixture.click(".bookmark-heading button", web: web)
        try await scopeReady("all")
        try await AIChatPageSelfCheck.check(web, """
            document.body.dataset.bookmarkBounds===JSON.stringify(
                [...document.querySelectorAll('#bookmark-scope,#bookmark-list,.bookmark-footer')].map(el=>{
                    const r=el.getBoundingClientRect();return [r.x,r.y,r.width,r.height];
                })) && document.querySelector('.bookmark-footer').getBoundingClientRect().bottom > innerHeight-28
            """, "Entering and leaving a bookmark folder must keep both panes and the footer in place")
        store.importedBookmarks["Fixture Browser"] = [
            BookmarkNode(title: "Imported folder", address: nil, children: [
                BookmarkNode(title: "Imported child", address: "https://imported-fixture.invalid/", children: nil)
            ])
        ] + (1...30).map {
            BookmarkNode(title: "Imported fixture \($0)", address: "https://imported-fixture.invalid/\($0)", children: nil)
        }
        try await AIChatPageSelfCheck.waitFor(web, "Boolean(document.querySelector('[data-scope=\"imported:Fixture Browser\"]'))")
        try await fixture.click("[data-scope='imported:Fixture Browser']", web: web)
        try await scopeReady("imported:Fixture Browser")
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.bookmark-children[inert]')?.textContent.includes('Imported child')")
        try await AIChatPageSelfCheck.clickDOM(".bookmark-disclosure", web: web)
        try await AIChatPageSelfCheck.waitFor(web, """
            document.querySelector('.bookmark-children[data-expanded]:not([inert])')?.textContent.includes('Imported child')
            """)
        let bookmarkScroll = try await web.callAsyncJavaScript("""
            const list=document.querySelector('#bookmark-list');
            list.scrollTop=120;
            return list.scrollTop;
            """, arguments: [:], in: nil, contentWorld: .defaultClient) as? Double
        guard let bookmarkScroll, bookmarkScroll > 0 else { throw PerchError("Imported bookmark fixture must allow scrolling") }
        try await route(.about, "!document.querySelector('#search').hidden")
        store.browser?.goBack()
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('#bookmark-list')?.scrollTop===offset",
                                             arguments: ["offset": bookmarkScroll])
        var model = AIConfiguration(provider: .custom, baseURL: "https://model-fixture.invalid/v1", model: "fixture")
        model.name = "Fixture model provider"
        precondition(store.ai.save(model, key: "fixture-key-not-for-html"))
        try await route(.ai, "Boolean(document.querySelector('[data-provider]'))")
        let searchCount = store.ai.searchProviders.count
        try await AIChatPageSelfCheck.clickDOM("[data-action='add-search']", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.ai-page-heading h2')?.textContent==='添加联网搜索供应商'")
        precondition(store.ai.searchProviders.count == searchCount)
        try await AIChatPageSelfCheck.check(web, """
            (()=>{const header=document.querySelector('.ai-page-heading'),
                icon=header.querySelector('svg').getBoundingClientRect(),
                field=document.querySelector('.ai-grid .entry-field').getBoundingClientRect(),
                title=header.querySelector('h2');
                return Math.abs(icon.left+1-field.left)<1 &&
                    getComputedStyle(title).textAlign==='right' &&
                    Math.abs(title.getBoundingClientRect().right-field.right)<1;})()
            """, "Secondary editor arrow must align with form labels and title must stay on the right")
        try await AIChatPageSelfCheck.clickDOM(".ai-page-heading .settings-back", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "!document.querySelector('.ai-overview').hidden")
        try await AIChatPageSelfCheck.waitFor(web, "window.settingsFixtureState?.ai?.draftSearch===null")
        precondition(store.ai.searchProviders.count == searchCount)
        try await AIChatPageSelfCheck.clickDOM("[data-action='add-search']", web: web)
        try await AIChatPageSelfCheck.waitFor(web, """
            document.querySelector('.ai-editor:not([hidden]) input[placeholder="搜索供应商名称"]')!==null
            """)
        try await script("document.querySelector('input[placeholder=\"搜索供应商名称\"]').value='Synthetic confirmed search';")
        try await AIChatPageSelfCheck.clickDOM("[data-action='confirm-settings']", web: web)
        try await AISelfCheck.wait { store.ai.searchProviders.count == searchCount + 1 }
        try await AIChatPageSelfCheck.waitFor(web, "!document.querySelector('.ai-overview').hidden")
        let aiBounds = try await web.evaluateJavaScript(bounds) as? [Double]
        precondition(aiBounds != nil && aiBounds == standardBounds)
        try await AIChatPageSelfCheck.check(web, "!document.querySelector('input[type=password]')",
                                             "AI overview must keep credential fields in the editor")
        try await AIChatPageSelfCheck.clickDOM("[data-provider] button", label: "编辑", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.ai-editor:not([hidden]) input[type=password]') !== null")
        try await AIChatPageSelfCheck.check(web, """
            document.querySelector('.ai-advanced-toggle')?.getAttribute('aria-expanded')==='false' &&
                document.querySelector('.ai-advanced-body')?.inert===true
            """, "Advanced provider fields must start collapsed")
        try await AIChatPageSelfCheck.clickDOM(".ai-advanced-toggle", web: web)
        try await AIChatPageSelfCheck.waitFor(web, """
            document.querySelector('.ai-advanced-toggle')?.getAttribute('aria-expanded')==='true' &&
                document.querySelector('.ai-advanced-body')?.inert===false
            """)
        try await fixture.click(".ai-editor input[placeholder='模型供应商名称']", web: web)
        try await fixture.key(48, "\t")
        try await AIChatPageSelfCheck.check(web, """
            document.activeElement.matches('input,select,textarea') &&
                getComputedStyle(document.activeElement).outlineStyle==='none' &&
                getComputedStyle(document.activeElement).boxShadow==='none' &&
                !document.body.innerText.includes('连接已安装的本地 ACP Agent') &&
                !document.body.innerText.includes('需供应商支持；聊天中可随时开关')
            """, "设置输入框仍有蓝色焦点描边或冗余说明")
        print("PASS: native settings focus has no outline/shadow; redundant instructions removed")
        try await AIChatPageSelfCheck.check(web, """
            !document.body.innerText.includes('fixture-key-not-for-html') &&
                [...document.querySelectorAll('input[type=password]')].every(x=>x.value==='') &&
                document.querySelector('.ai-overview').hidden
            """, "Saved API keys must stay out of the DOM")
        try await script("""
            document.querySelector('.ai-editor input[placeholder="模型供应商名称"]').value='Updated fixture provider';
            document.querySelector('.ai-editor input[type=password]').value='unsaved-fixture-key';
            """)
        try await fixture.click("a[href='perch://settings/about']", web: web)
        try await AISelfCheck.wait { store.tabs.first?.address == SettingsRoute.about.url.absoluteString }
        store.browser?.goBack()
        try await AIChatPageSelfCheck.waitFor(web, """
            document.querySelector('.ai-editor:not([hidden]) input[placeholder="模型供应商名称"]')?.value==='Updated fixture provider' &&
            document.querySelector('.ai-editor input[type=password]')?.value===''
            """)
        try await fixture.click(".ai-editor-heading button", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "!document.querySelector('.ai-overview').hidden")
        precondition(store.ai.providers.contains { $0.name == "Fixture model provider" })
        precondition(!store.ai.providers.contains { $0.name == "Updated fixture provider" })
        try await AIChatPageSelfCheck.clickDOM("[data-provider] button", label: "编辑", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "!document.querySelector('.ai-editor').hidden")
        try await AIChatPageSelfCheck.clickDOM(".ai-advanced-toggle", web: web)
        try await AIChatPageSelfCheck.waitFor(web, """
            document.querySelector('.ai-advanced-body')?.inert===false
            """)
        try await script("document.querySelector('input[placeholder=\"模型供应商名称\"]').value='Updated fixture provider';")
        try await AIChatPageSelfCheck.clickDOM("[data-action='confirm-settings']", web: web)
        do {
            try await AISelfCheck.wait { store.ai.providers.contains { $0.name == "Updated fixture provider" } }
        } catch {
            let detail = try? await web.callAsyncJavaScript("""
                return JSON.stringify({receipt:window.settingsFixtureState?.receipt,error:window.settingsFixtureState?.error,
                    status:document.querySelector('#status')?.textContent,
                    editor:document.querySelector('.ai-editor')?.outerHTML});
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            throw PerchError("Provider confirmation failed: \(detail ?? "unavailable"); \(error.localizedDescription)")
        }
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.ai-overview:not([hidden])')?.innerText.includes('Updated fixture provider')")
        _ = try store.passwords.save([SavedPassword(origin: "https://settings-fixture.invalid/", username: "fixture-user", password: "fixture-secret-not-for-html")])
        try await route(.passwords, "document.querySelector('#password-list')?.textContent.includes('fixture-user')===true")
        try await AIChatPageSelfCheck.check(web, "!document.body.innerText.includes('fixture-secret-not-for-html')", "Password list must not expose saved secrets")
        try await AIChatPageSelfCheck.check(web, "document.querySelector('.password-account .settings-menu-items').hidden",
                                             "Password actions must start collapsed")
        try await fixture.click(".password-account .settings-menu > button", web: web)
        try await AIChatPageSelfCheck.waitFor(web, """
            [...document.querySelectorAll('.password-account .settings-menu-items:not([hidden]) button')].map(b=>b.textContent).join(',')==='查看,复制,修改,删除' &&
            document.querySelector('.password-account .settings-menu > button').getAttribute('aria-expanded')==='true'
            """)
        try await fixture.click(".password-account .settings-menu-items button:nth-child(3)", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "Boolean(document.querySelector('input[autocomplete=new-password]'))")
        try await route(.importer, "document.body.innerText.includes('导出 ZIP')")
        try await AIChatPageSelfCheck.check(web, """
            (() => {
                const button=document.querySelector('button[aria-label="导入操作"]');
                const row=button.parentElement, detail=row.querySelector('.desc');
                detail.textContent='部分导入完成：'+'更新书签、新增历史记录，跳过无法导入的 Cookie。'.repeat(20);
                button.scrollIntoView({block:'center'});
                const b=button.getBoundingClientRect(), r=row.getBoundingClientRect();
                const hit=document.elementFromPoint(b.left+b.width/2,b.top+b.height/2);
                return getComputedStyle(button).whiteSpace==='nowrap' && b.height<45 &&
                    b.right<=r.right && row.scrollWidth===row.clientWidth && hit===button;
            })()
            """, "Long import status should leave the import button on one line and clickable")
        try await route(.about, "document.body.innerText.includes('检查更新')")
        panel.setContentSize(NSSize(width: 640, height: 580))
        try await route(.bookmarks, "Boolean(document.querySelector('#bookmark-list')) && innerWidth<=780")
        try await AIChatPageSelfCheck.check(web, """
            (() => {
                const s=document.querySelector('#bookmark-scope'), l=document.querySelector('#bookmark-list');
                const sr=s.getBoundingClientRect(), lr=l.getBoundingClientRect();
                return sr.bottom<=lr.top && Math.abs(sr.width-lr.width)<1 && l.scrollWidth===l.clientWidth;
            })()
            """, "Compact bookmarks should put the categories above a full-width list")
        try await fixture.click("[data-scope='root']", web: web)
        try await scopeReady("root")
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.bookmark-disclosure')?.getAttribute('aria-expanded')==='true'")
        try await AIChatPageSelfCheck.waitFor(web, """
            (() => {
                const l=document.querySelector('#bookmark-list'), r=document.querySelector('.bookmark-children[data-expanded] .bookmark-open');
                return r && r.getBoundingClientRect().right<=l.getBoundingClientRect().right && l.scrollWidth===l.clientWidth;
            })()
            """)
        try await fixture.click(".bookmark-branch .bookmark-open", web: web)
        try await scopeReady("folder:" + folder.id.uuidString)
        try await fixture.click(".bookmark-icon-action[aria-label^='显示在首页']", web: web)
        try await AISelfCheck.wait { store.sites.first { $0.title == "Nested fixture" }?.showOnHome == true }
        print("PASS: HTML settings routes, native clicks, preferences, bookmark trees and home actions, AI editing, credential boundaries and import controls")
    }
}
