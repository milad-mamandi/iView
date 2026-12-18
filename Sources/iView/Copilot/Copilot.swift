import Foundation
import Observation

struct CopilotAnswer: Identifiable, Codable, Hashable {
    enum Kind: String, Codable { case answer, recap, followUps, askThem, screen, coach }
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
    var screenWasRegion = false
    /// The tier and model that wrote the full answer (shown on the answer card).
    var tier: AnswerTier?
    var model: String?
    /// Set when this answer is a user-triggered project walkthrough, so replay rebuilds its task prompt.
    var walkthroughProject: String?

    var isActive: Bool { status == .thinking || status == .streaming }
    var canRefine: Bool { (kind == .answer || kind == .screen || kind == .coach) && (status == .done || (status == .failed && !full.isEmpty)) }
    var canCopy: Bool { (kind == .answer || kind == .screen || kind == .coach) && (status == .done || ((status == .cancelled || status == .failed) && !full.isEmpty)) }
    var supportsStages: Bool { mode == .systemDesign || kind == .screen }

    /// The verification note when the verifier found nothing to flag.
    static let consistent = "✓ Consistent with your resume and earlier claims"

    private enum CodingKeys: String, CodingKey {
        case id, kind, question, mode, createdAt, instant, full, status, error, verification, refinements, screenshotCount, screenWasRegion, tier, model, walkthroughProject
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
        screenWasRegion = (try? c.decode(Bool.self, forKey: .screenWasRegion)) ?? false
        tier = try? c.decode(AnswerTier.self, forKey: .tier)
        model = try? c.decode(String.self, forKey: .model)
        walkthroughProject = try? c.decode(String.self, forKey: .walkthroughProject)
    }
}

/// Why an answer started (traced as `answer.start` `trigger`).
enum AnswerTrigger: String, Sendable {
    case auto, early, answerNow, typed, detectFallback, screen, manual

    /// Started by detection, without the candidate asking.
    var isAutomatic: Bool { self == .auto || self == .early }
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
    private(set) var sessionDirective = ""
    @ObservationIgnored private var protectedAnswerIDs: Set<UUID> = []
    @ObservationIgnored private var lastAutomatic: (answer: UUID, turn: Utterance, at: Date)?

    func setSessionDirective(_ text: String) {
        let directive = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sessionDirective != directive else { return }
        sessionDirective = directive
        Trace.log(TraceType.contextDirective, ["text": .string(directive)])
    }

    private var userStreamActive: Bool {
        answers.contains { protectedAnswerIDs.contains($0.id) && $0.isActive }
    }
    private(set) var ledger: [LedgerFact] = []
    private(set) var covered: Set<Int> = []
    private(set) var dimmed: Set<Int> = []
    private(set) var readThrough: [Int: Int] = [:]
    private(set) var spokenPhrase: SpokenPhrase?
    private(set) var nextPoint: Int?
    private(set) var stageIndex = 0
    /// A short status after auto-detect passed on a turn ("No question detected"), cleared after a few seconds.
    private(set) var detectionNote: String?
    @ObservationIgnored private var answerShownAt = Date()
    @ObservationIgnored private var lastSpokeAt: Date?
    @ObservationIgnored private var lastProgressAt = Date()

    @ObservationIgnored private var tasks: [UUID: [(purpose: LLMPurpose, task: Task<Void, Never>)]] = [:]
    @ObservationIgnored private var plans: [UUID: AnswerPlan] = [:]
    @ObservationIgnored private var tracker: TeleprompterTracker?
    @ObservationIgnored private var trackedPoints: [ScriptPoint] = []
    @ObservationIgnored private var retriever = Retriever(profile: nil)
    @ObservationIgnored private var retrieverProfile: Profile?
    private struct ProjectFingerprint: Equatable {
        var id: UUID
        var loadedAt: Date
        var fileCount: Int
        var totalChars: Int
    }
    @ObservationIgnored private var retrieverProjectFingerprints: [ProjectFingerprint] = []
    @ObservationIgnored private var lastRetrackAt: Date = .distantPast
    @ObservationIgnored private var classifyTask: Task<Void, Never>?
    @ObservationIgnored private var askTask: Task<Void, Never>?
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    /// The answer started early for an interviewer turn still in progress (see `interviewerSpoke`).
    @ObservationIgnored private var early: EarlyAnswer?
    /// The early checks of the turn checked last.
    @ObservationIgnored private var turnChecks: TurnChecks?
    /// Speech arrived while an early check couldn't run (another detection in flight): check once it's done.
    @ObservationIgnored private var earlyCheckWanted = false
    /// A check waiting out the re-check interval, so speech that arrived meanwhile isn't dropped.
    @ObservationIgnored private var earlyRecheck: Task<Void, Never>?
    /// Revised answers: when they finish, the ledger is rebuilt without the draft's facts.
    @ObservationIgnored private var revisedAnswers: Set<UUID> = []

    /// The least time between early checks of a turn: `EarlyCheck.recheckSeconds` (tests shorten it).
    @ObservationIgnored var earlyRecheckSeconds = EarlyCheck.recheckSeconds

    /// One turn's early checks so far, and when the last ran.
    private struct TurnChecks {
        let turn: UUID
        var lastAt: Date?
        var record = EarlyCheck.Record()
    }

    init(host: any CopilotHost) { self.host = host }

    var current: CopilotAnswer? {
        guard let i = currentIndex, answers.indices.contains(i) else { return nil }
        return answers[i]
    }

    // MARK: Session lifecycle

