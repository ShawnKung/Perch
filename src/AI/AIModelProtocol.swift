import Foundation

struct AIPageToolCall: Codable {
    var id = ""
    var name = ""
    var arguments = ""
}

struct AIPageToolStream {
    var calls: [Int: AIPageToolCall] = [:]
    var output: [Int: [String: Any]] = [:]
    var sources: [AISearchSource] = []
    var searched = false
    var usage: [String: Any] = [:]
    var serverArguments: [Int: String] = [:]
    var searchEvent: Data?
    var searchQueries: [String] = []
    var toolReasoning: String?
    mutating func consume(_ event: String, protocol apiProtocol: AIProtocol) throws {
        searchEvent = nil
        searchQueries.removeAll(keepingCapacity: true)
        guard let data = event.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let collected = AISearchSource.collect(json)
        searchEvent = try AISearchEvent.data(json, sources: collected)
        for source in collected {
            if let index = sources.firstIndex(where: { $0.url == source.url }) {
                var updated = source; updated.excerpt = source.excerpt ?? sources[index].excerpt; sources[index] = updated
            }
            else if sources.count < 50 { sources.append(source) }
        }
        let response = json["response"] as? [String: Any] ?? json["message"] as? [String: Any] ?? json
        if let value = response["usage"] as? [String: Any] { usage.merge(value) { _, new in new } }
        let eventType = json["type"] as? String ?? ""
        let item = json["item"] as? [String: Any] ?? json["content_block"] as? [String: Any] ?? [:]
        if eventType.contains("web_search_call") || item["type"] as? String == "web_search_call" ||
            item["type"] as? String == "web_search_tool_result" ||
            (item["type"] as? String == "server_tool_use" && ["web_search", "deepseek_web_search"].contains(item["name"] as? String ?? "")) ||
            !collected.isEmpty { searched = true }
        if let use = usage["server_tool_use"] as? [String: Any],
           (use["tool_search"] as? Int ?? use["web_search_requests"] as? Int ?? 0) > 0 { searched = true }
        if let choices = json["choices"] as? [[String: Any]], let choice = choices.first,
           let delta = choice["delta"] as? [String: Any] ?? choice["message"] as? [String: Any],
           let serverCalls = delta["server_tool_calls"] as? [[String: Any]], !serverCalls.isEmpty {
            searched = true
            for envelope in serverCalls {
                for call in envelope["calls"] as? [[String: Any]] ?? [envelope] where call["kind"] as? String == "search" {
                    if let query = call["query"] as? String, !query.isEmpty { searchQueries.append(query) }
                }
            }
        }
        if item["type"] as? String == "web_search_call", let action = item["action"] as? [String: Any],
           let query = action["query"] as? String, !query.isEmpty { searchQueries.append(query) }
        switch apiProtocol {
        case .openAI:
            let choice = (json["choices"] as? [[String: Any]])?.first
            let delta = choice?["delta"] as? [String: Any]
            if let chunk = delta?["reasoning_content"] as? String {
                let combined = (toolReasoning ?? "") + chunk
                guard combined.utf8.count <= 524288 else { throw PerchError("工具调用的思考内容超过限制。") }
                toolReasoning = combined
            }
            for item in delta?["tool_calls"] as? [[String: Any]] ?? [] {
                let index = item["index"] as? Int ?? 0
                var call = calls[index] ?? AIPageToolCall()
                if let id = item["id"] as? String, !id.isEmpty { call.id = id }
                if let function = item["function"] as? [String: Any] {
                    if let name = function["name"] as? String, !name.isEmpty {
                        // Some compatible proxies repeat complete metadata alongside argument deltas.
                        if name.hasPrefix(call.name) { call.name = name }
                        else if name != call.name { call.name += name }
                    }
                    call.arguments += function["arguments"] as? String ?? ""
                }
                calls[index] = call
            }
        case .responses:
            let type = json["type"] as? String
            let index = json["output_index"] as? Int ?? 0
            if type == "response.output_item.added" || type == "response.output_item.done",
               let item = json["item"] as? [String: Any] {
                output[index] = item
                if item["type"] as? String == "function_call" {
                    var call = calls[index] ?? AIPageToolCall()
                    call.id = item["call_id"] as? String ?? call.id
                    call.name = item["name"] as? String ?? call.name
                    if let args = item["arguments"] as? String, !args.isEmpty { call.arguments = args }
                    calls[index] = call
                }
            }
            if type == "response.function_call_arguments.delta" {
                if calls[index] != nil { calls[index]!.arguments += json["delta"] as? String ?? "" }
            }
            if type == "response.function_call_arguments.done" {
                if calls[index] != nil { calls[index]!.arguments = json["arguments"] as? String ?? "" }
            }
            if type == "response.completed", let response = json["response"] as? [String: Any],
               let items = response["output"] as? [[String: Any]] {
                for (i, item) in items.enumerated() {
                    output[i] = item
                    if item["type"] as? String == "function_call" {
                        calls[i] = AIPageToolCall(id: item["call_id"] as? String ?? "", name: item["name"] as? String ?? "", arguments: item["arguments"] as? String ?? "")
                    }
                }
            }
        case .anthropic:
            let index = json["index"] as? Int ?? 0
            if json["type"] as? String == "content_block_start", let block = json["content_block"] as? [String: Any] {
                output[index] = block
                if block["type"] as? String == "tool_use" {
                    let input = block["input"] as? [String: Any] ?? [:]
                    calls[index] = AIPageToolCall(id: block["id"] as? String ?? "", name: block["name"] as? String ?? "",
                        arguments: input.isEmpty ? "" : String(data: try JSONSerialization.data(withJSONObject: input), encoding: .utf8)!)
                }
            }
            if let delta = json["delta"] as? [String: Any] {
                switch delta["type"] as? String {
                case "input_json_delta":
                    if calls[index] != nil { calls[index]!.arguments += delta["partial_json"] as? String ?? "" }
                    else if output[index]?["type"] as? String == "server_tool_use" {
                        serverArguments[index, default: ""] += delta["partial_json"] as? String ?? ""
                    }
                case "text_delta": output[index, default: ["type": "text"]]["text"] = (output[index]?["text"] as? String ?? "") + (delta["text"] as? String ?? "")
                case "thinking_delta": output[index, default: ["type": "thinking"]]["thinking"] = (output[index]?["thinking"] as? String ?? "") + (delta["thinking"] as? String ?? "")
                case "signature_delta": output[index, default: [:]]["signature"] = delta["signature"]
                case "citations_delta":
                    if let citation = delta["citation"] {
                        output[index, default: ["type": "text"]]["citations"] = (output[index]?["citations"] as? [Any] ?? []) + [citation]
                    }
                default: break
                }
            }
            if json["type"] as? String == "content_block_stop", let arguments = serverArguments[index] {
                guard let data = arguments.data(using: .utf8),
                      let input = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw PerchError("原生搜索工具返回了无效参数。")
                }
                output[index]?["input"] = input
                if ["web_search", "deepseek_web_search"].contains(output[index]?["name"] as? String ?? ""),
                   let query = input["query"] as? String, !query.isEmpty { searchQueries.append(query) }
            }
        }
        guard calls.count <= 16, output.count <= 128,
              output.values.allSatisfy({ (($0["text"] as? String)?.utf8.count ?? 0) <= 262144 && (($0["thinking"] as? String)?.utf8.count ?? 0) <= 262144 }),
              serverArguments.values.allSatisfy({ $0.utf8.count <= 16384 }),
              calls.values.reduce(0, { $0 + $1.arguments.utf8.count }) <= 1024 * 1024,
              calls.values.allSatisfy({ $0.arguments.utf8.count <= ($0.name == "create_text_file" ? AIGeneratedFile.argumentLimit : 16384) && $0.name.utf8.count <= 128 && $0.id.utf8.count <= 256 }) else {
            throw PerchError("模型工具调用超过限制。")
        }
    }
    var orderedCalls: [AIPageToolCall] { calls.keys.sorted().compactMap { calls[$0] } }
    static func definition(protocol apiProtocol: AIProtocol) -> [String: Any] {
        let schema: [String: Any] = ["type": "object", "properties": [
            "reference_id": ["type": "integer", "description": "会话内稳定的网页编号，见 available_pages。请使用编号，不要传网址或标签页 UUID。"],
            "offset": ["type": "integer", "minimum": 0, "description": "首次为 0；继续读取时使用结果中的 next_offset"]
        ], "required": ["reference_id"], "additionalProperties": false]
        return definition("get_page_html", description: "按需读取会话中已引用且仍打开网页的渲染 HTML 和 HTTP(S) 链接。只读，不导航或另行加载。默认只有文字；上下文不足以回答结构或链接问题时调用。HTML 分页，继续调用直到 next_offset 为 null。包含开放 Shadow DOM 和当前已加载的可见 iframe 内部；排除脚本、表单输入、隐藏及未加载内容。", schema: schema, protocol: apiProtocol)
    }
    static func navigationDefinitions(protocol apiProtocol: AIProtocol) -> [[String: Any]] {
        let pageID = ["type": "string", "description": "本轮 open_page 返回的 page_id。"]
        let tools: [(String, String, [String: Any])] = [
            ("open_page", "在 Perch 后台打开另一个 HTTP(S) 网页，返回渲染视口的正文、链接和 page_id。不得重新打开引用页；引用页用 get_page_html。超时返回已有部分内容。本轮同时打开的 Agent 网页最多 \(AIBrowserAccess.openPageLimit) 个且会持续占用名额直到 close_page 关闭，不是每批 \(AIBrowserAccess.openPageLimit) 个。需要访问多个网页时先按剩余名额（\(AIBrowserAccess.openPageLimit) 减去仍打开的页面数）分批：同一轮并行调用多次 open_page 批量打开本批，读取处理完后先并行调用 close_page 关闭本批释放名额，再打开下一批；未关闭本批前不要继续发起下一批 open_page。", ["url": ["type": "string"]]),
            ("read_page", "读取本轮已打开 Agent 网页的当前渲染视口和链接。", ["page_id": pageID]),
            ("scroll_page", "向上或向下滚动本轮已打开的 Agent 网页约一个视口，返回滚动后的渲染内容。", ["page_id": pageID, "direction": ["type": "string", "enum": ["up", "down"]]]),
            ("close_page", "关闭本轮由你打开且仍由你控制的标签页，释放同时打开网页的名额；可同一轮并行调用多次关闭本批页面，先关闭释放名额才能继续发起下一批 open_page。", ["page_id": pageID])
        ]
        return tools.map { name, description, properties in
            definition(name, description: description, schema: ["type": "object", "properties": properties,
                "required": properties.keys.sorted(), "additionalProperties": false], protocol: apiProtocol)
        }
    }
    static func definition(_ name: String, description: String, schema: [String: Any], protocol apiProtocol: AIProtocol) -> [String: Any] {
        let function: [String: Any] = ["name": name, "description": description, "parameters": schema, "strict": false]
        switch apiProtocol {
        case .openAI: return ["type": "function", "function": function]
        case .responses: return function.merging(["type": "function"]) { _, new in new }
        case .anthropic: return ["name": function["name"]!, "description": function["description"]!, "input_schema": schema]
        }
    }
    func appendResults(_ results: [String], text: String, to messages: inout [[String: Any]], protocol apiProtocol: AIProtocol) throws {
        let calls = orderedCalls
        guard calls.allSatisfy({ !$0.id.isEmpty }), Set(calls.map(\.id)).count == calls.count else { throw PerchError("模型工具调用缺少有效 ID。") }
        if calls.isEmpty && output.isEmpty && text.isEmpty { return }
        switch apiProtocol {
        case .openAI:
            var assistant: [String: Any] = ["role": "assistant", "content": text.isEmpty ? NSNull() : text as Any]
            if !calls.isEmpty {
                assistant["reasoning_content"] = toolReasoning
                assistant["tool_calls"] = calls.map {
                    ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any]
                }
            }
            messages.append(assistant)
            for (call, result) in zip(calls, results) { messages.append(["role": "tool", "tool_call_id": call.id, "content": result]) }
        case .responses:
            for i in output.keys.sorted() { messages.append(output[i]!) }
            for (call, result) in zip(calls, results) { messages.append(["type": "function_call_output", "call_id": call.id, "output": result]) }
        case .anthropic:
            var blocks = output
            for i in self.calls.keys {
                let call = self.calls[i]!
                let input = call.arguments.data(using: .utf8).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
                blocks[i] = ["type": "tool_use", "id": call.id, "name": call.name, "input": input]
            }
            messages.append(["role": "assistant", "content": blocks.keys.sorted().compactMap { blocks[$0] }])
            if !calls.isEmpty {
                messages.append(["role": "user", "content": zip(calls, results).map { call, result in
                    ["type": "tool_result", "tool_use_id": call.id, "content": result] as [String: Any]
                }])
            }
        }
    }
}

