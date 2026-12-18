import AppKit
import Observation

/// How serious a notice shown in the overlay is.
enum NoticeKind { case info, warning, error }

extension Notification.Name {
    static let iViewFlushPendingSaves = Notification.Name("iViewFlushPendingSaves")
    static let iViewTraceCostUpdated = Notification.Name("iViewTraceCostUpdated")
}

/// Root observable state shared by the overlay and every window.
@MainActor
@Observable
final class AppState {
    @ObservationIgnored private var suppressSettingsSave = false
    @ObservationIgnored var languageSwitchTask: Task<Void, Never>?

    var settings: AppSettings {
        didSet {
            if !suppressSettingsSave { settings.save() }
            if settings.hotkeys != oldValue.hotkeys || settings.disabledHotkeys != oldValue.disabledHotkeys { registerHotkeys() }
            if settings.priceBook != oldValue.priceBook { costs.updatePrices(settings.priceBook) }
            if settings.activeProfileID != oldValue.activeProfileID {
                if isRunning {
                    // The UI only switches profiles between sessions; this keeps an outside change
                    // (e.g. Claude via MCP) consistent if one happens mid-session.
                    Trace.log(TraceType.uiAction, ["action": "profileChanged", "profile": .id(settings.activeProfileID)])
                    refreshPriorRounds()
                    copilot.profileDidChange()
                    refreshLocalFacts()
                } else {
                    weatherTask?.cancel()
                    localFacts = nil
                }
            }
            if settings.language != oldValue.language, isRunning {
                // Answers follow the new language immediately; transcription restarts in it too.
                let updated = effectiveSettings
                let sessionID = currentSessionID
                let prior = languageSwitchTask
                languageSwitchTask = Task {
                    await prior?.value
                    guard !Task.isCancelled, isRunning, currentSessionID == sessionID else { return }
                    await transcriber.changeLanguage(to: updated)
                }
            }
            if settings.syncSystemTimeZone != oldValue.syncSystemTimeZone {
                if settings.syncSystemTimeZone, isRunning, !isMockSession {
                    syncSystemTimeZone(to: localFacts, mock: false)
                } else if !settings.syncSystemTimeZone, timeZoneSync.hasPendingRestore {
                    let pendingApply = timeZoneTask
                    timeZoneTask?.cancel()
                    timeZoneTask = nil
                    Task {
                        _ = await pendingApply?.value
                        await restoreSystemTimeZoneAfterSession()
                    }
                }
            }
        }
    }

    // Overlay
    var overlayHidden = false
    var clickThrough = false
    var focusMode = false
    /// Incremented to ask the answer view to scroll; sign gives direction.
    var scrollNudge = 0
    var scrollDirection = 1

    // Session
    var isRunning = false
    /// True from Stop until the stopped session is fully saved; Start waits for it.
    var stopping = false
    @ObservationIgnored var startupTask: Task<Void, Never>?
    var notice: Notice?
    /// The interview being recorded (created at Start, finished and cleared at Stop).
    /// Set only by `startSession` and `endSession`.
    var priorRounds: [ContextDoc] = []
    var session: InterviewSession?
    var currentSessionID: UUID? { session?.id }
    var sessionStart: Date? { session?.start }
    /// Flags raised in the current session.
    var flags: [SessionFlag] { session?.flags ?? [] }
    /// The flag just raised, while its category chips are on screen.
    var pendingFlag: SessionFlag? {
        get { session?.pendingFlag }
        set { session?.pendingFlag = newValue }
    }
    /// True while the current session is a mock interview.
    var isMockSession: Bool { session?.isMock ?? false }
    /// The settings in effect: the saved ones, with the current session's overrides applied.
    var effectiveSettings: AppSettings { session?.overrides.apply(to: settings) ?? settings }

    struct Notice: Equatable {
        typealias Kind = NoticeKind
        var id = UUID()
        var kind: Kind
        var text: String
    }

    weak var windows: WindowManager?

    let transcript = Transcript()
    let transcriber: LiveTranscriber
    let profiles = ProfileStore()
    let sessions = SessionStore()
    /// Estimated costs of saved sessions and of calls outside them (Session History).
    let costs: SessionCosts
    var openRouterKeyInfo: OpenRouterKeyInfo?
    @ObservationIgnored private var openRouterKeyTask: Task<Void, Never>?
    var reportsInProgress: Set<UUID> = []
    var qaInProgress: Set<UUID> = []
    private(set) var mock: MockInterviewer!

    // Stealth self-test
    var stealth: StealthCheck.Result?
    var stealthChecking = false
    @ObservationIgnored var stealthCheckedThisLaunch = false


    // Screen analysis
    static let maxScreenshots = 10
    /// Screenshots queued with the add-screenshot hotkey (memory only, never saved).
    var queuedShots: [LLMImage] = []
    var queuedHasRegion = false
    var capturing = false
    var lastCaptureRegion: ScreenRegion? = nil

