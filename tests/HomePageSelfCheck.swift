import AppKit
import SwiftUI
import WebKit

@MainActor
struct HomePageFixture {
    let store: Store
    let panel: Panel
    func home(line: UInt = #line) async throws -> HomePageWebView {
        func find(_ view: NSView) -> HomePageWebView? {
            if let web = view as? HomePageWebView,
               web.controller?.tabID == (store.selected ?? AIController.homeID),
               web.window === panel, !web.isHiddenOrHasHiddenAncestor { return web }
            return view.subviews.lazy.compactMap(find).first
        }
        for _ in 0..<100 {
            if let web = panel.contentView.flatMap(find), web.title == "新标签页", !web.isLoading,
               web.controller?.tabID == (store.selected ?? AIController.homeID) {
                let ready = try? await web.callAsyncJavaScript("""
                    return document.documentElement.dataset.owner===owner &&
                        JSON.stringify([...document.querySelectorAll('#shortcuts .shortcut')].map(e=>e.dataset.id))===JSON.stringify(ids);
                    """, arguments: ["owner": (store.selected ?? AIController.homeID).uuidString,
                                    "ids": store.homeShortcuts.map { $0.id.uuidString }], in: nil, contentWorld: .defaultClient)
                if ready as? Bool == true, web.window === panel, web.bounds.width > 0 { return web }
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        let web = panel.contentView.flatMap(find)
        let state = try? await web?.evaluateJavaScript("""
            JSON.stringify({owner:document.documentElement.dataset.owner,ids:[...document.querySelectorAll('#shortcuts .shortcut')].map(e=>e.dataset.id)})
            """)
        throw PerchError("HTML homepage did not finish loading at \(line): selected=\(String(describing: store.selected)), web=\(String(describing: web)), state=\(String(describing: state)), expected=\(store.homeShortcuts.map(\.id))")
    }
    func point(_ selector: String, web: WKWebView) async throws -> NSPoint {
        let result = try await web.callAsyncJavaScript("""
            const element=document.querySelector(selector);
            if(!element)throw new Error('Missing target: '+selector);
            const rect=element.getBoundingClientRect();
            return {x:rect.x+rect.width/2,y:rect.y+rect.height/2};
            """, arguments: ["selector": selector], in: nil, contentWorld: .defaultClient)
        guard let value = result as? [String: Double], let x = value["x"], let y = value["y"] else {
            throw PerchError("HTML target has no coordinates")
        }
        return web.convert(NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height-y), to: nil)
    }
    func mouse(_ type: NSEvent.EventType, at point: NSPoint) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 1, clickCount: type == .mouseMoved ? 0 : 1,
            pressure: type == .leftMouseDown || type == .leftMouseDragged ? 1 : 0)!
        NSApp.sendEvent(event)
    }
    func focus() async throws {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        if !panel.isKeyWindow { panel.focusWindow() }
        do { try await AISelfCheck.wait { NSApp.isActive && panel.isKeyWindow } }
        catch {
            throw PerchError("Native input activation timed out: active=\(NSApp.isActive), key=\(panel.isKeyWindow), visible=\(panel.isVisible), policy=\(NSApp.activationPolicy().rawValue), frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleURL?.path ?? "nil")")
        }
    }
    func click(_ selector: String, web: WKWebView) async throws {
        try await focus()
        do {
            try await AIChatPageSelfCheck.waitFor(web, """
                (()=>{const element=document.querySelector(selector);
                    if(!element || element.closest('[inert]'))return false;
                    const rect=element.getBoundingClientRect();
                    return rect.width>0 && rect.height>0;
                })()
                """, arguments: ["selector": selector])
        } catch {
            throw PerchError("Click target \(selector) did not become visible and interactive: \(error)")
        }
        _ = try await web.callAsyncJavaScript("""
            document.querySelector(selector)?.scrollIntoView({block:'nearest',inline:'nearest'});
            """, arguments: ["selector": selector], in: nil, contentWorld: .defaultClient)
        let location = try await point(selector, web: web)
        let root = panel.contentView!
        let hit = root.hitTest(root.superview?.convert(location, from: nil) ?? location)
        guard hit === web || hit?.isDescendant(of: web) == true else {
            if let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/perch-click-failure.png"))
            }
            let viewport = try? await web.evaluateJavaScript("[innerWidth,innerHeight]")
            throw PerchError("Home click missed WebKit: \(selector), point=\(location), web=\(web.convert(web.bounds, to: nil)), viewport=\(String(describing: viewport)), hit=\(String(describing: hit))")
        }
        mouse(.mouseMoved, at: location)
        try await Task.sleep(nanoseconds: 40_000_000)
        mouse(.leftMouseDown, at: location)
        try await Task.sleep(nanoseconds: 40_000_000)
        mouse(.leftMouseUp, at: location)
        try await Task.sleep(nanoseconds: 120_000_000)
    }
    func type(_ text: String, web: HomePageWebView) async throws {
        try await click("#search", web: web)
        _ = try await web.evaluateJavaScript("document.getElementById('search').select()")
        guard let editor = panel.firstResponder as? NSTextInputClient else {
            throw PerchError("HTML search did not become the native text input client: \(String(describing: panel.firstResponder))")
        }
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(nanoseconds: 120_000_000)
        let value = try await web.evaluateJavaScript("document.getElementById('search').value") as? String
        guard value == text else { throw PerchError("Native WebKit insertion differs: \(value ?? "nil")") }
    }
    func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = []) async throws {
        try await focus()
        // Match the flags AppKit receives for physical arrow keys.
        let modifiers = (123...126).contains(code) ? flags.union([.function, .numericPad]) : flags
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSApp.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
        }
        try await Task.sleep(nanoseconds: 120_000_000)
    }
    func toolbar() -> NSTextField {
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? AddressTextField.Field, field.identifier?.rawValue == "toolbarAddress",
               field.ownerTab == store.selected, field.window === panel, !field.isHiddenOrHasHiddenAncestor { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(panel.contentView!)!
    }
}

