import AVFoundation
import Foundation
import Observation

/// Practice mode: an AI interviewer asks questions aloud, listens to your answers through the
/// mic, follows up when answers are thin, and the session gets a scored report at the end.
@MainActor
@Observable
final class MockInterviewer: NSObject, AVSpeechSynthesizerDelegate {
    struct Config {
        var stage: InterviewStage = .general
        var questionCount = 6
        var speak = true
        var showHints = false
    }

    @ObservationIgnored unowned let app: AppState
    private(set) var active = false
    private(set) var asked = 0
    private(set) var speaking = false
    private(set) var generating = false
    private(set) var currentQuestion = ""
    var config = Config()

    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var advanceTask: Task<Void, Never>?
    @ObservationIgnored private var lastMyText = Date()
    @ObservationIgnored private var runID = UUID()
    @ObservationIgnored private var activeUtterance: AVSpeechUtterance?

    init(app: AppState) {
        self.app = app
        super.init()
        synth.delegate = self
    }

    func start(_ config: Config) {
        guard !app.isRunning else { return } // a mock is its own session
        self.config = config
        let id = UUID()
        runID = id
        asked = 0
        currentQuestion = ""
        speaking = false
        activeUtterance = nil
        active = true
        app.startSession(mock: true)
        // Start refuses while the last session is still saving: then there's no mock either.
        guard app.isRunning else { active = false; return }
        advanceTask?.cancel()
        advanceTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, active, runID == id else { return }
            await askNext()
        }
    }

    func end() {
        runID = UUID()
        advanceTask?.cancel()
        advanceTask = nil
        synth.stopSpeaking(at: .immediate)
        speaking = false
        activeUtterance = nil
        currentQuestion = ""
        guard active else { return }
        active = false
        app.stopSession()
    }

    /// The session ended underneath the mock (a failed start, or a stop from elsewhere): stop asking.
    func sessionEnded() {
        runID = UUID()
        advanceTask?.cancel()
        advanceTask = nil
        synth.stopSpeaking(at: .immediate)
        speaking = false
        activeUtterance = nil
        currentQuestion = ""
        active = false
    }

    /// The candidate finished a turn: move on after a short pause unless they keep talking.
    func candidateFinishedTurn() {
        guard active, !speaking, !generating else { return }
        lastMyText = Date()
        let id = runID
        advanceTask?.cancel()
        advanceTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, active, runID == id, Date().timeIntervalSince(lastMyText) >= 2.9 else { return }
            await askNext()
        }
    }

    func candidateIsSpeaking() {
        lastMyText = Date()
        advanceTask?.cancel()
        advanceTask = nil
    }

    func repeatQuestion() { say(currentQuestion) }

    func skip() {
        guard active else { return }
        advanceTask?.cancel()
        synth.stopSpeaking(at: .immediate)
        speaking = false
        activeUtterance = nil
        let id = runID
        advanceTask = Task {
            guard !Task.isCancelled, active, runID == id else { return }
            await askNext()
        }
    }

    private func askNext() async {
        guard active, !generating else { return }
        let id = runID
        if asked >= config.questionCount {
            let closing = "That's all my questions. Thanks for your time today. Your report will be ready in Session History."
            currentQuestion = closing
            _ = app.transcript.addManual(closing, speaker: .interviewer)
            say(closing)
            try? await Task.sleep(for: .seconds(config.speak ? 6 : 1))
            guard !Task.isCancelled, active, runID == id else { return }
            end()
            return
        }
        generating = true
        defer { generating = false }
        let p = app.activeProfile
        let system = Self.systemPrompt(stage: config.stage, profile: p)
        let convo = app.transcript.formatted(maxChars: 8_000, includeInterim: false)
        let user = asked == 0
            ? Self.openingRequest
            : "Conversation so far:\n\(convo)\n\nThis is question \(asked + 1) of \(config.questionCount). Ask your next question."
        do {
            let q = try await app.llm.complete(.main, LLMRequest(system: system, messages: [.user(user)], maxTokens: 600, effort: .low), purpose: .mock)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !Task.isCancelled, active, runID == id, !q.isEmpty else { return }
            asked += 1
            currentQuestion = q
            let u = app.transcript.addManual(q, speaker: .interviewer)
            if config.showHints { app.copilot.startAnswer(question: u.text, mode: Self.mode(for: config.stage), isFollowUp: false) }
            say(q)
        } catch {
            guard active, runID == id else { return }
            app.show(.error, "Mock interviewer failed: \(error.localizedDescription)")
        }
    }

    nonisolated static let interviewerInstructions = """
    Ask exactly one question per turn, in natural spoken language, as you would say it on a video call. \
    Mix question types appropriate to the stage and the job description; probe with a follow-up when the candidate's last answer was vague, \
    missing a result, or made a claim worth testing, otherwise move to a new topic. For coding or system design stages, state the problem clearly with any constraints. \
    Output only the words you say, no labels.
    """

    nonisolated static let openingRequest = "Open the interview with a one-sentence friendly greeting and your first question."

    nonisolated static func systemPrompt(stage: InterviewStage, profile p: Profile?) -> String {
        let role = p.map { " for a \($0.targetRole.isEmpty ? "role" : $0.targetRole) position\($0.company.isEmpty ? "" : " at \($0.company)")" } ?? ""
        return """
        You are a realistic, professional interviewer conducting a \(stage.label) interview\(role). \(interviewerInstructions)

        \(p?.brief(maxResumeChars: 8_000, maxJDChars: 6_000) ?? "")
        """
    }

    private func say(_ text: String) {
        guard config.speak, !text.isEmpty else { return }
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: app.settings.language)
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
        activeUtterance = u
        speaking = true
        synth.speak(u)
    }

    static func mode(for stage: InterviewStage) -> InterviewMode {
        switch stage {
        case .screening: .screening
        case .hiringManager: .motivation
        case .behavioral: .behavioral
        case .technical: .technical
        case .coding: .coding
        case .systemDesign: .systemDesign
        case .onsite, .general: .general
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.activeUtterance === utterance else { return }
            self.activeUtterance = nil
            self.speaking = false
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.activeUtterance === utterance else { return }
            self.activeUtterance = nil
            self.speaking = false
        }
    }
}
