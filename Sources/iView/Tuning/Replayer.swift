import Foundation

/// Re-runs recorded moments of past sessions with the *current* code, prompts and models, and
/// compares the outcome with what happened then and with your labels (flags and ratings).
/// This is how a fix is shown to work on the real moments that went wrong.
struct Replayer {
    var llm: any LLMClient
    /// Applied to each session's recorded settings (e.g. to try another model).
    var adjustSettings: @Sendable (inout AppSettings) -> Void = { _ in }

    // MARK: Detection

    struct DetectionCase {
        var sessionID: UUID
        var utterance: Utterance
        var at: Date
        /// What detection read at that moment, rebuilt the way live builds it.
        var input: QuestionDetector.Input
        var original: Detection
        /// A check made while the turn was still going (an early answer's trigger), not its end.
        var earlyCheck = false
        /// From your labels: true = should have answered, false = shouldn't have; nil = unlabeled.
        var expected: Bool?
        var labelReason: String?
    }

    enum Verdict: String, Codable {
        case fixed, regressed, stillWrong, stillRight, changed, same, unavailable
        var isProblem: Bool { self == .regressed || self == .stillWrong }
    }

    struct DetectionResult {
        var c: DetectionCase
        var new: Detection
        var verdict: Verdict
    }

    /// What live decided for an automatic turn (Answer now presses are left out).
    static func originalDecision(_ s: RecordedSession, utterance: UUID) -> Detection {
        s.detection(forUtterance: utterance, turnEndOnly: true).flatMap(Detection.init(event:)) ?? .unknown
    }

    /// One case per interviewer turn, with the conversation as it was when the turn ended, plus one per
    /// early check made while a turn was still going (unlabeled; they show how early answers start).
    /// Turns that arrived while auto-answer was off are left out: detection never ran on them.
    static func detectionCases(_ s: RecordedSession, reviews: [UUID: EvalCase] = [:]) -> [DetectionCase] {
        (turnEndCases(s, reviews: reviews) + earlyCheckCases(s)).sorted { $0.at < $1.at }
    }

    /// Detection uses the question as it stood at that moment. A later in-place
    /// update must not leak its final question into earlier replay decisions.
    private static func priorAnswer(_ s: RecordedSession, before at: Date, excluding excluded: UUID? = nil) -> [CopilotAnswer] {
        guard var answer = s.answers.last(where: { $0.kind == .answer && $0.createdAt < at && $0.id != excluded }) else { return [] }
        if let event = s.timeline.events.last(where: {
            $0.answerID == answer.id && $0.t < at && ($0.type == TraceType.answerStart || $0.type == TraceType.answerUpdate)
        }), let question = event["question"]?.string {
            answer.question = question
        }
        return [answer]
    }

    /// The early checks of a session: what had been said of the turn when each ran, and what it decided.
    static func earlyCheckCases(_ s: RecordedSession) -> [DetectionCase] {
        let tl = s.timeline
        let language = s.settings?.language ?? s.record.language
        let detects = tl.events.filter { $0.type.hasPrefix("detect.") && DetectionTrigger(event: $0) == .earlyCheck }
        return detects.enumerated().compactMap { i, call in
            guard call.type == TraceType.detectCall, let id = call["utterance"]?.uuid,
                  // Its result is the next early event for the turn; a check cut off by the turn's end has none.
                  let result = detects[(i + 1)...].first(where: { $0["utterance"]?.uuid == id }),
                  let original = Detection(event: result) else { return nil }
            let heard = s.utterances(asOf: call.t)
            guard let turn = heard.first(where: { $0.id == id }) else { return nil }
            let input = QuestionDetector.input(turn: turn, conversation: heard,
                                               answers: priorAnswer(s, before: call.t),
                                               language: language, isEarlyCheck: true, candidateInterim: call["candidateInterim"]?.string ?? "")
            return DetectionCase(sessionID: tl.sessionID, utterance: turn, at: call.t, input: input, original: original, earlyCheck: true)
        }
    }

