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
        #expect(PromptRegistry.text("copilot.instant") == AnswerPrompt.instantInstruction)
        #expect(PromptRegistry.text("copilot.instantContinuation") == AnswerPrompt.instantContinuationInstruction)
        #expect(PromptRegistry.text("copilot.voice") == PromptLibrary.spokenVoiceRules)
    }

    @Test func answerPromptIncludesContext() {
        let p = AnswerPrompt(profile: nil, settings: AppSettings(), ledger: [LedgerFact(topic: "t", detail: "Led 5 people", invented: true)],
                             conversation: "INTERVIEWER: Why us?", retriever: Retriever(profile: nil))
        #expect(p.system().hasPrefix(AnswerPrompt.preamble))
        #expect(p.system().contains(PromptLibrary.spokenVoiceRules))
        let prep = PrepGenerator(llm: FakeLLM(delay: .zero), answer: AnswerSettings(), language: "en-US")
        #expect(prep.system(for: Profile()).contains(PromptLibrary.spokenVoiceRules))
        // Every answer takes several-part questions part by part, and "what else?" with new points only.
        #expect(p.system().contains(AnswerPrompt.questionRules) && PromptRegistry.text("copilot.questionRules") == AnswerPrompt.questionRules)
        #expect(AnswerPrompt.preamble.contains("\"the profile\""))
        #expect(PromptLibrary.factRules.contains("Never mention \"the profile\""))
        #expect(QuestionDetector.systemPrompt.contains("agenda checks"))
        #expect(QuestionDetector.systemPrompt.contains("explanations of the company/process"))
        #expect(QuestionDetector.systemPrompt.contains("A previous script does not prove a spoken answer was given"))
        let salaryPlaybook = InterviewMode.salary.playbook(AnswerSettings(), codingLanguage: "auto")
        #expect(salaryPlaybook.contains("without asking for them again"))
        let user = p.user(question: "Why us?", mode: .motivation, isFollowUp: true)
        #expect(user.contains("Led 5 people") && user.contains("INTERVIEWER: Why us?") && user.contains("follows up"))
    }

    @Test func screeningFactsGoInTheBriefExactly() {
        var p = Profile()
        p.screening.salary = "70–80k"
        p.screening.salaryCurrency = "EUR"
        p.screening.salaryBasis = .gross
        p.screening.salaryPeriod = .year
        p.screening.noticePeriod = "One month"
        p.screening.contractRate = "€55/hour"
        let brief = p.brief()
        #expect(brief.contains("Salary expectation: 70–80k (EUR, gross, per year)"))
        #expect(brief.contains("Notice period: One month") && brief.contains("B2B / contractor rate: €55/hour"))
        #expect(!brief.contains("Earliest start") && !brief.contains("Planned time off"))
        #expect(Profile().brief().contains("Salary expectation") == false)
        // Terms without a figure still reach the prompt, saying there is no figure.
        var terms = Profile()
        terms.screening.salaryCurrency = "EUR"
        terms.screening.salaryBasis = .net
        #expect(terms.brief().contains("Salary expectation: no figure set (terms: EUR, net)"))
    }

    @Test func aiToolsModeAndOneLineQuizAnswers() {
        // "How do you use AI tools?" is its own mode, known to the classifier and registered.
        #expect(InterviewMode.from("aiTools") == .aiTools && InterviewMode.from("ai_tools") == .aiTools)
        #expect(QuestionDetector.systemPrompt.contains("- aiTools: ") && PromptRegistry.text("mode.aiTools") != nil)
        // Quiz answers come first, alone on one line, whatever the answer style.
        let quiz = InterviewMode.assessment.playbook(AnswerSettings(), codingLanguage: "auto")
        #expect(quiz.contains("Line 1: the answer alone"))
        // The style rules give way to the mode's, so a one-line quiz answer isn't turned into bullets.
        #expect(PromptLibrary.styleRules(AnswerSettings()).hasPrefix("STYLE (unless the MODE says otherwise)"))
        let p = AnswerPrompt(profile: nil, settings: AppSettings(), ledger: [], conversation: "", retriever: Retriever(profile: nil))
        #expect(p.plan(question: "What does ACID stand for?", mode: .assessment, isFollowUp: false, previousTier: nil).instant == nil)
        // An AI-tools answer is balanced, gets an instant line while it streams, and is double-checked.
        #expect(p.plan(question: "How do you use AI tools?", mode: .aiTools, isFollowUp: false, previousTier: nil).instant != nil)
        #expect(InterviewMode.aiTools.defaultTier == .balanced && InterviewMode.aiTools.isDoubleChecked)
        #expect(!InterviewMode.assessment.isDoubleChecked && !InterviewMode.assessment.getsInstantLine)

        // Live AI-assisted coding is its own deep mode with initial & follow-up playbooks and prompt blocks.
        #expect(InterviewMode.from("aiCoding") == .aiCoding && InterviewMode.from("ai_coding") == .aiCoding)
        #expect(QuestionDetector.systemPrompt.contains("- aiCoding: "))
        #expect(PromptRegistry.text("mode.aiCoding") != nil && PromptRegistry.text("mode.aiCoding.followUp") != nil)
        #expect(InterviewMode.aiCoding.defaultTier == .deep && InterviewMode.aiCoding.getsInstantLine && !InterviewMode.aiCoding.isDoubleChecked)
        let aiCodingPlaybook = InterviewMode.aiCoding.playbook(AnswerSettings(), codingLanguage: "auto")
        #expect(aiCodingPlaybook.contains("```prompt") && aiCodingPlaybook.contains("**Parallel / pace**"))
        #expect(AnswerPrompt.coachTask.contains("```prompt"))
    }

    @Test func debuggingFollowUpsAndCoachability() {
        #expect(InterviewMode.from("debugging") == .debugging)
        #expect(QuestionDetector.systemPrompt.contains("- debugging: "))
        #expect(PromptRegistry.text("mode.debugging") != nil)
        #expect(PromptRegistry.text("copilot.followUp") == AnswerPrompt.followUpHint)
        for mode in [InterviewMode.coding, .debugging, .systemDesign] {
            #expect(PromptRegistry.text("mode.\(mode.rawValue).followUp") != nil, "\(mode)")
        }
        #expect(InterviewMode.debugging.defaultTier == .deep && InterviewMode.debugging.getsInstantLine && !InterviewMode.debugging.isDoubleChecked)

        let p = AnswerPrompt(profile: nil, settings: AppSettings(), ledger: [], conversation: "", retriever: Retriever(profile: nil))
        let sdInitial = p.user(question: "Design a URL shortener", mode: .systemDesign, isFollowUp: false)
        let sdFollowUp = p.user(question: "What if writes are 100x reads?", mode: .systemDesign, isFollowUp: true)
        #expect(sdInitial.contains("## 1 · Clarify"))
        #expect(!sdFollowUp.contains("## 1 · Clarify") && sdFollowUp.contains("pivot") && sdFollowUp.contains(AnswerPrompt.followUpHint))

        let codingFollowUp = p.user(question: "Can we do it in O(1) space?", mode: .coding, isFollowUp: true)
        #expect(!codingFollowUp.contains("**Clarify**:") && codingFollowUp.contains(AnswerPrompt.followUpHint))
        let debugInitial = p.user(question: "Debug this flaky test", mode: .debugging, isFollowUp: false)
        let debugFollowUp = p.user(question: "What if two threads hit that map?", mode: .debugging, isFollowUp: true)
        #expect(debugInitial.contains("**Hypotheses**:") && !debugFollowUp.contains("**Hypotheses**:") && debugFollowUp.contains(AnswerPrompt.followUpHint))

        #expect(AnswerPrompt.questionRules.contains("pushes back") && QuestionDetector.systemPrompt.contains("A new task constraint"))
        #expect(InterviewMode.aiTools.playbook(AnswerSettings(), codingLanguage: "auto").contains("AI diffs"))
    }

    @Test func naturalVoiceAndTechnicalFollowUps() {
        #expect(PromptRegistry.text("mode.technical.followUp") != nil)
        let p = AnswerPrompt(profile: nil, settings: AppSettings(), ledger: [], conversation: "", retriever: Retriever(profile: nil))
        let techInitial = p.user(question: "How does Snowpipe work?", mode: .technical, isFollowUp: false)
        let techFollowUp = p.user(question: "What if it fails?", mode: .technical, isFollowUp: true)
        #expect(techInitial.contains("decision rule") && !techFollowUp.contains("decision rule"))
        #expect(techFollowUp.contains("without restarting a full overview") && techFollowUp.contains(AnswerPrompt.followUpHint))

        #expect(PromptLibrary.spokenVoiceRules.contains("light workplace idioms"))
        #expect(PromptLibrary.spokenVoiceRules.contains("two-way conversation"))
        #expect(PromptLibrary.spokenVoiceRules.contains("Never repeat the same canned lead-ins"))
        #expect(PromptLibrary.spokenVoiceRules.contains("never bluff"))
        #expect(AnswerPrompt.questionRules.contains("Answer the exact thing asked first"))
    }

    @Test func noCreativityLevelMayInventPersonalFacts() {
        for c in Creativity.allCases {
            #expect(PromptRegistry.text("creativity.\(c.rawValue)")?.contains(PromptLibrary.factRules) == true, "\(c)")
        }
        let p = AnswerPrompt(profile: nil, settings: AppSettings(), ledger: [], conversation: "", retriever: Retriever(profile: nil))
        #expect(p.system().contains(PromptLibrary.factRules) && ReadyAnswers.system.contains(PromptLibrary.factRules))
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
        var r = RecordedSession(record: nil, timeline: b.timeline).record
        r.flags = [SessionFlag(at: b.at(12), source: .hotkey, category: .missedQuestion, note: "it ignored the question")]
        r.ratings = [AnswerRating(answerID: a, good: false, wanted: "clarifying questions first")]
        return (DebriefModel(RecordedSession(record: r, timeline: b.timeline)), a)
    }

    @Test func digestTellsTheStory() {
        let d = CopilotQA.digest(model().0)
        #expect(d.contains("INTERVIEWER: \"How would you design a rate limiter?\""))
        #expect(d.contains("Skipped without asking the model: didn't look like a question"))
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
    @Test func aReplacedEarlyAnswerCountsOnce() {
        var b = TraceBuilder()
        let early = b.answer(at: 2, trigger: "early")
        let replacement = b.answer(at: 9)
        b.add(TraceType.detectResult, at: 9, ["action": "answered", "answer": .id(replacement), "earlyAnswer": .id(early),
                                              "earlyOutcome": "replaced"])
        let tl = b.timeline
        let groups = Insights.compute(sessions: [RecordedSession(record: nil, timeline: tl).record], timeline: { _ in tl })
        #expect(groups.first?.autoAnswers == 1)
    }

    @Test func groupsByBuildAndPromptVersion() {
        var b1 = TraceBuilder()
        let a = b1.answer(at: 1)
        b1.add(TraceType.llmCall, at: 1, answer: a, ["call": "i", "purpose": "instant", "model": "haiku"])
        b1.add(TraceType.llmDone, at: 2, answer: a, ["call": "i", "ttftMs": 700, "totalMs": 900, "inputTokens": 100, "outputTokens": 10])
        b1.add(TraceType.uiAction, at: 5, ["action": "answerNow"])
        var r1 = RecordedSession(record: nil, timeline: b1.timeline).record
        r1.gitCommit = "abc"; r1.promptVersion = "p1"
        r1.flags = [SessionFlag(at: Date(), source: .hotkey, category: .missedQuestion)]
        var b2 = TraceBuilder()
        _ = b2.answer(at: 1)
        var r2 = RecordedSession(record: nil, timeline: b2.timeline).record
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

        var bNoSig = TraceBuilder()
        let aNoSig = bNoSig.answer(at: 5, question: "Q?")
        bNoSig.add(TraceType.llmCall, at: 5, answer: aNoSig, ["call": "c1", "purpose": "full", "model": "gpt-5", "provider": "openai"])
        bNoSig.add(TraceType.llmDone, at: 6, answer: aNoSig, ["call": "c1", "ttftMs": 500])
        bNoSig.add(TraceType.sessionStop, at: 20)
        var rNoSig = RecordedSession(record: nil, timeline: bNoSig.timeline).record
        rNoSig.endReason = .completed
        let gNoSig = Insights.compute(sessions: [rNoSig], timeline: { _ in bNoSig.timeline })
        #expect(Insights.markdown(gNoSig).contains("Time to first token by model:"))
    }
}

