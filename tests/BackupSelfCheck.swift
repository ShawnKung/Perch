import AppKit

enum BackupSelfCheck {
    private static func rejects(_ operation: () throws -> Void) {
        do { try operation() }
        catch { return }
        preconditionFailure("Invalid backup must fail")
    }

    @MainActor static func run() throws {
        try settingsDraftConfirmation()
        try searchProviders()
        try homeShortcutOrder()
        let suite = "dev.perch.backup-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let oldTheme = PerchTheme.shared.selection, oldFont = PerchTheme.shared.chatFontSize
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
            PerchTheme.shared.selection = oldTheme; PerchTheme.shared.chatFontSize = oldFont
        }
        let store = Store(defaults: defaults)
        precondition(store.ai.providers.isEmpty)
        let emptyBackup = try store.settingsBackup(launchAtLogin: false)
        try emptyBackup.validate()
        try store.restoreSettingsBackup(emptyBackup, setLaunchAtLogin: { _ in })
        precondition(store.ai.providers.isEmpty && AIController(defaults: defaults).providers.isEmpty)
        store.ai.addProvider(.custom)
        store.ai.deleteProvider(store.ai.configuration.id)
        precondition(store.ai.providers.isEmpty && AIController(defaults: defaults).providers.isEmpty)
        print("PASS: empty AI providers survive backup, restore, add and deletion")
        var settings = store.settings
        settings.chatFontSize = 18; settings.theme = .iris
        settings.followMouseOnShow = true; settings.linkPreviewDelay = 0.25
        settings.showWindowOnLaunch = true; settings.aiSendWithCommand = true
        try store.saveSettings(settings)
        let parent = BookmarkFolder(title: "Parent")
        let child = BookmarkFolder(title: "Empty", parentID: parent.id)
        store.bookmarkFolders = [parent, child]
        store.sites = [Site(title: "Fixture", address: "https://backup.invalid/a?q=1", folderID: parent.id, showOnHome: false)]
        store.importedBookmarks = [ImportSource.chrome.rawValue: [
            BookmarkNode(title: "Imported", children: [BookmarkNode(title: "Link", address: "https://import.invalid")]),
            BookmarkNode(title: "Empty", children: [])
        ]]
        let layout: [String: LayoutPreference.Value] = [
            "sidebarHidden": .flag(true), "sidebarWidth": .number(222),
            "aiSidebarWidth": .number(390), "chatHistoryWidth": .number(260),
            "previewContentSize": .text("{50, 50}"), "previewFrame": .text("{{-1150, 240}, {50, 50}}"),
            "windowFrame": .text("{{-1200, 200}, {1000, 700}}"),
            "windowScreenBounds": .text("{{-1600, 25}, {1600, 975}}")
        ]
        LayoutPreference.restore(layout, to: defaults)
        var provider = store.ai.configuration
        provider.name = "Fixture"; provider.baseURL = "https://model.invalid/v1"
        precondition(store.ai.save(provider, key: "synthetic-key-only"))
        let search = AISearchConfiguration()
        precondition(store.ai.saveSearch(search, key: "synthetic-search-key-only"))
        var backup = try store.settingsBackup(launchAtLogin: true)
        let zip = directory.appendingPathComponent("roundtrip.zip")
        try BackupArchive.write(backup, to: zip)
        let restored = try BackupArchive.read(zip)
        precondition(restored.settings == settings && restored.launchAtLogin)
        precondition(restored.sites.map(\.id) == store.sites.map(\.id))
        precondition(restored.folders.count == 2 && restored.folders[1].parentID == parent.id)
        precondition(restored.imported[ImportSource.chrome.rawValue]?[1].children?.isEmpty == true)
        precondition(restored.providers == backup.providers && restored.searchSettings.selected == search)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let expectedLayout = try encoder.encode(layout)
        let restoredLayout = try encoder.encode(restored.layout)
        precondition(restoredLayout == expectedLayout)
        let json = String(data: try encoder.encode(backup), encoding: .utf8)!
        precondition(!json.contains("synthetic-key-only") && !json.contains("synthetic-search-key-only"))
        print("PASS: ZIP roundtrip preserves full settings, layout, providers, folder IDs/order and empty folders without keys")

