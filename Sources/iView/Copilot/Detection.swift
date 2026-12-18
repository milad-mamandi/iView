import Foundation

/// The decision about whether an interviewer turn needs an answer (see "Detection" in GLOSSARY.md).
/// `QuestionDetector.decide` makes it the same way live, in replay and in evals.
///
/// It's recorded in the trace as `detect.skip`, `detect.result` or `detect.error` (`trace`), and read
/// back by `init?(event:)`, which also understands traces written before this type existed.
enum Detection: Equatable, Sendable {
    enum SkipReason: String, Sendable {
        case autoAnswerOff, trivial, lowScore, emptyTranscript, userStreamActive
    }

    /// Not sent to the model (or nothing to send).
    case skipped(SkipReason)
    /// The model said no answer is needed.
    case noQuestion
    /// The same question as the most recent answer's, so it isn't answered again.
    case repeatQuestion(question: String)
    case answered(question: String, mode: InterviewMode, isFollowUp: Bool, continuesPreviousQuestion: Bool? = nil)
    /// The model failed, but the turn plainly asked something (or Answer now was pressed): answer the turn as said.
    case fallback(question: String, error: String)
    case failed(String)
    /// No decision was recorded for the turn.
    case unknown

    /// Whether this decision leads to an answer.
    var answers: Bool {
        switch self {
        case .answered, .fallback: true
        default: false
        }
    }

    /// A failed or unrecorded decision supplies no evidence about whether a question needed an answer.
    var isAvailable: Bool {
        switch self {
        case .failed, .unknown: false
        default: true
        }
    }

    var text: String {
        switch self {
        case .skipped(let r): "skipped (\(r.rawValue))"
        case .noQuestion: "no question"
        case .repeatQuestion: "repeat of the last question"
        case .answered(let q, let m, _, _): "answered “\(q)” [\(m.rawValue)]"
        case .fallback(let q, let e): "answered “\(q)” after detection failed (\(e))"
        case .failed(let e): "failed: \(e)"
        case .unknown: "not recorded"
        }
    }
}

// MARK: Trace encoding

extension Detection {
    /// The event that records this decision for `turn` (a skip also records the turn's heuristic score).
    /// Callers add `utterance`, `force` (Answer now), `ms` and `answer`.
    func trace(turn: String?) -> (type: String, data: [String: TraceValue]) {
        var (type, data) = traceFields
        if type == TraceType.detectSkip, let turn { data["score"] = .n(QuestionDetector.heuristicScore(turn)) }
        return (type, data)
    }

    private var traceFields: (type: String, data: [String: TraceValue]) {
        switch self {
        case .skipped(.emptyTranscript):
            (TraceType.detectResult, ["action": "emptyTranscript"])
        case .skipped(let r):
            (TraceType.detectSkip, ["reason": .string(r.rawValue)])
        case .noQuestion:
            (TraceType.detectResult, ["action": "noQuestion", "needsAnswer": false])
        case .repeatQuestion(let q):
            (TraceType.detectResult, ["action": "similarToLast", "needsAnswer": true, "question": .string(q)])
        case .answered(let q, let m, let followUp, let continuation):
            (TraceType.detectResult, ["action": "answered", "needsAnswer": true, "question": .string(q),
                                      "mode": .string(m.rawValue), "isFollowUp": .bool(followUp),
                                      "continuesPreviousQuestion": continuation.map(TraceValue.bool) ?? .null])
        case .fallback(let q, let e):
            (TraceType.detectError, ["error": .string(e), "question": .string(q)])
        case .failed(let e):
            (TraceType.detectError, ["error": .string(e)])
        case .unknown:
            (TraceType.detectResult, ["action": "unknown"])
        }
    }

