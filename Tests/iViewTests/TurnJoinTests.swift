import Testing
import Foundation
@testable import iView

struct TurnJoinTests {
    @Test(arguments: [
        "So if you had to add a fourth processor to it,", "And what was the", "Tell me about your", "So, um",
        "Okay, so...", "The trade-off being —", "What would you do if", "We use Kafka and",
        "Who was deciding", "Finally, have you had a need to make", "We talked about transactions, so how do you use", "It was twenty", "Tell me about Kafka",
        "So we route it to the.", "You can pick Postgres or.", // a streaming piece ended with a period at a pause
    ])
    func unfinished(_ text: String) {
        #expect(TurnJoin.looksUnfinished(text))
    }

    @Test(arguments: [
        "What would you look at first?", "That's the role.", "Great!", "okay great", "got it", "谢谢。", "为什么？", "ماذا؟", "", "We use Kafka.",
        "What do you think, and why?", "That's what I'm talking about.", "Where are you from.",
        #"He asked "Who are you?""#,
    ])
    func finished(_ text: String) {
        #expect(!TurnJoin.looksUnfinished(text))
    }

    @Test func continuesWaitsLongerOnlyForUnfinishedTurns() {
        #expect(TurnJoin.continues("That's the role.", from: .interviewer, after: 1.0, turnGap: 1.2))
        #expect(!TurnJoin.continues("That's the role.", from: .interviewer, after: 1.5, turnGap: 1.2))
        #expect(TurnJoin.continues("And what was the", from: .interviewer, after: 2.4, turnGap: 1.2))
        #expect(!TurnJoin.continues("And what was the", from: .interviewer, after: 2.6, turnGap: 1.2))
        #expect(!TurnJoin.continues("And what was the", from: .me, after: 1.5, turnGap: 1.2)) // the candidate never waits
        #expect(TurnJoin.wait(after: "And what was the", from: .interviewer) == TurnJoin.extraWait)
        #expect(TurnJoin.wait(after: "What was it?", from: .interviewer) == 0)
    }
}

extension DataFolderTests {
/// Held turns trace through `Trace.current`, so these stay in the serialized suite.
@MainActor
@Suite struct TranscriptHoldTests {
    func transcript(wait: TimeInterval) -> (Transcript, Recorder<String>) {
        useFreshDataDir()
        let t = Transcript()
        t.joinWait = wait
        let ended = Recorder<String>()
        t.onTurnEnd = { ended.add($0.text) }
        return (t, ended)
    }

    @Test func aTurnCutMidSentenceWaitsForTheRest() async throws {
        let (t, ended) = transcript(wait: 0.15)
        t.apply(.final("So if you had to add a fourth processor to it,"), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        #expect(ended.all.isEmpty && t.openUtterance(of: .interviewer) != nil)
        try await Task.sleep(for: .milliseconds(100))
        t.apply(.interim("what would"), from: .interviewer)   // the interviewer goes on: the wait starts over
        try await Task.sleep(for: .milliseconds(100))          // past the first wait: the turn is still open
        #expect(ended.all.isEmpty)
        t.apply(.final("what would you look at first?"), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        #expect(ended.all == ["So if you had to add a fourth processor to it, what would you look at first?"])
        #expect(t.utterances.count == 1)
    }

    @Test func aHeldTurnEndsWhenNothingMoreIsSaid() async throws {
        let (t, ended) = transcript(wait: 0.05)
        t.apply(.final("And what about the"), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        #expect(ended.all.isEmpty)
        try await waitUntil { !ended.all.isEmpty }
        #expect(ended.all == ["And what about the"])
        t.apply(.final("Next question."), from: .interviewer)  // a new turn, not the held one
        #expect(t.utterances.count == 2)
    }

    @Test func finishedTurnsAndTheCandidateNeverWait() {
        let (t, ended) = transcript(wait: 5)
        t.apply(.final("What would you look at first?"), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        t.apply(.final("I would start with the,"), from: .me)
        t.apply(.utteranceEnd, from: .me)
        #expect(ended.all == ["What would you look at first?", "I would start with the,"])
    }

    @Test func speechThatNeverBecomesFinalStillEndsTheTurn() async throws {
        let (t, ended) = transcript(wait: 0.05)
        t.apply(.final("Tell me about your"), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        t.apply(.interim("um the"), from: .interviewer)  // no final and no turn end ever follow
        try await waitUntil { !ended.all.isEmpty }
        #expect(ended.all == ["Tell me about your um the"])
    }

    @Test func endingTheSessionEndsHeldTurnsAtOnce() {
        let (t, ended) = transcript(wait: 60)
        t.apply(.final("And what about the"), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        t.endHeldTurns()
        #expect(ended.all == ["And what about the"])
        t.endHeldTurns() // nothing held any more
        #expect(ended.all.count == 1)
    }

    @Test func resetDropsAHeldTurn() async throws {
        let (t, ended) = transcript(wait: 0.05)
        t.apply(.final("Tell me about your"), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        t.reset()
        try await Task.sleep(for: .milliseconds(150))
        #expect(ended.all.isEmpty)
    }
}
}