        store.newTab(title: "已保存的标签")
        let groupID = store.createTabGroup(store.tabs[0].id)!
        store.editTabGroup(groupID, name: "工作", color: .cyan)
        store.hideTabGroup(groupID)
        let groupBackup = try store.settingsBackup(launchAtLogin: false, scope: [.bookmarks])
        let groupZIP = directory.appendingPathComponent("groups.zip")
        try BackupArchive.write(groupBackup, to: groupZIP)
        let decodedGroups = try BackupArchive.read(groupZIP)
        precondition(decodedGroups.tabGroups?.first?.hiddenTabs?.first?.title == "已保存的标签")
        store.openTabGroup(groupID)
        let openIDs = store.tabs.map(\.id)
        try store.restoreSettingsBackup(decodedGroups, setLaunchAtLogin: { _ in })
        precondition(store.tabs.map(\.id) == openIDs && store.tabs.allSatisfy { $0.groupID == nil })
        precondition(store.tabGroups.count == 1 && store.tabGroups[0].hidden && store.tabGroups[0].id != groupID)
        precondition(Store(defaults: defaults).tabGroups[0].hidden)
        let importedGroup = store.tabGroups[0].id
        store.openTabGroup(importedGroup)
        precondition(store.tabs.count == 2 && Set(store.tabs.map(\.id)).count == 2)
        var invalidGroup = decodedGroups
        invalidGroup.tabGroups![0].hiddenTabs![0].address = "javascript:alert(1)"
        rejects { try invalidGroup.validate() }
        invalidGroup = decodedGroups
        invalidGroup.tabGroups![0].hiddenTabs!.append(invalidGroup.tabGroups![0].hiddenTabs![0])
        rejects { try invalidGroup.validate() }
        var v2 = groupBackup; v2.version = 2
        let oldGroups = try JSONDecoder().decode(SettingsBackup.self, from: encoder.encode(v2))
        precondition(oldGroups.tabGroups == nil && oldGroups.homeShortcutOrder == nil)
        let currentGroups = store.tabGroups
        try store.restoreSettingsBackup(oldGroups, setLaunchAtLogin: { _ in })
        precondition(store.tabGroups == currentGroups)
        store.deleteTabGroup(importedGroup)
        print("PASS: saved group ZIP roundtrip, fresh IDs, hidden import, open-page preservation, v2 compatibility and invalid member rejection")

        let localFile = directory.appendingPathComponent("Local fixture.HTML")
        try Data("<title>Saved HTML</title>".utf8).write(to: localFile)
        store.openLocalHTMLFiles([localFile])
        let localTabID = store.selected!
        let localGroupID = store.createTabGroup(localTabID)!
        store.hideTabGroup(localGroupID)
        try FileManager.default.removeItem(at: localFile)
        let localBackup = try store.settingsBackup(launchAtLogin: false, scope: [.bookmarks])
        let localZIP = directory.appendingPathComponent("local-group.zip")
        try BackupArchive.write(localBackup, to: localZIP)
        let restoredLocalBackup = try BackupArchive.read(localZIP)
        precondition(restoredLocalBackup.tabGroups?.first?.hiddenTabs?.first?.address == localFile.absoluteString)
        let localStore = Store(defaults: defaults)
        precondition(localStore.tabGroups.contains { $0.id == localGroupID })
        localStore.openTabGroup(localGroupID)
        precondition(localStore.cachedBrowser(for: localTabID)?.error?.contains("无法打开本地 HTML") == true)
        try Data("<title>Restored HTML</title>".utf8).write(to: localFile)
        localStore.cachedBrowser(for: localTabID)?.reload()
        precondition(localStore.cachedBrowser(for: localTabID)?.error == nil)
        for invalid in ["file://remote.invalid/tmp/site.html", "file:///tmp/fixture.txt", "file:///tmp/site.html?q=1"] {
            var backup = restoredLocalBackup
            backup.tabGroups![0].hiddenTabs![0].address = invalid
            rejects { try backup.validate() }
        }
        print("PASS: saved local HTML survives restart and ZIP roundtrip while missing, then accepts retry")

