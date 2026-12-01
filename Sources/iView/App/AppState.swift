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
            if u.speaker == .interviewer { self.copilot.onInterviewerTurn(u) }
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
        default: break
        }
    }

    var llm: any LLMClient { LLMService.client(settings: settings) }

    func registerHotkeys() {
        HotkeyManager.shared.register(settings.hotkeys) { [weak self] action in
            self?.handle(action)
        }
    }

    func handle(_ action: HotkeyAction) {
        switch action {
        case .startStop: toggleSession()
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
                                    images: images, extra: task.instruction)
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
        sessionStart = Date()
        transcript.reset()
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
                sessionStart = nil
                show(.error, error.localizedDescription)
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
        copilot.cancelAll()
        guard settings.saveTranscripts, let start = sessionStart,
              !transcript.utterances.isEmpty || !copilot.answers.isEmpty else { return }
        let p = activeProfile
        let record = SessionRecord(startedAt: start, endedAt: Date(), profileID: p?.id, profileName: p?.name ?? "No profile",
                                   role: p?.targetRole ?? "", company: p?.company ?? "", language: settings.language,
                                   isMock: isMockSession, utterances: transcript.utterances,
                                   answers: copilot.answers.filter { !$0.full.isEmpty }, ledger: copilot.ledger)
        sessions.save(record)
        let wasMock = isMockSession
        isMockSession = false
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

    /// Called after "Delete all data" so in-memory copies are dropped too.
    func dataWasReset() {
        profiles.reload()
        sessions.reload()
        show(.info, "All iView data deleted")
    }

    func show(_ kind: Notice.Kind, _ text: String) {
        let n = Notice(kind: kind, text: text)
        notice = n
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(kind == .error ? 8 : 4))
            if self.notice == n { self.notice = nil }
        }
    }
}
