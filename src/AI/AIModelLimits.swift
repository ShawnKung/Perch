import Foundation
import CoreFoundation
import CryptoKit

struct AIModelLimits: Codable, Equatable {
    var context: Int?
    var input: Int?
    var output: Int?
    var dynamic: Bool? = nil

    private static func valid(_ number: Int?) -> Int? {
        number.flatMap { (1...16_000_000).contains($0) ? $0 : nil }
    }

    static func discover(_ item: [String: Any]) -> AIModelLimits {
        let metadata = item["metadata"] as? [String: Any] ?? [:]
        let limits = item["limit"] as? [String: Any] ?? [:]
        func field(_ values: Any?...) -> Int? {
            values.compactMap { value -> Int? in
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                return valid(Int(exactly: number.doubleValue))
            }.min()
        }
        let effectiveContext = field(item["effective_context_window"], metadata["effective_context_window"])
        let effectiveInput = field(item["effective_input_limit"], metadata["effective_input_limit"], item["effective_input_tokens"], metadata["effective_input_tokens"])
        let automatic = (item["id"] as? String)?.split(separator: "/").last?.lowercased() == "auto"
            || item["routing"] as? String == "dynamic" || metadata["routing"] as? String == "dynamic"
        if automatic { return AIModelLimits(context: effectiveContext, input: effectiveInput, dynamic: true) }
        return AIModelLimits(
            context: field(effectiveContext, limits["context"], item["context_length"], item["context_window"], metadata["context_window"]),
            input: field(effectiveInput, limits["input"], item["max_input_tokens"], item["prompt_context_window"], metadata["prompt_context_window"]),
            output: field(limits["output"], item["max_output_tokens"], item["max_completion_tokens"], metadata["output_token_limit"]))
    }

    func fillingMissing(from fallback: AIModelLimits?) -> AIModelLimits {
        guard dynamic != true else { return self }
        // A live constraint takes precedence over its equivalent derived from the public window.
        return AIModelLimits(context: context ?? (input == nil ? fallback?.context : nil),
                             input: input ?? (context == nil ? fallback?.input : nil), output: output ?? fallback?.output)
    }

    var hasWindow: Bool { Self.valid(context) != nil || Self.valid(input) != nil }

    func outputReserve(default amount: Int) -> Int {
        min(amount, Self.valid(output) ?? amount,
            Self.valid(context).map { max(1, $0 / 4) } ?? amount)
    }

    func inputBudget(reserving output: Int) -> Int? {
        let limit = [Self.valid(input), Self.valid(context).map { max(0, $0 - output) }].compactMap { $0 }.min()
        return limit.map { $0 - $0 / 10 }
    }

    private static let bundled: [String: [String: AIModelLimits]] = {
        guard let url = Bundle.main.url(forResource: "model-limits", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: AIModelLimits]].self, from: data)) ?? [:]
    }()

    static func catalog(for modelsURL: URL, model: String) -> AIModelLimits? {
        guard modelsURL.scheme == "https", let host = modelsURL.host?.lowercased(),
              modelsURL.port == nil || modelsURL.port == 443,
              model.split(separator: "/").last?.lowercased() != "auto" else { return nil }
        let path = modelsURL.deletingLastPathComponent().path
        let key = host + (path == "/" ? "" : path)
        func lookup(_ endpoint: String) -> AIModelLimits? {
            let digest = SHA256.hash(data: Data(endpoint.utf8)).map { String(format: "%02x", $0) }.joined()
            return bundled[digest]?[model]
        }
        if let exact = lookup(key) { return exact }
        // Some OpenAI-compatible root APIs also accept a /v1 prefix.
        return path == "/v1" ? lookup(host) : nil
    }

    static func fetchItems(_ url: URL, api: AIProtocol, key: String, network: URLSession,
                           timeout: TimeInterval) async throws -> [[String: Any]] {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        api.authorize(&request, key: key)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await network.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw PerchError("模型列表响应无效。") }
        guard (200..<300).contains(http.statusCode) else { throw AIStream.failure(http.statusCode) }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < 2 * 1024 * 1024 else { throw PerchError("模型列表过大，请手动填写模型名称。") }
            data.append(byte)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = (json["data"] ?? json["models"]) as? [[String: Any]], items.count <= 2048 else {
            throw PerchError("接口未返回标准模型列表，可手动填写模型名称。")
        }
        return items
    }
}

enum AIContextCost {
    // shortcut: protocol JSON is a conservative estimate, not a tokenizer; replace when
    // an exact counter is available for the route. Images are not their base64 transport.
    static func tokens(_ value: Any) throws -> Int {
        var images = 0
        func textPayload(_ value: Any) -> Any {
            if let object = value as? [String: Any] {
                switch object["type"] as? String {
                case "image", "input_image", "image_url":
                    images += 1
                    return ["type": "image"]
                default:
                    return object.mapValues(textPayload)
                }
            }
            if let array = value as? [Any] { return array.map(textPayload) }
            return value
        }
        let bytes = try JSONSerialization.data(withJSONObject: textPayload(value), options: .withoutEscapingSlashes).count
        return (bytes + 1) / 2 + images * 4096
    }
}
