import AppKit
import Observation

/// Root observable state shared by the overlay and every window.
@MainActor
@Observable
final class AppState {
    var settings: AppSettings {
        didSet {
            settings.save()
            if settings.hotkeys != oldValue.hotkeys { registerHotkeys() }
        }
    }

    // Overlay
    var overlayHidden = false
    var clickThrough = false
    /// Incremented to ask the answer view to scroll; sign gives direction.
    var scrollNudge = 0
    var scrollDirection = 1

    // Session
    var isRunning = false
    var sessionStart: Date?
    var notice: Notice?
    /// The session being recorded (set at Start, cleared at Stop).
    private(set) var currentSessionID: UUID?
    /// Flags raised in the current session.
    private(set) var flags: [SessionFlag] = []
    /// The flag just raised, while its category chips are on screen.
    var pendingFlag: SessionFlag?
    @ObservationIgnored private(set) var tracer: Tracer?
    @ObservationIgnored private var audioRecorder: SessionAudioRecorder?
    @ObservationIgnored private var recordedAudio = false
    @ObservationIgnored private var autosaveTimer: Timer?
    @ObservationIgnored private var autosaveSoon: DispatchWorkItem?

    struct Notice: Equatable {
        enum Kind { case info, warning, error }
        var kind: Kind
        var text: String
    }

    weak var windows: WindowManager?

    let transcript = Transcript()
    let transcriber: LiveTranscriber
    let profiles = ProfileStore()
    let sessions = SessionStore()
    var reportsInProgress: Set<UUID> = []
    var qaInProgress: Set<UUID> = []
    /// True while the current session is a mock interview.
    var isMockSession = false
    var settingsAutoAnswerBeforeMock = true
    private(set) var mock: MockInterviewer!

    // Stealth self-test
    var stealth: StealthCheck.Result?
    var stealthChecking = false
    @ObservationIgnored private var stealthCheckedThisLaunch = false

    // Phone Mode
    @ObservationIgnored private(set) var phone: PhoneServer?
    var phoneURL: URL?

    var activeProfile: Profile? { profiles.profile(settings.activeProfileID) }
    private(set) var copilot: Copilot!

    init() {
        settings = AppSettings.load()
        transcriber = LiveTranscriber(transcript: transcript)
        copilot = Copilot(app: self)
        mock = MockInterviewer(app: self)
        transcriber.onNotice = { [weak self] kind, text in self?.show(kind, text) }
        transcript.onTurnEnd = { [weak self] u in
            guard let self else { return }
            if u.speaker == .interviewer {
                self.copilot.onInterviewerTurn(u)
                self.scheduleAutosave()
            }
            if u.speaker == .me, self.mock.active { self.mock.candidateFinishedTurn() }
        }
        transcript.onText = { [weak self] speaker, text, interim in
            guard let self, speaker == .me else { return }
            self.copilot.heard(text, interim: interim)
            if self.mock.active { self.mock.candidateIsSpeaking() }
        }
    }

    @ObservationIgnored private var dataWatcher: DataWatcher?

    /// Called once the overlay exists.
    func didLaunch() {
        Log.prune()
        Log.info(.app, "Launched \(BuildInfo.version) (\(BuildInfo.gitCommit))")
        let recovered = SessionRecovery.run(sessions: sessions)
        if recovered > 0 {
            show(.warning, recovered == 1 ? "Recovered an interrupted session. It's in Session History."
                                          : "Recovered \(recovered) interrupted sessions. They're in Session History.")
        }
        if settings.phoneModeEnabled { setPhoneMode(true) }
        dataWatcher = DataWatcher(directories: [Store.root, Store.dir("profiles"), Store.dir("sessions")]) { [weak self] in
            MainActor.assumeIsolated { self?.reloadExternalChanges() }
        }
    }

    /// Picks up profiles, sessions and the active profile changed outside the app (MCP clients).
    func reloadExternalChanges() {
        profiles.reload()
        sessions.reload()
        let disk = AppSettings.load()
        if disk.activeProfileID != settings.activeProfileID {
            settings.activeProfileID = disk.activeProfileID
            if let p = activeProfile { show(.info, "Active profile changed to “\(p.name)”") }
        }
    }

    // MARK: Stealth

    func runStealthCheck() {
        guard !stealthChecking, let overlay = windows?.overlay else { return }
        stealthChecking = true
        Task {
            let result = await StealthCheck.run(overlay: overlay)
            stealth = result
            stealthChecking = false
            if result == .visible {
                show(.error, "Warning: the overlay is visible to screen capture on this Mac. Use Phone Mode, or don't share this screen.")
            }
        }
    }

    // MARK: Phone Mode