    static func turnEndCases(_ s: RecordedSession, reviews: [UUID: EvalCase] = [:]) -> [DetectionCase] {
        let tl = s.timeline, utterances = s.utterances, flags = s.flags
        let language = s.settings?.language ?? s.record.language
        let turnEnds = tl.events.filter { $0.type == TraceType.sttTurnEnd && $0["speaker"]?.string == "interviewer" && $0["manual"]?.bool != true }
        let interviewerTurns: [(u: Utterance, at: Date)] = turnEnds.compactMap { e in
            guard let id = e["utterance"]?.uuid, let u = utterances.first(where: { $0.id == id }) else { return nil }
            return (u, e.t)
        }
        func turn(before date: Date) -> UUID? {
            interviewerTurns.last { $0.at <= date.addingTimeInterval(1) && date.timeIntervalSince($0.at) <= 45 }?.u.id
        }
        var expected: [UUID: (Bool, String)] = [:]
        for f in flags where f.category == .missedQuestion {
            let target = interviewerTurns.contains { $0.u.id == f.utteranceID } ? f.utteranceID : turn(before: f.at)
            if let target { expected[target] = (true, f.isAuto ? "auto flag \(f.signal ?? "")" : "you flagged a missed question") }
        }
        for f in flags where f.signal == "supersededQuickly" {
            if let d = tl.events.first(where: {
                $0.type == TraceType.detectResult
                    && $0["answer"]?.uuid == f.answerID
                    && DetectionTrigger(event: $0) == .turnEnd
            }),
               let u = d["utterance"]?.uuid, expected[u] == nil {
                expected[u] = (false, "answer was replaced within seconds (premature trigger)")
            }
        }
        return interviewerTurns.compactMap { u, at in
            let original = originalDecision(s, utterance: u.id)
            if original == .skipped(.autoAnswerOff) { return nil }
            // Like live: a turn answered early is decided as if that answer weren't there yet.
            let early = tl.earlyAnswer(forTurn: u.id)
            let call = tl.events.first { $0.type == TraceType.detectCall && $0["utterance"]?.uuid == u.id
                && DetectionTrigger(event: $0) == .turnEnd && $0.t >= at }
            let moment = call?.t ?? at
            let input = QuestionDetector.input(turn: u, conversation: s.utterances(asOf: moment),
                                               answers: priorAnswer(s, before: moment, excluding: early),
                                               language: language, candidateInterim: call?["candidateInterim"]?.string ?? "")
            if let reviewed = reviews[u.id], reviewed.sessionID == s.id, reviewed.utteranceText == u.text,
               let review = reviewed.detectionReview {
                return DetectionCase(sessionID: tl.sessionID, utterance: u, at: at, input: input, original: original,
                                     expected: reviewed.expectedAnswer, labelReason: "reviewed: " + review.reason)
            }
            return DetectionCase(sessionID: tl.sessionID, utterance: u, at: at, input: input, original: original,
                                 expected: expected[u.id]?.0, labelReason: expected[u.id]?.1)
        }
    }

    /// Decides one case exactly as the live copilot would now.
    func decide(_ c: DetectionCase) async -> Detection {
        await QuestionDetector(llm: llm).decide(c.input, answerNow: false)
    }

    static func verdict(original: Detection, new: Detection, expected: Bool?) -> Verdict {
        guard original.isAvailable && new.isAvailable else { return .unavailable }
        if let expected {
            let was = original.answers == expected, now = new.answers == expected
            return was == now ? (now ? .stillRight : .stillWrong) : (now ? .fixed : .regressed)
        }
        return original.answers == new.answers ? .same : .changed
    }

