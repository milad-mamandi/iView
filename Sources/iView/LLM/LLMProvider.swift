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
        var cost: Double? = nil
        var generationID: String? = nil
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

/// Server-sent events: frames `data:` blocks per the WHATWG SSE spec (multi-line `data:` joined by `\n`,
/// splitting strictly on `\r\n`, `\n`, or `\r` so literal U+2028/U+2029 inside JSON never split a line).
enum SSE {
    struct Parser {
        private var lineBytes: [UInt8] = []
        private var dataLines: [String] = []
        private var sawCR = false

        mutating func feed(_ bytes: some Sequence<UInt8>) -> [String] {
            var events: [String] = []
            for b in bytes {
                if sawCR {
                    sawCR = false
                    if b == 0x0A { continue }
                }
                if b == 0x0D {
                    sawCR = true
                    flushLine(into: &events)
                } else if b == 0x0A {
                    flushLine(into: &events)
                } else {
                    lineBytes.append(b)
                }
            }
            return events
        }

        mutating func finish() -> [String] {
            var events: [String] = []
            if !lineBytes.isEmpty { flushLine(into: &events) }
            if !dataLines.isEmpty {
                let joined = dataLines.joined(separator: "\n")
                dataLines.removeAll()
                if !joined.isEmpty { events.append(joined) }
            }
            return events
        }

        private mutating func flushLine(into events: inout [String]) {
            let line = String(decoding: lineBytes, as: UTF8.self)
            lineBytes.removeAll(keepingCapacity: true)
            if line.isEmpty {
                if !dataLines.isEmpty {
                    let joined = dataLines.joined(separator: "\n")
                    dataLines.removeAll(keepingCapacity: true)
                    if !joined.isEmpty { events.append(joined) }
                }
                return
            }
            if let p = SSE.payload(line) {
                dataLines.append(p)
            }
        }
    }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 180
        return URLSession(configuration: cfg)
    }()

    static func payload(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let p = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        return p.isEmpty ? nil : p
    }

    static func json(_ s: String) -> [String: Any]? {
        guard let d = s.data(using: .utf8) else { return nil }
        guard let parsed = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            if s.hasPrefix("{") { Log.warning(.llm, "Dropped malformed SSE JSON frame (\(s.count) chars)") }
            return nil
        }
        return parsed
    }

    private static func retryDelay(for status: Int, response: HTTPURLResponse, attempt: Int) -> TimeInterval? {
        guard [429, 502, 503, 529].contains(status), attempt < 2 else { return nil }
        if let raw = response.value(forHTTPHeaderField: "Retry-After"), let sec = Double(raw.trimmingCharacters(in: .whitespaces)), sec > 0 {
            return min(sec, 5)
        }
        let base = 0.4 * pow(2.0, Double(attempt))
        return base + Double.random(in: 0...0.25)
    }

    /// POSTs `body` and feeds each SSE event payload to `handle`, which returns text to emit (or nil).
    static func streamPOST(
        url: URL, headers: [String: String], body: [String: Any],
        usage: LLMUsage? = nil, timeout: TimeInterval = 120,
        handle: @escaping @Sendable (String) throws -> String?
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.timeoutInterval = timeout
                    req.setValue("application/json", forHTTPHeaderField: "content-type")
                    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)

                    var attempt = 0
                    var bytes: URLSession.AsyncBytes!
                    var httpResponse: HTTPURLResponse?
                    while true {
                        try Task.checkCancellation()
                        let (streamBytes, response) = try await session.bytes(for: req)
                        let http = response as? HTTPURLResponse
                        let status = http?.statusCode ?? 0
                        if (200..<300).contains(status) {
                            bytes = streamBytes
                            httpResponse = http
                            break
                        }
                        var errBody = ""
                        for try await byte in streamBytes {
                            errBody.unicodeScalars.append(UnicodeScalar(byte))
                            if errBody.count >= 4000 { break }
                        }
                        if let http, let delay = retryDelay(for: status, response: http, attempt: attempt) {
                            attempt += 1
                            try await Task.sleep(for: .seconds(delay))
                            continue
                        }
                        throw LLMError.http(status, errBody)
                    }
                    _ = httpResponse

                    var parser = Parser()
                    var chunk: [UInt8] = []
                    chunk.reserveCapacity(1024)
                    var sawDone = false
                    var yieldedText = false

                    func processEvents(_ payloads: [String]) throws -> Bool {
                        for p in payloads {
                            try Task.checkCancellation()
                            if p == "[DONE]" { sawDone = true; return true }
                            if let text = try handle(p), !text.isEmpty {
                                yieldedText = true
                                continuation.yield(text)
                            }
                        }
                        return false
                    }

                    for try await byte in bytes {
                        try Task.checkCancellation()
                        chunk.append(byte)
                        if chunk.count >= 1024 || byte == 0x0A || byte == 0x0D {
                            let events = parser.feed(chunk)
                            chunk.removeAll(keepingCapacity: true)
                            if !events.isEmpty, try processEvents(events) { break }
                        }
                    }
                    if !chunk.isEmpty, !sawDone {
                        let events = parser.feed(chunk)
                        if !events.isEmpty { _ = try processEvents(events) }
                    }
                    if !sawDone {
                        let tail = parser.finish()
                        if !tail.isEmpty { _ = try processEvents(tail) }
                    }
                    if let usage, yieldedText, !sawDone, usage.snapshot.stopReason == nil {
                        throw LLMError.badResponse("The response stream ended unexpectedly.")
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
        var attempt = 0
        while true {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if (200..<300).contains(status) {
                guard let obj = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    throw LLMError.badResponse(String(decoding: data, as: UTF8.self))
                }
                return obj
            }
            if let http, let delay = retryDelay(for: status, response: http, attempt: attempt) {
                attempt += 1
                try await Task.sleep(for: .seconds(delay))
                continue
            }
            throw LLMError.http(status, String(decoding: data, as: UTF8.self))
        }
    }
}
