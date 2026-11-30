import AppKit
import SwiftUI
import WebKit

/// Exercises actual subprocess/JSON-RPC, loopback MCP and isolated WebKit events.
@MainActor
enum ACPIntegrationCheck {
    static func run(python: String, script: String, pageURL: String) async throws {
        setbuf(stdout, nil)
        guard python.hasPrefix("/"), script.hasPrefix("/"), URL(string: pageURL)?.host == "127.0.0.1" else {
            throw PerchError("ACP fixture requires absolute executable paths and a loopback page.")
        }
        let suite = "dev.perch.acp.selftest.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perch-acp-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let ai = AIController(defaults: defaults, conversationDirectory: directory.appendingPathComponent("history"))
        defer { ai.shutdown() }
        func configure(_ controller: AIController, mode: String = "normal") -> AIConfiguration {
            controller.addAgent()
            var value = controller.configuration
            value.agent = ACPConfiguration(executable: python, arguments: [script, "--agent", mode],
                directory: directory.path, enabled: true)
            precondition(controller.saveAgent(value), controller.settingsError ?? "")
            return value
        }
        let config = configure(ai)
        let owner = UUID()
        func send(_ controller: AIController, _ prompt: String, owner: UUID) async throws -> AISession {
            guard controller.send(prompt, tab: owner, browser: nil, usePage: false) else {
                throw PerchError("ACP send rejected: \(controller.settingsError ?? "")")
            }
            try await AISelfCheck.wait(timeout: 12) { controller.sessions[owner]?.requestID == nil }
            return controller.sessions[owner]!
        }
        let first = try await send(ai, "basic fixture", owner: owner)
        precondition(first.error == nil, first.error ?? "")
        precondition(first.messages.last?.text == "Agent turn 1 verified")
        precondition(first.messages.last?.reasoning == "检查合成输入。")
        precondition(first.messages.last?.agentTools?.count == 1 && first.messages.last?.agentTools?.first?.status == "completed")
        precondition(first.messages.last?.agentPlan?.first?.content == "完成验证")
        let second = try await send(ai, "followup", owner: owner)
        precondition(second.messages.last?.text == "Agent turn 2 verified" && second.agentBinding == first.agentBinding)
        ai.shutdown()
        let restored = AIController(defaults: defaults, conversationDirectory: directory.appendingPathComponent("history"))
        defer { restored.shutdown() }
        let continued = try await send(restored, "restored followup", owner: owner)
        precondition(continued.error == nil, continued.error ?? "")
        precondition(continued.messages.count == 6 && continued.messages.last?.text == "Agent turn 3 verified")
        let forkID = restored.forkConversation(continued.id)!
        let forkOwner = restored.resumeConversation(forkID, tab: UUID())
        let fork = try await send(restored, "fork followup", owner: forkOwner)
        precondition(fork.messages.last?.text == "Agent turn 1 verified · copied context")
        precondition(fork.agentBinding != continued.agentBinding)
        let editMessage = fork.messages.first(where: { $0.role == "user" })!
        precondition(restored.editMessage(editMessage.id, tab: forkOwner) != nil)
        let edited = try await send(restored, "edited fixture", owner: forkOwner)
        precondition(edited.messages.count == 2 && edited.messages.last?.text == "Agent turn 1 verified")
        precondition(edited.agentBinding != fork.agentBinding)
        print("PASS: ACP framing, isolated sessions, reasoning/tools/plan, load replay suppression, persistence, fork and edit")

        for prompt in ["EOF fixture", "error fixture", "badframe fixture"] {
            let failed = try await send(restored, prompt, owner: UUID())
            precondition(failed.error != nil)
            precondition(!(failed.error ?? "").contains("synthetic secret"))
            if prompt == "EOF fixture" { precondition(failed.messages.last?.text == "partial") }
        }
        let cancelOwner = UUID()
        precondition(restored.send("cancel fixture", tab: cancelOwner, browser: nil, usePage: false))
        try await AISelfCheck.wait { restored.sessions[cancelOwner]?.phase == .thinking }
        restored.stop(cancelOwner)
        precondition(restored.sessions[cancelOwner]?.requestID == nil && restored.sessions[cancelOwner]?.error == nil)
        try await Task.sleep(nanoseconds: 3_300_000_000)
        let afterCancel = try await send(restored, "after cancellation", owner: cancelOwner)
        precondition(afterCancel.error == nil, afterCancel.error ?? "")
        precondition(afterCancel.messages.last?.text == "Agent turn 2 verified")
        let timeoutConfig = ACPConfiguration(executable: python, arguments: [script, "--agent", "handshake-hang"], directory: directory.path, enabled: true)
        let stalled = try ACPConnection(timeoutConfig)
        do {
            _ = try await stalled.call("initialize", ["protocolVersion": 1, "clientCapabilities": [:]], timeout: 1)
            preconditionFailure("Unresponsive handshake completed")
        } catch { precondition(stalled.closed) }
        let blockedInput = try ACPConnection(ACPConfiguration(executable: python,
            arguments: [script, "--agent", "stdin-hang"], directory: directory.path, enabled: true))
        let blockedStart = Date()
        do {
            _ = try await blockedInput.call("initialize", ["payload": String(repeating: "x", count: 600000)], timeout: 1)
            preconditionFailure("Blocked stdin completed")
        } catch { precondition(blockedInput.closed && Date().timeIntervalSince(blockedStart) < 3) }
        _ = configure(restored, mode: "version")
        let mismatch = try await send(restored, "version fixture", owner: UUID())
        precondition(mismatch.error?.contains("ACP v1") == true)
        let noResumeConfig = configure(restored, mode: "no-resume")
        let noResumeOwner = UUID()
        _ = try await send(restored, "basic fixture", owner: noResumeOwner)
        restored.shutdown()
        let unsupported = AIController(defaults: defaults, conversationDirectory: directory.appendingPathComponent("history"))
        defer { unsupported.shutdown() }
        let noResume = try await send(unsupported, "resume fixture", owner: noResumeOwner)
        precondition(noResume.error?.contains("不支持恢复") == true && noResume.providerID == noResumeConfig.id)
        let noImageConfig = configure(unsupported, mode: "no-image")
        let imageOwner = UUID()
        precondition(unsupported.send("image fixture", tab: imageOwner, browser: nil, usePage: false,
            attachments: [AIAttachment(name: "synthetic.jpg", data: Data([1, 2, 3]), text: nil, mime: "image/jpeg")]))
        try await AISelfCheck.wait { unsupported.sessions[imageOwner]?.requestID == nil }
        precondition(unsupported.sessions[imageOwner]?.error?.contains("图片能力") == true)
        precondition(noImageConfig.agent != nil)
        // Imported executable configurations must never become enabled by decoding.
        let backup = SettingsBackup(settings: BrowserSettings(), launchAtLogin: false, layout: [:],
            providers: [config], selectedProvider: config.id, search: nil, sites: [], folders: [], imported: [:])
        try backup.validate()
        precondition(backup.withFreshCredentialIDs().providers.first?.agent?.enabled == false)
        print("PASS: EOF/error/malformed frames, cancellation grace, timeout, unsupported version/resume/image, disabled backup import")

        _ = configure(unsupported, mode: "resume")
        let resumeOwner = UUID()
        _ = try await send(unsupported, "resume first", owner: resumeOwner)
        unsupported.shutdown()
        let resumable = AIController(defaults: defaults, conversationDirectory: directory.appendingPathComponent("history"))
        defer { resumable.shutdown() }
        let resumed = try await send(resumable, "resume second", owner: resumeOwner)
        precondition(resumed.error == nil, resumed.error ?? "")
        precondition(resumed.messages.count == 4 && resumed.messages.last?.text == "Agent turn 2 verified")
        print("PASS: negotiated session/resume without replay")

        let uiSuite = "dev.perch.acp.ui.\(UUID())", uiDefaults = UserDefaults(suiteName: uiSuite)!
        let store = Store(defaults: uiDefaults)
        _ = configure(store.ai)
        let panel = Panel(contentRect: NSRect(x: 120, y: 100, width: 1000, height: 760),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.level = .floating
        defer { store.ai.shutdown(); panel.orderOut(nil); panel.contentView = nil; uiDefaults.removePersistentDomain(forName: uiSuite) }
        store.newTab()
        panel.contentView = RootHostingView(rootView: RootView(store: store).defaultAppStorage(uiDefaults))
        panel.bindTabFocus(to: store); panel.makeKeyAndOrderFront(nil)
        let fixture = HomePageFixture(store: store, panel: panel)
        let home = try await fixture.home()
        try await fixture.click("[data-action='chat']", web: home)
        let web = try await AIChatPageSelfCheck.ready(panel), uiOwner = store.chatOwner
        try await AIChatPageSelfCheck.type("permission fixture", fixture: fixture, web: web)
        try await fixture.click("#send", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "!!document.querySelector('[data-permission-option=\"allow\"]')")
        let pending = store.ai.permissions[uiOwner]!
        store.ai.answerPermission("allow", permissionID: UUID(), tab: uiOwner)
        precondition(store.ai.permissions[uiOwner]?.id == pending.id)
        try await fixture.click("[data-permission-option='allow']", web: web)
        try await AISelfCheck.wait { store.ai.sessions[uiOwner]?.requestID == nil }
        precondition(store.ai.sessions[uiOwner]?.messages.last?.text == "Permission selected allow")
        try await AIChatPageSelfCheck.check(web, "document.getElementById('search-enabled').hidden", "Agent must own search policy")
        precondition(store.ai.send("permission fixture", tab: uiOwner, browser: nil, usePage: false))
        try await AISelfCheck.wait { store.ai.permissions[uiOwner] != nil }
        store.ai.stop(uiOwner)
        precondition(store.ai.permissions[uiOwner] == nil)
        store.ai.answerPermission("allow", permissionID: pending.id, tab: uiOwner)
        precondition(store.ai.sessions[uiOwner]?.requestID == nil)
        print("PASS: native WebKit permission button, stale permission rejection, stop while authorizing, Agent search UI")

        let browser = Browser(url: URL(string: pageURL)!, dataStore: .nonPersistent(), previewDefaults: uiDefaults)
        try await AISelfCheck.wait { !browser.webView.isLoading && browser.webView.url != nil }
        let browserOwner = UUID()
        precondition(store.ai.send("browser fixture", tab: browserOwner, browser: browser, usePage: true))
        try await AISelfCheck.wait(timeout: 15) { store.ai.sessions[browserOwner]?.requestID == nil }
        let browserSession = store.ai.sessions[browserOwner]!
        precondition(browserSession.error == nil, browserSession.error ?? "")
        precondition(browserSession.messages.last?.text == "Browser verified")
        let access = AIBrowserAccess(references: [(browser, URL(string: pageURL)!)], referenceIDs: [1], available: [])
        browser.webView.load(URLRequest(url: URL(string: pageURL + "/changed")!))
        try await AISelfCheck.wait { !browser.webView.isLoading && browser.webView.url?.path == "/changed" }
        let invalid = try await access.result(AIPageToolCall(id: "1", name: "get_page_html", arguments: "{\"reference_id\":1}"))
        precondition(invalid.contains("已切换"))
        access.invalidate()
        do { _ = try await access.result(AIPageToolCall()); preconditionFailure("Ended capability remained active") }
        catch is CancellationError {}
        print("PASS: MCP initialize/list/call, referenced HTML only, credential/origin rejection, navigation and turn revocation")

        _ = configure(store.ai, mode: "no-http")
        let snapshotOwner = UUID()
        precondition(store.ai.send("snapshot fixture", tab: snapshotOwner, browser: browser, usePage: true))
        try await AISelfCheck.wait { store.ai.sessions[snapshotOwner]?.requestID == nil }
        precondition(store.ai.sessions[snapshotOwner]?.messages.last?.text == "Snapshot verified")
        precondition(store.ai.sessions[snapshotOwner]?.messages.last?.agentNotice?.contains("正文快照") == true)
        print("PASS: no HTTP MCP capability uses explicit page snapshot with notice")

        store.openSettings(.ai)
        // A visible tab strip creates WebKit after its insertion animation.
        try await AISelfCheck.wait { store.browser?.webView.window === panel }
        let settingsWeb = store.browser!.webView
        try await AISelfCheck.wait { settingsWeb.window === panel && !settingsWeb.isLoading }
        try await AIChatPageSelfCheck.waitFor(settingsWeb, "!!document.querySelector('.ai-overview')")
        try await AIChatPageSelfCheck.click("＋ 添加 ACP Agent", within: ".ai-overview", fixture: fixture, web: settingsWeb)
        try await AIChatPageSelfCheck.waitFor(settingsWeb, "document.querySelector('.ai-editor h2')?.textContent==='编辑外部 Agent'")
        _ = try await settingsWeb.callAsyncJavaScript("""
            const values={'显示名称':'UI Agent fixture','程序绝对路径':executable,'参数（JSON 数组）':args,'工作目录':directory};
            for(const label of document.querySelectorAll('.ai-editor label')) {
                const title=label.firstChild.textContent, input=label.querySelector('input');
                if(title in values) input.value=values[title];
                if(title==='启用')input.dataset.testEnabled='true';
            }
            """, arguments: ["executable": python, "args": "[not valid JSON", "directory": directory.path], in: nil, contentWorld: .defaultClient)
        try await fixture.click("[data-test-enabled]", web: settingsWeb)
        try await AIChatPageSelfCheck.click("保存", within: ".ai-editor", fixture: fixture, web: settingsWeb)
        try await AIChatPageSelfCheck.waitFor(settingsWeb, "document.body.textContent.includes('参数需为 JSON 字符串数组')")
        guard store.ai.configuration.agent?.enabled == false else {
            throw PerchError("Invalid Agent form changed enablement: \(store.ai.configuration.name)")
        }
        _ = try await settingsWeb.callAsyncJavaScript("""
            const label=[...document.querySelectorAll('.ai-editor label')].find(x=>x.firstChild.textContent==='参数（JSON 数组）');
            label.querySelector('input').value=JSON.stringify([script,'--agent','normal']);
            """, arguments: ["script": script], in: nil, contentWorld: .defaultClient)
        try await AIChatPageSelfCheck.click("保存", within: ".ai-editor", fixture: fixture, web: settingsWeb)
        try await AISelfCheck.wait { store.ai.configuration.name == "UI Agent fixture" && store.ai.configuration.agent?.enabled == true }
        let loaded = AIController(defaults: uiDefaults)
        guard loaded.configuration.agent == store.ai.configuration.agent else {
            throw PerchError("Agent persistence differs: loaded=\(loaded.configuration.name), selected=\(store.ai.configuration.name), counts=\(loaded.providers.count)/\(store.ai.providers.count)")
        }
        try await AIChatPageSelfCheck.check(settingsWeb,
            "document.querySelectorAll('.ai-editor input[type=password]').length===0", "Agent editor must not expose model keys")
        print("PASS: native Agent editor save, Swift JSON validation, explicit enablement and persistent configuration")
    }
}
