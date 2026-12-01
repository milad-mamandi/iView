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

    init() {
        settings = AppSettings.load()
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
        isRunning = true
        sessionStart = Date()
    }

    func stopSession() {
        isRunning = false
    }

    /// Called after "Delete all data" so in-memory copies are dropped too.
    func dataWasReset() {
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