/// A scripted model that answers judge prompts with `judge` and everything else with FakeLLM defaults or `answer`.
func scriptedLLM(judge: String = #"{"winner":"B","scoreA":4,"scoreB":8,"reason":"B answers the question"}"#,
                 answer: String? = nil) -> FakeLLM {
    FakeLLM(delay: .zero, responder: { role, req in
        if req.system == AnswerJudge.system { return judge }
        if let answer, req.system != QuestionDetector.systemPrompt { return answer }
        return FakeLLM.defaultResponse(role, req)
    })
}

struct ReplayerTests {
    @Test func overlappingAnswersOnlySeeAlreadyCompletedFacts() {
        var trace = TraceBuilder()
        let first = UUID()
        trace.add(TraceType.answerStart, at: 1, answer: first, ["question": "First?"])
        let second = trace.answer(at: 2, full: "We ⟦shipped early⟧.", doneAt: 3)
        let late = trace.blob("We ⟦hired six⟧.")
        trace.add(TraceType.answerDone, at: 3, answer: first, ["full": late])
        let third = trace.answer(at: 3)
        let cases = Replayer.answerCases(RecordedSession(record: nil, timeline: trace.timeline), flaggedOnly: false)
        #expect(cases.first { $0.answer.id == second }?.prompt.ledger.isEmpty == true)
        #expect(cases.first { $0.answer.id == third }?.prompt.ledger.map(\.detail) == ["We shipped early.", "We hired six."])
    }

