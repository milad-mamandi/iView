import Foundation

/// What the copilot needs from the app around it, and nothing more. `AppState` is the live adapter;
/// tests drive the copilot through a small host of their own.
@MainActor
protocol CopilotHost: AnyObject {
    /// The settings in effect (the current session's overrides applied).
    var copilotSettings: AppSettings { get }
    var llm: any LLMClient { get }
    var transcript: Transcript { get }
    /// What answers are tailored to right now.
    var sessionContext: SessionContext { get }
    func show(_ kind: NoticeKind, _ text: String)
    /// A new answer is about to take over the panel.
    func answerWillShow()
}

/// What answers are tailored to: the active profile, and where the candidate is right now.
struct SessionContext {
    var profile: Profile?
    var localFacts: LocalFacts?

    /// The profile's ready answers plus the live location, time and weather ones.
    var readyAnswers: [ReadyAnswer] {
        (profile?.readyAnswers ?? []) + (localFacts.map { ReadyAnswers.live($0) } ?? [])
    }
}

extension AppState: CopilotHost {
    var copilotSettings: AppSettings { effectiveSettings }
    var sessionContext: SessionContext {
        var profile = activeProfile
        profile?.priorRounds = priorRounds.isEmpty ? nil : priorRounds
        return SessionContext(profile: profile, localFacts: localFacts)
    }
    func answerWillShow() { showReady = false }
}