// Display only reasoning exposed by the provider; snapshots replace their streamed part.
struct AIReasoningStream {
    private var parts: [String: String] = [:]
    private var order: [String] = []
    private var count = 0
    private var truncated = false
    private(set) var receivedDelta = false
    var text: String {
        let body = order.compactMap { parts[$0] }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return truncated || body.count > 64000
            ? String(body.prefix(63950)) + "\n\n（思考内容过长，后续仅继续生成回答。）"
            : body
    }
    mutating func consume(_ event: String, protocol api: AIProtocol) {
        receivedDelta = false
        guard let data = event.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        func string(_ value: Any?) -> String { value as? String ?? "" }
        switch api {
        case .openAI:
            let delta = ((json["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]) ?? [:]
            update("chat", value: string(delta["reasoning_content"] ?? delta["reasoning"]), snapshot: false)
        case .anthropic:
            let key = "block:\(json["index"] as? Int ?? 0)"
            if json["type"] as? String == "content_block_start",
               let block = json["content_block"] as? [String: Any], block["type"] as? String == "thinking" {
                update(key, value: string(block["thinking"]), snapshot: true)
            }
            if let delta = json["delta"] as? [String: Any], delta["type"] as? String == "thinking_delta" {
                update(key, value: string(delta["thinking"]), snapshot: false)
            }
        case .responses:
            let type = string(json["type"])
            let index = json["output_index"] as? Int ?? 0
            for kind in ["reasoning_summary_text", "reasoning_text"] {
                let part = json[kind == "reasoning_summary_text" ? "summary_index" : "content_index"] as? Int ?? 0
                let key = "\(index):\(kind):\(part)"
                if type == "response.\(kind).delta" { update(key, value: string(json["delta"]), snapshot: false) }
                if type == "response.\(kind).done" { update(key, value: string(json["text"]), snapshot: true) }
            }
            if ["response.output_item.added", "response.output_item.done"].contains(type),
               let item = json["item"] as? [String: Any] { collect(item, index: index) }
            if type == "response.completed", let response = json["response"] as? [String: Any] {
                for (i, item) in (response["output"] as? [[String: Any]] ?? []).enumerated() { collect(item, index: i) }
            }
        }
    }
    private mutating func collect(_ item: [String: Any], index: Int) {
        guard item["type"] as? String == "reasoning" else { return }
        for field in ["summary", "content"] {
            for (i, part) in (item[field] as? [[String: Any]] ?? []).enumerated() {
                let kind = field == "summary" ? "reasoning_summary_text" : "reasoning_text"
                update("\(index):\(kind):\(i)", value: part["text"] as? String ?? "", snapshot: true)
            }
        }
    }
    private mutating func update(_ key: String, value: String, snapshot: Bool) {
        guard !value.isEmpty else { return }
        if !snapshot { receivedDelta = true }
        let old = parts[key] ?? ""
        let available = max(0, 64000 - count + (snapshot ? old.count : 0))
        let added = String(value.prefix(available))
        if added.count < value.count { truncated = true }
        guard !added.isEmpty else { return }
        if parts[key] == nil { order.append(key) }
        parts[key] = snapshot ? added : old + added
        count += added.count - (snapshot ? old.count : 0)
    }
}

enum AIStream {
    static func text(_ event: String, protocol apiProtocol: AIProtocol = .openAI) throws -> String? {
        if event.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" { return nil }
        guard let data = event.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PerchError("供应商返回了无效的数据，请检查 API 协议。")
        }
        if let error = json["error"], !(error is NSNull) {
            throw PerchError("供应商返回错误，请检查模型名称、额度和 API 配置。")
        }
        if apiProtocol == .responses {
            switch json["type"] as? String {
            case "response.output_text.delta": return json["delta"] as? String ?? ""
            case "response.completed": return nil
            case "response.failed", "error": throw PerchError("模型生成失败，请检查模型、额度和 API 配置。")
            case "response.incomplete": throw PerchError("模型未完成回答，可继续提问或检查输出限制。")
            default: return ""
            }
        }
        if apiProtocol == .anthropic {
            if let delta = json["delta"] as? [String: Any],
               ["max_tokens", "refusal"].contains(delta["stop_reason"] as? String ?? "") {
                throw PerchError("模型未完成回答，请缩小文件或调整输出限制后重试。")
            }
            if json["type"] as? String == "message_stop" { return nil }
            if json["type"] as? String == "content_block_delta",
               let delta = json["delta"] as? [String: Any], delta["type"] as? String == "text_delta" {
                return delta["text"] as? String ?? ""
            }
            if json["type"] as? String == "content_block_start",
               let block = json["content_block"] as? [String: Any], block["type"] as? String == "text" {
                return block["text"] as? String ?? ""
            }
            return ""
        }
        guard let choices = json["choices"] as? [[String: Any]], let choice = choices.first else { return "" }
        if ["length", "content_filter"].contains(choice["finish_reason"] as? String ?? "") {
            throw PerchError("模型未完成回答，请缩小文件或调整输出限制后重试。")
        }
        let delta = choice["delta"] as? [String: Any]
        return delta?["content"] as? String ?? ""
    }
    static func failure(_ code: Int) -> PerchError {
        switch code {
        case 401, 403: return PerchError("认证失败，请检查 AI Key 和模型访问权限。")
        case 429: return PerchError("请求受限或额度不足，请稍后重试或检查余额。")
        case 300..<400: return PerchError("API 地址发生重定向，请填写供应商最终接口地址。")
        default: return PerchError("AI 请求失败（HTTP \(code)），请检查接口地址和模型。")
        }
    }
}