        var withKeys = try store.settingsBackup(launchAtLogin: true, includeKeys: true)
        precondition(withKeys.credentials?.providers[provider.id.uuidString] == "synthetic-key-only")
        precondition(withKeys.credentials?.searchProviders[search.id.uuidString] == "synthetic-search-key-only")
        let keyZIP = directory.appendingPathComponent("keys.zip")
        try BackupArchive.write(withKeys, to: keyZIP)
        withKeys = try BackupArchive.read(keyZIP)
        let permissions = try FileManager.default.attributesOfItem(atPath: keyZIP.path)[.posixPermissions] as! NSNumber
        precondition(permissions.intValue == 0o600)
        let fresh = withKeys.withFreshCredentialIDs()
        precondition(fresh.selectedProvider != provider.id)
        precondition(fresh.credentials?.providers[fresh.selectedProvider.uuidString] == "synthetic-key-only")
        precondition(fresh.credentials?.providers[provider.id.uuidString] == nil)
        rejects {
            try store.ai.withImportedCredentials(fresh) { throw PerchError("Synthetic transaction failure") }
        }
        // Retrying identical fresh IDs proves the failed transaction removed every staged key.
        try store.ai.withImportedCredentials(fresh) {}
        rejects { try store.ai.withImportedCredentials(fresh) {} }
        let unchangedKeys = try store.ai.backupCredentials()
        precondition(unchangedKeys.providers[provider.id.uuidString] == "synthetic-key-only")
        try store.restoreSettingsBackup(withKeys, setLaunchAtLogin: { _ in })
        precondition(store.ai.hasKey && store.ai.searchHasKey)
        let importedKeys = try store.ai.backupCredentials()
        precondition(importedKeys.providers[store.ai.configuration.id.uuidString] == "synthetic-key-only")
        precondition(importedKeys.searchProviders[store.ai.searchConfiguration!.id.uuidString] == "synthetic-search-key-only")
        print("PASS: opt-in keys roundtrip privately, remap accounts, rollback on failure and reject account overwrite")

        for scope in BackupScope.allCases {
            let selected = try store.settingsBackup(launchAtLogin: false, scope: [scope], includeKeys: true)
            let object = try JSONSerialization.jsonObject(with: encoder.encode(selected)) as! [String: Any]
            precondition((object["settings"] != nil) == (scope == .settings))
            precondition((object["providers"] != nil) == (scope == .ai))
            precondition((object["sites"] != nil) == (scope == .bookmarks))
            precondition((object["credentials"] != nil) == (scope == .ai))
            var decoded = try JSONDecoder().decode(SettingsBackup.self, from: encoder.encode(selected))
            try decoded.validate()
            let oldSettings = store.settings, oldProvider = store.ai.configuration
            let oldSites = store.sites.map(\.id)
            if scope == .settings { decoded.settings.chatFontSize = 17 }
            if scope == .bookmarks {
                decoded.sites = []; decoded.folders = []; decoded.imported = [:]; decoded.homeShortcutOrder = []
            }
            var loginTouched = false
            try store.restoreSettingsBackup(decoded, setLaunchAtLogin: { _ in loginTouched = true })
            precondition(loginTouched == (scope == .settings))
            if scope != .settings { precondition(store.settings == oldSettings) }
            if scope != .ai { precondition(store.ai.configuration == oldProvider && store.ai.hasKey) }
            if scope != .bookmarks { precondition(store.sites.map(\.id) == oldSites) }
            else { precondition(store.sites.isEmpty && store.importedBookmarks.isEmpty) }
        }
        var legacy = backup; legacy.version = 1
        let oldBackup = try JSONDecoder().decode(SettingsBackup.self, from: encoder.encode(legacy))
        try oldBackup.validate()
        precondition(oldBackup.scope == Set(BackupScope.allCases) && oldBackup.credentials == nil)
        var invalidKeys = withKeys; invalidKeys.credentials?.providers[UUID().uuidString] = "unassociated"
        rejects { try invalidKeys.validate() }
        invalidKeys = withKeys; invalidKeys.credentials?.searchProviders[search.id.uuidString] = "invalid\nkey"
        rejects { try invalidKeys.validate() }
        invalidKeys = withKeys; invalidKeys.scope = [.bookmarks]
        rejects { try invalidKeys.validate() }
        rejects { _ = try store.settingsBackup(launchAtLogin: false, scope: []) }
        print("PASS: selective encoding/restore preserves omitted categories, v1 remains compatible and invalid keys reject")

