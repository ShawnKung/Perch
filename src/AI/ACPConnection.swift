import Foundation

/// JSON-RPC transport only. Session/UI policy belongs to ACPRuntime.
@MainActor
final class ACPConnection {
    private let process = Process()
    private let preset: ACPDiscovery.Preset?
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let writer = DispatchQueue(label: "dev.perch.acp.stdin")
    private var readers: [Int32: DispatchSourceRead] = [:]
    private var buffer = Data()
    private var nextID = 0
    private var pending: [Int: (continuation: CheckedContinuation<[String: Any], Error>, onResult: (([String: Any]) throws -> Void)?)] = [:]
    private var timers: [Int: Task<Void, Never>] = [:]
    private(set) var closed = false
    var didClose: ((Error) -> Void)?
    var notification: ((String, [String: Any]) throws -> Void)?
    var request: ((Any, String, [String: Any]) throws -> Void)?

    init(_ configuration: ACPConfiguration, readSecret: (UUID) throws -> String? = { _ in nil }) throws {
        preset = configuration.preset
        try configuration.validate(checkExecutable: true)
        guard configuration.enabled else { throw PerchError("请先在设置中保存并启用此 Agent。") }
        let executable = URL(fileURLWithPath: configuration.executable)
        process.executableURL = executable
        process.arguments = configuration.arguments
        process.currentDirectoryURL = URL(fileURLWithPath: configuration.directory, isDirectory: true)
        if configuration.preset != nil || configuration.environment?.isEmpty == false {
            process.environment = try configuration.launchEnvironment(readSecret: readSecret)
        }
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        // A child closing stdin must fail the write, never deliver SIGPIPE to Perch.
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw PerchError("无法配置 Agent 输入管道。")
        }
        // Agent authentication stays in its native configuration. Never copy Perch keys.
        try process.run()
        drain(output.fileHandleForReading, protocolStream: true)
        drain(errors.fileHandleForReading, protocolStream: false)
    }

    static let dshOfficialCredentialMissing = "DSH 未找到 DeepSeek 官方 API 的凭据。请检查 DSH 的凭据配置，或在 Agent 设置中添加所需密钥。"
    // Older DSH builds expose these diagnostics only in -32603's message.
    private static let dshLegacyDiagnostics: [(markers: [String], guidance: String)] = [
        (["llm-deepseek: no API key for provider route", "provider route \"deepseek-official\""], dshOfficialCredentialMissing),
        (["llm-deepseek: no API key for provider route"],
         "DSH 未找到模型服务的凭据。请检查 DSH 的凭据配置，或在 AI 设置中为 Agent 添加所需的密钥环境变量。"),
        (["unknown prompt variable", "deployment:persona-"],
         "DSH 提示词引用了未注册的变量。请检查 DSH 当前 profile 的提示词配置，修正后重新连接。")
    ]

    static func errorMessage(code: Int, raw: String?, preset: ACPDiscovery.Preset?) -> String {
        if code == -32000 { return ACPConnectionState.loginRequiredMessage }
        if code == -32603, preset == .dsh, let raw, raw.utf8.count <= 16384,
           let match = dshLegacyDiagnostics.first(where: { $0.markers.allSatisfy { raw.contains($0) } }) {
            return match.guidance
        }
        return "Agent 请求失败（代码 \(code)）。请检查 Agent 的配置和运行状态。"
    }

    private func drain(_ handle: FileHandle, protocolStream: Bool) {
        let descriptor = handle.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            // Foundation read(upToCount:) waits to fill its buffer on macOS pipes.
            // Read only available bytes, keeping partial JSON lines in receive().
            var bytes = [UInt8](repeating: 0, count: 65536)
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count < 0 && [EAGAIN, EINTR].contains(errno) { return }
            let data = count > 0 ? Data(bytes.prefix(count)) : nil
            let consumed = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { [weak self] in
                if let data {
                    if protocolStream { self?.receive(data) }
                } else if protocolStream {
                    self?.close(PerchError("Agent 连接已关闭，回答可能不完整。"))
                } else {
                    self?.readers.removeValue(forKey: descriptor)?.cancel()
                }
                consumed.signal()
            }
            consumed.wait()
        }
        // Cancellation waits for the active handler before closing/reusing the fd.
        source.setCancelHandler { try? handle.close() }
        readers[descriptor] = source
        source.resume()
    }

    func call(_ method: String, _ params: [String: Any], timeout: UInt64? = 30,
              onResult: (([String: Any]) throws -> Void)? = nil) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard !closed else { throw PerchError("Agent 连接已关闭。") }
        nextID += 1
        let id = nextID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = (continuation, onResult)
                if let timeout {
                    timers[id] = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: timeout * 1_000_000_000)
                        guard !Task.isCancelled, self?.pending[id] != nil else { return }
                        let error = PerchError("Agent 请求超时：\(method)。")
                        if method == "initialize" { self?.close(error) }
                        else { self?.failRequest(id, error) }
                    }
                }
                send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            }
        } onCancel: {
            // The prompt waits for ACP's session/cancel acknowledgement or its grace timer.
            if method != "session/prompt" {
                Task { @MainActor in self.failRequest(id, CancellationError()) }
            }
        }
    }

    private func failRequest(_ id: Int, _ error: Error) {
        timers.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.continuation.resume(throwing: error)
    }

    func notify(_ method: String, _ params: [String: Any]) {
        send(["jsonrpc": "2.0", "method": method, "params": params])
    }
    func reply(_ id: Any, result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }
    func reject(_ id: Any, code: Int, message: String) {
        send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private func send(_ value: [String: Any]) {
        guard !closed else { return }
        do {
            var data = try JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes)
            guard data.count <= 20 * 1024 * 1024 else { throw PerchError("Agent 请求超过大小限制。") }
            data.append(10)
            let handle = input.fileHandleForWriting
            writer.async { [weak self] in
                do { try handle.write(contentsOf: data) }
                catch { DispatchQueue.main.async { self?.close(PerchError("无法写入 Agent 连接。")) } }
            }
        } catch { close(error) }
    }

    private func receive(_ data: Data) {
        guard !closed else { return }
        buffer.append(data)
        do {
            while let newline = buffer.firstIndex(of: 10) {
                let line = buffer.prefix(upTo: newline)
                guard line.count <= 2 * 1024 * 1024 else { throw PerchError("Agent 响应超过大小限制。") }
                buffer.removeSubrange(...newline)
                guard !line.isEmpty, let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                      json["jsonrpc"] as? String == "2.0" else { continue }
                if let method = json["method"] as? String {
                    guard let params = json["params"] as? [String: Any], json["result"] == nil, json["error"] == nil else {
                        continue
                    }
                    if let id = json["id"], !(id is NSNull) {
                        guard id is String || (id as? NSNumber).map({ CFGetTypeID($0) != CFBooleanGetTypeID() }) == true else {
                            continue
                        }
                        if let request {
                            do { try request(id, method, params) }
                            catch { reject(id, code: -32602, message: "Invalid params") }
                        } else { reject(id, code: -32601, message: "Method not found") }
                    } else { try? notification?(method, params) }
                } else {
                    guard let number = json["id"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                          number.doubleValue == Double(number.intValue),
                          let reply = pending.removeValue(forKey: number.intValue) else { continue }
                    timers.removeValue(forKey: number.intValue)?.cancel()
                    if let error = json["error"] as? [String: Any], json["result"] == nil {
                        // Do not surface raw server diagnostics: they can contain credentials.
                        let code = error["code"] as? Int ?? -32603
                        let message = Self.errorMessage(code: code, raw: error["message"] as? String, preset: preset)
                        reply.continuation.resume(throwing: PerchError(message))
                    } else if let result = json["result"] as? [String: Any], json["error"] == nil {
                        do {
                            try reply.onResult?(result)
                            reply.continuation.resume(returning: result)
                        } catch { reply.continuation.resume(throwing: error) }
                    } else {
                        reply.continuation.resume(throwing: PerchError("Agent 响应格式无效。"))
                    }
                }
            }
            guard buffer.count <= 2 * 1024 * 1024 else { throw PerchError("Agent 响应超过大小限制。") }
        } catch { close(error) }
    }

    func close(_ error: Error = CancellationError()) {
        guard !closed else { return }
        closed = true; buffer.removeAll(); notification = nil; request = nil
        for timer in timers.values { timer.cancel() }; timers.removeAll()
        let waiting = pending; pending.removeAll()
        for reply in waiting.values { reply.continuation.resume(throwing: error) }
        Self.stopProcess(process, input: input.fileHandleForWriting, writer: writer)
        for reader in readers.values { reader.cancel() }; readers.removeAll()
        let callback = didClose; didClose = nil
        callback?(error)
    }

    private nonisolated static func stopProcess(_ process: Process, input: FileHandle, writer: DispatchQueue) {
        // FileHandle can raise an Objective-C exception when close races a write.
        writer.async { try? input.close() }
        // Terminate independently so a child that stopped reading unblocks the writer.
        if process.isRunning {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    deinit {
        if !closed { Self.stopProcess(process, input: input.fileHandleForWriting, writer: writer) }
        for reader in readers.values { reader.cancel() }
    }
}