    func setPhoneMode(_ on: Bool) {
        if settings.phoneModeEnabled != on { settings.phoneModeEnabled = on }
        if on {
            if phone == nil {
                phone = PhoneServer(snapshot: { [weak self] in self?.phoneSnapshot() ?? [:] },
                                    perform: { [weak self] action in self?.phoneAction(action) })
            }
            do { try phone?.start(); phoneURL = phone?.url } catch {
                show(.error, "Phone Mode couldn't start: \(error.localizedDescription)")
                settings.phoneModeEnabled = false
            }
        } else {
            phone?.stop()
            phoneURL = nil
        }
    }

    private func phoneSnapshot() -> [String: Any] {
        var d: [String: Any] = ["status": isRunning ? "Listening · \(transcriber.engineName)" : "Not listening"]
        if let a = copilot.current {
            d["question"] = a.question
            d["mode"] = a.mode.label
            d["instant"] = a.instant
            d["full"] = a.full
            if a.isActive { d["status"] = "Writing…" }
        }
        return d
    }

    private func phoneAction(_ action: String) {
        switch action {
        case "answer": copilot.answerNow()
        case "prev": copilot.navigate(-1)
        case "next": copilot.navigate(1)
        case "recap": copilot.recap()
        case "screen": analyzeScreen(.analyze)
        case "flag": flag(source: .phone)
        default: break
        }
    }

    var llm: any LLMClient { llmOverride ?? LLMService.client(settings: settings) }
    /// Replaces the model client (tests).
    @ObservationIgnored var llmOverride: (any LLMClient)?

    func registerHotkeys() {
        HotkeyManager.shared.register(settings.hotkeys) { [weak self] action in
            self?.handle(action)
        }
    }

    func handle(_ action: HotkeyAction) {
        if ![.answer, .previous, .next, .recap, .followUps].contains(action) {
            // Copilot actions trace themselves (they can also come from buttons).
            Trace.log(TraceType.uiAction, ["action": .string(action.rawValue), "source": "hotkey"])
        }
        switch action {
        case .startStop: toggleSession()
        case .flag: flag(source: .hotkey)
        case .toggleHidden: overlayHidden.toggle()
        case .toggleClickThrough:
            clickThrough.toggle()
            show(.info, clickThrough ? "Click-through on: the overlay ignores the mouse" : "Click-through off")
        case .scrollUp: scrollDirection = -1; scrollNudge += 1
        case .scrollDown: scrollDirection = 1; scrollNudge += 1
        default: handleCopilotAction(action)
        }
    }

    func handleCopilotAction(_ action: HotkeyAction) {
        switch action {
        case .answer: copilot.answerNow()
        case .previous: copilot.navigate(-1)
        case .next: copilot.navigate(1)
        case .recap: copilot.recap()
        case .followUps: copilot.predictFollowUps()
        default: handleScreenAction(action)
        }
    }

    func handleScreenAction(_ action: HotkeyAction) {
        switch action {
        case .analyzeScreen: analyzeScreen(.analyze)
        case .addScreenshot: Task { await queueScreenshot() }
        default: break
        }
    }

    // MARK: Screen analysis

    static let maxScreenshots = 10
    /// Screenshots queued with the add-screenshot hotkey (memory only, never saved).
    var queuedShots: [LLMImage] = []
    var capturing = false

    private func captureScreen() async throws -> LLMImage {
        try await ScreenCapture.capture(preferred: settings.captureDisplayID, overlayFrame: windows?.overlay?.frame)
    }

    func queueScreenshot() async {
        guard queuedShots.count < Self.maxScreenshots else {
            show(.warning, "Up to \(Self.maxScreenshots) screenshots per analysis. Analyze or clear the queue.")
            return
        }
        do {
            queuedShots.append(try await captureScreen())
            show(.info, "Screenshot \(queuedShots.count) added. Press \(settings.hotkeys[.analyzeScreen]?.display ?? "Analyze") when ready.")
        } catch { show(.error, error.localizedDescription) }
    }

    /// Captures the screen now, adds any queued shots, and asks the vision model.
    func analyzeScreen(_ task: ScreenTask) {
        guard !capturing else { return }
        capturing = true
        Task {
            defer { capturing = false }
            do {
                let shot = try await captureScreen()
                let images = queuedShots + [shot]
                queuedShots = []
                copilot.startAnswer(question: "Screen · \(task.label)\(images.count > 1 ? " (\(images.count) screenshots)" : "")",
                                    mode: copilot.modeLock ?? .coding, isFollowUp: false, kind: .screen,
                                    images: images, extra: task.instruction, trigger: "screen")
            } catch { show(.error, error.localizedDescription) }
        }
    }

    /// Called when an answer finishes streaming (phone mode and session saving hook in here).
    func answerDidFinish(_ answer: CopilotAnswer) {}

