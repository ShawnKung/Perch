import Foundation

struct AIPageReference: Codable, Identifiable, Equatable {
    var id = UUID()
    let title: String
    let url: URL?
    var documentToken: String? = nil

    @MainActor func matches(_ browser: Browser) -> Bool {
        guard let documentToken, let url else { return false }
        return browser.pageFrames.mainToken == documentToken && browser.webView.url.flatMap(AIController.pageURL) == url
    }
}

struct AIQuote: Codable, Equatable {
    struct SourceRange: Codable, Equatable {
        let start: Int
        let end: Int
    }
    let messageID: UUID?
    let text: String
    var page: AIPageReference? = nil
    var sourceRange: SourceRange? = nil
    var label: String { page == nil ? "引用的回答" : "引用的网页文字" }
    var valid: Bool {
        (messageID != nil || page?.url.flatMap(AIController.pageURL) != nil) &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= 12000
    }
    func content(question: String?) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let suffix = question.map { "\n\n用户本次问题：\($0)" } ?? ""
        if let page {
            let url = page.url.flatMap(AIController.pageURL)?.absoluteString ?? ""
            let source = url.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            return "用户选中了网页中的以下片段，作为本次问题的讨论对象：\n<quoted_webpage url=\"\(source)\">\n\(escaped)\n</quoted_webpage>\(suffix)"
        }
        return "用户选中了先前助手回复的以下片段，作为本次问题的讨论对象：\n<quoted_response message_id=\"\(messageID?.uuidString ?? "")\">\n\(escaped)\n</quoted_response>\(suffix)"
    }
}

enum AIGoalPhase: String, Codable {
    case active
    case paused
    case blocked
    case complete
}

struct AIGoal: Codable, Equatable {
    var text: String
    var phase: AIGoalPhase = .active
    var rounds: Int = 0
    var id: UUID?
    var detail: String?
    var messageID: UUID?

    static let roundLimit = 8
    static let reportingInstructions = """
    本轮由用户的目标任务启动。完成本轮工作后，在最终回答的最后一行单独写状态：<goal-status>complete</goal-status> 表示目标已经验证完成；<goal-status>continue</goal-status> 表示还有明确、可执行的下一步；<goal-status>blocked</goal-status> 表示需要用户输入或无法继续。受阻时在正文说明原因。只选一个状态。
    """

    static func status(in text: String) -> (status: String, body: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for status in ["complete", "continue", "blocked"] {
            let marker = "<goal-status>\(status)</goal-status>"
            guard trimmed == marker || trimmed.hasSuffix("\n" + marker) else { continue }
            return (status, String(trimmed.dropLast(marker.count)).trimmingCharacters(in: .newlines))
        }
        return nil
    }
}

struct AIMessage: Identifiable, Codable {
    var id = UUID()
    let role: String
    var text: String
    /// Slash command echoed in the transcript (e.g. "goal"); command messages are visible history, not model input.
    var command: String?
    var goalPrompt: Bool?
    var acpRewindPoint: ACPRewindPoint?
    var tableWidths: [String: [Double]]?
    var quote: AIQuote?
    var source: String?
    var sourceURL: URL?
    var providerName: String?
    var attachments: [AIAttachment] = []
    var sentContent: String?
    var references: [AIPageReference] = []
    var toolRounds: [AIPageToolRound]?
    var responseText: String?
    var reasoning: String?
    var researchTasks: [AIResearchTaskSummary]?
    var searchSources: [AISearchSource]?
    var searchStatus: String?
    var usage: [Data]?
    var searchEvents: [Data]?
    var generatedFiles: [AIGeneratedFile]?
    var clarification: AIClarification?
    var followups: [String]?
    var timestamp: Date?
    var agentTools: [AIAgentTool]?
    var agentPlan: [AIAgentPlanEntry]?
    var agentNotice: String?
    var agentStopReason: String?
    var agentBlocks: [AIAgentBlock]?
    var acpMessageID: String?
    var acpDirected: ACPSessionMessage?

    var isVisibleInTranscript: Bool {
        goalPrompt != true || !attachments.isEmpty || !references.isEmpty || source != nil || quote != nil
    }

    var displayedResearchTasks: [AIResearchTaskSummary] {
        if let researchTasks { return researchTasks }
        // Earlier builds recorded only the tool result on completed turns.
        var summaries: [AIResearchTaskSummary] = []
        for round in toolRounds ?? [] {
            for (call, result) in zip(round.calls, round.results) where ["delegate_tasks", "delegate_research"].contains(call.name) {
                if let tasks = try? JSONDecoder().decode([AIResearchTaskSummary].self, from: Data(result.utf8)) {
                    summaries.append(contentsOf: tasks)
                }
            }
        }
        return summaries
    }
}

