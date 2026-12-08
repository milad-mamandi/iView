import Testing
import Foundation
@testable import iView

@Suite struct HistoryTests {
    func sample() -> SessionRecord {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var answer = CopilotAnswer(kind: .answer, question: "Why Globex?", mode: .motivation)
        answer.full = "I love ⟦your payments API⟧."
        var report = SessionReport()
        report.summary = "Solid."
        report.overallScore = 7
        report.strengths = ["Clear stories"]
        return SessionRecord(startedAt: t0, endedAt: t0.addingTimeInterval(1800), profileID: nil, profileName: "P",
                             role: "SRE", company: "Globex", language: "en-US",
                             utterances: [Utterance(speaker: .interviewer, text: "Why Globex?", start: t0, end: t0),
                                          Utterance(speaker: .me, text: "Because of the API.", start: t0, end: t0)],
                             answers: [answer], ledger: [], report: report)
    }

    @Test func earlierRoundsCarrySpokenAnswersAndCoachingIntoThePrompt() throws {
        var profile = Profile()
        var round = sample()
        round.profileID = profile.id
        round.report?.improvements = ["Lead with impact."]
        var other = round
        other.profileID = UUID()
        var mock = round
        mock.isMock = true
        var ongoing = round
        ongoing.endReason = nil
        let rounds = SessionRecord.priorRounds(for: profile.id, in: [other, mock, ongoing, round])
        #expect(rounds.map(\.id) == [round.id])
        profile.priorRounds = rounds
        let snapshot = try Store.decoder.decode(Profile.self, from: Store.encoder.encode(profile))
        let prompt = AnswerPrompt(profile: snapshot, settings: AppSettings(), ledger: [], conversation: "",
                                  retriever: Retriever(profile: snapshot))
        #expect(prompt.system().contains("I said: Because of the API."))
        #expect(prompt.system().contains("Coaching: Lead with impact."))
        #expect(!prompt.system().contains("your payments API"))
        #expect(prompt.retriever.block(for: "Globex").contains("Because of the API."))
        #expect(try Store.decoder.decode(Profile.self, from: Data("{}".utf8)).priorRounds == nil)
    }

    @Test func markdownExport() {
        let md = sample().markdown()
        #expect(md.hasPrefix("# SRE · Globex"))
        #expect(md.contains("30 min"))
        #expect(md.contains("score 7/10"))
        #expect(md.contains("**Interviewer:** Why Globex?"))
        #expect(md.contains("I love your payments API."))
        #expect(!md.contains("⟦"))
    }

    @Test func sessionRoundTrips() throws {
        let s = sample()
        let data = try Store.encoder.encode(s)
        let back = try Store.decoder.decode(SessionRecord.self, from: data)
        // Timestamps are stored to the second; everything else must survive exactly.
        #expect(back.id == s.id)
        #expect(back.startedAt == s.startedAt)
        #expect(back.utterances.map(\.text) == s.utterances.map(\.text))
        #expect(back.answers.first?.full == s.answers.first?.full)
        #expect(back.answers.first?.mode == .motivation)
        #expect(back.report?.overallScore == 7)
        #expect(back.report?.strengths == ["Clear stories"])
    }

    @Test func reportDecodesLoosely() throws {
        let json = #"{"summary":"ok","overallScore":6,"questions":[{"question":"Q","score":5}]}"#
        let r = try JSONDecoder().decode(SessionReport.self, from: Data(json.utf8))
        #expect(r.questions.first?.betterAnswer == "")
        #expect(r.strengths.isEmpty)
    }
}
