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
    @ObservationIgnored unowned let app: AppState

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
    @ObservationIgnored private var prompts: [UUID: (system: String, user: String, images: [LLMImage])] = [:]
    @ObservationIgnored private var tracker: TeleprompterTracker?
    @ObservationIgnored private var trackedPoints: [ScriptPoint] = []
    @ObservationIgnored private var retriever = Retriever(profile: nil)
    @ObservationIgnored private var retrieverProfile: (id: UUID, updated: Date)?
    @ObservationIgnored private var classifyTask: Task<Void, Never>?

    init(app: AppState) { self.app = app }

    var current: CopilotAnswer? {
        guard let i = currentIndex, answers.indices.contains(i) else { return nil }
        return answers[i]
    }

    // MARK: Session lifecycle

    func reset(profile: Profile?) {
        cancelAll()
        answers = []
        currentIndex = nil
        ledger = profile?.prep?.ledger ?? []
        refreshRetriever(force: true)
    }

    /// The active profile changed during a session: search its documents, and keep the claims
    /// already made in this interview while swapping the old profile's prep facts for the new one's.
    func profileDidChange(to profile: Profile?) {
        ledger = LedgerBuilder.ledger(before: .distantFuture, answers: answers, profile: profile)
        refreshRetriever(force: true)
    }

    private func refreshRetriever(force: Bool = false) {
        let p = app.activeProfile
        let key = p.map { (id: $0.id, updated: $0.updatedAt) }
        if force || key?.id != retrieverProfile?.id || key?.updated != retrieverProfile?.updated {
            retriever = Retriever(profile: p)
            retrieverProfile = key
        }
    }

    // MARK: Triggers

    /// Called whenever the interviewer finishes a turn.
    func onInterviewerTurn(_ u: Utterance) {
        let score = QuestionDetector.heuristicScore(u.text)
        func skip(_ reason: String) {
            Trace.log(TraceType.detectSkip, ["utterance": .id(u.id), "reason": .string(reason), "score": .n(score)])
        }
        guard app.settings.autoAnswer else { return skip("autoAnswerOff") }
        guard !QuestionDetector.isTrivial(u.text) else { return skip("trivial") }
        let words = u.text.split(separator: " ").count
        // Skip short non-questions without spending a model call.
        guard score >= 0.3 || words >= 8 else { return skip("lowScore") }
        detect(force: false, utterance: u.id)
    }

    /// Hotkey / button: answer whatever was just asked, even if auto-answer missed it.
    func answerNow() {
        Trace.log(TraceType.uiAction, ["action": "answerNow"])
        detect(force: true, utterance: app.transcript.lastUtterance(of: .interviewer)?.id)
    }

    private func detect(force: Bool, utterance: UUID?) {
        if classifyTask != nil, detecting { Trace.log(TraceType.detectResult, ["action": "superseded"]) }
        classifyTask?.cancel()
        detecting = true
        let transcript = app.transcript.formatted(maxChars: 3500)
        let lastQ = answers.last(where: { $0.kind == .answer })?.question
        let detector = QuestionDetector(llm: app.llm)
        let started = Date()
        Trace.log(TraceType.detectCall, ["force": .bool(force), "utterance": .id(utterance)])
        classifyTask = Task {
            defer { if !Task.isCancelled { detecting = false } }
            func result(_ action: String, _ r: QuestionDetector.Result? = nil, answer: UUID? = nil) {
                Trace.log(TraceType.detectResult, [
                    "action": .string(action), "force": .bool(force), "utterance": .id(utterance),
                    "ms": .n(Int(Date().timeIntervalSince(started) * 1000)),
                    "needsAnswer": r.map { .bool($0.needsAnswer) } ?? .null, "question": .s(r?.question),
                    "mode": .s(r?.mode), "isFollowUp": r?.isFollowUp.map { .bool($0) } ?? .null, "answer": .id(answer),
                ])
            }
            guard !transcript.isEmpty else {
                result("emptyTranscript")
                if force { app.show(.info, "No question detected yet. Type one below.") }
                return
            }
            do {
                let r = try await detector.classify(transcript: transcript, lastQuestion: lastQ, force: force)
                guard !Task.isCancelled else { return }
                guard r.needsAnswer, !r.question.isEmpty else {
                    result("noQuestion", r)
                    if !force { note("No question detected") }
                    if force { app.show(.info, "No question detected. Type one below.") }
                    return
                }
                if !force, let last = answers.last, last.kind == .answer, Self.similar(last.question, r.question) {
                    note("Same question as before")
                    return result("similarToLast", r)
                }
                let id = startAnswer(question: r.question, mode: modeLock ?? r.interviewMode, isFollowUp: r.isFollowUp ?? false,
                                     trigger: force ? "answerNow" : "auto")
                result("answered", r, answer: id)
            } catch {
                guard !Task.isCancelled else { return }
                var fallback: UUID?
                if force || QuestionDetector.heuristicScore(transcript.components(separatedBy: "\n").last ?? "") >= 0.6 {
                    // Classifier failed: still answer the last interviewer line.
                    if let lastLine = app.transcript.lastUtterance(of: .interviewer)?.text {
                        fallback = startAnswer(question: lastLine, mode: modeLock ?? .general, isFollowUp: false, trigger: "detectFallback")
                    }
                }
                Trace.log(TraceType.detectError, ["error": .string(error.localizedDescription), "force": .bool(force),
                                                  "utterance": .id(utterance), "answer": .id(fallback)])
                app.show(.warning, "Question detection failed: \(error.localizedDescription)")
            }
        }
    }

    /// A question typed into the overlay.
    func ask(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        Trace.log(TraceType.uiAction, ["action": "ask", "text": .string(q)])
        if let lock = modeLock { startAnswer(question: q, mode: lock, isFollowUp: false, trigger: "typed"); return }
        detecting = true
        let detector = QuestionDetector(llm: app.llm)
        Task {
            let r = try? await detector.classify(transcript: "INTERVIEWER: \(q)", lastQuestion: nil, force: true)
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
        refreshRetriever()
        answer.screenshotCount = images.count
        let settings = app.settings
        let tier = Self.tier(for: mode, kind: kind, isFollowUp: isFollowUp, previous: answers.last { $0.kind == .answer }?.tier,
                             routing: settings.routing)
        let role = AnswerPrompt.role(for: tier, hasImages: !images.isEmpty)
        answer.tier = tier
        answer.model = app.llm.model(role).model
        Trace.log(TraceType.answerStart, answerID: answer.id, [
            "kind": .string(kind.rawValue), "mode": .string(mode.rawValue), "question": .string(question),
            "isFollowUp": .bool(isFollowUp), "trigger": .string(trigger), "screenshots": .n(images.count),
            "modeLocked": .bool(modeLock != nil), "tier": .string(tier.rawValue), "model": .s(answer.model),
        ])
        answers.append(answer)
        currentIndex = answers.count - 1
        app.showReady = false // a new answer takes over the panel
        stageIndex = 0
        detectionNote = nil
        resetTracking()

        let system = systemPrompt(settings)
        let user = userPrompt(question: question, mode: mode, isFollowUp: isFollowUp, kind: kind, extra: extra,
                              hasImages: !images.isEmpty, settings: settings)
        prompts[answer.id] = (system, user, images)

        var started: [Task<Void, Never>] = []
        // A prepared answer that matches the question shows instantly as the first line.
        let ready = kind == .answer ? ReadyAnswers.match(question, in: readyAnswers) : nil
        if let ready {
            mutate(answer.id) { $0.instant = ready.answer }
            Trace.log(TraceType.answerReady, answerID: answer.id, ["prompt": .string(ready.prompt), "live": .bool(ready.live)])
        }
        // A fast-tier answer arrives about as quickly as the instant line would, so it gets none.
        let wantsInstant = settings.twoStageAnswers && kind == .answer && tier != .fast && mode != .assessment && ready == nil
        if wantsInstant {
            started.append(stream(id: answer.id, role: .fast, into: \.instant,
                                  request: AnswerPrompt.instantRequest(system: system, user: user),
                                  purpose: .instant, finishesAnswer: false))
        }
        started.append(stream(id: answer.id, role: role, into: \.full,
                              request: AnswerPrompt.fullRequest(system: system, user: user, tier: tier, images: images),
                              purpose: .full, finishesAnswer: true))
        tasks[answer.id] = started
        return answer.id
    }

    /// Rewrites the current answer following an instruction ("shorter", "add a metric"…).
    func refine(_ instruction: String) {
        guard let i = currentIndex, answers.indices.contains(i), let p = prompts[answers[i].id] ?? rebuildPrompt(for: answers[i]) else { return }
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
        let req = AnswerPrompt.refineRequest(system: p.system, user: p.user, images: p.images, previous: previous,
                                             instruction: instruction)
        tasks[id] = [stream(id: id, role: p.images.isEmpty ? .main : .vision, into: \.full, request: req, purpose: .refine, finishesAnswer: true)]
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

    private func stream(id: UUID, role: ModelRole, into key: WritableKeyPath<CopilotAnswer, String>,
                        request: LLMRequest, purpose: LLMPurpose, finishesAnswer: Bool) -> Task<Void, Never> {
        let llm = app.llm
        return Task {
            do {
                for try await chunk in llm.stream(role, request, purpose: purpose, answerID: id) {
                    guard !Task.isCancelled else { return }
                    mutate(id) { a in
                        a[keyPath: key] += chunk
                        if finishesAnswer { a.status = .streaming }
                    }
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
        if app.settings.verifyAnswers, a.kind == .answer,
           ![.smallTalk, .coding, .assessment, .sqlData, .reverseQuestions].contains(a.mode) {
            verify(a)
        }
        app.answerDidFinish(a)
    }

    private func verify(_ a: CopilotAnswer) {
        let request = answerPrompt(app.settings).verifyRequest(answer: a.full)
        let llm = app.llm
        let id = a.id
        Task {
            if let text = try? await llm.complete(.fast, request, purpose: .verify, answerID: id) {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                Trace.log(TraceType.answerVerify, answerID: id, ["ok": .bool(t.uppercased().hasPrefix("OK")), "text": .string(t)])
                mutate(id) { $0.verification = t.uppercased().hasPrefix("OK") ? "✓ Consistent with your resume and earlier claims" : t }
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
    var readyAnswers: [ReadyAnswer] {
        (app.activeProfile?.readyAnswers ?? []) + (app.localFacts.map { ReadyAnswers.live($0) } ?? [])
    }

    /// The live context for answer prompts (see `AnswerPrompt`, shared with replay).
    func answerPrompt(_ s: AppSettings) -> AnswerPrompt {
        AnswerPrompt(profile: app.activeProfile, settings: s, ledger: ledger, conversation: app.transcript.formatted(maxChars: 5000),
                     lastInterviewerLine: app.transcript.lastUtterance(of: .interviewer)?.text ?? "", retriever: retriever,
                     rightNow: app.localFacts?.promptBlock() ?? "")
    }

    func systemPrompt(_ s: AppSettings) -> String { answerPrompt(s).system() }

    func userPrompt(question: String, mode: InterviewMode, isFollowUp: Bool, kind: CopilotAnswer.Kind,
                    extra: String?, hasImages: Bool, settings s: AppSettings) -> String {
        answerPrompt(s).user(question: question, mode: mode, isFollowUp: isFollowUp, extra: extra, hasImages: hasImages)
    }

    private func rebuildPrompt(for a: CopilotAnswer) -> (system: String, user: String, images: [LLMImage])? {
        let s = app.settings
        return (systemPrompt(s), userPrompt(question: a.question, mode: a.mode, isFollowUp: false, kind: a.kind,
                                            extra: nil, hasImages: false, settings: s), [])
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

    /// The tier for an answer: by question type, never lower than the answer it follows up on
    /// (so a follow-up stays as thorough and consistent), and balanced for recaps and similar tasks.
    nonisolated static func tier(for mode: InterviewMode, kind: CopilotAnswer.Kind, isFollowUp: Bool,
                                 previous: AnswerTier?, routing: ModelRouting) -> AnswerTier {
        guard kind == .answer || kind == .screen else { return .balanced }
        let base = routing.tier(for: mode)
        guard isFollowUp, let previous else { return base }
        return max(base, previous)
    }

    nonisolated static func similar(_ a: String, _ b: String) -> Bool {
        Retriever.overlap(a, b) >= 0.7
    }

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