    func replayDetection(_ cases: [DetectionCase], jobs: Int = 1) async -> [DetectionResult] {
        guard jobs > 1, cases.count > 1 else {
            var out: [DetectionResult] = []
            for c in cases {
                let new = await decide(c)
                out.append(DetectionResult(c: c, new: new, verdict: Self.verdict(original: c.original, new: new, expected: c.expected)))
            }
            return out
        }
        var results = [DetectionResult?](repeating: nil, count: cases.count)
        var next = cases.indices.makeIterator()
        await withTaskGroup(of: (Int, DetectionResult).self) { group in
            func startNext() -> Bool {
                guard let i = next.next() else { return false }
                let c = cases[i]
                group.addTask {
                    let new = await decide(c)
                    return (i, DetectionResult(c: c, new: new, verdict: Self.verdict(original: c.original, new: new, expected: c.expected)))
                }
                return true
            }
            for _ in 0..<max(1, jobs) where !startNext() { break }
            for await (i, r) in group {
                results[i] = r
                _ = startNext()
            }
        }
        return results.compactMap { $0 }
    }

    /// Model calls a detection replay would make (turns that pass the free pre-check).
    static func detectionCalls(_ cases: [DetectionCase]) -> Int {
        cases.filter { QuestionDetector.automaticDecisionWithoutModel($0.input) == nil }.count
    }

    // MARK: Answers

    struct AnswerCase {
        var sessionID: UUID
        var answer: CopilotAnswer
        var interviewer: String
        var mode: InterviewMode
        /// The tier of the answer this one followed.
        var previousTier: AnswerTier?
        /// Tier, model role and requests, planned exactly as the live copilot plans them.
        var plan: AnswerPlan
        /// Set when live started this answer early and rewrote it once the question was finished.
        var update: TraceTimeline.AnswerUpdate?
        /// The request that produced the answer as it stands.
        var request: LLMRequest {
            guard let update, !update.draft.isEmpty else { return plan.full }
            return update.fromInstant
                ? plan.continueFromInstantRequest(instant: update.draft, question: update.question)
                : plan.updateRequest(draft: update.draft, question: update.question)
        }
        var tier: AnswerTier { plan.tier }
        var system: String { plan.system }
        var user: String { plan.user }
        var profileBrief: String
        var wanted: String?
        var flags: [SessionFlag]
        var rating: AnswerRating?
        var isFollowUp: Bool
        /// Original first-draft answer before user refinements (falls back to `answer.full` when unrefined).
        var baseline: String?
        /// The context the prompts were built from (kept for eval cases).
        var prompt: AnswerPrompt
    }

    struct AnswerResult {
        var c: AnswerCase
        var newAnswer: String
        /// 1 = original better, 2 = new better, nil = tie (or judge failed).
        var winner: Int?
        var reason: String
        var error: String?
    }

    func answerCases(_ s: RecordedSession, flaggedOnly: Bool) -> [AnswerCase] {
        Self.answerCases(s, flaggedOnly: flaggedOnly, adjust: adjustSettings)
    }