    func missedQuestionSession() -> (TraceBuilder, SessionRecord, UUID) {
        var b = TraceBuilder()
        let u = UUID()
        b.utterance(.interviewer, "Can you walk me through the architecture you built?", from: 1, to: 4, id: u)
        b.add(TraceType.detectResult, at: 5, ["utterance": .id(u), "action": "noQuestion", "needsAnswer": false, "ms": 700])
        b.utterance(.me, "Sure, so…", from: 8, to: 20)
        b.utterance(.interviewer, "Okay great.", from: 21, to: 22)
        var r = RecordedSession(record: nil, timeline: b.timeline).record
        r.flags = [SessionFlag(at: b.at(9), source: .hotkey, category: .missedQuestion)]
        return (b, r, u)
    }

    @Test func labelsComeFromFlags() {
        let (b, r, u) = missedQuestionSession()
        let cases = Replayer.detectionCases(RecordedSession(record: r, timeline: b.timeline))
        #expect(cases.count == 2)
        let c = cases[0]
        #expect(c.utterance.id == u && c.expected == true && c.original == .noQuestion)
        #expect(c.input.transcript.contains("walk me through") && !c.input.transcript.contains("Sure, so"))
        #expect(cases[1].expected == nil)
    }

    @Test func reviewedTurnOverridesInferredFlagAndKeepsRecordedDecision() {
        let (b, r, u) = missedQuestionSession()
        let recorded = RecordedSession(record: r, timeline: b.timeline)
        let raw = Replayer.detectionCases(recorded)[0]
        var reviewed = EvalCase.detection(raw, shouldAnswer: true, record: r)
        reviewed.detectionReview = .init(decision: .noAnswer, reason: "The turn was commentary")
        let replay = Replayer.detectionCases(recorded, reviews: [u: reviewed])[0]
        #expect(replay.expected == false && replay.original == raw.original && replay.input == raw.input)
        reviewed.detectionReview = .init(decision: .uncertain, reason: "Ambiguous")
        #expect(Replayer.detectionCases(recorded, reviews: [u: reviewed])[0].expected == nil)
    }