        // A missing older setting adopts its model default without an export-specific field list.
        var object = try JSONSerialization.jsonObject(with: encoder.encode(backup)) as! [String: Any]
        var oldSettings = object["settings"] as! [String: Any]
        oldSettings.removeValue(forKey: "chatFontSize"); oldSettings.removeValue(forKey: "followMouseOnShow")
        object["settings"] = oldSettings
        let older = try JSONDecoder().decode(SettingsBackup.self, from: JSONSerialization.data(withJSONObject: object))
        precondition(older.settings.chatFontSize == BrowserSettings.defaultChatFontSize && !older.settings.followMouseOnShow)
        backup.providers[0].id = provider.id
        backup.providers[0].legacyAccount = provider.account
        backup.providers[0].keyEnvironment = "SYNTHETIC_SECRET"
        let owner = UUID()
        store.ai.drafts[owner] = "Keep draft"
        store.ai.setSearchEnabled(false, tab: owner)
        let sessionID = store.ai.sessions[owner]!.id
        store.mergeHistory([Visit(title: "Keep", address: "https://keep.invalid", date: Date())])
        var login: Bool?
        try store.restoreSettingsBackup(backup, setLaunchAtLogin: { login = $0 })
        precondition(login == true && store.settings == settings)
        precondition(store.ai.configuration.id != provider.id && store.ai.configuration.legacyAccount == nil)
        precondition(store.ai.configuration.keyEnvironment == nil && !store.ai.hasKey && !store.ai.searchHasKey)
        precondition(store.ai.searchConfiguration?.id != search.id)
        precondition(store.ai.sessions[owner]?.id == sessionID && store.ai.drafts[owner] == "Keep draft")
        precondition(store.history.count == 1)
        let reopened = Store(defaults: defaults)
        precondition(reopened.settings == settings && reopened.sites[0].folderID == parent.id)
        precondition(reopened.bookmarkFolders[1].id == child.id && reopened.ai.configuration == store.ai.configuration)
        let persistedLayout = try encoder.encode(LayoutPreference.capture(defaults))
        precondition(persistedLayout == expectedLayout)
        print("PASS: restore persists all models, isolates credential identities and keeps drafts/conversations/history")

        let unchanged = defaults.persistentDomain(forName: suite)! as NSDictionary
        var invalid = backup; invalid.version = 99
        rejects { try store.restoreSettingsBackup(invalid, setLaunchAtLogin: { _ in preconditionFailure("No system changes") }) }
        invalid = backup; invalid.folders[0].parentID = child.id
        rejects { try invalid.validate() }
        invalid = backup; invalid.sites.append(invalid.sites[0])
        rejects { try invalid.validate() }
        invalid = backup; invalid.sites[0].folderID = UUID()
        rejects { try invalid.validate() }
        invalid = backup; invalid.sites[0].address = "javascript:alert(1)"
        rejects { try invalid.validate() }
        invalid = backup; invalid.layout["sidebarWidth"] = .number(-10)
        rejects { try invalid.validate() }
        invalid = backup; invalid.providers.append(invalid.providers[0])
        rejects { try invalid.validate() }
        invalid = backup; invalid.imported[ImportSource.chrome.rawValue] = [
            BookmarkNode(title: "Invalid", address: "https://valid.invalid", children: [])
        ]
        rejects { try invalid.validate() }
        var deep = BookmarkNode(title: "Leaf", address: "https://deep.invalid")
        for _ in 0..<66 { deep = BookmarkNode(title: "Folder", children: [deep]) }
        invalid = backup; invalid.imported = [ImportSource.chrome.rawValue: [deep]]
        rejects { try invalid.validate() }

        var calls: [BrowserSettings] = []
        var changed = backup; changed.settings.theme = .clay
        store.applyHotkeys = { calls.append($0) }
        rejects {
            try store.restoreSettingsBackup(changed, setLaunchAtLogin: { _ in throw PerchError("Synthetic login failure") })
        }
        precondition(calls == [changed.settings, settings])
        precondition(unchanged.isEqual(to: defaults.persistentDomain(forName: suite)!))
        store.applyHotkeys = { _ in throw PerchError("Synthetic shortcut conflict") }
        rejects {
            try store.restoreSettingsBackup(changed, setLaunchAtLogin: { _ in preconditionFailure("No login change") })
        }
        precondition(unchanged.isEqual(to: defaults.persistentDomain(forName: suite)!))
        store.applyHotkeys = nil
        print("PASS: invalid schema, duplicate IDs, cyclic/deep trees and system failures leave stored data intact")