    /// Rebuilds the exact prompts each answer was written from, with the current prompt code.
    static func answerCases(_ s: RecordedSession, flaggedOnly: Bool,
                            adjust: (inout AppSettings) -> Void = { _ in }) -> [AnswerCase] {
        var settings = s.settings ?? AppSettings()
        adjust(&settings)
        let answers = s.answers
        // One retriever per profile + project set the session used.
        struct RetrieverKey: Hashable {
            var profile: Profile?
            var projects: [ProjectContext]
        }
        var retrievers: [RetrieverKey: Retriever] = [:]
        func retriever(for p: Profile?, projects: [ProjectContext]) -> Retriever {
            let key = RetrieverKey(profile: p, projects: projects)
            if let r = retrievers[key] { return r }
            let r = Retriever(profile: p, projects: projects)
            retrievers[key] = r
            return r
        }
        let ledgerInputs = s.timeline.completedAnswersAtPlan()
        let recordOnly = answers.filter { ledgerInputs[$0.id] == nil }
        return answers.compactMap { a in
            // Cut-off answers aren't a fair "original" to judge a new answer against.
            guard a.kind == .answer, !a.full.isEmpty, a.status != .cancelled else { return nil }
            let flags = s.flags.filter { $0.answerID == a.id }
            let rating = s.rating(for: a.id)
            if flaggedOnly && flags.isEmpty && rating?.good != false { return nil }
            let rebuilt = s.timeline.events.last {
                $0.type == TraceType.answerUpdate && $0.answerID == a.id
                    && ($0["planRebuilt"]?.bool == true || $0["splitTurn"]?.bool == true)
            }
            let moment = rebuilt?.t ?? a.createdAt
            let update = s.timeline.answerUpdate(of: a.id)
            let profile = s.profile(at: moment)
            let projects = s.projects(at: moment)
            let upTo = s.utterances(asOf: moment)
            let interviewerLines = upTo.filter { $0.speaker == .interviewer }.suffix(2).map(\.text)
            let promptEvent = rebuilt ?? s.timeline.events.first { $0.type == TraceType.answerStart && $0.answerID == a.id }
            let interim = (promptEvent?["candidateInterim"]?.string).map { [Speaker.me: $0] } ?? [:]
            let detection = s.detection(for: a.id)
            let isFollowUp = rebuilt?["isFollowUp"]?.bool ?? detection?["isFollowUp"]?.bool ?? false
            let previousTier = rebuilt != nil
                ? rebuilt?["previousTier"]?.string.flatMap(AnswerTier.init(rawValue:))
                : answers.last { $0.kind == .answer && $0.createdAt < a.createdAt }?.tier
            let planQuestion = rebuilt?["question"]?.string ?? update?.askedFirst ?? a.question
            let builder = AnswerPrompt(profile: profile, settings: settings,
                                       ledger: LedgerBuilder.ledger(before: .distantFuture,
                                           answers: ledgerInputs[a.id].map { completed in
                                               recordOnly.filter { $0.createdAt < moment } + completed
                                           } ?? answers.filter { $0.createdAt < moment && $0.id != a.id }, profile: profile),
                                       conversation: Transcript.format(upTo, interim: interim, maxChars: AnswerPrompt.conversationChars),
                                       lastInterviewerLine: interviewerLines.last ?? "",
                                       retriever: retriever(for: profile, projects: projects),
                                       rightNow: s.localFacts(at: moment)?.promptBlock(moment) ?? "",
                                       projects: projects, sessionDirective: s.timeline.sessionDirective(at: moment))
            let baseline = !a.refinements.isEmpty ? s.timeline.firstRefinePrevious(of: a.id) : nil
            return AnswerCase(sessionID: s.id, answer: a, interviewer: interviewerLines.joined(separator: "\n"), mode: a.mode,
                              previousTier: previousTier,
                              plan: builder.plan(question: planQuestion, mode: a.mode, isFollowUp: isFollowUp,
                                                 previousTier: previousTier,
                                                 extra: a.walkthroughProject.map(AnswerPrompt.projectWalkthroughTask)),
                              update: update,
                              profileBrief: profile?.brief(maxResumeChars: 6_000, maxJDChars: 3_000) ?? "", wanted: rating?.wanted,
                              flags: flags, rating: rating, isFollowUp: isFollowUp, baseline: baseline, prompt: builder)
        }
    }

    func replayAnswers(_ cases: [AnswerCase]) async -> [AnswerResult] {
        let judge = AnswerJudge(llm: llm)
        var out: [AnswerResult] = []
        for c in cases {
            do {
                let new = try await llm.complete(c.plan.role, c.request, purpose: c.update == nil ? .full : .update)
                let (winner, cmp) = try await judge.compare(question: c.answer.question, interviewer: c.interviewer,
                                                            profileBrief: c.profileBrief, wanted: c.wanted,
                                                            first: c.baseline ?? c.answer.full, second: new, conversation: c.prompt.conversation,
                                                            evidence: c.prompt.judgingEvidence(for: c.answer.question))
                out.append(AnswerResult(c: c, newAnswer: new, winner: winner, reason: cmp.reason))
            } catch {
                out.append(AnswerResult(c: c, newAnswer: "", winner: nil, reason: "", error: error.localizedDescription))
            }
        }
        return out
    }

    // MARK: Report

    struct Report {
        var sessions: [SessionRecord]
        var detection: [DetectionResult] = []
        var answers: [AnswerResult] = []
        var promptVersion = PromptRegistry.version

