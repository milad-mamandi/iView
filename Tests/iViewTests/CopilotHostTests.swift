import Testing
import Foundation
@testable import iView

/// The second adapter of `CopilotHost`: just what the copilot needs, no app, stores or audio.
@MainActor
final class TestHost: CopilotHost {
    var copilotSettings = AppSettings()
    var llm: any LLMClient = FakeLLM(delay: .zero)
    let transcript = Transcript()
    var sessionContext = SessionContext()
    var notices: [String] = []
    var answersShown = 0

    func show(_ kind: NoticeKind, _ text: String) { notices.append(text) }
    func answerWillShow() { answersShown += 1 }

    /// A copilot wired to this host, listening to its transcript.
    func copilot() -> Copilot {
        let c = Copilot(host: self)
        c.reset(context: sessionContext)
        transcript.onTurnEnd = { [weak c] u in if u.speaker == .interviewer { c?.onInterviewerTurn(u) } }
        return c
    }

    func interviewer(_ text: String) {
        transcript.apply(.final(text), from: .interviewer)
        transcript.apply(.utteranceEnd, from: .interviewer)
    }
}

extension DataFolderTests {
/// Copilot behaviour through its host port. (These stay in the serialized suite only because the
/// copilot traces to the process-wide `Trace.current`.)
@MainActor
@Suite struct CopilotHostTests {
    init() {
        useFreshDataDir()
        Trace.current = nil // no session open: nothing an earlier test left behind
    }

    @Test func answersAClearQuestionAndSkipsChatter() async throws {
        let host = TestHost()
        let copilot = host.copilot()
        host.interviewer("Tell me about a time you led a project?")
        try await waitUntil { copilot.answers.first?.status == .done }
        #expect(host.answersShown == 1 && copilot.answers[0].tier == .balanced)
        host.interviewer("okay great")
        try await Task.sleep(for: .milliseconds(50))
        #expect(copilot.answers.count == 1 && !copilot.detecting)
    }

    @Test func autoAnswerOffAndAnswerNowFallback() async throws {
        let host = TestHost()
        host.copilotSettings.autoAnswer = false
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            req.system == QuestionDetector.systemPrompt ? "not json" : FakeLLM.defaultResponse(role, req)
        })
        let copilot = host.copilot()
        host.interviewer("How would you design a rate limiter?")
        try await Task.sleep(for: .milliseconds(50))
        #expect(copilot.answers.isEmpty)
        copilot.answerNow() // the model fails: the turn is answered as said
        try await waitUntil { copilot.answers.first?.status == .done }
        #expect(copilot.answers[0].question == "How would you design a rate limiter?")
        #expect(host.notices.contains { $0.hasPrefix("Question detection failed") })
    }

    @Test func answersFollowTheContextTheHostGives() async throws {
        let host = TestHost()
        var p = Profile(); p.name = "Acme"; p.readyAnswers = [ReadyAnswer(phase: .background, prompt: "Why Acme?", answer: "Because of the mission.")]
        host.sessionContext = SessionContext(profile: p)
        let copilot = host.copilot()
        copilot.startAnswer(question: "Why Acme?", mode: .motivation, isFollowUp: false)
        try await waitUntil { copilot.answers.first?.status == .done }
        #expect(copilot.answers[0].instant == "Because of the mission.") // the ready answer is the first line
    }
}
}