struct AIResearchTaskSummary: Codable {
    let title: String
    var status: String
    var findings: String? = nil
    var events: [AIResearchEvent]? = nil
    var thread: AISubagentThread? = nil
}

struct AISubagentThread: Codable {
    var id = UUID()
    let providerID: UUID
    let model: String
    let effort: String?
    let route: AISearchChoice
    let searchID: UUID?
    var messages: [AIMessage]
    var draft = ""
    var error: String?
    var reading: AIReadingPosition?
    var phase: AIResponsePhase?
    enum CodingKeys: String, CodingKey { case id, providerID, model, effort, route, searchID, messages, draft, error, reading }
}

struct ACPChildSession: Codable, Identifiable {
    var id = UUID()
    let remoteID: String
    let parentID: UUID?
    var title: String?
    var transcriptTitle: String?
    var messages: [AIMessage] = []
    var reading: AIReadingPosition?
    var status: String?
    var canCancel = false
    var phase: AIResponsePhase?
    var modelLabel: String?
    var replyID: UUID?
    var displayTitle: String { title ?? transcriptTitle ?? "子 Agent" }
    enum CodingKeys: String, CodingKey { case id, remoteID, parentID, title, transcriptTitle, messages, reading }
}

struct AIResearchEvent: Codable, Equatable {
    let elapsed: Int
    let title: String
    var detail: String? = nil
}

struct AIPageToolRound: Codable {
    let calls: [AIPageToolCall]
    let results: [String]
    let text: String
    let apiProtocol: AIProtocol
    let output: Data
    var toolReasoning: String? = nil

    func append(to messages: inout [[String: Any]], protocol target: AIProtocol) throws {
        var stream = AIPageToolStream()
        // Repair the duplicated metadata saved by older clients without rewriting conversation files.
        let replayCalls = calls.map { call -> AIPageToolCall in
            guard apiProtocol == .openAI, call.name == "get_page_htmlget_page_html" else { return call }
            var repaired = call
            repaired.name = "get_page_html"
            let half = String(call.id.prefix(call.id.count / 2))
            if !half.isEmpty && call.id == half + half { repaired.id = half }
            return repaired
        }
        stream.calls = Dictionary(uniqueKeysWithValues: replayCalls.enumerated().map { ($0.offset, $0.element) })
        if target == apiProtocol {
            stream.toolReasoning = toolReasoning
            let items = try JSONSerialization.jsonObject(with: output) as? [[String: Any]] ?? []
            stream.output = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.offset, $0.element) })
            if target == .anthropic {
                stream.calls = Dictionary(uniqueKeysWithValues: calls.enumerated().map { index, call in
                    (items.firstIndex(where: { $0["id"] as? String == call.id }) ?? index, call)
                })
            }
        } else if target == .anthropic && !text.isEmpty {
            stream.output[calls.count] = ["type": "text", "text": text]
        }
        if target == .responses && stream.output.isEmpty {
            for (index, call) in replayCalls.enumerated() {
                stream.output[index] = ["type": "function_call", "call_id": call.id, "name": call.name, "arguments": call.arguments]
            }
            if !text.isEmpty {
                stream.output[calls.count] = ["type": "message", "role": "assistant",
                    "content": [["type": "output_text", "text": text]]]
            }
        }
        try stream.appendResults(results, text: text, to: &messages, protocol: target)
    }
}

enum AIConversationOrigin: String, Codable, CaseIterable {
    case chat, web
    var title: String { self == .web ? "网页对话" : "Chat" }
}

struct AIReadingPosition: Codable, Equatable {
    let messageID: UUID
    let offset: Double
}

enum AIResponsePhase: String {
    case waiting, creatingFile, fileReady, thinking, answering, tools
    var title: String {
        switch self {
        case .waiting: return "等待响应…"
        case .creatingFile: return "正在生成文件…"
        case .fileReady: return "文件已生成，等待后续回复…"
        case .thinking: return "正在思考…"
        case .answering: return "正在生成…"
        case .tools: return "正在处理工具…"
        }
    }
}