        func rawZip(_ data: Data, name: String = "perch-backup.json") throws -> URL {
            let file = directory.appendingPathComponent(name)
            try data.write(to: file)
            let archive = directory.appendingPathComponent(UUID().uuidString + ".zip")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.arguments = ["-q", archive.path, name]; process.currentDirectoryURL = directory
            try process.run(); process.waitUntilExit()
            precondition(process.terminationStatus == 0)
            return archive
        }
        let brokenJSON = try rawZip(Data("{".utf8))
        rejects { _ = try BackupArchive.read(brokenJSON) }
        let wrongName = try rawZip(Data(json.utf8), name: "unexpected.json")
        rejects { _ = try BackupArchive.read(wrongName) }
        let brokenZIP = directory.appendingPathComponent("broken.zip")
        try Data("not a zip".utf8).write(to: brokenZIP)
        rejects { _ = try BackupArchive.read(brokenZIP) }
        var oversized = backup
        oversized.sites[0].title = String(repeating: "a", count: BackupArchive.limit)
        let bomb = try rawZip(encoder.encode(oversized))
        rejects { _ = try BackupArchive.read(bomb) }
        let originalZIP = try Data(contentsOf: zip)
        rejects { try BackupArchive.write(oversized, to: zip) }
        let preservedZIP = try Data(contentsOf: zip)
        precondition(preservedZIP == originalZIP, "Failed export preserves existing destination")
        print("PASS: malformed ZIP/JSON, unexpected entries and decompression limits reject safely; failed export preserves file")

