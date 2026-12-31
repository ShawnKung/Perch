import AppKit
import SwiftUI
import WebKit

/// Exercises actual subprocess/JSON-RPC, loopback MCP and isolated WebKit events.
@MainActor
enum ACPIntegrationCheck {
    private static func permissionPreferences(python: String, script: String, directory: URL) async throws {
        let suite = "dev.perch.permission-selftest.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        let ai = AIController(defaults: defaults)
        defer { ai.shutdown(); defaults.removePersistentDomain(forName: suite) }
        ai.addAgent()
        var agent = ai.configuration
        agent.agent = ACPConfiguration(executable: python, arguments: [script, "--agent", "permission-mode"],
                                       directory: directory.path, enabled: true)
        precondition(ai.saveAgent(agent))
        let first = UUID()
        ai.selectModel("", provider: agent.id, tab: first)
        try await AISelfCheck.wait { ai.agentPermission(for: first)?.currentValue == "default" }
        ai.selectAgentPermission("mode", value: "agent", owner: first)
        try await AISelfCheck.wait { !ai.isConfiguringAgent(for: first) && ai.agentPermission(for: first)?.currentValue == "agent" }
        let next = UUID()
        ai.selectModel("", provider: agent.id, tab: next)
        try await AISelfCheck.wait { ai.agentPermission(for: next)?.currentValue == "agent" }
        ai.addAgent()
        var other = ai.configuration
        other.agent = agent.agent
        precondition(other.id != agent.id && ai.saveAgent(other))
        let independent = UUID()
        ai.selectModel("", provider: other.id, tab: independent)
        try await AISelfCheck.wait { ai.agentPermission(for: independent)?.currentValue == "default" }
        let restored = AIController(defaults: defaults)
        defer { restored.shutdown() }
        let restarted = UUID()
        restored.selectModel("", provider: agent.id, tab: restarted)
        try await AISelfCheck.wait { restored.agentPermission(for: restarted)?.currentValue == "agent" }
        print("PASS: Agent permission persists after confirmation, applies to new sessions, survives restart and stays isolated by provider ID")

        var traex = agent.agent!
        traex.preset = .traex
        let runtime = ACPRuntime(traex, initialPermission: { "agent" }) { _, _ in nil }
        defer { runtime.close() }
        let binding = try await runtime.connect(providerID: agent.id, binding: nil)
        precondition(binding.launchPermission == nil)
        precondition(runtime.options.first { $0.id == "mode" }?.currentValue == "agent")
        try await runtime.setOption("mode", value: "plan")
        try await runtime.setOption("mode", value: "bypass_permissions")
        precondition(runtime.options.first { $0.id == "mode" }?.currentValue == "bypass_permissions")
        try await runtime.setOption("mode", value: "plan")
        try await runtime.setOption("mode", value: "default")
        precondition(runtime.options.first { $0.id == "mode" }?.currentValue == "default")
        print("PASS: Traex changes modes after inheriting a preference and confirms Workspace Edit when leaving Plan")

        agent.agent = traex
        precondition(ai.saveAgent(agent))
        let owner = UUID()
        let legacy = ACPSessionBinding(providerID: agent.id, configuration: traex, sessionID: "missing-blank-session",
                                       launchPermission: "auto")
        let blank = AISession(providerID: agent.id, model: "", agentBinding: legacy)
        let archive = AIConversationArchive(conversations: [:], tabs: [owner: blank.id], drafts: [
            owner: AIChatDraft(session: blank, text: "Unsent draft", files: [], references: [], closedReferences: [], quote: nil)
        ])
        try JSONEncoder().encode(archive).write(to: directory.appendingPathComponent("conversations.json"))
        let migrated = AIController(defaults: defaults, conversationDirectory: directory)
        defer { migrated.shutdown() }
        migrated.restoreAgentSession(owner)
        try await AISelfCheck.wait { migrated.agentState(for: owner).status == "failed" && migrated.agentPermission(for: owner) != nil }
        migrated.selectAgentPermission("mode", value: "bypass_permissions", owner: owner)
        try await AISelfCheck.wait { !migrated.isConfiguringAgent(for: owner) &&
            migrated.agentPermission(for: owner)?.currentValue == "bypass_permissions" }
        precondition(migrated.sessions[owner]?.id == blank.id && migrated.drafts[owner] == "Unsent draft")
        precondition(migrated.sessions[owner]?.agentBinding?.sessionID != legacy.sessionID &&
                     migrated.sessions[owner]?.agentBinding?.launchPermission == nil)
        print("PASS: an unavailable legacy Traex session can change permission without losing the local draft")
    }

    private static func migration(_ ai: AIController, sourceOwner: UUID, source: AISession, endpoint: String) async throws {
        let previousProvider = ai.configuration.id
        defer { ai.select(previousProvider) }
        let direct = AIConfiguration(provider: .custom, baseURL: endpoint + "/v1", model: "migration-fixture")
        precondition(ai.save(direct, key: "synthetic-key"))
        let agentID = ai.provider(for: sourceOwner).id
        ai.drafts[sourceOwner] = "Draft to carry"
        ai.draftQuotes[sourceOwner] = AIQuote(messageID: source.messages.last!.id, text: source.messages.last!.text)
        let chatID = ai.migrateConversation(for: sourceOwner, to: direct.id, model: direct.model)!
        let chatOwner = ai.resumeConversation(chatID, tab: UUID())
        let chat = ai.sessions[chatOwner]!
        precondition(chat.migrationSourceID == source.id && chat.title == source.title && chat.agentBinding == nil)
        precondition(chat.messages.map(\.text) == source.messages.map(\.text) &&
                     Set(chat.messages.map(\.id)).isDisjoint(with: source.messages.map(\.id)))
        precondition(ai.drafts[chatOwner] == "Draft to carry" && ai.draftQuotes[chatOwner]?.messageID == chat.messages.last!.id)
        let decoded = try JSONDecoder().decode(AISession.self, from: JSONEncoder().encode(chat))
        precondition(decoded.migrationSourceID == source.id)
        ai.dismissMigrationNotice(for: chatID)
        precondition(ai.sessions[chatOwner]?.migrationNoticeDismissed == true)
        precondition(ai.conversations[chatID]?.migrationNoticeDismissed == true)
        precondition(ai.editMessage(chat.messages.first!.id, tab: chatOwner) != nil)
        precondition(!ai.canMigrateConversation(for: chatOwner))
        ai.cancelEditing(chatOwner)
        ai.setSearchEnabled(false, tab: chatOwner)
        ai.draftQuotes[chatOwner] = nil
        precondition(ai.send("Continue in Chat", tab: chatOwner, browser: nil, usePage: false))
        try await AISelfCheck.wait { ai.sessions[chatOwner]?.requestID == nil }
        precondition(ai.sessions[chatOwner]?.messages.last?.text == "Chat received Agent history",
                     ai.sessions[chatOwner]?.error ?? "Missing Chat response")
        precondition(ai.sessions[sourceOwner]?.agentBinding == source.agentBinding)
        precondition(ai.migrateConversation(for: chatOwner, to: direct.id, model: direct.model) == nil)
        let returnedID = ai.migrateConversation(for: chatOwner, to: agentID, model: "")!
        let returnedOwner = ai.resumeConversation(returnedID, tab: UUID())
        precondition(ai.sessions[returnedOwner]?.migrationSourceID == chatID)
        precondition(ai.sessions[returnedOwner]?.messages.last?.text == "Chat received Agent history")
        ai.draftQuotes[returnedOwner] = nil
        precondition(ai.send("Migration followup", tab: returnedOwner, browser: nil, usePage: false))
        try await AISelfCheck.wait { ai.sessions[returnedOwner]?.requestID == nil }
        let returned = ai.sessions[returnedOwner]!
        precondition(returned.messages.last?.text == "Agent turn 1 verified · copied context")
        precondition(returned.agentBinding?.sessionID != source.agentBinding?.sessionID)
        precondition(ai.send("Migration second turn", tab: returnedOwner, browser: nil, usePage: false))
        try await AISelfCheck.wait { ai.sessions[returnedOwner]?.requestID == nil }
        precondition(ai.sessions[returnedOwner]?.messages.last?.text == "Agent turn 2 verified" &&
                     ai.drafts[sourceOwner] == "Draft to carry")
        ai.drafts[sourceOwner] = nil
        ai.draftQuotes[sourceOwner] = nil
        let file = AIAttachment(name: "fixture.png", data: Data([1]), text: nil, mime: "image/png")
        let bounded = ACPRuntime.copiedHistory([
            AIMessage(role: "user", text: String(repeating: "早", count: 100)),
            AIMessage(role: "user", text: "Recent question", attachments: [file]),
            AIMessage(role: "assistant", text: "Recent answer")
        ], supportsImages: false, textBudget: 180)
        precondition(bounded.text.contains("Recent answer") && bounded.text.contains("fixture.png") &&
                     !bounded.text.contains("早") && bounded.files.isEmpty && bounded.notice?.contains("最近 2 条") == true)
        print("PASS: bidirectional migration preserves source binding and drafts, and sends bounded context once to a fresh Agent session")
    }

