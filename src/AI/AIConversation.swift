import Foundation

struct AIPageReference: Codable, Identifiable, Equatable {
    var id = UUID()
    let title: String
    let url: URL?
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
    func content(question: String) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        if let page {
            let url = page.url.flatMap(AIController.pageURL)?.absoluteString ?? ""
            let source = url.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            return "用户选中了网页中的以下片段，作为本次问题的讨论对象：\n<quoted_webpage url=\"\(source)\">\n\(escaped)\n</quoted_webpage>\n\n用户本次问题：\(question)"
        }
        return "用户选中了先前助手回复的以下片段，作为本次问题的讨论对象：\n<quoted_response message_id=\"\(messageID?.uuidString ?? "")\">\n\(escaped)\n</quoted_response>\n\n用户本次问题：\(question)"
    }
}

struct AIMessage: Identifiable, Codable {
    var id = UUID()
    let role: String
    var text: String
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

    var displayedResearchTasks: [AIResearchTaskSummary] {
        if let researchTasks { return researchTasks }
        // Earlier builds recorded only the tool result on completed turns.
        for round in toolRounds ?? [] {
            for (call, result) in zip(round.calls, round.results) where ["delegate_tasks", "delegate_research"].contains(call.name) {
                if let tasks = try? JSONDecoder().decode([AIResearchTaskSummary].self, from: Data(result.utf8)) {
                    return tasks
                }
            }
        }
        return []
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
    // Cached only for the live connection; the Agent owns persisted selections.
    var agentOptions: [ACPConfigOption] = []
    var title: String { summaryTitle ?? String(messages.first?.text.prefix(20) ?? "新对话") }
    // A request cannot resume after the application exits.
    enum CodingKeys: String, CodingKey { case id, updated, userActivity, messages, error, origin, summaryTitle, titleAttempted, isArchived, isPinned, webPageURLs, pageReferences, readingPosition, searchChoice, searchEnabled, providerID, model, reasoningEffort, agentBinding, agentDirectory, acpChildren }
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
    var markdown: String {
        var sections = ["# " + (title.isEmpty ? "附件对话" : title).replacingOccurrences(of: "\n", with: " ")]
        for message in messages {
            sections.append("## " + (message.role == "user" ? "你" : message.providerName ?? "AI"))
            if let reasoning = message.reasoning, !reasoning.isEmpty { sections.append("### 思考过程\n\n" + reasoning) }
            sections.append(message.text)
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
                if file.isImage, let mime = file.mime {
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

struct AIConversationArchive: Codable {
    var conversations: [UUID: AISession]
    var tabs: [UUID: UUID]
    var drafts: [UUID: AIChatDraft]?
    var newChatOwners: [UUID: UUID]?
    var newChatModel: AIModelSelection?
    var modelReasoningEfforts: [UUID: [String: String]]?
    var directoryPreferences: [AIDirectoryPreference]?
    var historySectionOrder: [String]?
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
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        for session in conversations.values.sorted(by: {
            $0.updated == $1.updated ? $0.id.uuidString < $1.id.uuidString : $0.updated < $1.updated
        }) where !session.messages.isEmpty {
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
