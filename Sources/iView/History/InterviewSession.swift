import Foundation
import Observation

/// One recorded interview, from Start to its end: the trace, the optional audio recording, autosave,
/// flags, and settings that apply to this session only. `AppState` holds at most one.
///
/// Every way a session ends goes through `finish`, so a stop and a failed start tear down the same
/// things in the same order.
@MainActor
@Observable
final class InterviewSession {
    enum Ending: Equatable {
        case completed
        case startFailed(String)
    }

    /// Settings that apply to this session only. They never reach the saved settings, so a crash or a
    /// failed start can't leave them behind; the session's own record and trace do show them, since
    /// they were in effect.
    struct Overrides: Equatable {
        /// A mock interview turns auto-answer off: the copilot only answers when hints are on.
        var autoAnswer: Bool?

        func apply(to settings: AppSettings) -> AppSettings {
            var s = settings
            if let autoAnswer { s.autoAnswer = autoAnswer }
            return s
        }
    }

    /// What the session records, read from the live app each time a record is saved.
    struct Content {
        var utterances: [Utterance] = []
        var answers: [CopilotAnswer] = []
        var ledger: [LedgerFact] = []
        var profile: Profile?
        var projects: [ProjectContext] = []
        /// The settings in effect (overrides applied).
        var settings = AppSettings()
    }

    let id: UUID
    let start: Date
    let isMock: Bool
    let overrides: Overrides
    private(set) var flags: [SessionFlag] = []
    /// The flag just raised, while its category chips are on screen.
    var pendingFlag: SessionFlag?
    private(set) var isFinished = false

    @ObservationIgnored private let sessions: SessionStore
    @ObservationIgnored private let content: () -> Content
    @ObservationIgnored private weak var transcriber: LiveTranscriber?
    @ObservationIgnored private let tracer: Tracer
    @ObservationIgnored private var audioRecorder: SessionAudioRecorder?
    @ObservationIgnored private var recordedAudio = false
    @ObservationIgnored private var autosaveTimer: Timer?
    @ObservationIgnored private var autosaveSoon: DispatchWorkItem?

