import Foundation

/// Re-runs recorded moments of past sessions with the *current* code, prompts and models, and
/// compares the outcome with what happened then and with your labels (flags and ratings).
/// This is how a fix is shown to work on the real moments that went wrong.
struct Replayer {
    var llm: any LLMClient
    /// Applied to each session's recorded settings (e.g. to try another model).
    var adjustSettings: @Sendable (inout AppSettings) -> Void = { _ in }

    // MARK: Detection

    enum Decision: Equatable, Codable {
        case skipped(String), noQuestion, repeatOfLast, answered(question: String, mode: String), failed(String), unknown

        var answers: Bool { if case .answered = self { true } else { false } }

        var text: String {
            switch self {
            case .skipped(let r): "skipped (\(r))"
            case .noQuestion: "no question"
            case .repeatOfLast: "repeat of last question"
            case .answered(let q, let m): "answered “\(q)” [\(m)]"
            case .failed(let e): "failed: \(e)"
            case .unknown: "not recorded"
            }
        }
    }

    struct DetectionCase {
        var sessionID: UUID
        var utterance: Utterance
        var at: Date
        var transcript: String
        var lastQuestion: String?
        var original: Decision
        /// From your labels: true = should have answered, false = shouldn't have; nil = unlabeled.
        var expected: Bool?
        var labelReason: String?
    }

    enum Verdict: String, Codable {
        case fixed, regressed, stillWrong, stillRight, changed, same
        var isProblem: Bool { self == .regressed || self == .stillWrong }
    }

    struct DetectionResult {
        var c: DetectionCase
        var new: Decision
        var verdict: Verdict
    }

    static func originalDecision(_ tl: TraceTimeline, utterance: UUID) -> Decision {
        guard let e = tl.events.last(where: { ($0.type == TraceType.detectSkip || $0.type == TraceType.detectResult
            || $0.type == TraceType.detectError) && $0["utterance"]?.uuid == utterance && $0["force"]?.bool != true }) else { return .unknown }
        switch e.type {
        case TraceType.detectSkip: return .skipped(e["reason"]?.string ?? "?")
        case TraceType.detectError: return .failed(e["error"]?.string ?? "?")
        default:
            switch e["action"]?.string {
            case "answered": return .answered(question: e["question"]?.string ?? "", mode: e["mode"]?.string ?? "")
            case "noQuestion": return .noQuestion
            case "similarToLast": return .repeatOfLast
            default: return .unknown
            }
        }
    }

