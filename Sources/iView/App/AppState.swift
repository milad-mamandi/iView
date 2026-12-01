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

    var activeProfile: Profile? { profiles.profile(settings.activeProfileID) }
    private(set) var copilot: Copilot!

    init() {
        settings = AppSettings.load()
        transcriber = LiveTranscriber(transcript: transcript)
        copilot = Copilot(app: self)
        transcriber.onNotice = { [weak self] kind, text in self?.show(kind, text) }
        transcript.onTurnEnd = { [weak self] u in
            if u.speaker == .interviewer { self?.copilot.onInterviewerTurn(u) }
        }
        transcript.onText = { [weak self] speaker, text, interim in
            if speaker == .me { self?.copilot.heard(text, interim: interim) }
        }
    }

    var llm: LLMService { LLMService(settings: settings) }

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

    /// Hook for saving the session (added with the history milestone).
    func sessionDidStop() {}

    /// Called after "Delete all data" so in-memory copies are dropped too.
    func dataWasReset() {
        profiles.reload()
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
