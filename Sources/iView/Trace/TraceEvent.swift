import Foundation

/// A JSON value for trace event payloads.
enum TraceValue: Codable, Hashable, Sendable {
    case string(String), number(Double), bool(Bool), null
    case array([TraceValue]), object([String: TraceValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([TraceValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: TraceValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// Converts a JSONSerialization-style value.
    init(any: Any?) {
        switch any {
        case nil, is NSNull: self = .null
        case let n as NSNumber:
            self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map { TraceValue(any: $0) })
        case let o as [String: Any]: self = .object(o.mapValues { TraceValue(any: $0) })
        default: self = .string(String(describing: any!))
        }
    }

    /// Any Encodable value, round-tripped through JSON.
    static func encoding<T: Encodable>(_ value: T) -> TraceValue {
        guard let data = try? Store.encoder.encode(value),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return .null }
        return TraceValue(any: obj)
    }

    var string: String? { if case .string(let s) = self { s } else { nil } }
    var double: Double? { if case .number(let n) = self { n } else { nil } }
    var int: Int? {
        guard let d = double, d.isFinite, d >= Double(Int.min), d < Double(Int.max) else { return nil }
        return Int(d)
    }
    var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    var object: [String: TraceValue]? { if case .object(let o) = self { o } else { nil } }
    var uuid: UUID? { string.flatMap(UUID.init(uuidString:)) }
}

extension TraceValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByNilLiteral {
    init(stringLiteral v: String) { self = .string(v) }
    init(integerLiteral v: Int) { self = .number(Double(v)) }
    init(floatLiteral v: Double) { self = .number(v) }
    init(booleanLiteral v: Bool) { self = .bool(v) }
    init(nilLiteral: ()) { self = .null }
}

extension TraceValue {
    static func s(_ v: String?) -> TraceValue { v.map { .string($0) } ?? .null }
    static func n(_ v: Int?) -> TraceValue { v.map { .number(Double($0)) } ?? .null }
    static func n(_ v: Double?) -> TraceValue { v.map { .number($0) } ?? .null }
    static func id(_ v: UUID?) -> TraceValue { v.map { .string($0.uuidString) } ?? .null }
}

/// One line of a session's trace journal.
struct TraceEvent: Codable, Hashable, Sendable {
    var t: Date
    /// Milliseconds since the session started.
    var ms: Int
    var type: String
    var answerID: UUID?
    var data: [String: TraceValue]

    subscript(_ key: String) -> TraceValue? { data[key] }
}

/// Event type names, shared by writers, the signal detector, the debrief and replay.
enum TraceType {
    static let sessionStart = "session.start", sessionStop = "session.stop"
    static let sttFinal = "stt.final", sttTurnEnd = "stt.turnEnd", sttTurnHeld = "stt.turnHeld", sttEngine = "stt.engine", audioSilent = "audio.silent"
    static let audioStart = "audio.start"
    static let detectSkip = "detect.skip", detectCall = "detect.call", detectResult = "detect.result", detectError = "detect.error"
    static let llmCall = "llm.call", llmFirst = "llm.first", llmDone = "llm.done", llmError = "llm.error", llmCancelled = "llm.cancelled", llmCost = "llm.cost"
    static let answerStart = "answer.start", answerDone = "answer.done", answerFailed = "answer.failed"
    static let answerCancelled = "answer.cancelled", answerVerify = "answer.verify", answerRefine = "answer.refine"
    static let answerReady = "answer.ready", answerUpdate = "answer.update"
    static let contextLocal = "context.local", contextProfile = "context.profile", contextProject = "context.project", contextDirective = "context.directive"
    static let uiAction = "ui.action", teleprompter = "teleprompter", notice = "notice"
    static let flag = "flag", flagUpdate = "flag.update"
}
