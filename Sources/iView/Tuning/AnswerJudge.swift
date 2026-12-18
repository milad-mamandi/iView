import Foundation

/// LLM-as-judge for copilot answers: compares two versions of an answer (replay), or grades one
/// against what the candidate said they needed (eval cases).
struct AnswerJudge {
    static let system = """
    You judge scripts written by a real-time interview copilot. The candidate reads the script and says it aloud, live, \
    so a good script: answers the question that was actually asked (not a nearby one); is specific and credible for this \
    candidate (consistent with their resume and earlier claims); sounds natural spoken in the first person; is the right length \
    to say aloud; and leads with the point. If the candidate said what they needed instead, that requirement outweighs everything else. \
    Use the recent conversation as evidence of what the candidate actually said and the relevant documentary excerpts to check specific claims. Penalize fabricated employment facts, unexplained contradictions, invented personal claims and irrelevant elaboration. Credit a concise, accurate clarification and a conditional technical approach when experience is unknown. For a live coding task, judge the requested deliverable and technical correctness. Ignore the ⟦ ⟧ and ⟪ ⟫ markers (they only color invented and sourced facts). Be strict and consistent.
    """

    static let compareInstruction = """
    Which script would serve the candidate better right now? Return ONLY JSON:
    {"winner": "A" | "B" | "tie", "scoreA": 1-10, "scoreB": 1-10, "reason": "one or two sentences"}
    """

    static let gradeInstruction = """
    Grade the script. pass is true only if it is good enough to say aloud as-is (score ≥ 7) and meets what the candidate needed, if stated.
    Return ONLY JSON: {"score": 1-10, "pass": true|false, "reason": "one or two sentences"}
    """

    struct Comparison: Decodable, Equatable {
        /// "A", "B" or "tie" as returned by the model.
        var winner: String
        var scoreA: Int
        var scoreB: Int
        var reason: String

        fileprivate enum CodingKeys: String, CodingKey { case winner, scoreA, scoreB, reason }
    }

    struct Grade: Decodable, Equatable {
        var score: Int
        var pass: Bool
        var reason: String

        fileprivate enum CodingKeys: String, CodingKey { case score, pass, reason }
    }

    var llm: any LLMClient

    private func context(question: String, interviewer: String, profileBrief: String, wanted: String?, conversation: String, evidence: String) -> String {
        var s = ""
        if !profileBrief.isEmpty { s += "## CANDIDATE\n\(profileBrief.prefix(8_000))\n\n" }
        s += "## WHAT THE INTERVIEWER SAID\n\(interviewer.isEmpty ? question : interviewer)\n\n## QUESTION THE COPILOT ANSWERED\n\(question)\n\n"
        if !conversation.isEmpty { s += "## RECENT CONVERSATION (spoken context)\n\(conversation.suffix(AnswerPrompt.conversationChars))\n\n" }
        if !evidence.isEmpty { s += "## RELEVANT DOCUMENTARY EVIDENCE\n\(evidence.prefix(6_000))\n\n" }
        if let wanted, !wanted.isEmpty { s += "## WHAT THE CANDIDATE SAID THEY NEEDED INSTEAD\n\(wanted)\n\n" }
        return s
    }

    /// Compares two answers. `first`/`second` are shown in random order to avoid position bias;
    /// the result says which of the two you passed in won (`.first`, `.second`, or nil for a tie).
    func compare(question: String, interviewer: String, profileBrief: String, wanted: String?,
                 first: String, second: String, conversation: String = "", evidence: String = "", swap: Bool = Bool.random()) async throws -> (winner: Int?, comparison: Comparison) {
        let (a, b) = swap ? (second, first) : (first, second)
        let request = LLMRequest(system: Self.system, messages: [.user("""
        \(context(question: question, interviewer: interviewer, profileBrief: profileBrief, wanted: wanted, conversation: conversation, evidence: evidence))
        ## SCRIPT A
        \(a)

        ## SCRIPT B
        \(b)

        \(Self.compareInstruction)
        """)], maxTokens: 800, effort: .low)
        let c = try await llm.completeJSON(.main, request, as: Comparison.self, purpose: .judge)
        let w = c.winner.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let winner: Int? = (w == "A" || w == "SCRIPT A") ? (swap ? 2 : 1)
                         : (w == "B" || w == "SCRIPT B") ? (swap ? 1 : 2)
                         : nil
        return (winner, c)
    }

    func grade(question: String, interviewer: String, profileBrief: String, wanted: String?, answer: String, conversation: String = "", evidence: String = "") async throws -> Grade {
        let request = LLMRequest(system: Self.system, messages: [.user("""
        \(context(question: question, interviewer: interviewer, profileBrief: profileBrief, wanted: wanted, conversation: conversation, evidence: evidence))
        ## SCRIPT
        \(answer)

        \(Self.gradeInstruction)
        """)], maxTokens: 600, effort: .low)
        return try await llm.completeJSON(.main, request, as: Grade.self, purpose: .judge)
    }
}

extension AnswerJudge.Comparison {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        winner = (try? c.decode(String.self, forKey: .winner)) ?? ""
        scoreA = Self.decodeInt(c, forKey: .scoreA)
        scoreB = Self.decodeInt(c, forKey: .scoreB)
        reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
    }

    private static func decodeInt(_ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Int {
        if let n = try? c.decode(Int.self, forKey: key) { return n }
        if let d = try? c.decode(Double.self, forKey: key), d.isFinite { return Int(d.rounded()) }
        return 0
    }
}

extension AnswerJudge.Grade {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let s: Int = if let n = try? c.decode(Int.self, forKey: .score) {
            n
        } else if let d = try? c.decode(Double.self, forKey: .score), d.isFinite {
            Int(d.rounded())
        } else {
            0
        }
        score = s
        pass = (try? c.decode(Bool.self, forKey: .pass)) ?? (s >= 7)
        reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
    }
}
