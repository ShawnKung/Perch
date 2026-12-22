import Foundation
import Network

/// A per-session Streamable HTTP MCP endpoint. It grants read-only access only
/// while a turn is active; navigation and scrolling are scoped to Agent pages.
@MainActor
final class ACPBrowserServer {
    private var listener: NWListener?
    private var clients: [UUID: NWConnection] = [:]
    private let token = UUID().uuidString + UUID().uuidString
    private var port: UInt16?
    var pages: AIBrowserAccess?

    func start() async throws -> [String: Any] {
        if let port { return descriptor(port) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        return try await withCheckedThrowingContinuation { continuation in
            var waiting: CheckedContinuation<[String: Any], Error>? = continuation
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                switch state {
                case .ready:
                    if let port = listener?.port?.rawValue, let self {
                        self.port = port; waiting?.resume(returning: self.descriptor(port)); waiting = nil
                    }
                case .failed, .cancelled:
                    waiting?.resume(throwing: PerchError("无法启动本机网页工具。")); waiting = nil
                default: break
                }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [connection] in
                guard let self, self.clients.count < 8 else { connection.cancel(); return }
                let id = UUID(); self.clients[id] = connection
                connection.start(queue: .main)
                self.receive(connection, id: id, buffer: Data())
                Task { [weak self, weak connection] in
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    guard let self, self.clients.removeValue(forKey: id) != nil else { return }
                    connection?.cancel()
                }
                }
            }
            listener.start(queue: .main)
        }
    }

    private func descriptor(_ port: UInt16) -> [String: Any] {
        ["type": "http", "name": "perch-browser", "url": "http://127.0.0.1:\(port)/mcp",
         "headers": [["name": "Authorization", "value": "Bearer \(token)"]]]
    }

    private func receive(_ connection: NWConnection, id: UUID, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            Task { @MainActor in
            guard let self, self.clients[id] != nil else { return }
            var buffer = buffer; if let data { buffer.append(data) }
            guard buffer.count <= 262144 else { self.respond(connection, id: id, status: 413); return }
            guard let split = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if complete || error != nil { self.respond(connection, id: id, status: 400) }
                else { self.receive(connection, id: id, buffer: buffer) }
                return
            }
            guard split.lowerBound <= 8192,
                  let header = String(data: buffer.prefix(upTo: split.lowerBound), encoding: .utf8) else {
                self.respond(connection, id: id, status: 400); return
            }
            let lines = header.components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1).map(String.init)
                guard pair.count == 2, headers[pair[0].lowercased()] == nil else {
                    self.respond(connection, id: id, status: 400); return
                }
                headers[pair[0].lowercased()] = pair[1].trimmingCharacters(in: .whitespaces)
            }
            guard headers["authorization"] == "Bearer \(self.token)", headers["origin"] == nil,
                  headers["host"] == "127.0.0.1:\(self.port ?? 0)" else {
                self.respond(connection, id: id, status: 403); return
            }
            guard lines.first == "POST /mcp HTTP/1.1" else { self.respond(connection, id: id, status: 405); return }
            guard headers["transfer-encoding"] == nil,
                  headers["content-type"]?.lowercased().hasPrefix("application/json") == true,
                  let length = headers["content-length"].flatMap(Int.init), (0...250000).contains(length) else {
                self.respond(connection, id: id, status: 400); return
            }
            let body = buffer.suffix(from: split.upperBound)
            guard body.count >= length else {
                if complete || error != nil { self.respond(connection, id: id, status: 400) }
                else { self.receive(connection, id: id, buffer: buffer) }
                return
            }
            guard body.count == length else { self.respond(connection, id: id, status: 400); return }
            Task { [weak self] in await self?.handle(Data(body), connection: connection, id: id) }
            }
        }
    }

    private func handle(_ body: Data, connection: NWConnection, id: UUID) async {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              json["jsonrpc"] as? String == "2.0", let method = json["method"] as? String else {
            respond(connection, id: id, status: 400); return
        }
        guard let rpcID = json["id"] else { respond(connection, id: id, status: 202); return }
        var response: [String: Any] = ["jsonrpc": "2.0", "id": rpcID]
        let params = json["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            response["result"] = ["protocolVersion": ["2024-11-05", "2025-03-26", "2025-06-18"].contains(requested) ? requested : "2025-03-26",
                "capabilities": ["tools": [:]], "serverInfo": ["name": "Perch Browser", "version": "1"]]
        case "ping": response["result"] = [:] as [String: Any]
        case "tools/list":
            let definitions = [AIPageToolStream.definition(protocol: .anthropic)] +
                AIPageToolStream.navigationDefinitions(protocol: .anthropic)
            response["result"] = ["tools": definitions.map { definition -> [String: Any] in
                let name = definition["name"] as? String ?? ""
                return ["name": name, "description": definition["description"] ?? "",
                        "inputSchema": definition["input_schema"] ?? [:],
                        "annotations": ["readOnlyHint": name == "get_page_html" || name == "read_page",
                                        "destructiveHint": false, "openWorldHint": name != "get_page_html"]]
            }]
        case "tools/call":
            do {
                guard let name = params["name"] as? String, let pages,
                      name == "get_page_html" || (pages.canNavigate && AIBrowserAccess.navigationTools.contains(name)) else {
                    throw PerchError("本轮未授权读取网页。")
                }
                let data = try JSONSerialization.data(withJSONObject: params["arguments"] as? [String: Any] ?? [:])
                let call = AIPageToolCall(id: UUID().uuidString, name: name, arguments: String(decoding: data, as: UTF8.self))
                let result = try await pages.result(call)
                let payload = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any]
                response["result"] = ["content": [["type": "text", "text": result]],
                                      "isError": payload?["error"] is String || payload?["status"] as? String == "load_failed"]
            } catch {
                response["result"] = ["content": [["type": "text", "text": (error as? PerchError)?.message ?? "本轮网页授权已结束。"]], "isError": true]
            }
        default: response["error"] = ["code": -32601, "message": "Method not found"]
        }
        respond(connection, id: id, status: 200, body: (try? JSONSerialization.data(withJSONObject: response)) ?? Data())
    }

    private func respond(_ connection: NWConnection, id: UUID, status: Int, body: Data = Data()) {
        let heading = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Response")\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(heading.utf8) + body, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in connection.cancel(); self?.clients.removeValue(forKey: id) }
        })
    }

    func close() {
        pages?.invalidate(); pages = nil
        listener?.cancel(); listener = nil; port = nil
        for connection in clients.values { connection.cancel() }; clients.removeAll()
    }
    deinit { listener?.cancel(); for connection in clients.values { connection.cancel() } }
}
