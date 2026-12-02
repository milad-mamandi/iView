import Testing
import Foundation
@testable import iView

struct TurnJoinTests {
    @Test(arguments: [
        "So if you had to add a fourth processor to it,", "And what was the", "Tell me about your", "So, um",
        "Okay, so...", "The trade-off being —", "What would you do if", "We use Kafka and",
    ])
    func unfinished(_ text: String) {
        #expect(TurnJoin.looksUnfinished(text))
    }

    @Test(arguments: [
        "What would you look at first?", "That's the role.", "Great!", "Tell me about Kafka", "", "We use Kafka.",
        "What do you think, and why?",
    ])
    func finished(_ text: String) {
        #expect(!TurnJoin.looksUnfinished(text))
    }

    @Test func continuesWaitsLongerOnlyForUnfinishedTurns() {
        #expect(TurnJoin.continues("That's the role.", after: 1.0, turnGap: 1.2))
        #expect(!TurnJoin.continues("That's the role.", after: 1.5, turnGap: 1.2))
        #expect(TurnJoin.continues("And what was the", after: 2.4, turnGap: 1.2))
        #expect(!TurnJoin.continues("And what was the", after: 2.6, turnGap: 1.2))
    }
}

@MainActor
@Suite struct TranscriptHoldTests {
    func transcript(wait: TimeInterval) -> (Transcript, Recorder<String>) {
        let t = Transcript()
        t.joinWait = wait
        let ended = Recorder<String>()
        t.onTurnEnd = { ended.add($0.text) }
        return (t, ended)
    }

    @Test func aTurnCutMidSentenceWaitsForTheRest() async throws {
        let (t, ended) = transcript(wait: 0.3)
        t.apply(.final("So if you had to add a fourth processor to it,"), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        #expect(ended.all.isEmpty && t.openUtterance(of: .interviewer) != nil)
        t.apply(.interim("what would"), from: .interviewer)   // the interviewer goes on
        try await Task.sleep(for: .milliseconds(400))          // past the wait: the turn is still open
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

    @Test func resetDropsAHeldTurn() async throws {
        let (t, ended) = transcript(wait: 0.05)
        t.apply(.final("Tell me about your"), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        t.reset()
        try await Task.sleep(for: .milliseconds(150))
        #expect(ended.all.isEmpty)
    }
}
