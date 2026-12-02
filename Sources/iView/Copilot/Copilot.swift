import Foundation
import Observation

struct CopilotAnswer: Identifiable, Codable, Hashable {
    enum Kind: String, Codable { case answer, recap, followUps, askThem, screen }
    enum Status: String, Codable { case thinking, streaming, done, failed, cancelled }

    var id = UUID()
    var kind: Kind
    var question: String
    var mode: InterviewMode
    var createdAt = Date()
    var instant: String = ""
    var full: String = ""
    var status: Status = .thinking
    var error: String?
    var verification: String?
    var refinements: [String] = []
    var screenshotCount = 0
    /// The tier and model that wrote the full answer (shown on the answer card).
    var tier: AnswerTier?
    var model: String?

    var isActive: Bool { status == .thinking || status == .streaming }

    /// The verification note when the verifier found nothing to flag.
    static let consistent = "✓ Consistent with your resume and earlier claims"

    private enum CodingKeys: String, CodingKey {
        case id, kind, question, mode, createdAt, instant, full, status, error, verification, refinements, screenshotCount, tier, model
    }
}

extension CopilotAnswer {
    /// Tolerant: answers saved in sessions by older versions keep loading.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .answer
        question = (try? c.decode(String.self, forKey: .question)) ?? ""
        mode = (try? c.decode(InterviewMode.self, forKey: .mode)) ?? .general
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? .distantPast
        instant = (try? c.decode(String.self, forKey: .instant)) ?? ""
        full = (try? c.decode(String.self, forKey: .full)) ?? ""
        // A saved answer is never still streaming.
        let saved = (try? c.decode(Status.self, forKey: .status)) ?? .done
        status = saved == .thinking || saved == .streaming ? .done : saved
        error = try? c.decode(String.self, forKey: .error)
        verification = try? c.decode(String.self, forKey: .verification)
        refinements = (try? c.decode([String].self, forKey: .refinements)) ?? []
        screenshotCount = (try? c.decode(Int.self, forKey: .screenshotCount)) ?? 0
        tier = try? c.decode(AnswerTier.self, forKey: .tier)
        model = try? c.decode(String.self, forKey: .model)
    }
}

/// The live answer engine: detection → routing → two-stage streaming → ledger & tracking.
@MainActor
@Observable
final class Copilot {
    @ObservationIgnored unowned let host: any CopilotHost

    private(set) var answers: [CopilotAnswer] = []
    var currentIndex: Int?
    private(set) var detecting = false
    var modeLock: InterviewMode?
    private(set) var ledger: [LedgerFact] = []
    private(set) var covered: Set<Int> = []
    private(set) var nextPoint: Int?
    private(set) var stageIndex = 0
    /// A short status after auto-detect passed on a turn ("No question detected"), cleared after a few seconds.
    private(set) var detectionNote: String?
    @ObservationIgnored private var answerShownAt = Date()
    @ObservationIgnored private var lastSpokeAt: Date?
    @ObservationIgnored private var lastProgressAt = Date()

    @ObservationIgnored private var tasks: [UUID: [Task<Void, Never>]] = [:]
    @ObservationIgnored private var plans: [UUID: AnswerPlan] = [:]
    @ObservationIgnored private var tracker: TeleprompterTracker?
    @ObservationIgnored private var trackedPoints: [ScriptPoint] = []
    @ObservationIgnored private var retriever = Retriever(profile: nil)
    @ObservationIgnored private var retrieverProfile: Profile.Version?
    @ObservationIgnored private var classifyTask: Task<Void, Never>?
    /// The answer started early for an interviewer turn still in progress (see `interviewerSpoke`).
    @ObservationIgnored private var early: (utterance: UUID, answer: UUID, question: String)?
    @ObservationIgnored private var lastEarlyCheck: (utterance: UUID, at: Date)?

    /// A turn earns an early check once it has run this long and has this many words…
    static let earlyAfterSeconds: TimeInterval = 5
    static let earlyAfterWords = 10
    /// …and is checked again at most this often while the interviewer keeps talking.
    static let earlyRecheckSeconds: TimeInterval = 3

    init(host: any CopilotHost) { self.host = host }

    var current: CopilotAnswer? {
        guard let i = currentIndex, answers.indices.contains(i) else { return nil }
        return answers[i]
    }

    // MARK: Session lifecycle

