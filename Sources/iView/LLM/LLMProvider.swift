import Foundation

struct LLMImage: Hashable {
    var data: Data
    var mediaType: String = "image/png"
    var base64: String { data.base64EncodedString() }
}

struct LLMMessage: Hashable {
    enum Role: String { case user, assistant }
    var role: Role
    var text: String
    var images: [LLMImage] = []

    static func user(_ text: String, images: [LLMImage] = []) -> LLMMessage { .init(role: .user, text: text, images: images) }
    static func assistant(_ text: String) -> LLMMessage { .init(role: .assistant, text: text) }
}

/// How much the model should think. Live answers use `.low` so the first words arrive fast.
enum LLMEffort: String { case low, medium, high }

struct LLMRequest {
    var system: String
    var messages: [LLMMessage]
    var maxTokens: Int = 4096
    var effort: LLMEffort = .low
    /// Turn reasoning off where the model allows it (used for classification and the instant line).
    var minimalLatency: Bool = false
    /// Filled in by the provider with token usage and the stop reason (set by `LLMService`).
    var usage: LLMUsage?
}

/// Token usage, stop reason and served model reported by a provider stream.
final class LLMUsage: @unchecked Sendable {
    struct Snapshot: Equatable, Sendable {
        var inputTokens: Int?
        var outputTokens: Int?
        var cacheReadTokens: Int?
        var cacheWriteTokens: Int?
        var stopReason: String?
        var servedModel: String?
    }

    private let lock = NSLock()
    private var value = Snapshot()

    var snapshot: Snapshot { lock.withLock { value } }
    func update(_ change: (inout Snapshot) -> Void) { lock.withLock { change(&value) } }
}

extension Optional where Wrapped == LLMUsage {
    /// Lets parsers write `usage.set { ... }` whether or not a sink was attached.
    func set(_ change: (inout LLMUsage.Snapshot) -> Void) { self?.update(change) }
}

enum LLMError: LocalizedError {
    case missingKey(ProviderID)
    case http(Int, String)
    case refused(String?)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingKey(let p): "No API key set for \(p.label). Add it in Settings → AI Providers."
        case .http(let code, let body): "HTTP \(code): \(body.prefix(400))"
        case .refused(let cat): "The model declined this request\(cat.map { " (\($0))" } ?? "")."
        case .badResponse(let s): "Unexpected response: \(s.prefix(300))"
        }
    }
}

protocol LLMProvider: Sendable {
    func stream(_ request: LLMRequest, model: String) -> AsyncThrowingStream<String, Error>
    func listModels() async throws -> [String]
}

extension LLMProvider {
    func complete(_ request: LLMRequest, model: String) async throws -> String {
        var out = ""
        for try await chunk in stream(request, model: model) { out += chunk }
        return out
    }
}

/// Server-sent events: every provider here sends one JSON object per `data:` line.
enum SSE {
    static func payload(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let p = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        return p.isEmpty ? nil : p
    }

    static func json(_ s: String) -> [String: Any]? {
        guard let d = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    /// POSTs `body` and feeds each `data:` payload to `handle`, which returns text to emit
    /// (or nil). Throws on non-2xx with the response body for diagnostics.
    static func streamPOST(
        url: URL, headers: [String: String], body: [String: Any],
        handle: @escaping @Sendable (String) throws -> String?
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.timeoutInterval = 120
                    req.setValue("application/json", forHTTPHeaderField: "content-type")
                    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        var errBody = ""
                        for try await line in bytes.lines { errBody += line; if errBody.count > 4000 { break } }
                        throw LLMError.http(status, errBody)
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard let p = payload(line) else { continue }
                        if p == "[DONE]" { break }
                        if let text = try handle(p), !text.isEmpty { continuation.yield(text) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func getJSON(url: URL, headers: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw LLMError.http(status, String(decoding: data, as: UTF8.self)) }
        guard let obj = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw LLMError.badResponse(String(decoding: data, as: UTF8.self))
        }
        return obj
    }
}
