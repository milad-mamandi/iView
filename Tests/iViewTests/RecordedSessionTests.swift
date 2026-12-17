import Testing
import Foundation
@testable import iView

/// The one rule that joins a saved record with its trace.
struct RecordedSessionTests {
    func session() -> (TraceBuilder, flag: SessionFlag, cutOff: UUID) {
        var b = TraceBuilder()
        b.utterance(.interviewer, "Design a cache", from: 1.25, to: 3.5)
        let a = UUID()
        b.add(TraceType.answerStart, at: 4.5, answer: a, ["kind": "answer", "mode": "systemDesign", "question": "Design a cache",
                                                          "tier": "deep", "model": "main-model"])
        let full = b.blob("Start with the read path.")
        b.add(TraceType.answerDone, at: 7, answer: a, ["full": full])
        let cutOff = UUID()
        b.add(TraceType.answerStart, at: 9, answer: cutOff, ["kind": "answer", "question": "And the eviction policy?"])
        b.add(TraceType.answerCancelled, at: 9.2, answer: cutOff, ["supersededBy": .id(UUID())])
        let flag = SessionFlag(at: b.at(6), source: .hotkey, category: .weakAnswer, answerID: a)
        b.add(TraceType.flag, at: 6, flag.traceData)
        return (b, flag, cutOff)
    }

    @Test func aFinishedRecordKeepsItsReviewAndTakesContentFromTheTrace() {
        let (b, flag, cutOff) = session()
        var saved = RecordedSession(record: nil, timeline: b.timeline).record
        saved.endReason = .completed
        saved.profileName = "Right job" // switched mid-session; the trace's start says "P"
        saved.flags.removeAll { $0.id == flag.id } // deleted in review
        saved.utterances = saved.utterances.map { var u = $0; u.start = u.start.addingTimeInterval(-0.25); return u } // whole seconds

        let s = RecordedSession(record: saved, timeline: b.timeline)
        #expect(s.record.profileName == "Right job")
        #expect(s.flags.isEmpty) // a deletion in review stays deleted
        #expect(s.utterances.first?.start == b.at(1.25)) // millisecond times from the trace
        #expect(s.answers.map(\.tier) == [.deep, nil] && s.answers.first?.model == "main-model")
        #expect(s.answers.contains { $0.id == cutOff } && !s.record.answers.contains { $0.id == cutOff })
        // The debrief and replay read the same flags.
        #expect(DebriefModel(s).items.allSatisfy { if case .flag = $0.kind { false } else { true } })
        #expect(Replayer.answerCases(s, flaggedOnly: true).isEmpty)
    }

    @Test func anUnfinishedRecordTakesTheTracesFlagsAndStart() {
        let (b, flag, _) = session()
        var stale = SessionRecord(startedAt: b.start, endedAt: b.start, profileID: nil, profileName: "Old", role: "", company: "",
                                  language: "de", utterances: [], answers: [], ledger: [])
        stale.id = b.id
        stale.endReason = nil // still running when the app quit
        let s = RecordedSession(record: stale, timeline: b.timeline)
        #expect(s.record.profileName == "P" && s.record.language == "en-US")
        #expect(s.flags.map(\.id) == [flag.id])
        #expect(s.utterances.count == 1 && s.record.answers.count == 1)
        #expect(RecordedSession(record: nil, timeline: b.timeline).flags.map(\.id) == [flag.id])
    }

    @Test func replaySeesTheConversationAsLiveDid() {
        var b = TraceBuilder()
        let me = UUID(), q = UUID()
        b.utterance(.interviewer, "Tell me about your last role", from: 1, to: 3)
        b.add(TraceType.sttFinal, at: 5, ["utterance": .id(me), "speaker": .string(Speaker.me.traceName), "text": "Sure, so"])
        b.utterance(.interviewer, "How big was the team?", from: 6, to: 7, id: q)
        b.add(TraceType.sttFinal, at: 9, ["utterance": .id(me), "speaker": .string(Speaker.me.traceName), "text": "I led five people"])
        let s = RecordedSession(record: nil, timeline: b.timeline)
        // At the second question you had said only "Sure, so": the rest came later.
        let asked = s.utterances(asOf: b.at(7)).first { $0.id == me }
        #expect(asked?.text == "Sure, so")
        let c = Replayer.detectionCases(s).first { $0.utterance.id == q }
        #expect(c?.input.transcript.contains("Sure, so") == true && c?.input.transcript.contains("five people") == false)
    }