    /// Starts recording: opens the trace (it becomes `Trace.current`), starts the audio recording if
    /// asked, saves an in-progress record and starts autosaving.
    init(id: UUID = UUID(), start: Date = Date(), isMock: Bool = false, overrides: Overrides = Overrides(),
         recordAudio: Bool, sessions: SessionStore, transcriber: LiveTranscriber?, content: @escaping () -> Content) {
        self.id = id
        self.start = start
        self.isMock = isMock
        self.overrides = overrides
        self.sessions = sessions
        self.content = content
        self.transcriber = transcriber
        tracer = Tracer(sessionID: id, start: start)
        Trace.current = tracer

        let c = content()
        var data: [String: TraceValue] = [
            "version": .string(BuildInfo.version), "commit": .string(BuildInfo.gitCommit),
            "settings": .string(Self.json(c.settings)), "language": .string(c.settings.language), "mock": .bool(isMock),
            "promptVersion": .string(PromptRegistry.version),
            "prompts": .object(PromptRegistry.fingerprints().mapValues { .string($0) }),
            "profileID": .id(c.profile?.id), "profileName": .s(c.profile?.name), "role": .s(c.profile?.targetRole),
            "company": .s(c.profile?.company),
        ]
        if let json = c.profile?.json { data["profile"] = .string(tracer.blob(json)) }
        if !c.projects.isEmpty {
            data["projectNames"] = .array(c.projects.map { .string($0.name) })
            if let json = ProjectContext.json(c.projects) { data["projects"] = .string(tracer.blob(json)) }
        }
        tracer.log(TraceType.sessionStart, at: start, data)
        Log.info(.session, "Session \(id) started")
        if recordAudio {
            audioRecorder = SessionAudioRecorder(directory: Tracer.directory(for: id))
            transcriber?.recorder = audioRecorder
        }
        sessions.save(record(endReason: nil))
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosave() }
        }
    }

    /// Ends the session. A completed one is saved with its automatic flags and returned; one whose
    /// start failed is deleted. Only the first call does anything.
    @discardableResult
    func finish(_ ending: Ending) -> SessionRecord? {
        guard !isFinished else { return nil }
        isFinished = true
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        autosaveSoon?.cancel()
        autosaveSoon = nil
        pendingFlag = nil
        transcriber?.recorder = nil
        recordedAudio = audioRecorder?.finish() ?? false
        audioRecorder = nil
        switch ending {
        case .startFailed(let reason):
            tracer.log(TraceType.sessionStop, ["reason": "startFailed", "error": .string(reason)])
            closeTrace()
            sessions.delete(id) // the record and the trace: an empty session isn't worth keeping
            Log.error(.session, "Session failed to start: \(reason)")
            return nil
        case .completed:
            var r = record(endReason: .completed)
            tracer.log(TraceType.sessionStop, ["reason": "completed", "utterances": .n(r.utterances.count),
                                               "answers": .n(r.answers.count), "flags": .n(flags.count)])
            tracer.flush()
            r.addSignals(from: TraceTimeline.load(id))
            closeTrace()
            // Every session is kept, even one that captured nothing: that is often the evidence of an audio problem.
            sessions.save(r)
            Log.info(.session, "Session \(id) saved: \(r.utterances.count) utterances, \(r.answers.count) answers, \(r.flags.count) flags")
            return r
        }
    }

    /// The cost-relevant events so far, for the live estimate.
    var costEvents: [TraceEvent] { tracer.costEvents }

    private func closeTrace() {
        tracer.close()
        if Trace.current === tracer { Trace.current = nil }
    }

    // MARK: Record and autosave

    /// The session as a record (nil `endReason` = still running).
    func record(endReason: SessionRecord.EndReason?) -> SessionRecord {
        let c = content()
        let p = c.profile
        var r = SessionRecord(id: id, startedAt: start, endedAt: Date(), profileID: p?.id, profileName: p?.name ?? "No profile",
                              role: p?.targetRole ?? "", company: p?.company ?? "", language: c.settings.language,
                              isMock: isMock, utterances: c.utterances, answers: c.answers.filter { !$0.full.isEmpty }, ledger: c.ledger)
        r.flags = flags
        r.appVersion = BuildInfo.version
        r.gitCommit = BuildInfo.gitCommit
        r.settingsSnapshot = Self.json(c.settings)
        r.promptVersion = PromptRegistry.version
        r.endReason = endReason
        r.hasAudio = recordedAudio || audioRecorder != nil
        // Keep anything edited in Session History while the session runs.
        if let saved = sessions.session(id) {
            r.notes = saved.notes
            r.ratings = saved.ratings
            r.report = saved.report
            r.qa = saved.qa
        }
        return r
    }

    func autosave() {
        guard !isFinished else { return }
        sessions.save(record(endReason: nil))
    }

    /// Saves a few seconds after activity, so a crash loses at most that much.
    func scheduleAutosave() {
        guard !isFinished else { return }
        autosaveSoon?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.autosave() } }
        autosaveSoon = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    // MARK: Flags

    func flag(source: SessionFlag.Source, category: SessionFlag.Category?, note: String, answerID: UUID?, utteranceID: UUID?) {
        guard !isFinished else { return }
        let f = SessionFlag(at: Date(), source: source, category: category, note: note, answerID: answerID, utteranceID: utteranceID)
        flags.append(f)
        pendingFlag = f
        tracer.log(TraceType.flag, f.traceData)
        Log.info(.session, "Flag raised (\(source.rawValue))")
        scheduleAutosave()
        let id = f.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if self.pendingFlag?.id == id { self.pendingFlag = nil }
        }
    }

    /// Sets the category or note of a flag raised in this session.
    func updateFlag(_ id: UUID, category: SessionFlag.Category?, note: String?) {
        guard let i = flags.firstIndex(where: { $0.id == id }) else { return }
        if let category { flags[i].category = category }
        if let note { flags[i].note = note }
        if pendingFlag?.id == id { pendingFlag = nil }
        tracer.log(TraceType.flagUpdate, ["flag": .id(id), "category": .s(category?.rawValue), "note": note.map { .string($0) } ?? .null])
        scheduleAutosave()
    }

    static func json(_ settings: AppSettings) -> String {
        (try? Store.encoder.encode(settings)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

extension SessionRecord {
    /// Adds the automatic flags found in the session's trace, skipping any already there (a live
    /// finish and a crash recovery add them the same way).
    mutating func addSignals(from tl: TraceTimeline) {
        flags += SignalDetector.flags(in: tl).filter { auto in !flags.contains { $0.signal == auto.signal && $0.at == auto.at } }
    }

    /// Long enough to be worth an interview report: five minutes with three interviewer turns, or a
    /// mock interview with two.
    var deservesReport: Bool {
        let interviewerTurns = utterances.filter { $0.speaker == .interviewer }.count
        return (duration >= 5 * 60 && interviewerTurns >= 3) || (isMock && interviewerTurns >= 2)
    }
}
