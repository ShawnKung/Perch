import Foundation
import CryptoKit

enum ACPDiscovery {
    enum Preset: String, CaseIterable, Codable {
        case traex, codex, claude, dsh

        var title: String {
            switch self {
            case .traex: return "Traex"
            case .codex: return "Codex"
            case .claude: return "Claude Code"
            case .dsh: return "DSH"
            }
        }
        var commandNames: [String] { self == .traex ? ["traex", "traecli"] : [rawValue] }
        var adapterName: String? {
            switch self {
            case .codex: return "codex-acp"
            case .claude: return "claude-agent-acp"
            default: return nil
            }
        }
        func matches(_ config: ACPConfiguration) -> Bool { matches(config, resolveAliases: true) }

        func matches(_ config: ACPConfiguration, resolveAliases: Bool) -> Bool {
            if config.customType == true { return false }
            if let preset = config.preset { return preset == self }
            let executable = URL(fileURLWithPath: config.executable)
            let names = [executable.lastPathComponent] + (resolveAliases ? [executable.resolvingSymlinksInPath().lastPathComponent] : [])
            if let adapterName {
                return names.contains(adapterName) || config.arguments.contains {
                    ($0 as NSString).lastPathComponent == adapterName || $0.contains("/\(adapterName)/")
                }
            }
            if self == .traex {
                return names.contains(where: commandNames.contains) &&
                    (config.arguments.contains("--acp") || config.arguments.starts(with: ["acp", "serve"]))
            }
            return (names.contains("dsh") || config.arguments.contains { $0.contains("/@deepseek-ai/dsh/") }) &&
                (config.arguments.contains("acp") || config.arguments.contains("--profile=acp"))
        }
    }

    struct Candidate {
        let preset: Preset
        let cli: URL?
        let adapter: URL?
        let node: URL?
        let npm: URL?

        var detected: Bool { cli != nil || adapter != nil }
        var canPrepare: Bool { detected || preset.adapterName != nil }
        var needsAdapter: Bool { preset.adapterName != nil && adapter == nil }
        var needsNode: Bool {
            node == nil && ((preset == .codex && needsAdapter) ||
                            (adapter ?? (preset == .dsh ? cli : nil)).map(ACPDiscovery.isJavaScript) == true)
        }
        var needsNPM: Bool { preset == .codex && needsAdapter && npm == nil }
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static var root: URL { agentDirectory(home) }
    private static func agentDirectory(_ home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Perch/Agents", isDirectory: true)
    }
    // Stable releases from the ACP Registry. Upgrade deliberately, independent of launching a session.
    private static let codexVersion = "2.16.1", claudeVersion = "0.118.1"
    private static let codexPackage = "@agentclientprotocol/codex-acp"
    private static var claudeAsset: String {
        #if arch(arm64)
        return "claude-agent-acp-darwin-arm64.zip"
        #else
        return "claude-agent-acp-darwin-x64.zip"
        #endif
    }
    static func installInfo(_ preset: Preset) -> [String: String] {
        switch preset {
        case .codex: return ["package": codexPackage, "version": codexVersion]
        case .claude: return ["version": claudeVersion, "asset": claudeAsset]
        default: return [:]
        }
    }

    private static func managedAdapter(_ preset: Preset, home: URL = home) -> URL? {
        let root = agentDirectory(home)
        let codex = root.appendingPathComponent("codex-\(codexVersion)/node_modules/.bin/codex-acp")
        let claude = root.appendingPathComponent("claude-\(claudeVersion)/claude-agent-acp")
        switch preset {
        case .codex: return codex
        case .claude: return claude
        default: return nil
        }
    }