@MainActor
enum HomePageSelfCheck {
    static func state() async throws {
        let suite = "dev.perch.home-state-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let store = Store(defaults: defaults)
        let panel = Panel(contentRect: NSRect(x: 150, y: 150, width: 850, height: 660),
                          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close(); defaults.removePersistentDomain(forName: suite) }
        store.sites = (0..<30).map { Site(title: "Home state \($0)", address: "http://127.0.0.1:9/home-state-\($0)") }
        store.newTab()
        panel.contentView = RootHostingView(rootView: RootView(store: store).defaultAppStorage(defaults))
        panel.bindTabFocus(to: store)
        panel.orderFront(nil)
        let fixture = HomePageFixture(store: store, panel: panel)
        let empty = try await fixture.home()
        for theme in ThemeColor.allCases {
            var settings = store.settings
            settings.theme = theme
            try store.saveSettings(settings)
            try await Task.sleep(nanoseconds: 80_000_000)
            let readable = try await empty.callAsyncJavaScript("""
                const ctx=document.createElement('canvas').getContext('2d');
                ctx.canvas.width=ctx.canvas.height=1;
                function rgb(color){
                    ctx.clearRect(0,0,1,1);ctx.fillStyle=color;ctx.fillRect(0,0,1,1);
                    return [...ctx.getImageData(0,0,1,1).data].slice(0,3);
                }
                function luminance(color){
                    return rgb(color).map(v=>{v/=255;return v<=.04045?v/12.92:((v+.055)/1.055)**2.4})
                        .reduce((sum,v,i)=>sum+v*[.2126,.7152,.0722][i],0);
                }
                const input=document.getElementById('search');
                const placeholder=getComputedStyle(input,'::placeholder');
                const surface=getComputedStyle(document.querySelector('.search-box')).backgroundColor;
                const paper=getComputedStyle(document.body).backgroundColor;
                const root=getComputedStyle(document.documentElement);
                const hover=root.getPropertyValue('--perch-hover').trim();
                const a=luminance(placeholder.color),b=luminance(surface);
                return (Math.max(a,b)+.05)/(Math.min(a,b)+.05)>=4.5 && Number(placeholder.opacity)===1 &&
                    JSON.stringify(rgb(surface))!==JSON.stringify(rgb(paper)) &&
                    JSON.stringify(rgb(surface))!==JSON.stringify(rgb(hover)) &&
                    ['.chat','.shortcut'].every(selector=>
                        JSON.stringify(rgb(getComputedStyle(document.querySelector(selector)).backgroundColor))===JSON.stringify(rgb(surface)));
                """, arguments: [:], in: nil, contentWorld: .page) as? Bool
            guard readable == true else { throw PerchError("Homepage placeholder contrast or surface separation failed for \(theme.rawValue)") }
        }
        print("PASS: all eight homepage themes retain readable search placeholders and distinct card surfaces")
        store.newTab()
        let reused = try await fixture.home()
        guard reused === empty else { throw PerchError("Pristine homepage did not reuse its WebView") }
        store.sites.append(Site(title: "Updated fixture", address: "http://127.0.0.1:9/updated"))
        _ = try await fixture.home()
        let owner = store.selected!
        // Synthetic DOM state exercises retention without claiming native keyboard or mouse coverage.
        _ = try await reused.evaluateJavaScript("""
            window.homeStateFixture='retained';
            const input=document.getElementById('search');
            input.value='首页状态 fixture';input.dispatchEvent(new Event('input',{bubbles:true}));
            input.setSelectionRange(2,4);window.scrollTo(0,180);
            """)
        try await AISelfCheck.wait {
            store.homeAddressDrafts[owner]?[false] == "首页状态 fixture" && reused.controller?.pristine == false
        }
        let scroll = try await reused.evaluateJavaScript("scrollY") as? Double ?? 0
        guard scroll > 0 else { throw PerchError("Home state fixture did not scroll") }
        store.newTab()
        let other = try await fixture.home()
        guard other !== reused else { throw PerchError("Stateful homepage was reused by another tab") }
        store.activate(owner)
        let returned = try await fixture.home()
        let retained = try await returned.callAsyncJavaScript("""
            const input=document.getElementById('search');
            return window.homeStateFixture==='retained' && input.value==='首页状态 fixture' &&
                input.selectionStart===2 && input.selectionEnd===4 && Math.abs(scrollY-scroll)<1;
            """, arguments: ["scroll": scroll], in: nil, contentWorld: .page) as? Bool
        guard returned === reused, retained == true else { throw PerchError("Homepage DOM, draft, selection or scroll did not survive switching") }
        let exposed = try await returned.evaluateJavaScript("!!window.webkit?.messageHandlers?.perchInternal") as? Bool
        guard exposed == false else { throw PerchError("Homepage page world exposes the host bridge") }
        print("PASS: pristine home reuse refreshes owner and sites; stateful homes retain DOM, draft, selection and scroll; host bridge stays isolated")
    }
    static func focus(store: Store, panel: Panel, table: NSView) async throws {
        let fixture = HomePageFixture(store: store, panel: panel)
        let selected = store.selected!
        guard let other = store.tabs.first(where: { $0.id != selected })?.id else { throw PerchError("Home focus fixture needs two tabs") }
        for throughTable in [true,false] {
            let web = try await fixture.home()
            try await fixture.type("首页草稿 fixture", web: web)
            if throughTable {
                let image = try await web.takeSnapshot(configuration: nil)
                let preview = FileManager.default.temporaryDirectory.appendingPathComponent("perch-home-focused.png")
                if let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) {
                    try bitmap.representation(using: .png, properties: [:])?.write(to: preview)
                    print("Home focus preview: \(preview.path)")
                }
            }
            _ = try await web.evaluateJavaScript("document.getElementById('search').setSelectionRange(2,3)")
            if throughTable { panel.makeFirstResponder(table) }
            store.activate(other)
            let otherWeb = try await fixture.home()
            let otherText = try await otherWeb.evaluateJavaScript("document.getElementById('search').value") as? String
            guard otherText != "首页草稿 fixture" else { throw PerchError("Home draft leaked across tabs") }
            if throughTable { panel.makeFirstResponder(table) }
            store.activate(selected)
            let returned = try await fixture.home()
            try await Task.sleep(nanoseconds: 200_000_000)
            let retained = try await returned.callAsyncJavaScript("""
                const input=document.getElementById('search');
                return document.activeElement===input && input.value==='首页草稿 fixture' && input.selectionStart===2 && input.selectionEnd===3;
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as? Bool
            guard returned === web, retained == true else {
                let state = try await returned.evaluateJavaScript("""
                    JSON.stringify({active:document.activeElement.id,value:document.getElementById('search').value,
                        start:document.getElementById('search').selectionStart,end:document.getElementById('search').selectionEnd})
                    """)
                throw PerchError("Home DOM, focus or selection did not survive tab switching: table=\(throughTable), same=\(returned === web), key=\(panel.isKeyWindow), responder=\(String(describing: panel.firstResponder)), DOM=\(String(describing: state))")
            }
            let field = fixture.toolbar(); panel.makeFirstResponder(field)
            let editor = field.currentEditor() as! NSTextView
            editor.selectAll(nil); editor.insertText("地址草稿 fixture", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.setSelectedRange(NSRange(location: 2,length: 1))
            if throughTable { panel.makeFirstResponder(table) }
            store.activate(other)
            try await Task.sleep(nanoseconds: 200_000_000)
            if throughTable { panel.makeFirstResponder(table) }
            store.activate(selected)
            _ = try await fixture.home()
            try await Task.sleep(nanoseconds: 200_000_000)
            guard fixture.toolbar().currentEditor() === panel.firstResponder,
                  (panel.firstResponder as? NSTextView)?.selectedRange() == NSRange(location: 2,length: 1),
                  fixture.toolbar().stringValue == "地址草稿 fixture" else {
                throw PerchError("Native toolbar focus or selection did not survive switching: table=\(throughTable), responder=\(String(describing: panel.firstResponder)), editor=\(String(describing: fixture.toolbar().currentEditor())), text=\(fixture.toolbar().stringValue), selection=\(String(describing: (panel.firstResponder as? NSTextView)?.selectedRange()))")
            }
        }
        print("PASS: HTML search/native address drafts, focus and selection survive direct and table tab switches without leaking")
    }
    static func input(store: Store, panel: Panel) async throws {
        let savedSites = store.sites
        defer { store.sites = savedSites }
        store.newTab()
        store.sites = (0..<8).map { Site(title:"Home fixture \($0)",address:"http://127.0.0.1:9/suggestion-\($0)") }
        let fixture = HomePageFixture(store: store,panel: panel), composingWeb = try await fixture.home()
        try await fixture.type("输入法 fixture",web: composingWeb)
        guard let client = panel.firstResponder as? NSTextInputClient else { throw PerchError("Search text input client missing") }
        _ = try await composingWeb.evaluateJavaScript("""
            window.homeInputFixture={composing:false};
            document.getElementById('search').addEventListener('compositionstart',()=>homeInputFixture.composing=true);
            document.getElementById('search').addEventListener('compositionend',()=>homeInputFixture.composing=false);
            """)
        client.setMarkedText("ni", selectedRange: NSRange(location: 2,length: 0), replacementRange: NSRange(location: NSNotFound,length: 0))
        // WKWebView can report hasMarkedText=false while native composition events are active.
        guard try await composingWeb.evaluateJavaScript("homeInputFixture.composing") as? Bool == true else {
            throw PerchError("Native WebKit composition did not start")
        }
        let sites = store.sites; store.sites = sites
        try await Task.sleep(nanoseconds: 100_000_000)
        guard try await composingWeb.evaluateJavaScript("homeInputFixture.composing") as? Bool == true else {
            throw PerchError("Store refresh discarded the native WebKit composition")
        }
        let before = store.homeAddressDrafts[store.selected!]?[false]
        try await fixture.key(36,"\r")
        guard store.browser == nil, store.homeAddressDrafts[store.selected!]?[false] == before else {
            throw PerchError("Composition Return submitted or published uncommitted input")
        }
        if try await composingWeb.evaluateJavaScript("homeInputFixture.composing") as? Bool == true {
            client.insertText("你",replacementRange:NSRange(location:NSNotFound,length:0))
        }
        store.newTab()
        let web = try await fixture.home()
        try await fixture.type("Home fixture",web: web)
        try await AIChatPageSelfCheck.waitFor(web,
            "document.querySelectorAll('#suggestions button').length===8 && !document.getElementById('suggestions').hidden && document.activeElement===document.getElementById('search')")
        let count = try await web.evaluateJavaScript("document.querySelectorAll('#suggestions button').length") as? Int ?? 0
        guard count > 0 else { throw PerchError("HTML search did not receive bookmark suggestions") }
        // Composition and insertion above use the native text client. Test the
        // suggestion handler in the page so synthetic arrow delivery cannot race IME focus.
        let selected = try await web.evaluateJavaScript("""
            (()=>{const search=document.getElementById('search');
              search.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowDown',bubbles:true,cancelable:true}));
              return search.getAttribute('aria-activedescendant');
            })()
            """) as? String
        guard selected == "suggestion-0" else { throw PerchError("HTML suggestion arrow key did not select its first result") }
        _ = try await web.evaluateJavaScript("""
            document.getElementById('search').dispatchEvent(
              new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}))
            """)
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('suggestions').hidden")
        let hidden = try await web.evaluateJavaScript("document.getElementById('suggestions').hidden") as? Bool
        guard hidden == true else { throw PerchError("Escape did not dismiss the HTML suggestions") }
        try await fixture.type("Home fixture",web: web)
        try await AIChatPageSelfCheck.waitFor(web,
            "document.querySelectorAll('#suggestions button').length===8 && !document.getElementById('suggestions').hidden")
        try await fixture.click("#suggestion-3",web:web)
        do {
            try await AISelfCheck.wait {
                store.tabs.first(where: { $0.id == store.selected })?.address.contains("/suggestion-3") == true
            }
        } catch {
            throw PerchError("HTML suggestion click did not navigate: \(store.tabs.first(where: { $0.id == store.selected })?.address ?? "no tab")")
        }
        store.newTab()
        print("PASS: native WebKit composition Return guard, committed drafts, and suggestion click and DOM keyboard handling")
    }
    static func drag(store: Store, panel: Panel) async throws {
        store.newTab()
        store.sites = (0..<6).map { Site(title: "Home fixture \($0)", address: "http://127.0.0.1:9/home-\($0)") }
        let data = try JSONEncoder().encode(store.sites)
        store.defaults.set(data, forKey: "sites")
        let fixture = HomePageFixture(store: store, panel: panel), web = try await fixture.home()
        NSApp.activate(ignoringOtherApps: true)
        panel.focusWindow()
        try await AISelfCheck.wait { NSApp.isActive && panel.isKeyWindow }
        let ids = store.homeShortcuts.map(\.id)
        let start = try await fixture.point(".shortcut", web: web)
        let target = try await fixture.point(".shortcut:nth-child(4)", web: web)
        let expected = [ids[1],ids[2],ids[3],ids[0],ids[4],ids[5]]
        fixture.mouse(.leftMouseDown, at: start)
        try await Task.sleep(nanoseconds: 50_000_000)
        fixture.mouse(.leftMouseDragged, at: target)
        // Sample while the 180ms animations are running, rather than only after they settle.
        for sample in 0..<12 {
            try await Task.sleep(nanoseconds: 12_000_000)
            let liveOrder = try await web.evaluateJavaScript("Array.from(document.querySelectorAll('#shortcuts .shortcut')).map(e=>e.dataset.id)") as? [String]
            guard liveOrder == expected.map(\.uuidString), store.homeShortcutOrder.isEmpty else {
                throw PerchError("Small pointer moves oscillated the homepage order during animation at sample \(sample): \(String(describing: liveOrder))")
            }
            fixture.mouse(.leftMouseDragged, at: NSPoint(x: target.x + CGFloat(sample % 2), y: target.y))
        }
        print("PASS: native continuous one-point pointer moves retain the target slot throughout homepage reorder animations")
        try await Task.sleep(nanoseconds: 250_000_000)
        let preview = try await web.evaluateJavaScript("Array.from(document.querySelectorAll('#shortcuts .shortcut')).map(e=>e.dataset.id)") as? [String]
        guard preview == expected.map(\.uuidString), store.homeShortcutOrder.isEmpty else {
            throw PerchError("HTML drag did not preview across rows without saving: key=\(panel.isKeyWindow), expected=\(expected), actual=\(String(describing: preview))")
        }
        let ghost = try await web.evaluateJavaScript("""
            getComputedStyle(document.querySelector('.drag-ghost')).opacity==='0.88' &&
                getComputedStyle(document.querySelector('.drag-source')).opacity==='0'
            """) as? Bool
        guard ghost == true else { throw PerchError("HTML drag did not leave an empty slot and translucent card") }
        fixture.mouse(.leftMouseUp, at: target)
        try await Task.sleep(nanoseconds: 250_000_000)
        guard store.homeShortcuts.map(\.id) == expected, store.browser == nil,
              store.defaults.data(forKey: "sites") == data else { throw PerchError("HTML drop changed bookmark bytes or opened a tab") }
        let saved = store.defaults.data(forKey: "homeShortcutOrder")
        let moved = try await fixture.point(".shortcut:nth-child(4)", web: web)
        let first = try await fixture.point(".shortcut", web: web)
        fixture.mouse(.leftMouseDown, at: moved)
        try await Task.sleep(nanoseconds: 40_000_000)
        fixture.mouse(.leftMouseDragged, at: first)
        try await Task.sleep(nanoseconds: 80_000_000)
        try await fixture.key(53,"\u{1b}")
        fixture.mouse(.leftMouseUp, at: first)
        try await Task.sleep(nanoseconds: 250_000_000)
        let restored = try await web.evaluateJavaScript("Array.from(document.querySelectorAll('#shortcuts .shortcut')).map(e=>e.dataset.id)") as? [String]
        guard restored == expected.map(\.uuidString), store.defaults.data(forKey: "homeShortcutOrder") == saved,
              store.browser == nil else { throw PerchError("Escape did not restore the HTML drag preview") }
        fixture.mouse(.leftMouseDown, at: moved)
        try await Task.sleep(nanoseconds: 40_000_000)
        fixture.mouse(.leftMouseDragged, at: first)
        try await Task.sleep(nanoseconds: 80_000_000)
        let outside = web.convert(NSPoint(x: 8, y: 8), to: nil)
        fixture.mouse(.leftMouseDragged, at: outside)
        try await Task.sleep(nanoseconds: 80_000_000)
        fixture.mouse(.leftMouseUp, at: outside)
        try await Task.sleep(nanoseconds: 250_000_000)
        guard store.defaults.data(forKey: "homeShortcutOrder") == saved, store.browser == nil else {
            throw PerchError("Outside HTML drop saved an order or opened a page")
        }
        let homeID = store.selected!
        try await fixture.click(".shortcut", web: web)
        do { try await AISelfCheck.wait { store.selected == homeID && store.cachedBrowser(for: homeID) != nil } }
        catch {
            let state = try? await web.evaluateJavaScript("JSON.stringify({owner:document.documentElement.dataset.owner,drag:!!document.querySelector('.drag-source'),focus:document.activeElement?.outerHTML})")
            throw PerchError("Shortcut click did not navigate: selected=\(String(describing: store.selected)), home=\(homeID), tabs=\(store.tabs.map { ($0.id, $0.address) }), state=\(String(describing: state)); \(error)")
        }
        store.newTab()
        print("PASS: actual HTML pointer drag across rows, independent order commit, bookmark preservation, Escape rollback and shortcut click")
    }
    static func navigation(store: Store, panel: Panel, baseURL: String) async throws {
        guard URL(string: baseURL)?.host == "127.0.0.1" else { throw PerchError("Home fixture must use loopback") }
        let fixture = HomePageFixture(store: store, panel: panel), id = store.selected!
        store.settings.searchEngine = "custom"; store.settings.customSearchURL = baseURL + "/nav/a?q={query}"
        let original = try await fixture.home()
        let bridge = try await original.evaluateJavaScript("!!window.webkit?.messageHandlers?.perchInternal") as? Bool
        guard bridge == false else { throw PerchError("Homepage page world exposes the host bridge") }
        for home in [true,false] {
            let draft = home ? "  " + baseURL + "/nav/a  " : "  合成 搜索词  "
            if home { try await fixture.type(draft, web: original) }
            else {
                let field = fixture.toolbar(); panel.makeFirstResponder(field)
                let editor = field.currentEditor() as! NSTextView
                editor.selectAll(nil); editor.insertText(draft, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            try await fixture.key(36,"\r")
            try await AISelfCheck.wait(timeout: 10) { store.browser?.webView.title == "a" && store.browser?.canGoBack == true }
            guard fixture.toolbar().currentEditor() == nil else { throw PerchError("Submitted home address stole focus") }
            store.browser!.goBack()
            try await AISelfCheck.wait(timeout: 10) { store.browser == nil }
            let returned = try await fixture.home()
            let text = home ? try await returned.evaluateJavaScript("document.getElementById('search').value") as? String : fixture.toolbar().stringValue
            guard returned === original, store.selected == id, text == (home ? draft : "") else {
                throw PerchError("Back must retain homepage input and clear the toolbar draft")
            }
            store.cachedBrowser(for: id)!.goForward()
            try await AISelfCheck.wait(timeout: 10) { store.browser?.webView.title == "a" }
            store.browser!.goBack()
            try await AISelfCheck.wait(timeout: 10) { store.browser == nil }
            _ = try await fixture.home()
        }
        store.sites = [Site(title: "首页合成书签", address: baseURL+"/nav/b")]
        _ = try await fixture.home()
        let count = store.tabs.count
        try await fixture.click(".shortcut", web: original)
        try await AISelfCheck.wait(timeout: 10) { store.browser?.webView.title == "b" }
        guard store.tabs.count == count, store.selected == id else { throw PerchError("Home bookmark created another tab") }
        store.browser!.goBack()
        try await AISelfCheck.wait(timeout: 10) { store.browser == nil }
        guard try await fixture.home() === original else { throw PerchError("Bookmark navigation rebuilt the home DOM") }

        store.newTab(address: baseURL + "/nav/a")
        let webTab = store.selected!, browser = store.browser!
        let webTabCount = store.tabs.count
        try await AISelfCheck.wait(timeout: 10) { browser.webView.title == "a" && !browser.loading }
        try await fixture.focus()
        SelfTests.prepareAccessibility()
        func buttonFrame(_ label: String, in window: NSWindow) -> NSRect? {
            var visited = Set<ObjectIdentifier>()
            func find(_ view: NSObject) -> NSRect? {
                guard visited.insert(ObjectIdentifier(view)).inserted else { return nil }
                if view.responds(to: NSSelectorFromString("accessibilityPerformPress")),
                   view.responds(to: NSSelectorFromString("accessibilityLabel")),
                   let value = view.value(forKey: "accessibilityLabel") as? String,
                   value == label || value.hasPrefix(label + ","),
                   let frame = (view.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue { return frame }
                var children: [NSObject] = (view as? NSView)?.subviews ?? []
                if view.responds(to: NSSelectorFromString("accessibilityChildren")),
                   let accessible = view.value(forKey: "accessibilityChildren") as? [NSObject] { children += accessible }
                for child in children { if let frame = find(child) { return frame } }
                return nil
            }
            return window.contentView.flatMap(find)
        }
        func press(_ label: String, in window: NSWindow) throws {
            guard let rect = buttonFrame(label, in: window) else { throw PerchError("Missing More button: \(label)") }
            SelfTests.click(window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY)), in: window)
        }
        func openMore() async throws -> NSWindow {
            try press("更多", in: panel)
            func currentMenu() -> NSWindow? {
                panel.childWindows?.first { $0 is PerchDropdownWindow.Panel && $0.isVisible &&
                    buttonFrame("回到首页", in: $0) != nil }
            }
            try await AISelfCheck.wait { currentMenu() != nil }
            return currentMenu()!
        }
        let more = try await openMore()
        guard ["添加网站", "在新标签页打开", "从浏览器导入…"].allSatisfy({ buttonFrame($0, in: more) == nil }),
              let home = buttonFrame("回到首页", in: more), let passwords = buttonFrame("密码管理", in: more),
              let cookies = buttonFrame("清除当前网站的 Cookie…", in: more),
              home.midY > passwords.midY, passwords.midY > cookies.midY else {
            throw PerchError("More must show Home above Passwords and Clear Cookies")
        }
        try press("回到首页", in: more)
        try await AISelfCheck.wait(timeout: 10) { browser.isHome && browser.canGoBack && store.browser == nil }
        _ = try await fixture.home()
        guard store.selected == webTab, store.tabs.count == webTabCount,
              store.tabs.first(where: { $0.id == webTab })?.displayTitle == "首页",
              fixture.toolbar().stringValue == "perch://home",
              browser.webView.backForwardList.backList.count == 1 else {
            throw PerchError("Return to Home did not create exactly one navigation in the selected tab")
        }
        store.goHome()
        browser.goBack()
        try await AISelfCheck.wait(timeout: 10) { store.browser === browser && browser.webView.title == "a" }
        browser.goForward()
        try await AISelfCheck.wait(timeout: 10) { browser.webView.url == HomeHistoryPage.homeURL && store.browser == nil }
        _ = try await fixture.home()
        let aboutMenu = try await openMore()
        guard let settings = buttonFrame("设置", in: aboutMenu), let about = buttonFrame("关于 Perch", in: aboutMenu),
              settings.midY > about.midY else {
            throw PerchError("More must show Settings above About")
        }
        try press("关于 Perch", in: aboutMenu)
        try await AISelfCheck.wait(timeout: 10) { store.browser?.webView.url == SettingsRoute.about.url }
        print("PASS: HTML/native Return navigation, retained home drafts, actual shortcut click, and Go Home in the same tab with back/forward")
        print("PASS: the More popup puts Settings above About and opens About through a real click")
    }
}
