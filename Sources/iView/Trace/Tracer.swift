import CryptoKit
import Foundation

/// Append-only journal of everything that happened in one session:
/// `traces/<sessionID>/trace.jsonl`, plus deduplicated large texts in `blobs/<sha256>.txt`.
///
/// Every event is written and flushed straight away on a serial queue, so a crash keeps
/// everything up to the last event. Safe to call from any thread.
final class Tracer: @unchecked Sendable {
    let sessionID: UUID
    let start: Date
    let dir: URL

    private let queue = DispatchQueue(label: "app.iview.trace")
    private var handle: FileHandle?
    private var knownBlobs: Set<String> = []
    private var closed = false
    /// Events that cost money (model calls, transcription), kept in memory for the live estimate.
    private let costLock = NSLock()
    private var costLog: [TraceEvent] = []

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(Tracer.timestamp.string(from: date))
        }
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let date = Tracer.timestamp.date(from: s) ?? ISO8601DateFormatter().date(from: s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "Bad date \(s)"))
        }
        return d
    }()

    nonisolated(unsafe) static let timestamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func directory(for sessionID: UUID) -> URL {
        Store.dir("traces").appendingPathComponent(sessionID.uuidString, isDirectory: true)
    }

    static func traceURL(for sessionID: UUID) -> URL { directory(for: sessionID).appendingPathComponent("trace.jsonl") }

    /// Opens (or continues) the journal for `sessionID`.
    init(sessionID: UUID, start: Date = Date(), directory: URL? = nil) {
        self.sessionID = sessionID
        self.start = start
        dir = directory ?? Self.directory(for: sessionID)
        let fm = FileManager.default
        try? fm.createDirectory(at: dir.appendingPathComponent("blobs"), withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("trace.jsonl")
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        handle = try? FileHandle(forUpdating: url)
        if let h = handle, let end = try? h.seekToEnd(), end > 0 {
            // A crash can leave a half-written last line; start the next event on a fresh line.
            try? h.seek(toOffset: end - 1)
            if (try? h.read(upToCount: 1)) != Data([0x0A]) { try? h.write(contentsOf: Data([0x0A])) }
            _ = try? h.seekToEnd()
        }
        if let names = try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("blobs").path) {
            knownBlobs = Set(names.map { ($0 as NSString).deletingPathExtension })
        }
    }

    /// Appends an event. `at` defaults to now.
    func log(_ type: String, answerID: UUID? = nil, at: Date = Date(), _ data: [String: TraceValue] = [:]) {
        let event = TraceEvent(t: at, ms: Int(at.timeIntervalSince(start) * 1000), type: type, answerID: answerID, data: data)
        if SessionCost.relevantTypes.contains(type) {
            // Without the (large) prompt and response hashes; costing needs only ids, models and tokens.
            var light = event
            light.data = data.filter { !["system", "messages", "response", "settings", "prompts", "profile"].contains($0.key) }
            costLock.withLock { costLog.append(light) }
        }
        queue.async { [self] in
            guard !closed, let handle, var line = try? Self.encoder.encode(event) else { return }
            line.append(0x0A)
            do { try handle.write(contentsOf: line) } catch { Log.error(.trace, "Trace write failed: \(error.localizedDescription)") }
        }
    }

    /// Stores `text` once and returns its hash, for referencing from events.
    @discardableResult
    func blob(_ text: String) -> String {
        let hash = Self.hash(text)
        queue.async { [self] in
            guard !knownBlobs.contains(hash) else { return }
            knownBlobs.insert(hash)
            let url = dir.appendingPathComponent("blobs/\(hash).txt")
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
        return hash
    }

    /// The cost-relevant events logged through this tracer (since it was opened).
    var costEvents: [TraceEvent] { costLock.withLock { costLog } }

    /// Waits for pending writes (tests, session stop).
    func flush() { queue.sync {} }

    func close() {
        queue.sync {
            try? handle?.synchronize()
            try? handle?.close()
            handle = nil
            closed = true
        }
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Reading

    /// Every readable event; a line cut short by a crash is skipped.
    static func read(_ sessionID: UUID) -> [TraceEvent] {
        guard let data = try? Data(contentsOf: traceURL(for: sessionID)) else { return [] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [TraceEvent] {
        data.split(separator: 0x0A).compactMap { try? decoder.decode(TraceEvent.self, from: Data($0)) }
    }

    static func blob(_ sessionID: UUID, _ hash: String) -> String? {
        guard !hash.isEmpty, hash.allSatisfy(\.isHexDigit) else { return nil }
        let url = directory(for: sessionID).appendingPathComponent("blobs/\(hash).txt")
        return (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func exists(_ sessionID: UUID) -> Bool {
        FileManager.default.fileExists(atPath: traceURL(for: sessionID).path)
    }

    static func delete(_ sessionID: UUID) {
        try? FileManager.default.removeItem(at: directory(for: sessionID))
    }

    /// Session IDs that have a trace folder.
    static func allSessionIDs() -> [UUID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Store.dir("traces").path)) ?? []
        return names.compactMap(UUID.init(uuidString:))
    }
}

/// The tracer of the session in progress, reachable from code that has no `AppState`
/// (LLM calls, transcript, audio). Nil between sessions.
enum Trace {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _current: Tracer?
    /// Work for a past session (its report, Copilot QA) logs into that session's trace instead,
    /// even while another session is running: `Trace.$scoped.withValue(tracer) { … }`.
    @TaskLocal static var scoped: Tracer?

    static var current: Tracer? {
        get { scoped ?? lock.withLock { _current } }
        set { lock.withLock { _current = newValue } }
    }

    /// Runs post-session work (a report, Copilot QA) with its model calls traced into session `id`.
    static func into<T>(session id: UUID, start: Date, _ work: () async throws -> T) async rethrows -> T {
        let tracer = Tracer(sessionID: id, start: start)
        defer { tracer.close() }
        return try await $scoped.withValue(tracer) { try await work() }
    }

    static func log(_ type: String, answerID: UUID? = nil, _ data: [String: TraceValue] = [:]) {
        current?.log(type, answerID: answerID, data)
    }

    static func blob(_ text: String) -> TraceValue {
        guard let t = current else { return .null }
        return .string(t.blob(text))
    }
}