    func toggleSession() {
        if isRunning { stopSession() } else { startSession() }
    }

    func startSession() {
        guard !isRunning else { return }
        isRunning = true
        let start = Date()
        sessionStart = start
        transcript.reset()
        beginRecording(start: start)
        sessionWillStart()
        Task {
            do {
                try await transcriber.start(settings: settings)
                show(.info, "Listening · \(transcriber.engineName) · \(InterviewLanguage.name(settings.language))")
                if !stealthCheckedThisLaunch {
                    stealthCheckedThisLaunch = true
                    try? await Task.sleep(for: .seconds(2))
                    runStealthCheck()
                }
            } catch {
                await transcriber.stop()
                isRunning = false
                show(.error, error.localizedDescription)
                abandonRecording(reason: error.localizedDescription)
                sessionStart = nil
            }
        }
    }

    func stopSession() {
        guard isRunning else { return }
        if mock.active { mock.end(); return }
        isRunning = false
        Task {
            await transcriber.stop()
            sessionDidStop()
        }
    }

    func sessionWillStart() {
        copilot.reset(profile: activeProfile)
        if activeProfile == nil {
            show(.warning, "No active profile: answers won't be tailored. Add your resume and JD in Profiles & Prep.")
        }
    }

    func sessionDidStop() {
        copilot.logTeleprompter()
        copilot.cancelAll()
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        autosaveSoon?.cancel()
        pendingFlag = nil
        transcriber.recorder = nil
        recordedAudio = audioRecorder?.finish() ?? false
        audioRecorder = nil
        guard let id = currentSessionID, let tracer, var record = currentRecord(endReason: .completed) else { return }
        let trivial = record.duration < 20 && record.utterances.isEmpty && record.answers.isEmpty && flags.isEmpty
        tracer.log(TraceType.sessionStop, ["reason": "completed", "utterances": .n(record.utterances.count),
                                           "answers": .n(record.answers.count), "flags": .n(flags.count)])
        tracer.flush()
        record.flags += SignalDetector.flags(in: TraceTimeline.load(id))
        tracer.close()
        Trace.current = nil
        self.tracer = nil
        currentSessionID = nil
        let wasMock = isMockSession
        isMockSession = false
        if trivial {
            sessions.delete(id)
            show(.info, "Nothing was captured, so the session wasn't saved.")
            return
        }
        sessions.save(record)
        Log.info(.session, "Session \(id) saved: \(record.utterances.count) utterances, \(record.answers.count) answers, \(record.flags.count) flags")
        let interviewerTurns = record.utterances.filter { $0.speaker == .interviewer }.count
        if (record.duration >= 5 * 60 && interviewerTurns >= 3) || (wasMock && interviewerTurns >= 2) {
            generateReport(record.id)
            show(.info, "Session saved. Your interview report is being written. Open Session History to read it.")
        } else {
            show(.info, "Session saved to Session History.")
        }
    }

