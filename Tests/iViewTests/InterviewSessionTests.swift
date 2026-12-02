import Testing
import Foundation
@testable import iView

/// Collects what a fake model receives (its responder runs off the main actor).
final class Recorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    var all: [T] { lock.withLock { items } }
    func add(_ item: T) { lock.withLock { items.append(item) } }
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
}
}
