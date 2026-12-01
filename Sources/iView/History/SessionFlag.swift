import Foundation

/// A moment marked as "something went wrong here": by you (hotkey, overlay, later in review)
/// or automatically from signals in the trace (slow answer, answer-now after a skip, STT drop…).
struct SessionFlag: Codable, Hashable, Identifiable {
    /// `phone` is only read from sessions recorded while Phone Mode existed.
    enum Source: String, Codable, CaseIterable { case hotkey, overlay, phone, review, auto }

    enum Category: String, Codable, CaseIterable, Identifiable {
        case missedQuestion, wrongQuestion, tooSlow, weakAnswer, wrongFacts, transcriptError, other
        var id: String { rawValue }
        var label: String {
            switch self {
            case .missedQuestion: "Missed question"
            case .wrongQuestion: "Wrong question"
            case .tooSlow: "Too slow"
            case .weakAnswer: "Weak answer"
            case .wrongFacts: "Wrong facts"
            case .transcriptError: "Transcript error"
            case .other: "Other"
            }
        }
    }

    var id = UUID()
    var at: Date
    var source: Source
    var category: Category?
    /// For automatic flags: which rule fired (see `SignalDetector`).
    var signal: String?
    var note: String = ""
    var answerID: UUID?
    var utteranceID: UUID?

    var isAuto: Bool { source == .auto }

    init(id: UUID = UUID(), at: Date, source: Source, category: Category? = nil, signal: String? = nil, note: String = "",
         answerID: UUID? = nil, utteranceID: UUID? = nil) {
        self.id = id; self.at = at; self.source = source; self.category = category; self.signal = signal
        self.note = note; self.answerID = answerID; self.utteranceID = utteranceID
    }

    private enum CodingKeys: String, CodingKey { case id, at, source, category, signal, note, answerID, utteranceID }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        at = try c.decode(Date.self, forKey: .at)
        source = (try? c.decode(Source.self, forKey: .source)) ?? .review
        category = try? c.decode(Category.self, forKey: .category)
        signal = try? c.decode(String.self, forKey: .signal)
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        answerID = try? c.decode(UUID.self, forKey: .answerID)
        utteranceID = try? c.decode(UUID.self, forKey: .utteranceID)
    }

    var traceData: [String: TraceValue] {
        ["flag": .id(id), "at": .string(Tracer.timestamp.string(from: at)), "source": .string(source.rawValue),
         "category": .s(category?.rawValue), "signal": .s(signal), "note": .string(note),
         "answer": .id(answerID), "utterance": .id(utteranceID)]
    }
}

/// Your verdict on one suggested answer, given in the debrief.
struct AnswerRating: Codable, Hashable {
    var answerID: UUID
    var good: Bool
    /// What you actually needed instead (used by replay to judge new answers).
    var wanted: String = ""

    private enum CodingKeys: String, CodingKey { case answerID, good, wanted }
}

extension AnswerRating {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        answerID = try c.decode(UUID.self, forKey: .answerID) // a rating without its answer is meaningless
        good = (try? c.decode(Bool.self, forKey: .good)) ?? false
        wanted = (try? c.decode(String.self, forKey: .wanted)) ?? ""
    }
}