    func reset(context: SessionContext) {
        cancelAll()
        answers = []
        plans = [:]
        early = nil
        lastEarlyCheck = nil
        currentIndex = nil
        ledger = context.profile?.prep?.ledger ?? []
        adopt(context.profile, force: true, trace: false) // the session start already records the profile
    }

    /// The active profile changed during a session: search its documents, and keep the claims
    /// already made in this interview while swapping the old profile's prep facts for the new one's.
    func profileDidChange() {
        let profile = host.sessionContext.profile
        ledger = LedgerBuilder.ledger(before: .distantFuture, answers: answers, profile: profile)
        adopt(profile, force: true)
    }

    /// Starts using a profile (or a newer edit of it) for retrieval, and records it in the trace so
    /// replay rebuilds later answers from the same profile.
    private func adopt(_ p: Profile?, force: Bool = false, trace: Bool = true) {
        guard force || p?.version != retrieverProfile else { return }
        retriever = Retriever(profile: p)
        retrieverProfile = p?.version
        guard trace else { return }
        Trace.log(TraceType.contextProfile, ["profileID": .id(p?.id), "profileName": .s(p?.name),
                                             "profile": p?.json.map { Trace.blob($0) } ?? .null])
    }

    // MARK: Triggers

    /// Called whenever the interviewer finishes a turn.
    func onInterviewerTurn(_ u: Utterance) {
        // Auto-answer is the copilot's on/off switch, not part of detection.
        guard host.copilotSettings.autoAnswer else { return logDetection(.skipped(.autoAnswerOff), turn: u, answerNow: false) }
        // The free pre-check runs before superseding a classification in flight, so an "okay" can't cancel a real question.
        if let skip = QuestionDetector.prefilter(u.text) { return logDetection(.skipped(skip), turn: u, answerNow: false) }
        detect(answerNow: false, turn: u)
    }

    /// Hotkey / button: answer whatever was just asked, even if auto-answer missed it.
    func answerNow() {
        Trace.log(TraceType.uiAction, ["action": "answerNow"])
        detect(answerNow: true, turn: host.transcript.lastUtterance(of: .interviewer))
    }

    /// The interviewer said more of a turn they haven't finished. Speed matters most, so a long question
    /// gets an early answer: once the turn has run a few seconds, each new stretch of speech is checked
    /// (at most every few seconds), and the first time detection finds a question, the answer starts.
    /// When the turn ends, `onInterviewerTurn` keeps that answer or updates it for the whole question.
    func interviewerSpoke(at now: Date = Date()) {
        let s = host.copilotSettings
        guard s.autoAnswer, s.earlyAnswers, !detecting,
              let u = host.transcript.openUtterance(of: .interviewer), early?.utterance != u.id,
              now.timeIntervalSince(u.start) >= Self.earlyAfterSeconds,
              u.text.split(separator: " ").count >= Self.earlyAfterWords,
              QuestionDetector.prefilter(u.text) == nil else { return }
        if let last = lastEarlyCheck, last.utterance == u.id, now.timeIntervalSince(last.at) < Self.earlyRecheckSeconds { return }
        lastEarlyCheck = (u.id, now)
        detect(answerNow: false, turn: u, earlyCheck: true)
    }

    /// The early answer for `turn`, if one is still on screen (not cut off or failed).
    private func earlyAnswer(for turn: Utterance?) -> (answer: UUID, question: String)? {
        guard let e = early, e.utterance == turn?.id,
              let a = answers.first(where: { $0.id == e.answer }), a.status != .cancelled, a.status != .failed else { return nil }
        return (e.answer, e.question)
    }

