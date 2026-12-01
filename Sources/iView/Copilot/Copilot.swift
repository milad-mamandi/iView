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

    var isActive: Bool { status == .thinking || status == .streaming }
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
    var stageIndex = 0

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
                    if force { app.show(.info, "No question detected. Type one below.") }
                    return
                }
                if !force, let last = answers.last, last.kind == .answer, Self.similar(last.question, r.question) {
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
        Trace.log(TraceType.answerStart, answerID: answer.id, [
            "kind": .string(kind.rawValue), "mode": .string(mode.rawValue), "question": .string(question),
            "isFollowUp": .bool(isFollowUp), "trigger": .string(trigger), "screenshots": .n(images.count),
            "modeLocked": .bool(modeLock != nil),
        ])
        answers.append(answer)
        currentIndex = answers.count - 1
        stageIndex = 0
        resetTracking()

        let settings = app.settings
        let system = systemPrompt(settings)
        let user = userPrompt(question: question, mode: mode, isFollowUp: isFollowUp, kind: kind, extra: extra,
                              hasImages: !images.isEmpty, settings: settings)
        prompts[answer.id] = (system, user, images)

        var started: [Task<Void, Never>] = []
        let wantsInstant = settings.twoStageAnswers && kind == .answer && mode != .smallTalk && mode != .assessment
        if wantsInstant {
            started.append(stream(id: answer.id, role: .fast, into: \.instant, request: LLMRequest(
                system: system, messages: [.user(user + "\n\n" + Self.instantInstruction)],
                maxTokens: 300, effort: .low, minimalLatency: true), purpose: .instant, finishesAnswer: false))
        }
        let heavy: Set<InterviewMode> = [.coding, .systemDesign, .sqlData, .productCase]
        let role: ModelRole = images.isEmpty ? (mode == .smallTalk ? .fast : .main) : .vision
        started.append(stream(id: answer.id, role: role, into: \.full, request: LLMRequest(
            system: system, messages: [.user(user, images: images)],
            maxTokens: heavy.contains(mode) || !images.isEmpty ? 12_000 : 4_000,
            effort: heavy.contains(mode) || !images.isEmpty ? .medium : .low,
            minimalLatency: mode == .smallTalk), purpose: .full, finishesAnswer: true))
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
        let req = LLMRequest(system: p.system, messages: [
            .user(p.user, images: p.images),
            .assistant(previous),
            .user("Revise the answer: \(instruction). Return the complete revised answer only, same format and markers."),
        ], maxTokens: 8_000, effort: .low)
        tasks[id] = [stream(id: id, role: p.images.isEmpty ? .main : .vision, into: \.full, request: req, purpose: .refine, finishesAnswer: true)]
    }

    func recap() {
        Trace.log(TraceType.uiAction, ["action": "recap"])
        startAnswer(question: "Recap so far", mode: .general, isFollowUp: false, kind: .recap, extra: """
        Instead of answering a question, give the candidate a quick recap of the interview so far:
        **Covered**: topics and questions so far (one line each).
        **Claims I've made**: specific facts, numbers and stories I've used (so I stay consistent).
        **Signals**: what the interviewer seems to care about or probe, and any concerns.
        **Next**: what I should emphasize or bring up next.
        """)
    }

    func predictFollowUps() {
        Trace.log(TraceType.uiAction, ["action": "followUps"])
        let last = answers.last { $0.kind == .answer }
        startAnswer(question: "Likely follow-ups" + (last.map { " to: \($0.question)" } ?? ""), mode: .general,
                    isFollowUp: false, kind: .followUps, extra: """
        Predict the 4 most likely follow-up questions the interviewer will ask next, given the conversation and my last answer.
        For each: the question in bold, then a two-line answer I can give, consistent with the STORY LEDGER.
        """)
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
        let request = LLMRequest(system: systemPrompt(app.settings), messages: [.user("""
        \(PromptLibrary.ledgerBlock(ledger))

        PROPOSED ANSWER:
        \(a.full)

        Check the proposed answer against the resume, the job description and the STORY LEDGER. Flag contradictions (dates, employers, titles, numbers, team sizes), \
        timeline or seniority implausibility, and claims an interviewer could easily disprove. Reply with exactly "OK" if there are none, otherwise up to three terse bullet points.
        """)], maxTokens: 400, effort: .low, minimalLatency: true)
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
        guard a.kind == .answer || a.kind == .screen else { return }
        let plain = MarkedText.plain(a.full)
        let topic = String(a.question.prefix(70))
        for seg in MarkedText.segments(a.full) where seg.kind == .invented {
            let detail = Self.sentence(containing: seg.text, in: plain) ?? seg.text
            if !ledger.contains(where: { $0.detail == detail }) {
                ledger.append(LedgerFact(topic: topic, detail: detail, invented: true))
            }
        }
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
            mutate(a.id) { $0.status = $0.full.isEmpty ? .cancelled : .done }
        }
    }

    func cancelAll() {
        classifyTask?.cancel()
        detecting = false
        for id in tasks.keys { cancel(id) }
    }

    // MARK: Prompts

    static let instantInstruction = """
    INSTANT MODE: the candidate needs something to say within one second. Output exactly:
    Line 1: the first sentence to say aloud right now: natural, confident, on-topic (it may buy a moment, e.g. "Great question. At Acme I…").
    Then three bullets of at most eight words each: the key points to hit, in order.
    No headers, no preamble, no markers.
    """

    func systemPrompt(_ s: AppSettings) -> String {
        let p = app.activeProfile
        var out = """
        You are a real-time interview copilot. During a live interview you write exactly what the candidate should say next, in the first person, \
        as natural spoken language: contractions, short sentences, concrete details, no corporate filler. Start immediately with the words to say. \
        Never add preambles like "Here's an answer", never refer to yourself or to "the candidate", never mention AI.

        """
        if let p {
            out += p.brief() + "\n"
            out += PromptLibrary.storiesBlock(p.stories) + "\n"
            out += PromptLibrary.docsBlock(p.extraDocs, maxChars: 8_000) + "\n"
            if let pitch = p.prep?.pitch, !pitch.isEmpty { out += "## PREPARED PITCH\n\(pitch)\n" }
        } else {
            out += "## CANDIDATE PROFILE\n(No resume or job description loaded. Infer a plausible, consistent background from the conversation.)\n"
        }
        out += "\n" + PromptLibrary.creativityRules(s.answer.creativity)
        out += "\n\n" + PromptLibrary.markerRules
        out += "\n\n" + PromptLibrary.styleRules(s.answer)
        let lang = PromptLibrary.languageRule(s.language)
        if !lang.isEmpty { out += "\n" + lang }
        return out
    }

    func userPrompt(question: String, mode: InterviewMode, isFollowUp: Bool, kind: CopilotAnswer.Kind,
                    extra: String?, hasImages: Bool, settings s: AppSettings) -> String {
        var out = PromptLibrary.ledgerBlock(ledger) + "\n\n"
        let retrieved = retriever.block(for: question + " " + (app.transcript.lastUtterance(of: .interviewer)?.text ?? ""))
        if !retrieved.isEmpty { out += retrieved + "\n\n" }
        let convo = app.transcript.formatted(maxChars: 5000)
        out += "## CONVERSATION SO FAR\n\(convo.isEmpty ? "(just started)" : convo)\n\n"
        out += "## MODE: \(mode.label)\n\(mode.playbook(s.answer, codingLanguage: s.codingLanguage))\n\n"
        if hasImages {
            out += "## SCREENSHOTS\nThe attached screenshots show the candidate's screen (problem statement, code editor, quiz or diagram). Read them carefully; they take priority over the transcript for problem details.\n\n"
        }
        if let extra { out += "## TASK\n\(extra)\n" } else {
            out += "## QUESTION TO ANSWER NOW\n\(question)\n"
            if isFollowUp { out += "(This follows up on my previous answer: build on it and stay consistent.)\n" }
        }
        return out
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
            if count > 1, next >= 0, next < count { stageIndex = next; return }
        }
        let j = min(max(0, i + delta), answers.count - 1)
        guard j != i else { return }
        logTeleprompter()
        currentIndex = j
        stageIndex = delta < 0 && answers[j].mode == .systemDesign ? max(0, ScriptParser.stages(answers[j].full).count - 1) : 0
        resetTracking()
    }

    /// Words the candidate has said (finals) or is saying (interim).
    func heard(_ text: String, interim: Bool) {
        guard current != nil, !interim else { return }
        if tracker == nil { retrack() }
        if tracker?.hear(text) == true { publishTracking() }
    }

    /// Records how much of the current script the candidate covered, before moving off it.
    func logTeleprompter() {
        guard let a = current, a.kind == .answer || a.kind == .screen, !trackedPoints.isEmpty else { return }
        Trace.log(TraceType.teleprompter, answerID: a.id, ["covered": .n(covered.count), "total": .n(trackedPoints.count)])
    }

    private func resetTracking() {
        tracker = nil
        trackedPoints = []
        covered = []
        nextPoint = nil
    }

    /// Re-parses the current script while it streams, keeping coverage already earned.
    private func retrack() {
        guard let a = current else { return }
        let points = ScriptParser.points(a.full)
        guard points != trackedPoints || tracker == nil else { return }
        trackedPoints = points
        // Point ids are positional and the script only grows while streaming, so coverage carries over.
        tracker = TeleprompterTracker(points: points, carrying: tracker)
        publishTracking()
    }

    private func publishTracking() {
        guard let t = tracker else { return }
        covered = t.covered
        nextPoint = t.next(in: trackedPoints)
    }

    // MARK: Helpers

    nonisolated static func similar(_ a: String, _ b: String) -> Bool {
        let x = Set(Retriever.tokens(a)), y = Set(Retriever.tokens(b))
        guard !x.isEmpty, !y.isEmpty else { return a == b }
        return Double(x.intersection(y).count) / Double(x.union(y).count) >= 0.7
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
