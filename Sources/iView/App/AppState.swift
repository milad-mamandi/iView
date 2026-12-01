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

    init() {
        settings = AppSettings.load()
        transcriber = LiveTranscriber(transcript: transcript)
        transcriber.onNotice = { [weak self] kind, text in self?.show(kind, text) }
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

    /// Overridden by later milestones (answering, screen analysis, history navigation).
    func handleCopilotAction(_ action: HotkeyAction) {}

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

    /// Hooks for later milestones (copilot reset, saving the session).
    func sessionWillStart() {}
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
