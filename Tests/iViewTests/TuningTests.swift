import Testing
import Foundation
@testable import iView

struct PromptRegistryTests {
    @Test func namesAreUniqueAndVersionIsStable() {
        let names = PromptRegistry.entries.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(names.contains("detector.system") && names.contains("mode.behavioral") && names.contains("qa.system"))
        #expect(PromptRegistry.version == PromptRegistry.version)
        #expect(PromptRegistry.version.count == 8)
        #expect(PromptRegistry.text("copilot.instant") == Copilot.instantInstruction)
    }

    @Test func answerPromptIncludesContext() {
        let p = AnswerPrompt(profile: nil, settings: AppSettings(), ledger: [LedgerFact(topic: "t", detail: "Led 5 people", invented: true)],
                             conversation: "INTERVIEWER: Why us?", retriever: Retriever(profile: nil))
        #expect(p.system().hasPrefix(AnswerPrompt.preamble))
        let user = p.user(question: "Why us?", mode: .motivation, isFollowUp: true)
        #expect(user.contains("Led 5 people") && user.contains("INTERVIEWER: Why us?") && user.contains("follows up"))
    }

    @Test func ledgerAtAPointInTime() {
        var a = CopilotAnswer(kind: .answer, question: "Q1", mode: .behavioral)
        a.full = "I ⟦managed a team of six⟧ there."
        a.createdAt = Date(timeIntervalSince1970: 100)
        var b = CopilotAnswer(kind: .answer, question: "Q2", mode: .behavioral)
        b.full = "We ⟦shipped in 3 weeks⟧."
        b.createdAt = Date(timeIntervalSince1970: 200)
        let ledger = LedgerBuilder.ledger(before: Date(timeIntervalSince1970: 150), answers: [a, b], profile: nil)
        #expect(ledger.map(\.detail) == ["I managed a team of six there."])
    }
}

struct CopilotQATests {
    func model() -> (DebriefModel, UUID) {
        var b = TraceBuilder()
        let u = UUID()
        b.utterance(.interviewer, "How would you design a rate limiter?", from: 1, to: 4, id: u)
        b.add(TraceType.detectSkip, at: 4, ["utterance": .id(u), "reason": "lowScore", "score": 0.2])
        b.add(TraceType.uiAction, at: 9, ["action": "answerNow"])
        let a = b.answer(at: 10, question: "How would you design a rate limiter?", trigger: "answerNow", full: "I'd start with a token bucket…")
        var r = b.timeline.record(base: nil)
        r.flags = [SessionFlag(at: b.at(12), source: .hotkey, category: .missedQuestion, note: "it ignored the question")]
        r.ratings = [AnswerRating(answerID: a, good: false, wanted: "clarifying questions first")]
        return (DebriefModel(session: r, timeline: b.timeline), a)
    }

    @Test func digestTellsTheStory() {
        let d = CopilotQA.digest(model().0)
        #expect(d.contains("INTERVIEWER: \"How would you design a rate limiter?\""))
        #expect(d.contains("skipped before the model (lowScore"))
        #expect(d.contains("COPILOT ANSWER [answerNow"))
        #expect(d.contains("CANDIDATE FLAG (hotkey): Missed question — it ignored the question"))
        #expect(d.contains("needed instead: clarifying questions first"))
    }

    @Test func generatesAReportFromModelJSON() async throws {
        let json = """
        {"summary":"Detection missed a system design question.","scores":{"detection":3,"latency":8},
         "findings":[{"category":"detection","severity":"high","title":"Design prompts skipped","evidence":["00:04 skipped lowScore"],
                      "likelyCause":"'how would you design' scores low without a question mark","fixTarget":"heuristic:QuestionDetector.heuristicScore",
                      "fixChange":"Add 'design' phrases with weight 0.5"}]}
        """
        let llm = FakeLLM(delay: .zero, responder: { _, _ in json })
        let report = try await CopilotQA.generate(model: model().0, llm: llm)
        #expect(report.scores["detection"] == 3)
        #expect(report.findings.first?.fixTarget == "heuristic:QuestionDetector.heuristicScore")
        let md = CopilotQA.markdown(report, model: model().0)
        #expect(md.contains("[high] Design prompts skipped") && md.contains("scripts/replay.sh"))
    }
}
