import Foundation

/// The decision about whether an interviewer turn needs an answer (see "Detection" in GLOSSARY.md).
/// `QuestionDetector.decide` makes it the same way live, in replay and in evals.
///
/// It's recorded in the trace as `detect.skip`, `detect.result` or `detect.error` (`trace`), and read
/// back by `init?(event:)`, which also understands traces written before this type existed.
enum Detection: Equatable, Sendable {
    enum SkipReason: String, Sendable {
        case autoAnswerOff, trivial, lowScore, emptyTranscript
    }

    /// Not sent to the model (or nothing to send).
    case skipped(SkipReason)
    /// The model said no answer is needed.
    case noQuestion
    /// The same question as the most recent answer's, so it isn't answered again.
    case repeatQuestion(question: String)
    case answered(question: String, mode: InterviewMode, isFollowUp: Bool)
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

    var text: String {
        switch self {
        case .skipped(let r): "skipped (\(r.rawValue))"
        case .noQuestion: "no question"
        case .repeatQuestion: "repeat of the last question"
        case .answered(let q, let m, _): "answered “\(q)” [\(m.rawValue)]"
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
        case .answered(let q, let m, let followUp):
            (TraceType.detectResult, ["action": "answered", "needsAnswer": true, "question": .string(q),
                                      "mode": .string(m.rawValue), "isFollowUp": .bool(followUp)])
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
                                 isFollowUp: e["isFollowUp"]?.bool ?? false)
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
            case .emptyTranscript: "nothing transcribed yet"
            }
            return "Skipped without asking the model: \(reason) (heuristic score \(String(format: "%.2f", e["score"]?.double ?? 0)))"
        case .answered(let q, let m, _)?: return "Answered as “\(q)” (\(m.rawValue))\(took)"
        case .noQuestion?: return "Model said no answer was needed\(took)"
        case .repeatQuestion?: return "Skipped: same as the previous question\(took)"
        case .fallback(let q, let err)?: return "Detection failed (\(err)); answered the turn as said: “\(q)”"
        case .failed(let err)?: return "Detection failed: \(err)"
        case .unknown?: return "Not recorded"
        case nil: return e["action"]?.string == "superseded" ? "Replaced by a newer turn before it finished" : (e["action"]?.string ?? "?")
        }
    }
}
