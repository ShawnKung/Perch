import AppKit
import WebKit

extension SettingsPageBridge {
    func shortcut(_ action: String, body: [String: Any], store: Store) throws {
        guard let target = body["target"] as? String,
              ["open", "close", "toggle", "preview"].contains(target) else { return }
        func commit(_ value: Shortcut?) throws {
            var next = store.settings
            switch target {
            case "open": next.openKey = value
            case "close": next.closeKey = value
            case "toggle": next.toggleKey = value
            default: if let value { next.linkPreviewKey = value }
            }
            try store.saveSettings(next)
        }
        if action == "clearShortcut" { try commit(nil); return }
        recorder.recordingChanged = { [weak self, weak store] recording in
            store?.shortcutRecording?(recording)
            DispatchQueue.main.async { self?.update() }
        }
        let receive: (Shortcut) -> Void = { [weak self] value in
            do { try commit(value) } catch { self?.error = error.localizedDescription }
            self?.update()
        }
        if target == "preview" { recorder.startHoldKey(receive: receive) }
        else { recorder.start(target, receive: receive) }
    }

    func aiState(_ ai: AIController) -> [String: Any] {
        func provider(_ value: AIConfiguration) -> [String: Any] {
            var summaries: [String: String] = [:]
            for model in value.models { summaries[model] = value.capability(for: model)?.summary }
            return ["id": value.id.uuidString, "name": value.name, "providerID": value.providerID, "baseURL": value.baseURL,
             "protocol": value.apiProtocol.rawValue, "models": value.models, "search": value.nativeSearch.rawValue,
             "discoveredModelSelections": value.discoveredModelSelections,
             "automaticProtocol": value.automaticProtocol, "automaticSearch": value.automaticSearch,
             "capabilities": summaries,
             "hasKey": ai.keyedProviders.contains(value.id),
             "agent": value.agent.map { agent in
                let connection = ai.agentSetupState(value.id)
                let error = connection.error.map { agent.preset == .dsh ? "\($0) 请检查 DSH 的 ACP profile。" : $0 }
                let status = claudeLogin[value.id]
                let needsLogin = connection.needsLogin ||
                    (connection == .ready && status?.configuration == agent && status?.required == true)
                return ["executable": agent.executable, "arguments": agent.arguments,
                        "directory": agent.directory, "enabled": agent.enabled, "automatic": agent.preset != nil, "brand": agent.iconPreset,
                        "environment": (agent.environment ?? [:]).sorted { $0.key < $1.key }.map { name, entry in
                            ["name": name, "value": entry.value ?? "", "secret": entry.secret != nil] as [String: Any]
                        },
                        "connection": connection.status, "connectionError": error ?? "", "needsLogin": needsLogin,
                        "canLogin": needsLogin && ACPDiscovery.loginCommand(agent) != nil] as [String: Any]
             } as Any? ?? NSNull(),
             "configured": value.agent?.enabled ?? (ai.keyedProviders.contains(value.id) && value.endpoint != nil && !value.models.isEmpty)]
        }
        func search(_ value: AISearchConfiguration) -> [String: Any] {
            ["id": value.id.uuidString, "name": value.name, "baseURL": value.baseURL,
             "hasKey": ai.keyedSearchProviders.contains(value.id),
             "configured": value.endpoint != nil && ai.keyedSearchProviders.contains(value.id),
             "current": value.id == ai.searchConfiguration?.id]
        }
        return [
            "providers": ai.providers.map(provider),
            "agentTemplates": ACPDiscovery.Preset.allCases.map { preset in
                ["id": preset.rawValue, "name": preset.title]
            },
            "agentTemplate": selectedAgentTemplate?.rawValue ?? "",
            "agentCandidate": agentCandidate.map { candidate in
                ["detected": candidate.detected, "needsAdapter": candidate.needsAdapter,
                 "needsNode": candidate.needsNode, "needsNPM": candidate.needsNPM,
                 "canPrepare": candidate.canPrepare,
                 "install": ACPDiscovery.installInfo(candidate.preset)] as [String: Any]
            } as Any? ?? NSNull(),
            "preparingAgent": preparingAgent,
            "draftProvider": providerDraft.map(provider) as Any? ?? NSNull(),
            "draftSearch": searchDraft.map(search) as Any? ?? NSNull(),
            "types": AIProvider.allCases.map(\.rawValue), "protocols": AIProtocol.allCases.map(\.rawValue),
            "searchCompatibility": Dictionary(uniqueKeysWithValues: AIProtocol.allCases.map { api in
                (api.rawValue, AINativeSearch.allCases.filter { $0.definition(protocol: api) != nil }.map(\.rawValue))
            }),
            "searchModes": AINativeSearch.allCases.map { ["id": $0.rawValue, "title": $0.title] },
            "searchProviders": ai.searchProviders.map(search), "needsReset": ai.needsReset,
            "models": discoveredModels, "discoveryID": discoveryID, "discovering": modelTask != nil,
            "capabilityRequest": capabilityRequest, "capabilityModel": capabilityModel,
            "checkingCapability": capabilityTask != nil, "capabilityNote": capabilityNote,
            "directory": ai.conversationDirectory?.path ?? ""
        ]
    }