    static func errorGuidance() {
        let missing = "Internal error: turn failed: llm-deepseek: no API key for provider route synthetic-secret"
        let variable = "Internal error: turn failed: unknown prompt variable synthetic-secret in section deployment:persona-suffix"
        let key = ACPConnection.errorMessage(code: -32603, raw: missing, preset: .dsh)
        let template = ACPConnection.errorMessage(code: -32603, raw: variable, preset: .dsh)
        let official = ACPConnection.errorMessage(code: -32603,
            raw: "llm-deepseek: no API key for provider route \"deepseek-official\"", preset: .dsh)
        precondition(official == ACPConnection.dshOfficialCredentialMissing && key != official)
        precondition(key.contains("凭据") && template.contains("提示词"))
        precondition(!key.contains("synthetic-secret") && !template.contains("synthetic-secret"))
        precondition(!ACPConnection.errorMessage(code: -32603, raw: missing, preset: .codex).contains("DSH"))
        precondition(ACPConnection.errorMessage(code: -32000, raw: missing, preset: .dsh) == ACPConnectionState.loginRequiredMessage)
        precondition(!ACPConnection.errorMessage(code: -32603, raw: "synthetic-secret", preset: .dsh).contains("synthetic-secret"))
    }
    static func directoryLifecycle(python: String, script: String, base: URL) async throws {
        func check(_ condition: Bool, _ message: String) throws {
            if !condition { throw PerchError("Directory fixture: " + message) }
        }
        let suite = "dev.perch.acp.directory.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = base.appendingPathComponent("directory-fixture")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("Synthetic document".utf8).write(to: root.appendingPathComponent("说明 file.md"))
        let workspace = root.appendingPathComponent("alternate 工作区")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent("directory-history")
        let ai = AIController(defaults: defaults, conversationDirectory: archive)
        defer { ai.shutdown() }
        ai.addAgent()
        var provider = ai.configuration
        provider.agent = ACPConfiguration(executable: python, arguments: [script, "--agent", "normal"],
            directory: root.path, enabled: true)
        try check(ai.saveAgent(provider), "save provider")
        let owner = UUID()
        try await AISelfCheck.wait { ai.agentState(for: owner) == .ready }
        let chosen = try ai.setAgentDirectory(workspace.path, for: owner)
        try check(chosen == owner, "blank owner identity")
        try check(ai.agentState(for: owner) == .idle && ai.agentOptions(for: owner).isEmpty, "exclude default discovery")
        ai.configureAgent(tab: owner)
        try await AISelfCheck.wait { !ai.isConfiguringAgent(for: owner) && ai.agentState(for: owner) == .ready }
        try check(ai.sessions[owner]?.agentBinding?.configuration.directory == workspace.path, "selected cwd binding")
        try check(ai.send("directory fixture", tab: owner, browser: nil, usePage: false), "first send")
        try await AISelfCheck.wait { ai.sessions[owner]?.requestID == nil }
        let firstReply = ai.sessions[owner]!.messages.last!.id
        try check(ai.send("quoted directory fixture", tab: owner, browser: nil, usePage: false,
            quote: AIQuote(messageID: firstReply, text: "Agent turn 1 verified")), "quoted send")
        try await AISelfCheck.wait { ai.sessions[owner]?.requestID == nil }
        let original = ai.sessions[owner]!
        try check(original.error == nil, original.error ?? "original send")
        try check(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("agent-sessions/" + original.agentBinding!.sessionID).path), "process cwd")
        ai.drafts[owner] = "保留目录草稿"
        let attachment = try AIAttachment.read(root.appendingPathComponent("说明 file.md"))
        ai.draftFiles[owner] = [attachment]
        let reference = AIPageReference(title: "Synthetic", url: URL(string: "https://example.com/reference"))
        ai.draftReferences[owner] = [reference.id]; ai.draftClosedReferences[owner] = [reference]
        ai.draftQuotes[owner] = AIQuote(messageID: original.messages.last!.id, text: "Agent turn 1 verified")
        ai[composerSelection: owner] = (2, 4, 7, true)
        let fork = try ai.setAgentDirectory(root.path, for: owner)
        let copy = ai.sessions[fork]!
        try check(fork != owner && copy.id != original.id && copy.agentBinding == nil, "fork identity")
        try check(copy.messages.count == original.messages.count && ai.drafts[fork] == ai.drafts[owner], "fork history/draft")
        try check(copy.messages[2].quote?.messageID == copy.messages[1].id, "historical quote mapping")
        try check(ai.draftFiles[fork]?.first?.id == attachment.id && ai.draftReferences[fork] == [reference.id], "files/references")
        try check(ai.draftClosedReferences[fork] == [reference] &&
            ai.draftQuotes[fork]?.messageID == copy.messages.last!.id && ai[composerSelection: fork]?.end == 4, "quote/selection")
        try check(ai.sessions[owner]?.agentBinding == original.agentBinding && ai.drafts[owner] == "保留目录草稿", "original preservation")
        try check(ai.send("fork directory fixture", tab: fork, browser: nil, usePage: false), "fork send")
        try await AISelfCheck.wait { ai.sessions[fork]?.requestID == nil }
        try check(ai.sessions[fork]?.error == nil && ai.sessions[fork]?.agentBinding?.configuration.directory == root.path, ai.sessions[fork]?.error ?? "fork cwd")
        try check(ai.editMessage(original.messages.first!.id, tab: owner) == nil, "no native edit without a cursor")
        try check(ai.editMessage(original.messages.first!.id, tab: owner, fork: true) != nil, "enter fork edit")
        try check(!ai.canChangeAgentDirectory(for: owner), "edit guard")
        ai.cancelEditing(owner)
        try check(ai.send("permission fixture", tab: owner, browser: nil, usePage: false), "permission send")
        try await AISelfCheck.wait { ai.permissions[owner] != nil }
        try check(!ai.canChangeAgentDirectory(for: owner), "busy guard")
        let rejected = try ai.setAgentDirectory(root.path, for: owner)
        try check(rejected == owner, "busy owner identity")
        try check(ai.sessions[owner]?.agentBinding == original.agentBinding, "busy binding preservation")
        try check(ai.send("queued directory fixture", tab: owner, browser: nil, usePage: false), "enqueue")
        ai.stop(owner)
        try await AISelfCheck.wait { ai.sessions[owner]?.requestID == nil }
        try check(!ai.canChangeAgentDirectory(for: owner) && ai.queuedMessages[owner]?.count == 1, "paused queue guard")
        // The fixture acknowledges cancellation, so its binding remains available for the queue.
        try check(ai.agentState(for: owner) == .ready && ai.sessions[owner]?.agentBinding == original.agentBinding,
                  "acknowledged cancellation keeps the connection")
        provider.agent?.directory = root.path
        // Changing the default must not relocate a bound session.
        let third = root.appendingPathComponent("new-default")
        try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
        provider.agent?.directory = third.path
        try check(ai.saveAgent(provider), "change default")
        try check(ai.provider(for: owner).agent?.directory == workspace.path, "bound cwd after default change")
        ai.resumeQueue(owner)
        try await AISelfCheck.wait { ai.sessions[owner]?.requestID == nil && ai.queuedMessages[owner]?.isEmpty != false }
        try check(ai.sessions[owner]?.error == nil && ai.sessions[owner]?.agentBinding?.configuration.directory == workspace.path, ai.sessions[owner]?.error ?? "queued cwd")
        let copiedID = ai.forkConversation(original.id)!
        let copiedOwner = ai.resumeConversation(copiedID, tab: UUID())
        try check(ai.provider(for: copiedOwner).agent?.directory == workspace.path, "ordinary fork retains bound cwd")
        let fresh = ai.newChatOwner(context: UUID(), previous: owner, group: .agent(provider.id))
        try check(ai.provider(for: fresh).agent?.directory == third.path && ai.sessions[fresh]?.agentDirectory == nil, "fresh default")
        defaults.set(owner.uuidString, forKey: "fullChatOwner")
        ai.shutdown()
        let restored = AIController(defaults: defaults, conversationDirectory: archive)
        defer { restored.shutdown() }
        try await AISelfCheck.wait { !restored.isConfiguringAgent(for: owner) }
        try check(restored.agentState(for: owner) == .ready && restored.provider(for: owner).agent?.directory == workspace.path, restored.sessions[owner]?.error ?? "restart binding")
        try check(restored.sessions[owner]?.agentDirectory == workspace.path, "persisted override")
        try check(restored.send("permission fixture", tab: owner, browser: nil, usePage: false), "start permission request")
        try await AISelfCheck.wait { restored.permissions[owner] != nil }
        try check(restored.send("disabled queue fixture", tab: owner, browser: nil, usePage: false), "enqueue before disabling")
        restored.stop(owner)
        let queuedID = restored.queuedMessages[owner]?.first?.id
        let messageCount = restored.sessions[owner]?.messages.count
        provider.agent?.enabled = false
        try check(restored.saveAgent(provider), "disable provider")
        restored.resumeQueue(owner)
        try check(queuedID != nil && restored.queuedMessages[owner]?.first?.id == queuedID &&
            restored.pausedQueues.contains(owner) && restored.sessions[owner]?.requestID == nil &&
            restored.sessions[owner]?.messages.count == messageCount, "disabled Agent must keep its queue paused")
        provider.agent?.enabled = true
        try check(restored.saveAgent(provider), "re-enable provider")
        restored.resumeQueue(owner)
        try await AISelfCheck.wait { restored.sessions[owner]?.requestID == nil }
        try check(restored.queuedMessages[owner]?.isEmpty != false &&
            restored.sessions[owner]?.messages.last?.text.contains("verified") == true, "re-enabled Agent must deliver queued message")
        let legacyData = try JSONEncoder().encode(AISession())
        let legacy = try JSONDecoder().decode(AISession.self, from: legacyData)
        try check(legacy.agentDirectory == nil, "legacy decode")
        print("PASS: per-conversation process/RPC cwd, config discovery, history fork and composer preservation, busy rejection, default isolation and restart compatibility")
    }
    static func localFileResolution(directory: URL) throws {
        let file = directory.appendingPathComponent("说明 file.md")
        try Data("Synthetic document".utf8).write(to: file)
        let expected = file.resolvingSymlinksInPath()
        for raw in ["说明 file.md", "./说明%20file.md", file.path, file.absoluteString + "#L12"] {
            let resolved = try AILocalFileLink.resolve(raw, directory: directory.path)
            precondition(resolved == expected)
        }
        let location = AIAgentFileLocation(path: expected.path, line: 12)
        let located = try AILocalFileLink.resolve("说明 file.md", directory: nil, locations: [location])
        precondition(located == expected)
        let other = AIAgentFileLocation(path: directory.appendingPathComponent("other/说明 file.md").path)
        for (raw, base, locations) in [
            ("missing.md", directory.path as String?, []),
            ("说明 file.md", nil, []),
            ("说明 file.md", directory.path, [location, other]),
            ("file://remote.invalid/说明.md", directory.path, []),
            ("//remote.invalid/说明.md", directory.path, []),
            ("javascript:alert(1)", directory.path, []),
            ("https://example.com/file.md", directory.path, []),
            ("#heading", directory.path, []),
            ("file:///tmp/%00.md", directory.path, []),
            ("file:///tmp/file.md?open=1", directory.path, [])
        ] as [(String, String?, [AIAgentFileLocation])] {
            var rejected = false
            do { _ = try AILocalFileLink.resolve(raw, directory: base, locations: locations) }
            catch { rejected = true }
            precondition(rejected)
        }
        let oldTool = try JSONDecoder().decode(AIAgentTool.self,
            from: Data(#"{"id":"legacy","title":"Read","status":"completed"}"#.utf8))
        precondition(oldTool.locations == nil)
        print("PASS: local path/URI/Unicode/space/fragment resolution, unique ACP location, ambiguous/missing/remote/scheme rejection and legacy tool decode")
    }
    static func discovery(directory: URL) throws {
        let home = directory.appendingPathComponent("Agent Home")
        let bin = home.appendingPathComponent(".local/bin")
        let extra = home.appendingPathComponent("shell bin")
        let files = FileManager.default
        for path in [bin, extra] { try files.createDirectory(at: path, withIntermediateDirectories: true) }
        try files.createDirectory(at: bin.appendingPathComponent("traex"), withIntermediateDirectories: false)
        func executable(_ name: String, in folder: URL) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        }
        let traex = try executable("traex", in: extra)
        let codex = try executable("codex-acp", in: bin)
        let claude = try executable("claude-agent-acp", in: bin)
        let node = try executable("node", in: bin)
        let dsh = try executable("dsh.mjs", in: bin)
        try files.createSymbolicLink(at: bin.appendingPathComponent("dsh"), withDestinationURL: dsh)
        let environment = ["PATH": "\(bin.path)::relative:\(bin.path)"]
        let paths = ACPDiscovery.searchDirectories(environment: environment, home: home, extra: [extra.path, bin.path])
        precondition(Array(paths.prefix(2)) == [bin.path, extra.path] && Set(paths).count == paths.count)
        precondition(ACPDiscovery.find(["traex"], in: [bin.path]) == nil)
        let workspace = home.appendingPathComponent("Workspace")
        let expected: [ACPDiscovery.Preset: (URL, [String])] = [
            .traex: (traex, ["acp", "serve"]), .codex: (codex, []), .claude: (claude, []),
            .dsh: (node, [dsh.resolvingSymlinksInPath().path, "--profile", "acp"])
        ]
        for preset in ACPDiscovery.Preset.allCases {
            let candidate = ACPDiscovery.scan(preset, environment: environment, home: home, extra: [extra.path])
            let config = try ACPDiscovery.configuration(candidate, adapter: candidate.adapter, workspace: workspace)
            let (program, arguments) = expected[candidate.preset]!
            precondition(config.executable == program.path && config.arguments == arguments &&
                         config.directory == workspace.path && config.enabled && candidate.preset.matches(config) &&
                         config.iconPreset == preset.rawValue)
            let restored = try JSONDecoder().decode(ACPConfiguration.self, from: JSONEncoder().encode(config))
            precondition(restored == config)
        }
        let legacy = try JSONDecoder().decode(ACPConfiguration.self,
            from: Data(#"{"executable":"/some/bin/traex","arguments":["--acp"],"directory":"/tmp","enabled":true}"#.utf8))
        precondition(legacy.preset == nil && ACPDiscovery.Preset.traex.matches(legacy) && legacy.iconPreset == "traex")
        precondition(ACPDiscovery.installInfo(.codex) == ["package": "@agentclientprotocol/codex-acp", "version": "2.16.1"])
        let claudeInfo = ACPDiscovery.installInfo(.claude)
        #if arch(arm64)
        let claudeArch = "arm64"
        #else
        let claudeArch = "x64"
        #endif
        precondition(claudeInfo == ["version": "0.118.1", "asset": "claude-agent-acp-darwin-\(claudeArch).zip"])
        precondition(ACPDiscovery.installInfo(.traex).isEmpty && ACPDiscovery.installInfo(.dsh).isEmpty)
        print("PASS: discovers executable files and symlinks, generates four ACP launches, preserves legacy configurations, exposes adapter install metadata")
    }

    static func run(python: String, script: String, pageURL: String, desktop: Bool) async throws {
        setbuf(stdout, nil)
        errorGuidance()
        guard python.hasPrefix("/"), script.hasPrefix("/"), URL(string: pageURL)?.host == "127.0.0.1" else {
            throw PerchError("ACP fixture requires absolute executable paths and a loopback page.")
        }
        let suite = "dev.perch.acp.selftest.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perch-acp-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        try discovery(directory: directory)
        try await permissionPreferences(python: python, script: script, directory: directory)
        let secret = UUID()
        let environmentProbe = ACPConfiguration(executable: python, arguments: ["-c", """
            import json, os, sys
            req = json.loads(sys.stdin.readline())
            result = {key: os.environ.get(key) for key in ("PERCH_TEST_ENV", "PERCH_TEST_SECRET")}
            print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":result}), flush=True)
            sys.stdin.read()
            """], directory: directory.path, enabled: true, preset: .dsh,
            environment: ["PERCH_TEST_ENV": .init(value: "two words"), "PERCH_TEST_SECRET": .init(secret: secret)])
        let environmentConnection = try ACPConnection(environmentProbe) { $0 == secret ? "fixture-secret" : nil }
        let received = try await environmentConnection.call("probe", [:], timeout: 5)
        environmentConnection.close()
        precondition(received["PERCH_TEST_ENV"] as? String == "two words")
        precondition(received["PERCH_TEST_SECRET"] as? String == "fixture-secret")
        try localFileResolution(directory: directory)
        try await directoryLifecycle(python: python, script: script, base: directory)
        try await standardChildren(python: python, script: script, root: directory)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("alternate 工作区"), withIntermediateDirectories: true)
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
        try await AISelfCheck.wait { ai.agentState(for: owner) == .ready }
        precondition(ai.agentOptions(for: owner).count == 2 && ai.sessions.isEmpty && ai.conversations.isEmpty)
        let preparedIDs = Set(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("agent-sessions").path))
        precondition(preparedIDs.count == 1)
        // Saving a display name cannot relaunch discovery or create UI conversations.
        var renamed = config; renamed.name = "Fixture Agent"
        precondition(ai.saveAgent(renamed))
        precondition(ai.agentState(for: owner) == .ready)
        let renamedIDs = Set(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("agent-sessions").path))
        precondition(renamedIDs == preparedIDs)
        func send(_ controller: AIController, _ prompt: String, owner: UUID) async throws -> AISession {
            try await AISelfCheck.wait { !controller.isConfiguringAgent(for: owner) }
            guard controller.send(prompt, tab: owner, browser: nil, usePage: false) else {
                throw PerchError("ACP send rejected: \(controller.settingsError ?? "")")
            }
            try await AISelfCheck.wait(timeout: 12) { controller.sessions[owner]?.requestID == nil }
            return controller.sessions[owner]!
        }
        let first = try await send(ai, "basic fixture", owner: owner)
        precondition(first.error == nil, first.error ?? "")
        precondition(preparedIDs.contains(first.agentBinding!.sessionID))
        precondition(first.messages.last?.text == "Agent turn 1 verified")
        precondition(first.messages.last?.reasoning == "检查合成输入。")
        precondition(first.messages.last?.agentTools?.count == 1 && first.messages.last?.agentTools?.first?.status == "completed")
        precondition(first.messages.last?.agentPlan?.first?.content == "完成验证")
        precondition(first.messages.last?.agentBlocks?.map(\.kind) == ["thought", "tool", "plan", "text"])
        precondition(first.messages.last?.providerName == "Fixture Agent · Fixture provider · Fast")
        precondition(first.agentOptions.count == 2 && first.agentOptions[1].currentValue == "")
        let second = try await send(ai, "followup", owner: owner)
        precondition(second.messages.last?.text == "Agent turn 2 verified" && second.agentBinding == first.agentBinding)
        ai.configureAgent(tab: owner, option: "model", value: "smart")
        try await AISelfCheck.wait { !ai.isConfiguringAgent(for: owner) }
        precondition(ai.agentOptions(for: owner).first?.currentValue == "smart")
        defaults.set(owner.uuidString, forKey: "fullChatOwner")
        ai.shutdown()
        let restored = AIController(defaults: defaults, conversationDirectory: directory.appendingPathComponent("history"))
        defer { restored.shutdown() }
        let startupOwner = UUID()
        try await AISelfCheck.wait { restored.agentState(for: startupOwner) == .ready }
        precondition(restored.sessions[startupOwner] == nil && restored.agentOptions(for: startupOwner).count == 2)
        try await AISelfCheck.wait { !restored.isConfiguringAgent(for: owner) }
        precondition(restored.agentState(for: owner) == .ready)
        precondition(restored.agentOptions(for: owner).first?.currentValue == "smart")
        precondition(restored.agentOptions(for: startupOwner).first?.currentValue == "fast")
        precondition(restored.sessions[owner]?.agentBinding == second.agentBinding)
        precondition(restored.sessions[owner]?.messages.count == 4)
        print("PASS: restored conversation reads its own configuration without a prompt, distinct from provider discovery")
        let continued = try await send(restored, "restored followup", owner: owner)
        precondition(continued.error == nil, continued.error ?? "")
        precondition(continued.messages.count == 6 && continued.messages.last?.text == "Agent turn 3 verified")
        precondition(continued.messages[1].agentBlocks?.map(\.id) == first.messages[1].agentBlocks?.map(\.id))
        let forkID = restored.forkConversation(continued.id)!
        let forkOwner = restored.resumeConversation(forkID, tab: UUID())
        let fork = try await send(restored, "fork followup", owner: forkOwner)
        precondition(fork.messages.last?.text == "Agent turn 1 verified · copied context")
        precondition(fork.agentBinding != continued.agentBinding)
        precondition(fork.agentOptions.first(where: { $0.id == "model" })?.currentValue == "smart")
        try await migration(restored, sourceOwner: owner, source: continued, endpoint: pageURL)
        let editIDs = Set(restored.conversations.keys)
        let editTitle = fork.title
        precondition(restored.editMessage(fork.messages[2].id, tab: forkOwner) == nil)
        let laterMessage = fork.messages[fork.messages.count - 2]
        let prefix = fork.messages.dropLast(2)
        precondition(laterMessage.acpRewindPoint?.sessionID == fork.agentBinding?.sessionID)
        precondition(restored.editMessage(laterMessage.id, tab: forkOwner) != nil)
        precondition(!restored.send("", tab: forkOwner, browser: nil, usePage: false))
        precondition(restored.sessions[forkOwner]?.agentBinding == fork.agentBinding)
        restored.cancelEditing(forkOwner)
        precondition(restored.editMessage(laterMessage.id, tab: forkOwner) != nil)
        restored.configureAgent(tab: forkOwner, option: "model", value: "smart")
        try await AISelfCheck.wait { !restored.isConfiguringAgent(for: forkOwner) }
        restored.configureAgent(tab: forkOwner, option: "effort", value: "high")
        try await AISelfCheck.wait { !restored.isConfiguringAgent(for: forkOwner) }
        try await restored.rewindAgentForPendingEdit(forkOwner)
        let laterEdit = try await send(restored, "later edited fixture", owner: forkOwner)
        precondition(laterEdit.error == nil, laterEdit.error ?? "")
        precondition(laterEdit.agentOptions.first(where: { $0.id == "model" })?.currentValue == "smart")
        precondition(laterEdit.agentOptions.first(where: { $0.id == "effort" })?.currentValue == "high")
        precondition(laterEdit.messages.last?.providerName == "Fixture Agent · Fixture provider · Smart")
        precondition(laterEdit.id == forkID && laterEdit.title == editTitle)
        precondition(laterEdit.messages.count == fork.messages.count && laterEdit.messages.last?.text == "Agent turn 1 verified")
        precondition(laterEdit.messages.dropLast(2).map(\.id) == prefix.map(\.id))
        precondition(laterEdit.agentBinding == fork.agentBinding && Set(restored.conversations.keys) == editIDs)
        precondition(restored.editMessage(laterEdit.messages[0].id, tab: forkOwner, fork: true) != nil)
        let explicitFork = try await send(restored, "explicit fork options fixture", owner: forkOwner)
        precondition(explicitFork.error == nil && explicitFork.id != forkID)
        precondition(explicitFork.agentOptions.first(where: { $0.id == "model" })?.currentValue == "smart")
        precondition(explicitFork.agentOptions.first(where: { $0.id == "effort" })?.currentValue == "high")
        precondition(restored.conversations[forkID]?.messages.dropLast().last?.text == "later edited fixture")
        precondition(restored.editMessage(explicitFork.messages[0].id, tab: forkOwner, fork: true) != nil)
        let rejectionMarker = directory.appendingPathComponent(".reject-model-restore")
        try Data().write(to: rejectionMarker)
        let rejectedEdit = try await send(restored, "rejected restore fixture", owner: forkOwner)
        precondition(rejectedEdit.error != nil && rejectedEdit.messages.last?.text == "")
        precondition(rejectedEdit.agentOptions.first(where: { $0.id == "model" })?.currentValue == "smart")
        let rejectedSession = rejectedEdit.agentBinding!.sessionID
        let rejectedTurns = try String(contentsOf: directory.appendingPathComponent("agent-sessions/\(rejectedSession)"))
        precondition(rejectedTurns == "0")
        try FileManager.default.removeItem(at: rejectionMarker)
        restored.configureAgent(tab: forkOwner, option: "model", value: "smart")
        try await AISelfCheck.wait { !restored.isConfiguringAgent(for: forkOwner) }
        precondition(restored.sessions[forkOwner]?.error == nil)
        precondition(restored.agentOptions(for: forkOwner).first(where: { $0.id == "model" })?.currentValue == "smart")
        let corrected = try await send(restored, "corrected restore fixture", owner: forkOwner)
        precondition(corrected.error == nil && corrected.messages.last?.providerName == "Fixture Agent · Fixture provider · Smart")
        let savedIDs = Set(restored.conversations.keys)
        let editedReload = AIController(defaults: defaults, conversationDirectory: directory.appendingPathComponent("history"))
        defer { editedReload.shutdown() }
        precondition(Set(editedReload.conversations.keys) == savedIDs)
        precondition(editedReload.conversations[forkID]?.messages.dropLast().last?.text == "later edited fixture")
        precondition(editedReload.conversations[forkID]?.title == editTitle)
        precondition(restored.conversations[continued.id]?.messages.map(\.id) == continued.messages.map(\.id))
        print("PASS: ACP rejects edits without a cursor, rewinds in place with conversation and prefix IDs intact, and keeps explicit forks independent")
        print("PASS: rewind and explicit Fork preserve selected model and reasoning before prompting")
        print("PASS: rejected restoration sends no prompt, retains requested selection and permits explicit correction")
        print("PASS: ACP framing, isolated sessions, reasoning/tools/plan, load replay suppression, persistence, fork and edit")

        let discoverySuite = "dev.perch.acp.discovery.\(UUID())"
        let discoveryDefaults = UserDefaults(suiteName: discoverySuite)!
        let discovery = AIController(defaults: discoveryDefaults)
        defer { discovery.shutdown(); discoveryDefaults.removePersistentDomain(forName: discoverySuite) }
        var background = configure(discovery, mode: "version")
        let discoveryOwner = UUID()
        try await AISelfCheck.wait { discovery.agentState(for: discoveryOwner).status == "failed" }
        precondition(discovery.agentState(for: discoveryOwner).error?.contains("ACP v1") == true)
        discovery.configureAgent(tab: discoveryOwner)
        try await AISelfCheck.wait { discovery.agentState(for: discoveryOwner).status == "connecting" }
        try await AISelfCheck.wait { discovery.agentState(for: discoveryOwner).status == "failed" }
        background.agent?.arguments = [script, "--agent", "slow"]
        precondition(discovery.saveAgent(background))
        try await AISelfCheck.wait { discovery.agentState(for: discoveryOwner) == .connecting }
        precondition(discovery.sessions.isEmpty && discovery.conversations.isEmpty)
        try await AISelfCheck.wait { discovery.agentState(for: discoveryOwner) == .ready }
        let otherOwner = UUID()
        discovery.selectModel("", provider: background.id, tab: discoveryOwner)
        discovery.selectModel("", provider: background.id, tab: otherOwner)
        discovery.configureAgent(tab: discoveryOwner, option: "model", value: "smart")
        discovery.configureAgent(tab: otherOwner, option: "model", value: "fast")
        try await AISelfCheck.wait(timeout: 12) { discovery.configuringAgents.isEmpty }
        precondition(discovery.sessions[discoveryOwner]?.agentBinding != discovery.sessions[otherOwner]?.agentBinding)
        precondition(discovery.sessions[discoveryOwner]?.agentOptions.first?.currentValue == "smart")
        precondition(discovery.sessions[otherOwner]?.agentOptions.first?.currentValue == "fast")
        background.agent?.arguments = [script, "--agent", "disconnect"]
        precondition(discovery.saveAgent(background))
        let idleOwner = UUID()
        try await AISelfCheck.wait { discovery.agentState(for: idleOwner) == .ready }
        try await AISelfCheck.wait { discovery.agentState(for: idleOwner).status == "failed" }
        background.agent?.arguments = [script, "--agent", "handshake-hang"]
        precondition(discovery.saveAgent(background))
        try await AISelfCheck.wait { discovery.agentState(for: idleOwner) == .connecting }
        background.agent?.enabled = false
        precondition(discovery.saveAgent(background))
        precondition(discovery.agentState(for: idleOwner) == .idle && discovery.agentOptions(for: idleOwner).isEmpty)
        discovery.shutdown()
        print("PASS: automatic startup discovery, same-config reuse, failure/retry, distinct claims, EOF and disable cleanup")

        for prompt in ["EOF fixture", "error fixture"] {
            let failed = try await send(restored, prompt, owner: UUID())
            precondition(failed.error != nil)
            precondition(!(failed.error ?? "").contains("synthetic secret"))
            if prompt == "EOF fixture" { precondition(failed.messages.last?.text == "partial") }
        }
        let frameOwner = UUID()
        let recovered = try await send(restored, "badframe fixture", owner: frameOwner)
        precondition(recovered.error == nil && recovered.messages.last?.text == "Recovered after malformed frames")
        _ = try await send(restored, "after malformed frames", owner: frameOwner)
        precondition(restored.sessions[frameOwner]?.agentBinding == recovered.agentBinding)
        let transport = try ACPConnection(ACPConfiguration(executable: python,
            arguments: [script, "--agent", "normal"], directory: directory.path, enabled: true))
        defer { transport.close() }
        do {
            _ = try await transport.call("fixture/delayed", [:], timeout: 1)
            preconditionFailure("Delayed request did not time out")
        } catch { precondition(!transport.closed) }
        let cancelled = Task { try await transport.call("fixture/delayed", [:]) }
        try await Task.sleep(nanoseconds: 100_000_000)
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            preconditionFailure("Cancelled request consumed a late reply")
        } catch is CancellationError {}
        let initialized = try await transport.call("initialize", ["protocolVersion": 1,
            "clientCapabilities": ["subagents": [:], "session": ["cursors": [:], "rewind": [:]] as [String: [String: Any]]]])
        precondition(initialized["protocolVersion"] as? Int == 1)
        let cancelOwner = UUID()
        let limitOwner = UUID()
        let limited = try await send(restored, "limit fixture", owner: limitOwner)
        precondition(limited.error == nil && limited.messages.last?.agentStopReason == "max_tokens")
        precondition(restored.agentState(for: limitOwner) == .ready)
        _ = try await send(restored, "after generation cap", owner: limitOwner)
        precondition(restored.sessions[limitOwner]?.agentBinding == limited.agentBinding)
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
        let closingInput = try ACPConnection(ACPConfiguration(executable: python,
            arguments: [script, "--agent", "stdin-hang"], directory: directory.path, enabled: true))
        closingInput.notify("fixture/large", ["payload": String(repeating: "x", count: 600000)])
        closingInput.notify("fixture/queued", [:])
        closingInput.close()
        precondition(closingInput.closed)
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
        precondition(unsupported.agentState(for: imageOwner) == .ready)
        precondition(noImageConfig.agent != nil)
        // Imported executable configurations must never become enabled by decoding.
        let backup = SettingsBackup(settings: BrowserSettings(), launchAtLogin: false, layout: [:],
            providers: [config], selectedProvider: config.id, sites: [], folders: [], imported: [:])
        try backup.validate()
        precondition(backup.withFreshCredentialIDs().providers.first?.agent?.enabled == false)
        print("PASS: EOF/error/malformed frames, cancellation grace, timeout, close with pending writes, unsupported capabilities, disabled backup import")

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

        _ = configure(resumable, mode: "commands")
        let commandOwner = UUID()
        try await AISelfCheck.wait { resumable.agentState(for: commandOwner) == .ready }
        let commands = resumable.agentCommands(for: commandOwner)
        precondition(commands.map(\.name) == ["probe", "$sample"] && commands.first?.hint == "query")
        precondition(resumable.send("/probe exact argument", tab: commandOwner, browser: nil, usePage: false,
            attachments: [AIAttachment(name: "fixture.txt", data: Data(), text: "Command attachment", mime: nil)],
            quote: AIQuote(messageID: UUID(), text: "Fixture quote")))
        try await AISelfCheck.wait { resumable.sessions[commandOwner]?.requestID == nil }
        precondition(resumable.sessions[commandOwner]?.messages.last?.text == "Command received")
        let earlyChildren = resumable.sessions[commandOwner]?.acpChildren ?? []
        precondition(earlyChildren.map(\.remoteID) == ["early-worker"])
        precondition(earlyChildren.first?.messages.last?.text == "Early child answer")
        precondition(resumable.agentCommands(for: commandOwner).map(\.name) == ["replacement"])
        let manual = try await send(resumable, "/not-listed argument", owner: commandOwner)
        precondition(manual.messages.last?.text == "Command received" && resumable.agentCommands(for: commandOwner).isEmpty)
        print("PASS: session-scoped ACP command push, replacement and removal; raw command first with separate context")

        let refreshed = AIController(defaults: defaults, conversationDirectory: directory.appendingPathComponent("history"))
        defer { refreshed.shutdown() }
        _ = configure(refreshed, mode: "refresh")
        let refreshOwner = UUID()
        try await AISelfCheck.wait { refreshed.agentState(for: refreshOwner) == .ready }
        precondition(refreshed.agentOptions(for: refreshOwner).first?.options.contains { $0.name == "Later model" } == false)
        let catalog = directory.appendingPathComponent("agent-models")
        try Data("Later model\n".utf8).write(to: catalog)
        refreshed.refreshAgent(tab: refreshOwner)
        try await AISelfCheck.wait {
            refreshed.agentState(for: refreshOwner) == .ready &&
                refreshed.agentOptions(for: refreshOwner).first?.options.contains { $0.name == "Later model" } == true
        }
        let refreshedChat = try await send(refreshed, "refresh first", owner: refreshOwner)
        precondition(refreshedChat.error == nil, refreshedChat.error ?? "")
        precondition(refreshedChat.agentOptions.first?.options.contains { $0.name == "Later model" } == true)
        try Data("Another model\n".utf8).write(to: catalog)
        let bindingBeforeRefresh = refreshedChat.agentBinding
        refreshed.refreshAgent(tab: refreshOwner)
        try await AISelfCheck.wait {
            !refreshed.isConfiguringAgent(for: refreshOwner) && refreshed.agentState(for: refreshOwner) == .ready &&
                refreshed.agentOptions(for: refreshOwner).first?.options.contains { $0.name == "Another model" } == true
        }
        precondition(refreshed.sessions[refreshOwner]?.agentBinding?.sessionID == bindingBeforeRefresh?.sessionID)
        precondition(refreshed.sessions[refreshOwner]?.messages.count == refreshedChat.messages.count)
        print("PASS: refreshing an Agent re-reads remote models for new chats and resumes bound chats with a fresh process")

        let rebindDirectory = directory.appendingPathComponent("rebind")
        try FileManager.default.createDirectory(at: rebindDirectory, withIntermediateDirectories: true)
        let legacyCatalog = rebindDirectory.appendingPathComponent("agent-legacy")
        try Data().write(to: legacyCatalog)
        let rebindSuite = "dev.perch.acp.rebind.\(UUID())"
        let rebindDefaults = UserDefaults(suiteName: rebindSuite)!
        defer { rebindDefaults.removePersistentDomain(forName: rebindSuite) }
        let rebind = AIController(defaults: rebindDefaults,
            conversationDirectory: rebindDirectory.appendingPathComponent("history"))
        rebind.addAgent()
        var rebindConfig = rebind.configuration
        rebindConfig.agent = ACPConfiguration(executable: python, arguments: [script, "--agent", "rebind"],
            directory: rebindDirectory.path, enabled: true)
        precondition(rebind.saveAgent(rebindConfig))
        let rebindOwner = UUID()
        try await AISelfCheck.wait { rebind.agentState(for: rebindOwner) == .ready }
        rebind.configureAgent(tab: rebindOwner, option: "model", value: "legacy")
        try await AISelfCheck.wait {
            !rebind.isConfiguringAgent(for: rebindOwner) &&
                rebind.agentOptions(for: rebindOwner).first?.currentValue == "legacy"
        }
        let legacyChat = try await send(rebind, "legacy chat", owner: rebindOwner)
        precondition(legacyChat.error == nil, legacyChat.error ?? "")
        let legacySession = legacyChat.agentBinding!.sessionID
        try FileManager.default.removeItem(at: legacyCatalog)
        rebind.shutdown()
        let rebound = AIController(defaults: rebindDefaults,
            conversationDirectory: rebindDirectory.appendingPathComponent("history"))
        defer { rebound.shutdown() }
        try await AISelfCheck.wait { rebound.agentState(for: UUID()) == .ready }
        rebound.restoreAgentSession(rebindOwner)
        try await AISelfCheck.wait(timeout: 12) {
            !rebound.isConfiguringAgent(for: rebindOwner) && rebound.agentState(for: rebindOwner).status == "failed"
        }
        precondition(rebound.sessions[rebindOwner]?.agentBinding?.sessionID == legacySession)
        precondition(rebound.agentNeedsRebind(rebindOwner))
        precondition(rebound.agentOptions(for: rebindOwner).first?.options.contains { $0.value == "smart" } == true)
        let messagesBeforeRebind = rebound.sessions[rebindOwner]?.messages.count ?? 0
        rebound.configureAgent(tab: rebindOwner, option: "model", value: "smart")
        try await AISelfCheck.wait(timeout: 12) {
            !rebound.isConfiguringAgent(for: rebindOwner) && rebound.agentState(for: rebindOwner) == .ready
        }
        precondition(rebound.sessions[rebindOwner]?.agentBinding?.sessionID != legacySession)
        precondition(rebound.agentOptions(for: rebindOwner).first?.currentValue == "smart")
        precondition(rebound.sessions[rebindOwner]?.messages.count == messagesBeforeRebind)
        let reboundFollowup = try await send(rebound, "rebind followup", owner: rebindOwner)
        precondition(reboundFollowup.error == nil, reboundFollowup.error ?? "")
        precondition(reboundFollowup.messages.count == messagesBeforeRebind + 2)
        print("PASS: a session whose model was removed exposes current models and rebuilds the Agent session with local history")
        guard desktop else { return }

        let uiSuite = "dev.perch.acp.ui.\(UUID())", uiDefaults = UserDefaults(suiteName: uiSuite)!
        let store = Store(defaults: uiDefaults)
        let uiAgent = configure(store.ai)
        var otherAgent = configure(store.ai)
        otherAgent.name = "Second fixture Agent"; precondition(store.ai.saveAgent(otherAgent))
        var direct = AIConfiguration(provider: .custom, baseURL: pageURL + "/v1", model: "fixture")
        direct.name = "Fixture direct"; direct.reasoningOptions = ["fixture": AIReasoningOptions(levels: ["low", "high"], defaultLevel: "high")]
        direct.models = ["fixture", "alternate", "gateway/moonshotai/kimi-fixture"]
        precondition(store.ai.save(direct, key: "synthetic-key"))
        store.ai.select(uiAgent.id)
        let panel = Panel(contentRect: NSRect(x: 120, y: 100, width: 1000, height: 760),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.level = .floating
        defer { store.ai.shutdown(); panel.orderOut(nil); panel.contentView = nil; uiDefaults.removePersistentDomain(forName: uiSuite) }
        store.newTab()
        panel.contentView = RootHostingView(rootView: RootView(store: store).defaultAppStorage(uiDefaults))
        panel.bindTabFocus(to: store); panel.makeKeyAndOrderFront(nil)
        let fixture = HomePageFixture(store: store, panel: panel)
        func openDirectoryPicker(_ web: WKWebView) async throws {
            try await fixture.click("#agent-directory", web: web)
            try await AIChatPageSelfCheck.check(web, """
                (()=>{const button=document.getElementById('agent-directory').getBoundingClientRect(),
                  menu=document.getElementById('agent-directories').getBoundingClientRect();
                  return Math.min(Math.abs(button.top-menu.bottom-6),Math.abs(menu.top-button.bottom-6))<1;})()
                """, "目录菜单未贴着按钮")
            try await fixture.click("[data-choose-directory]", web: web)
        }
        let home = try await fixture.home()
        try await fixture.click("[data-action='chat']", web: home)
        let web = try await AIChatPageSelfCheck.ready(panel), uiOwner = store.chatOwner
        try await AIChatPageSelfCheck.reduceMotion(web)
        try await AIChatPageSelfCheck.waitFor(web, """
            document.querySelector('#chat-executor:not([hidden]) .truncate')?.textContent === 'Chat'
            """)
        try await AIChatPageSelfCheck.check(web, """
            (() => {
                const picker=document.querySelector('#chat-executor'), status=document.querySelector('#chat-status');
                const rect=picker.getBoundingClientRect(), container=status.getBoundingClientRect(), style=getComputedStyle(picker);
                return Math.abs(rect.left+rect.width/2-container.left-container.width/2)<1 &&
                    rect.width>=108 && rect.height===34 && style.borderTopLeftRadius==='9px' &&
                    picker.querySelector('[data-brand=chat]') && document.querySelector('#chat-status-detail').hidden;
            })()
            """, "New Chat must show the centered, compact picker with a Chat icon")
        try await fixture.click("#chat-executor", web: web)
        try await AIChatPageSelfCheck.waitFor(web, """
            document.activeElement?.id==='executor-search' &&
            document.querySelector('#executor-menu').getBoundingClientRect().top >
                document.querySelector('#chat-executor').getBoundingClientRect().bottom &&
            getComputedStyle(document.activeElement).outlineStyle==='none' &&
            document.querySelector('#executor-option-chat[aria-selected=true] > svg') &&
            document.querySelectorAll('#executor-list [role=group]').length===2
            """)
        try await fixture.key(6, "z")
        try await AIChatPageSelfCheck.waitFor(web, "!document.querySelector('.executor-empty').hidden && !document.querySelector('.executor-option')")
        try await fixture.key(53, "\u{1b}")
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('#executor-menu').inert && document.activeElement?.id==='chat-executor'")
        try await fixture.click("#chat-executor", web: web)
        try await fixture.key(1, "s")
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('#executor-search').value==='s' && !document.querySelector('#executor-option-chat')")
        try await fixture.key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
        try await AIChatPageSelfCheck.waitFor(web, "!!document.querySelector('.executor-option.active')")
        try await fixture.key(53, "\u{1b}")
        try await fixture.click("#chat-executor", web: web)
        try await fixture.click("#executor-option-\(uiAgent.id.uuidString)", web: web)
        try await AISelfCheck.wait { store.ai.provider(for: uiOwner).id == uiAgent.id }
        try await fixture.click("#composer", web: web)
        try await fixture.key(44, "/")
        try await AIChatPageSelfCheck.waitFor(web, """
            [...document.querySelectorAll('#mention-list .row-title')].some(e=>e.textContent==='/probe') &&
            [...document.querySelectorAll('#mention-list .row-title')].some(e=>e.textContent==='$sample') &&
            ![...document.querySelectorAll('#mention-list .row-alias')].some(e=>e.textContent==='/goal')
            """)
        _ = try await web.evaluateJavaScript("""
            [...document.querySelectorAll('#mention-list .menu-row')]
                .find(row=>row.querySelector('.row-title')?.textContent==='/probe').click();
            """)
        try await AISelfCheck.wait { store.ai.drafts[uiOwner]?.trimmingCharacters(in: .whitespaces) == "/probe" }
        precondition(store.ai.sessions[uiOwner]?.hasContent != true)
        store.ai.updateUserDraft("", owner: uiOwner, origin: .chat)
        try await AIChatPageSelfCheck.waitFor(web, "!document.querySelector('#composer').textContent.trim()")
        print("PASS: WebKit command menu completes an ACP command without sending")
        let chatBridge = web.controller!
        let nativeDirectoryPanel = chatBridge.presentDirectoryPanel
        var presentedDirectory = false
        chatBridge.presentDirectoryPanel = { picker, window, done in
            precondition(picker.canChooseDirectories && !picker.canChooseFiles && !picker.allowsMultipleSelection && window === panel)
            presentedDirectory = true; done(nil)
        }
        try await AIChatPageSelfCheck.waitFor(web, "!document.getElementById('agent-directory').hidden")
        try await openDirectoryPicker(web)
        try await AISelfCheck.wait { presentedDirectory }
        precondition(store.ai.sessions[uiOwner]?.agentDirectory == nil)
        chatBridge.presentDirectoryPanel = { _, _, done in done(directory.appendingPathComponent("alternate 工作区")) }
        try await openDirectoryPicker(web)
        try await AISelfCheck.wait { store.ai.sessions[uiOwner]?.agentDirectory == directory.appendingPathComponent("alternate 工作区").path }
        try await AISelfCheck.wait { !store.ai.isConfiguringAgent(for: uiOwner) }
        try await AIChatPageSelfCheck.check(web, """
            document.getElementById('agent-directory-name').textContent==='alternate 工作区' &&
                document.getElementById('agent-directory').title.startsWith('当前对话工作目录')
            """, "工作目录按钮未显示会话覆盖目录")
        chatBridge.presentDirectoryPanel = { _, _, done in done(directory) }
        try await openDirectoryPicker(web)
        try await AISelfCheck.wait { store.ai.sessions[uiOwner]?.agentDirectory == directory.path }
        try await AISelfCheck.wait { !store.ai.isConfiguringAgent(for: uiOwner) }
        print("PASS: real native WebKit directory-button click, directory-only panel contract, cancellation and selected path projection")
        otherAgent.agent?.arguments = [script, "--agent", "handshake-hang"]
        precondition(store.ai.saveAgent(otherAgent))
        store.ai.selectModel("", provider: otherAgent.id, tab: uiOwner)
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: web)
        try await AIChatPageSelfCheck.waitFor(web,
            "!!document.querySelector('[data-agent-connection=\"connecting\"] .spinner')")
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='model']", web: web)
        try await AIChatPageSelfCheck.check(web,
            "document.getElementById('models').dataset.pane==='model' && !!document.querySelector('[data-agent-connection=\"connecting\"] .spinner') && !document.querySelector('[data-agent-connect]')",
            "模型子菜单未投影后台连接状态")
        otherAgent.agent?.arguments = [script, "--agent", "version"]
        precondition(store.ai.saveAgent(otherAgent))
        try await AIChatPageSelfCheck.waitFor(web,
            "!!document.querySelector('[data-agent-connection=\"failed\"]')")
        try await AIChatPageSelfCheck.check(web, """
            (()=>{const row=document.querySelector('[data-agent-connection="failed"]');
              const swatch=document.createElement('span');
              swatch.style.color='var(--perch-danger)'; row.after(swatch);
              const danger=getComputedStyle(swatch).color; swatch.remove();
              return row.classList.contains('error') && getComputedStyle(row).color===danger &&
                row.textContent.includes('重试') && !document.getElementById('models').hidden;})()
            """, "后台连接失败未在菜单原位标红")
        let retry = AIChatPageSelfCheck.BridgeRecorder(web)
        try await AIChatPageSelfCheck.clickDOM("[data-agent-connect]", web: web)
        try await AISelfCheck.wait {
            retry.actions.contains { $0["action"] as? String == "agentConfig" } &&
                store.ai.agentState(for: uiOwner).status == "failed"
        }
        precondition(store.ai.sessions[uiOwner]?.agentBinding == nil && store.ai.sessions[uiOwner]?.messages.isEmpty == true)
        otherAgent.agent?.arguments = [script, "--agent", "no-options"]
        precondition(store.ai.saveAgent(otherAgent))
        try await AIChatPageSelfCheck.waitFor(web,
            "document.getElementById('model-list').textContent.includes('此 Agent 未提供可切换的模型')")
        otherAgent.agent?.arguments = [script, "--agent", "normal"]
        precondition(store.ai.saveAgent(otherAgent))
        try await AIChatPageSelfCheck.waitFor(web,
            "document.querySelector('[data-agent-connection=\"ready\"]') && document.getElementById('model-button').textContent.includes('Fast')")
        try await fixture.click("#model-button", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('models').hidden")
        print("PASS: native menu projects background connecting spinner, red failure and retry without creating a chat")
        store.ai.selectModel("", provider: uiAgent.id, tab: uiOwner)
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: web)
        try await AIChatPageSelfCheck.check(web, """
            (()=>{const button=document.getElementById('model-button').getBoundingClientRect();
              const popup=document.getElementById('models').getBoundingClientRect();
              return popup.width>0 && Math.abs(button.top-popup.bottom-6)<1 &&
                Math.abs(popup.right-Math.min(innerWidth-12,Math.max(button.right,popup.width+12)))<1;})()
            """, "模型菜单没有贴住输入栏的模型按钮")
        try await AIChatPageSelfCheck.check(web, """
            (()=>{const toggle=document.getElementById('model-agent-switch'), header=document.getElementById('model-header');
              const t=toggle.getBoundingClientRect(), h=header.getBoundingClientRect();
              return !toggle.hidden && toggle.querySelectorAll('button').length===2 && Math.abs(t.right-h.right)<1 &&
                document.getElementById('model-use-agent').getAttribute('aria-pressed')==='true' &&
                !document.querySelector('[data-agent-provider]') &&
                document.getElementById('model-title').textContent==='\(uiAgent.name)';})()
            """, "执行器切换未收敛到弹窗右上角小开关")
        let emptyID = store.ai.sessions[uiOwner]?.id
        try await AIChatPageSelfCheck.clickDOM("#model-use-chat", web: web)
        try await AISelfCheck.wait { store.ai.provider(for: uiOwner).id == direct.id }
        try await AIChatPageSelfCheck.waitFor(web,
            "document.getElementById('model-use-chat').getAttribute('aria-pressed')==='true' && !document.getElementById('models').hidden")
        precondition(store.ai.sessions[uiOwner]?.id == emptyID)
        try await AIChatPageSelfCheck.clickDOM("#model-use-agent", web: web)
        try await AISelfCheck.wait { store.ai.provider(for: uiOwner).id == uiAgent.id }
        try await AIChatPageSelfCheck.waitFor(web,
            "document.getElementById('model-use-agent').getAttribute('aria-pressed')==='true' && !document.getElementById('models').hidden")
        precondition(store.ai.sessions[uiOwner]?.id == emptyID)
        try await AIChatPageSelfCheck.check(web,
            "document.getElementById('models').dataset.pane==='root' && document.activeElement.dataset.modelPane==='model'",
            "左右二选开关未保留模型设置一级菜单")
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='model']", web: web)
        try await AIChatPageSelfCheck.check(web, """
            !!document.querySelector('[data-agent-provider]') &&
                !document.getElementById('model-list').textContent.includes('Fixture direct')
            """, "Agent 的模型子菜单混入了其他执行器")
        try await AIChatPageSelfCheck.waitFor(web, "!!document.querySelector('[data-config-value=\"smart\"]')")
        try await AIChatPageSelfCheck.check(web,
            "document.querySelector('[data-agent-connection=\"ready\"]')?.textContent.includes('已连接') && !!document.querySelector('[data-agent-refresh]') && !document.querySelector('[data-agent-connect]')",
            "后台配置未自动显示或仍需手动连接")
        precondition(store.ai.sessions[uiOwner]?.messages.isEmpty == true)
        try await AIChatPageSelfCheck.check(web, """
            ![document.getElementById('model-button'),document.getElementById('model-list')]
                .some(element=>element.textContent.includes('Agent 默认'))
            """, "虚假的 Agent 默认模型仍在显示")
        try await AIChatPageSelfCheck.clickDOM("[data-config-value='smart']", web: web)
        try await AISelfCheck.wait { !store.ai.configuringAgents.contains(uiOwner) }
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('model-button').textContent.includes('Smart')")
        precondition(store.ai.sessions[uiOwner]?.agentOptions.first?.currentValue == "smart")
        let bindingBeforeChoice = store.ai.sessions[uiOwner]?.agentBinding
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('models').dataset.pane==='root' && !document.getElementById('models').hidden")
        try await AIChatPageSelfCheck.check(web, "document.activeElement.dataset.modelPane==='model'", "Agent 选模型后未返回一级菜单对应行")
        try await AIChatPageSelfCheck.check(web, """
            document.querySelector('[data-model-pane="option:effort"]')?.textContent.includes('Default') &&
                document.getElementById('model-search').hidden
            """, "一级菜单没有显示 Agent 的推理等级")
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='model']", web: web)
        try await AIChatPageSelfCheck.clickDOM("[data-config-value='rejected']", web: web)
        try await AISelfCheck.wait {
            !store.ai.configuringAgents.contains(uiOwner) && store.ai.sessions[uiOwner]?.error != nil
        }
        precondition(store.ai.sessions[uiOwner]?.agentOptions.first?.currentValue == "smart")
        precondition(store.ai.sessions[uiOwner]?.agentBinding == bindingBeforeChoice)
        precondition(store.ai.sessions[uiOwner]?.error?.contains("synthetic secret") != true)
        try await AIChatPageSelfCheck.check(web, """
            (()=>{const heading=document.querySelector('.model-group'), choice=document.querySelector('[data-config-value="smart"]');
              const h=heading.getBoundingClientRect(), c=choice.getBoundingClientRect();
              const left=e=>e.getBoundingClientRect().left+parseFloat(getComputedStyle(e).paddingLeft);
              const label=document.getElementById('model-button').firstChild, button=document.getElementById('model-button');
              const l=label.getBoundingClientRect(), b=button.getBoundingClientRect();
              return left(choice)-left(heading)>=14 && Math.abs((l.top+l.bottom-b.top-b.bottom)/2)<1 && c.height>=38 &&
                !document.getElementById('model-list').textContent.includes('会话配置') &&
                ![...document.querySelectorAll('.model-group')].some(e=>e.textContent==='外部 Agent');})()
            """, "模型分组层级、选项缩进或文字居中不符合要求")
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('models').hidden")
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: web)
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='option:effort']", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "!!document.querySelector('#model-list [data-config-value=\"high\"]')")
        try await fixture.key(53, "\u{1b}")
        try await AIChatPageSelfCheck.check(web, "document.getElementById('models').dataset.pane==='root' && !document.getElementById('models').hidden", "Escape 未从二级菜单返回")
        try await fixture.key(53, "\u{1b}")
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('models').hidden")
        try await AIChatPageSelfCheck.check(web, "document.getElementById('models').hidden && document.activeElement.id==='model-button'", "Escape 未关闭菜单并恢复焦点")
        try await AIChatPageSelfCheck.check(web, """
            (()=>{const button=document.activeElement,style=getComputedStyle(button);
              return button.matches(':focus-visible') && style.outlineStyle==='none' && style.boxShadow==='none' &&
                ['Top','Right','Bottom','Left'].every(side=>style['border'+side+'Width']==='0px') &&
                style.backgroundColor!=='rgba(0, 0, 0, 0)';})()
            """, "模型按钮键盘聚焦仍有边框或丢失轻量焦点提示")
        print("PASS: native two-level model/reasoning menus, real capability choices, same-session changes, rejection, keyboard return, indentation and centered picker")
        try await AIChatPageSelfCheck.type("permission fixture", fixture: fixture, web: web)
        try await fixture.click("#send", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "!!document.querySelector('[data-permission-option=\"allow\"]')")
        try await AIChatPageSelfCheck.check(web, "document.getElementById('agent-directory').disabled", "请求期间仍可切换工作目录")
        let pending = store.ai.permissions[uiOwner]!
        store.ai.answerPermission("allow", permissionID: UUID(), tab: uiOwner)
        precondition(store.ai.permissions[uiOwner]?.id == pending.id)
        try await fixture.click("[data-permission-option='allow']", web: web)
        try await AISelfCheck.wait { store.ai.sessions[uiOwner]?.requestID == nil }
        precondition(store.ai.sessions[uiOwner]?.messages.last?.text == "Permission selected allow")
        let establishedID = store.ai.sessions[uiOwner]!.id
        store.ai.selectModel("", provider: otherAgent.id, tab: uiOwner)
        store.ai.selectModel("fixture", provider: direct.id, tab: uiOwner)
        precondition(store.ai.sessions[uiOwner]?.id == establishedID && store.ai.provider(for: uiOwner).id == uiAgent.id)
        try await fixture.click("#model-button", web: web)
        try await AIChatPageSelfCheck.check(web, """
            !document.getElementById('model-agent-switch').hidden && !document.querySelector('[data-agent-provider]') &&
                ![...document.querySelectorAll('#model-list .model-group')].some(e=>e.textContent==='Chat'||e.textContent==='Second fixture Agent')
            """, "已有会话应通过分段菜单进入迁移")
        try await AIChatPageSelfCheck.clickDOM("#model-use-chat", web: web)
        try await AIChatPageSelfCheck.check(web,
            "document.querySelector('#model-list').firstElementChild.textContent.startsWith('一次性迁移')",
            "迁移提示未置于列表顶部")
        try await AIChatPageSelfCheck.clickDOM(".migration-choice", label: "fixture", web: web)
        try await AIChatPageSelfCheck.check(web,
            "getComputedStyle(document.querySelector('.migration-accept')).justifyContent==='center'",
            "迁移确认按钮文案未居中")
        try await AIChatPageSelfCheck.clickDOM(".migration-actions button", label: "取消", web: web)
        precondition(store.ai.sessions[uiOwner]?.id == establishedID && store.ai.provider(for: uiOwner).id == uiAgent.id)
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('models').hidden")
        try await AIChatPageSelfCheck.type("Keep this draft", fixture: fixture, web: web)
        try await AISelfCheck.wait { store.ai.drafts[uiOwner] == "Keep this draft" }
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: web)
        try await AIChatPageSelfCheck.clickDOM("#model-use-chat", web: web)
        try await AIChatPageSelfCheck.clickDOM(".migration-choice", label: "fixture", web: web)
        try await AIChatPageSelfCheck.clickDOM(".migration-accept", web: web)
        try await AISelfCheck.wait { store.chatOwner != uiOwner }
        try await AIChatPageSelfCheck.waitFor(web, """
            !document.getElementById('migration-notice').inert &&
                document.getElementById('composer').textContent==='Keep this draft' &&
                !document.getElementById('search-enabled').hidden
            """)
        try await AIChatPageSelfCheck.clickDOM("#migration-source", web: web)
        try await AISelfCheck.wait { store.chatOwner == uiOwner }
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('migration-notice').inert")
        store.ai.updateUserDraft("", owner: uiOwner)
        try await AIChatPageSelfCheck.check(web, "document.getElementById('search-enabled').hidden", "Agent must own search policy")
        print("PASS: native WebKit permission button, stale permission rejection, Agent search UI")

        let disconnected = try await send(store.ai, "EOF fixture", owner: uiOwner)
        precondition(disconnected.error != nil)
        let processLog = directory.appendingPathComponent("agent-processes")
        let retrySession = disconnected.agentBinding!.sessionID
        func retryProcesses() throws -> [String] {
            try String(contentsOf: processLog, encoding: .utf8).components(separatedBy: "\n")
                .filter { $0.hasPrefix(retrySession + " ") }
        }
        let processesBeforeRetry = try retryProcesses()
        precondition(!processesBeforeRetry.isEmpty)
        store.ai.drafts[uiOwner] = "Unsent retry draft"
        store.ai.archiveConversations([disconnected.id])
        let retryIDs = Set(store.ai.conversations.keys)
        try await AIChatPageSelfCheck.waitFor(web,
            "document.getElementById('retry-connection')?.textContent==='恢复并重试连接'")
        try await AIChatPageSelfCheck.check(web, "!!document.getElementById('agent-error-settings')", "Agent 错误缺少 AI 设置入口")
        try await AIChatPageSelfCheck.check(web, """
            (()=>{const message=document.querySelector('.assistant:last-of-type header>span').getBoundingClientRect();
              const error=document.querySelector('#chat-status-detail').getBoundingClientRect();
              return Math.abs(error.left-message.left)<1;})()
            """, "错误提示未与助手正文左侧对齐")
        let transientFailure = directory.appendingPathComponent(".fail-session-load")
        try Data().write(to: transientFailure)
        try await fixture.click("#retry-connection", web: web)
        try await AISelfCheck.wait {
            !store.ai.isConfiguringAgent(for: uiOwner) && store.ai.agentState(for: uiOwner).status == "failed" &&
                store.ai.sessions[uiOwner]?.error != nil
        }
        precondition(store.ai.sessions[uiOwner]?.agentBinding == disconnected.agentBinding &&
                     store.ai.sessions[uiOwner]?.agentOptions == disconnected.agentOptions &&
                     store.ai.drafts[uiOwner] == "Unsent retry draft")
        try FileManager.default.removeItem(at: transientFailure)
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('retry-connection')?.textContent==='重试连接'")
        try await fixture.click("#retry-connection", web: web)
        try await AISelfCheck.wait { store.ai.agentState(for: uiOwner) == .ready && !store.ai.isConfiguringAgent(for: uiOwner) }
        precondition(store.ai.sessions[uiOwner]?.isArchived == false && store.ai.sessions[uiOwner]?.error == nil)
        precondition(store.ai.sessions[uiOwner]?.id == disconnected.id &&
                     store.ai.sessions[uiOwner]?.agentBinding == disconnected.agentBinding)
        let processesAfterRetry = try retryProcesses()
        precondition(processesAfterRetry.count == processesBeforeRetry.count + 1 &&
                     processesAfterRetry.last != processesBeforeRetry.last, "Retry must resume in a fresh Agent process")
        precondition(Set(store.ai.conversations.keys) == retryIDs && store.ai.drafts[uiOwner] == "Unsent retry draft")
        try await AIChatPageSelfCheck.waitFor(web, "!document.getElementById('retry-connection') && document.getElementById('composer').isContentEditable")
        print("PASS: native retry starts a fresh Agent process, restores the archived session and preserves history, binding and draft")

        let timeline = try await send(store.ai, "timeline fixture", owner: uiOwner)
        if let error = timeline.error { throw PerchError("Timeline fixture: \(error)") }
        let ordered = timeline.messages.last!
        precondition(ordered.agentBlocks?.map(\.kind) == ["thought", "text", "tool", "text", "thought", "tool", "text"])
        precondition(ordered.agentTools?.map(\.status) == ["completed", "completed"])
        precondition(ordered.agentTools?.first?.input?.contains("fixture.txt") == true)
        precondition(ordered.agentBlocks?[1].end == "我先检查 👩🏽‍💻。\n\n".utf16.count)
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.assistant:last-of-type .task-answer')?.textContent.includes('最终回答。')")
        try await AIChatPageSelfCheck.check(web, """
            [...document.querySelector('.assistant:last-of-type .message-timeline').children].map(e=>e.dataset.block).join(',')==='thought,text,tool,text,thought,tool'
            """, "工具调用顺序未保留")
        try await AIChatPageSelfCheck.check(web, """
            document.querySelector('.assistant:last-of-type .task-process-header').getAttribute('aria-expanded')==='false'
            """, "执行结束后未自动收起过程")
        _ = try await web.evaluateJavaScript("document.querySelector('.assistant:last-of-type .task-process-header').click()")
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.assistant:last-of-type .task-process-header').getAttribute('aria-expanded')==='true'")
        _ = try await web.evaluateJavaScript("document.querySelector('.assistant:last-of-type [data-tool=\"read\"] summary').click()")
        _ = try await web.callAsyncJavaScript(
            "window.keptTool=document.querySelector('.assistant:last-of-type [data-tool=\"read\"]');return true",
            arguments: [:], in: nil, contentWorld: .defaultClient)
        store.ai.drafts[uiOwner] = "保留草稿"
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('composer').textContent==='保留草稿'")
        try await AIChatPageSelfCheck.check(web, "keptTool===document.querySelector('.assistant:last-of-type [data-tool=\"read\"]') && keptTool.open", "工具展开节点在重绘时丢失")
        _ = try await web.callAsyncJavaScript("""
            const answer=document.querySelector('.assistant:last-of-type .task-answer .markdown');
            answer.scrollIntoView({block:'center'});
            const range=document.createRange();range.selectNodeContents(answer);getSelection().removeAllRanges();getSelection().addRange(range);
            window.quoteTimeline=window.answerRootForSelection(getSelection());
            return true;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AIChatPageSelfCheck.check(web, "quoteTimeline.matches('.message.assistant') && !!document.getElementById('quote-selection')", "时间线回答引用未使用完整回答范围")
        try await AIChatPageSelfCheck.waitFor(web, "!document.getElementById('quote-selection').hidden")
        _ = try await web.evaluateJavaScript("document.getElementById('quote-selection').click()")
        try await AISelfCheck.wait { store.ai.draftQuotes[uiOwner]?.text == "最终回答。" }
        try await AIChatPageSelfCheck.waitFor(web,
            "[...document.querySelectorAll('.assistant:last-of-type .quoted-text')].map(e=>e.textContent).join('')==='最终回答。'")
        try await AIChatPageSelfCheck.check(web, "[...document.querySelectorAll('.assistant:last-of-type .quoted-text')].map(e=>e.textContent).join('')==='最终回答。'", "工具与思考干扰了回答引用偏移")
        print("PASS: interleaved thought/text/tool order, UTF-16 boundaries, late tool updates, native disclosure identity and quoted answer offsets")

        let local = try await send(store.ai, "local files fixture", owner: uiOwner)
        guard local.error == nil, let localMessage = local.messages.last,
              let locations = localMessage.agentTools?.first?.locations,
              locations.count == 1, locations[0].line == 1 else {
            throw PerchError("Local fixture failed: error=\(local.error ?? "none"), tools=\(local.messages.last?.agentTools?.count ?? -1), locations=\(local.messages.last?.agentTools?.first?.locations?.count ?? -1)")
        }
        let restoredLocal = try JSONDecoder().decode(AISession.self, from: JSONEncoder().encode(local))
        precondition(restoredLocal.agentBinding == local.agentBinding &&
                     restoredLocal.messages.last?.agentTools?.first?.locations == locations)
        let controller = web.controller!
        let defaultOpen = controller.openLocalFile
        let defaultReveal = controller.revealLocalFile, defaultMenu = controller.presentLocalFileMenu
        var opened: [URL] = []
        var revealed: [URL] = [], fileMenu: NSMenu?
        controller.openLocalFile = { opened.append($0); return true }
        controller.revealLocalFile = { revealed.append($0) }
        controller.presentLocalFileMenu = { menu, _, _ in fileMenu = menu }
        defer {
            controller.openLocalFile = defaultOpen; controller.revealLocalFile = defaultReveal
            controller.presentLocalFileMenu = defaultMenu
        }
        let localSelector = ".assistant:last-of-type"
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('.assistant:last-of-type .markdown')?.textContent.includes('文件 URI')")
        func prepareFile(_ label: String) async throws {
            _ = try await web.callAsyncJavaScript("""
                document.querySelectorAll('[data-test-file]').forEach(a=>a.removeAttribute('data-test-file'));
                const a=[...document.querySelectorAll(selector+' a')].find(a=>a.textContent===label);
                if(!a)throw new Error('Missing file link: '+label);
                a.dataset.testFile='true';
                """, arguments: ["selector": localSelector, "label": label], in: nil, contentWorld: .defaultClient)
        }
        func clickFile(_ label: String) async throws {
            try await prepareFile(label)
            _ = try await web.evaluateJavaScript("document.querySelector('[data-test-file]').click()")
        }
        precondition(opened.isEmpty)
        for label in ["相对文件", "绝对文件", "文件 URI"] {
            let count = opened.count
            try await clickFile(label)
            try await AISelfCheck.wait { opened.count == count + 1 }
            guard opened.last?.path == directory.appendingPathComponent("reports/说明 file.md").resolvingSymlinksInPath().path else {
                throw PerchError("\(label) opened unexpected path: \(opened.last?.path ?? "none")")
            }
            print("PASS: local \(label) click through the WebKit bridge")
        }
        let locatedURL = URL(fileURLWithPath: locations[0].path).resolvingSymlinksInPath()
        try await clickFile("定位文件")
        try await AISelfCheck.wait { opened.count == 4 }
        guard opened.last == locatedURL else {
            throw PerchError("ACP location mismatch: actual=\(opened.last?.path ?? "none"), expected=\(locatedURL.path)")
        }
        _ = try await web.evaluateJavaScript("""
            const message=document.querySelector('.assistant:last-of-type');
            message.querySelector('.task-process-header[aria-expanded=false]')?.click();
            message.querySelector('[data-tool="files"] summary').click();
            message.querySelector('.tool-files a').click();
            """)
        try await AISelfCheck.wait { opened.count == 5 }
        guard opened.count == 5 && opened.last == locatedURL else {
            throw PerchError("Native tool file click failed: count=\(opened.count), path=\(opened.last?.path ?? "none")")
        }
        print("PASS: local filename and tool location clicks")
        try await prepareFile("相对文件")
        _ = try await web.evaluateJavaScript("""
            const a=document.querySelector('[data-test-file]');
            a.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,button:2,
                clientX:innerWidth/2,clientY:innerHeight/2}));
            """)
        try await AISelfCheck.wait { fileMenu != nil }
        guard fileMenu!.items.map(\.title) == ["打开", "在 Finder 中显示"] && opened.count == 5 else {
            throw PerchError("File context menu changed open count or titles: count=\(opened.count), titles=\(fileMenu!.items.map(\.title))")
        }
        let openItem = fileMenu!.items[0], revealItem = fileMenu!.items[1]
        print("PASS: file context menu reaches the two-item native menu")
        guard let revealAction = revealItem.action,
              NSApp.sendAction(revealAction, to: revealItem.target, from: revealItem) else {
            throw PerchError("Finder menu action could not be dispatched")
        }
        guard revealed.count == 1 && revealed[0] == opened[0] && opened.count == 5 else {
            throw PerchError("Finder action failed: revealed=\(revealed.count), opened=\(opened.count)")
        }
        guard let openAction = openItem.action,
              NSApp.sendAction(openAction, to: openItem.target, from: openItem) else {
            throw PerchError("Open file menu action could not be dispatched")
        }
        guard opened.count == 6 && opened.last == opened[0] else { throw PerchError("Native file menu open action failed") }
        let openedCount = opened.count
        let protectedDraft = store.ai.drafts[uiOwner], protectedOwner = store.chatOwner, selected = store.selected
        try await clickFile("丢失文件")
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('file-error').textContent.includes('不存在')")
        try await clickFile("远程文件")
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('file-error').textContent.includes('本机')")
        precondition(opened.count == openedCount && store.ai.drafts[uiOwner] == protectedDraft &&
                     store.chatOwner == protectedOwner && store.selected == selected)
        try await AIChatPageSelfCheck.check(web,
            "![...document.querySelectorAll('.assistant:last-of-type a')].find(a=>a.textContent==='不支持')?.hasAttribute('href')",
            "Unsupported file link protocol remained clickable")
        let neverOpen = directory.appendingPathComponent("not-in-message.md")
        try Data("Fixture".utf8).write(to: neverOpen)
        _ = try await web.callAsyncJavaScript("""
            window.webkit.messageHandlers.perchInternal.postMessage({action:'openFile',owner,conversation,
                id,path});return true;
            """, arguments: ["owner": uiOwner.uuidString, "conversation": local.id.uuidString,
                "id": localMessage.id.uuidString, "path": neverOpen.path], in: nil, contentWorld: .defaultClient)
        try await Task.sleep(nanoseconds: 120_000_000)
        precondition(opened.count == openedCount)
        controller.openLocalFile = { _ in false }
        try await clickFile("相对文件")
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('file-error').textContent.includes('无法打开')")
        try FileManager.default.removeItem(at: opened[0])
        _ = revealItem.target?.perform(revealItem.action!, with: revealItem)
        try await AIChatPageSelfCheck.waitFor(web, "document.getElementById('file-error').textContent.includes('不存在')")
        precondition(revealed.count == 1)
        controller.openLocalFile = defaultOpen
        print("PASS: file link and Finder bridge actions, local Markdown/absolute/file URI and ACP locations, metadata round trip, missing/remote/forged rejection and unchanged conversation/draft")

        precondition(store.ai.send("permission fixture", tab: uiOwner, browser: nil, usePage: false))
        try await AISelfCheck.wait { store.ai.permissions[uiOwner] != nil }
        store.ai.stop(uiOwner)
        precondition(store.ai.permissions[uiOwner] == nil)
        store.ai.answerPermission("allow", permissionID: pending.id, tab: uiOwner)
        precondition(store.ai.sessions[uiOwner]?.requestID == nil)
        print("PASS: stop while authorizing")

        store.newTab(address: pageURL)
        let browser = store.browser!
        try await AISelfCheck.wait { !browser.webView.isLoading && browser.webView.url != nil && browser.pageFrames.mainToken != nil }
        let browserOwner = UUID()
        store.ai.selectNewChatExecutor(uiAgent.id, tab: browserOwner)
        precondition(store.ai.send("browser fixture", tab: browserOwner, browser: browser, usePage: true))
        try await AISelfCheck.wait(timeout: 15) { store.ai.sessions[browserOwner]?.requestID == nil }
        let browserSession = store.ai.sessions[browserOwner]!
        precondition(browserSession.error == nil, browserSession.error ?? "")
        precondition(browserSession.messages.last?.text == "Browser verified")
        precondition(store.ai.send("retained-reference fixture", tab: browserOwner, browser: nil, usePage: false))
        try await AISelfCheck.wait(timeout: 15) { store.ai.sessions[browserOwner]?.requestID == nil }
        precondition(store.ai.sessions[browserOwner]?.messages.last?.text == "Retained reference verified")
        let token = browser.pageFrames.mainToken!
        let page = browser.webView.url!
        let access = AIBrowserAccess(references: [(browser, page)], referenceIDs: [1], available: [], documentTokens: [1: token])
        browser.webView.reload()
        try await AISelfCheck.wait {
            !browser.webView.isLoading && browser.webView.url == page &&
                browser.pageFrames.mainToken.map { $0 != token } == true
        }
        precondition(store.ai.send("empty-reference fixture", tab: browserOwner, browser: nil, usePage: false))
        try await AISelfCheck.wait(timeout: 15) { store.ai.sessions[browserOwner]?.requestID == nil }
        precondition(store.ai.sessions[browserOwner]?.messages.last?.text == "Unavailable reference verified")
        let invalid = try await access.result(AIPageToolCall(id: "1", name: "get_page_html", arguments: "{\"reference_id\":1}"))
        precondition(invalid.contains("已切换"))
        access.invalidate()
        do { _ = try await access.result(AIPageToolCall()); preconditionFailure("Ended capability remained active") }
        catch is CancellationError {}
        print("PASS: ACP reference survives follow-up; same-URL reload revokes live access but preserves saved text; MCP status, navigation and turn revocation")

        let snapshotConfig = configure(store.ai, mode: "no-http")
        let snapshotOwner = UUID()
        store.ai.selectModel("", provider: snapshotConfig.id, tab: snapshotOwner)
        precondition(store.ai.send("snapshot fixture", tab: snapshotOwner, browser: browser, usePage: true))
        try await AISelfCheck.wait { store.ai.sessions[snapshotOwner]?.requestID == nil }
        precondition(store.ai.sessions[snapshotOwner]?.messages.last?.text == "Snapshot verified")
        precondition(store.ai.sessions[snapshotOwner]?.messages.last?.agentNotice?.contains("正文快照") == true)
        print("PASS: no HTTP MCP capability uses explicit page snapshot with notice")

        var branded = store.ai.newAgentConfiguration()
        branded.name = "Branded fixture"
        branded.agent = ACPConfiguration(executable: python, directory: directory.path, preset: .codex)
        precondition(store.ai.saveAgent(branded))
        var credentialAgent = store.ai.newAgentConfiguration()
        credentialAgent.name = "DSH credential fixture"
        credentialAgent.agent = ACPConfiguration(executable: python, arguments: [script, "--agent", "normal"],
            directory: directory.path, enabled: true, preset: .dsh)
        precondition(store.ai.saveAgent(credentialAgent))
        store.openAgentSettings(credentialAgent.id, suggestDeepSeekKey: true)
        try await AISelfCheck.wait { store.browser?.webView.window === panel }
        let deepLinkWeb = store.browser!.webView
        try await AIChatPageSelfCheck.waitFor(deepLinkWeb, "document.querySelector('.ai-editor h2')?.textContent==='编辑外部 Agent' && !!document.querySelector('.agent-env-example:not([hidden])')")
        try await AIChatPageSelfCheck.check(deepLinkWeb, "document.querySelector('.ai-editor input').value==='DSH credential fixture' && document.querySelectorAll('.agent-env-row').length===0", "错误入口没有打开对应 Agent")
        try await fixture.click(".agent-env-example", web: deepLinkWeb)
        try await AIChatPageSelfCheck.check(deepLinkWeb, "document.querySelector('.agent-env-row input[aria-label=环境变量名]').value==='DEEPSEEK_API_KEY' && document.querySelector('.agent-env-row input[aria-label=环境变量值]').type==='password' && !document.querySelector('.agent-env-row input[type=checkbox]') && document.querySelector('.agent-env-example').hidden", "快捷添加必须使用普通变量行并隐藏重复操作")
        try await fixture.click(".agent-env-row button", web: deepLinkWeb)
        try await AIChatPageSelfCheck.check(deepLinkWeb, "!document.querySelector('.agent-env-example').hidden", "移除变量后应恢复快捷添加")
        try await fixture.click(".ai-editor .settings-back", web: deepLinkWeb)
        store.openSettings(.ai)
        // A visible tab strip creates WebKit after its insertion animation.
        try await AISelfCheck.wait { store.browser?.webView.window === panel }
        let settingsWeb = store.browser!.webView
        try await AISelfCheck.wait { settingsWeb.window === panel && !settingsWeb.isLoading }
        try await AIChatPageSelfCheck.waitFor(settingsWeb, "!!document.querySelector('.ai-overview')")
        try await AIChatPageSelfCheck.check(settingsWeb, """
            (()=>{const section=document.querySelector('[data-section=agents]'),
              add=section.querySelector('.ai-add'), cards=section.querySelector('.ai-providers');
              return cards.children.length>0 && add.getBoundingClientRect().top-cards.getBoundingClientRect().bottom>=12;})()
            """, "ACP 添加按钮与卡片的间距不足")
        try await AIChatPageSelfCheck.clickDOM("[data-provider='\(direct.id.uuidString)'] button", label: "编辑", web: settingsWeb)
        try await AIChatPageSelfCheck.waitFor(settingsWeb, "!!document.querySelector('.model-choice [data-brand=model-kimi]')")
        let settingsMark = try await settingsWeb.evaluateJavaScript("""
            getComputedStyle(document.querySelector(".model-choice [data-brand=model-kimi]"),'::before').backgroundImage
            """) as? String ?? ""
        precondition(settingsMark.hasPrefix("url(\"data:image/png;base64,"))
        try await AIChatPageSelfCheck.clickDOM(".ai-editor .settings-back", web: settingsWeb)
        let providerCount = store.ai.providers.count, selectedProvider = store.ai.configuration
        try await AIChatPageSelfCheck.clickDOM("[data-section=agents] .ai-add-trigger", web: settingsWeb)
        try await AIChatPageSelfCheck.check(settingsWeb, """
            (()=>{const section=document.querySelector('[data-section=agents]');
              const card=section.querySelector('.ai-agent-meta [data-brand=codex]');
              const items=[...section.querySelectorAll('.agent-template .perch-agent-icon')];
              const codex=items.find(icon=>icon.dataset.brand==='codex');
              const image=icon=>getComputedStyle(icon,'::before').backgroundImage;
              return !!card && items.length===5 && !codex.parentElement.disabled &&
                codex.parentElement.textContent==='Codex' && image(card).startsWith('url(') && image(card)===image(codex);
            })()
            """, "The Agent card and added template must share the branded SVG")
        _ = try await settingsWeb.callAsyncJavaScript("""
            const menu=document.querySelector('[data-section=agents] .ai-add');
            [...menu.querySelectorAll('.controls button')].find(b=>b.textContent==='自定义').click();
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await AIChatPageSelfCheck.waitFor(settingsWeb, "document.querySelector('.ai-editor h2')?.textContent==='添加外部 Agent'")
        precondition(store.ai.providers.count == providerCount && store.ai.configuration == selectedProvider)
        _ = try await settingsWeb.evaluateJavaScript("""
            (()=>{const select=document.querySelector('.agent-type-picker');select.value='dsh';
                select.dispatchEvent(new Event('change',{bubbles:true}));})()
            """)
        try await AIChatPageSelfCheck.check(settingsWeb, "document.querySelectorAll('.agent-env-row').length===0 && document.querySelector('.agent-env-example').hidden", "普通设置不应显示凭据快捷添加")
        try await fixture.click(".agent-env-title .hint-trigger", web: settingsWeb)
        try await AIChatPageSelfCheck.waitFor(settingsWeb, "!document.querySelector('.agent-env-title .hint-popup').hidden")
        _ = try await settingsWeb.evaluateJavaScript("""
            (()=>{const select=document.querySelector('.agent-type-picker');select.value='custom';
                select.dispatchEvent(new Event('change',{bubbles:true}));})()
            """)
        _ = try await settingsWeb.callAsyncJavaScript("""
            const values={'显示名称':'UI Agent fixture','程序绝对路径':executable,'默认工作目录':directory};
            for(const label of document.querySelectorAll('.ai-editor label')) {
                const title=label.firstChild.textContent, input=label.querySelector('input');
                if(title in values) input.value=values[title];
                if(title==='启用')input.dataset.testEnabled='true';
            }
            document.getElementById('agent-args').value=args;
            """, arguments: ["executable": python, "args": "[not valid JSON", "directory": directory.path], in: nil, contentWorld: .defaultClient)
        try await fixture.click("[data-test-enabled]", web: settingsWeb)
        try await AIChatPageSelfCheck.check(settingsWeb,
            "document.querySelector('[data-test-enabled]').checked", "Agent fixture enablement click did not toggle its checkbox")
        try await AIChatPageSelfCheck.clickDOM(".ai-editor button", label: "确定", web: settingsWeb)
        try await AIChatPageSelfCheck.waitFor(settingsWeb, "document.body.textContent.includes('参数需为 JSON 字符串数组')")
        precondition(store.ai.providers.count == providerCount && store.ai.configuration == selectedProvider)
        _ = try await settingsWeb.callAsyncJavaScript("""
            document.getElementById('agent-args').value=JSON.stringify([script,'--agent','normal']);
            """, arguments: ["script": script], in: nil, contentWorld: .defaultClient)
        try await AIChatPageSelfCheck.clickDOM(".ai-editor button", label: "确定", web: settingsWeb)
        do {
            try await AISelfCheck.wait { store.ai.providers.contains { $0.name == "UI Agent fixture" && $0.agent?.enabled == true } }
        } catch {
            let form = try? await settingsWeb.evaluateJavaScript("""
                JSON.stringify({fields:[...document.querySelectorAll('.ai-editor label')].map(label=>{
                    const input=label.querySelector('input');return {label:label.firstChild.textContent,
                        value:input.type==='checkbox'?input.checked:input.value};}),
                    error:document.querySelector('#error')?.textContent})
                """)
            throw PerchError("Agent editor save failed: form=\(form ?? "nil"), storageError=\(store.ai.settingsError ?? "nil")")
        }
        let savedAgent = store.ai.providers.first { $0.name == "UI Agent fixture" }!
        let loaded = AIController(defaults: uiDefaults)
        precondition(loaded.providers.first { $0.id == savedAgent.id }?.agent == savedAgent.agent)
        precondition(store.ai.configuration == selectedProvider)
        try await AIChatPageSelfCheck.check(settingsWeb,
            "document.querySelectorAll('.ai-editor input[type=password]').length===0", "Agent editor must not expose model keys")
        print("PASS: native Agent editor save, Swift JSON validation, explicit enablement and persistent configuration")
        loaded.shutdown()
        let directOwner = UUID()
        store.ai.selectModel("fixture", provider: direct.id, tab: directOwner)
        store.openChat(owner: directOwner)
        let directWeb = try await AIChatPageSelfCheck.ready(panel)
        try await AIChatPageSelfCheck.reduceMotion(directWeb)
        try await AIChatPageSelfCheck.type("保留直接草稿", fixture: fixture, web: directWeb)
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: directWeb)
        func compactRoot(_ reasoning: Bool) async throws {
            try await AIChatPageSelfCheck.waitFor(directWeb, """
                (()=>{const menu=document.getElementById('models'),list=document.getElementById('model-list');
                    return !menu.hidden && menu.dataset.pane==='root' &&
                        Boolean(document.querySelector('[data-model-pane="reasoning"]'))===reasoning &&
                        Math.abs(list.getBoundingClientRect().bottom-
                        list.lastElementChild.getBoundingClientRect().bottom)<.5 &&
                        !menu.style.height;})()
                """, arguments: ["reasoning": reasoning])
        }
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='model']", web: directWeb)
        try await AIChatPageSelfCheck.clickDOM("#model-list button", label: "alternate", web: directWeb)
        try await AISelfCheck.wait { store.ai.model(for: directOwner) == "alternate" }
        try await compactRoot(false)
        try await AIChatPageSelfCheck.check(directWeb, """
            !document.getElementById('models').hidden && document.getElementById('models').dataset.pane==='root' &&
                document.activeElement.dataset.modelPane==='model'
            """, "切换到不同模型后没有保留一级菜单和对应行焦点")
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='model']", web: directWeb)
        try await AIChatPageSelfCheck.clickDOM("#model-list button", label: "fixture", web: directWeb)
        try await AISelfCheck.wait { store.ai.model(for: directOwner) == "fixture" }
        try await compactRoot(true)
        print("PASS: menu fits the capabilities of both direct models")
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='reasoning']", web: directWeb)
        try await AIChatPageSelfCheck.waitFor(directWeb, """
            [...document.querySelectorAll('[data-reasoning-value]')].map(e=>e.dataset.reasoningValue).join(',')==='low,high'
            """)
        try await AIChatPageSelfCheck.clickDOM("[data-reasoning-value='high']", web: directWeb)
        try await AISelfCheck.wait { store.ai.reasoningEffort(for: directOwner) == "high" }
        try await AIChatPageSelfCheck.waitFor(directWeb, "document.getElementById('models').dataset.pane==='root' && !document.getElementById('models').hidden")
        try await AIChatPageSelfCheck.check(directWeb, "document.activeElement.dataset.modelPane==='reasoning'", "直连推理选择后未返回一级菜单对应行")
        try await AIChatPageSelfCheck.waitFor(directWeb, """
            document.getElementById('model-button').textContent.includes('high') &&
                document.getElementById('composer').textContent==='保留直接草稿'
            """)
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='reasoning']", web: directWeb)
        try await AIChatPageSelfCheck.check(directWeb,
            "document.getElementById('models').getAnimations().length===0", "减少动态效果时仍在播放菜单动效")
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: directWeb)
        try await AIChatPageSelfCheck.check(directWeb, "document.getElementById('models').hidden", "减少动态效果时菜单没有立即关闭")
        print("PASS: direct reasoning menu choice, draft retention and reduced motion")
        try await AIChatPageSelfCheck.check(directWeb, "document.getElementById('agent-directory').hidden", "直连模型仍显示 Agent 目录")
        try await AIChatPageSelfCheck.clickDOM("#model-button", web: directWeb)
        try await AIChatPageSelfCheck.clickDOM("[data-model-pane='model']", web: directWeb)
        try await AIChatPageSelfCheck.clickDOM("#model-list button:has([data-brand=model-kimi])", web: directWeb)
        try await AIChatPageSelfCheck.waitFor(directWeb, "!!document.querySelector('#model-button [data-brand=model-kimi]')")
        try await AIChatPageSelfCheck.check(directWeb, """
            ['#model-button','[data-model-pane=model]'].every(selector=>{
                const icon=document.querySelector(selector+' [data-brand=model-kimi]');
                return icon && getComputedStyle(icon,'::before').backgroundImage===settingsMark;
            })
            """, "聊天按钮、模型菜单和设置应共用同一张 Kimi 官方圆角方标", arguments: ["settingsMark": settingsMark])

        store.openChat(owner: uiOwner)
        let directoryWeb = try await AIChatPageSelfCheck.ready(panel)
        try await AIChatPageSelfCheck.type("换目录保留草稿", fixture: fixture, web: directoryWeb)
        let beforeDirectory = store.ai.sessions[uiOwner]!
        store.ai.draftQuotes[uiOwner] = AIQuote(messageID: beforeDirectory.messages.last!.id, text: "Synthetic quoted answer")
        directoryWeb.controller!.presentDirectoryPanel = { picker, _, done in
            precondition(picker.message.contains("副本"))
            done(directory.appendingPathComponent("alternate 工作区"))
        }
        try await AIChatPageSelfCheck.waitFor(directoryWeb, "!document.getElementById('agent-directory').disabled")
        try await openDirectoryPicker(directoryWeb)
        try await AISelfCheck.wait { store.chatOwner != uiOwner }
        let directoryForkOwner = store.chatOwner
        try await AISelfCheck.wait { !store.ai.isConfiguringAgent(for: directoryForkOwner) }
        let directoryFork = store.ai.sessions[directoryForkOwner]!
        precondition(store.ai.sessions[uiOwner]?.id == beforeDirectory.id && directoryFork.id != beforeDirectory.id)
        precondition(store.ai.draftQuotes[directoryForkOwner]?.messageID == directoryFork.messages.last!.id)
        try await AIChatPageSelfCheck.waitFor(directoryWeb, "document.getElementById('composer').textContent==='换目录保留草稿'")
        panel.setContentSize(NSSize(width: 1440, height: 760))
        store.newTab(address: pageURL)
        store.aiVisible = true; store.openSidebarConversation(directoryFork.id)
        let sidebarWeb = try await AIChatPageSelfCheck.ready(panel)
        try await AISelfCheck.wait {
            sidebarWeb.convert(sidebarWeb.bounds, to: panel.contentView).maxX <= panel.contentView!.bounds.maxX
        }
        sidebarWeb.controller!.presentDirectoryPanel = { _, _, done in done(directory) }
        try await AIChatPageSelfCheck.waitFor(sidebarWeb, "!document.getElementById('agent-directory').disabled")
        try await openDirectoryPicker(sidebarWeb)
        try await AISelfCheck.wait { store.chatOwner != directoryForkOwner }
        let sidebarOwner = store.chatOwner
        try await AISelfCheck.wait { !store.ai.isConfiguringAgent(for: sidebarOwner) }
        precondition(!store.isChatPage && store.aiVisible && store.ai.drafts[sidebarOwner] == "换目录保留草稿")
        precondition(store.ai.provider(for: sidebarOwner).agent?.directory == directory.path)
        precondition(store.ai.sessions[directoryForkOwner]?.id == directoryFork.id)
        print("PASS: full Chat and sidebar real directory clicks fork history, remap answer quote and retain draft without replacing originals")
        let currentSidebarWeb = try await AIChatPageSelfCheck.ready(panel)
        currentSidebarWeb.controller!.presentDirectoryPanel = nativeDirectoryPanel
        try await AIChatPageSelfCheck.waitFor(currentSidebarWeb, "!document.getElementById('agent-directory').disabled")
        try await openDirectoryPicker(currentSidebarWeb)
        try await AISelfCheck.wait { panel.attachedSheet is NSOpenPanel }
        let nativePicker = panel.attachedSheet as! NSOpenPanel
        precondition(nativePicker.isVisible && nativePicker.canChooseDirectories && !nativePicker.canChooseFiles)
        nativePicker.cancel(nil)
        try await AISelfCheck.wait { panel.attachedSheet == nil && !nativePicker.isVisible }
        precondition(store.chatOwner == sidebarOwner && store.ai.provider(for: sidebarOwner).agent?.directory == directory.path)
        var delayedDirectory: ((URL?) -> Void)?
        currentSidebarWeb.controller!.presentDirectoryPanel = { _, _, done in delayedDirectory = done }
        try await openDirectoryPicker(currentSidebarWeb)
        try await AISelfCheck.wait { delayedDirectory != nil }
        store.openChat(owner: directOwner)
        delayedDirectory?(directory.appendingPathComponent("alternate 工作区"))
        precondition(store.chatOwner == directOwner && store.ai.provider(for: sidebarOwner).agent?.directory == directory.path)
        print("PASS: actual native directory sheet opens and cancels, stale callback after page switch cannot modify conversation")
    }

    static func standardChildren(python: String, script: String, root: URL) async throws {
        let suite = "dev.perch.acp.children.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = root.appendingPathComponent("child-fixture")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let archive = directory.appendingPathComponent("history")
        let store = Store(defaults: defaults)
        let ai = AIController(defaults: defaults, conversationDirectory: archive), owner = UUID()
        defer { ai.shutdown() }
        ai.addAgent()
        var provider = ai.configuration
        provider.agent = ACPConfiguration(executable: python, arguments: [script, "--agent", "children"],
            directory: directory.path, enabled: true)
        precondition(ai.saveAgent(provider))
        precondition(ai.send("standard subagents fixture", tab: owner, browser: nil, usePage: false))
        try await AISelfCheck.wait { ai.sessions[owner]?.requestID == nil }
        guard let snapshot = ai.sessions[owner], let worker = snapshot.acpChildren?.first(where: { $0.remoteID == "worker" }),
              let nested = snapshot.acpChildren?.first(where: { $0.remoteID == "nested" }),
              snapshot.error == nil else { throw PerchError(ai.sessions[owner]?.error ?? "Missing ACP children") }
        precondition(nested.parentID == worker.id && worker.displayTitle == "调查员")
        precondition(worker.messages.map(\.text) == ["请核对资料", "子会话回答"])
        precondition(worker.messages.last?.reasoning == "独立思考")
        precondition(worker.messages.last?.agentBlocks?.map(\.kind) == ["thought", "tool", "plan", "text"])
        precondition(snapshot.messages.last?.text == "主会话回答")
        precondition(snapshot.messages.last?.agentTools?.first?.childLinks == [worker.id])
        precondition(ai.permissions[owner] == nil && ai.acpChildPermission(worker.id, owner: owner) != nil)
        ai.stopSubagent(nested.id, owner: owner) // Nested worker has not advertised cancel.

        let panel = Panel(contentRect: NSRect(x: 120, y: 100, width: 1000, height: 760),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false; panel.level = .floating
        let controller = AIChatPageController()
        panel.contentView = RootHostingView(rootView: AIChatPage(controller: controller, store: store, ai: ai,
            owner: owner, fullPage: true))
        panel.makeKeyAndOrderFront(nil)
        defer { panel.orderOut(nil); panel.contentView = nil }
        let fixture = HomePageFixture(store: store, panel: panel), web = try await AIChatPageSelfCheck.ready(panel)
        let tabs = store.tabs.map(\.id)
        try await fixture.click("#chat-child", web: web)
        try await fixture.click("#chat-children > button:first-child", web: web)
        try await AIChatPageSelfCheck.waitFor(web, """
            document.querySelector('#chat-path [aria-current=page]:not([hidden])')?.textContent==='调查员' &&
            document.querySelector('#messages').textContent.includes('子会话回答') &&
            document.querySelector('#composer-box').hidden
            """)
        let childReply = worker.messages.last!.id
        ai.rememberTableWidths(conversationID: snapshot.id, messageID: childReply, key: "fixture-table", widths: [150, 240])
        try await fixture.click("#acp-child-permission [data-permission-option=allow]", web: web)
        try await AIChatPageSelfCheck.waitFor(web, "document.querySelector('#messages').textContent.includes('授权成功')")
        precondition(ai.sessions[owner]?.acpChildren?.first { $0.id == worker.id }?
            .messages.first { $0.id == childReply }?.tableWidths?["fixture-table"] == [150, 240])
        try await fixture.click("#chat-child", web: web)
        try await fixture.click("#chat-children > button:not([aria-current])", web: web)
        try await AIChatPageSelfCheck.waitFor(web, """
            document.querySelector('#chat-path [aria-current=page]:not([hidden])')?.textContent==='复核员' &&
            document.querySelector('#chat-ancestors button')?.textContent==='调查员' &&
            document.querySelector('#messages').textContent.includes('嵌套回答')
            """)
        try await AIChatPageSelfCheck.check(web, "document.querySelector('#acp-child-stop').hidden", "Nested child unexpectedly offers cancel")
        try await fixture.click("#chat-ancestors button", web: web)
        try await fixture.click("#acp-child-stop", web: web)
        try await AISelfCheck.wait { ai.sessions[owner]?.acpChildren?.first { $0.id == worker.id }?.status == "cancelled" }
        precondition(store.tabs.map(\.id) == tabs && ai.recentConversations.map(\.id) == [snapshot.id])

        ai.shutdown()
        let restored = AIController(defaults: defaults, conversationDirectory: archive)
        defer { restored.shutdown() }
        restored.configureAgent(tab: owner)
        try await AISelfCheck.wait { !restored.isConfiguringAgent(for: owner) }
        guard let saved = restored.sessions[owner]?.acpChildren?.first(where: { $0.id == worker.id }) else {
            throw PerchError("ACP child history was not restored")
        }
        precondition(saved.messages.last?.text == "子会话回答 · 授权成功")
        precondition(saved.status == "idle" && !saved.canCancel)
        let direct = AIConfiguration(provider: .custom, baseURL: "https://fixture.invalid/v1", model: "fixture")
        precondition(restored.save(direct, key: "synthetic-key"))
        guard let migratedID = restored.migrateConversation(for: owner, to: direct.id, model: direct.model),
              let migrated = restored.conversations[migratedID] else { throw PerchError("Child conversation migration failed") }
        let blocks = migrated.messages.flatMap { $0.agentBlocks ?? [] }.compactMap(\.sessionMessage)
        precondition(migrated.acpChildren == nil && blocks.contains { $0.text == "开始调查" && $0.childID == nil })
        precondition(migrated.messages.flatMap { $0.agentTools ?? [] }.allSatisfy { $0.childLinks?.isEmpty != false })
        precondition(restored.sessions[owner]?.acpChildren?.contains { $0.id == worker.id } == true)
        print("PASS: ACP v1 child routing, nested navigation, permission and cancellation, and safe replay")
    }
}