    @Test func verdicts() {
        let yes = Detection.answered(question: "q", mode: .technical, isFollowUp: false)
        #expect(Replayer.verdict(original: .noQuestion, new: yes, expected: true) == .fixed)
        #expect(Replayer.verdict(original: yes, new: .skipped(.lowScore), expected: true) == .regressed)
        #expect(Replayer.verdict(original: .noQuestion, new: .noQuestion, expected: true) == .stillWrong)
        #expect(Replayer.verdict(original: yes, new: .noQuestion, expected: nil) == .changed)
        #expect(Replayer.verdict(original: .noQuestion, new: .skipped(.trivial), expected: nil) == .same)
        #expect(Replayer.verdict(original: .noQuestion, new: .failed("Unavailable"), expected: false) == .unavailable)
        #expect(Replayer.verdict(original: .unknown, new: .noQuestion, expected: false) == .unavailable)
    }

    @Test func detectionReplayShowsTheFix() async {
        let (b, r, _) = missedQuestionSession()
        let results = await Replayer(llm: scriptedLLM()).replayDetection(Replayer.detectionCases(RecordedSession(record: r, timeline: b.timeline)))
        #expect(results[0].verdict == .fixed) // the fake detector answers clear questions
        #expect(results[1].new == .skipped(.lowScore))
        let md = Replayer.Report(sessions: [r], detection: results).markdown
        #expect(md.contains("Fixed: 1") && md.contains("### fixed:"))
    }

    @Test func earlyAnswerSkipsEarlierNoQuestionChecks() {
        var b = TraceBuilder()
        let prev = b.answer(at: 1, question: "Tell me about autonomy?")
        let u = UUID()
        b.add(TraceType.detectResult, at: 5, ["utterance": .id(u), "early": true, "action": "noQuestion", "needsAnswer": false])
        let early = b.answer(at: 8, question: "Salary is $120k. How does that compare?", trigger: "early")
        b.add(TraceType.detectResult, at: 8, ["utterance": .id(u), "early": true, "action": "answered", "answer": .id(early)])
        b.utterance(.interviewer, "Salary is $120k. How does that compare?", from: 2, to: 10, id: u)
        let tl = b.timeline
        #expect(tl.earlyAnswer(forTurn: u) == early)
        let recorded = RecordedSession(record: nil, timeline: tl)
        let turnEnd = Replayer.detectionCases(recorded).first { !$0.earlyCheck && $0.utterance.id == u }
        #expect(turnEnd?.input.lastQuestion == "Tell me about autonomy?")
        _ = prev
    }