        var markdown: String {
            var md = "# iView replay · prompts \(promptVersion) · \(Date().formatted(date: .abbreviated, time: .shortened))\n\n"
            md += "Sessions: " + sessions.map { "\($0.title) (\($0.startedAt.formatted(date: .abbreviated, time: .shortened)), prompts \($0.promptVersion.isEmpty ? "?" : $0.promptVersion))" }
                .joined(separator: "; ") + "\n\n"
            if !detection.isEmpty {
                let count = { (v: Verdict) in detection.filter { $0.verdict == v }.count }
                let labeled = detection.filter { $0.c.expected != nil }.count
                md += "## Detection (\(detection.count) interviewer turns, \(labeled) labeled)\n\n"
                md += "- Fixed: \(count(.fixed)) · Regressed: \(count(.regressed)) · Still wrong: \(count(.stillWrong)) · Still right: \(count(.stillRight))\n"
                md += "- Unavailable original or new decisions: \(count(.unavailable))\n"
                md += "- Unlabeled turns whose decision changed: \(count(.changed)) (review these)\n\n"
                for r in detection where r.verdict != .same && r.verdict != .stillRight {
                    md += "### \(r.verdict.rawValue)\(r.c.earlyCheck ? " (early check)" : ""): “\(r.c.utterance.text.prefix(160))”\n\n"
                    md += "- Then: \(r.c.original.text)\n- Now: \(r.new.text)\n"
                    if let reason = r.c.labelReason { md += "- Label: should \(r.c.expected == true ? "answer" : "not answer") (\(reason))\n" }
                    md += "\n"
                }
            }
            if !answers.isEmpty {
                let newWins = answers.filter { $0.winner == 2 }.count, oldWins = answers.filter { $0.winner == 1 }.count
                let errors = answers.filter { $0.error != nil }.count
                md += "## Answers (\(answers.count) replayed)\n\n- New version better: \(newWins) · Original better: \(oldWins) · Tie: \(answers.count - newWins - oldWins - errors) · Errors: \(errors)\n\n"
                for r in answers {
                    let verdict = r.error != nil ? "error" : r.winner == 2 ? "new better" : r.winner == 1 ? "original better" : "tie"
                    md += "### \(verdict): \(r.c.answer.question)\n\n"
                    if !r.c.flags.isEmpty { md += "Flags: " + r.c.flags.map { [$0.category?.label, $0.signal, $0.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }.joined(separator: "; ") + "\n\n" }
                    if let w = r.c.wanted, !w.isEmpty { md += "Needed instead: \(w)\n\n" }
                    if let e = r.error { md += "Error: \(e)\n\n"; continue }
                    md += "Judge: \(r.reason)\n\n**Original:**\n\n\(r.c.baseline ?? r.c.answer.full)\n\n**New:**\n\n\(r.newAnswer)\n\n"
                }
            }
            return md
        }

        var json: [String: Any] {
            [
                "promptVersion": promptVersion,
                "sessions": sessions.map(\.id.uuidString),
                "detection": detection.map { r in
                    ["utterance": r.c.utterance.id.uuidString, "text": r.c.utterance.text, "then": r.c.original.text,
                     "now": r.new.text, "expected": r.c.expected.map { $0 as Any } ?? NSNull(), "verdict": r.verdict.rawValue,
                     "earlyCheck": r.c.earlyCheck] as [String: Any]
                },
                "answers": answers.map { r in
                    ["answer": r.c.answer.id.uuidString, "question": r.c.answer.question,
                     "winner": r.winner.map { $0 == 2 ? "new" : "original" } ?? (r.error == nil ? "tie" : "error"),
                     "reason": r.reason, "error": r.error ?? NSNull()] as [String: Any]
                },
            ]
        }

        /// Writes `report.md` and `results.json` under `evals/runs/<timestamp>-replay` (or `dir`).
        func write(to dir: URL? = nil) throws -> URL {
            try RunReport.write(markdown: markdown, json: JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
                                kind: "replay", to: dir)
        }
    }
}
