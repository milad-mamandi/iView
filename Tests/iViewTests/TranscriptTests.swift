import Testing
import Foundation
@testable import iView

@Suite struct DeepgramParsingTests {
    @Test func interimAndFinal() {
        let interim = #"{"type":"Results","is_final":false,"speech_final":false,"channel":{"alternatives":[{"transcript":"tell me about"}]}}"#
        #expect(DeepgramEngine.events(from: interim) == [.interim("tell me about")])
        let final = #"{"type":"Results","is_final":true,"speech_final":true,"channel":{"alternatives":[{"transcript":"Tell me about yourself."}]}}"#
        // speech_final (a 400 ms pause) doesn't end the turn; UtteranceEnd does.
        #expect(DeepgramEngine.events(from: final) == [.final("Tell me about yourself.")])
    }

    @Test func utteranceEndAndNoise() {
        #expect(DeepgramEngine.events(from: #"{"type":"UtteranceEnd","last_word_end":2.1}"#) == [.utteranceEnd])
        #expect(DeepgramEngine.events(from: #"{"type":"SpeechStarted"}"#).isEmpty)
        #expect(DeepgramEngine.events(from: #"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":""}]}}"#).isEmpty)
    }

    @Test func modelChoice() {
        #expect(DeepgramEngine.model(for: "en-US") == "nova-3")
        #expect(DeepgramEngine.model(for: "ko-KR") == "nova-2")
    }
}

@MainActor
@Suite struct TranscriptTests {
    @Test func anUtteranceStartsWhenItsFirstWordsAreHeard() {
        let t = Transcript()
        let t0 = Date()
        t.apply(.interim("so we"), from: .interviewer, at: t0)
        t.apply(.final("So we run payments."), from: .interviewer, at: t0.addingTimeInterval(3))
        #expect(t.utterances[0].start == t0)
        #expect(t.openUtterance(of: .interviewer)?.duration(until: t0.addingTimeInterval(5)) == 5)
        t.apply(.utteranceEnd, from: .interviewer)
        #expect(t.openUtterance(of: .interviewer) == nil)
        t.apply(.final("Next one"), from: .interviewer, at: t0.addingTimeInterval(9))
        #expect(t.utterances[1].start == t0.addingTimeInterval(9)) // no interim this time: the final is the start
    }

    @Test func buildsTurnsPerSpeaker() {
        let t = Transcript()
        var ended: [Utterance] = []
        t.onTurnEnd = { ended.append($0) }
        t.apply(.interim("So tell"), from: .interviewer)
        #expect(t.interim[.interviewer] == "So tell")
        t.apply(.final("So, tell me"), from: .interviewer)
        t.apply(.final("about a conflict."), from: .interviewer)
        t.apply(.final("Sure."), from: .me)
        #expect(t.utterances.count == 2)
        #expect(t.utterances[0].text == "So, tell me about a conflict.")
        t.apply(.utteranceEnd, from: .interviewer)
        #expect(ended.map(\.text) == ["So, tell me about a conflict."])
        // A new final after the turn ended starts a new utterance.
        t.apply(.final("Take your time."), from: .interviewer)
        #expect(t.utterances.count == 3)
    }

    @Test func formattedKeepsMostRecent() {
        let t = Transcript()
        for i in 0..<50 { t.apply(.final("line \(i)"), from: i % 2 == 0 ? .interviewer : .me); t.apply(.utteranceEnd, from: i % 2 == 0 ? .interviewer : .me) }
        let s = t.formatted(maxChars: 60)
        #expect(s.contains("line 49"))
        #expect(!s.contains("line 0\n"))
    }

    @Test func formattedKeepsTailWhenSingleUtteranceExceedsMaxChars() {
        let t = Transcript()
        let long = String(repeating: "word ", count: 40) + "FINAL_QUESTION?"
        t.apply(.final(long), from: .interviewer)
        let s = t.formatted(maxChars: 80)
        #expect(s.hasPrefix("INTERVIEWER: "))
        #expect(s.contains("FINAL_QUESTION?"))
        #expect(s.count <= 80)
    }

    @Test func utteranceEndPromotesInterimOnlyTurnAndFinishOpenTurnsDoesNotNotify() {
        let t = Transcript()
        var ended: [Utterance] = []
        t.onTurnEnd = { ended.append($0) }
        t.apply(.interim("only interim."), from: .interviewer)
        t.apply(.utteranceEnd, from: .interviewer)
        #expect(t.interim[.interviewer] == nil)
        #expect(ended.map(\.text) == ["only interim."])
        #expect(t.utterances.last?.text == "only interim.")

        ended.removeAll()
        t.apply(.final("open turn"), from: .interviewer)
        t.apply(.interim("open interim"), from: .me)
        t.finishOpenTurns(notify: false)
        #expect(ended.isEmpty)
        #expect(t.openUtterance(of: .interviewer) == nil)
        #expect(t.openUtterance(of: .me) == nil)
        #expect(t.utterances.contains { $0.speaker == .interviewer && $0.text == "open turn" })
        #expect(t.utterances.contains { $0.speaker == .me && $0.text == "open interim" })
    }
}
