import Foundation
import Security
import WebKit

enum AIProvider: String, CaseIterable, Codable, Identifiable {
    case openAI = "OpenAI", deepSeek = "DeepSeek", qwen = "通义千问", openRouter = "OpenRouter", custom = "自定义"
    var id: String { rawValue }
    var baseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .custom: return ""
        }
    }
    var model: String { "" }

    private var officialReasoning: AIReasoningOptions? {
        switch self {
        case .deepSeek:
            return AIReasoningOptions(levels: ["none", "low", "high", "max"], defaultLevel: "high", thinkingType: "enabled")
        default: return nil
        }
    }

    static func reasoningPreset(for endpoint: URL?) -> AIReasoningOptions? {
        guard let host = endpoint?.host else { return nil }
        return allCases.first { URL(string: $0.baseURL)?.host == host }?.officialReasoning
    }
}

enum AIProtocol: String, Codable, CaseIterable, Identifiable {
    case openAI = "OpenAI Chat Completions"
    case responses = "OpenAI Responses"
    case anthropic = "Anthropic Messages"
    var id: String { rawValue }
    var path: String {
        switch self {
        case .openAI: return "chat/completions"
        case .responses: return "responses"
        case .anthropic: return "messages"
        }
    }
    func authorize(_ request: inout URLRequest, key: String) {
        if self == .anthropic {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    }
}

struct AIConfiguration: Codable, Equatable, Identifiable {
    var id = UUID()
    var providerID = "provider-" + UUID().uuidString.prefix(8).lowercased()
    var name = "默认模型供应商"
    var apiProtocol: AIProtocol = .openAI
    var provider: AIProvider = .openAI
    var baseURL = AIProvider.openAI.baseURL
    var model = AIProvider.openAI.model
    var models: [String] = []
    var discoveredModelSelections: [String] = []
    var reasoningOptions: [String: AIReasoningOptions] = [:]
    var keyEnvironment: String?
    var legacyAccount: String?
    var nativeSearch: AINativeSearch = .none
    var automaticProtocol = false
    var automaticSearch = false
    var capabilities: [String: AIModelCapability] = [:]
    var agent: ACPConfiguration?
    enum CodingKeys: String, CodingKey { case id, providerID, name, apiProtocol, provider, baseURL, model, models, discoveredModelSelections, reasoningOptions, keyEnvironment, legacyAccount, nativeSearch, automaticProtocol, automaticSearch, capabilities, agent }
    init(provider: AIProvider = .openAI, baseURL: String = AIProvider.openAI.baseURL, model: String = AIProvider.openAI.model) {
        self.provider = provider; self.baseURL = baseURL; self.model = model; self.models = model.isEmpty ? [] : [model]
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(AIProvider.self, forKey: .provider)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        model = try c.decode(String.self, forKey: .model)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        providerID = try c.decodeIfPresent(String.self, forKey: .providerID) ?? "provider-" + id.uuidString.prefix(8).lowercased()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? provider.rawValue
        apiProtocol = try c.decodeIfPresent(AIProtocol.self, forKey: .apiProtocol) ?? .openAI
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? (model.isEmpty ? [] : [model])
        discoveredModelSelections = try c.decodeIfPresent([String].self, forKey: .discoveredModelSelections) ?? []
        reasoningOptions = try c.decodeIfPresent([String: AIReasoningOptions].self, forKey: .reasoningOptions) ?? [:]
        keyEnvironment = try c.decodeIfPresent(String.self, forKey: .keyEnvironment)
        legacyAccount = try c.decodeIfPresent(String.self, forKey: .legacyAccount)
        nativeSearch = try c.decodeIfPresent(AINativeSearch.self, forKey: .nativeSearch) ?? .none
        automaticProtocol = try c.decodeIfPresent(Bool.self, forKey: .automaticProtocol) ?? false
        automaticSearch = try c.decodeIfPresent(Bool.self, forKey: .automaticSearch) ?? false
        capabilities = try c.decodeIfPresent([String: AIModelCapability].self, forKey: .capabilities) ?? [:]
        agent = try c.decodeIfPresent(ACPConfiguration.self, forKey: .agent)
        if !c.contains(.id) { legacyAccount = endpoint.map { provider.rawValue + "|" + $0.absoluteString } }
    }
    var endpoint: URL? {
        guard var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              ["https", "http"].contains(parts.scheme?.lowercased() ?? "") else { return nil }
        var path = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        for suffix in AIProtocol.allCases.map(\.path) where path == suffix || path.hasSuffix("/" + suffix) {
            path = String(path.dropLast(suffix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            break
        }
        parts.path = "/" + (path.isEmpty ? "" : path + "/") + apiProtocol.path
        return parts.url
    }
    var account: String? { agent == nil ? endpoint.map { _ in legacyAccount ?? "provider|\(id.uuidString)" } : nil }
    var modelsURL: URL? {
        guard var url = endpoint else { return nil }
        for _ in apiProtocol.path.split(separator: "/") { url.deleteLastPathComponent() }
        return url.appendingPathComponent("models")
    }
    func reasoning(for model: String) -> AIReasoningOptions? {
        if let options = reasoningOptions[model] { return options.levels.isEmpty ? nil : options }
        return AIProvider.reasoningPreset(for: endpoint)
    }
}

struct AIReasoningOptions: Codable, Equatable {
    var levels: [String]
    var defaultLevel: String?
    var thinkingType: String? = nil
    static func discover(_ item: [String: Any]) -> AIReasoningOptions? {
        let metadata = item["metadata"] as? [String: Any] ?? [:]
        let reasoning = (item["reasoning"] ?? metadata["reasoning"]) as? [String: Any] ?? [:]
        let raw = reasoning["supported_efforts"]
            ?? item["supported_reasoning_levels"] ?? metadata["supported_reasoning_levels"]
            ?? item["reasoning_efforts"] ?? metadata["reasoning_efforts"]
        let values = (raw as? [Any] ?? []).compactMap { value -> String? in
            value as? String ?? (value as? [String: Any])?["effort"] as? String
        }
        var seen = Set<String>()
        let levels = values.filter {
            $0.utf8.count <= 32 && $0.range(of: #"^[a-z][a-z0-9_-]*$"#, options: .regularExpression) != nil
                && seen.insert($0).inserted
        }
        guard !levels.isEmpty else { return nil }
        let current = (reasoning["default_effort"] ?? item["default_reasoning_level"] ?? metadata["default_reasoning_level"]) as? String
        return AIReasoningOptions(levels: levels, defaultLevel: current.flatMap { levels.contains($0) ? $0 : nil })
    }
    func apply(_ level: String?, to body: inout [String: Any], protocol apiProtocol: AIProtocol) {
        guard let level, levels.contains(level) else { return }
        switch apiProtocol {
        case .openAI:
            if thinkingType != nil { body["thinking"] = ["type": level == "none" ? "disabled" : thinkingType!] }
            if level != "none" || thinkingType == nil { body["reasoning_effort"] = level }
        case .responses: body["reasoning"] = ["effort": level]
        case .anthropic:
            if level == "none" { body["thinking"] = ["type": "disabled"] }
            else {
                if let thinkingType { body["thinking"] = ["type": thinkingType] }
                body["output_config"] = ["effort": level]
            }
        }
    }
}

enum AIEnvironment {
    static func key(_ name: String) throws -> String {
        guard name.utf8.count <= 128, name.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else {
            throw PerchError("请填写有效的环境变量名。")
        }
        if let value = ProcessInfo.processInfo.environment[name], !value.isEmpty { return try validate(value) }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", "source \"$HOME/.zshrc\" >/dev/null 2>&1; set +x; exec /usr/bin/printenv \"$1\"", "perch-env", name]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run()
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 10)
        timer.setEventHandler { if process.isRunning { process.terminate() } }
        timer.resume()
        defer { timer.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, data.count <= 16386, let value = String(data: data, encoding: .utf8) else {
            throw PerchError("未能读取环境变量，请检查当前进程或 ~/.zshrc 中的配置。")
        }
        return try validate(value)
    }
    private static func validate(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 16384, !value.contains("\r"), !value.contains("\n") else {
            throw PerchError("环境变量中的 Key 为空、过长或包含换行。")
        }
        return value
    }
}

final class AIKeyStore {
    private let memoryOnly: Bool
    private let service: String
    private var memory: [String: String] = [:]
    init(memoryOnly: Bool, service: String = "dev.perch.menubar.ai") {
        self.memoryOnly = memoryOnly; self.service = service
    }
    private func request(_ operation: String, account: String, key: String? = nil) throws -> String? {
        struct Request: Encodable { let operation: String; let service: String; let account: String; let key: String? }
        struct Response: Decodable { let key: String?; let status: Int32 }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("PerchAIKeys")
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            input.fileHandleForWriting.write(try JSONEncoder().encode(Request(operation: operation, service: service, account: account, key: key)))
            try input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let response = try JSONDecoder().decode(Response.self, from: data)
            guard process.terminationStatus == 0, response.status == errSecSuccess else {
                throw PerchError("无法访问 AI 钥匙串，请确认钥匙串已解锁，或重新配置 Key。")
            }
            return response.key
        } catch {
            throw PerchError("无法访问 AI 钥匙串，请确认组件完整及钥匙串已解锁，或重新配置 Key。")
        }
    }
    func read(_ account: String) throws -> String? {
        if memoryOnly { return memory[account] }
        return try request("read", account: account)
    }
    func write(_ key: String?, account: String) throws {
        if memoryOnly { memory[account] = key; return }
        _ = try request(key == nil ? "delete" : "write", account: account, key: key)
    }
}
