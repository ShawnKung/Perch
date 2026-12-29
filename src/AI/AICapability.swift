import Foundation
import CryptoKit

struct AIModelCapability: Codable, Equatable {
    let connection: String
    let credential: String
    let chatProtocol: AIProtocol
    var search: AINativeSearch = .none
    var searchProtocol: AIProtocol?
    var citations = false
    var checkedAt = Date()

    static func credentialID(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    var summary: String {
        "连接已验证 · " + (search == .none ? "联网未验证" : citations ? "联网已验证 · 有来源" : "联网已验证 · 未返回引用")
    }
}

extension AIConfiguration {
    var capabilityConnection: String {
        [id.uuidString, modelsURL?.absoluteString ?? baseURL, apiProtocol.rawValue, String(automaticProtocol)].joined(separator: "|")
    }
    func capability(for model: String) -> AIModelCapability? {
        guard let result = capabilities[model], result.connection == capabilityConnection else { return nil }
        return result
    }
    func resolved(for model: String, searching: Bool = false) -> AIConfiguration {
        var value = self
        guard agent == nil else { return value }
        let result = capability(for: model)
        if automaticProtocol, let result { value.apiProtocol = result.chatProtocol }
        if automaticSearch { value.nativeSearch = result?.search ?? .none }
        if searching {
            if automaticSearch, let api = result?.searchProtocol { value.apiProtocol = api }
            else { value.apiProtocol = value.nativeSearch.effectiveProtocol(value.apiProtocol) }
        }
        return value
    }
}

enum AICapabilityProbe {
    private struct Rejected: Error { let status: Int }
    private static let evidenceKeys = ["response", "message", "item", "content_block", "output", "content",
        "choices", "delta", "server_tool_event", "server_tool_calls", "calls", "call"]

    /// Only completed server-side execution is evidence; URLs in answer text never count.
    static func searchCompleted(_ json: [String: Any]) -> Bool {
        evidence(in: json).contains { $0.completed }
    }

    static func searchFailed(_ json: [String: Any]) -> Bool {
        evidence(in: json).contains { !$0.completed }
    }

    private static func evidence(in json: [String: Any]) -> [(id: String?, completed: Bool)] {
        let type = json["type"] as? String ?? ""
        let id = (json["item_id"] ?? json["tool_use_id"] ?? json["id"]) as? String
        let status = json["status"] as? String
        let error = json["error"]
        if type == "web_search_tool_result_error" || type == "response.web_search_call.failed" {
            return [(id, false)]
        }
        if ["web_search_call", "deepseek_web_search"].contains(type) {
            if status == "failed" || (error != nil && !(error is NSNull)) { return [(id, false)] }
            if status == "completed" { return [(id, true)] }
        }
        if type == "response.web_search_call.completed" { return [(id, true)] }
        if type == "web_search_tool_result", let content = json["content"] as? [String: Any],
           content["type"] as? String == "web_search_tool_result_error" { return [(id, false)] }
        if type == "web_search_tool_result", let content = json["content"] as? [[String: Any]],
           content.contains(where: { $0["type"] as? String == "web_search_result" }) { return [(id, true)] }
        let nested = evidenceKeys.flatMap { key -> [(String?, Bool)] in
            if let item = json[key] as? [String: Any] { return evidence(in: item) }
            return (json[key] as? [[String: Any]] ?? []).flatMap { evidence(in: $0) }
        }
        if !nested.isEmpty { return nested }
        if let usage = json["usage"] as? [String: Any],
           let tools = usage["server_tool_use"] as? [String: Any],
           (tools["web_search_requests"] as? Int ?? tools["tool_search"] as? Int ?? 0) > 0 { return [(nil, true)] }
        return []
    }