    private func detect(answerNow: Bool, turn: Utterance?, earlyCheck: Bool = false) {
        if classifyTask != nil, detecting { Trace.log(TraceType.detectResult, ["action": "superseded"]) }
        classifyTask?.cancel()
        detecting = true
        // At the end of a turn answered early, detection decides the whole turn as if the early answer
        // weren't there (replay does the same), then the result keeps or updates that answer.
        let mine = answerNow || earlyCheck ? nil : earlyAnswer(for: turn)
        let input = QuestionDetector.input(turn: turn, conversation: host.transcript.utterances,
                                           answers: answers.filter { $0.id != mine?.answer })
        let detector = QuestionDetector(llm: host.llm)
        let started = Date()
        var call: [String: TraceValue] = ["force": .bool(answerNow), "utterance": .id(turn?.id)]
        if earlyCheck { call["early"] = true }
        Trace.log(TraceType.detectCall, call)
        classifyTask = Task {
            defer { if !Task.isCancelled { detecting = false } }
            let detection = await detector.decide(input, answerNow: answerNow)
            guard !Task.isCancelled else { return }
            var extra: [String: TraceValue] = ["ms": .n(Int(Date().timeIntervalSince(started) * 1000))]
            if earlyCheck {
                extra["early"] = true
                // Mid-turn, only a question starts something; anything else waits for more speech, silently.
                if case .answered(let question, let mode, let isFollowUp) = detection, let turn {
                    let id = startAnswer(question: question, mode: modeLock ?? mode, isFollowUp: isFollowUp, trigger: "early")
                    early = (turn.id, id, question)
                    extra["answer"] = .id(id)
                }
            } else if let mine {
                extra["earlyAnswer"] = .id(mine.answer)
                let (answer, outcome) = settleEarly(mine, with: detection)
                extra["answer"] = .id(answer)
                extra["earlyOutcome"] = .string(outcome)
                early = nil
            } else {
                extra["answer"] = .id(act(on: detection, answerNow: answerNow))
            }
            logDetection(detection, turn: turn, answerNow: answerNow, extra)
        }
    }

    /// Acts on a turn's decision: answers, or says why not. Returns the answer started, if any.
    private func act(on detection: Detection, answerNow: Bool) -> UUID? {
        switch detection {
        case .answered(let question, let mode, let isFollowUp):
            return startAnswer(question: question, mode: modeLock ?? mode, isFollowUp: isFollowUp,
                               trigger: answerNow ? "answerNow" : "auto")
        case .fallback(let question, let error):
            host.show(.warning, "Question detection failed: \(error)")
            return startAnswer(question: question, mode: modeLock ?? .general, isFollowUp: false, trigger: "detectFallback")
        case .failed(let error):
            host.show(.warning, "Question detection failed: \(error)")
        case .noQuestion:
            if answerNow { host.show(.info, "No question detected. Type one below.") } else { note("No question detected") }
        case .repeatQuestion:
            note("Same question as before")
        case .skipped(.emptyTranscript):
            if answerNow { host.show(.info, "No question detected yet. Type one below.") }
        case .skipped, .unknown:
            break
        }
        return nil
    }

    /// The turn answered early has ended. The early answer stays when the whole question is the one it
    /// answered (or detection found nothing better); when the question grew, a finished early answer
    /// is updated in place and one still streaming is replaced. Returns the answer now shown and how.
    private func settleEarly(_ mine: (answer: UUID, question: String), with detection: Detection) -> (UUID, String) {
        guard case .answered(let question, let mode, let isFollowUp) = detection,
              !QuestionDetector.isRepeat(question, of: mine.question) else { return (mine.answer, "kept") }
        if answers.first(where: { $0.id == mine.answer })?.status == .done {
            updateAnswer(mine.answer, to: question)
            return (mine.answer, "updated")
        }
        let id = startAnswer(question: question, mode: modeLock ?? mode, isFollowUp: isFollowUp, trigger: "auto")
        return (id, "replaced")
    }

    private func logDetection(_ d: Detection, turn: Utterance?, answerNow: Bool, _ extra: [String: TraceValue] = [:]) {
        let (type, data) = d.trace(turn: turn?.text)
        var fields = data.merging(extra) { _, new in new }
        fields["utterance"] = .id(turn?.id)
        fields["force"] = .bool(answerNow)
        Trace.log(type, fields)
    }

    /// A question typed into the overlay.
    func ask(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        Trace.log(TraceType.uiAction, ["action": "ask", "text": .string(q)])
        if let lock = modeLock { startAnswer(question: q, mode: lock, isFollowUp: false, trigger: "typed"); return }
        detecting = true
        let detector = QuestionDetector(llm: host.llm)
        Task {
            let r = try? await detector.classify(transcript: "INTERVIEWER: \(q)", lastQuestion: nil, answerNow: true)
            detecting = false
            startAnswer(question: q, mode: r?.interviewMode ?? .general, isFollowUp: false, trigger: "typed")
        }
    }

    // MARK: Answering

