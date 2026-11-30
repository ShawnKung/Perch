import Foundation

struct ACPConfiguration: Codable, Equatable {
    var executable = ""
    var arguments: [String] = []
    var directory = ""
    var enabled = false

    func validate(checkExecutable: Bool = false) throws {
        guard executable.hasPrefix("/"), directory.hasPrefix("/"),
              !executable.contains("\0"), !directory.contains("\0"),
              arguments.count <= 128, arguments.allSatisfy({ !$0.contains("\0") }),
              executable.utf8.count + directory.utf8.count + arguments.reduce(0, { $0 + $1.utf8.count }) <= 32768 else {
            throw PerchError("Agent 需要绝对程序路径、绝对工作目录和有效的参数数组。")
        }
        if checkExecutable {
            var isDirectory: ObjCBool = false
            guard FileManager.default.isExecutableFile(atPath: executable),
                  FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw PerchError("Agent 程序不可执行或工作目录不存在。")
            }
        }
    }
}

struct ACPSessionBinding: Codable, Equatable {
    let providerID: UUID
    let configuration: ACPConfiguration
    let sessionID: String
}

struct AIAgentTool: Codable, Identifiable {
    var id: String
    var title: String
    var status: String
    var detail: String?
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