    func clearQueuedShots() {
        queuedShots = []
        queuedHasRegion = false
    }

    var activeProfile: Profile? { profiles.profile(settings.activeProfileID) }
    /// Attached local project codebases for project walkthrough interviews.
    var projects: [ProjectContext] = []
    var projectLoading = false
    /// Place, time zone and today's weather for small talk; refreshed when a session starts.
    @ObservationIgnored var weatherTask: Task<Void, Never>?
    @ObservationIgnored var timeZoneTask: Task<Void, Never>?
    var localFacts: LocalFacts?
    let timeZoneSync = SystemTimeZoneSync()
    var silentTimeZoneHelperInstalled = false
    var timeZoneHelperBusy = false
    /// The ready-answers panel is open in the overlay.
    var warnedAboutMissingMicWords = false
    private enum ReferenceScope: Hashable { case introduction, facts(InterviewPhase) }
    @ObservationIgnored private var referenceTrackers: [ReferenceScope: (scripts: [String], tracker: TeleprompterTracker)] = [:]
    private(set) var referencePhrase: SpokenPhrase?
    private(set) var referenceCovered: Set<Int> = []
    private(set) var referenceDimmed: Set<Int> = []
    private(set) var referenceReadThrough: [Int: Int] = [:]
    var requestedProfileSection: ProfileSection?
    var requestedProjectsTab = false
    var overlayPage = OverlayPage.answer {
        didSet {
            if oldValue != overlayPage { publishReferenceTracking() }
        }
    }
    var readyPhase = InterviewPhase.opening {
        didSet {
            if oldValue != readyPhase { publishReferenceTracking() }
        }
    }
    enum OverlayPage { case facts, introduction, answer }

    func resetReferenceTracking() {
        referenceTrackers = [:]
        referencePhrase = nil
        referenceCovered = []
        referenceDimmed = []
        referenceReadThrough = [:]
    }

    private func publishReferenceTracking() {
        let scope: ReferenceScope? = switch overlayPage {
        case .introduction: .introduction
        case .facts: .facts(readyPhase)
        case .answer: nil
        }
        guard let scope, let tracker = referenceTrackers[scope]?.tracker else {
            referencePhrase = nil
            referenceCovered = []
            referenceDimmed = []
            referenceReadThrough = [:]
            return
        }
        referencePhrase = tracker.phrase
        referenceCovered = tracker.covered
        referenceDimmed = tracker.dimmed
        referenceReadThrough = tracker.readThrough
    }

    func adjustScriptFontSize(delta: Double) {
        let next = ((settings.scriptFontSize + delta) * 2).rounded() / 2
        settings.scriptFontSize = min(22.0, max(12.0, next))
    }

    func toggleReady() {
        overlayPage = overlayPage == .answer ? .facts : .answer
    }
    /// The section shown in the Settings window.
    var settingsPane: SettingsPane = .general
    /// Profiles whose ready answers are being generated.
    var readyInProgress: Set<UUID> = []
    /// Profiles whose prep packs are generating (character count so far).
    var prepInProgress: [UUID: Int] = [:]
    var prepErrors: [UUID: String] = [:]
    /// Profiles being set up from a quick profile (job page fetch, autofill).
    var setupInProgress: Set<UUID> = []
    private(set) var copilot: Copilot!

