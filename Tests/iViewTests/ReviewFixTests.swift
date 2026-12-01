import Testing
import Foundation
@testable import iView

extension DataFolderTests {
@MainActor
@Suite struct ReviewFixTests {
    @Test func startWaitsUntilTheStoppedSessionIsSaved() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .zero)
        app.transcriber.audioEnabled = false
        app.startSession()
        try await waitUntil { app.transcriber.running }
        let first = try #require(app.currentSessionID)
        app.stopSession()
        app.startSession() // pressed again before the stop finished
        #expect(!app.isRunning)
        try await waitUntil { !app.stopping }
        #expect(app.currentSessionID == nil)
        #expect(app.sessions.session(first)?.endReason == .completed)
        #expect(TraceTimeline.load(first).stopped)
    }

    @Test func ownWritesAreNotExternalChanges() throws {
        useFreshDataDir()
        let store = SessionStore()
        let before = Store.watchedFiles()
        let r = SessionRecord(startedAt: Date(), endedAt: Date(), profileID: nil, profileName: "P", role: "", company: "",
                              language: "en-US", utterances: [], answers: [], ledger: [])
        store.save(r) // this process: ignored
        let afterOwn = Store.watchedFiles()
        #expect(Store.externalChanges(from: before, to: afterOwn).isEmpty)
        // Another process (MCP) writes a profile.
        let other = Store.dir("profiles").appendingPathComponent("\(UUID().uuidString).json")
        try Data(#"{"name":"From Claude"}"#.utf8).write(to: other)
        let changed = Store.externalChanges(from: afterOwn, to: Store.watchedFiles())
        #expect(changed == [other.standardizedFileURL.path])
    }

    @Test func recoveryLeavesFinishedSessionsAlone() {
        useFreshDataDir()
        let store = SessionStore()
        let t = Tracer(sessionID: UUID())
        t.log(TraceType.sessionStart) // trace without a stop…
        t.close()
        var r = SessionRecord(startedAt: Date(), endedAt: Date(), profileID: nil, profileName: "P", role: "", company: "",
                              language: "en-US", utterances: [], answers: [], ledger: [])
        r.id = t.sessionID
        store.save(r) // …but its record is finished, so the trace isn't parsed or touched
        #expect(SessionRecovery.run(sessions: store) == 0)
        #expect(!TraceTimeline.load(t.sessionID).stopped)
    }
}
}

struct CutOffAnswerTests {
    @Test func cutOffAnswersStayCancelledAndAreNotReplayed() {
        var b = TraceBuilder()
        b.utterance(.interviewer, "Tell me about a conflict?", from: 1, to: 3)
        let a = UUID()
        b.add(TraceType.answerStart, at: 4, answer: a, ["kind": "answer", "mode": "behavioral", "question": "Conflict", "trigger": "auto"])
        let partial = b.blob("At Acme I")
        b.add(TraceType.answerCancelled, at: 5, answer: a, ["supersededBy": .id(UUID()), "chars": 9, "full": partial])
        let tl = b.timeline
        #expect(tl.answers.first?.status == .cancelled)
        let record = RecordedSession(record: nil, timeline: tl).record
        #expect(record.answers.first?.status == .cancelled)
        #expect(Replayer.answerCases(RecordedSession(record: record, timeline: tl), flaggedOnly: false).isEmpty)
        #expect(LedgerBuilder.ledger(before: Date.distantFuture, answers: [{
            var x = CopilotAnswer(kind: .answer, question: "q", mode: .behavioral); x.full = "I ⟦led ten people⟧."; x.status = .cancelled; return x
        }()], profile: nil).isEmpty)
        #expect(record.markdown().contains("cut off by the next question"))
    }

    @Test func formerlyInlinePromptsAreRegistered() {
        for name in ["detector.answerNow", "report.output", "qa.output", "judge.compare", "judge.grade"] {
            #expect(PromptRegistry.text(name) != nil, "\(name)")
        }
    }
}