    @discardableResult
    func startAnswer(question: String, mode: InterviewMode, isFollowUp: Bool,
                     kind: CopilotAnswer.Kind = .answer, images: [LLMImage] = [], extra: String? = nil,
                     trigger: String = "manual") -> UUID {
        var answer = CopilotAnswer(kind: kind, question: question, mode: mode)
        cancelStreaming(supersededBy: answer.id)
        logTeleprompter()
        adopt(host.sessionContext.profile)
        answer.screenshotCount = images.count
        // A prepared answer that matches the question shows instantly as the first line.
        let ready = kind == .answer ? ReadyAnswers.match(question, in: readyAnswers) : nil
        let plan = answerPrompt(host.copilotSettings).plan(question: question, mode: mode, kind: kind, isFollowUp: isFollowUp,
                                                   previousTier: answers.last { $0.kind == .answer }?.tier, extra: extra,
                                                   images: images, hasReadyAnswer: ready != nil)
        answer.tier = plan.tier
        answer.model = host.llm.model(plan.role).model
        Trace.log(TraceType.answerStart, answerID: answer.id, [
            "kind": .string(kind.rawValue), "mode": .string(mode.rawValue), "question": .string(question),
            "isFollowUp": .bool(isFollowUp), "trigger": .string(trigger), "screenshots": .n(images.count),
            "modeLocked": .bool(modeLock != nil), "tier": .string(plan.tier.rawValue), "model": .s(answer.model),
        ])
        answers.append(answer)
        currentIndex = answers.count - 1
        host.answerWillShow()
        stageIndex = 0
        detectionNote = nil
        resetTracking()
        plans[answer.id] = plan

        var started: [Task<Void, Never>] = []
        if let ready {
            mutate(answer.id) { $0.instant = ready.answer }
            Trace.log(TraceType.answerReady, answerID: answer.id, ["prompt": .string(ready.prompt), "live": .bool(ready.live)])
        }
        if let instant = plan.instant {
            started.append(stream(id: answer.id, role: .fast, into: \.instant, request: instant, purpose: .instant, finishesAnswer: false))
        }
        started.append(stream(id: answer.id, role: plan.role, into: \.full, request: plan.full, purpose: .full, finishesAnswer: true))
        tasks[answer.id] = started
        return answer.id
    }

    /// Rewrites the current answer following an instruction ("shorter", "add a metric"…).
    func refine(_ instruction: String) {
        // Every answer of this session was started by `startAnswer`, which stored its plan.
        guard let i = currentIndex, answers.indices.contains(i), let plan = plans[answers[i].id] else { return }
        let id = answers[i].id
        let previous = answers[i].full
        guard !previous.isEmpty else { return }
        cancel(id)
        Trace.log(TraceType.answerRefine, answerID: id, ["instruction": .string(instruction), "previous": Trace.blob(previous)])
        answers[i].refinements.append(instruction)
        answers[i].full = ""
        answers[i].status = .streaming
        answers[i].verification = nil
        resetTracking()
        tasks[id] = [stream(id: id, role: plan.role, into: \.full, request: plan.refine(previous: previous, instruction: instruction),
                            purpose: .refine, finishesAnswer: true)]
    }

    /// Rewrites an early answer for the question as the interviewer finished it. The answer stays on
    /// screen until the rewrite starts arriving, and the rewrite keeps its opening where it still fits,
    /// because the candidate may already be saying it.
    private func updateAnswer(_ id: UUID, to question: String) {
        guard let i = answers.firstIndex(where: { $0.id == id }), let plan = plans[id], !answers[i].full.isEmpty else { return }
        let previous = answers[i].full
        cancel(id)
        Trace.log(TraceType.answerUpdate, answerID: id, ["question": .string(question), "previous": Trace.blob(previous)])
        answers[i].question = question
        answers[i].status = .streaming
        answers[i].verification = nil
        tasks[id] = [stream(id: id, role: plan.role, into: \.full, request: plan.update(previous: previous, question: question),
                            purpose: .refine, finishesAnswer: true, replacing: true)]
    }

    func recap() {
        Trace.log(TraceType.uiAction, ["action": "recap"])
        startAnswer(question: "Recap so far", mode: .general, isFollowUp: false, kind: .recap, extra: AnswerPrompt.recapTask)
    }

    func predictFollowUps() {
        Trace.log(TraceType.uiAction, ["action": "followUps"])
        let last = answers.last { $0.kind == .answer }
        startAnswer(question: "Likely follow-ups" + (last.map { " to: \($0.question)" } ?? ""), mode: .general,
                    isFollowUp: false, kind: .followUps, extra: AnswerPrompt.followUpsTask)
    }

