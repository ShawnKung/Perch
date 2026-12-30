import Foundation

enum ACPConnectionState: Equatable {
    case idle, connecting, ready, failed(String)

    static let loginRequiredMessage = "Agent 需要登录，请登录后重试。"

    var needsLogin: Bool { self == .failed(Self.loginRequiredMessage) }

    var status: String {
        switch self {
        case .idle: return "idle"
        case .connecting: return "connecting"
        case .ready: return "ready"
        case .failed: return "failed"
        }
    }
    var error: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

struct ACPConfiguration: Codable, Equatable {
    struct EnvironmentValue: Codable, Equatable {
        var value: String?
        var secret: UUID?
    }
    struct EnvironmentEdit {
        let name: String
        let value: String
        let secret: Bool
    }

    var executable = ""
    var arguments: [String] = []
    var directory = ""
    var enabled = false
    var preset: ACPDiscovery.Preset?
    var customType: Bool?
    var environment: [String: EnvironmentValue]?

    var iconPreset: String {
        ACPDiscovery.Preset.allCases.first { $0.matches(self, resolveAliases: false) }?.rawValue ?? ""
    }

    func launchEnvironment(readSecret: (UUID) throws -> String?) throws -> [String: String] {
        let executable = URL(fileURLWithPath: executable)
        var result = preset == nil ? ProcessInfo.processInfo.environment : ACPDiscovery.launchEnvironment(executable)
        for (name, entry) in environment ?? [:] {
            if let secret = entry.secret {
                guard let value = try readSecret(secret) else {
                    throw PerchError("环境变量 \(name) 的密钥不可用，请在 Agent 设置中重新输入。")
                }
                result[name] = value
            } else { result[name] = entry.value }
        }
        return result
    }

    static func validEnvironmentName(_ name: String) -> Bool {
        name.utf8.count <= 128 && name.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil
    }

    func validate(checkExecutable: Bool = false) throws {
        guard executable.hasPrefix("/"), directory.hasPrefix("/"),
              !executable.contains("\0"), !directory.contains("\0"),
              arguments.count <= 128, arguments.allSatisfy({ !$0.contains("\0") }),
              executable.utf8.count + directory.utf8.count + arguments.reduce(0, { $0 + $1.utf8.count }) <= 32768 else {
            throw PerchError("Agent 需要绝对程序路径、绝对工作目录和有效的参数数组。")
        }
        let variables = environment ?? [:]
        guard variables.count <= 32, variables.allSatisfy({ name, entry in
            Self.validEnvironmentName(name) && (entry.secret == nil) != (entry.value == nil) &&
                (entry.value.map { $0.utf8.count <= 4096 && !$0.contains("\0") } ?? true)
        }) else { throw PerchError("Agent 环境变量无效。") }
        if checkExecutable {
            var isDirectory: ObjCBool = false
            guard FileManager.default.isExecutableFile(atPath: executable),
                  FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw PerchError("Agent 程序不可执行或工作目录不存在。")
            }
        }
    }
}

struct ACPRewindPoint: Codable, Equatable {
    let sessionID: String
    let cursorID: String
}

struct ACPSessionBinding: Codable, Equatable {
    let providerID: UUID
    let configuration: ACPConfiguration
    let sessionID: String
    var copiedHistoryPending: Bool? = nil
    // Present on sessions created before permissions moved to ACP configuration.
    var launchPermission: String? = nil
}

struct AIAgentTool: Codable, Identifiable {
    var id: String
    var title: String
    var status: String
    var detail: String?
    var input: String?
    var locations: [AIAgentFileLocation]?
    var childLinks: [UUID]?
}

struct AIAgentFileLocation: Codable, Equatable {
    let path: String
    var line: Int?

    static func parse(_ values: [[String: Any]]) throws -> [Self] {
        guard values.count <= 256 else { throw PerchError("Agent 文件位置过多。") }
        return try values.map { value in
            guard let path = value["path"] as? String, path.hasPrefix("/"), !path.hasPrefix("//"),
                  path.utf8.count <= 4096, path.rangeOfCharacter(from: .controlCharacters) == nil,
                  !path.contains("\\") else { throw PerchError("Agent 文件位置无效。") }
            let line = value["line"] as? Int
            guard line == nil || line! >= 0 else { throw PerchError("Agent 文件行号无效。") }
            return Self(path: path, line: line)
        }
    }
}

/// Display order references existing text and tool state, never duplicates history.
struct AIAgentBlock: Codable, Identifiable {
    var id = UUID()
    let kind: String
    var start: Int = 0
    var end: Int = 0
    var toolID: String?
    var sessionMessage: ACPSessionMessage?
}