    @Test func anEarlyAnswerCountsAsAnswered() {
        var b = TraceBuilder()
        b.utterance(.interviewer, "We have a lot going on with payments and traffic, so how would you scale the read path?", from: 1, to: 20)
        _ = b.answer(at: 7, question: "How would you scale the read path?", trigger: "early") // 13 s before the turn ended
        #expect(!SignalDetector.flags(in: b.timeline).contains { $0.signal == "unansweredQuestion" })
    }

    @Test func answersOnlyTheRecordHasAreKept() {
        var b = TraceBuilder()
        b.utterance(.interviewer, "Hi", from: 1, to: 2)
        var saved = RecordedSession(record: nil, timeline: b.timeline).record
        saved.endReason = .completed
        saved.answers = [CopilotAnswer(kind: .answer, question: "From before tracing", mode: .general)]
        saved.answers[0].full = "text"
        #expect(RecordedSession(record: saved, timeline: b.timeline).answers.map(\.question) == ["From before tracing"])
    }

    @Test func timelineEndPrefersSessionStopAndFinishedRecordKeepsEndedAt() {
        var b = TraceBuilder()
        b.add(TraceType.sessionStop, at: 10)
        b.add(TraceType.notice, at: 50, ["kind": "info", "text": "post-stop flush"])
        let tl = b.timeline
        #expect(tl.end == b.at(10))

        var saved = SessionRecord(id: b.id, startedAt: b.at(0), endedAt: b.at(10), profileName: "P", role: "", company: "", language: "en-US", utterances: [], answers: [], ledger: [])
        saved.endReason = .completed
        let recorded = RecordedSession(record: saved, timeline: tl)
        #expect(recorded.record.endedAt == b.at(10))
    }

    @Test func sessionRecordTolerantDecodingPreservesValidEntriesAndEndReason() throws {
        let ts = "2026-12-09T00:00:00Z"
        let json = """
        {
          "id": "\(UUID().uuidString)",
          "startedAt": "\(ts)",
          "endedAt": "\(ts)",
          "endReason": "futureReason",
          "utterances": [{"speaker":"me","text":"hi"}, "corrupt"],
          "flags": [{"at":"\(ts)","note":"ok"}, {"bad":1}]
        }
        """
        let decoded = try Store.decoder.decode(SessionRecord.self, from: Data(json.utf8))
        #expect(decoded.endReason == .completed)
        #expect(decoded.utterances.count == 1 && decoded.utterances[0].text == "hi")
        #expect(decoded.flags.count == 1 && decoded.flags[0].note == "ok")

        let runningJSON = #"{"id":"\#(UUID().uuidString)","startedAt":"\#(ts)","endReason":null}"#
        let running = try Store.decoder.decode(SessionRecord.self, from: Data(runningJSON.utf8))
        #expect(running.endReason == nil)
    }

    @Test func signalDetectorFlagsEarlySupersedeAndFormatsSubMinuteSilence() {
        var b = TraceBuilder()
        let first = b.answer(at: 5, question: "Q1?", trigger: "early")
        let next = UUID()
        b.add(TraceType.answerCancelled, at: 8, answer: first, ["supersededBy": .id(next)])
        b.utterance(.interviewer, "Turn 1", from: 15, to: 16)
        b.add(TraceType.audioSilent, at: 50, ["speaker": "me", "state": "silent", "since": .string(Tracer.formatTimestamp(b.at(10)))])
        b.add(TraceType.audioSilent, at: 50, ["speaker": "me", "state": "resumed"])
        var th = SignalDetector.Thresholds()
        th.silentSeconds = 30
        th.silentOtherTurns = 1
        let flags = SignalDetector.flags(in: b.timeline, thresholds: th)
        #expect(flags.contains { $0.signal == "supersededQuickly" && $0.answerID == first })
        #expect(flags.contains { $0.signal == "silentChannel" && $0.note.contains("40 s") })
    }