    @Test func answerReplayRebuildsPromptsAndJudges() async {
        var b = TraceBuilder()
        b.utterance(.interviewer, "Why are you leaving?", from: 1, to: 3)
        let a = b.answer(at: 4, question: "Why are you leaving?", full: "Old answer")
        b.utterance(.interviewer, "Later question that must not leak", from: 30, to: 32)
        var r = RecordedSession(record: nil, timeline: b.timeline).record
        r.ratings = [AnswerRating(answerID: a, good: false, wanted: "be positive about my current team")]
        let cases = Replayer.answerCases(RecordedSession(record: r, timeline: b.timeline), flaggedOnly: true)
        #expect(cases.count == 1)
        #expect(cases[0].user.contains("Why are you leaving?") && !cases[0].user.contains("must not leak"))
        #expect(cases[0].wanted == "be positive about my current team")
        let results = await Replayer(llm: scriptedLLM(answer: "New answer")).replayAnswers(cases)
        #expect(results[0].newAnswer == "New answer")
        #expect(results[0].winner != nil) // B wins; which side that is depends on the random order
        #expect(Replayer.answerCases(RecordedSession(record: RecordedSession(record: nil, timeline: b.timeline).record, timeline: b.timeline), flaggedOnly: true).isEmpty)
    }

    @Test func judgeReceivesSpokenContextForFactualGrounding() async throws {
        let prompts = Recorder<String>()
        let llm = FakeLLM(delay: .zero, responder: { _, request in
            prompts.add(request.messages.last?.text ?? "")
            return #"{"winner":"A","scoreA":9,"scoreB":3,"reason":"Consistent with the candidate"}"#
        })
        _ = try await AnswerJudge(llm: llm).compare(question: "What tool?", interviewer: "Which tool?",
            profileBrief: "", wanted: nil, first: "Redis.", second: "Postgres.",
            conversation: "CANDIDATE: I used Redis.", evidence: "Resume: built a cache in Redis.", swap: false)
        #expect(prompts.all.first?.contains("CANDIDATE: I used Redis.") == true)
        #expect(prompts.all.first?.contains("Resume: built a cache in Redis.") == true)
        #expect(AnswerPrompt.questionRules.contains("Apply this at every creativity level"))
        #expect(AnswerJudge.system.contains("what the candidate actually said"))
    }