    func reset(context: SessionContext) {
        cancelAll()
        noteTask?.cancel()
        noteTask = nil
        detectionNote = nil
        answers = []
        sessionDirective = ""
        protectedAnswerIDs = []
        lastAutomatic = nil
        plans = [:]
        early = nil
        turnChecks = nil
        earlyCheckWanted = false
        revisedAnswers = []
        currentIndex = nil
        ledger = context.profile?.prep?.ledger ?? []
        adopt(context.profile, projects: context.projects, forceProfile: true, forceProjects: true, trace: false) // the session start already records the profile
    }

    /// The active profile changed during a session: search its documents, and keep the claims
    /// already made in this interview while swapping the old profile's prep facts for the new one's.
    func profileDidChange() {
        let context = host.sessionContext
        let profile = context.profile
        ledger = LedgerBuilder.ledger(before: .distantFuture,
                                      answers: answers.filter { $0.status == .done || ($0.status == .failed && !$0.full.isEmpty) },
                                      profile: profile)
        adopt(profile, projects: context.projects, forceProfile: true)
    }

    /// Attached project contexts changed during a session: rebuild retrieval and record the snapshot.
    func projectsDidChange() {
        let context = host.sessionContext
        adopt(context.profile, projects: context.projects, forceProjects: true)
    }

    /// Starts using a profile and projects (or a newer edit) for retrieval, and records changes in the
    /// trace so replay rebuilds later answers from the same context.
    private func adopt(_ p: Profile?, projects: [ProjectContext], forceProfile: Bool = false, forceProjects: Bool = false, trace: Bool = true) {
        let profileChanged = forceProfile || p != retrieverProfile
        let projectPrints = projects.map { ProjectFingerprint(id: $0.id, loadedAt: $0.loadedAt, fileCount: $0.files.count, totalChars: $0.totalChars) }
        let projectsChanged = forceProjects || projectPrints != retrieverProjectFingerprints
        guard profileChanged || projectsChanged else { return }
        retriever = Retriever(profile: p, projects: projects)
        retrieverProfile = p
        retrieverProjectFingerprints = projectPrints
        guard trace else { return }
        if profileChanged {
            Trace.log(TraceType.contextProfile, ["profileID": .id(p?.id), "profileName": .s(p?.name),
                                                 "profile": p?.json.map { Trace.blob($0) } ?? .null])
        }
        if projectsChanged {
            Trace.log(TraceType.contextProject, [
                "count": .n(projects.count),
                "names": .array(projects.map { .string($0.name) }),
                "projects": ProjectContext.json(projects).map { Trace.blob($0) } ?? .null,
            ])
        }
    }

    // MARK: Triggers

    /// Called whenever the interviewer finishes a turn.
    func onInterviewerTurn(_ u: Utterance) {
        // Auto-answer is the copilot's on/off switch, not part of detection.
        earlyRecheck?.cancel()
        earlyRecheck = nil
        guard host.copilotSettings.autoAnswer else { return logDetection(.skipped(.autoAnswerOff), turn: u, trigger: .turnEnd) }
        // The free pre-check runs before superseding a classification in flight, so an "okay" can't cancel a real question.
        if let skip = QuestionDetector.prefilter(u.text, language: host.copilotSettings.language) { return logDetection(.skipped(skip), turn: u, trigger: .turnEnd) }
        detect(.turnEnd, turn: u)
    }

    /// Hotkey / button: answer whatever was just asked, even if auto-answer missed it.
    func answerNow() {
        Trace.log(TraceType.uiAction, ["action": "answerNow"])
        detect(.answerNow, turn: host.transcript.lastUtterance(of: .interviewer))
    }

    /// The interviewer said more of a turn they haven't finished. Speed matters most, so a long question
    /// gets an early answer: once the turn has run a few seconds (from the first words heard), the speech
    /// so far is checked, then again when what was said since sounds like a question, at most every few
    /// seconds and a few times a turn (`EarlyCheck`). Speech that arrives while a check can't run is checked
    /// as soon as it can, never dropped. The first question found starts the answer; when the turn ends,
    /// `settle` keeps it or rewrites it for the whole question.
    func interviewerSpoke(at now: Date = Date()) {
        let s = host.copilotSettings
        guard s.autoAnswer, s.earlyAnswers, !userStreamActive, let u = host.transcript.openUtterance(of: .interviewer), early?.turn != u.id
        else { return }
        // A newly opened turn may be the rest of the last automatic question. Wait for
        // its end instead of starting another early card before continuation is clear.
        guard recentUnansweredAutomatic(for: u) == nil else { return }
        var checks = turnChecks?.turn == u.id ? turnChecks! : TurnChecks(turn: u.id)
        guard EarlyCheck.isDue(u.text, duration: u.duration(until: now), after: checks.record, language: s.language) else { return }
        guard !detecting, askTask == nil else { earlyCheckWanted = true; return }
        if let last = checks.lastAt {
            let wait = earlyRecheckSeconds - now.timeIntervalSince(last)
            if wait > 0 { return scheduleEarlyCheck(after: wait) }
        }
        earlyRecheck?.cancel()
        earlyRecheck = nil
        checks.record.checked(u.text)
        checks.lastAt = now
        turnChecks = checks
        detect(.earlyCheck, turn: u)
    }