    func generateReport(_ id: UUID) {
        guard let session = sessions.session(id), !reportsInProgress.contains(id) else { return }
        reportsInProgress.insert(id)
        let gen = ReportGenerator(llm: llm, profile: profiles.profile(session.profileID), language: session.language)
        Task {
            defer { reportsInProgress.remove(id) }
            do {
                let report = try await gen.generate(for: session)
                guard var s = sessions.session(id) else { return }
                s.report = report
                sessions.save(s)
            } catch {
                show(.error, "Report failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Recording

    private func beginRecording(start: Date) {
        let id = UUID()
        currentSessionID = id
        flags = []
        let t = Tracer(sessionID: id, start: start)
        tracer = t
        Trace.current = t
        let p = activeProfile
        var data: [String: TraceValue] = [
            "version": .string(BuildInfo.version), "commit": .string(BuildInfo.gitCommit),
            "settings": .string(settingsJSON), "language": .string(settings.language), "mock": .bool(isMockSession),
            "promptVersion": .string(PromptRegistry.version),
            "prompts": .object(PromptRegistry.fingerprints().mapValues { .string($0) }),
            "profileID": .id(p?.id), "profileName": .s(p?.name), "role": .s(p?.targetRole), "company": .s(p?.company),
        ]
        if let p, let json = try? Store.encoder.encode(p) { data["profile"] = .string(t.blob(String(decoding: json, as: UTF8.self))) }
        t.log(TraceType.sessionStart, at: start, data)
        Log.info(.session, "Session \(id) started")
        recordedAudio = false
        if settings.recordAudio {
            audioRecorder = SessionAudioRecorder(directory: Tracer.directory(for: id))
            transcriber.recorder = audioRecorder
        }
        if let r = currentRecord(endReason: nil) { sessions.save(r) }
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosave() }
        }
    }

    /// Start failed (permissions, missing key…): drop the empty session.
    private func abandonRecording(reason: String) {
        transcriber.recorder = nil
        audioRecorder?.finish()
        audioRecorder = nil
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        tracer?.log(TraceType.sessionStop, ["reason": "startFailed", "error": .string(reason)])
        tracer?.close()
        Trace.current = nil
        tracer = nil
        if let id = currentSessionID { sessions.delete(id) }
        currentSessionID = nil
        isMockSession = false
        Log.error(.session, "Session failed to start: \(reason)")
    }

    private var settingsJSON: String {
        (try? Store.encoder.encode(settings)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The current session as a record (nil `endReason` = still running).
    func currentRecord(endReason: SessionRecord.EndReason?) -> SessionRecord? {
        guard let id = currentSessionID, let start = sessionStart else { return nil }
        let p = activeProfile
        var r = SessionRecord(id: id, startedAt: start, endedAt: Date(), profileID: p?.id, profileName: p?.name ?? "No profile",
                              role: p?.targetRole ?? "", company: p?.company ?? "", language: settings.language,
                              isMock: isMockSession, utterances: transcript.utterances,
                              answers: copilot.answers.filter { !$0.full.isEmpty }, ledger: copilot.ledger)
        r.flags = flags
        r.appVersion = BuildInfo.version
        r.gitCommit = BuildInfo.gitCommit
        r.settingsSnapshot = settingsJSON
        r.promptVersion = PromptRegistry.version
        r.endReason = endReason
        r.hasAudio = recordedAudio || audioRecorder != nil
        // Keep anything edited in Session History while the session runs.
        if let saved = sessions.session(id) {
            r.notes = saved.notes
            r.ratings = saved.ratings
            r.report = saved.report
        }
        return r
    }

    func autosave() {
        guard isRunning, let r = currentRecord(endReason: nil) else { return }
        sessions.save(r)
    }

    /// Saves a few seconds after activity, so a crash loses at most that much.
    private func scheduleAutosave() {
        autosaveSoon?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.autosave() } }
        autosaveSoon = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    // MARK: Flags

    /// Marks this moment as a problem to review later. Category and note are optional.
    func flag(source: SessionFlag.Source, category: SessionFlag.Category? = nil, note: String = "") {
        guard isRunning, currentSessionID != nil else {
            show(.info, "Start a session to flag moments.")
            return
        }
        let f = SessionFlag(at: Date(), source: source, category: category, note: note,
                            answerID: copilot.current?.id, utteranceID: transcript.utterances.last?.id)
        flags.append(f)
        pendingFlag = f
        Trace.log(TraceType.flag, f.traceData)
        Log.info(.session, "Flag raised (\(source.rawValue))")
        scheduleAutosave()
        let id = f.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if self.pendingFlag?.id == id { self.pendingFlag = nil }
        }
    }

    /// Sets the category or note of a flag raised in this session.
    func updateFlag(_ id: UUID, category: SessionFlag.Category? = nil, note: String? = nil) {
        guard let i = flags.firstIndex(where: { $0.id == id }) else { return }
        if let category { flags[i].category = category }
        if let note { flags[i].note = note }
        if pendingFlag?.id == id { pendingFlag = nil }
        Trace.log(TraceType.flagUpdate, ["flag": .id(id), "category": .s(category?.rawValue), "note": note.map { .string($0) } ?? .null])
        scheduleAutosave()
    }

    /// Reviews how the copilot did in a session (on demand; one model call).
    func generateQA(_ id: UUID) {
        guard let session = sessions.session(id), !qaInProgress.contains(id) else { return }
        qaInProgress.insert(id)
        let model = DebriefModel(session: session, timeline: TraceTimeline.load(id))
        let llm = self.llm
        Task {
            defer { qaInProgress.remove(id) }
            do {
                let report = try await CopilotQA.generate(model: model, llm: llm)
                sessions.update(id) { $0.qa = report }
            } catch {
                show(.error, "Copilot QA failed: \(error.localizedDescription)")
            }
        }
    }

    /// Called after "Delete all data" so in-memory copies are dropped too.
    func dataWasReset() {
        profiles.reload()
        sessions.reload()
        show(.info, "All iView data deleted")
    }

    func show(_ kind: Notice.Kind, _ text: String) {
        let level: String = switch kind { case .info: "info"; case .warning: "warning"; case .error: "error" }
        Trace.log(TraceType.notice, ["kind": .string(level), "text": .string(text)])
        if kind != .info { Log.write(kind == .error ? .error : .warning, .app, text) }
        let n = Notice(kind: kind, text: text)
        notice = n
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(kind == .error ? 8 : 4))
            if self.notice == n { self.notice = nil }
        }
    }
}