struct AISession: Codable, Identifiable {
    var id = UUID()
    var updated = Date()
    var userActivity: Date?
    var messages: [AIMessage] = []
    var requestID: UUID?
    var phase: AIResponsePhase?
    var error: String?
    var origin: AIConversationOrigin?
    var summaryTitle: String?
    var titleAttempted: Bool?
    var isArchived: Bool?
    var isPinned: Bool?
    var webPageURLs: [URL]?
    var pageReferences: [AIPageReference]?
    var readingPosition: AIReadingPosition?
    var searchChoice: AISearchChoice?
    var searchEnabled: Bool?
    var providerID: UUID?
    var model: String?
    var reasoningEffort: String?
    var agentBinding: ACPSessionBinding?
    var agentDirectory: String?
    var acpChildren: [ACPChildSession]?
    var migrationSourceID: UUID?
    var migrationNoticeDismissed: Bool?
    var goal: AIGoal?
    // Cached only for the live connection; the Agent owns persisted selections.
    var agentOptions: [ACPConfigOption] = []
    var hasContent: Bool { messages.contains { $0.command == nil } }
    var hasHistory: Bool { !messages.isEmpty }
    var goalMessageID: UUID? {
        guard let goal else { return nil }
        if let id = goal.messageID { return messages.contains { $0.id == id && $0.command == "goal" } ? id : nil }
        return messages.last { $0.command == "goal" && $0.text == "/goal \(goal.text)" }?.id
    }
    var title: String {
        summaryTitle ?? String((messages.first(where: { $0.command == nil })?.text ??
            goal?.text ?? messages.first?.text ?? "新对话").prefix(20))
    }
    var isExecuting: Bool {
        isArchived != true && (requestID != nil || acpChildren?.contains {
            $0.status == "running" || $0.status == "requires_action"
        } == true)
    }
    // A request cannot resume after the application exits.
    enum CodingKeys: String, CodingKey { case id, updated, userActivity, messages, error, origin, summaryTitle, titleAttempted, isArchived, isPinned, webPageURLs, pageReferences, readingPosition, searchChoice, searchEnabled, providerID, model, reasoningEffort, agentBinding, agentDirectory, acpChildren, migrationSourceID, migrationNoticeDismissed, goal }
    mutating func finishActivity(searchStatus: String) {
        phase = nil
        if let index = messages.indices.last, let tasks = messages[index].researchTasks {
            messages[index].researchTasks = tasks.map { task in
                var value = task
                if value.status == "running" {
                    value.status = searchStatus == "搜索已停止" ? "cancelled" : "interrupted"
                }
                return value
            }
        }
        if let index = messages.indices.last, messages[index].agentStopReason == nil,
           let tools = messages[index].agentTools {
            messages[index].agentTools = tools.map { tool in
                var value = tool
                if ["pending", "in_progress"].contains(value.status) { value.status = "cancelled" }
                return value
            }
        }
        if let index = messages.indices.last, messages[index].role == "assistant",
           messages[index].searchStatus == "正在搜索…" {
            messages[index].searchStatus = searchStatus
        }
    }
    var markdown: String { markdown(includeAgentActivity: false) }