    /// Reads a decision back from a trace event; nil for events that aren't one (e.g. `superseded`).
    init?(event e: TraceEvent) {
        switch e.type {
        case TraceType.detectSkip:
            self = SkipReason(rawValue: e["reason"]?.string ?? "").map(Detection.skipped) ?? .unknown
        case TraceType.detectError:
            let error = e["error"]?.string ?? "unknown error"
            // A fallback records its question; older traces only had the id of the answer it started.
            if let q = e["question"]?.string {
                self = .fallback(question: q, error: error)
            } else {
                self = e["answer"]?.uuid != nil ? .fallback(question: "", error: error) : .failed(error)
            }
        case TraceType.detectResult:
            switch e["action"]?.string {
            case "answered":
                self = .answered(question: e["question"]?.string ?? "", mode: InterviewMode.from(e["mode"]?.string),
                                 isFollowUp: e["isFollowUp"]?.bool ?? false, continuesPreviousQuestion: e["continuesPreviousQuestion"]?.bool)
            case "noQuestion": self = .noQuestion
            case "similarToLast": self = .repeatQuestion(question: e["question"]?.string ?? "")
            case "emptyTranscript": self = .skipped(.emptyTranscript)
            case "unknown": self = .unknown
            default: return nil
            }
        default:
            return nil
        }
    }
}

// MARK: Describing a recorded decision

extension Detection {
    /// A sentence for people (the debrief) and for Copilot QA, with the timing and score the event recorded.
    static func describe(_ e: TraceEvent) -> String {
        let took = e["ms"]?.int.map { " in \($0) ms" } ?? ""
        switch Detection(event: e) {
        case .skipped(.emptyTranscript)?: return "Skipped: nothing transcribed yet"
        case .skipped(let r)?:
            let reason = switch r {
            case .lowScore: "didn't look like a question"
            case .trivial: "just an acknowledgement"
            case .autoAnswerOff: "auto-answer was off"
            case .userStreamActive: "candidate requested a response already streaming"
            case .emptyTranscript: "nothing transcribed yet"
            }
            return "Skipped without asking the model: \(reason) (heuristic score \(String(format: "%.2f", e["score"]?.double ?? 0)))"
        case .answered(let q, let m, _, _)?: return "Answered as “\(q)” (\(m.rawValue))\(took)"
        case .noQuestion?: return "Model said no answer was needed\(took)"
        case .repeatQuestion?: return "Skipped: same as the previous question\(took)"
        case .fallback(let q, let err)?: return "Detection failed (\(err)); answered the turn as said: “\(q)”"
        case .failed(let err)?: return "Detection failed: \(err)"
        case .unknown?: return "Not recorded"
        case nil: return e["action"]?.string == "superseded" ? "Replaced by a newer turn before it finished" : (e["action"]?.string ?? "?")
        }
    }
}

// MARK: What prompted a detection, and early answers

/// What prompted a detection. Recorded on its `detect.*` events (`force` for Answer now, `early` for a
/// check made while the turn was still going) and read back with `init(event:)`.
enum DetectionTrigger: Equatable, Sendable {
    /// The interviewer finished a turn.
    case turnEnd
    /// The interviewer is still talking; see `Copilot.interviewerSpoke`.
    case earlyCheck
    /// The candidate pressed Answer now.
    case answerNow

    var traceFields: [String: TraceValue] {
        var f: [String: TraceValue] = ["force": .bool(self == .answerNow)]
        if self == .earlyCheck { f["early"] = true }
        return f
    }

    init(event e: TraceEvent) {
        self = e["force"]?.bool == true ? .answerNow : e["early"]?.bool == true ? .earlyCheck : .turnEnd
    }
}

/// An answer started while the interviewer was still asking (see "Early answer" in GLOSSARY.md).
struct EarlyAnswer: Equatable, Sendable {
    /// The interviewer turn it answers.
    var turn: UUID
    var answer: UUID
    /// The question as detected when the answer started.
    var question: String
}

/// How a turn answered early was settled when it ended. Recorded on the turn-end decision as
/// `earlyAnswer` and `earlyOutcome`.
enum EarlyOutcome: String, Sendable {
    /// The whole question was the one answered: the early answer stays.
    case kept
    /// The question grew: the early answer was rewritten in place, from its draft.
    case updated
    /// The question grew before the early answer had any text: a new answer took its place.
    case replaced

    func traceFields(earlyAnswer: UUID) -> [String: TraceValue] {
        ["earlyAnswer": .id(earlyAnswer), "earlyOutcome": .string(rawValue)]
    }

    /// The early answer and outcome a turn-end decision recorded, if its turn was answered early.
    static func recorded(in e: TraceEvent) -> (earlyAnswer: UUID, outcome: EarlyOutcome)? {
        guard let id = e["earlyAnswer"]?.uuid, let o = e["earlyOutcome"]?.string.flatMap(EarlyOutcome.init(rawValue:)) else { return nil }
        return (id, o)
    }
}
