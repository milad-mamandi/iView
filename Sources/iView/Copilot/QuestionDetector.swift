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
        var isReask: Bool?

        var interviewMode: InterviewMode { InterviewMode.from(mode) }

        init(needsAnswer: Bool, question: String, mode: String? = nil, isFollowUp: Bool? = nil, continuesPreviousQuestion: Bool? = nil, isReask: Bool? = nil) {
            self.needsAnswer = needsAnswer
            self.question = question
            self.mode = mode
            self.isFollowUp = isFollowUp
            self.continuesPreviousQuestion = continuesPreviousQuestion
            self.isReask = isReask
        }

        private enum CodingKeys: String, CodingKey {
            case needsAnswer, question, mode, isFollowUp, continuesPreviousQuestion, isReask
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            needsAnswer = try c.decode(Bool.self, forKey: .needsAnswer)
            question = (try? c.decode(String.self, forKey: .question)) ?? ""
            mode = try? c.decode(String.self, forKey: .mode)
            isFollowUp = try? c.decode(Bool.self, forKey: .isFollowUp)
            continuesPreviousQuestion = try? c.decode(Bool.self, forKey: .continuesPreviousQuestion)
            isReask = try? c.decode(Bool.self, forKey: .isReask)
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

    private static let discourseMarkers = #"^(?:(?:so|okay|ok|alright|great|cool|and|now|well|right|yeah|uh|um|mm),?\s+)+"#

    private static func normalizedClause(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: discourseMarkers, with: "", options: .regularExpression)
    }

    /// Short contextual constraints can be complete even without a verb or question mark.
    static func isShortConstraint(_ text: String) -> Bool {
        let clause = normalizedClause(text)
        let words = clause.split(whereSeparator: \.isWhitespace)
        guard (2...8).contains(words.count), let last = words.last,
              !TurnJoin.neverLast.contains(String(last)) else { return false }
        return clause.range(of: #"^(?:without\s+|with\s+(?:zero|no|minimal|strict|limited)\s+|under\s+(?:a\s+)?(?:strict|tight|fixed)\s+)"#,
                            options: .regularExpression) != nil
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
        let sentences = text.split(whereSeparator: { ".!?。！？؟".contains($0) }).map { normalizedClause(String($0)) }
        if sentences.contains(where: { s in starters.contains { s == $0 || s.hasPrefix($0 + " ") } }) || isShortConstraint(text) { score += 0.5 }
        if ["tell me about", "walk me through", "how would you", "what would you", "can you explain", "a time when", "a time you",
            "what if", "what about", "how about", "big o", "time complexity", "space complexity", "edge case"]
            .contains(where: text.contains) { score += 0.3 }
        if words.count >= 12 { score += 0.15 }
        return min(score, 1)
    }

    /// High-confidence signal for a possibly missed prompt. This is intentionally more
    /// conservative than the classifier prefilter: a question mark in a company's monologue,
    /// permission check, or call-setup exchange is not enough to label a miss.
    static func likelyMissedPrompt(_ text: String, language: String = "en") -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if (!language.isEmpty && !language.lowercased().hasPrefix("en")) || hasNonLatinScript(trimmed) {
            return hasQuestionMark(trimmed)
        }
        let sentences = trimmed.split(whereSeparator: { ".?!。！？؟".contains($0) }).map { normalizedClause(String($0)) }
        guard let last = sentences.last, !last.isEmpty else { return false }
        let callCheck = #"^(?:(?:can|could|do|did|are) you (?:hear (?:me|us)|see (?:my|your|the) (?:screen|cursor|camera)|share (?:your|the) screen|turn (?:on|off) (?:your|the) (?:camera|mic|microphone)|rejoin|mute|unmute)|(?:does|did) that (?:make sense|sound good)|(?:is|was) that (?:okay|clear)|do you mind if i|how about i)\b"#
        if last.range(of: callCheck, options: .regularExpression) != nil { return false }
        if ["what else", "anything else", "any questions", "any other questions", "why", "how", "when", "where", "which", "who"].contains(last) {
            return hasQuestionMark(trimmed)
        }
        if last.range(of: #"\b(?:if you have (?:any|some) (?:other )?questions.*(?:ask|shoot)|feel free to ask|do you have (?:any|some) questions|any other questions for me)\b"#,
                      options: .regularExpression) != nil { return true }
        let direct = starters.filter { !["if you", "suppose", "imagine", "let's say", "lets say", "say you", "consider"].contains($0) }
        if direct.contains(where: { last.hasPrefix($0 + " ") }) || isShortConstraint(trimmed) { return true }
        // A short question may be a contextual continuation without a question starter.
        guard let end = trimmed.last, "?？؟".contains(end) else { return false }
        if last.range(of: #"\b(?:right|okay|ok|yeah|yes|isn't it|doesn't it)\s*$"#, options: .regularExpression) != nil {
            return last.hasPrefix("you ") || last.hasPrefix("your ")
        }
        return last.split(whereSeparator: \.isWhitespace).count >= 2 || isOneWordQuestion(trimmed)
    }

    private static let acknowledgments: Set<String> = [
        "okay", "ok", "yeah", "yes", "no", "right", "sure", "great", "cool", "nice", "mm-hmm", "uh-huh",
        "got it", "perfect", "awesome", "thank you", "thanks", "i see", "interesting", "hmm", "mhm", "uh", "um", "oh",
    ]

    /// A one-word question may be a genuine probe ("Why?", "Redis?", "Euros?").
    /// Keep acknowledgments and bare requests to repeat audio trivial.
    static func isOneWordQuestion(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last, "?？؟".contains(last) else { return false }
        let words = t.split(whereSeparator: { $0.isWhitespace }).map { $0.trimmingCharacters(in: .punctuationCharacters) }
        guard words.count == 1, let word = words.first, word.contains(where: \.isLetter) else { return false }
        return !acknowledgments.contains(word) && !["what", "sorry", "pardon", "really", "correct"].contains(word)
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
        return acknowledgments.contains(t) || effectiveUnitCount(t) < 2
    }

    // MARK: LLM classification

    var llm: any LLMClient

    func system() -> String { Self.systemPrompt }

    /// Added when the candidate pressed Answer now.
    static let answerNowInstruction =
        "The candidate pressed 'answer now': set needsAnswer to true and extract the most recent unanswered question or request, unless there is clearly none."

    static let earlyCheckInstruction = """
    The interviewer is STILL SPEAKING. Set needsAnswer true only for an already complete, actionable question in LATEST INTERVIEWER TURN. Never guess, bracket, supply missing facts, or extrapolate what comes next.
    """

    static let classifyInstruction = "Classify only LATEST INTERVIEWER TURN. RECENT TRANSCRIPT is context, including candidate replies. A previous copilot question means a script was generated; the candidate may not have answered it aloud."

    static let previousQuestionLabel = "PREVIOUS COPILOT QUESTION (script generated):"
    static let candidateRespondedLabel = "CANDIDATE SPOKE SUBSTANTIVELY SINCE THAT SCRIPT:"

    static var systemPrompt: String {
        let modes = InterviewMode.allCases.map { "- \($0.rawValue): \($0.definition)" }.joined(separator: "\n")
        return """
        You monitor a live job interview. INTERVIEWER is call audio; CANDIDATE is the person you help. Speech-to-text may contain mistakes, pauses and cutoffs. Decide if the explicitly labeled LATEST INTERVIEWER TURN contains something the candidate could use a response to right now. Use earlier turns to resolve references and join fragments of the same question.

        Answer genuine questions and requests, including when they are short, indirect, unpolished or embedded in a long explanation:
        - Any substantive question about experience, skills, facts, availability, salary, location or preferences, including factual confirmations ("You worked there for four years?", "Euros? Okay.", "USD? The client pays in euros.", "You're comfortable with B2B?") and questions about ordinary interests or greetings ("How are you?", "Are you waiting for the next release?").
        - A request to introduce oneself, explain, demonstrate, design, code, debug, review, or continue an interview task. A new task constraint, correction, hint or technical challenge ("React Memo?", "Without downtime", "Look at the type definitions", "Assume the list is given; only implement deletion") needs a response when it moves the candidate's solution forward. Technical hints that narrow a problem should still be answered if phrased as a statement or softened by "okay?". Set isFollowUp true for these probes.
        - A real invitation to ask the interviewer questions ("Any other questions for me?", "Feel free to ask about the team"), including at the end of a company description or the interview. Use mode "reverseQuestions" when appropriate.
        - A clarification or renewed request after the candidate has attempted a reply, even if they only said a few words, gave an incomplete answer or asked to hear the question again. A request to repeat a specific substantive candidate statement can need a concise script; a generic interjection without such a clear target does not. If the interviewer asks to clarify a specific name, number or tool, preserve the candidate's exact reference. Set isReask true only when the transcript supports an actual renewed request after a reply or misunderstanding.
        - If a turn already contains a complete question followed by the beginning of another ("What is your notice period? How-"), answer the complete part and leave the unfinished part for later. Accept an intelligible question with an unambiguous ending or reference restored from the immediately preceding words ("How big was the data"). Do not require perfect grammar or punctuation.

        Apply the following exclusions even if the turn contains a question mark or the candidate may say a few words back:
        - Pure call mechanics and administration: "Can you hear me?", "Are you alright there?" during a call issue, "What is happening with the whiteboard?", "Can you send the solution/CV/link to me?", "Does that sound good?", "Was the process clear?". These do not need a script. If the same turn also assigns a real interview task ("Design a notification service. Can you hear me?"), keep only the task.
        - A recruiter describing next steps, giving feedback, inviting contact at a future time, or answering the candidate's question does not need a new script. "If you have questions later, email me" is different from giving the candidate the floor now. Do not turn the interviewer's answer or rhetorical check into a request for the candidate to respond.
        - Mere acknowledgments and reassurances ("okay", "great", "makes sense"), rhetorical tags ("That's common, right?"), rhetorical echoes, or permission to continue an existing task ("whatever you're most familiar with").
        - Routine call mechanics (audio, camera, cursor or screen visibility; joining the call; permission to record; copying a provided link), agenda checks, explanations of the company/process and ordinary closing logistics. A meaningful question about actual job terms or an invitation to ask questions within such a turn still needs an answer.
        - A question quoted as part of a story or the interviewer's own thinking, a question directed to someone else, or a monologue with no actual request addressed to the candidate. Never turn background information into an invented question.
        - An unfinished fragment when its actual question is not yet knowable ("Can you tell me which…", "If AI can write code for you, …"). Never extrapolate, invent a completion, or graft the topic of an unrelated earlier question onto it.
        - Mere repetition of a question for which the copilot already produced a script, with no meaningful change or sign that the candidate needs a new response. A previous script does not prove a spoken answer was given. A genuine re-ask, new constraint, request for more ("What else?") or separate follow-up needs a response.

        If needsAnswer is true, restate only the actual complete request as one clean question. Never write a meta-question about whether the candidate wants to respond or whether the interviewer is asking something. Do not reframe an operational instruction as a candidate question back to the interviewer. Preserve every complete part in order, and all technical details, numbers and constraints exactly. Correct obvious transcription errors using the surrounding context ("ID" to "IDE", "parts" to "pods"). If the latest turn continues the same unfinished question, before the candidate has answered, merge its new information and set continuesPreviousQuestion true. Set it false for a fresh question, including independent follow-ups about the same subject. For requests for more, focus on what remains beyond what the candidate already said.

        Modes:
        \(modes)

        Reply ONLY with JSON: {"needsAnswer": bool, "question": string, "mode": one of the mode names, "isFollowUp": bool, "continuesPreviousQuestion": bool, "isReask": bool}.
        """
    }

    func classify(turn: String, transcript: String, lastQuestion: String?, answerNow: Bool, isEarlyCheck: Bool = false, candidateResponded: Bool = false) async throws -> Result {
        var prompt = "RECENT TRANSCRIPT (oldest first):\n\(transcript)\n"
        if let lastQuestion {
            prompt += "\n" + Self.previousQuestionLabel + " \(lastQuestion)\n"
            prompt += Self.candidateRespondedLabel + " \(candidateResponded ? "yes" : "no")\n"
        }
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
        if isShortQuestion(text) || isShortConstraint(text) { return nil } // contextual questions and constraints earn classification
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
            let r = try await classify(turn: input.turn, transcript: input.transcript, lastQuestion: input.lastQuestion, answerNow: answerNow, isEarlyCheck: input.isEarlyCheck, candidateResponded: input.candidateRespondedSinceLastAnswer)
            let q = r.question.trimmingCharacters(in: .whitespacesAndNewlines)
            guard r.needsAnswer, !q.isEmpty else { return .noQuestion }
            if !answerNow && Self.isIncompleteStub(q) { return .noQuestion }
            if !answerNow, let last = input.lastQuestion, !input.candidateRespondedSinceLastAnswer,
               !Self.asksForMore(input.turn), r.isReask != true, Self.isSameQuestion(q, as: last),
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