    private func scheduleEarlyCheck(after seconds: TimeInterval) {
        guard earlyRecheck == nil else { return }
        earlyRecheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            earlyRecheck = nil
            interviewerSpoke()
        }
    }

    private func detect(_ trigger: DetectionTrigger, turn: Utterance?) {
        if trigger != .answerNow, askTask != nil || userStreamActive {
            logDetection(.skipped(.userStreamActive), turn: turn, trigger: trigger)
            return
        }
        if classifyTask != nil, detecting { Trace.log(TraceType.detectResult, ["action": "superseded"]) }
        classifyTask?.cancel()
        detecting = true
        if trigger == .answerNow {
            askTask?.cancel()
            askTask = nil
            early = nil
        } // Answer now takes the turn over from a pending typed question or early answer
        // At the end of a turn answered early, detection decides the whole turn as if the early answer
        // weren't there (replay does the same); `settle` then keeps or rewrites that answer.
        let answeredEarly = trigger == .turnEnd ? early.flatMap { $0.turn == turn?.id ? $0 : nil } : nil
        let candidateInterim = host.transcript.interim[.me] ?? ""
        let input = QuestionDetector.input(turn: turn, conversation: host.transcript.utterances,
                                           answers: answers.filter { $0.id != answeredEarly?.answer },
                                           language: host.copilotSettings.language, isEarlyCheck: trigger == .earlyCheck, candidateInterim: candidateInterim)
        let detector = QuestionDetector(llm: host.llm)
        let started = Date()
        var callFields = trigger.traceFields.merging(["utterance": .id(turn?.id)]) { a, _ in a }
        if !candidateInterim.isEmpty { callFields["candidateInterim"] = .string(candidateInterim) }
        Trace.log(TraceType.detectCall, callFields)
        classifyTask = Task {
            let detection = await detector.decide(input, answerNow: trigger == .answerNow)
            guard !Task.isCancelled else { return }
            if trigger != .answerNow && (!host.copilotSettings.autoAnswer || userStreamActive) {
                if userStreamActive { logDetection(.skipped(.userStreamActive), turn: turn, trigger: trigger) }
                detecting = false
                earlyCheckWanted = false
                return
            }
            var extra: [String: TraceValue] = ["ms": .n(Int(Date().timeIntervalSince(started) * 1000))]
            switch trigger {
            case .earlyCheck:
                // Mid-turn, only a question starts something; anything else waits for more speech, silently.
                if case .answered(let question, let mode, let isFollowUp, _) = detection, let turn {
                    guard recentUnansweredAutomatic(for: turn) == nil else {
                        logDetection(.noQuestion, turn: turn, trigger: trigger, extra)
                        detecting = false
                        return
                    }
                    let id = startDetectedAnswer(question, mode, isFollowUp, trigger: .early)
                    early = EarlyAnswer(turn: turn.id, answer: id, question: question)
                    extra["answer"] = .id(id)
                }
            case .turnEnd where answeredEarly != nil:
                let (answer, outcome) = settle(answeredEarly!, with: detection)
                extra["answer"] = .id(answer)
                if let outcome { extra.merge(outcome.traceFields(earlyAnswer: answeredEarly!.answer)) { _, new in new } }
                early = nil
            case .turnEnd, .answerNow:
                if trigger == .turnEnd, let turn,
                   let id = updateSplitTurn(turn, detection: detection) {
                    extra["answer"] = .id(id)
                    extra["splitTurnUpdate"] = .bool(true)
                } else {
                    extra["answer"] = .id(act(on: detection, answerNow: trigger == .answerNow))
                }
            }
            if trigger != .answerNow, let turn, let id = extra["answer"]?.uuid {
                lastAutomatic = (id, turn, Date())
            }
            logDetection(detection, turn: turn, trigger: trigger, extra)
            detecting = false
            if earlyCheckWanted {
                earlyCheckWanted = false
                interviewerSpoke()
            }
        }
    }

    /// The latest automatic answer may still be awaiting the rest of its question.
    private func recentUnansweredAutomatic(for turn: Utterance) -> CopilotAnswer? {
        guard let previous = lastAutomatic, previous.turn.id != turn.id,
              Date().timeIntervalSince(previous.at) <= 15,
              let answer = answers.last, answer.id == previous.answer,
              answer.status != .cancelled, answer.status != .failed else { return nil }
        let words = QuestionDetector.candidateWords(after: answer.createdAt, conversation: host.transcript.utterances,
                                                     interim: host.transcript.interim[.me] ?? "")
        return words < QuestionDetector.minCandidateWordsForReask ? answer : nil
    }

    /// A pause can split one question across consecutive turn ends. Only merge before
    /// the candidate starts answering, and when the new question carries the earlier content.
    private func updateSplitTurn(_ turn: Utterance, detection: Detection) -> UUID? {
        guard case .answered(let question, let mode, let isFollowUp, let continuation) = detection,
              let answer = recentUnansweredAutomatic(for: turn), let previous = lastAutomatic,
              !QuestionDetector.asksForMore(turn.text) else { return nil }
        let earlier = Set(Retriever.tokens(answer.question))
        let updated = Set(Retriever.tokens(question))
        let shared = earlier.intersection(updated).count
        // A self-contained, separately asked follow-up can share vocabulary: require
        // the earlier question to be substantially contained in the expanded wording.
        let expanded = earlier.count >= 2 && shared >= 2 &&
            Double(shared) / Double(earlier.count) >= 0.7 &&
            (updated.count > earlier.count || QuestionDetector.parts(question) > QuestionDetector.parts(answer.question))
        let fragment = TurnJoin.looksUnfinished(previous.turn.text) &&
            !EarlyCheck.soundsLikeAQuestion(turn.text) && shared > 0
        guard continuation ?? (expanded || fragment) else { return nil }
        guard rewriteFromDraft(answer.id, for: question, mode: mode, isFollowUp: isFollowUp, splitTurn: true) else { return nil }
        return answer.id
    }

    /// Starts the answer to a detected question (in the locked mode, if there is one).
    private func startDetectedAnswer(_ question: String, _ mode: InterviewMode, _ isFollowUp: Bool, trigger: AnswerTrigger) -> UUID {
        startAnswer(question: question, mode: modeLock ?? mode, isFollowUp: isFollowUp, trigger: trigger, detectedMode: mode)
    }

    /// Acts on a turn's decision: answers, or says why not. Returns the answer started, if any.
    private func act(on detection: Detection, answerNow: Bool) -> UUID? {
        switch detection {
        case .answered(let question, let mode, let isFollowUp, _):
            return startDetectedAnswer(question, mode, isFollowUp, trigger: answerNow ? .answerNow : .auto)
        case .fallback(let question, let error):
            host.show(.warning, "Question detection failed: \(error)")
            return startDetectedAnswer(question, .general, false, trigger: .detectFallback)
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

    /// The turn answered early has ended; returns the answer now shown and how the early one was settled.
    /// - The whole question is the one answered, with no more parts (or detection found nothing better): the
    ///   early answer stays.
    /// - If the candidate hasn't started speaking this early answer yet and the mode changed or the finished
    ///   question drifted away from the early guess, replace it cleanly instead of preserving a mismatched opening.
    /// - Otherwise when the question grew: the early answer is rewritten in place from its draft, even one still
    ///   streaming (it stops, and the rewrite continues from what was written). Only an early answer
    ///   with no text yet is replaced by a new one.
    /// - The early answer is gone (cut off by something newer, or failed): the turn is decided as usual.
    private func settle(_ e: EarlyAnswer, with detection: Detection) -> (UUID?, EarlyOutcome?) {
        guard let a = answers.first(where: { $0.id == e.answer }), a.status != .cancelled, a.status != .failed else {
            return (act(on: detection, answerNow: false), nil)
        }
        guard case .answered(let question, let mode, let isFollowUp, _) = detection else { return (e.answer, .kept) }
        let effectiveMode = modeLock ?? mode
        let hasSpoken = a.id == current?.id && (!covered.isEmpty || !readThrough.isEmpty || spokenPhrase != nil)
        let modeChanged = modeLock == nil && effectiveMode != a.mode
        if !hasSpoken && (modeChanged || QuestionDetector.earlyDrift(early: e.question, full: question)) {
            return (startDetectedAnswer(question, mode, isFollowUp, trigger: .auto), .replaced)
        }
        guard !QuestionDetector.isSameQuestion(question, as: e.question) else { return (e.answer, .kept) }
        if rewriteFromDraft(e.answer, for: question, mode: mode, isFollowUp: isFollowUp) { return (e.answer, .updated) }
        return (startDetectedAnswer(question, mode, isFollowUp, trigger: .auto), .replaced)
    }

    private func logDetection(_ d: Detection, turn: Utterance?, trigger: DetectionTrigger, _ extra: [String: TraceValue] = [:]) {
        let (type, data) = d.trace(turn: turn?.text)
        var fields = data.merging(extra) { _, new in new }.merging(trigger.traceFields) { _, new in new }
        fields["utterance"] = .id(turn?.id)
        Trace.log(type, fields)
    }

    /// A question typed into the overlay.
    func ask(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        Trace.log(TraceType.uiAction, ["action": "ask", "text": .string(q)])
        classifyTask?.cancel()
        askTask?.cancel()
        askTask = nil
        earlyRecheck?.cancel()
        earlyRecheck = nil
        early = nil
        earlyCheckWanted = false
        detecting = false
        if let lock = modeLock {
            startAnswer(question: q, mode: lock, isFollowUp: false, trigger: .typed)
            return
        }
        detecting = true
        let detector = QuestionDetector(llm: host.llm)
        askTask = Task {
            let r = try? await detector.classify(turn: q, transcript: Transcript.format(host.transcript.utterances, interim: [.me: host.transcript.interim[.me] ?? ""], maxChars: QuestionDetector.transcriptChars),
                                                 lastQuestion: answers.last { $0.kind == .answer }?.question, answerNow: true)
            guard !Task.isCancelled else { return }
            askTask = nil
            detecting = false
            startAnswer(question: q, mode: r?.interviewMode ?? .general, isFollowUp: false, trigger: .typed)
        }
    }

    /// Direct guidance for the candidate, using conversation and past answer/screen cards.
    func coach(_ text: String) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        Trace.log(TraceType.uiAction, ["action": "coach", "text": .string(request)])
        startAnswer(question: request, mode: .general, isFollowUp: false, kind: .coach,
                    trigger: .typed, includeModePlaybook: false)
    }

    // MARK: Answering

    @discardableResult
    func startAnswer(question: String, mode: InterviewMode, isFollowUp: Bool,
                     kind: CopilotAnswer.Kind = .answer, images: [LLMImage] = [], extra: String? = nil,
                     trigger: AnswerTrigger = .manual, detectedMode: InterviewMode? = nil,
                     budgetOverride: RequestBudget? = nil, includeModePlaybook: Bool = true,
                     screenWasRegion: Bool = false, walkthroughProject: String? = nil) -> UUID {
        if trigger == .manual || trigger == .screen || trigger == .typed {
            classifyTask?.cancel()
            askTask?.cancel()
            askTask = nil
            earlyRecheck?.cancel()
            earlyRecheck = nil
            early = nil
            earlyCheckWanted = false
            detecting = false
        }
        if !trigger.isAutomatic { lastAutomatic = nil }
        var answer = CopilotAnswer(kind: kind, question: question, mode: mode)
        protectedAnswerIDs = trigger == .screen || trigger == .typed ? [answer.id] : []
        cancelActiveAnswers(supersededBy: answer.id)
        logTeleprompter()
        let context = host.sessionContext
        adopt(context.profile, projects: context.projects)
        answer.screenshotCount = images.count
        answer.screenWasRegion = screenWasRegion
        answer.walkthroughProject = walkthroughProject
        // A prepared answer that matches the question shows instantly as the first line (not before a quiz or task answer).
        let ready = kind == .answer && extra == nil && sessionDirective.isEmpty && mode.getsInstantLine
            ? ReadyAnswers.match(question, in: readyAnswers, mode: mode) : nil
        let plan = answerPrompt(host.copilotSettings).plan(question: question, mode: mode, kind: kind, isFollowUp: isFollowUp,
                                                   previousTier: answers.last { $0.kind == .answer }?.tier, extra: extra,
                                                   images: images, hasReadyAnswer: ready != nil,
                                                   budgetOverride: budgetOverride, includeModePlaybook: includeModePlaybook)
        answer.tier = plan.tier
        answer.model = host.llm.model(plan.role).model
        var startData: [String: TraceValue] = [
            "kind": .string(kind.rawValue), "mode": .string(mode.rawValue), "question": .string(question),
            "isFollowUp": .bool(isFollowUp), "trigger": .string(trigger.rawValue), "screenshots": .n(images.count),
            "modeLocked": .bool(modeLock != nil), "tier": .string(plan.tier.rawValue), "model": .s(answer.model),
        ]
        if let candidateInterim = host.transcript.interim[.me], !candidateInterim.isEmpty {
            startData["candidateInterim"] = .string(candidateInterim)
        }
        if let walkthroughProject { startData["walkthroughProject"] = .string(walkthroughProject) }
        Trace.log(TraceType.answerStart, answerID: answer.id, startData)
        answers.append(answer)
        currentIndex = answers.count - 1
        if !(trigger.isAutomatic && (detectedMode ?? mode) == .smallTalk) { host.answerWillShow() }
        stageIndex = 0
        resetTracking()
        detectionNote = nil
        plans[answer.id] = plan

        var started: [(purpose: LLMPurpose, task: Task<Void, Never>)] = []
        if let ready {
            let opener = Self.conciseOpener(from: ready.answer)
            mutate(answer.id) { $0.instant = opener }
            Trace.log(TraceType.answerReady, answerID: answer.id, ["prompt": .string(ready.prompt), "live": .bool(ready.live)])
        }
        if let instant = plan.instant {
            started.append((.instant, stream(id: answer.id, role: .fast, into: \.instant, request: instant, purpose: .instant, finishesAnswer: false)))
        }
        started.append((.full, stream(id: answer.id, role: plan.role, into: \.full, request: plan.full, purpose: .full, finishesAnswer: true)))
        tasks[answer.id] = started
        return answer.id
    }

    /// Rewrites the current answer following an instruction ("shorter", "add a metric"…).
    func refine(_ instruction: String) {
        // Every answer of this session was started by `startAnswer`, which stored its plan.
        guard let i = currentIndex, answers.indices.contains(i), answers[i].canRefine,
              let plan = plans[answers[i].id] else { return }
        let id = answers[i].id
        let previous = answers[i].full
        guard !previous.isEmpty else { return }
        if early?.answer == id { early = nil }
        classifyTask?.cancel()
        askTask?.cancel()
        askTask = nil
        earlyRecheck?.cancel()
        earlyRecheck = nil
        earlyCheckWanted = false
        detecting = false
        protectedAnswerIDs.insert(id)
        lastAutomatic = nil
        Trace.log(TraceType.answerRefine, answerID: id, ["instruction": .string(instruction), "previous": Trace.blob(previous)])
        logTeleprompter()
        answers[i].refinements.append(instruction)
        resetTracking()
        rewrite(id, request: plan.refineRequest(previous: previous, instruction: instruction), purpose: .refine, keepingDraft: nil)
    }

    /// Rewrites an early answer for the question as the interviewer finished it, from its draft so far
    /// (one still streaming stops first), or from its instant opening if the full answer hasn't started yet.
    /// Returns false when neither has text yet.
    private func rewriteFromDraft(_ id: UUID, for question: String, mode: InterviewMode, isFollowUp: Bool, splitTurn: Bool = false) -> Bool {
        guard let i = answers.firstIndex(where: { $0.id == id }), var plan = plans[id],
              splitTurn || !answers[i].full.isEmpty || !answers[i].instant.isEmpty else { return false }
        let draft = answers[i].full
        let effectiveMode = modeLock ?? mode
        let modeChanged = modeLock == nil && effectiveMode != answers[i].mode
        let hasSpoken = answers[i].id == current?.id && (!covered.isEmpty || !readThrough.isEmpty || spokenPhrase != nil)
        let drifted = splitTurn && !hasSpoken && (modeChanged || QuestionDetector.earlyDrift(early: answers[i].question, full: question))
        let priorTier = modeChanged ? nil : plan.tier
        var rebuiltPlan = false
        if modeChanged || isFollowUp || splitTurn {
            var prompt = answerPrompt(host.copilotSettings)
            prompt.ledger = LedgerBuilder.ledger(before: .distantFuture,
                answers: answers.filter { $0.id != id && ($0.status == .done || ($0.status == .failed && !$0.full.isEmpty)) },
                profile: host.sessionContext.profile)
            let upgraded = prompt.plan(
                question: question, mode: effectiveMode, kind: .answer,
                isFollowUp: isFollowUp, previousTier: priorTier
            )
            if modeChanged || upgraded.tier > plan.tier || splitTurn {
                rebuiltPlan = true
                plan = upgraded
                plans[id] = plan
                answers[i].mode = effectiveMode
                answers[i].tier = plan.tier
                answers[i].model = host.llm.model(plan.role).model
            }
        }
        if drifted {
            answers[i].instant = ""
            if answers[i].id == current?.id { resetTracking() }
        }
        let opening = drifted ? "" : (draft.isEmpty ? answers[i].instant : draft)
        var fields: [String: TraceValue] = [
            "question": .string(question),
            "previous": opening.isEmpty ? .null : Trace.blob(opening),
            "partial": .bool(draft.isEmpty ? true : answers[i].isActive),
        ]
        if !drifted && draft.isEmpty && !opening.isEmpty { fields["fromInstant"] = .bool(true) }
        if splitTurn { fields["splitTurn"] = .bool(true) }
        if rebuiltPlan {
            fields["planRebuilt"] = .bool(true)
            fields["previousTier"] = .s(priorTier?.rawValue)
        }
        fields["mode"] = .string(answers[i].mode.rawValue)
        fields["tier"] = .s(answers[i].tier?.rawValue)
        fields["model"] = .s(answers[i].model)
        fields["isFollowUp"] = .bool(isFollowUp)
        if let candidateInterim = host.transcript.interim[.me], !candidateInterim.isEmpty {
            fields["candidateInterim"] = .string(candidateInterim)
        }
        Trace.log(TraceType.answerUpdate, answerID: id, fields)
        answers[i].question = question
        let request: LLMRequest
        if opening.isEmpty { request = plan.full }
        else if draft.isEmpty { request = plan.continueFromInstantRequest(instant: opening, question: question) }
        else { request = plan.updateRequest(draft: draft, question: question) }
        rewrite(id, request: request, purpose: .update, keepingDraft: (drifted || draft.isEmpty) ? nil : draft)
        return true
    }

    /// Streams a new version of an answer's script in place of the old one. With `keepingDraft`, the
    /// draft stays on screen while the rewrite repeats its opening word for word (the candidate may be
    /// saying it), and the rewrite shows from the first word that differs; without, the script restarts.
    private func rewrite(_ id: UUID, request: LLMRequest, purpose: LLMPurpose, keepingDraft draft: String?) {
        guard let role = plans[id]?.role else { return }
        let previous = answers.first { $0.id == id }?.full
        cancel(id)
        revisedAnswers.insert(id)
        mutate(id) { a in
            a.status = .streaming
            a.error = nil
            a.verification = nil
            if draft == nil { a.full = "" }
        }
        tasks[id] = [(purpose, stream(id: id, role: role, into: \.full, request: request, purpose: purpose, finishesAnswer: true, keepingDraft: draft, previous: previous))]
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

    func walkThroughProject(_ project: ProjectContext) {
        Trace.log(TraceType.uiAction, ["action": "projectWalkthrough", "project": .string(project.name)])
        startAnswer(
            question: "Walk me through \(project.name)",
            mode: modeLock ?? .resumeDeepDive,
            isFollowUp: false,
            kind: .answer,
            extra: AnswerPrompt.projectWalkthroughTask(project.name),
            trigger: .manual,
            walkthroughProject: project.name
        )
    }

    // MARK: Streaming

    /// Streams a request into one of an answer's texts. With `keepingDraft`, the draft is shown until the
    /// new text stops repeating it (see `rewrite`).
    private func stream(id: UUID, role: ModelRole, into key: WritableKeyPath<CopilotAnswer, String>,
                        request: LLMRequest, purpose: LLMPurpose, finishesAnswer: Bool, keepingDraft draft: String? = nil, previous: String? = nil) -> Task<Void, Never> {
        let llm = host.llm
        return Task {
            var text = ""
            do {
                for try await chunk in llm.stream(role, request, purpose: purpose, answerID: id) {
                    guard !Task.isCancelled else { return }
                    text += chunk
                    mutate(id) { a in
                        if let draft {
                            a[keyPath: key] = draft.hasPrefix(text) && text.count < draft.count ? draft : text
                        } else {
                            a[keyPath: key] += chunk
                        }
                        if finishesAnswer { a.status = .streaming }
                    }
                    if id == current?.id { retrackStreaming(chunk) }
                }
                if !finishesAnswer && !Task.isCancelled && id == current?.id { retrack() }
                guard !Task.isCancelled, finishesAnswer else { return }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw LLMError.badResponse("an empty reply")
                }
                if draft != nil { mutate(id) { $0[keyPath: key] = text } }
                mutate(id) { $0.status = .done }
                didFinish(id)
            } catch {
                guard !Task.isCancelled else { return }
                if finishesAnswer {
                    if let entries = tasks[id] {
                        for entry in entries where entry.purpose == .instant { entry.task.cancel() }
                    }
                    tasks[id] = nil
                    if let previous, !previous.isEmpty {
                        mutate(id) {
                            $0[keyPath: key] = previous
                            $0.status = .failed
                            $0.error = error.localizedDescription
                            if purpose == .refine, !$0.refinements.isEmpty { $0.refinements.removeLast() }
                        }
                    } else {
                        mutate(id) {
                            $0.status = .failed
                            $0.error = error.localizedDescription
                            if purpose == .refine, !$0.refinements.isEmpty { $0.refinements.removeLast() }
                        }
                    }
                    Trace.log(TraceType.answerFailed, answerID: id, ["error": .string(error.localizedDescription)])
                } else {
                    Log.warning(.copilot, "Instant line failed")
                }
            }
        }
    }

    private func didFinish(_ id: UUID) {
        if let entries = tasks[id] {
            for entry in entries where entry.purpose == .instant { entry.task.cancel() }
            tasks[id] = entries.filter { $0.purpose != .instant && $0.purpose != .full }
            if tasks[id]?.isEmpty == true { tasks[id] = nil }
        }
        guard let a = answers.first(where: { $0.id == id }) else { return }
        Trace.log(TraceType.answerDone, answerID: id, [
            "chars": .n(a.full.count), "full": Trace.blob(a.full), "instant": a.instant.isEmpty ? .null : Trace.blob(a.instant),
            "refinements": .n(a.refinements.count),
        ])
        recordLedger(from: a)
        retrack()
        if host.copilotSettings.verifyAnswers, a.kind == .answer, a.mode.isDoubleChecked {
            verify(a)
        }
    }

    private func verify(_ a: CopilotAnswer) {
        let request = answerPrompt(host.copilotSettings).verifyRequest(answer: a.full)
        let llm = host.llm
        let id = a.id
        let verification = Task {
            defer {
                tasks[id] = tasks[id]?.filter { $0.purpose != .verify }
                if tasks[id]?.isEmpty == true { tasks[id] = nil }
            }
            if let text = try? await llm.complete(.fast, request, purpose: .verify, answerID: id) {
                guard !Task.isCancelled else { return }
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                let upper = t.uppercased()
                let isOK = upper == "OK" || upper == "OK." || upper == "OK!"
                Trace.log(TraceType.answerVerify, answerID: id, ["ok": .bool(isOK), "text": .string(t)])
                mutate(id) { $0.verification = isOK ? CopilotAnswer.consistent : t }
            }
        }
        tasks[id, default: []].append((.verify, verification))
    }

    private func recordLedger(from a: CopilotAnswer) {
        // A rewrite replaces its draft's claims rather than adding to them, as replay rebuilds the ledger.
        if revisedAnswers.remove(a.id) != nil {
            ledger = LedgerBuilder.ledger(before: .distantFuture,
                                          answers: answers.filter { $0.status == .done || ($0.status == .failed && !$0.full.isEmpty) },
                                          profile: host.sessionContext.profile)
        } else {
            ledger += LedgerBuilder.facts(from: a, existing: ledger)
        }
    }

    private func mutate(_ id: UUID, _ change: (inout CopilotAnswer) -> Void) {
        guard let i = answers.firstIndex(where: { $0.id == id }) else { return }
        change(&answers[i])
    }

    private func cancel(_ id: UUID) {
        tasks[id]?.forEach { $0.task.cancel() }
        tasks[id] = nil
    }

    func cancelActiveAnswers(supersededBy next: UUID? = nil, reason: String? = nil) {
        for a in answers where a.isActive {
            cancel(a.id)
            var fields: [String: TraceValue] = [
                "chars": .n(a.full.count), "instantChars": .n(a.instant.count),
                "full": a.full.isEmpty ? .null : Trace.blob(a.full),
            ]
            if let next { fields["supersededBy"] = .id(next) }
            if let reason { fields["reason"] = .string(reason) }
            Trace.log(TraceType.answerCancelled, answerID: a.id, fields)
            mutate(a.id) { $0.status = .cancelled } // a cut-off script is kept, but never counted as finished
        }
    }

    /// Cancels any answer currently streaming (user-initiated stop), keeping text written so far.
    func stopStreaming() {
        cancelActiveAnswers(reason: "user")
    }

    func cancelAll() {
        classifyTask?.cancel()
        classifyTask = nil
        askTask?.cancel()
        askTask = nil
        earlyRecheck?.cancel()
        earlyRecheck = nil
        noteTask?.cancel()
        noteTask = nil
        detectionNote = nil
        early = nil
        turnChecks = nil
        earlyCheckWanted = false
        detecting = false
        for id in tasks.keys { cancel(id) }
    }

    // MARK: Prompts

    /// The profile's ready answers plus the live location, time and weather ones.
    var readyAnswers: [ReadyAnswer] { host.sessionContext.readyAnswers }

    /// The live context for answer prompts (see `AnswerPrompt`, shared with replay). The conversation
    /// includes finished lines and the candidate interim at request start (captured in the trace).
    func answerPrompt(_ s: AppSettings) -> AnswerPrompt {
        let context = host.sessionContext
        let candidateInterim = host.transcript.interim[.me].map { [Speaker.me: $0] } ?? [:]
        let history = answers.suffix(5).filter { !$0.full.isEmpty }.map {
            "\($0.kind.rawValue.uppercased()): \($0.question)\n\($0.full.prefix(2_000))"
        }.joined(separator: "\n\n")
        return AnswerPrompt(profile: context.profile, settings: s, ledger: ledger, conversation: Transcript.format(host.transcript.utterances, interim: candidateInterim, maxChars: AnswerPrompt.conversationChars),
                     lastInterviewerLine: host.transcript.lastUtterance(of: .interviewer)?.text ?? "", retriever: retriever,
                     rightNow: context.localFacts?.promptBlock() ?? "", projects: context.projects,
                     sessionDirective: sessionDirective, answerHistory: history)
    }

    // MARK: Navigation & teleprompter

    func navigate(_ delta: Int) {
        guard currentIndex != nil else { return }
        Trace.log(TraceType.uiAction, ["action": .string(delta < 0 ? "previous" : "next")])
        if let a = current, a.supportsStages {
            let count = ScriptParser.stages(a.full).count
            let next = stageIndex + delta
            if count > 1, next >= 0, next < count { setStage(next); return }
        }
        navigateAnswer(delta, enterAtLastStage: delta < 0, log: false)
    }

    func navigateAnswer(_ delta: Int, enterAtLastStage: Bool = false, log: Bool = true) {
        guard let i = currentIndex else { return }
        if log {
            Trace.log(TraceType.uiAction, ["action": .string(delta < 0 ? "previousAnswer" : "nextAnswer")])
        }
        let j = min(max(0, i + delta), answers.count - 1)
        guard j != i else { return }
        logTeleprompter()
        currentIndex = j
        stageIndex = enterAtLastStage && answers[j].supportsStages ? max(0, ScriptParser.stages(answers[j].full).count - 1) : 0
        resetTracking()
        retrack()
    }

    func showLatestAnswer() {
        guard let latest = answers.indices.last, currentIndex != latest else { return }
        logTeleprompter()
        currentIndex = latest
        stageIndex = 0
        resetTracking()
        retrack()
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
        if tracker == nil { retrack() }
        let advanced = tracker?.hear(text, interim: interim) == true
        if let phrase = tracker?.phrase, phrase != spokenPhrase { lastProgressAt = Date() }
        if tracker?.phrase != spokenPhrase { spokenPhrase = tracker?.phrase }
        if let tracker {
            if tracker.dimmed != dimmed { dimmed = tracker.dimmed }
            if tracker.readThrough != readThrough { readThrough = tracker.readThrough }
        }
        if advanced {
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
        let plain = MarkedText.plain(point.text)
        if let phrase = spokenPhrase, phrase.point == next {
            let words = SpokenPhrase.words(in: plain)
            if words.indices.contains(phrase.words.upperBound) {
                return String(plain[words[phrase.words.upperBound].startIndex...])
            }
        }
        return plain
    }

    private func note(_ text: String) {
        noteTask?.cancel()
        detectionNote = text
        noteTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            if detectionNote == text { detectionNote = nil }
        }
    }

    /// Records how much of the current script the candidate covered, before moving off it.
    func logTeleprompter() {
        guard let a = current, a.kind == .answer || a.kind == .screen, !trackedPoints.isEmpty else { return }
        let referenced = covered.union(tracker?.referenced ?? [])
        Trace.log(TraceType.teleprompter, answerID: a.id, ["covered": .n(covered.count), "referenced": .n(referenced.count),
                                                        "total": .n(trackedPoints.filter { $0.kind == .text }.count)])
    }

    private func resetTracking() {
        answerShownAt = Date()
        lastProgressAt = Date()
        tracker = nil
        spokenPhrase = nil
        trackedPoints = []
        covered = []
        dimmed = []
        readThrough = [:]
        nextPoint = nil
    }

    /// Coalesces streaming teleprompter re-parses to newlines or ~120ms intervals.
    private func retrackStreaming(_ chunk: String) {
        if tracker == nil || chunk.contains("\n") || Date().timeIntervalSince(lastRetrackAt) >= 0.12 {
            retrack()
        }
    }

    /// Re-parses the current script while it streams, keeping coverage already earned.
    private func retrack() {
        lastRetrackAt = Date()
        guard let a = current else { return }
        var points = ScriptParser.points(trackedText(a))
        if !a.instant.isEmpty { points.append(.init(id: ScriptPoint.openerID, kind: .text, text: a.instant)) }
        guard points != trackedPoints || tracker == nil else { return }
        trackedPoints = points
        // Point ids are positional and the script only grows while streaming, so coverage carries over.
        tracker = TeleprompterTracker(points: points, carrying: tracker)
        publishTracking()
    }

    /// The text being followed: the visible stage for staged system-design or screen answers, else the whole script.
    private func trackedText(_ a: CopilotAnswer) -> String {
        guard a.supportsStages else { return a.full }
        let stages = ScriptParser.stages(a.full)
        return stages.count > 1 ? stages[min(stageIndex, stages.count - 1)].body : a.full
    }

    private func publishTracking() {
        guard let t = tracker else { return }
        if t.covered != covered { covered = t.covered }
        if t.dimmed != dimmed { dimmed = t.dimmed }
        if t.readThrough != readThrough { readThrough = t.readThrough }
        let next = t.next(in: trackedPoints.filter { $0.id != ScriptPoint.openerID })
        if next != nextPoint { nextPoint = next }
    }

    // MARK: Helpers

    private static func conciseOpener(from text: String) -> String {
        let para = text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard para.count > 260 else { return para }
        let cap = para.index(para.startIndex, offsetBy: 260)
        var sentences = 0
        var i = para.startIndex
        while i < cap {
            let ch = para[i]
            let next = para.index(after: i)
            if (ch == "." || ch == "!" || ch == "?"), (next == para.endIndex || para[next].isWhitespace) {
                sentences += 1
                let len = para.distance(from: para.startIndex, to: next)
                if sentences >= 2 || len >= 140 {
                    if len >= 60 { return String(para[..<next]) }
                }
            }
            i = next
        }
        let fallbackCap = para.index(para.startIndex, offsetBy: 240)
        if let space = para[..<fallbackCap].lastIndex(where: \.isWhitespace) {
            return String(para[..<space]) + "…"
        }
        return String(para[..<fallbackCap]) + "…"
    }

    nonisolated static func sentence(containing fragment: String, in text: String) -> String? {
        guard let r = text.range(of: fragment) else { return nil }
        func isBoundary(at i: String.Index) -> Bool {
            let ch = text[i]
            if ch == "!" || ch == "?" || ch == "\n" { return true }
            guard ch == "." else { return false }
            let after = text.index(after: i)
            if after == text.endIndex { return true }
            let next = text[after]
            return next.isWhitespace || next.isNewline || "\"”’')".contains(next)
        }
        var start = r.lowerBound
        while start > text.startIndex {
            let prev = text.index(before: start)
            if isBoundary(at: prev) { break }
            start = prev
        }
        var end = r.upperBound
        while end < text.endIndex, !isBoundary(at: end) { end = text.index(after: end) }
        if end < text.endIndex { end = text.index(after: end) }
        return String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-•*")))
    }
}