        for key in ["settings", "sites", "bookmarkFolders", "importedBookmarks", "aiProviders", "aiSearchProviders"] {
            let original = defaults.object(forKey: key)
            defaults.set(Data("broken".utf8), forKey: key)
            let damaged = Store(defaults: defaults)
            rejects { _ = try damaged.settingsBackup(launchAtLogin: false) }
            rejects { try damaged.restoreSettingsBackup(backup, setLaunchAtLogin: { _ in preconditionFailure("No login change") }) }
            precondition(defaults.data(forKey: key) == Data("broken".utf8))
            let unaffected: Set<BackupScope> = key == "settings" || key.hasPrefix("ai") ? [.bookmarks] : [.ai]
            _ = try damaged.settingsBackup(launchAtLogin: false, scope: unaffected)
            defaults.set(original, forKey: key)
        }
        var cleared = backup; cleared.searchSettings = AISearchSettings(); cleared.layout = [:]
        try store.restoreSettingsBackup(cleared, setLaunchAtLogin: { _ in })
        precondition(store.ai.searchConfiguration == nil && defaults.object(forKey: "aiSearchProvider") == nil)
        precondition(LayoutPreference.capture(defaults).isEmpty)
        print("PASS: damaged local models are protected and absent optional preferences restore defaults")
    }

    @MainActor private static func settingsDraftConfirmation() throws {
        let suite = "dev.perch.settings-confirm-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let theme = PerchTheme.shared.selection, font = PerchTheme.shared.chatFontSize
        defer {
            defaults.removePersistentDomain(forName: suite)
            PerchTheme.shared.selection = theme; PerchTheme.shared.chatFontSize = font
        }
        let store = Store(defaults: defaults), bridge = SettingsPageBridge()
        let initial = defaults.persistentDomain(forName: suite)! as NSDictionary
        try bridge.aiAction("addSearch", body: [:], store: store)
        let canceled = bridge.searchDraft!
        precondition(store.ai.searchProviders.isEmpty && store.ai.searchConfiguration == nil)
        precondition(initial.isEqual(to: defaults.persistentDomain(forName: suite)!))
        try bridge.aiAction("cancelEdit", body: ["id": canceled.id.uuidString], store: store)
        precondition(bridge.searchDraft == nil && store.ai.searchProviders.isEmpty)
        rejects {
            try bridge.aiAction("saveSearch", body: ["id": canceled.id.uuidString,
                "name": "Canceled search", "baseURL": "https://search-fixture.invalid/v1"], store: store)
        }
        try bridge.aiAction("addSearch", body: [:], store: store)
        let searchID = bridge.searchDraft!.id.uuidString
        try bridge.aiAction("saveSearch", body: ["id": searchID, "name": "Confirmed search",
            "baseURL": "https://search-fixture.invalid/v1", "key": "synthetic-search-key"], store: store)
        precondition(bridge.searchDraft == nil && store.ai.searchProviders.count == 1 && store.ai.searchHasKey)
        try bridge.aiAction("addProvider", body: ["kind": AIProvider.custom.rawValue], store: store)
        let provider = bridge.providerDraft!
        precondition(store.ai.providers.isEmpty)
        try bridge.aiAction("cancelEdit", body: ["id": provider.id.uuidString], store: store)
        precondition(store.ai.providers.isEmpty && bridge.providerDraft == nil)
        try bridge.aiAction("addProvider", body: ["kind": AIProvider.custom.rawValue], store: store)
        let confirmed = bridge.providerDraft!
        let body: [String: Any] = ["id": confirmed.id.uuidString, "name": "Confirmed model",
            "providerID": confirmed.providerID, "baseURL": "https://model-fixture.invalid/v1",
            "protocol": AIProtocol.openAI.rawValue, "search": AINativeSearch.none.rawValue,
            "models": ["fixture"], "key": "synthetic-model-key"]
        try bridge.aiAction("saveProvider", body: body, store: store)
        precondition(store.ai.providers.count == 1 && bridge.providerDraft == nil && store.ai.hasKey)
        try bridge.aiAction("addAgent", body: [:], store: store)
        let agent = bridge.providerDraft!
        precondition(store.ai.providers.count == 1)
        var agentEdit: [String: Any] = ["id": agent.id.uuidString, "name": "Confirmed agent",
            "executable": "/synthetic/acp-agent", "directory": "/synthetic/workspace",
            "arguments": "[]", "enabled": false, "type": "dsh", "environment": [
                ["name": "DSH_HOME", "value": "/synthetic/profile", "secret": false],
                ["name": "FIXTURE_TOKEN", "value": "synthetic-agent-secret", "secret": true]
            ]]
        try bridge.aiAction("saveAgent", body: agentEdit, store: store)
        precondition(store.ai.providers.count == 2 && bridge.providerDraft == nil)
        let saved = store.ai.providers[1].agent!
        agentEdit["executable"] = "/synthetic/wrapper"
        agentEdit["arguments"] = #"["--profile","secondary"]"#
        agentEdit["environment"] = [
            ["name": "DSH_HOME", "value": "/synthetic/profile", "secret": false],
            ["name": "FIXTURE_TOKEN", "value": "", "secret": true]
        ]
        try bridge.aiAction("saveAgent", body: agentEdit, store: store)
        let updated = store.ai.providers[1].agent!
        precondition(updated.iconPreset == "dsh" && updated.executable == "/synthetic/wrapper")
        precondition(updated.environment == saved.environment)
        let launch = try store.ai.agentLaunchEnvironment(updated, providerID: agent.id)
        precondition(launch["DSH_HOME"] == "/synthetic/profile" && launch["FIXTURE_TOKEN"] == "synthetic-agent-secret")
        let state = try JSONSerialization.data(withJSONObject: bridge.aiState(store.ai))
        let backup = try JSONEncoder().encode(store.settingsBackup(launchAtLogin: false, includeKeys: true))
        for data in [state, backup, defaults.data(forKey: "aiProviders")!] {
            precondition(!String(decoding: data, as: UTF8.self).contains("synthetic-agent-secret"))
        }
        let originalProviderID = agent.id
        try bridge.aiAction("addAgent", body: [:], store: store)
        let secondID = bridge.providerDraft!.id
        agentEdit["id"] = secondID.uuidString
        agentEdit["name"] = "Second DSH"
        agentEdit["environment"] = [["name": "DSH_HOME", "value": "/synthetic/secondary", "secret": false]]
        try bridge.aiAction("saveAgent", body: agentEdit, store: store)
        let second = store.ai.providers[2]
        precondition(second.id != originalProviderID && second.agent?.iconPreset == "dsh")
        let secondLaunch = try store.ai.agentLaunchEnvironment(second.agent!, providerID: secondID)
        precondition(secondLaunch["DSH_HOME"] == "/synthetic/secondary")
        precondition(secondLaunch["FIXTURE_TOKEN"] == ProcessInfo.processInfo.environment["FIXTURE_TOKEN"])
        store.ai.deleteProvider(secondID)
        try bridge.aiAction("saveSearch", body: ["id": searchID, "name": "Confirmed search",
            "baseURL": "https://search-fixture.invalid/v1", "removeKey": true], store: store)
        precondition(!store.ai.searchHasKey)
        precondition(store.ai.searchProviders.count == 1 && store.ai.providers.count == 2)
        let reopened = AIController(defaults: defaults)
        precondition(reopened.searchProviders == store.ai.searchProviders && reopened.providers == store.ai.providers)
        print("PASS: settings additions stay transient, canceled IDs cannot save, explicit confirmation commits each provider kind")
    }

    @MainActor private static func searchProviders() throws {
        let suite = "dev.perch.search-providers-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var first = AISearchConfiguration()
        first.name = "Search One"; first.baseURL = "https://search-one.invalid/v1"
        defaults.set(try JSONEncoder().encode(first), forKey: "aiSearchProvider")
        let ai = AIController(defaults: defaults)
        precondition(ai.searchConfiguration == first && ai.searchProviders.count == 1)
        precondition(defaults.object(forKey: "aiSearchProvider") == nil)
        precondition(ai.saveSearch(first, key: "synthetic-first-key"))
        var second = AISearchConfiguration()
        second.name = "Search Two"; second.baseURL = "https://search-two.invalid/v1"
        precondition(ai.saveSearch(second, key: "synthetic-second-key"))
        precondition(ai.searchConfiguration?.id == first.id && ai.keyedSearchProviders == [first.id, second.id])
        ai.selectSearch(second.id)
        first.name = "Edited One"
        precondition(ai.saveSearch(first) && ai.searchConfiguration == second)
        let restored = AIController(defaults: defaults)
        precondition(restored.searchSettings == ai.searchSettings)
        let keys = try ai.backupCredentials()
        precondition(keys.searchProviders[first.id.uuidString] == "synthetic-first-key")
        precondition(keys.searchProviders[second.id.uuidString] == "synthetic-second-key")
        let backup = SettingsBackup(settings: BrowserSettings(), launchAtLogin: false, layout: [:],
            providers: [], selectedProvider: UUID(), searchSettings: ai.searchSettings,
            sites: [], folders: [], imported: [:], scope: [.ai], credentials: keys)
        let decoded = try JSONDecoder().decode(SettingsBackup.self, from: JSONEncoder().encode(backup))
        try decoded.validate()
        precondition(decoded.searchSettings == ai.searchSettings && decoded.credentials?.count == 2)
        let fresh = decoded.withFreshCredentialIDs()
        try fresh.validate()
        precondition(fresh.searchSettings.selectedProvider == fresh.searchSettings.providers[1].id)
        precondition(fresh.searchSettings.providers.allSatisfy { ![first.id, second.id].contains($0.id) && $0.keyEnvironment.isEmpty })
        precondition(fresh.credentials?.searchProviders[fresh.searchSettings.providers[0].id.uuidString] == "synthetic-first-key")
        precondition(fresh.credentials?.searchProviders[fresh.searchSettings.providers[1].id.uuidString] == "synthetic-second-key")
        var invalid = backup
        invalid.searchSettings.providers.append(first)
        rejects { try invalid.validate() }
        invalid = backup; invalid.searchSettings.selectedProvider = UUID()
        rejects { try invalid.validate() }
        invalid = backup; invalid.credentials?.searchProviders[UUID().uuidString] = "unassociated"
        rejects { try invalid.validate() }
        var legacy = backup; legacy.version = 3
        rejects { _ = try JSONEncoder().encode(legacy) }
        legacy.searchSettings = AISearchSettings(providers: [first], selectedProvider: first.id)
        legacy.credentials?.searchProviders.removeValue(forKey: second.id.uuidString)
        let old = try JSONDecoder().decode(SettingsBackup.self, from: JSONEncoder().encode(legacy))
        try old.validate()
        precondition(old.searchSettings.selected == first && old.credentials?.searchProviders[first.id.uuidString] == "synthetic-first-key")
        ai.removeSearchKey(first.id)
        precondition(ai.searchHasKey && ai.keyedSearchProviders == [second.id])
        ai.deleteSearch(second.id)
        precondition(ai.searchConfiguration == first && !ai.searchHasKey)
        ai.deleteSearch(first.id)
        precondition(AIController(defaults: defaults).searchProviders.isEmpty)
        let bad = AISearchSettings(providers: [first, first], selectedProvider: first.id)
        for corrupt in [Data("broken".utf8), try JSONEncoder().encode(bad)] {
            defaults.set(corrupt, forKey: "aiSearchProviders")
            let damaged = AIController(defaults: defaults)
            precondition(!damaged.saveSearch(second))
            damaged.deleteSearch()
            precondition(!damaged.canRestoreSettings && defaults.data(forKey: "aiSearchProviders") == corrupt)
        }
        print("PASS: search provider migration, independent selection/keys, restart, multi-provider backup, fresh IDs and corruption protection")
    }

    @MainActor private static func homeShortcutOrder() throws {
        let suite = "dev.perch.home-order-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let oldTheme = PerchTheme.shared.selection
        let oldFont = PerchTheme.shared.chatFontSize
        defer {
            defaults.removePersistentDomain(forName: suite)
            PerchTheme.shared.selection = oldTheme; PerchTheme.shared.chatFontSize = oldFont
        }
        let sites = (0..<4).map { Site(title: "Shortcut \($0)", address: "https://home.invalid/\($0)") }
        let data = try JSONEncoder().encode(sites)
        defaults.set(data, forKey: "sites")
        let store = Store(defaults: defaults)
        let ids = sites.map(\.id), order = [ids[2], ids[0], ids[3], ids[1]]
        store.reorderHomeShortcuts(order)
        precondition(store.homeShortcuts.map(\.id) == order)
        precondition(store.sites.map(\.id) == ids && defaults.data(forKey: "sites") == data)
        precondition(Store(defaults: defaults).homeShortcuts.map(\.id) == order)
        store.sites[0].showOnHome = false
        store.reorderHomeShortcuts([ids[1], ids[3], ids[2]])
        store.sites[0].showOnHome = true
        precondition(store.homeShortcuts.map(\.id) == [ids[1], ids[0], ids[3], ids[2]])
        store.sites.removeAll { $0.id == ids[3] }
        let added = Site(title: "New", address: "https://home.invalid/new")
        store.sites.append(added)
        precondition(store.homeShortcuts.map(\.id) == [ids[1], ids[0], ids[2], added.id])
        let unchanged = store.homeShortcutOrder
        store.reorderHomeShortcuts([ids[1], ids[1], ids[2], added.id])
        precondition(store.homeShortcutOrder == unchanged)
        let backup = try store.settingsBackup(launchAtLogin: false, scope: [.bookmarks])
        let decoded = try JSONDecoder().decode(SettingsBackup.self, from: JSONEncoder().encode(backup))
        try store.restoreSettingsBackup(decoded)
        precondition(store.homeShortcuts.map(\.id) == [ids[1], ids[0], ids[2], added.id])
        var bad = backup; bad.homeShortcutOrder = [ids[0], ids[0]]
        rejects { try bad.validate() }
        bad.homeShortcutOrder = [UUID()]
        rejects { try bad.validate() }
        var legacy = backup; legacy.homeShortcutOrder = nil
        try store.restoreSettingsBackup(legacy)
        precondition(store.homeShortcutOrder.isEmpty && store.homeShortcuts.map(\.id) == store.sites.map(\.id))
        for corrupt in [Data("broken".utf8), try JSONEncoder().encode([ids[0], ids[0]])] {
            defaults.set(corrupt, forKey: "homeShortcutOrder")
            let protected = Store(defaults: defaults)
            precondition(!protected.reorderHomeShortcuts(Array(protected.homeShortcuts.map(\.id).reversed())))
            precondition(defaults.data(forKey: "homeShortcutOrder") == corrupt)
            rejects { _ = try protected.settingsBackup(launchAtLogin: false, scope: [.bookmarks]) }
        }
        defaults.set("unexpected storage type", forKey: "homeShortcutOrder")
        let protected = Store(defaults: defaults)
        precondition(!protected.reorderHomeShortcuts(Array(protected.homeShortcuts.map(\.id).reversed())))
        precondition(defaults.string(forKey: "homeShortcutOrder") == "unexpected storage type")
        defaults.removeObject(forKey: "homeShortcutOrder")
        defaults.set(try JSONEncoder().encode([sites[0], sites[0], sites[1]]), forKey: "sites")
        precondition(Store(defaults: defaults).homeShortcuts.map(\.id) == [ids[0], ids[1]])
        print("PASS: independent home order persists, preserves bookmark bytes, handles hidden/deleted/new entries, backups and corruption")
    }
}