    private func selectAgentTemplate(_ preset: ACPDiscovery.Preset) {
        clearAgentTemplate()
        selectedAgentTemplate = preset
        agentScan = Task { [weak self] in
            let candidate = await Task.detached(priority: .utility) { ACPDiscovery.scan(preset) }.value
            guard let self, !Task.isCancelled else { return }
            self.agentScan = nil
            self.agentCandidate = candidate
            self.update()
        }
    }

    private func clearAgentTemplate() {
        agentScan?.cancel(); agentScan = nil
        selectedAgentTemplate = nil; agentCandidate = nil
    }

    func refreshAgentLogin() {
        guard SettingsRoute(web?.url) == .ai, let ai = store?.ai else { return }
        for provider in ai.providers where ai.agentSetupState(provider.id).needsLogin {
            ai.retryAgentSetup(provider.id)
        }
        guard agentLoginRefresh == nil else { return }
        let configs = ai.providers.compactMap { provider -> (UUID, ACPConfiguration, [String: String])? in
            guard let agent = provider.agent, agent.preset == .claude, agent.enabled,
                  let env = try? ai.agentLaunchEnvironment(agent, providerID: provider.id) else { return nil }
            return (provider.id, agent, env)
        }
        guard !configs.isEmpty else { return }
        agentLoginRefresh = Task { [weak self] in
            let statuses = await Task.detached(priority: .utility) {
                configs.compactMap { id, agent, env in
                    ACPDiscovery.claudeNeedsLogin(agent, environment: env).map { (id, agent, $0) }
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.agentLoginRefresh = nil
            for (id, agent, required) in statuses { self.claudeLogin[id] = (agent, required) }
            self.update()
        }
    }

    func aiAction(_ action: String, body: [String: Any], store: Store) throws {
        let ai = store.ai
        let id = (body["id"] as? String).flatMap(UUID.init(uuidString:))
        let key = (body["key"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.utf8.count <= 16384, !key.contains("\n"), !key.contains("\r") else {
            throw PerchError("密钥过长或包含换行。")
        }
        switch action {
        case "selectAgentTemplate":
            guard !ai.needsReset, !preparingAgent,
                  let raw = body["preset"] as? String, let preset = ACPDiscovery.Preset(rawValue: raw) else { return }
            selectAgentTemplate(preset)
        case "cancelAgentTemplate":
            if !preparingAgent { clearAgentTemplate() }
        case "useDetectedAgent":
            guard !ai.needsReset, !preparingAgent, let preset = selectedAgentTemplate,
                  body["preset"] as? String == preset.rawValue, let candidate = agentCandidate,
                  candidate.canPrepare, !candidate.needsNode, !candidate.needsNPM else { return }
            preparingAgent = true
            Task { [weak self] in
                guard let self else { return }
                defer { self.preparingAgent = false; self.update() }
                do {
                    let launch = try await Task.detached(priority: .utility) { try ACPDiscovery.prepare(candidate) }.value
                    var provider = ai.newAgentConfiguration()
                    provider.name = preset.title; provider.agent = launch
                    let names = Set(ai.providers.map { $0.name.lowercased() })
                    var suffix = 2
                    while names.contains(provider.name.lowercased()) {
                        provider.name = "\(preset.title) \(suffix)"; suffix += 1
                    }
                    self.providerDraft = provider; self.searchDraft = nil
                    self.clearAgentTemplate()
                } catch {
                    self.errors[.ai] = (error as? PerchError)?.message ?? "无法准备 \(preset.title)，请重试。"
                }
            }
        case "retryAgentSetup":
            if let id { ai.retryAgentSetup(id) }
        case "loginAgent":
            guard let id, let agent = ai.providers.first(where: { $0.id == id })?.agent,
                  let command = ACPDiscovery.loginCommand(agent) else { return }
            try openAgentLogin(command, configuration: agent)
        case "addAgent":
            guard !ai.needsReset else { throw PerchError(ai.settingsError ?? "AI 配置无法读取。") }
            guard !preparingAgent else { return }
            clearAgentTemplate()
            providerDraft = ai.newAgentConfiguration(); searchDraft = nil
        case "cancelEdit":
            capabilityTask?.cancel(); capabilityTask = nil
            detectedConfiguration = nil; capabilityRequest = ""; capabilityNote = ""
            discoveredConfiguration = nil
            if providerDraft?.id == id { providerDraft = nil }
            if searchDraft?.id == id { searchDraft = nil }
            if discoveryID == id?.uuidString {
                modelTask?.cancel(); modelTask = nil; discoveredModels = []; discoveryID = ""
            }
        case "agentEditorOpened":
            if let web, let tab = store.visibleTabID(for: web), let id,
               store.pendingAgentSettings[tab]?.provider == id {
                store.pendingAgentSettings.removeValue(forKey: tab)
            }
        case "saveAgent":
            guard let id, var config = ai.providers.first(where: { $0.id == id }) ?? providerDraft.flatMap({ $0.id == id ? $0 : nil }),
                  var agent = config.agent,
                  let name = body["name"] as? String, name.count <= 256,
                  let executable = body["executable"] as? String, let directory = body["directory"] as? String,
                  let raw = body["arguments"] as? String, raw.utf8.count <= 32768,
                  let arguments = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String],
                  let enabled = body["enabled"] as? Bool,
                  let type = body["type"] as? String, type == "custom" || ACPDiscovery.Preset(rawValue: type) != nil,
                  let rows = body["environment"] as? [[String: Any]], rows.count <= 32 else {
                throw PerchError("请检查 Agent 字段；参数需为 JSON 字符串数组，最多可添加 32 个环境变量。")
            }
            let edits = try rows.map { row in
                guard let name = row["name"] as? String, let value = row["value"] as? String,
                      let secret = row["secret"] as? Bool else { throw PerchError("Agent 环境变量无效。") }
                return ACPConfiguration.EnvironmentEdit(name: name, value: value, secret: secret)
            }
            config.name = name
            let unchangedLegacyType = providerDraft?.id != id && agent.preset == nil && agent.customType == nil &&
                type == (agent.iconPreset.isEmpty ? "custom" : agent.iconPreset) &&
                agent.executable == executable && agent.arguments == arguments
            if !unchangedLegacyType {
                agent.preset = ACPDiscovery.Preset(rawValue: type)
                agent.customType = type == "custom" ? true : nil
            }
            agent.executable = executable; agent.arguments = arguments; agent.directory = directory; agent.enabled = enabled
            config.agent = agent
            try ai.saveAgent(config, environment: edits)
            if providerDraft?.id == id { providerDraft = nil }
            if agent.preset == .claude { refreshAgentLogin() }
        case "addProvider":
            guard let raw = body["kind"] as? String, let type = AIProvider(rawValue: raw), !ai.needsReset else {
                throw PerchError("无法创建供应商草稿。")
            }
            providerDraft = ai.newProviderConfiguration(type); searchDraft = nil
        case "deleteProvider", "removeKey":
            guard let id, ai.providers.contains(where: { $0.id == id }) else { return }
            if action == "deleteProvider" { ai.deleteProvider(id) }
            else { ai.select(id); ai.removeKey() }
        case "cancelCapability":
            capabilityTask?.cancel(); capabilityTask = nil
            capabilityRequest = ""; capabilityNote = ""
        case "saveProvider", "models", "detectCapability":
            guard let id, var config = ai.providers.first(where: { $0.id == id }) ?? providerDraft.flatMap({ $0.id == id ? $0 : nil }),
                  config.agent == nil,
                  let name = body["name"] as? String, name.count <= 256,
                  let providerID = body["providerID"] as? String, providerID.count <= 64,
                  let url = body["baseURL"] as? String, url.count <= 4096,
                  let rawProtocol = body["protocol"] as? String, let apiProtocol = AIProtocol(rawValue: rawProtocol),
                  let rawSearch = body["search"] as? String, let search = AINativeSearch(rawValue: rawSearch),
                  let models = body["models"] as? [String], models.count <= 2048,
                  models.allSatisfy({ !$0.isEmpty && $0.count <= 512 }) else { throw PerchError("请检查供应商字段和模型名称的长度。") }
            config.name = name; config.providerID = providerID; config.baseURL = url
            config.apiProtocol = apiProtocol
            config.automaticProtocol = body["automaticProtocol"] as? Bool ?? config.automaticProtocol
            config.automaticSearch = body["automaticSearch"] as? Bool ?? config.automaticSearch
            config.nativeSearch = search.definition(protocol: apiProtocol) == nil ? .none : search
            var seen = Set<String>()
            config.models = models.filter { seen.insert($0).inserted }
            let discoveredSelections = Set(body["discoveredModelSelections"] as? [String] ?? config.discoveredModelSelections)
            config.discoveredModelSelections = config.models.filter { discoveredSelections.contains($0) }
            if !config.models.contains(config.model) { config.model = config.models.first ?? "" }
            if let detected = detectedConfiguration, detected.id == id,
               detected.capabilityConnection == config.capabilityConnection {
                config.capabilities.merge(detected.capabilities) { _, new in new }
            }
            if let discovered = discoveredConfiguration, discovered.capabilityConnection == config.capabilityConnection,
               body["removeKey"] as? Bool != true || !key.isEmpty,
               let credential = try? ai.credential(for: config, supplied: key),
               discoveredCredential == AIModelCapability.credentialID(credential) {
                config.reasoningOptions = discovered.reasoningOptions
            } else if let previous = ai.providers.first(where: { $0.id == id }),
                      previous.capabilityConnection != config.capabilityConnection || !key.isEmpty || body["removeKey"] as? Bool == true {
                config.reasoningOptions = [:]
            }
            if action == "saveProvider" {
                guard ai.save(config, key: key, removeKey: body["removeKey"] as? Bool == true) else { throw PerchError(ai.settingsError ?? "无法保存模型供应商。") }
                if providerDraft?.id == id { providerDraft = nil }
            } else if action == "detectCapability" {
                guard let model = body["model"] as? String, config.models.contains(model),
                      let request = body["probeRequest"] as? String, request.count <= 64,
                      body["removeKey"] as? Bool != true || !key.isEmpty else {
                    throw PerchError("请选择一个模型并提供密钥后检测。")
                }
                let credential = try ai.credential(for: config, supplied: key)
                capabilityTask?.cancel()
                capabilityRequest = request; capabilityModel = model; capabilityNote = ""
                capabilityTask = Task { @MainActor [weak self] in
                    do {
                        let result = try await AICapabilityProbe.detect(config, model: model, key: credential)
                        guard !Task.isCancelled, self?.capabilityRequest == request else { return }
                        var detected = config
                        detected.capabilities[model] = result
                        self?.detectedConfiguration = detected
                        self?.capabilityNote = result.summary
                    } catch {
                        guard !Task.isCancelled, self?.capabilityRequest == request else { return }
                        self?.capabilityNote = "未完成检测：" + error.localizedDescription
                    }
                    self?.capabilityTask = nil; self?.update()
                }
            } else {
                guard body["removeKey"] as? Bool != true || !key.isEmpty else { throw PerchError("请先输入密钥。") }
                let credential = try ai.credential(for: config, supplied: key)
                modelTask?.cancel()
                discoveredModels = []; discoveryID = id.uuidString
                modelTask = Task { @MainActor [weak self] in
                    do {
                        let names = try await ai.models(for: config, key: credential, updateCapabilities: false) { options in
                            guard !Task.isCancelled else { return }
                            var discovered = config; discovered.reasoningOptions = options
                            self?.discoveredConfiguration = discovered
                            self?.discoveredCredential = AIModelCapability.credentialID(credential)
                        }
                        guard !Task.isCancelled else { return }
                        self?.discoveredModels = names
                    } catch {
                        guard !Task.isCancelled else { return }
                        self?.errors[.ai] = error.localizedDescription
                    }
                    self?.modelTask = nil; self?.update()
                }
            }
        case "addSearch":
            guard ai.canRestoreSettings else { throw PerchError(ai.searchSettingsError ?? ai.settingsError ?? "搜索配置无法读取。") }
            searchDraft = ai.newSearchConfiguration(); providerDraft = nil
        case "selectSearch":
            guard let id else { return }
            ai.selectSearch(id)
        case "saveSearch":
            guard let id, var config = ai.searchProviders.first(where: { $0.id == id }) ?? searchDraft.flatMap({ $0.id == id ? $0 : nil }),
                  let name = body["name"] as? String, name.count <= 256,
                  let url = body["baseURL"] as? String, url.count <= 4096 else { throw PerchError("请检查搜索供应商名称和 API 地址的长度。") }
            config.name = name; config.baseURL = url
            guard ai.saveSearch(config, key: key, removeKey: body["removeKey"] as? Bool == true) else { throw PerchError(ai.searchSettingsError ?? "无法保存搜索供应商。") }
            if searchDraft?.id == id { searchDraft = nil }
        case "removeSearchKey", "deleteSearch":
            guard let id, ai.searchProviders.contains(where: { $0.id == id }) else { return }
            if action == "removeSearchKey" { ai.removeSearchKey(id) }
            else { ai.deleteSearch(id) }
        case "reset": if ai.needsReset { ai.resetConfiguration() }
        case "directory":
            guard let directory = ai.conversationDirectory else { return }
            ai.saveConversations()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard NSWorkspace.shared.open(directory) else { throw PerchError("无法打开存储文件夹。") }
        default: return
        }
        if !["models", "detectCapability", "cancelCapability", "addAgent", "addProvider", "addSearch", "cancelEdit",
             "selectAgentTemplate", "cancelAgentTemplate", "useDetectedAgent"].contains(action),
           let message = action.contains("Search") ? ai.searchSettingsError : ai.settingsError {
            throw PerchError(message)
        }
    }

    private func openAgentLogin(_ command: [String], configuration: ACPConfiguration) throws {
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("Perch Agent Login \(UUID()).command")
        let path = ACPDiscovery.launchEnvironment(URL(fileURLWithPath: configuration.executable))["PATH"] ?? "/usr/bin:/bin"
        let exports = (configuration.environment ?? [:]).sorted { $0.key < $1.key }.compactMap { name, entry in
            entry.value.map { "export " + quote("\(name)=\($0)") }
        }.joined(separator: "\n")
        let contents = """
        #!/bin/sh
        /bin/rm -f -- "$0"
        export PATH=\(quote(path))
        \(exports)
        cd -- \(quote(configuration.directory)) || exit 1
        exec \(command.map(quote).joined(separator: " "))
        """
        try Data((contents + "\n").utf8).write(to: script, options: .withoutOverwriting)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            guard NSWorkspace.shared.open(script) else { throw PerchError("无法打开终端登录。") }
        } catch {
            try? FileManager.default.removeItem(at: script)
            throw error
        }
    }

    func bookmarkState(_ store: Store) -> [String: Any] {
        func site(_ item: Site) -> [String: String] {
            ["id": item.id.uuidString, "title": item.title, "address": item.address,
             "folder": item.folderID?.uuidString ?? "", "home": item.showOnHome == false ? "false" : "true"]
        }
        func imported(_ items: [BookmarkNode]) -> [[String: Any]] {
            items.map { node in
                var result: [String: Any] = ["id": node.id.uuidString, "title": node.title]
                if let address = node.address { result["address"] = address }
                else { result["children"] = imported(node.children ?? []) }
                return result
            }
        }
        return [
            "folderIcons": ["closed": DirectoryIcon.svgPath(expanded: false), "open": DirectoryIcon.svgPath(expanded: true)],
            "sites": store.sites.map(site),
            "folders": store.bookmarkFolders.map {
                ["id": $0.id.uuidString, "title": $0.title, "path": store.bookmarkFolderPath($0.id),
                 "parent": $0.parentID?.uuidString ?? ""]
            },
            "imported": store.importedBookmarks.mapValues(imported),
            "groups": store.tabGroups.map { group in
                ["id": group.id.uuidString, "name": group.name, "color": group.color.rawValue, "hidden": group.hidden,
                 "tabs": store.tabs(inGroup: group.id).map {
                    ["id": $0.id.uuidString, "title": $0.displayTitle, "address": $0.address]
                 }] as [String: Any]
            },
            "colors": TabGroupColor.allCases.map { color in
                ["id": color.rawValue, "name": color.name,
                 "color": "rgb(\(Int(color.color.redComponent * 255)),\(Int(color.color.greenComponent * 255)),\(Int(color.color.blueComponent * 255)))"]
            },
            "scope": store.settingsBookmarkScope
        ]
    }

    func bookmarkAction(_ action: String, body: [String: Any], store: Store) throws {
        func uuid(_ key: String) -> UUID? { (body[key] as? String).flatMap(UUID.init(uuidString:)) }
        let id = uuid("id"), folder = uuid("folder")
        let ids = Set((body["ids"] as? [String] ?? []).prefix(10000).compactMap(UUID.init(uuidString:)))
        let title = String((body["title"] as? String ?? "").prefix(80))
        let address = String((body["address"] as? String ?? "").prefix(8192))
        switch action {
        case "scope":
            guard let scope = body["scope"] as? String,
                  scope == "root" || scope == "all" ||
                    store.bookmarkFolders.contains(where: { scope == "folder:" + $0.id.uuidString }) ||
                    store.tabGroups.contains(where: { scope == "group:" + $0.id.uuidString }) ||
                    store.importedBookmarks.keys.contains(where: { scope == "imported:" + $0 }) else { return }
            store.settingsBookmarkScope = scope
        case "save":
            if let id {
                guard let item = store.sites.first(where: { $0.id == id }) else { return }
                _ = store.edit(item, title: title, address: address, folderID: folder, showOnHome: body["home"] as? Bool)
            } else {
                _ = store.add(title: title, address: address, folderID: folder, showOnHome: body["home"] as? Bool)
            }
        case "folder":
            if let id {
                guard var item = store.bookmarkFolders.first(where: { $0.id == id }) else { return }
                item.title = title; item.parentID = folder
                _ = store.saveBookmarkFolder(item)
            } else { _ = store.saveBookmarkFolder(BookmarkFolder(title: title, parentID: folder)) }
        case "move": _ = store.moveBookmarkItems(ids, to: folder)
        case "reorder": _ = store.reorderBookmarkSites((body["ids"] as? [String] ?? []).prefix(10000).compactMap(UUID.init(uuidString:)))
        case "delete": _ = store.deleteBookmarkItems(ids)
        case "copy": store.copyBookmarkItems(ids, to: .general)
        case "cut": store.cutBookmarkItems(ids, to: .general)
        case "paste": _ = store.pasteBookmarks(from: .general, to: folder)
        case "home": if let id { store.toggleBookmarkHome(id) }
        case "open":
            store.openBookmarks(store.bookmarkSelectionPayload(ids).sites, after: web.flatMap { store.visibleTabID(for: $0) })
        case "preview", "copyAddress":
            let items = store.sites + store.importedBookmarks.values.flatMap { $0.flatMap(\.sites) }
            guard let id, let item = items.first(where: { $0.id == id }) else { return }
            if action == "copyAddress" { copyAddress(item.address) }
            else if let web, let window = web.window, let tabID = store.visibleTabID(for: web) {
                store.bookmarkEditor.preview(item, store: store, parent: window, tabID: tabID)
            }
        case "openGroup": if let id { store.openTabGroup(id, tabID: uuid("tab")) }
        case "editGroup":
            if let id, let raw = body["color"] as? String, let color = TabGroupColor(rawValue: raw) {
                store.editTabGroup(id, name: title, color: color)
            }
        case "hideGroup": if let id { store.hideTabGroup(id) }
        case "dissolveGroup": if let id { store.ungroup(id) }
        case "deleteGroup": if let id { store.deleteTabGroup(id) }
        default: return
        }
        if let notice = store.notice { store.notice = nil; throw PerchError(notice) }
    }

    func passwordAction(_ action: String, body: [String: Any], store: Store) throws {
        let vault = store.passwords
        let id = (body["id"] as? String).flatMap(UUID.init(uuidString:))
        let entry = id.flatMap { id in vault.entries.first { $0.id == id } }
        switch action {
        case "unlock": try vault.load(allowInteraction: true)
        case "initialize": try vault.initializeWithoutLegacyAuthorization()
        case "save":
            guard let secret = body["secret"] as? String, !secret.isEmpty, secret.utf8.count <= 16384 else { return }
            let origin = entry?.origin ?? body["origin"] as? String ?? ""
            let user = entry?.username ?? body["username"] as? String ?? ""
            guard (id == nil || entry != nil), origin.count <= 4096, user.count <= 1024 else { return }
            if let entry {
                authenticatedPassword(entry, store: store) {
                    _ = try vault.save([SavedPassword(id: entry.id, origin: origin, username: user, password: secret)])
                }
            } else { _ = try vault.save([SavedPassword(id: UUID(), origin: origin, username: user, password: secret)]) }
        case "delete": if let entry { try vault.delete(entry.id) }
        case "reveal", "copy":
            guard let entry else { return }
            authenticatedPassword(entry, store: store) { [weak self] in
                if action == "copy" {
                    copyAddress(entry.password)
                    let change = NSPasteboard.general.changeCount
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 30_000_000_000)
                        if NSPasteboard.general.changeCount == change { NSPasteboard.general.clearContents() }
                    }
                } else if let window = self?.web?.window { self?.revealPassword(entry.password, origin: entry.origin, in: window) }
            }
        default: return
        }
    }

    private func authenticatedPassword(_ entry: SavedPassword, store: Store, action: @escaping () throws -> Void) {
        Task { @MainActor [weak self, weak store] in
            do {
                try await PasswordVault.authenticate()
                guard let self, let store, let web = self.web, web.window != nil,
                      SettingsRoute(web.url) == .passwords, store.visibleTabID(for: web) != nil,
                      store.passwords.entries.contains(entry) else { return }
                try action()
            } catch { self?.error = error.localizedDescription }
            self?.update()
        }
    }
}