    func markdown(includeAgentActivity: Bool, subagentLinks: [UUID: [String]] = [:],
                  unplacedSubagentLinks: [String] = []) -> String {
        func literal(_ value: String) -> String {
            var fence = "```"
            while value.contains(fence) { fence += "`" }
            return "\(fence)text\n\(value)\n\(fence)"
        }
        func index(_ links: [String]) -> String {
            "**子 Agent**\n\n" + links.map { "- " + $0 }.joined(separator: "\n")
        }
        var sections = ["# " + (title.isEmpty ? "附件对话" : title).replacingOccurrences(of: "\n", with: " ")]
        if !unplacedSubagentLinks.isEmpty { sections.append(index(unplacedSubagentLinks)) }
        for message in messages where message.isVisibleInTranscript {
            sections.append("## " + (message.acpDirected?.label ??
                (message.goalPrompt == true ? "目标资料" : message.role == "user" ? "你" : message.providerName ?? "AI")))
            if let reasoning = message.reasoning, !reasoning.isEmpty { sections.append("### 思考过程\n\n" + reasoning) }
            if let links = subagentLinks[message.id] { sections.append(index(links)) }
            if message.goalPrompt != true { sections.append(message.text) }
            if includeAgentActivity {
                for entry in (message.agentBlocks ?? []).compactMap(\.sessionMessage) {
                    sections.append("### \(entry.label ?? "会话间消息")\n\n" + entry.text)
                }
                if let plan = message.agentPlan, !plan.isEmpty {
                    sections.append("### 计划\n\n" + plan.map { "- \($0.content) (\($0.status))" }.joined(separator: "\n"))
                }
                for tool in message.agentTools ?? [] {
                    sections.append("### 工具：\(tool.title)")
                    if let input = tool.input, !input.isEmpty { sections.append("输入：\n\n" + literal(input)) }
                    if let detail = tool.detail, !detail.isEmpty { sections.append("结果：\n\n" + literal(detail)) }
                }
            }
            sections.append(contentsOf: (message.generatedFiles ?? []).map(\.markdown))
            if let clarification = message.clarification {
                for (index, question) in clarification.questions.enumerated() {
                    sections.append(question.label + "\n" + question.options.map { "- " + $0 }.joined(separator: "\n"))
                    if let answers = clarification.answers, answers.indices.contains(index) { sections.append("回答：" + answers[index]) }
                }
            }
            if let followups = message.followups { sections.append("可选追问：\n" + followups.map { "- " + $0 }.joined(separator: "\n")) }
            for source in message.searchSources ?? [] {
                let title = source.title.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
                sections.append("搜索来源：[\(title)](<\(source.url.absoluteString)>)")
            }
            if let quote = message.quote {
                sections.append(quote.label + "：\n" + quote.text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n"))
            }
            for reference in message.references {
                let title = reference.title.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
                sections.append(reference.url.map { "引用：[\(title)](<\($0.absoluteString)>)" } ?? "引用：\(title)")
            }
            if message.references.isEmpty, let source = message.source {
                sections.append(message.sourceURL.map { "引用：\(source)（<\($0.absoluteString)>）" } ?? "引用：\(source)")
            }
            for file in message.attachments {
                if file.contentUnavailable {
                    sections.append("附件不可用：\(file.name)")
                } else if file.isImage, let mime = file.mime {
                    sections.append("附件：\(file.name)\n\n![图片附件](data:\(mime);base64,\(file.data.base64EncodedString()))")
                } else if let text = file.text {
                    var fence = "```"
                    while text.contains(fence) { fence += "`" }
                    sections.append("附件：\(file.name)\n\n\(fence)text\n\(text)\n\(fence)")
                }
            }
        }
        return sections.joined(separator: "\n\n") + "\n"
    }
}

struct AIConversationMarkdownExport {
    private struct Child {
        let session: AISession
        let parent: UUID
    }
    private let session: AISession
    private var children: [Child] = []
    var isDirectory: Bool { !children.isEmpty }
    var name: String {
        let name = session.title.components(separatedBy: CharacterSet(charactersIn: "/:\\")
            .union(.controlCharacters)).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return ["", ".", ".."].contains(name) ? "Chat" : name
    }

    init(_ session: AISession, includeSubagents: Bool) {
        self.session = session
        guard includeSubagents else { return }
        let external = session.acpChildren ?? []
        let rootIsChild = external.contains { $0.id == session.id }
        var seen: Set<UUID> = [session.id]
        func collect(_ value: AISession, includeExternal: Bool, parentID: UUID?) {
            for message in value.messages {
                for task in message.researchTasks ?? [] {
                    guard let thread = task.thread, seen.insert(thread.id).inserted else { continue }
                    let child = AISession(id: thread.id, messages: thread.messages, summaryTitle: task.title)
                    children.append(Child(session: child, parent: value.id))
                    collect(child, includeExternal: false, parentID: nil)
                }
            }
            if includeExternal {
                for item in external where item.parentID == parentID {
                    guard seen.insert(item.id).inserted else { continue }
                    let child = AISession(id: item.id, messages: item.messages, summaryTitle: item.displayTitle)
                    children.append(Child(session: child, parent: value.id))
                    collect(child, includeExternal: true, parentID: item.id)
                }
            }
        }
        collect(session, includeExternal: true, parentID: rootIsChild ? session.id : nil)
    }

    private func link(_ title: String, _ path: String) -> String {
        let label = title.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        return "[\(label)](\(path))"
    }

    private func document(_ session: AISession, childPathPrefix: String, paths: [UUID: String]) -> String {
        let direct = children.filter { $0.parent == session.id }
        var remaining = Dictionary(uniqueKeysWithValues: direct.map {
            ($0.session.id, link($0.session.title, childPathPrefix + paths[$0.session.id]!))
        })
        var inline: [UUID: [String]] = [:]
        for message in session.messages {
            var related = (message.researchTasks ?? []).compactMap { $0.thread?.id }
            related += (message.agentBlocks ?? []).compactMap { $0.sessionMessage?.childID }
            if let id = message.acpDirected?.childID { related.append(id) }
            related += (message.agentTools ?? []).flatMap { $0.childLinks ?? [] }
            let links = related.compactMap { remaining.removeValue(forKey: $0) }
            if !links.isEmpty { inline[message.id] = links }
        }
        // ACP can announce a child without recording a reference in any message.
        return session.markdown(includeAgentActivity: true, subagentLinks: inline,
            unplacedSubagentLinks: direct.compactMap { remaining[$0.session.id] })
    }