    static func detect(_ value: AIConfiguration, model: String, key: String) async throws -> AIModelCapability {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.urlCache = nil
        config.timeoutIntervalForResource = 35
        let network = URLSession(configuration: config, delegate: AIRedirectPolicy(), delegateQueue: nil)
        defer { network.invalidateAndCancel() }
        return try await withThrowingTaskGroup(of: AIModelCapability.self) { group in
            group.addTask {
                var chat: AIProtocol?
                let protocols = value.automaticProtocol
                    ? [value.apiProtocol] + AIProtocol.allCases.filter { $0 != value.apiProtocol } : [value.apiProtocol]
                for api in protocols {
                    do {
                        _ = try await request(value, model: model, key: key, api: api, search: .none, network: network)
                        chat = api; break
                    } catch let error as Rejected {
                        guard [400, 404, 405, 415, 422].contains(error.status) else { throw AIStream.failure(error.status) }
                    } catch is PerchError {
                        try Task.checkCancellation()
                    }
                }
                guard let chat else { throw PerchError("未验证到可用的聊天接口，请检查模型或在高级设置指定协议。") }
                var result = AIModelCapability(connection: value.capabilityConnection,
                    credential: AIModelCapability.credentialID(key), chatProtocol: chat)
                let candidates: [(AIProtocol, AINativeSearch)] = chat == .anthropic
                    ? [(.anthropic, .standard), (.responses, .standard), (.anthropic, .deepSeek)]
                    : [(.responses, .standard), (chat, .deepSeek)]
                for (api, search) in candidates {
                    do {
                        let evidence = try await request(value, model: model, key: key, api: api, search: search, network: network)
                        if evidence.searched {
                            result.search = search; result.searchProtocol = api; result.citations = evidence.citations
                            break
                        }
                    } catch let error as Rejected {
                        guard [400, 404, 405, 415, 422].contains(error.status) else { throw AIStream.failure(error.status) }
                    } catch is PerchError {
                        try Task.checkCancellation()
                    }
                }
                return result
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 90_000_000_000)
                throw PerchError("检测超时，能力仍未验证，可稍后重试。")
            }
            defer { group.cancelAll(); network.invalidateAndCancel() }
            return try await group.next()!
        }
    }

    private static func request(_ value: AIConfiguration, model: String, key: String, api: AIProtocol,
                                search: AINativeSearch, network: URLSession) async throws -> (searched: Bool, citations: Bool) {
        try Task.checkCancellation()
        var value = value; value.apiProtocol = api
        guard let endpoint = value.endpoint else { throw PerchError("API 地址无效。") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"; request.timeoutInterval = 25
        api.authorize(&request, key: key)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let prompt = search == .none ? "Reply with OK." :
            "Use the provided web search tool to find the official Python documentation. Reply with one short sentence and cite the source."
        let messages: [[String: Any]] = [["role": "user", "content": prompt]]
        var body: [String: Any] = ["model": model, "stream": true]
        switch api {
        case .openAI: body["messages"] = messages
        case .responses: body["input"] = messages; body["store"] = false
        case .anthropic: body["messages"] = messages; body["max_tokens"] = 1024
        }
        if let tool = search.definition(protocol: api) {
            body["tools"] = [tool]
            if api == .responses && search == .standard { body["include"] = ["web_search_call.action.sources"] }
            if api == .openAI { body["stream_options"] = ["include_usage": true] }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await network.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw PerchError("检测响应无效。") }
        guard (200..<300).contains(http.statusCode) else { throw Rejected(status: http.statusCode) }
        guard http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/event-stream") == true else {
            throw PerchError("接口未返回流式响应，请检查地址或高级设置中的协议。")
        }
        var line = Data(), events: [String] = [], total = 0
        var finished = false, answered = false, citations = false
        var searchCalls: [String: Bool] = [:], anonymousSearch: Bool?
        func consume() throws {
            guard let text = String(data: line, encoding: .utf8) else { throw PerchError("检测响应编码无效。") }
            let textLine = text.hasSuffix("\r") ? String(text.dropLast()) : text
            line.removeAll(keepingCapacity: true)
            if textLine.hasPrefix("data:") {
                events.append(String(textLine.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            } else if textLine.isEmpty && !events.isEmpty {
                let event = events.joined(separator: "\n"); events.removeAll(keepingCapacity: true)
                if let json = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any] {
                    for (id, completed) in evidence(in: json) {
                        if let id { searchCalls[id] = completed }
                        else { anonymousSearch = completed }
                    }
                    citations = citations || !AISearchSource.collect(json).isEmpty
                }
                if let delta = try AIStream.text(event, protocol: api) { answered = answered || !delta.isEmpty }
                else { finished = true }
            }
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            total += 1
            guard total <= 2 * 1024 * 1024 else { throw PerchError("检测响应超过大小限制。") }
            if byte == 10 { try consume() } else { line.append(byte) }
            if finished { break }
        }
        if !line.isEmpty { try consume() }
        if !events.isEmpty { try consume() }
        let searched = searchCalls.values.contains(true) || (searchCalls.isEmpty && anonymousSearch == true)
        guard finished, answered || searched else { throw PerchError("未收到完整有效的检测结果，能力仍未验证。") }
        return (searched, citations)
    }
}