    @Test func judgeOrderIsUndone() async throws {
        let judge = AnswerJudge(llm: scriptedLLM())
        let (w1, _) = try await judge.compare(question: "q", interviewer: "", profileBrief: "", wanted: nil, first: "old", second: "new", swap: false)
        let (w2, _) = try await judge.compare(question: "q", interviewer: "", profileBrief: "", wanted: nil, first: "old", second: "new", swap: true)
        #expect(w1 == 2 && w2 == 1) // "B" is `second` unswapped, `first` when swapped

        let ambigLLM = FakeLLM(delay: .zero, responder: { _, _ in #"{"winner":"Actually B","scoreA":7.6,"scoreB":8.2,"reason":"ok"}"# })
        let (ambigWinner, ambigCmp) = try await AnswerJudge(llm: ambigLLM).compare(question: "q", interviewer: "", profileBrief: "", wanted: nil, first: "old", second: "new", swap: false)
        #expect(ambigWinner == nil && ambigCmp.scoreA == 8 && ambigCmp.scoreB == 8)

        let scriptB = FakeLLM(delay: .zero, responder: { _, _ in #"{"winner":"SCRIPT B","scoreA":6,"scoreB":9,"reason":"ok"}"# })
        let (sbWinner, _) = try await AnswerJudge(llm: scriptB).compare(question: "q", interviewer: "", profileBrief: "", wanted: nil, first: "old", second: "new", swap: false)
        #expect(sbWinner == 2)
    }

    @Test func refinedAnswerReplaysAgainstOriginalFirstDraft() async {
        var b = TraceBuilder()
        b.utterance(.interviewer, "Why us?", from: 1, to: 2)
        let prev = b.blob("First unrefined draft")
        let a = b.answer(at: 3, question: "Why us?", full: "Rewritten refined draft")
        b.add(TraceType.answerRefine, at: 8, answer: a, ["instruction": "shorter", "previous": prev])
        b.add(TraceType.sessionStop, at: 20)
        var r = RecordedSession(record: nil, timeline: b.timeline).record
        r.flags = [SessionFlag(at: b.at(9), source: .hotkey, category: .weakAnswer, answerID: a)]
        let cases = Replayer.answerCases(RecordedSession(record: r, timeline: b.timeline), flaggedOnly: true)
        #expect(cases.count == 1 && cases[0].baseline == "First unrefined draft")

        final class PromptBox: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [String] = []
            func add(_ s: String) { lock.withLock { list.append(s) } }
            var items: [String] { lock.withLock { list } }
        }
        let seenPrompts = PromptBox()
        let llm = FakeLLM(delay: .zero, responder: { _, req in
            seenPrompts.add(req.messages.last?.text ?? "")
            return req.messages.last?.text.contains("SCRIPT A") == true ? #"{"winner":"B","scoreA":5,"scoreB":9,"reason":"better"}"# : "Fresh script"
        })
        _ = await Replayer(llm: llm).replayAnswers(cases)
        #expect(seenPrompts.items.contains { $0.contains("First unrefined draft") && !$0.contains("Rewritten refined draft") })
    }
}

struct EvalTests {
    @Test func detectionCasePassesAndFails() async {
        let (b, r, _) = ReplayerTests().missedQuestionSession()
        let dc = Replayer.detectionCases(RecordedSession(record: r, timeline: b.timeline))[0]
        let runner = EvalRunner(llm: scriptedLLM())
        #expect(await runner.run(.detection(dc, shouldAnswer: true, record: r)).pass)
        #expect(!(await runner.run(.detection(dc, shouldAnswer: false, record: r)).pass))
    }

    @Test func answerCaseUsesJudgeAndRequiredPhrases() async {
        var b = TraceBuilder()
        b.utterance(.interviewer, "Why are you leaving?", from: 1, to: 3)
        let a = b.answer(at: 4, question: "Why are you leaving?")
        var r = RecordedSession(record: nil, timeline: b.timeline).record
        r.ratings = [AnswerRating(answerID: a, good: false, wanted: "mention growth")]
        let ac = Replayer.answerCases(RecordedSession(record: r, timeline: b.timeline), flaggedOnly: true)[0]
        var c = EvalCase.answer(ac, wanted: "mention growth", record: r)
        c.rightNow = "Friday afternoon, London"
        c.mustInclude = ["growth"]
        let passing = scriptedLLM(judge: #"{"score":8,"pass":true,"reason":"ok"}"#, answer: "I want more ⟦growth⟧ in scope.")
        #expect(await EvalRunner(llm: passing).run(c).pass)
        let missing = scriptedLLM(judge: #"{"score":8,"pass":true,"reason":"ok"}"#, answer: "I want a change.")
        let result = await EvalRunner(llm: missing).run(c)
        #expect(!result.pass && result.detail.contains("missing: growth"))
        // Round trip.
        let back = try? Store.decoder.decode(EvalCase.self, from: Store.encoder.encode(c))
        #expect(back?.id == c.id && back?.wanted == c.wanted && back?.settings == c.settings && back?.conversation == c.conversation)
        #expect(back?.rightNow == "Friday afternoon, London")

        // Older EvalCase JSON missing `rightNow` decodes with empty default.
        let oldJSON = #"{"id":"\#(UUID().uuidString)","kind":"answer","title":"T","question":"Q?"}"#
        let legacy = try? Store.decoder.decode(EvalCase.self, from: Data(oldJSON.utf8))
        #expect(legacy?.rightNow == "")
    }
}

struct CLIParseTests {
    @Test func parsesOptions() throws {
        let o = try CLI.parse(["--replay", "abc123", "--stage", "all", "--flagged", "--limit", "5", "--model", "main=openai:gpt-5", "--yes"])
        #expect(o.target == "abc123" && o.stage == "all" && o.flagged && o.limit == 5 && o.yes)
        #expect(o.models[.main] == ModelRef(provider: .openai, model: "gpt-5"))
        #expect(try CLI.parse(["--replay", "--flagged"]).target == "last")
        #expect(throws: CLI.UsageError.self) { try CLI.parse(["--replay", "x", "--stage", "nope"]) }
        #expect(throws: CLI.UsageError.self) { try CLI.parse(["--replay", "x", "--model", "main=gpt"]) }
        #expect(throws: CLI.UsageError.self) { try CLI.parse(["--replay", "x", "--model", "main=openai:"]) }
        #expect(try CLI.parse(["--eval"]).mode == .eval)
        #expect(try CLI.parse(["--costs"]).mode == .costs)
    }
}

extension DataFolderTests {
@MainActor
@Suite struct EvalStoreTests {
    @Test func explicitDebriefLabelUpdatesExistingPromotedCase() {
        useFreshDataDir()
        var b = TraceBuilder()
        let u = UUID()
        b.utterance(.interviewer, "That is how the role works, right?", from: 1, to: 4, id: u)
        let r = RecordedSession(record: nil, timeline: b.timeline).record
        let c = Replayer.turnEndCases(RecordedSession(record: r, timeline: b.timeline))[0]
        EvalStore.save(.detection(c, shouldAnswer: true, record: r))
        EvalStore.saveReviewedDetection(c, shouldAnswer: false, record: r)
        #expect(EvalStore.all().count == 1)
        #expect(EvalStore.all().first?.expectedAnswer == false)
        #expect(EvalStore.all().first?.shouldAnswer == true)
    }

    @Test func promotesLabeledMomentsOnce() {
        useFreshDataDir()
        // A traced session on disk with a missed question and a 👎 answer.
        let id = UUID()
        let t = Tracer(sessionID: id, start: Date().addingTimeInterval(-60))
        t.log(TraceType.sessionStart, at: t.start)
        let u = UUID()
        t.log(TraceType.sttTurnEnd, ["utterance": .id(u), "speaker": "interviewer", "text": "Walk me through your design?"])
        let a = UUID()
        t.log(TraceType.answerStart, answerID: a, ["kind": "answer", "mode": "systemDesign", "question": "Walk me through your design?"])
        t.log(TraceType.answerDone, answerID: a, ["full": .string(t.blob("Weak answer"))])
        t.close()
        var r = RecordedSession(record: nil, timeline: TraceTimeline.load(id)).record
        r.flags = [SessionFlag(at: Date(), source: .hotkey, category: .missedQuestion, utteranceID: u)]
        r.ratings = [AnswerRating(answerID: a, good: false, wanted: "start with requirements")]
        #expect(EvalStore.promoteLabels(sessions: [r]) == 2)
        #expect(EvalStore.promoteLabels(sessions: [r]) == 0)
        let cases = EvalStore.all()
        #expect(Set(cases.map(\.kind)) == [.detection, .answer])
        #expect(cases.first { $0.kind == .answer }?.wanted == "start with requirements")
        #expect(cases.first { $0.kind == .detection }?.shouldAnswer == true)
    }
}
}

extension DataFolderTests {
@MainActor
@Suite struct CopilotMCPToolTests {
    func call(_ server: MCPServer, _ name: String, _ args: [String: Any] = [:]) throws -> (String, Bool) {
        let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": args]]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: req), as: UTF8.self)
        let out = try #require(server.handle(line))
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let result = obj["result"] as? [String: Any] ?? [:]
        return (((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "", result["isError"] as? Bool ?? false)
    }

    /// Writes a traced session with a missed question and a hotkey flag into the fresh data folder.
    func seed() -> SessionRecord {
        let id = UUID()
        let start = Date().addingTimeInterval(-300)
        let t = Tracer(sessionID: id, start: start)
        t.log(TraceType.sessionStart, at: start, ["profileName": "Seed", "promptVersion": "p0"])
        let u = UUID()
        t.log(TraceType.sttTurnEnd, at: start.addingTimeInterval(65), ["utterance": .id(u), "speaker": "interviewer",
              "text": "Could you walk me through how you'd shard the database?"])
        t.log(TraceType.detectResult, at: start.addingTimeInterval(66), ["utterance": .id(u), "action": "noQuestion", "ms": 800])
        t.log(TraceType.llmCall, at: start.addingTimeInterval(65.5), ["call": "c1", "purpose": "detect", "model": "fake",
              "system": .string(t.blob("DETECTOR SYSTEM PROMPT")), "messages": .string(t.blob("transcript…"))])
        t.log(TraceType.llmDone, at: start.addingTimeInterval(66), ["call": "c1", "purpose": "detect", "ttftMs": 400, "totalMs": 800])
        t.log(TraceType.sessionStop, at: start.addingTimeInterval(120))
        t.close()
        var r = RecordedSession(record: nil, timeline: TraceTimeline.load(id)).record
        r.flags = [SessionFlag(at: start.addingTimeInterval(70), source: .hotkey, category: .missedQuestion, note: "ignored my question")]
        r.gitCommit = "abc"
        SessionStore().save(r)
        return r
    }

    @Test func improvementToolsReadTracesFlagsAndPrompts() throws {
        useFreshDataDir()
        let r = seed()
        let server = MCPServer()
        var (text, err) = try call(server, "list_flags")
        #expect(!err && text.contains("01:10 by user (hotkey): missedQuestion — ignored my question"))
        (text, _) = try call(server, "list_flags", ["source": "auto"])
        #expect(text == "No matching flags.")
        (text, err) = try call(server, "get_session_trace", ["session_id": "last"])
        #expect(!err && text.contains("Model said no answer was needed") && text.contains("shard the database"))
        (text, _) = try call(server, "get_session_trace", ["session_id": r.id.uuidString, "around": "01:05", "window_seconds": 10, "include_prompts": true])
        #expect(text.contains("DETECTOR SYSTEM PROMPT") && text.contains("CANDIDATE FLAG"))
        (text, _) = try call(server, "get_prompt")
        #expect(text.contains("detector.system") && text.contains(PromptRegistry.version))
        (text, _) = try call(server, "get_prompt", ["name": "detector.system"])
        #expect(text.contains("QuestionDetector.swift") && text.contains("needsAnswer"))
        (text, err) = try call(server, "get_prompt", ["name": "nope"])
        #expect(err)
        (text, _) = try call(server, "get_insights")
        #expect(text.contains("| abc · prompts p0 |"))
        (text, _) = try call(server, "get_copilot_qa", ["session_id": String(r.id.uuidString.prefix(8))])
        #expect(text.contains("No QA review yet") && text.contains("Trace digest"))
    }

    @Test func detectionReplayToolFixesTheMissedQuestion() throws {
        useFreshDataDir()
        _ = seed()
        let server = MCPServer(tools: MCPTools(llmOverride: FakeLLM(delay: .zero)))
        let (text, err) = try call(server, "run_detection_replay", ["session_id": "last", "labeled_only": true])
        #expect(!err)
        #expect(text.contains("Fixed: 1"))
    }

    @Test func replayerTurnEndCasesDoesNotInvertLabelAfterEarlyReplace() {
        var b = TraceBuilder()
        let u = UUID()
        let earlyID = UUID()
        let finalID = UUID()
        b.utterance(.interviewer, "How would you design a distributed rate limiter across regions?", from: 1, to: 12, id: u)
        b.add(TraceType.detectResult, at: 5, [
            "utterance": .id(u), "action": "answered", "question": "How would you design a rate limiter?",
            "mode": "systemDesign", "isFollowUp": false, "early": true, "answer": .id(earlyID),
        ])
        b.add(TraceType.answerStart, at: 5.1, answer: earlyID, [
            "kind": "answer", "mode": "systemDesign", "question": "How would you design a rate limiter?", "trigger": "early",
        ])
        b.add(TraceType.answerCancelled, at: 6.5, answer: earlyID, ["supersededBy": .id(finalID)])
        b.add(TraceType.detectResult, at: 13.5, [
            "utterance": .id(u), "action": "answered",
            "question": "How would you design a distributed rate limiter across regions?",
            "mode": "systemDesign", "isFollowUp": false, "answer": .id(finalID),
        ])
        b.add(TraceType.answerStart, at: 13.6, answer: finalID, [
            "kind": "answer", "mode": "systemDesign",
            "question": "How would you design a distributed rate limiter across regions?", "trigger": "turnEnd",
        ])

        var record = RecordedSession(record: nil, timeline: b.timeline).record
        record.endReason = .completed
        record.flags = [
            SessionFlag(at: b.at(5.1), source: .auto, category: .wrongQuestion, signal: "supersededQuickly", answerID: earlyID),
        ]
        let cases = Replayer.turnEndCases(RecordedSession(record: record, timeline: b.timeline))
        #expect(cases.first(where: { $0.utterance.id == u })?.expected == nil)
    }

    @Test func transcriptImportSetsCandidateRespondedSinceLastAnswer() {
        func words(_ text: String, start: TimeInterval, speaker: String) -> [TranscriptImport.Word] {
            text.split(separator: " ").enumerated().map { idx, tok in
                let t = start + Double(idx) * 0.25
                return TranscriptImport.Word(text: String(tok), start: t, end: t + 0.2, speaker: speaker)
            }
        }
        let sample =
            words("Tell me about your payments pipeline?", start: 0, speaker: "speaker_0")
            + words("I led the migration to partitioned Kafka topics and cut checkout p99 latency in half.", start: 3, speaker: "speaker_1")
            + words("Could you clarify how you partitioned those topics?", start: 10, speaker: "speaker_0")
            + words("We hashed the merchant identifier with monotonic sequence keys and bounded per partition lag alerts.", start: 14, speaker: "speaker_1")

        let imported = TranscriptImport.cases(name: "interview", words: sample, candidate: "speaker_1")
        #expect(imported.cases.count == 2)
        #expect(imported.cases[0].candidateRespondedSinceLastAnswer == false)
        #expect(imported.cases[1].candidateRespondedSinceLastAnswer == true)
    }

    @Test func improvePromptRenders() throws {
        useFreshDataDir()
        let out = try #require(MCPServer().handle(#"{"jsonrpc":"2.0","id":1,"method":"prompts/get","params":{"name":"improve_copilot","arguments":{"focus":"latency"}}}"#))
        #expect(out.contains("run_detection_replay") && out.contains("Focus on: latency"))
    }

    @Test func runReportAvoidsDirectoryCollision() throws {
        useFreshDataDir()
        let first = try RunReport.write(markdown: "# 1", json: Data("{}".utf8), kind: "eval")
        let second = try RunReport.write(markdown: "# 2", json: Data("{}".utf8), kind: "eval")
        #expect(first != second && FileManager.default.fileExists(atPath: second.appendingPathComponent("results.json").path))
    }
}
}