    /// One case per interviewer turn, with the transcript as it was when the turn ended.
    static func detectionCases(_ tl: TraceTimeline, record: SessionRecord?) -> [DetectionCase] {
        let utterances = tl.utterances.isEmpty ? (record?.utterances ?? []) : tl.utterances
        let answers = tl.answers.isEmpty ? (record?.answers ?? []) : tl.answers
        let flags = (record?.flags ?? []) + tl.flags.filter { f in !(record?.flags ?? []).contains { $0.id == f.id } }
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
            if let d = tl.events.first(where: { $0.type == TraceType.detectResult && $0["answer"]?.uuid == f.answerID }),
               let u = d["utterance"]?.uuid, expected[u] == nil {
                expected[u] = (false, "answer was replaced within seconds (premature trigger)")
            }
        }
        return interviewerTurns.map { u, at in
            let upTo = utterances.filter { $0.start <= at }
            let last = answers.last { $0.kind == .answer && $0.createdAt < at }?.question
            return DetectionCase(sessionID: tl.sessionID, utterance: u, at: at, transcript: Transcript.format(upTo, maxChars: 3500),
                                 lastQuestion: last, original: originalDecision(tl, utterance: u.id),
                                 expected: expected[u.id]?.0, labelReason: expected[u.id]?.1)
        }
    }

    /// Runs the live gate and detector on one case, exactly as `Copilot.onInterviewerTurn` would now.
    func decide(_ c: DetectionCase) async -> Decision {
        let text = c.utterance.text
        if QuestionDetector.isTrivial(text) { return .skipped("trivial") }
        let score = QuestionDetector.heuristicScore(text)
        if score < 0.3 && text.split(separator: " ").count < 8 { return .skipped("lowScore") }
        do {
            let r = try await QuestionDetector(llm: llm).classify(transcript: c.transcript, lastQuestion: c.lastQuestion, force: false)
            guard r.needsAnswer, !r.question.isEmpty else { return .noQuestion }
            if let last = c.lastQuestion, Copilot.similar(last, r.question) { return .repeatOfLast }
            return .answered(question: r.question, mode: r.interviewMode.rawValue)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func verdict(original: Decision, new: Decision, expected: Bool?) -> Verdict {
        if let expected {
            let was = original.answers == expected, now = new.answers == expected
            return was == now ? (now ? .stillRight : .stillWrong) : (now ? .fixed : .regressed)
        }
        if case .unknown = original { return .changed }
        return original.answers == new.answers ? .same : .changed
    }

    func replayDetection(_ cases: [DetectionCase]) async -> [DetectionResult] {
        var out: [DetectionResult] = []
        for c in cases {
            let new = await decide(c)
            out.append(DetectionResult(c: c, new: new, verdict: Self.verdict(original: c.original, new: new, expected: c.expected)))
        }
        return out
    }

    /// Model calls a detection replay would make (turns that pass the free heuristic gate).
    static func detectionCalls(_ cases: [DetectionCase]) -> Int {
        cases.filter { c in
            !QuestionDetector.isTrivial(c.utterance.text)
                && (QuestionDetector.heuristicScore(c.utterance.text) >= 0.3 || c.utterance.text.split(separator: " ").count >= 8)
        }.count
    }

    // MARK: Answers

    struct AnswerCase {
        var sessionID: UUID
        var answer: CopilotAnswer
        var interviewer: String
        var mode: InterviewMode
        var role: ModelRole
        var system: String
        var user: String
        var profileBrief: String
        var wanted: String?
        var flags: [SessionFlag]
        var rating: AnswerRating?
        var isFollowUp: Bool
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

    func answerCases(_ tl: TraceTimeline, record: SessionRecord, flaggedOnly: Bool) -> [AnswerCase] {
        Self.answerCases(tl, record: record, flaggedOnly: flaggedOnly, adjust: adjustSettings)
    }

    /// Rebuilds the exact prompts each answer was written from, with the current prompt code.
    static func answerCases(_ tl: TraceTimeline, record: SessionRecord, flaggedOnly: Bool,
                            adjust: (inout AppSettings) -> Void = { _ in }) -> [AnswerCase] {
        var settings = tl.settings ?? (try? Store.decoder.decode(AppSettings.self, from: Data(record.settingsSnapshot.utf8))) ?? AppSettings()
        adjust(&settings)
        let profile = tl.profile
        let utterances = record.utterances.isEmpty ? tl.utterances : record.utterances
        let answers = record.answers.isEmpty ? tl.answers : record.answers
        let retriever = Retriever(profile: profile)
        return answers.compactMap { a in
            guard a.kind == .answer, !a.full.isEmpty else { return nil }
            let flags = record.flags.filter { $0.answerID == a.id }
            let rating = record.rating(for: a.id)
            if flaggedOnly && flags.isEmpty && rating?.good != false { return nil }
            let upTo = utterances.filter { $0.start <= a.createdAt }
            let interviewerLines = upTo.filter { $0.speaker == .interviewer }.suffix(2).map(\.text)
            let detection = tl.detection(for: a.id)
            let isFollowUp = detection?["isFollowUp"]?.bool ?? false
            let builder = AnswerPrompt(profile: profile, settings: settings,
                                       ledger: LedgerBuilder.ledger(before: a.createdAt, answers: answers, profile: profile),
                                       conversation: Transcript.format(upTo, maxChars: 5000),
                                       lastInterviewerLine: interviewerLines.last ?? "", retriever: retriever)
            return AnswerCase(sessionID: record.id, answer: a, interviewer: interviewerLines.joined(separator: "\n"), mode: a.mode,
                              role: AnswerPrompt.role(for: a.mode, hasImages: false), system: builder.system(),
                              user: builder.user(question: a.question, mode: a.mode, isFollowUp: isFollowUp),
                              profileBrief: profile?.brief(maxResumeChars: 6_000, maxJDChars: 3_000) ?? "", wanted: rating?.wanted,
                              flags: flags, rating: rating, isFollowUp: isFollowUp, prompt: builder)
        }
    }

    func replayAnswers(_ cases: [AnswerCase]) async -> [AnswerResult] {
        let judge = AnswerJudge(llm: llm)
        var out: [AnswerResult] = []
        for c in cases {
            do {
                let new = try await llm.complete(c.role, AnswerPrompt.fullRequest(system: c.system, user: c.user, mode: c.mode),
                                                 purpose: .full)
                let (winner, cmp) = try await judge.compare(question: c.answer.question, interviewer: c.interviewer,
                                                            profileBrief: c.profileBrief, wanted: c.wanted,
                                                            first: c.answer.full, second: new)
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
                md += "- Unlabeled turns whose decision changed: \(count(.changed)) (review these)\n\n"
                for r in detection where r.verdict != .same && r.verdict != .stillRight {
                    md += "### \(r.verdict.rawValue): “\(r.c.utterance.text.prefix(160))”\n\n"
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
                    md += "Judge: \(r.reason)\n\n**Original:**\n\n\(r.c.answer.full)\n\n**New:**\n\n\(r.newAnswer)\n\n"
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
                     "now": r.new.text, "expected": r.c.expected.map { $0 as Any } ?? NSNull(), "verdict": r.verdict.rawValue] as [String: Any]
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
            let out = dir ?? Store.dir("evals").appendingPathComponent("runs/\(Self.stamp())-replay", isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try markdown.write(to: out.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
            try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
                .write(to: out.appendingPathComponent("results.json"))
            return out
        }

        static func stamp() -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            return f.string(from: Date())
        }
    }
}
