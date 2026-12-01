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

struct InsightsTests {
    @Test func groupsByBuildAndPromptVersion() {
        var b1 = TraceBuilder()
        let a = b1.answer(at: 1)
        b1.add(TraceType.llmCall, at: 1, answer: a, ["call": "i", "purpose": "instant", "model": "haiku"])
        b1.add(TraceType.llmDone, at: 2, answer: a, ["call": "i", "ttftMs": 700, "totalMs": 900, "inputTokens": 100, "outputTokens": 10])
        b1.add(TraceType.uiAction, at: 5, ["action": "answerNow"])
        var r1 = b1.timeline.record(base: nil)
        r1.gitCommit = "abc"; r1.promptVersion = "p1"
        r1.flags = [SessionFlag(at: Date(), source: .hotkey, category: .missedQuestion)]
        var b2 = TraceBuilder()
        _ = b2.answer(at: 1)
        var r2 = b2.timeline.record(base: nil)
        r2.gitCommit = "def"; r2.promptVersion = "p2"
        r2.startedAt = r1.startedAt.addingTimeInterval(86_400)
        let timelines = [r1.id: b1.timeline, r2.id: b2.timeline]
        let groups = Insights.compute(sessions: [r1, r2], timeline: { timelines[$0]! })
        #expect(groups.map(\.id) == ["def·p2", "abc·p1"]) // newest first
        let old = groups[1]
        #expect(old.answers == 1 && old.answerNow == 1 && old.count(.missedQuestion) == 1)
        #expect(old.instantTTFT == [700] && old.inputTokens == 100)
        #expect(old.per10(old.count(.missedQuestion)) == 10)
        #expect(Insights.percentile([100, 200, 300, 400, 500], 0.9) == 500)
        #expect(Insights.markdown(groups).contains("| abc · prompts p1 |"))
    }
}
