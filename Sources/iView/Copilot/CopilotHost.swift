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
    var projects: [ProjectContext] = []

    /// Live local facts (with weather) during a session, or place and time zone derived directly from the profile.
    var effectiveLocalFacts: LocalFacts? {
        localFacts ?? profile.flatMap(LocalFacts.forProfile)
    }

    /// The profile's prepared self-introduction entry (from Ready Answers or Prep Pack), or `nil` when none is prepared yet.
    var preparedIntroductionEntry: (title: String, body: String)? {
        let prepared = profile?.readyAnswers.filter {
            $0.phase == .introduction && !$0.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? []
        if let answer = ReadyAnswers.match("Tell me about yourself", in: prepared) {
            let title = answer.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            return (title.isEmpty ? "Tell me about yourself" : title, answer.answer.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let pitch = profile?.prep?.pitch.trimmingCharacters(in: .whitespacesAndNewlines), !pitch.isEmpty {
            return ("Tell me about yourself", pitch)
        }
        if let first = prepared.first {
            let title = first.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            return (title.isEmpty ? "Introduction" : title, first.answer.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    var preparedIntroduction: String? { preparedIntroductionEntry?.body }

    var hasPreparedIntroduction: Bool { preparedIntroductionEntry != nil }

    var introduction: String {
        if let prepared = preparedIntroduction { return prepared }
        let name = profile?.candidateName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let role = profile?.targetRole.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hello = name.isEmpty ? "It's good to meet you." : "Hi, I'm \(name)."
        let topic = role.isEmpty ? "the role" : "the \(role) role"
        return "\(hello) Thanks for taking the time today. I'm looking forward to talking about \(topic) and sharing a bit about my background."
    }

    /// The primary introduction split into non-empty paragraphs so each paragraph tracks and dims as it's read.
    var introductionParagraphs: [String] {
        let parts = introduction
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? [introduction] : parts
    }

    var alternateIntroductions: [ReadyAnswer] {
        let primary = introduction
        return (profile?.readyAnswers ?? []).filter {
            let trimmed = $0.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            return $0.phase == .introduction && !trimmed.isEmpty && trimmed != primary
        }
    }

    /// The profile's ready answers plus the live location, time and weather ones.
    var readyAnswers: [ReadyAnswer] {
        (profile?.readyAnswers ?? []) + (effectiveLocalFacts.map { ReadyAnswers.live($0) } ?? [])
    }
}

extension AppState: CopilotHost {
    var copilotSettings: AppSettings { effectiveSettings }
    var sessionContext: SessionContext {
        var profile = activeProfile
        profile?.priorRounds = priorRounds.isEmpty ? nil : priorRounds
        return SessionContext(profile: profile, localFacts: localFacts, projects: projects)
    }
    func answerWillShow() { overlayPage = .answer }
}
