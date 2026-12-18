import Foundation

/// Decides whether the interviewer's latest turn needs an answer, and what kind: the whole
/// `Detection`, from the free pre-check through the model to the repeat check and the fallback.
/// Live (`Copilot`), replay (`Replayer`) and evals (`EvalRunner`) all go through `decide`.
struct QuestionDetector {
    struct Result: Decodable, Equatable {
        var needsAnswer: Bool
        var question: String
        var mode: String?
        var isFollowUp: Bool?
        var continuesPreviousQuestion: Bool?

        var interviewMode: InterviewMode { InterviewMode.from(mode) }

        init(needsAnswer: Bool, question: String, mode: String? = nil, isFollowUp: Bool? = nil, continuesPreviousQuestion: Bool? = nil) {
            self.needsAnswer = needsAnswer
            self.question = question
            self.mode = mode
            self.isFollowUp = isFollowUp
            self.continuesPreviousQuestion = continuesPreviousQuestion
        }

        private enum CodingKeys: String, CodingKey {
            case needsAnswer, question, mode, isFollowUp, continuesPreviousQuestion
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            needsAnswer = try c.decode(Bool.self, forKey: .needsAnswer)
            question = (try? c.decode(String.self, forKey: .question)) ?? ""
            mode = try? c.decode(String.self, forKey: .mode)
            isFollowUp = try? c.decode(Bool.self, forKey: .isFollowUp)
            continuesPreviousQuestion = try? c.decode(Bool.self, forKey: .continuesPreviousQuestion)
        }
    }

    // MARK: Heuristic pre-filter (free, instant)

    private static let starters = [
        "what", "why", "how", "when", "where", "which", "who", "whose", "can you", "could you", "would you", "will you",
        "do you", "did you", "have you", "are you", "is there", "is it", "should", "tell me", "walk me", "talk me",
        "describe", "explain", "give me", "share", "design", "implement", "write", "build", "suppose", "imagine",
        "let's say", "lets say", "say you", "if you", "any questions", "what's", "whats", "how's", "talk about",
        "go ahead", "solve", "compare", "difference between", "debug", "review", "refactor", "optimize", "think about", "consider",
        "draw", "sketch", "diagram", "architect", "trace", "fix", "estimate", "calculate", "run through", "walk through",
    ]

    static func hasQuestionMark(_ text: String) -> Bool {
        text.contains("?") || text.contains("？") || text.contains("؟")
    }

