import Foundation

/// JSON-RPC transport only. Session/UI policy belongs to ACPRuntime.
@MainActor
final class ACPConnection {
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let writer = DispatchQueue(label: "dev.perch.acp.stdin")
    private var readers: [Int32: DispatchSourceRead] = [:]
    private var buffer = Data()
    private var nextID = 0
    private var pending: [Int: (continuation: CheckedContinuation<[String: Any], Error>, onResult: (([String: Any]) -> Void)?)] = [:]
    private var timers: [Int: Task<Void, Never>] = [:]
    private(set) var closed = false
    var didClose: ((Error) -> Void)?
    var notification: ((String, [String: Any]) throws -> Void)?
    var request: ((Any, String, [String: Any]) throws -> Void)?

    init(_ configuration: ACPConfiguration, readSecret: (UUID) throws -> String? = { _ in nil }) throws {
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
              onResult: (([String: Any]) -> Void)? = nil) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard !closed else { throw PerchError("Agent 连接已关闭。") }
        nextID += 1
        let id = nextID
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = (continuation, onResult)
            if let timeout {
                timers[id] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: timeout * 1_000_000_000)
                    guard !Task.isCancelled, self?.pending[id] != nil else { return }
                    self?.close(PerchError("Agent 请求超时：\(method)。"))
                }
            }
            send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        }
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
            var data = try JSONSerialization.data(withJSONObject: value)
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
                guard !line.isEmpty, let json = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                      json["jsonrpc"] as? String == "2.0" else { throw PerchError("Agent 返回了无效的 JSON-RPC 消息。") }
                if let method = json["method"] as? String {
                    guard let params = json["params"] as? [String: Any], json["result"] == nil, json["error"] == nil else {
                        throw PerchError("Agent 请求格式无效。")
                    }
                    if let id = json["id"] {
                        guard id is String || (id as? NSNumber).map({ CFGetTypeID($0) != CFBooleanGetTypeID() }) == true else {
                            throw PerchError("Agent 请求 ID 无效。")
                        }
                        if let request { try request(id, method, params) }
                        else { reject(id, code: -32601, message: "Method not found") }
                    } else { try notification?(method, params) }
                } else {
                    guard let number = json["id"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                          number.doubleValue == Double(number.intValue),
                          let reply = pending.removeValue(forKey: number.intValue) else {
                        throw PerchError("Agent 响应 ID 无效。")
                    }
                    timers.removeValue(forKey: number.intValue)?.cancel()
                    if let error = json["error"] as? [String: Any], json["result"] == nil {
                        // Do not surface raw server diagnostics: they can contain credentials.
                        let code = error["code"] as? Int ?? -32603
                        let message = code == -32000 ? ACPConnectionState.loginRequiredMessage :
                            "Agent 请求失败（代码 \(code)），请检查 Agent 的认证与会话配置。"
                        reply.continuation.resume(throwing: PerchError(message))
                    } else if let result = json["result"] as? [String: Any], json["error"] == nil {
                        reply.onResult?(result)
                        reply.continuation.resume(returning: result)
                    } else {
                        reply.continuation.resume(throwing: PerchError("Agent 响应格式无效。"))
                        throw PerchError("Agent 响应格式无效。")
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
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            let child = process
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            }
        }
        for reader in readers.values { reader.cancel() }; readers.removeAll()
        let callback = didClose; didClose = nil
        callback?(error)
    }

    deinit {
        if process.isRunning { process.terminate() }
        try? input.fileHandleForWriting.close()
        for reader in readers.values { reader.cancel() }
    }
}