    func questionsToAsk() {
        Trace.log(TraceType.uiAction, ["action": "askThem"])
        startAnswer(question: "Questions to ask the interviewer", mode: .reverseQuestions, isFollowUp: false, kind: .askThem)
    }

    // MARK: Streaming

    /// Streams a request into one of an answer's texts. `replacing` keeps the old text on screen until
    /// the first new words arrive.
    private func stream(id: UUID, role: ModelRole, into key: WritableKeyPath<CopilotAnswer, String>,
                        request: LLMRequest, purpose: LLMPurpose, finishesAnswer: Bool, replacing: Bool = false) -> Task<Void, Never> {
        let llm = host.llm
        return Task {
            var replace = replacing
            do {
                for try await chunk in llm.stream(role, request, purpose: purpose, answerID: id) {
                    guard !Task.isCancelled else { return }
                    mutate(id) { a in
                        if replace { a[keyPath: key] = "" }
                        a[keyPath: key] += chunk
                        if finishesAnswer { a.status = .streaming }
                    }
                    replace = false
                    if finishesAnswer, id == current?.id { retrack() }
                }
                guard !Task.isCancelled, finishesAnswer else { return }
                mutate(id) { $0.status = .done }
                didFinish(id)
            } catch {
                guard !Task.isCancelled else { return }
                if finishesAnswer {
                    mutate(id) { $0.status = .failed; $0.error = error.localizedDescription }
                    Trace.log(TraceType.answerFailed, answerID: id, ["error": .string(error.localizedDescription)])
                } else {
                    Log.warning(.copilot, "Instant line failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func didFinish(_ id: UUID) {
        guard let a = answers.first(where: { $0.id == id }) else { return }
        Trace.log(TraceType.answerDone, answerID: id, [
            "chars": .n(a.full.count), "full": Trace.blob(a.full), "instant": a.instant.isEmpty ? .null : Trace.blob(a.instant),
            "refinements": .n(a.refinements.count),
        ])
        recordLedger(from: a)
        retrack()
        if host.copilotSettings.verifyAnswers, a.kind == .answer,
           ![.smallTalk, .coding, .assessment, .sqlData, .reverseQuestions].contains(a.mode) {
            verify(a)
        }
    }

    private func verify(_ a: CopilotAnswer) {
        let request = answerPrompt(host.copilotSettings).verifyRequest(answer: a.full)
        let llm = host.llm
        let id = a.id
        Task {
            if let text = try? await llm.complete(.fast, request, purpose: .verify, answerID: id) {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                Trace.log(TraceType.answerVerify, answerID: id, ["ok": .bool(t.uppercased().hasPrefix("OK")), "text": .string(t)])
                mutate(id) { $0.verification = t.uppercased().hasPrefix("OK") ? CopilotAnswer.consistent : t }
            }
        }
    }

    private func recordLedger(from a: CopilotAnswer) {
        ledger += LedgerBuilder.facts(from: a, existing: ledger)
    }

    private func mutate(_ id: UUID, _ change: (inout CopilotAnswer) -> Void) {
        guard let i = answers.firstIndex(where: { $0.id == id }) else { return }
        change(&answers[i])
    }

    private func cancel(_ id: UUID) {
        tasks[id]?.forEach { $0.cancel() }
        tasks[id] = nil
    }

    private func cancelStreaming(supersededBy next: UUID? = nil) {
        for a in answers where a.isActive {
            cancel(a.id)
            Trace.log(TraceType.answerCancelled, answerID: a.id, [
                "supersededBy": .id(next), "chars": .n(a.full.count), "instantChars": .n(a.instant.count),
                "full": a.full.isEmpty ? .null : Trace.blob(a.full),
            ])
            mutate(a.id) { $0.status = .cancelled } // a cut-off script is kept, but never counted as finished
        }
    }

    func cancelAll() {
        classifyTask?.cancel()
        detecting = false
        for id in tasks.keys { cancel(id) }
    }

    // MARK: Prompts

    /// The profile's ready answers plus the live location, time and weather ones.
    var readyAnswers: [ReadyAnswer] { host.sessionContext.readyAnswers }

    /// The live context for answer prompts (see `AnswerPrompt`, shared with replay). The conversation
    /// holds finished lines only, like detection's, so replay can rebuild it exactly from the trace.
    func answerPrompt(_ s: AppSettings) -> AnswerPrompt {
        let context = host.sessionContext
        return AnswerPrompt(profile: context.profile, settings: s, ledger: ledger, conversation: host.transcript.formatted(maxChars: AnswerPrompt.conversationChars, includeInterim: false),
                     lastInterviewerLine: host.transcript.lastUtterance(of: .interviewer)?.text ?? "", retriever: retriever,
                     rightNow: context.localFacts?.promptBlock() ?? "")
    }

    // MARK: Navigation & teleprompter

    func navigate(_ delta: Int) {
        guard let i = currentIndex else { return }
        Trace.log(TraceType.uiAction, ["action": .string(delta < 0 ? "previous" : "next")])
        if let a = current, a.mode == .systemDesign {
            let count = ScriptParser.stages(a.full).count
            let next = stageIndex + delta
            if count > 1, next >= 0, next < count { setStage(next); return }
        }
        let j = min(max(0, i + delta), answers.count - 1)
        guard j != i else { return }
        logTeleprompter()
        currentIndex = j
        stageIndex = delta < 0 && answers[j].mode == .systemDesign ? max(0, ScriptParser.stages(answers[j].full).count - 1) : 0
        resetTracking()
    }

    /// Shows a system-design stage; teleprompter tracking follows the stage on screen.
    func setStage(_ index: Int) {
        guard index != stageIndex else { return }
        logTeleprompter()
        stageIndex = index
        resetTracking()
        retrack()
    }

    /// Words the candidate has said (finals) or is saying (interim).
    func heard(_ text: String, interim: Bool) {
        guard current != nil else { return }
        lastSpokeAt = Date()
        guard !interim else { return }
        if tracker == nil { retrack() }
        if tracker?.hear(text) == true {
            lastProgressAt = Date()
            publishTracking()
        }
    }

    /// The point to say next when the candidate has stalled: they spoke during this answer, then
    /// paused, and covered nothing new for a few seconds.
    func sayNext(at now: Date) -> String? {
        guard let next = nextPoint, let spoke = lastSpokeAt, spoke > answerShownAt,
              now.timeIntervalSince(spoke) >= 1.5, now.timeIntervalSince(lastProgressAt) >= 4,
              let point = trackedPoints.first(where: { $0.id == next }) else { return nil }
        return MarkedText.plain(point.text)
    }

    private func note(_ text: String) {
        detectionNote = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if detectionNote == text { detectionNote = nil }
        }
    }

    /// Records how much of the current script the candidate covered, before moving off it.
    func logTeleprompter() {
        guard let a = current, a.kind == .answer || a.kind == .screen, !trackedPoints.isEmpty else { return }
        Trace.log(TraceType.teleprompter, answerID: a.id, ["covered": .n(covered.count), "total": .n(trackedPoints.count)])
    }

    private func resetTracking() {
        answerShownAt = Date()
        lastProgressAt = Date()
        tracker = nil
        trackedPoints = []
        covered = []
        nextPoint = nil
    }

    /// Re-parses the current script while it streams, keeping coverage already earned.
    private func retrack() {
        guard let a = current else { return }
        let points = ScriptParser.points(trackedText(a))
        guard points != trackedPoints || tracker == nil else { return }
        trackedPoints = points
        // Point ids are positional and the script only grows while streaming, so coverage carries over.
        tracker = TeleprompterTracker(points: points, carrying: tracker)
        publishTracking()
    }

    /// The text being followed: the visible stage for staged system-design answers, else the whole script.
    private func trackedText(_ a: CopilotAnswer) -> String {
        guard a.mode == .systemDesign else { return a.full }
        let stages = ScriptParser.stages(a.full)
        return stages.count > 1 ? stages[min(stageIndex, stages.count - 1)].body : a.full
    }

    private func publishTracking() {
        guard let t = tracker else { return }
        covered = t.covered
        nextPoint = t.next(in: trackedPoints)
    }

    // MARK: Helpers

    nonisolated static func sentence(containing fragment: String, in text: String) -> String? {
        guard let r = text.range(of: fragment) else { return nil }
        let enders: Set<Character> = [".", "!", "?", "\n"]
        var start = r.lowerBound
        while start > text.startIndex, !enders.contains(text[text.index(before: start)]) { start = text.index(before: start) }
        var end = r.upperBound
        while end < text.endIndex, !enders.contains(text[end]) { end = text.index(after: end) }
        if end < text.endIndex { end = text.index(after: end) }
        return String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*")))
    }
}