    static func searchDirectories(environment: [String: String], home: URL, extra: [String] = []) -> [String] {
        var seen = Set<String>()
        return ((environment["PATH"] ?? "").components(separatedBy: ":") + extra +
            [".local/bin", ".npm-global/bin", ".volta/bin", ".local/share/mise/shims", ".asdf/shims"]
                .map { home.appendingPathComponent($0).path } +
            ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
            .filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }

    static func find(_ names: [String], in directories: [String]) -> URL? {
        for directory in directories {
            for name in names {
                let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                let files = FileManager.default
                if files.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
                   files.isExecutableFile(atPath: url.path) { return url }
            }
        }
        return nil
    }

    static func scan(_ preset: Preset) -> Candidate {
        let environment = ProcessInfo.processInfo.environment
        let candidate = scan(preset, environment: environment, home: home)
        if candidate.detected && !candidate.needsNode && !candidate.needsNPM { return candidate }
        return scan(preset, environment: environment, home: home, extra: shellPath(environment))
    }

    static func scan(_ preset: Preset, environment: [String: String], home: URL, extra: [String] = []) -> Candidate {
        let paths = searchDirectories(environment: environment, home: home, extra: extra)
        let cli = find(preset.commandNames, in: paths)
        let adapter = preset.adapterName.flatMap { name in
            let installed = managedAdapter(preset, home: home)
            if let installed, FileManager.default.isExecutableFile(atPath: installed.path) { return installed }
            return find([name], in: paths)
        }
        let localPaths = [cli, adapter].compactMap { $0?.deletingLastPathComponent().path } + paths
        return Candidate(preset: preset, cli: cli, adapter: adapter,
                         node: find(["node"], in: localPaths), npm: find(["npm"], in: localPaths))
    }

    private static func shellPath(_ environment: [String: String]) -> [String] {
        let shell = environment["SHELL"] ?? "/bin/zsh"
        guard shell.hasPrefix("/"), ["zsh", "bash", "sh"].contains((shell as NSString).lastPathComponent) else { return [] }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            try run(URL(fileURLWithPath: shell), ["-ilc", "printf '%s' \"$PATH\" > \"$1\"", "perch", temp.path],
                    directory: home, environment: environment, timeout: 3)
            guard let handle = try? FileHandle(forReadingFrom: temp) else { return [] }
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 65537) ?? Data()
            guard data.count <= 65536, let path = String(data: data, encoding: .utf8) else { return [] }
            return path.components(separatedBy: ":")
        } catch { return [] }
    }

    static func launchEnvironment(_ executable: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let bin = executable.deletingLastPathComponent().path
        let paths = searchDirectories(environment: environment, home: home)
        environment["PATH"] = ([bin] + paths.filter { $0 != bin }).joined(separator: ":")
        return environment
    }

    private static func isJavaScript(_ url: URL) -> Bool {
        ["js", "mjs", "cjs"].contains(url.resolvingSymlinksInPath().pathExtension)
    }

    static func prepare(_ candidate: Candidate) throws -> ACPConfiguration {
        let workspace = root.appendingPathComponent("Workspace", isDirectory: true)
        let adapter = try candidate.adapter ?? (candidate.needsAdapter ? installAdapter(candidate) : nil)
        let config = try configuration(candidate, adapter: adapter, workspace: workspace)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return config
    }

    static func configuration(_ candidate: Candidate, adapter: URL?, workspace: URL) throws -> ACPConfiguration {
        let preset = candidate.preset
        let executable: URL
        let arguments: [String]
        if preset == .traex, let cli = candidate.cli {
            executable = cli; arguments = ["acp", "serve"]
        } else if preset == .dsh, let cli = candidate.cli {
            if isJavaScript(cli) {
                guard let node = candidate.node else { throw PerchError("已找到 DSH，但缺少 Node.js。") }
                executable = node; arguments = [cli.resolvingSymlinksInPath().path, "--profile", "acp"]
            } else {
                executable = cli; arguments = ["--profile", "acp"]
            }
        } else if let adapter {
            let entry = adapter.resolvingSymlinksInPath()
            if isJavaScript(adapter) {
                guard let node = candidate.node else { throw PerchError("已找到 ACP 适配器，但缺少 Node.js。") }
                executable = node; arguments = [entry.path]
            } else {
                executable = adapter; arguments = []
            }
        } else { throw PerchError("没有找到此 Agent 的可执行程序。") }
        return ACPConfiguration(executable: executable.path, arguments: arguments, directory: workspace.path,
                                enabled: true, preset: preset)
    }

    private static func installAdapter(_ candidate: Candidate) throws -> URL {
        let files = FileManager.default
        let preset = candidate.preset
        guard let destination = managedAdapter(preset) else { throw PerchError("此 Agent 不需要适配器。") }
        if files.isExecutableFile(atPath: destination.path) { return destination }
        let staging = root.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }

        let release: URL
        if preset == .codex {
            guard let node = candidate.node, let npm = candidate.npm else {
                throw PerchError("安装 Codex 适配器需要 Node.js 和 npm。")
            }
            let staged = staging.appendingPathComponent("package", isDirectory: true)
            try files.createDirectory(at: staged, withIntermediateDirectories: false)
            try run(node, [npm.resolvingSymlinksInPath().path, "install", "--prefix", staged.path,
                           "--registry", "https://registry.npmjs.org", "--no-audit", "--no-fund",
                           "--ignore-scripts", "--save-exact", "\(codexPackage)@\(codexVersion)"],
                    directory: staging, environment: launchEnvironment(node), timeout: 120)
            guard files.isExecutableFile(atPath: staged.appendingPathComponent("node_modules/.bin/codex-acp").path) else {
                throw PerchError("Codex 适配器安装不完整。")
            }
            release = staged
        } else {
            #if arch(arm64)
            let hash = "70b58429c886114e06c808ae7f3fa5367999920d2859eceaff6321aa431cabf0"
            #else
            let hash = "e3a36cbbeb9bd322ece5c8acd032a07858ad50a3a2f6b26a796caf1d8d7c54a5"
            #endif
            let archive = staging.appendingPathComponent("adapter.zip")
            let url = "https://github.com/agentclientprotocol/claude-agent-acp/releases/download/v\(claudeVersion)/\(claudeAsset)"
            let env = ProcessInfo.processInfo.environment
            try run(URL(fileURLWithPath: "/usr/bin/curl"), ["-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                    "--max-filesize", "250000000", "-o", archive.path, url], directory: staging, environment: env, timeout: 120)
            let digest = try SHA256.hash(data: Data(contentsOf: archive, options: .mappedIfSafe))
                .map { String(format: "%02x", $0) }.joined()
            guard digest == hash else { throw PerchError("Claude ACP 适配器校验失败。") }
            release = staging.appendingPathComponent("package", isDirectory: true)
            try run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-q", archive.path, "-d", release.path],
                    directory: staging, environment: env, timeout: 30)
            guard ["claude-agent-acp", "claude"].allSatisfy({
                files.isExecutableFile(atPath: release.appendingPathComponent($0).path)
            }) else { throw PerchError("Claude ACP 适配器安装不完整。") }
        }
        let target = root.appendingPathComponent(preset == .codex ? "codex-\(codexVersion)" : "claude-\(claudeVersion)")
        do { try files.moveItem(at: release, to: target) }
        catch { if !files.isExecutableFile(atPath: destination.path) { throw error } }
        return destination
    }

    static func loginCommand(_ config: ACPConfiguration) -> [String]? {
        // Terminal login uses a temporary command file; never write Keychain values there.
        guard config.environment?.values.contains(where: { $0.secret != nil }) != true else { return nil }
        switch config.preset {
        case .traex: return [config.executable, "login"]
        case .codex:
            // Use the CLI shipped with the adapter so its login is checked in the same Codex home.
            let entry = URL(fileURLWithPath: config.arguments.first ?? config.executable).resolvingSymlinksInPath()
            var directory = entry.deletingLastPathComponent()
            for _ in 0..<7 {
                if directory.lastPathComponent == "node_modules",
                   let cli = find(["codex"], in: [directory.appendingPathComponent(".bin").path]) {
                    return [cli.path, "login"]
                }
                directory.deleteLastPathComponent()
            }
            return find(["codex"], in: searchDirectories(environment: ProcessInfo.processInfo.environment, home: home))
                .map { [$0.path, "login"] }
        case .claude: return [config.executable] + config.arguments + ["--cli", "auth", "login"]
        case .dsh, nil: return nil
        }
    }

    static func claudeNeedsLogin(_ config: ACPConfiguration, environment: [String: String]) -> Bool? {
        guard config.preset == .claude else { return nil }
        let executable = URL(fileURLWithPath: config.executable)
        let status = try? exitStatus(executable, config.arguments + ["--cli", "auth", "status"],
                                     directory: URL(fileURLWithPath: config.directory),
                                     environment: environment, timeout: 5)
        switch status {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }

    private static func run(_ executable: URL, _ arguments: [String], directory: URL,
                            environment: [String: String], timeout: TimeInterval) throws {
        let status = try exitStatus(executable, arguments, directory: directory, environment: environment, timeout: timeout)
        guard status == 0 else {
            throw PerchError("准备 Agent 失败（退出代码 \(status)）。请检查依赖和网络后重试。")
        }
    }

    private static func exitStatus(_ executable: URL, _ arguments: [String], directory: URL,
                                   environment: [String: String], timeout: TimeInterval) throws -> Int32 {
        let process = Process()
        process.executableURL = executable; process.arguments = arguments; process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            process.terminate()
            throw PerchError("准备 Agent 超时，请重试。")
        }
        return process.terminationReason == .exit ? process.terminationStatus : -1
    }
}