    func write(to destination: URL) throws {
        guard isDirectory else {
            try session.markdown.write(to: destination, atomically: true, encoding: .utf8)
            return
        }
        let files = FileManager.default
        let staging = destination.appendingPathComponent(".perch-export-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let folder = staging.appendingPathComponent("subagents", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let paths = Dictionary(uniqueKeysWithValues: children.enumerated().map { ($1.session.id, "\($0 + 1).md") })
        let main = document(session, childPathPrefix: "subagents/", paths: paths)
        try main.write(to: staging.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        for child in children {
            let parentPath = paths[child.parent] ?? "../README.md"
            let text = document(child.session, childPathPrefix: "", paths: paths)
                + "\n" + link("返回上一级", parentPath) + "\n"
            try text.write(to: folder.appendingPathComponent(paths[child.session.id]!), atomically: true, encoding: .utf8)
        }
        for number in 1...10000 {
            let target = destination.appendingPathComponent(number == 1 ? name : "\(name) (\(number))", isDirectory: true)
            do {
                try files.moveItem(at: staging, to: target)
                return
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {}
        }
        throw PerchError("同名导出目录过多，请选择其他位置。")
    }
}

struct AIConversationArchive: Codable, @unchecked Sendable {
    var conversations: [UUID: AISession]
    var tabs: [UUID: UUID]
    var drafts: [UUID: AIChatDraft]?
    var newChatOwners: [UUID: UUID]?
    var newChatModel: AIModelSelection?
    var modelReasoningEfforts: [UUID: [String: String]]?
    var directoryPreferences: [AIDirectoryPreference]?
    var historySectionOrder: [String]?
    var removedAgents: [UUID: AIConfiguration]?
    var queuedMessages: [UUID: [AIQueuedMessage]]?
}

struct AIQueuedMessage: Codable, Identifiable {
    var id = UUID()
    let sessionID: UUID
    var question: String
    let quote: AIQuote?
    let attachments: [AIAttachment]
    var hasPageReferences: Bool
    let origin: AIConversationOrigin
    let sidebarURL: URL?
    let configuration: AIConfiguration
    let model: String
    let reasoningEffort: String?
    let searchChoice: AISearchChoice
    let searchConfiguration: AISearchConfiguration?
}

struct AIDirectoryPreference: Codable, Equatable {
    let providerID: UUID
    let path: String?
    var pinned = false
    var hidden = false
    var group: AIHistoryGroup { .directory(providerID, path) }
}

struct AIModelSelection: Codable {
    var providerID: UUID
    var model: String
    var reasoningEffort: String?
}

extension AIConversationArchive {
    // Changing an executor used to clone a conversation without generating new
    // message identities. Legitimate forks generate fresh message IDs instead.
    func repairingModelSwitchCopies() throws -> (archive: AIConversationArchive, removed: Int) {
        var result = self, canonical: [String: [(UUID, Data)]] = [:], redirects: [UUID: UUID] = [:]
        let queuedSessions = Set(queuedMessages?.values.flatMap { $0.map(\.sessionID) } ?? [])
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        for session in conversations.values.sorted(by: {
            $0.updated == $1.updated ? $0.id.uuidString < $1.id.uuidString : $0.updated < $1.updated
        }) where !session.messages.isEmpty && !queuedSessions.contains(session.id) {
            let key = session.messages.map { $0.id.uuidString }.joined(separator: ",")
            var identity = session
            identity.id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!; identity.updated = Date(timeIntervalSince1970: 0)
            identity.providerID = nil; identity.model = nil; identity.reasoningEffort = nil
            identity.agentBinding = nil; identity.readingPosition = nil
            let data = try encoder.encode(identity)
            if let previous = canonical[key]?.first(where: { $0.1 == data }) {
                redirects[session.id] = previous.0
            } else { canonical[key, default: []].append((session.id, data)) }
        }
        for id in redirects.keys { result.conversations.removeValue(forKey: id) }
        for (owner, id) in tabs {
            if let destination = redirects[id] { result.tabs[owner] = destination }
        }
        return (result, redirects.count)
    }
}

struct AIChatDraft: Codable {
    var session: AISession?
    var text: String
    var files: [AIAttachment]
    var references: [UUID]
    var closedReferences: [AIPageReference]
    var quote: AIQuote?
}

// Never forward a bearer token through an endpoint redirect.
final class AIRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