    init() {
        let loaded = AppSettings.load()
        settings = loaded
        projects = ProjectContext.loadSaved()
        costs = SessionCosts(prices: loaded.priceBook)
        transcriber = LiveTranscriber(transcript: transcript)
        copilot = Copilot(host: self)
        mock = MockInterviewer(app: self)
        profiles.onChange = { [weak self] previous in
            guard let self, self.isRunning, let id = self.settings.activeProfileID else { return }
            let before = previous.first { $0.id == id }
            let after = self.activeProfile
            guard before != after else { return }
            if before?.prep?.ledger != after?.prep?.ledger { self.copilot.profileDidChange() }
            if before.map({ LocalFacts(profile: $0) }) != after.map({ LocalFacts(profile: $0) }) {
                self.refreshLocalFacts()
            }
        }
        transcriber.onNotice = { [weak self] kind, text in self?.show(kind, text) }
        transcript.onTurnEnd = { [weak self] u in
            guard let self else { return }
            if u.speaker == .interviewer {
                if self.transcriber.micOK, !self.warnedAboutMissingMicWords,
                   self.transcript.missingMicWords(after: u) {
                    self.warnedAboutMissingMicWords = true
                    if self.transcriber.retryMicWithoutEchoCancellation() {
                        self.show(.warning, "No words heard from your microphone with echo cancellation on — turned it off for this session so teleprompter dimming can work.")
                    } else {
                        self.show(.warning, "No words from your microphone yet. If you’ve been speaking, check the selected input in System Settings → Sound. Teleprompter dimming needs your mic transcript.")
                    }
                }
                self.copilot.onInterviewerTurn(u)
                self.session?.scheduleAutosave()
            }
            if u.speaker == .me, self.mock.active { self.mock.candidateFinishedTurn() }
        }
        transcript.onText = { [weak self] speaker, text, interim in
            guard let self else { return }
            if speaker == .interviewer {
                if !interim { self.copilot.interviewerSpoke() }
                return
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, self.warnedAboutMissingMicWords {
                self.warnedAboutMissingMicWords = false
            }
            switch self.overlayPage {
            case .answer:
                self.copilot.heard(text, interim: interim)
            case .introduction, .facts:
                let scope: ReferenceScope = self.overlayPage == .introduction ? .introduction : .facts(self.readyPhase)
                let context = self.sessionContext
                let scripts = self.overlayPage == .introduction
                    ? context.introductionParagraphs + context.alternateIntroductions.map(\.answer)
                    : context.readyAnswers.filter { $0.phase == self.readyPhase }.map(\.answer)
                let existing = self.referenceTrackers[scope]
                var tracker: TeleprompterTracker
                if let existing, existing.scripts == scripts {
                    tracker = existing.tracker
                } else {
                    let points = scripts.enumerated().map { ScriptPoint(id: $0.offset, kind: .text, text: $0.element) }
                    tracker = TeleprompterTracker(points: points, carrying: existing?.tracker)
                }
                _ = tracker.hear(text, interim: interim)
                self.referenceTrackers[scope] = (scripts, tracker)
                self.publishReferenceTracking()
            }
            if self.mock.active { self.mock.candidateIsSpeaking() }
        }
    }

    @ObservationIgnored private var dataWatcher: DataWatcher?
    @ObservationIgnored private var dataSnapshot: [String: Date] = [:]
    @ObservationIgnored private var costUpdateObserver: NSObjectProtocol?

    /// Called once the overlay exists.
    func didLaunch() {
        Log.prune()
        // Keep Session History's total current when prep or other out-of-session work spends.
        UsageLog.shared?.didRecord = { [weak costs] in Task { @MainActor in costs?.refreshOutside() } }
        if costUpdateObserver == nil {
            costUpdateObserver = NotificationCenter.default.addObserver(forName: .iViewTraceCostUpdated, object: nil, queue: .main) { [weak self] note in
                guard let id = note.object as? UUID else { return }
                Task { @MainActor [weak self] in self?.costs.refresh(id) }
            }
        }
        Log.info(.app, "Launched \(BuildInfo.version) (\(BuildInfo.gitCommit))")
        timeZoneSync.refreshActiveOverride()
        refreshTimeZoneHelperStatus()
        if timeZoneSync.hasPendingRestore && !isRunning {
            Task { [weak self] in
                guard let self, !self.isRunning else { return }
                do {
                    if let restored = try await self.timeZoneSync.restoreIfNeeded() {
                        Log.info(.app, "Restored Mac time zone to \(restored) from an earlier session")
                        self.show(.info, "Restored Mac time zone to \(restored) from an earlier session.")
                    }
                } catch {
                    Log.warning(.app, "Couldn't restore Mac time zone on launch: \(error.localizedDescription)")
                    self.show(.warning, "Couldn't restore your Mac's earlier time zone: \(error.localizedDescription)")
                }
            }
        }
        let recovered = SessionRecovery.run(sessions: sessions)
        if recovered > 0 {
            show(.warning, recovered == 1 ? "Recovered a session. It's in Session History."
                                          : "Recovered \(recovered) sessions. They're in Session History.")
        }
        startWatchingData()
    }

    /// Refreshes OpenRouter key spend and remaining limit from `GET /api/v1/key`.
    func refreshOpenRouterKeyInfo() {
        openRouterKeyTask?.cancel()
        guard llmOverride == nil, llm is LLMService, let key = Secrets.get(.openrouter), !key.isEmpty else {
            openRouterKeyInfo = nil
            return
        }
        openRouterKeyTask = Task { [weak self] in
            do {
                let info = try await OpenRouterBilling.fetchKeyInfo(apiKey: key)
                guard let self, !Task.isCancelled else { return }
                self.openRouterKeyInfo = info
            } catch {
                guard !Task.isCancelled else { return }
                Log.warning(.llm, "Couldn't refresh OpenRouter key usage: \(error.localizedDescription)")
            }
        }
    }

    /// (Re)starts watching the data folders; needed again after they are deleted and recreated.
    func startWatchingData() {
        dataSnapshot = Store.watchedFiles()
        dataWatcher = DataWatcher(directories: [Store.root, Store.dir("profiles"), Store.dir("sessions")]) { [weak self] in
            MainActor.assumeIsolated { self?.reloadExternalChanges() }
        }
    }

    /// Picks up profiles, projects, sessions and the active profile changed outside the app (MCP clients).
    /// The app's own writes (autosave, edits) are ignored, so a live session doesn't reload everything.
    func reloadExternalChanges() {
        let now = Store.watchedFiles()
        let changed = Store.externalChanges(from: dataSnapshot, to: now)
        dataSnapshot = now
        guard !changed.isEmpty else { return }
        let profilesDir = Store.dir("profiles").standardizedFileURL.path
        let sessionsDir = Store.dir("sessions").standardizedFileURL.path
        let settingsPath = AppSettings.fileURL.standardizedFileURL.path
        let usagePath = (UsageLog.shared?.url ?? Store.root.appendingPathComponent("usage.jsonl")).standardizedFileURL.path
        let projectsPath = ProjectContext.fileURL.standardizedFileURL.path
        if changed.contains(where: { $0.hasPrefix(profilesDir) }) { profiles.reload() }
        if changed.contains(where: { $0.hasPrefix(sessionsDir) }) { sessions.reload() }
        if changed.contains(usagePath) { costs.refreshOutside() }
        if changed.contains(projectsPath) {
            let loaded = ProjectContext.loadSaved()
            if loaded != projects {
                projects = loaded
                copilot.projectsDidChange()
            }
        }
        if changed.contains(settingsPath), let disk = Store.load(AppSettings.self, from: AppSettings.fileURL) {
            if disk.activeProfileID != settings.activeProfileID {
                suppressSettingsSave = true
                settings.activeProfileID = disk.activeProfileID
                suppressSettingsSave = false
                if let p = activeProfile { show(.info, "Active profile changed to “\(p.name)”") }
            }
        }
    }

    var llm: any LLMClient { llmOverride ?? LLMService.client(settings: settings) }
    /// Replaces the model client (tests).
    @ObservationIgnored var llmOverride: (any LLMClient)?

    func applyModelPreset(_ preset: ModelPreset) {
        preset.apply(to: &settings)
        if isRunning {
            Trace.log(TraceType.uiAction, ["action": "modelPreset", "preset": .string(preset.rawValue)])
        }
    }

    func applyCustomModels() {
        guard settings.applyCustomModels() else { return }
        if isRunning {
            Trace.log(TraceType.uiAction, ["action": "modelPreset", "preset": "custom"])
        }
    }

    func registerHotkeys() {
        HotkeyManager.shared.register(settings.activeHotkeys) { [weak self] action in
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
        case .readyAnswers: toggleReady()
        case .toggleHidden: overlayHidden.toggle()
        case .toggleClickThrough:
            clickThrough.toggle()
            show(.info, clickThrough ? "Click-through on: the overlay ignores the mouse" : "Click-through off")
        case .toggleFocusMode:
            focusMode.toggle()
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
        case .analyzeScreen: analyzeScreen(.analyze, captureMode: .full)
        case .analyzeRegion: analyzeScreen(.analyze, captureMode: .region)
        case .analyzeDesign: analyzeScreen(.design, captureMode: .full)
        case .recaptureRegion: analyzeScreen(.analyze, captureMode: .lastRegion)
        case .addScreenshot: Task { await queueScreenshot(region: false) }
        case .addRegionScreenshot: Task { await queueScreenshot(region: true) }
        case .analyzeQueue: analyzeScreen(.analyze, captureMode: .queueOnly)
        default: break
        }
    }

    /// Called after "Delete all data" so in-memory copies are dropped too.
    func dataWasReset() {
        weatherTask?.cancel()
        weatherTask = nil
        languageSwitchTask?.cancel()
        languageSwitchTask = nil
        costs.reset()
        openRouterKeyTask?.cancel()
        openRouterKeyTask = nil
        openRouterKeyInfo = nil
        clearQueuedShots()
        lastCaptureRegion = nil
        priorRounds = []
        localFacts = nil
        projects = []
        transcript.reset()
        copilot.reset(context: sessionContext)
        resetReferenceTracking()
        profiles.reload()
        sessions.reload()
        startWatchingData() // the old watches point at the deleted folders
        show(.info, "All iView data deleted")
    }

    func show(_ kind: Notice.Kind, _ text: String) {
        let level: String = switch kind { case .info: "info"; case .warning: "warning"; case .error: "error" }
        Trace.log(TraceType.notice, ["kind": .string(level), "text": .string(text)])
        if kind != .info { Log.write(kind == .error ? .error : .warning, .app, "Displayed a \(level) notice") }
        let n = Notice(kind: kind, text: text)
        notice = n
        guard kind != .error else { return } // errors stay until dismissed or replaced
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(kind == .info ? 4 : 8))
            if self.notice?.id == n.id { self.notice = nil }
        }
    }
}