extension AIMessage {
    mutating func limitACPChildLinks(to available: Set<UUID>) {
        acpDirected = acpDirected?.linkingChildren(in: available)
        agentBlocks = agentBlocks?.map { block in
            var block = block
            block.sessionMessage = block.sessionMessage?.linkingChildren(in: available)
            return block
        }
        agentTools = agentTools?.map { tool in
            var tool = tool
            tool.childLinks = tool.childLinks?.filter { available.contains($0) }
            return tool
        }
    }

    mutating func recordBrowserActivity(_ tool: AIAgentTool) {
        if let index = agentTools?.firstIndex(where: { $0.id == tool.id }) {
            agentTools?[index] = tool
        } else {
            guard (agentTools?.count ?? 0) < 128 else { return }
            if agentBlocks == nil {
                agentBlocks = []
                if let reasoning, !reasoning.isEmpty {
                    agentBlocks?.append(AIAgentBlock(kind: "thought", end: reasoning.utf16.count))
                }
                if !text.isEmpty { agentBlocks?.append(AIAgentBlock(kind: "text", end: text.utf16.count)) }
            }
            agentTools = (agentTools ?? []) + [tool]
            agentBlocks?.append(AIAgentBlock(kind: "tool", toolID: tool.id))
        }
    }
}

struct ACPSessionMessage: Codable {
    let remoteID: String
    var text = ""
    var sender: String?
    var recipient: String?
    var label: String?
    var childID: UUID?

    fileprivate func linkingChildren(in available: Set<UUID>) -> Self {
        guard let childID, !available.contains(childID) else { return self }
        var entry = self
        entry.childID = nil
        return entry
    }
}

struct ACPAvailableCommand: Encodable, Equatable {
    let name: String
    let description: String
    let hint: String?

    static func parse(_ items: [Any]) -> [Self] {
        var names = Set<String>()
        return items.prefix(512).compactMap { value in
            guard let item = value as? [String: Any],
                  let name = item["name"] as? String, !name.isEmpty, name.utf8.count <= 256,
                  !name.contains(where: \.isWhitespace), name.rangeOfCharacter(from: .controlCharacters) == nil,
                  let description = item["description"] as? String, description.utf8.count <= 4096,
                  names.insert(name).inserted else { return nil }
            let hint = (item["input"] as? [String: Any])?["hint"] as? String
            return Self(name: name, description: description, hint: hint.flatMap { $0.utf8.count <= 4096 ? $0 : nil })
        }
    }
}

struct ACPConfigOption: Codable, Equatable, Identifiable {
    struct Choice: Codable, Equatable {
        let value: String
        let name: String
        var group: String?
        var description: String?
    }
    let id: String
    let name: String
    let category: String?
    let currentValue: String
    let options: [Choice]
    var selected: Choice? { options.first { $0.value == currentValue } }
    var selectedLabel: String? {
        selected.map { choice in
            choice.group.map { "\($0) · \(choice.name)" } ?? choice.name
        }
    }
    static func parse(_ value: Any?) throws -> [ACPConfigOption] {
        guard let value else { return [] }
        guard let items = value as? [[String: Any]], items.count <= 64 else {
            throw PerchError("Agent 配置选项无效。")
        }
        let result = try items.compactMap { item -> ACPConfigOption? in
            guard item["type"] as? String == "select" else { return nil }
            guard let id = item["id"] as? String, !id.isEmpty, id.utf8.count <= 4096,
                  let name = item["name"] as? String, name.utf8.count <= 4096,
                  let current = item["currentValue"] as? String, current.utf8.count <= 4096,
                  let values = item["options"] as? [[String: Any]], values.count <= 1000 else {
                throw PerchError("Agent 选择项无效。")
            }
            var choices: [Choice] = []
            for entry in values {
                let grouped = entry["options"] as? [[String: Any]]
                for choice in grouped ?? [entry] {
                    guard let value = choice["value"] as? String, value.utf8.count <= 4096,
                          let name = choice["name"] as? String, name.utf8.count <= 4096,
                          choices.count < 4000 else { throw PerchError("Agent 模型列表无效或过长。") }
                    let group = grouped == nil ? nil : entry["name"] as? String
                    guard (group?.utf8.count ?? 0) <= 4096 else { throw PerchError("Agent 分组名称过长。") }
                    let description = (choice["description"] as? String).map { String($0.prefix(512)) }
                    choices.append(Choice(value: value, name: name, group: group, description: description))
                }
            }
            guard Set(choices.map(\.value)).count == choices.count else { throw PerchError("Agent 配置值重复。") }
            return ACPConfigOption(id: id, name: name, category: item["category"] as? String,
                                   currentValue: current, options: choices)
        }
        guard Set(result.map(\.id)).count == result.count else { throw PerchError("Agent 配置项重复。") }
        return result
    }
}

struct AIAgentPlanEntry: Codable {
    let content: String
    let status: String
}

struct AIAgentPermission: Identifiable, Encodable {
    struct Option: Codable {
        let optionId: String
        let name: String
        let kind: String
    }
    let id = UUID()
    let title: String
    let detail: String
    let options: [Option]
}
