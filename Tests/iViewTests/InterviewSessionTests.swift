import Testing
import Foundation
@testable import iView

/// Counts calls a fake model receives (its responder runs off the main actor).
final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

extension DataFolderTests {
@MainActor
@Suite struct InterviewSessionTests {
    @Test func aCompletedSessionIsSavedOnceWithItsFlags() throws {
        useFreshDataDir()
        let store = SessionStore()
        let u = Utterance(speaker: .interviewer, text: "Why us?", start: Date(), end: Date())
        let s = InterviewSession(recordAudio: false, sessions: store, transcriber: nil) { .init(utterances: [u]) }
        #expect(Trace.current != nil && store.session(s.id)?.inProgress == true)
        s.flag(source: .hotkey, category: .missedQuestion, note: "", answerID: nil, utteranceID: u.id)
        #expect(s.pendingFlag != nil)

        let r = try #require(s.finish(.completed))
        #expect(r.endReason == .completed && r.flags.contains { $0.source == .hotkey } && r.utterances == [u])
        #expect(store.session(s.id)?.inProgress == false && s.pendingFlag == nil)
        #expect(Trace.current == nil && TraceTimeline.load(s.id).stopped)
        // Finishing again, or flagging afterwards, does nothing.
        #expect(s.finish(.completed) == nil)
        s.flag(source: .hotkey, category: nil, note: "", answerID: nil, utteranceID: nil)
        #expect(s.flags.count == 1)
    }

    @Test func aFailedStartLeavesNothingBehind() {
        useFreshDataDir()
        let store = SessionStore()
        let s = InterviewSession(recordAudio: false, sessions: store, transcriber: nil) { .init() }
        #expect(store.session(s.id) != nil)
        #expect(s.finish(.startFailed("Microphone access denied")) == nil)
        #expect(store.session(s.id) == nil && Trace.current == nil)
        #expect(TraceTimeline.load(s.id).events.isEmpty) // the trace goes with the record
    }

    @Test func aMockThatFailsToStartRestoresNothingBecauseItChangedNothing() async throws {
        useFreshDataDir()
        let app = AppState()
        let mockQuestions = CallCounter()
        app.llmOverride = FakeLLM(delay: .zero, responder: { role, req in
            if req.messages.last?.text == MockInterviewer.openingRequest { mockQuestions.add() }
            return FakeLLM.defaultResponse(role, req)
        })
        app.transcriber.audioEnabled = false
        #expect(app.settings.autoAnswer)

        app.mock.start(.init(speak: false))
        #expect(app.isMockSession && app.mock.active)
        #expect(!app.effectiveSettings.autoAnswer && AppSettings.load().autoAnswer) // off for the mock only, never saved

        // What startSession does when the transcriber can't start (e.g. microphone denied).
        await app.transcriber.stop()
        app.isRunning = false
        app.endSession(.startFailed("Microphone access denied"))

        #expect(!app.mock.active && app.session == nil && app.effectiveSettings.autoAnswer && AppSettings.load().autoAnswer)
        try await Task.sleep(for: .seconds(1.8))
        #expect(mockQuestions.value == 0) // the queued first question never goes out
    }
}
}