    private static func hasNonLatinScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3040...0x30FF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
                || (0x0E00...0x0E7F).contains(scalar.value)
                || (0x0590...0x05FF).contains(scalar.value)
                || (0x0600...0x06FF).contains(scalar.value)
                || (0x0400...0x04FF).contains(scalar.value)
                || (0x0900...0x097F).contains(scalar.value)
        }
    }

    static func effectiveUnitCount(_ text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasNonLatinScript(trimmed) {
            let spaces = trimmed.split(whereSeparator: { $0.isWhitespace }).count
            let chars = trimmed.filter { !$0.isWhitespace && !$0.isPunctuation }.count
            return max(spaces, chars / 2)
        }
        return trimmed.split(whereSeparator: { $0.isWhitespace }).count
    }

    /// 0…1: how likely this text is a prompt the candidate must respond to. Detection uses it through
    /// `prefilter` and the fallback; it's also shown in the debrief and drives the `unansweredQuestion` signal.
    static func heuristicScore(_ raw: String) -> Double {
        let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text.split(whereSeparator: { $0.isWhitespace })
        guard effectiveUnitCount(text) >= 2 || isOneWordQuestion(text) else { return 0 }
        var score = 0.0
        if hasQuestionMark(text) { score += 0.6 }
        // Starters at the beginning of any sentence, e.g. "Great. So, tell me about…".
        let sentences = text.split(whereSeparator: { ".!?。！？؟".contains($0) }).map {
            $0.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
                .replacingOccurrences(of: "^(?:(?:so|okay|ok|alright|great|cool|and|now|well|right),?\\s+)+", with: "", options: .regularExpression)
        }
        if sentences.contains(where: { s in starters.contains { s == $0 || s.hasPrefix($0 + " ") } }) { score += 0.5 }
        if ["tell me about", "walk me through", "how would you", "what would you", "can you explain", "a time when", "a time you",
            "what if", "what about", "how about", "big o", "time complexity", "space complexity", "edge case"]
            .contains(where: text.contains) { score += 0.3 }
        if words.count >= 12 { score += 0.15 }
        return min(score, 1)
    }

    /// One-word questions that ask for more about what the candidate just said ("Why?", "How?"): short, but
    /// to be answered. ("What?" and "Sorry?" ask to hear it again, so they stay trivial.)
    static let oneWordQuestions: Set<String> = ["why", "how", "when", "where", "which", "who"]

    static func isOneWordQuestion(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasSuffix("?") || t.hasSuffix("？") || t.hasSuffix("؟") else { return false }
        let words = t.split(whereSeparator: { $0.isWhitespace }).map { $0.trimmingCharacters(in: .punctuationCharacters) }
        return words.count == 1 && oneWordQuestions.contains(words[0])
    }

    /// Phrases that ask for more on what was just answered.
    static let morePattern = #"\b(what else|anything else|something else|what more|anything more|any more|is there more|"#
        + #"one more (example|thing|reason|way)|any others?|what other|other examples?|another (example|way|reason|case)|any additional)\b|\bothers\?"#

    /// Whether the interviewer asks for more on what was just answered ("What else?", "Any other examples?",
    /// "Anything more"): a question ("?") or a turn of a few words. Short, and close to the last question on
    /// purpose, so it's never skipped as trivial, low-scoring or a repeat. ("I don't have anything else" isn't.)
    static func asksForMore(_ text: String) -> Bool {
        guard hasQuestionMark(text) || text.split(whereSeparator: { $0.isWhitespace }).count <= 4 else { return false }
        return text.range(of: morePattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Short, but a question to answer: a one-word question or a request for more.
    static func isShortQuestion(_ text: String) -> Bool { isOneWordQuestion(text) || asksForMore(text) }

    /// How many things a question asks: one, plus each "…and what/how/why…" and each "?" after the first.
    static func parts(_ question: String) -> Int {
        let joins = question.matchCount(of: #"\b(and|also|plus|then)\s+(what|how|why|when|where|which|who|would|could|can|do|does|did|have|has|is|are|tell|walk)\b"#,
                                    options: [.regularExpression, .caseInsensitive])
        return 1 + joins + max(0, question.filter { "?？؟".contains($0) }.count - 1)
    }

    /// Whether `question` asks what `earlier` asked and nothing more: close enough (`isRepeat`), and no more
    /// parts. A long question with a short second part ("…, and what would you change?") isn't the same.
    static func isSameQuestion(_ question: String, as earlier: String) -> Bool {
        isRepeat(question, of: earlier) && parts(question) <= parts(earlier)
    }

    /// True when the finished question shifted away from what an early check answered (rather than
    /// keeping that question and adding a second part).
    static func earlyDrift(early: String, full: String) -> Bool {
        let e = Set(Retriever.tokens(early)), f = Set(Retriever.tokens(full))
        guard !e.isEmpty, !f.isEmpty else { return false }
        return Double(e.intersection(f).count) / Double(e.count) < 0.5
    }

    static func isTrivial(_ text: String) -> Bool {
        if isShortQuestion(text) { return false }
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let trivial: Set<String> = ["okay", "ok", "yeah", "yes", "right", "sure", "great", "cool", "nice", "mm-hmm", "uh-huh",
                                    "got it", "perfect", "awesome", "thank you", "thanks", "i see", "interesting", "hmm", "mhm"]
        return trivial.contains(t) || effectiveUnitCount(t) < 2
    }

    // MARK: LLM classification

    var llm: any LLMClient

    func system() -> String { Self.systemPrompt }

    /// Added when the candidate pressed Answer now.
    static let answerNowInstruction =
        "The candidate pressed 'answer now': set needsAnswer to true and extract the most recent unanswered question or request, unless there is clearly none."

    static let earlyCheckInstruction = """
    The interviewer is STILL SPEAKING. Set needsAnswer true only if a complete, self-contained question has already been asked in LATEST INTERVIEWER TURN. Never guess, bracket, supply missing words, or extrapolate what comes next.
    """

    static let classifyInstruction = "Classify only LATEST INTERVIEWER TURN. RECENT TRANSCRIPT is context, including candidate replies."

    static var systemPrompt: String {
        let modes = InterviewMode.allCases.map { "- \($0.rawValue): \($0.definition)" }.joined(separator: "\n")
        return """
        You monitor a live job interview transcript in real time. The INTERVIEWER's speech comes from the call audio; the CANDIDATE is the person you help. \
        Speech-to-text may split one question across several turns or contain recognition errors.

        Decide whether the candidate should respond specifically to the explicitly labeled LATEST INTERVIEWER TURN (use earlier turns only to resolve references or merge split fragments of the current question). \
        If so, restate it as one clean, complete question (merge fragments from the interviewer's recent turns; fix obvious speech-to-text errors using surrounding technical context — for example "ID" → "IDE", "parts" → "pods", "clocking" → "locking", or misheard tool/framework names; keep technical details, numbers and constraints exactly).

        When the interviewer asks several things at once, keep every part, in the order asked, in that one question \
        ("What is dependency injection, and how have you used it in your projects?"); never drop a part.
        If the latest turn continues or completes the exact previous question after a pause, before the candidate has answered, set continuesPreviousQuestion true and merge its new information with the previous question. Set it false for a fresh question, including independent follow-ups about the same subject. Do not copy previous topics into unrelated fragments. \
        When they ask for more on the previous question ("What else?", "Any other examples?"), it needs an answer: \
        restate what more they want, beyond what the candidate already said ("What other challenges did you face scaling the service, besides the ones already mentioned?"), and set isFollowUp.

        needsAnswer is false for:
        - acknowledgements ("okay", "great", "makes sense") or short reassurances ("that's totally fine, we can work around that");
        - short commentary or rhetorical tag-questions ("That's a very common issue, right?", "Makes sense, right?") that do not ask a new question or add a new constraint;
        - rhetorical echoes of the candidate's own words ("Who is buying?", "And people don't remember?") when the interviewer is reflecting or thinking aloud;
        - non-committal replies to the candidate's clarifying question ("Whatever you're most familiar with", "However you'd do it", "I don't know, however you'd do it");
        - the interviewer thinking aloud or describing company background, role responsibilities, team culture, benefits or process steps without asking a question or inviting an answer in the latest turn (never invent a question out of a declarative pitch, multi-sentence monologue or story);
        - agenda or permission checks before they start explaining ("I'd like to talk about the role and your background — does that sound good?");
        - an incomplete or cut-off question fragment or unfinished lead-in clause that has not finished stating what it is asking ("Can you tell me which…", "How would you manage…", "If AI can write code for you, …"): wait for the interviewer to finish; never extrapolate missing words, graft the previous question onto a fragment, emit a bracketed guess or ask them to restate it;
        - a turn that merely repeats, rephrases, or adds commentary after PREVIOUS QUESTION ALREADY ANSWERED without asking a genuinely new question or adding a new part (never re-ask an earlier question just because no candidate reply appears in the transcript yet; however, a hint, challenge, or new constraint on the previous answer IS a new probe and needs an answer).
        needsAnswer is true for real questions (even when preceded by background context), requests ("walk me through…", "design…", "debug…", "review…"), hints, pushback or mid-problem constraint changes ("What if writes are 100x reads?", "Are you sure that handles duplicates?", "Think about two threads hitting that map" — focus the restated question on the new constraint, challenge or hint and set isFollowUp: true), and statements that invite a response ("so you worked on payments at Acme.").

        For genuine clarification probes ("Which one?", "Which model name did you just say?", "What did you say?"), preserve what the interviewer is clarifying about the candidate's immediately preceding words. Do not turn the probe into a generic question or substitute a different choice.

        Modes:
        \(modes)

        Reply with ONLY a JSON object: {"needsAnswer": bool, "question": string, "mode": one of the mode names, "isFollowUp": bool, "continuesPreviousQuestion": bool}. \
        isFollowUp is true when the question digs further into the candidate's previous answer.
        """
    }

    func classify(turn: String, transcript: String, lastQuestion: String?, answerNow: Bool, isEarlyCheck: Bool = false) async throws -> Result {
        var prompt = "RECENT TRANSCRIPT (oldest first):\n\(transcript)\n"
        if let lastQuestion { prompt += "\nPREVIOUS QUESTION ALREADY ANSWERED: \(lastQuestion)\n" }
        if answerNow {
            prompt += "\n" + Self.answerNowInstruction + "\n"
        }
        prompt += "\nLATEST INTERVIEWER TURN:\n\(turn)\n"
        if isEarlyCheck { prompt += "\n" + Self.earlyCheckInstruction + "\n" }
        prompt += "\n" + Self.classifyInstruction
        let request = LLMRequest(system: Self.systemPrompt, messages: [.user(prompt)], maxTokens: 600, effort: .low, minimalLatency: true)
        return try await llm.completeJSON(.fast, request, as: Result.self, purpose: .detect)
    }

    // MARK: Detection

    /// What a detection reads.
    struct Input: Equatable, Sendable {
        /// The interviewer turn being decided (empty for Answer now before the interviewer has spoken).
        var turn: String
        /// The conversation up to the turn, formatted for the prompt.
        var transcript: String
        /// The question of the most recent answer.
        var lastQuestion: String?
        /// True when the candidate already took a substantive turn since `lastQuestion` was generated, so
        /// a re-ask from the interviewer should not be suppressed as a repeat.
        var candidateRespondedSinceLastAnswer: Bool = false
        /// BCP-47 interview language (used by `prefilter` to avoid English-only heuristics on other languages).
        var language: String = "en"
        var isEarlyCheck: Bool = false
    }

    static let transcriptChars = 3_500
    /// The heuristic score above which a turn is answered as said when the model fails.
    static let fallbackScore = 0.6
    /// The heuristic score of text that holds a question starter or phrase (length alone scores less).
    static let questionScore = 0.3
    /// Minimum words the candidate must speak after the last answer for a re-ask to bypass `isRepeat`.
    static let minCandidateWordsForReask = 6

    /// Builds the input the same way live and in replay, using final speech and the candidate interim
    /// captured at the classification call. The last question
    /// is the most recent *answer's*: a recap or other response in between doesn't count.
    static func input(turn: Utterance?, conversation: [Utterance], answers: [CopilotAnswer], language: String = "en", isEarlyCheck: Bool = false, candidateInterim: String = "") -> Input {
        let lastAnswer = answers.last { $0.kind == .answer }
        let candidateResponded = lastAnswer.map {
            candidateWords(after: $0.createdAt, conversation: conversation, before: turn?.start, interim: candidateInterim)
                >= minCandidateWordsForReask
        } ?? false
        return Input(
            turn: turn?.text ?? "",
            transcript: Transcript.format(conversation, interim: candidateInterim.isEmpty ? [:] : [.me: candidateInterim], maxChars: transcriptChars),
            lastQuestion: lastAnswer?.question,
            candidateRespondedSinceLastAnswer: candidateResponded,
            language: language, isEarlyCheck: isEarlyCheck
        )
    }

    static func candidateWords(after date: Date, conversation: [Utterance], before: Date? = nil, interim: String = "") -> Int {
        conversation.filter { utterance in
            utterance.speaker == .me && utterance.end > date && (before.map { utterance.start < $0 } ?? true)
        }
            .reduce(0) { $0 + $1.text.split(whereSeparator: { $0.isWhitespace }).count }
            + interim.split(whereSeparator: { $0.isWhitespace }).count
    }

    /// Whether a non-forced classifier request will actually reach a model.
    static func automaticDecisionWithoutModel(_ input: Input) -> Detection? {
        if let skip = prefilter(input.turn, language: input.language) { return .skipped(skip) }
        if input.transcript.isEmpty { return .skipped(.emptyTranscript) }
        if input.isEarlyCheck && (EarlyCheck.endsIncomplete(input.turn) || !EarlyCheck.soundsLikeAQuestion(input.turn)) {
            return .noQuestion
        }
        return nil
    }

    /// The free check before any model call: why the turn is skipped, or nil when it's worth classifying.
    static func prefilter(_ text: String, language: String = "en") -> Detection.SkipReason? {
        if isShortQuestion(text) { return nil } // short, but a question: classify it
        let isEnglish = language.isEmpty || language.lowercased().hasPrefix("en")
        if !isEnglish, hasQuestionMark(text),
           !text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty {
            return nil
        }
        if isTrivial(text) { return .trivial }
        // Short non-questions don't earn a model call.
        if isEnglish, !hasNonLatinScript(text), heuristicScore(text) < questionScore && text.split(separator: " ").count < 8 {
            return .lowScore
        }
        return nil
    }

    /// Whether a detected question repeats the one last answered.
    static func isRepeat(_ question: String, of last: String) -> Bool {
        Retriever.overlap(last, question) >= 0.7
    }

    /// Whether a detected question is just an unfinished mid-turn fragment ("Can you tell me which...?").
    static func isIncompleteStub(_ question: String) -> Bool {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = String(trimmed.reversed().drop { "?？؟".contains($0) || $0.isWhitespace }.reversed())
        if body.hasSuffix("...") || body.hasSuffix("…") || trimmed.hasPrefix("[") { return true }
        // Multi-word bracketed completions like "...remotely. [How has working remotely gone?]" are guesses,
        // while compact single-token disambiguations like "multi-[tenant/user]" stay valid.
        if trimmed.range(of: #"\[[^\[\]]*\s+[^\[\]]*\]"#, options: .regularExpression) != nil { return true }
        let words = body.lowercased().split { !$0.isLetter && !$0.isNumber }
        if let last = words.last, TurnJoin.neverLast.contains(String(last)) { return true }
        if body.range(of: #"\b(?:need to make|how do you use|how would you use|how do you implement)$"#,
                      options: [.regularExpression, .caseInsensitive]) != nil { return true }
        let lower = trimmed.lowercased()
        return lower.contains("(please restate") || lower.contains("please restate the full question")
    }

    /// Decides one turn. `answerNow` is the candidate asking for an answer: no pre-check, no repeat
    /// check, and a failed model still answers the turn.
    func decide(_ input: Input, answerNow: Bool) async -> Detection {
        if !answerNow, let decision = Self.automaticDecisionWithoutModel(input) { return decision }
        guard !input.transcript.isEmpty else { return .skipped(.emptyTranscript) }
        do {
            let r = try await classify(turn: input.turn, transcript: input.transcript, lastQuestion: input.lastQuestion, answerNow: answerNow, isEarlyCheck: input.isEarlyCheck)
            let q = r.question.trimmingCharacters(in: .whitespacesAndNewlines)
            guard r.needsAnswer, !q.isEmpty else { return .noQuestion }
            if !answerNow && Self.isIncompleteStub(q) { return .noQuestion }
            if !answerNow, let last = input.lastQuestion, !input.candidateRespondedSinceLastAnswer,
               !Self.asksForMore(input.turn), Self.isSameQuestion(q, as: last),
               !(r.continuesPreviousQuestion == true && Retriever.tokens(q) != Retriever.tokens(last)) {
                return .repeatQuestion(question: q)
            }
            return .answered(question: q, mode: r.interviewMode, isFollowUp: r.isFollowUp ?? false,
                             continuesPreviousQuestion: r.continuesPreviousQuestion)
        } catch {
            let turn = input.turn.trimmingCharacters(in: .whitespacesAndNewlines)
            if !turn.isEmpty, answerNow || (!input.isEarlyCheck && !Self.isIncompleteStub(turn) && Self.heuristicScore(turn) >= Self.fallbackScore) {
                return .fallback(question: turn, error: error.localizedDescription)
            }
            return .failed(error.localizedDescription)
        }
    }
}

private extension String {
    func matchCount(of pattern: String, options: String.CompareOptions) -> Int {
        var count = 0
        var from = startIndex
        while let r = range(of: pattern, options: options, range: from..<endIndex) {
            count += 1
            from = r.upperBound
        }
        return count
    }
}