    @Test func mergeBackfillsAnswerContentFromSavedRecordWhenTraceTruncated() {
        var savedAns = CopilotAnswer(kind: .answer, question: "Tell me about yourself", mode: .general)
        savedAns.instant = "Saved instant line"
        savedAns.full = "Saved full script"
        savedAns.status = .done

        var b = TraceBuilder()
        b.add(TraceType.answerStart, at: 4, answer: savedAns.id, ["kind": "answer", "question": "Tell me about yourself"])

        var saved = SessionRecord(
            startedAt: b.start, endedAt: b.at(10), profileID: nil, profileName: "P",
            role: "", company: "", language: "en-US", utterances: [], answers: [savedAns], ledger: []
        )
        saved.id = b.id
        saved.endReason = .completed

        let s = RecordedSession(record: saved, timeline: b.timeline)
        #expect(s.answers.count == 1)
        #expect(s.answers.first?.instant == "Saved instant line")
        #expect(s.answers.first?.full == "Saved full script")
        #expect(s.answers.first?.status == .done)
    }

    @Test func signalDetectorKeepsDistinctSignalsInSameCategoryAndSkipsRhetoricalTags() {
        var b = TraceBuilder()
        let a = UUID()
        let uTag = UUID()

        // Same-category audio signals 1s apart must both be preserved.
        b.add(TraceType.sttEngine, at: 2, ["state": "lost", "engine": "Deepgram", "error": "timeout"])
        b.add(TraceType.sttEngine, at: 3, ["state": "fallback", "from": "Deepgram", "engine": "Apple Speech", "error": "timeout"])

        // Same-category latency signals for instant + full on the same answer must both be preserved.
        b.add(TraceType.answerStart, at: 10, answer: a, ["kind": "answer", "question": "Explain MVCC", "trigger": "turnEnd"])
        b.add(TraceType.llmCall, at: 10, answer: a, ["call": "c-inst", "purpose": "instant", "provider": "anthropic", "model": "claude-haiku-5-5", "effort": "low"])
        b.add(TraceType.llmFirst, at: 13, answer: a, ["call": "c-inst", "ttftMs": 3000])
        b.add(TraceType.llmDone, at: 13.5, answer: a, ["call": "c-inst"])
        b.add(TraceType.llmCall, at: 10, answer: a, ["call": "c-full", "purpose": "full", "provider": "anthropic", "model": "claude-sonnet-5-5", "effort": "low"])
        b.add(TraceType.llmFirst, at: 15, answer: a, ["call": "c-full", "ttftMs": 5000])
        b.add(TraceType.llmDone, at: 16, answer: a, ["call": "c-full"])

        // Rhetorical tag skipped by prefilter should not trigger unansweredQuestion.
        b.add(TraceType.sttTurnEnd, at: 25, ["utterance": .id(uTag), "speaker": "interviewer", "text": "Right?"])

        // Failed detection followed by Answer now must emit detectFailed, not bogus answerNowNoDetection.
        b.add(TraceType.detectError, at: 40, ["error": "rate limit"])
        b.add(TraceType.uiAction, at: 42, ["action": "answerNow"])

        let flags = SignalDetector.flags(in: b.timeline)
        #expect(flags.contains { $0.signal == "sttLost" })
        #expect(flags.contains { $0.signal == "sttFallback" })
        #expect(flags.contains { $0.signal == "slowInstant" && $0.answerID == a })
        #expect(flags.contains { $0.signal == "slowAnswer" && $0.answerID == a })
        #expect(!flags.contains { $0.signal == "unansweredQuestion" && $0.utteranceID == uTag })
        #expect(flags.contains { $0.signal == "detectFailed" })
        #expect(!flags.contains { $0.signal == "answerNowNoDetection" })
    }
}
