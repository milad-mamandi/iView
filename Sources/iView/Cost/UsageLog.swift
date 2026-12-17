import Foundation

/// Model calls made outside any session (profile prep, ready answers, autofill, asking about
/// past sessions, replays and evals), appended to `usage.jsonl` so their cost counts in the
/// all-time total. Calls made during a session, or for one (its report, Copilot QA), are in that
/// session's trace instead, so nothing is counted twice.
///
/// Only the purpose, model and token counts are written, never prompt or response text. The app,
/// the CLI and the MCP server each turn it on at launch (`main.swift`); tests leave it off, so they
/// never write to the data folder.
final class UsageLog: @unchecked Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var t: Date
        /// Links a late cost reconciliation entry back to its call in `SessionCost`.
        var call: String?
        var purpose: String
        var provider: String
        var model: String
        var inputTokens: Int?
        var outputTokens: Int?
        var cacheReadTokens: Int?
        var cacheWriteTokens: Int?
        /// Exact USD cost reported by the provider (when available, e.g. OpenRouter).
        var cost: Double?
        /// "done", "cancelled", "error" or "cost".
        var outcome: String

        private enum CodingKeys: String, CodingKey {
            case t, call, purpose, provider, model, inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens, cost, outcome
        }

        init(t: Date = Date(), call: String? = nil, purpose: String, provider: String, model: String, inputTokens: Int?, outputTokens: Int?,
             cacheReadTokens: Int?, cacheWriteTokens: Int?, cost: Double? = nil, outcome: String) {
            self.t = t
            self.call = call
            self.purpose = purpose
            self.provider = provider
            self.model = model
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
            self.cacheReadTokens = cacheReadTokens
            self.cacheWriteTokens = cacheWriteTokens
            self.cost = cost
            self.outcome = outcome
        }

        /// The entry as the trace events `SessionCost` prices.
        var traceEvents: [TraceEvent] {
            let id = call ?? UUID().uuidString
            if outcome == "cost" {
                var data: [String: TraceValue] = [
                    "call": .string(id), "inputTokens": .n(inputTokens), "outputTokens": .n(outputTokens),
                    "cacheReadTokens": .n(cacheReadTokens), "cacheWriteTokens": .n(cacheWriteTokens),
                ]
                if let cost { data["cost"] = .number(cost) }
                return [TraceEvent(t: t, ms: 0, type: TraceType.llmCost, answerID: nil, data: data)]
            }
            let end = outcome == "error" ? TraceType.llmError : outcome == "cancelled" ? TraceType.llmCancelled : TraceType.llmDone
            var endData: [String: TraceValue] = [
                "call": .string(id), "inputTokens": .n(inputTokens), "outputTokens": .n(outputTokens),
                "cacheReadTokens": .n(cacheReadTokens), "cacheWriteTokens": .n(cacheWriteTokens),
            ]
            if let cost { endData["cost"] = .number(cost) }
            return [
                TraceEvent(t: t, ms: 0, type: TraceType.llmCall, answerID: nil, data: [
                    "call": .string(id), "purpose": .string(purpose), "provider": .string(provider), "model": .string(model),
                ]),
                TraceEvent(t: t, ms: 0, type: end, answerID: nil, data: endData),
            ]
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _shared: UsageLog?
    /// The log calls are recorded to; nil (tests) records nothing.
    static var shared: UsageLog? {
        get { lock.withLock { _shared } }
        set { lock.withLock { _shared = newValue } }
    }

    private let fixedURL: URL?
    private let queue = DispatchQueue(label: "app.iview.usage")
    private let callbackLock = NSLock()
    nonisolated(unsafe) private var _didRecord: (@Sendable () -> Void)?
    /// Called (on any thread) after an entry is written, so open windows can refresh totals.
    var didRecord: (@Sendable () -> Void)? {
        get { callbackLock.withLock { _didRecord } }
        set { callbackLock.withLock { _didRecord = newValue } }
    }

    /// `url` defaults to `usage.jsonl` in the current data folder.
    init(url: URL? = nil) { fixedURL = url }

    var url: URL { fixedURL ?? Store.root.appendingPathComponent("usage.jsonl") }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func record(_ entry: Entry) {
        let url = self.url
        queue.async { [self] in
            guard var line = try? Self.encoder.encode(entry) else { return }
            line.append(0x0A)
            // O_APPEND keeps whole lines intact when the app, CLI and MCP server write at once.
            let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
            guard fd >= 0 else { Log.error(.storage, "Couldn't open the usage log"); return }
            let wroteAll = Store.writeAllPOSIX(fd, line)
            close(fd)
            if wroteAll {
                OwnWrites.shared.note(url)
                didRecord?()
            } else {
                Log.error(.storage, "Failed to write to the usage log")
            }
        }
    }

    /// Waits for pending writes (tests).
    func flush() { queue.sync {} }

    /// Every readable entry; damaged lines are skipped.
    static func read(_ url: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }

    /// The cost of everything logged, priced like a session.
    static func cost(_ url: URL, prices: PriceBook) -> SessionCost {
        SessionCost(events: read(url).flatMap(\.traceEvents), prices: prices)
    }
}

extension UsageLog.Entry {
    /// Tolerant: a line written by a newer or older version still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = (try? c.decode(Date.self, forKey: .t)) ?? .distantPast
        call = try? c.decode(String.self, forKey: .call)
        purpose = (try? c.decode(String.self, forKey: .purpose)) ?? "other"
        provider = (try? c.decode(String.self, forKey: .provider)) ?? ""
        model = try c.decode(String.self, forKey: .model)
        inputTokens = try? c.decode(Int.self, forKey: .inputTokens)
        outputTokens = try? c.decode(Int.self, forKey: .outputTokens)
        cacheReadTokens = try? c.decode(Int.self, forKey: .cacheReadTokens)
        cacheWriteTokens = try? c.decode(Int.self, forKey: .cacheWriteTokens)
        cost = (try? c.decode(Double.self, forKey: .cost)).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        outcome = (try? c.decode(String.self, forKey: .outcome)) ?? "done"
    }
}
