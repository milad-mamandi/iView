import Foundation

/// Decides whether the interviewer's latest turn needs an answer, and what kind.
struct QuestionDetector {
    struct Result: Decodable, Equatable {
        var needsAnswer: Bool
        var question: String
        var mode: String?
        var isFollowUp: Bool?

        var interviewMode: InterviewMode { InterviewMode.from(mode) }
    }

    // MARK: Heuristic pre-filter (free, instant)

    private static let starters = [
        "what", "why", "how", "when", "where", "which", "who", "whose", "can you", "could you", "would you", "will you",
        "do you", "did you", "have you", "are you", "is there", "is it", "should", "tell me", "walk me", "talk me",
        "describe", "explain", "give me", "share", "design", "implement", "write", "build", "suppose", "imagine",
        "let's say", "lets say", "say you", "if you", "any questions", "what's", "whats", "how's", "talk about",
        "go ahead", "solve", "compare", "difference between",
    ]

    /// 0…1: how likely this text is a prompt the candidate must respond to.
    static func heuristicScore(_ raw: String) -> Double {
        let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 2 else { return 0 }
        var score = 0.0
        if text.contains("?") { score += 0.6 }
        // Starters at the beginning of any sentence, e.g. "Great. So, tell me about…".
        let sentences = text.split(whereSeparator: { ".!?".contains($0) }).map {
            $0.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
                .replacingOccurrences(of: "^(so|okay|ok|alright|great|cool|and|now|well|right),?\\s+", with: "", options: .regularExpression)
        }
        if sentences.contains(where: { s in starters.contains { s.hasPrefix($0) } }) { score += 0.5 }
        if ["tell me about", "walk me through", "how would you", "what would you", "can you explain", "a time when", "a time you"]
            .contains(where: text.contains) { score += 0.3 }
        if words.count >= 12 { score += 0.15 }
        return min(score, 1)
    }

    static func isTrivial(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let trivial: Set<String> = ["okay", "ok", "yeah", "yes", "right", "sure", "great", "cool", "nice", "mm-hmm", "uh-huh",
                                    "got it", "perfect", "awesome", "thank you", "thanks", "i see", "interesting", "hmm", "mhm"]
        return trivial.contains(t) || t.split(separator: " ").count < 2
    }

    // MARK: LLM classification

    var llm: any LLMClient

    func system() -> String { Self.systemPrompt }

    /// Added when the candidate pressed Answer now.
    static let answerNowInstruction =
        "The candidate pressed 'answer now': set needsAnswer to true and extract the most recent unanswered question or request, unless there is clearly none."

    static var systemPrompt: String {
        let modes = InterviewMode.allCases.map { "- \($0.rawValue): \($0.definition)" }.joined(separator: "\n")
        return """
        You monitor a live job interview transcript in real time. The INTERVIEWER's speech comes from the call audio; the CANDIDATE is the person you help. \
        Speech-to-text may split one question across several turns or contain recognition errors.

        Decide whether the candidate should respond to what the interviewer just said, and if so restate it as one clean, complete question \
        (merge fragments from the interviewer's recent turns; fix obvious transcription errors; keep technical details, numbers and constraints exactly).

        needsAnswer is false for acknowledgements ("okay", "great", "makes sense"), the interviewer thinking aloud, or the interviewer still describing context without a request yet. \
        It is true for questions, requests ("walk me through…", "design…"), and statements that invite a response ("so you worked on payments at Acme.").

        Modes:
        \(modes)

        Reply with ONLY a JSON object: {"needsAnswer": bool, "question": string, "mode": one of the mode names, "isFollowUp": bool}. \
        isFollowUp is true when the question digs further into the candidate's previous answer.
        """
    }

    func classify(transcript: String, lastQuestion: String?, force: Bool) async throws -> Result {
        var prompt = "RECENT TRANSCRIPT (oldest first):\n\(transcript)\n"
        if let lastQuestion { prompt += "\nPREVIOUS QUESTION ALREADY ANSWERED: \(lastQuestion)\n" }
        if force {
            prompt += "\n" + Self.answerNowInstruction + "\n"
        }
        prompt += "\nClassify the interviewer's latest turn."
        let request = LLMRequest(system: Self.systemPrompt, messages: [.user(prompt)], maxTokens: 600, effort: .low, minimalLatency: true)
        return try await llm.completeJSON(.fast, request, as: Result.self, purpose: .detect)
    }
}
