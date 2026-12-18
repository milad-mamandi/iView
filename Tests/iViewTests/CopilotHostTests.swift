import Testing
import Foundation
@testable import iView

/// The second adapter of `CopilotHost`: just what the copilot needs, no app, stores or audio.
@MainActor
final class TestHost: CopilotHost {
    var copilotSettings = AppSettings()
    var llm: any LLMClient = FakeLLM(delay: .zero)
    let transcript = Transcript()
    var sessionContext = SessionContext()
    var notices: [String] = []
    var answersShown = 0

    func show(_ kind: NoticeKind, _ text: String) { notices.append(text) }
    func answerWillShow() { answersShown += 1 }

    /// A copilot wired to this host, listening to its transcript.
    func copilot() -> Copilot {
        let c = Copilot(host: self)
        c.reset(context: sessionContext)
        transcript.onTurnEnd = { [weak c] u in if u.speaker == .interviewer { c?.onInterviewerTurn(u) } }
        transcript.onText = { [weak c] speaker, _, interim in if speaker == .interviewer, !interim { c?.interviewerSpoke() } }
        return c
    }

    func interviewer(_ text: String) {
        transcript.apply(.final(text), from: .interviewer)
        transcript.apply(.utteranceEnd, from: .interviewer)
    }
}

extension DataFolderTests {
/// Copilot behaviour through its host port. (These stay in the serialized suite only because the
/// copilot traces to the process-wide `Trace.current`.)
@MainActor
@Suite struct CopilotHostTests {
    init() {
        useFreshDataDir()
        Trace.current = nil // no session open: nothing an earlier test left behind
    }

    @Test func missingMicWordsNeedsAnEstablishedOneSidedConversation() {
        let transcript = Transcript()
        let start = Date()
        for offset in [0, 30, 60] {
            transcript.apply(.final("A complete question?"), from: .interviewer, at: start.addingTimeInterval(Double(offset)))
            transcript.apply(.utteranceEnd, from: .interviewer)
            let turn = transcript.utterances.last!
            #expect(transcript.missingMicWords(after: turn) == (offset == 60))
        }
        let last = transcript.utterances.last!
        transcript.apply(.interim("hello"), from: .me)
        #expect(!transcript.missingMicWords(after: last))
        transcript.apply(.final("hello"), from: .me)
        #expect(!transcript.missingMicWords(after: last))
    }

    @Test func openingChatterKeepsTheReferencePageUntilAnInterviewQuestion() async throws {
        let host = TestHost()
        let copilot = host.copilot()
        host.interviewer("Okay.")
        copilot.startAnswer(question: "How are you?", mode: .smallTalk, isFollowUp: false, trigger: .auto)
        #expect(host.answersShown == 0)
        copilot.startAnswer(question: "Tell me about your background", mode: .screening, isFollowUp: false, trigger: .early)
        try await waitUntil { copilot.current?.status == .done }
        #expect(host.answersShown == 1)
    }

    @Test func automaticFollowUpSelectsNewAnswerEvenWhenBrowsingHistory() async throws {
        let host = TestHost()
        let copilot = host.copilot()
        let first = copilot.startAnswer(question: "Describe the project", mode: .resumeDeepDive, isFollowUp: false)
        try await waitUntil { copilot.current?.status == .done }
        let next = copilot.startAnswer(question: "What was your role?", mode: .resumeDeepDive, isFollowUp: true, trigger: .auto)
        try await waitUntil { copilot.answers.last?.status == .done }
        #expect(copilot.current?.id == next && host.answersShown == 2)
        copilot.navigate(-1)
        #expect(copilot.current?.id == first)
        let newest = copilot.startAnswer(question: "What changed?", mode: .general, isFollowUp: false, trigger: .auto)
        #expect(copilot.current?.id == newest)
        try await waitUntil { copilot.current?.status == .done }
        copilot.navigate(-1)
        #expect(copilot.current?.id == next && copilot.stageIndex == 0)
    }

    @Test func automaticFollowUpAdvancesPastAnOpener() async throws {
        let host = TestHost()
        var profile = Profile()
        profile.readyAnswers = [ReadyAnswer(phase: .background, prompt: "Why Acme?", answer: "Because of the mission.")]
        host.sessionContext = SessionContext(profile: profile)
        let copilot = host.copilot()
        let first = copilot.startAnswer(question: "Why Acme?", mode: .motivation, isFollowUp: false)
        #expect(copilot.current?.instant == "Because of the mission." && copilot.current?.full == "")
        copilot.startAnswer(question: "Why now?", mode: .motivation, isFollowUp: true, trigger: .auto)
        #expect(copilot.current?.id != first)
        try await waitUntil { copilot.current?.status == .done }
    }

    @Test func answersAClearQuestionAndSkipsChatter() async throws {
        let host = TestHost()
        let copilot = host.copilot()
        host.interviewer("Tell me about a time you led a project?")
        try await waitUntil { copilot.answers.first?.status == .done }
        #expect(host.answersShown == 1 && copilot.answers[0].tier == .balanced)
        host.interviewer("okay great")
        try await Task.sleep(for: .milliseconds(50))
        #expect(copilot.answers.count == 1 && !copilot.detecting)
    }

    @Test func autoAnswerOffAndAnswerNowFallback() async throws {
        let host = TestHost()
        host.copilotSettings.autoAnswer = false
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            req.system == QuestionDetector.systemPrompt ? "not json" : FakeLLM.defaultResponse(role, req)
        })
        let copilot = host.copilot()
        host.interviewer("How would you design a rate limiter?")
        try await Task.sleep(for: .milliseconds(50))
        #expect(copilot.answers.isEmpty)
        copilot.answerNow() // the model fails: the turn is answered as said
        try await waitUntil { copilot.answers.first?.status == .done }
        #expect(copilot.answers[0].question == "How would you design a rate limiter?")
        #expect(host.notices.contains { $0.hasPrefix("Question detection failed") })
    }

    @Test func answerPromptsLeaveOutUnfinishedSpeech() async throws {
        let host = TestHost()
        let prompts = Recorder<String>()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            if role != .fast { prompts.add(req.messages.last?.text ?? "") }
            return FakeLLM.defaultResponse(role, req)
        })
        let copilot = host.copilot()
        host.transcript.apply(.final("Why do you want this job?"), from: .interviewer)
        host.transcript.apply(.interim("and also what about the"), from: .interviewer)
        copilot.startAnswer(question: "Why do you want this job?", mode: .motivation, isFollowUp: false)
        try await waitUntil { copilot.answers.first?.status == .done }
        let user = try #require(prompts.all.first)
        #expect(user.contains("INTERVIEWER: Why do you want this job?") && !user.contains("still speaking") && !user.contains("what about the"))
    }

    @Test func answersFollowTheContextTheHostGives() async throws {
        let host = TestHost()
        var p = Profile(); p.name = "Acme"; p.readyAnswers = [ReadyAnswer(phase: .background, prompt: "Why Acme?", answer: "Because of the mission.")]
        host.sessionContext = SessionContext(profile: p)
        let copilot = host.copilot()
        copilot.startAnswer(question: "Why Acme?", mode: .motivation, isFollowUp: false)
        try await waitUntil { copilot.answers.first?.status == .done }
        #expect(copilot.answers[0].instant == "Because of the mission.") // the ready answer is the first line
    }

    @Test func typedAskAndCoachUseContextAndSessionSteering() async throws {
        let host = TestHost()
        let requests = Recorder<LLMRequest>()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            requests.add(req)
            return FakeLLM.defaultResponse(role, req)
        })
        host.copilotSettings.autoAnswer = false
        let copilot = host.copilot()
        host.transcript.apply(.final("I prefer to use Supabase."), from: .me)
        host.transcript.apply(.interim("I also prefer remote"), from: .me)
        copilot.setSessionDirective("Use three bullets")
        copilot.ask("Which database?")
        try await waitUntil { copilot.current?.status == .done }
        let classification = try #require(requests.all.first { $0.system == QuestionDetector.systemPrompt })
        #expect(classification.messages.last?.text.contains("CANDIDATE: I prefer to use Supabase.") == true)
        #expect(classification.messages.last?.text.contains("LATEST INTERVIEWER TURN:\nWhich database?") == true)
        let answer = try #require(requests.all.first { $0.system.contains(AnswerPrompt.directiveInstruction) })
        #expect(answer.system.contains("Use three bullets") && answer.system.contains("preferences and constraints the candidate just stated"))
        #expect(answer.messages.last?.text.contains("CANDIDATE (still speaking): I also prefer remote") == true)

        copilot.startAnswer(question: "Screen · Analyze", mode: .general, isFollowUp: false, kind: .screen, trigger: .screen)
        try await waitUntil { copilot.current?.status == .done }
        let screen = try #require(requests.all.last { $0.system.contains("Use three bullets") })
        #expect(screen.messages.last?.text.contains("Screen · Analyze") == true)
        copilot.coach("next step")
        try await waitUntil { copilot.current?.kind == .coach && copilot.current?.status == .done }
        let coach = try #require(requests.all.first { $0.system.contains(AnswerPrompt.coachTask) })
        #expect(coach.messages.last?.text.contains("CANDIDATE REQUEST\nnext step") == true)
        #expect(coach.messages.last?.text.contains("SCREEN: Screen · Analyze") == true)
        #expect(coach.system.contains("Use three bullets"))
        copilot.setSessionDirective("")
        #expect(!copilot.answerPrompt(host.copilotSettings).system().contains("Use three bullets"))
        copilot.setSessionDirective("Short")
        copilot.reset(context: host.sessionContext)
        #expect(copilot.sessionDirective.isEmpty)
    }

    @Test func automaticDetectionCannotInterruptRefineTypedOrScreen() async throws {
        let host = TestHost()
        host.llm = FakeLLM(delay: .milliseconds(5), responder: { role, req in
            if req.system == QuestionDetector.systemPrompt { return FakeLLM.defaultResponse(role, req) }
            return Array(repeating: "These are the relevant details.", count: 12).joined(separator: " ")
        })
        let copilot = host.copilot()
        copilot.startAnswer(question: "Describe this", mode: .technical, isFollowUp: false)
        try await waitUntil { copilot.current?.status == .done }
        let original = copilot.current!.id
        copilot.refine("give me prompts")
        host.interviewer("How would you explain another topic?")
        try await waitUntil { copilot.current?.status == .done }
        #expect(copilot.answers.count == 1 && copilot.current?.id == original)
        for trigger in [AnswerTrigger.typed, .screen] {
            let id = copilot.startAnswer(question: "User request", mode: .technical, isFollowUp: false, trigger: trigger)
            longQuestionSoFar(host)
            host.transcript.apply(.utteranceEnd, from: .interviewer)
            try await waitUntil { copilot.current?.status == .done }
            #expect(copilot.current?.id == id)
        }
        #expect(copilot.answers.count == 3)
    }

    @Test func splitTurnExpansionsUpdateTheSameAnswerButNewQuestionsRemainSeparate() async throws {
        let host = TestHost()
        let copilot = host.copilot()
        host.interviewer("How would you scale the payments API?")
        try await waitUntil { copilot.current?.status == .done }
        let id = copilot.current!.id
        host.transcript.apply(.final("How would you scale the payments API and what would you change for retries?"),
                              from: .interviewer, at: Date().addingTimeInterval(-8))
        try await Task.sleep(for: .milliseconds(50))
        #expect(copilot.answers.count == 1 && !copilot.detecting)
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { copilot.current?.status == .done && copilot.current?.question.contains("retries") == true }
        #expect(copilot.answers.count == 1 && copilot.current?.id == id)
        host.transcript.apply(.final("I would start by defining our throughput and latency goals."), from: .me)
        host.interviewer("How would you scale the payments API and what would you change for retries and idempotency?")
        try await waitUntil { copilot.answers.count == 2 && copilot.current?.status == .done }
        host.interviewer("What is your preferred programming language?")
        try await waitUntil { copilot.answers.count == 3 && copilot.current?.status == .done }
    }

    @Test func splitTurnReplayRebuildsTheSameSteeredRequest() async throws {
        let tracer = tempTracer()
        Trace.current = tracer
        defer { Trace.current = nil; tracer.close() }
        let host = TestHost()
        host.copilotSettings.earlyAnswers = false
        let requests = Recorder<LLMRequest>()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            requests.add(req)
            return FakeLLM.defaultResponse(role, req)
        })
        Trace.log(TraceType.sessionStart, ["settings": .string(String(decoding: try Store.encoder.encode(host.copilotSettings), as: UTF8.self))])
        let copilot = host.copilot()
        host.interviewer("How would you scale the payments API?")
        try await waitUntil { copilot.current?.status == .done }
        copilot.setSessionDirective("Use bullet points")
        host.transcript.apply(.interim("I prefer Redis"), from: .me)
        host.interviewer("How would you scale the payments API, and how would you handle retries?")
        try await waitUntil { copilot.current?.status == .done && copilot.current?.question.contains("retries") == true }
        #expect(copilot.answers.count == 1)
        let live = try #require(requests.all.last { $0.messages.last?.text.hasPrefix("THE FULL QUESTION") == true })
        tracer.flush()
        let events = Tracer.parse(try Data(contentsOf: tracer.dir.appendingPathComponent("trace.jsonl")))
        let timeline = TraceTimeline(sessionID: tracer.sessionID, events: events, blob: {
            try? String(contentsOf: tracer.dir.appendingPathComponent("blobs/\($0).txt"), encoding: .utf8)
        })
        let recorded = RecordedSession(record: nil, timeline: timeline)
        let replay = try #require(Replayer.answerCases(recorded, flaggedOnly: false).first)
        #expect(replay.request.system == live.system)
        #expect(replay.request.messages.map(\.text) == live.messages.map(\.text))
        #expect(replay.request.maxTokens == live.maxTokens)
        #expect(replay.request.effort == live.effort)
        #expect(replay.prompt.sessionDirective == "Use bullet points")
        #expect(replay.prompt.conversation.contains("I prefer Redis"))
        let detectionCases = Replayer.turnEndCases(recorded)
        #expect(detectionCases.last?.input.lastQuestion == "How would you scale the payments API?")
    }

    @Test func aReadyAnswerNeverComesBeforeAQuizAnswer() async throws {
        let host = TestHost()
        var profile = Profile()
        profile.readyAnswers = [ReadyAnswer(phase: .background, prompt: "What does ACID stand for?", answer: "Prepared: atomicity and the rest.")]
        host.sessionContext.profile = profile
        let copilot = host.copilot()
        copilot.modeLock = .technical
        copilot.ask("What does ACID stand for?")
        try await waitUntil { copilot.answers.first?.status == .done }
        #expect(copilot.answers[0].instant.hasPrefix("Prepared"))
        copilot.modeLock = .assessment
        copilot.ask("What does ACID stand for?")
        try await waitUntil { copilot.answers.count == 2 && copilot.answers[1].status == .done }
        #expect(copilot.answers[1].instant.isEmpty)
    }

    // MARK: Early answers to long questions

    static let opening = "So we run a payments platform that handles a lot of traffic at peak,"
    static let ask = "how would you scale the read path?"

    /// The interviewer has been talking for eight seconds and is still mid-question. (One stretch of
    /// speech: a second one right after would wait out the re-check interval.)
    func longQuestionSoFar(_ host: TestHost) {
        host.transcript.apply(.final(Self.opening + " " + Self.ask), from: .interviewer, at: Date().addingTimeInterval(-8))
    }

    @Test func aLongQuestionIsAnsweredBeforeItEnds() async throws {
        let host = TestHost()
        let copilot = host.copilot()
        longQuestionSoFar(host)
        try await waitUntil { copilot.answers.first?.status == .done } // before the turn ended
        let early = copilot.answers[0]
        #expect(early.question.contains("scale the read path"))
        host.transcript.apply(.utteranceEnd, from: .interviewer) // the same question, finished
        try await Task.sleep(for: .milliseconds(80))
        #expect(copilot.answers.count == 1 && copilot.answers[0].question == early.question && copilot.answers[0].full == early.full)
    }

    @Test func aQuestionThatGrowsUpdatesTheEarlyAnswer() async throws {
        let host = TestHost()
        let prompts = Recorder<String>()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            prompts.add(req.messages.last?.text ?? "")
            return FakeLLM.defaultResponse(role, req)
        })
        let copilot = host.copilot()
        longQuestionSoFar(host)
        try await waitUntil { copilot.answers.first?.status == .done }
        let id = copilot.answers[0].id
        host.transcript.apply(.final("And what would you change for writes across three regions with strict consistency and a tight latency budget?"),
                              from: .interviewer)
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { prompts.all.contains { $0.hasPrefix("THE FULL QUESTION") } }
        try await waitUntil { copilot.answers.first?.status == .done }
        // Still one answer, rewritten in place for the whole question.
        #expect(copilot.answers.count == 1 && copilot.answers[0].id == id && copilot.answers[0].question.contains("three regions"))
    }

    @Test func aShortSecondPartStillUpdatesTheEarlyAnswer() async throws {
        let host = TestHost()
        let prompts = Recorder<String>()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            prompts.add(req.messages.last?.text ?? "")
            return FakeLLM.defaultResponse(role, req)
        })
        let copilot = host.copilot()
        longQuestionSoFar(host)
        try await waitUntil { copilot.answers.first?.status == .done }
        // Nearly the same words as the question answered (overlap over 0.7), but a second thing to answer.
        host.transcript.apply(.final("And what would you change?"), from: .interviewer)
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { prompts.all.contains { $0.hasPrefix("THE FULL QUESTION") } }
        try await waitUntil { copilot.answers.first?.status == .done }
        #expect(copilot.answers.count == 1 && copilot.answers[0].question.contains("what would you change"))
    }

    @Test func withEarlyAnswersOffTheAnswerWaitsForTheTurnEnd() async throws {
        let host = TestHost()
        host.copilotSettings.earlyAnswers = false
        let copilot = host.copilot()
        longQuestionSoFar(host)
        try await Task.sleep(for: .milliseconds(80))
        #expect(copilot.answers.isEmpty)
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { copilot.answers.first?.status == .done }
    }

    @Test func aShortTurnIsNotCheckedEarly() async throws {
        let host = TestHost()
        let copilot = host.copilot()
        host.transcript.apply(.final("How would you scale the read path of a payments platform?"), from: .interviewer)
        try await Task.sleep(for: .milliseconds(80))
        #expect(copilot.answers.isEmpty && !copilot.detecting) // under five seconds: wait for the turn to end
    }

    @Test func anEarlyAnswerStillStreamingIsRewrittenFromItsDraft() async throws {
        let host = TestHost()
        let requests = Recorder<[String]>()
        let longAnswer = Array(repeating: "I would shard reads by merchant and cache the hot keys.", count: 12).joined(separator: " ")
        host.llm = FakeLLM(delay: .milliseconds(15), responder: { role, req in
            requests.add(req.messages.map(\.text))
            if req.system == QuestionDetector.systemPrompt || role == .fast { return FakeLLM.defaultResponse(role, req) }
            return req.messages.count == 3 ? "Rewritten for the whole question." : longAnswer
        })
        let copilot = host.copilot()
        longQuestionSoFar(host)
        try await waitUntil { copilot.answers.first.map { !$0.full.isEmpty } ?? false }
        // The question grows while the early answer is still being written.
        host.transcript.apply(.final("And what about writes across three regions with strict consistency and a tight latency budget?"),
                              from: .interviewer)
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { copilot.answers.first?.full == "Rewritten for the whole question." && copilot.answers.first?.status == .done }
        #expect(copilot.answers.count == 1) // rewritten in place, not thrown away
        let update = try #require(requests.all.first { $0.count == 3 })
        #expect(longAnswer.hasPrefix(update[1]) && update[1].count < longAnswer.count) // continued from the partial draft
        #expect(update[2].hasPrefix("THE FULL QUESTION"))
    }

    @Test func answerNowTakesTheTurnOverFromAnEarlyAnswer() async throws {
        let host = TestHost()
        let copilot = host.copilot()
        longQuestionSoFar(host)
        try await waitUntil { copilot.answers.first?.status == .done }
        let early = copilot.answers[0]
        host.transcript.apply(.final("And what about writes across three regions with strict consistency?"), from: .interviewer)
        copilot.answerNow()
        try await waitUntil { copilot.answers.count == 2 && copilot.answers[1].status == .done }
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await Task.sleep(for: .milliseconds(80))
        // The early answer isn't rewritten behind the one Answer now started.
        #expect(copilot.answers.count == 2 && copilot.answers[0].full == early.full && copilot.answers[0].question == early.question)
    }

    @Test func moreSpeechWithNoQuestionInItIsNotCheckedAgain() async throws {
        let host = TestHost()
        let detections = Recorder<Int>()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            if req.system == QuestionDetector.systemPrompt { detections.add(1) }
            return FakeLLM.defaultResponse(role, req)
        })
        let copilot = host.copilot()
        copilot.earlyRecheckSeconds = 0
        host.transcript.apply(.final("So we run a payments platform that handles a lot of traffic at peak times"),
                              from: .interviewer, at: Date().addingTimeInterval(-8))
        #expect(detections.all.isEmpty)
        host.transcript.apply(.final("and the team is twelve engineers across two offices"), from: .interviewer)
        host.transcript.apply(.final("most of them on the backend side"), from: .interviewer)
        try await Task.sleep(for: .milliseconds(50))
        #expect(detections.all.isEmpty)
        host.transcript.apply(.final("so how would you scale the read path?"), from: .interviewer)
        try await waitUntil { copilot.answers.first?.status == .done }
        #expect(detections.all.count == 1 && copilot.answers[0].question.contains("read path"))
    }

    @Test func aTurnIsCheckedEarlyAtMostMaxPerTurnTimes() async throws {
        let host = TestHost()
        let detections = Recorder<Int>()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            guard req.system == QuestionDetector.systemPrompt else { return FakeLLM.defaultResponse(role, req) }
            detections.add(1)
            return #"{"needsAnswer": false, "question": "", "mode": "general", "isFollowUp": false}"#
        })
        let copilot = host.copilot()
        copilot.earlyRecheckSeconds = 0
        host.transcript.apply(.final("So we run a payments platform that handles a lot of traffic at peak times"),
                              from: .interviewer, at: Date().addingTimeInterval(-8))
        for i in 1...EarlyCheck.maxPerTurn {
            host.transcript.apply(.final("what would you do about \(i)?"), from: .interviewer)
            try await waitUntil { detections.all.count == i && !copilot.detecting }
        }
        try await Task.sleep(for: .milliseconds(50))
        host.transcript.apply(.final("and what about the rest?"), from: .interviewer)
        try await Task.sleep(for: .milliseconds(50))
        #expect(detections.all.count == EarlyCheck.maxPerTurn)
    }

    @Test func speechTooSoonAfterACheckIsCheckedLater() async throws {
        let host = TestHost()
        let copilot = host.copilot()
        copilot.earlyRecheckSeconds = 0.3
        // Eight seconds of context alone do not trigger a check.
        host.transcript.apply(.final("So we run a payments platform that handles a lot of traffic at peak times"),
                              from: .interviewer, at: Date().addingTimeInterval(-8))
        try await waitUntil { !copilot.detecting }
        #expect(copilot.answers.isEmpty)
        // The question comes right away, inside the re-check interval, and then nothing more is said.
        host.transcript.apply(.final("how would you scale the read path?"), from: .interviewer)
        try await waitUntil { copilot.answers.first?.status == .done } // checked once the interval passed
        #expect(copilot.answers[0].question.contains("read path"))
    }

    @Test func refineFailurePreservesExistingAnswer() async throws {
        struct FailAfterFirst: Error, LocalizedError { var errorDescription: String? { "rate limited" } }
        let host = TestHost()
        host.llm = FakeLLM(delay: .zero, responder: { _, _ in "First working script." })
        let copilot = host.copilot()
        copilot.startAnswer(question: "Tell me about a project", mode: .behavioral, isFollowUp: false)
        try await waitUntil { copilot.current?.status == .done }
        #expect(copilot.current?.full == "First working script.")

        struct FailingRefineLLM: LLMClient {
            func model(_ role: ModelRole) -> ModelRef { ModelRef(provider: .anthropic, model: "fake") }
            func rawStream(_ role: ModelRole, _ request: LLMRequest) -> AsyncThrowingStream<String, Error> {
                AsyncThrowingStream { $0.finish(throwing: FailAfterFirst()) }
            }
        }
        host.llm = FailingRefineLLM()
        copilot.refine("make it shorter")
        try await waitUntil { copilot.current?.status == .failed }
        #expect(copilot.current?.full == "First working script.")
        #expect(copilot.current?.error != nil)
        #expect(copilot.current?.canCopy == true)
        #expect(copilot.current?.canRefine == true)
        #expect(copilot.current?.refinements.isEmpty == true)
    }

    @Test func continueFromInstantUsesValidAlternatingRoles() {
        let prompt = AnswerPrompt(profile: nil, settings: AppSettings(), ledger: [], conversation: "",
                                  lastInterviewerLine: "", retriever: Retriever(profile: nil))
        let plan = prompt.plan(question: "How would you scale?", mode: .systemDesign, kind: .answer,
                               isFollowUp: false, previousTier: nil)
        let req = plan.continueFromInstantRequest(instant: "First line.", question: "How would you scale globally?")
        #expect(req.messages.map(\.role) == [.user, .assistant, .user])
        #expect(req.messages[1].text == "First line.")
        #expect(req.messages[2].text.hasPrefix("THE FULL QUESTION:"))
    }

    @Test func typedQuestionIsNotCancelledByInterviewerDetection() async throws {
        let host = TestHost()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            if req.system == QuestionDetector.systemPrompt, (req.messages.last?.text ?? "").contains("Design a cache") {
                return #"{"needsAnswer": true, "question": "Design a cache", "mode": "systemDesign", "isFollowUp": false}"#
            }
            return FakeLLM.defaultResponse(role, req)
        })
        let copilot = host.copilot()
        copilot.ask("Design a cache")
        host.interviewer("How did you test your last API?")
        try await waitUntil { copilot.answers.contains { $0.question == "Design a cache" && $0.status == .done } }
        #expect(copilot.answers.contains { $0.question == "Design a cache" && $0.status == .done })
    }

    @Test func verifyDoesNotTreatOkayAsOK() async throws {
        let host = TestHost()
        host.copilotSettings.verifyAnswers = true
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            if (req.messages.last?.text ?? "").contains("Reply with exactly \"OK\"") {
                return "Okay, there is a contradiction with your resume."
            }
            return FakeLLM.defaultResponse(role, req)
        })
        let copilot = host.copilot()
        copilot.startAnswer(question: "Tell me about a project", mode: .behavioral, isFollowUp: false)
        try await waitUntil { copilot.current?.verification != nil }
        #expect(copilot.current?.verification == "Okay, there is a contradiction with your resume.")
        #expect(copilot.current?.verification != CopilotAnswer.consistent)
    }

    @Test func stopStreamingCancelsActiveAnswerAndKeepsDraft() async throws {
        let tracer = tempTracer()
        Trace.current = tracer
        defer { Trace.current = nil; tracer.close() }
        let host = TestHost()
        let longAnswer = Array(repeating: "I would shard reads and add caching.", count: 15).joined(separator: " ")
        host.llm = FakeLLM(delay: .milliseconds(25), responder: { _, _ in longAnswer })
        let copilot = host.copilot()
        copilot.startAnswer(question: "How would you scale reads?", mode: .systemDesign, isFollowUp: false)
        try await waitUntil { !(copilot.current?.full.isEmpty ?? true) }
        copilot.stopStreaming()
        #expect(copilot.current?.status == .cancelled)
        #expect(!(copilot.current?.full.isEmpty ?? true))
        tracer.flush()
        let events = Tracer.parse(try Data(contentsOf: tracer.dir.appendingPathComponent("trace.jsonl")))
        #expect(events.contains { $0.type == TraceType.answerCancelled && $0["reason"]?.string == "user" })
    }

    @Test func anEarlyAnswerWithInstantOnlyContinuesFromInstantWithoutReplacing() async throws {
        let tracer = tempTracer()
        Trace.current = tracer
        defer { Trace.current = nil; tracer.close() }

        final class DelayedMainLLM: LLMClient, @unchecked Sendable {
            let mainRequests = Recorder<[String]>()
            func model(_ role: ModelRole) -> ModelRef { ModelRef(provider: .anthropic, model: "fake-\(role.rawValue)") }
            func rawStream(_ role: ModelRole, _ request: LLMRequest) -> AsyncThrowingStream<String, Error> {
                AsyncThrowingStream { cont in
                    let task = Task {
                        if role == .fast {
                            cont.yield(FakeLLM.defaultResponse(role, request))
                            cont.finish()
                            return
                        }
                        mainRequests.add(request.messages.map(\.text))
                        if (request.messages.last?.text ?? "").hasPrefix("THE FULL QUESTION:") {
                            cont.yield("Continued full answer.")
                            cont.finish()
                        } else {
                            try? await Task.sleep(for: .seconds(5))
                            cont.finish()
                        }
                    }
                    cont.onTermination = { _ in task.cancel() }
                }
            }
        }

        let host = TestHost()
        let llm = DelayedMainLLM()
        host.llm = llm
        let copilot = host.copilot()
        longQuestionSoFar(host)
        try await waitUntil { copilot.answers.first.map { !$0.instant.isEmpty && $0.full.isEmpty } ?? false }
        let id = copilot.answers[0].id
        let opening = copilot.answers[0].instant

        host.transcript.apply(.final("And what about writes across three regions with strict consistency?"), from: .interviewer)
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { copilot.answers.first?.status == .done }

        #expect(copilot.answers.count == 1)
        #expect(copilot.answers[0].id == id)
        #expect(copilot.answers[0].instant == opening)
        #expect(copilot.answers[0].full == "Continued full answer.")
        #expect(copilot.answers[0].question.contains("three regions"))

        let updateReq = try #require(llm.mainRequests.all.first { ($0.last ?? "").hasPrefix("THE FULL QUESTION:") })
        #expect(updateReq.last?.contains(opening) == true)

        tracer.flush()
        let events = Tracer.parse(try Data(contentsOf: tracer.dir.appendingPathComponent("trace.jsonl")))
        let timeline = TraceTimeline(sessionID: tracer.sessionID, events: events, blob: {
            try? String(contentsOf: tracer.dir.appendingPathComponent("blobs/\($0).txt"), encoding: .utf8)
        })
        let update = try #require(timeline.answerUpdate(of: id))
        #expect(update.fromInstant && update.draft == opening && update.question.contains("three regions"))
    }

    @Test func earlyAnswerReplacesWhenUnspokenAndModeChangesOrQuestionDrifts() async throws {
        let host = TestHost()
        let requests = Recorder<String>()
        let firstQ = "How do you know what version to upgrade to?"
        let finalQ = "How do you check which version of a Spring dependency JAR you are using?"
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            requests.add(req.messages.last?.text ?? "")
            if req.system == QuestionDetector.systemPrompt {
                let text = req.messages.last?.text ?? ""
                if text.contains("JAR") {
                    return #"{"needsAnswer": true, "question": "\#(finalQ)", "mode": "technical", "isFollowUp": false}"#
                }
                return #"{"needsAnswer": true, "question": "\#(firstQ)", "mode": "debugging", "isFollowUp": false}"#
            }
            return role == .fast ? "Check the version." : "Full script for \(req.messages.last?.text ?? "")."
        })
        let copilot = host.copilot()
        host.transcript.apply(.final("When a scanner flags a library, how do you know what version to upgrade to?"), from: .interviewer, at: Date().addingTimeInterval(-8))
        try await waitUntil { copilot.answers.first?.status == .done }
        let earlyID = copilot.answers[0].id
        #expect(copilot.answers[0].mode == .debugging && copilot.answers[0].tier == .deep)

        // Candidate hasn't spoken yet; final turn corrects mode to .technical -> replaces cleanly instead of staying in .debugging.
        host.transcript.apply(.final("of the Spring dependency JAR you are using?"), from: .interviewer)
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { copilot.answers.count == 2 && copilot.answers[1].status == .done }
        #expect(copilot.answers[1].id != earlyID)
        #expect(copilot.answers[1].mode == .technical && copilot.answers[1].tier == .balanced)
        #expect(!requests.all.contains { $0.hasPrefix("THE FULL QUESTION") })
    }

    @Test func earlyAnswerReplacesOnTopicDriftAndUpdatesModeBidirectionallyWhenSpoken() async throws {
        // 1. Unspoken drift replaces the answer cleanly even when mode stays the same.
        let driftHost = TestHost()
        driftHost.llm = FakeLLM(delay: .zero, responder: { role, req in
            if req.system == QuestionDetector.systemPrompt {
                let text = req.messages.last?.text ?? ""
                if text.contains("database is down") {
                    return #"{"needsAnswer": true, "question": "When your Kafka consumer fails to write because the database is down, how do you handle it?", "mode": "technical", "isFollowUp": false}"#
                }
                return #"{"needsAnswer": true, "question": "How do you configure Kafka producer delivery guarantees?", "mode": "technical", "isFollowUp": false}"#
            }
            return role == .fast ? "Producer acks." : "Script."
        })
        let driftCopilot = driftHost.copilot()
        driftHost.transcript.apply(.final("How do you configure Kafka producers to guarantee message delivery across services?"), from: .interviewer, at: Date().addingTimeInterval(-8))
        try await waitUntil { driftCopilot.answers.first?.status == .done }
        driftHost.transcript.apply(.final("Actually wait — when the database is down during a consumer write, how do you handle it?"), from: .interviewer)
        driftHost.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { driftCopilot.answers.count == 2 && driftCopilot.answers[1].status == .done }
        #expect(driftCopilot.answers[1].question.contains("database is down"))

        // 2. Spoken early answer still rewrites in place, and allows downgrading mode/tier from debugging -> technical.
        let spokenHost = TestHost()
        spokenHost.llm = FakeLLM(delay: .zero, responder: { role, req in
            if req.system == QuestionDetector.systemPrompt {
                let text = req.messages.last?.text ?? ""
                if text.contains("dependency JAR") {
                    return #"{"needsAnswer": true, "question": "How do you check which version of a Spring dependency JAR you are using, and how with Maven?", "mode": "technical", "isFollowUp": false}"#
                }
                return #"{"needsAnswer": true, "question": "How do you check which version of a Spring dependency JAR you are using?", "mode": "debugging", "isFollowUp": false}"#
            }
            return role == .fast ? "Check Maven." : "- First check the Maven dependency tree in your pom."
        })
        let spokenCopilot = spokenHost.copilot()
        spokenHost.transcript.apply(.final("How do you check which version of a Spring dependency you are using?"), from: .interviewer, at: Date().addingTimeInterval(-8))
        try await waitUntil { spokenCopilot.answers.first?.status == .done }
        #expect(spokenCopilot.answers[0].mode == .debugging && spokenCopilot.answers[0].tier == .deep)

        // Candidate already started reading the bullet out loud.
        spokenCopilot.heard("First check the Maven dependency tree in your pom", interim: false)
        #expect(!spokenCopilot.covered.isEmpty)

        spokenHost.transcript.apply(.final("And what about the dependency JAR, and how with Maven?"), from: .interviewer)
        spokenHost.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { spokenCopilot.answers[0].question.contains("how with Maven") && spokenCopilot.answers[0].status == .done }
        #expect(spokenCopilot.answers.count == 1)
        #expect(spokenCopilot.answers[0].mode == .technical && spokenCopilot.answers[0].tier == .balanced)

        // 3. Same question text, unspoken, but mode corrected (.debugging -> .technical) replaces instead of keeping .debugging.
        let sameQHost = TestHost()
        let turnEnd = Recorder<Bool>()
        sameQHost.llm = FakeLLM(delay: .zero, responder: { role, req in
            if req.system == QuestionDetector.systemPrompt {
                return #"{"needsAnswer": true, "question": "What IDE are you using?", "mode": "\#(turnEnd.all.isEmpty ? "debugging" : "technical")", "isFollowUp": false}"#
            }
            return role == .fast ? "IntelliJ." : "IntelliJ IDEA."
        })
        let sameQCopilot = sameQHost.copilot()
        sameQHost.transcript.apply(.final("So we were talking about Maven and what IDE are you using?"), from: .interviewer, at: Date().addingTimeInterval(-8))
        try await waitUntil { sameQCopilot.answers.first?.status == .done }
        #expect(sameQCopilot.answers[0].mode == .debugging)
        turnEnd.add(true)
        sameQHost.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { sameQCopilot.answers.count == 2 && sameQCopilot.answers[1].status == .done }
        #expect(sameQCopilot.answers[1].mode == .technical && sameQCopilot.answers[1].tier == .balanced)
    }

    @Test func navigateAnswerSkipsStagesWhileNavigateAdvancesStage() async throws {
        let host = TestHost()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            if role == .fast { return "Start with requirements." }
            if req.messages.last?.text.contains("URL shortener") == true {
                return "## Clarify\n- Clarify scale\n\n## High-Level\n- Draw boxes"
            }
            return "- Answer two."
        })
        let c = host.copilot()
        c.startAnswer(question: "Design a URL shortener", mode: .systemDesign, isFollowUp: false)
        try await waitUntil { c.answers.first?.status == .done }
        c.startAnswer(question: "Second question", mode: .general, isFollowUp: false)
        try await waitUntil { c.answers.count == 2 && c.answers[1].status == .done }

        #expect(c.currentIndex == 1)
        c.navigateAnswer(-1)
        #expect(c.currentIndex == 0 && c.stageIndex == 0)

        c.navigate(1)
        #expect(c.currentIndex == 0 && c.stageIndex == 1)

        c.navigate(-1)
        #expect(c.currentIndex == 0 && c.stageIndex == 0)

        c.navigateAnswer(1)
        #expect(c.currentIndex == 1)
    }

    @Test func longSingleParagraphReadyAnswerIsCappedInInstantBlock() async throws {
        var profile = Profile()
        let longIntro = "I have spent the last eight years building distributed storage engines across cloud providers. "
            + "Most recently I led a team of twelve engineers re-architecting our sharded consensus layer to cut failover latency in half. "
            + "Before that I worked on streaming ETL pipelines processing over ten million events per second with strict ordering guarantees and zero data loss."
        #expect(longIntro.count > 260)
        profile.readyAnswers = [
            ReadyAnswer(phase: .introduction, prompt: "Tell me about yourself", answer: longIntro),
        ]
        let host = TestHost()
        host.sessionContext.profile = profile
        let c = host.copilot()
        c.startAnswer(question: "Tell me about yourself", mode: .motivation, isFollowUp: false)
        try await waitUntil { c.answers.first?.status == .done }
        let instant = c.answers.first?.instant ?? ""
        #expect(!instant.isEmpty && instant.count <= 260 && instant.count < longIntro.count)
    }

    @Test func splitTurnDriftRewritesFreshWithFullPlanAndNullPrevious() async throws {
        let tracer = tempTracer()
        Trace.current = tracer
        defer { Trace.current = nil }

        let host = TestHost()
        let requests = Recorder<[String]>()
        host.llm = FakeLLM(delay: .zero, responder: { role, req in
            if req.system == QuestionDetector.systemPrompt {
                let text = req.messages.last?.text ?? ""
                if text.contains("which one did you enjoy") {
                    return #"{"needsAnswer": true, "question": "Out of Atlantis and Profico, which one did you enjoy the most, and why?", "mode": "motivation", "isFollowUp": false, "continuesPreviousQuestion": true}"#
                }
                return #"{"needsAnswer": true, "question": "Out of Atlantis and Profico, can you share critical deliveries you handled?", "mode": "resumeDeepDive", "isFollowUp": false, "continuesPreviousQuestion": false}"#
            }
            requests.add(req.messages.map(\.text))
            if role == .fast { return "First opener." }
            return req.messages.last?.text.contains("which one did you enjoy") == true
                ? "I enjoyed Yalantis the most."
                : "On critical deliveries at Profico..."
        })
        let c = host.copilot()
        host.transcript.apply(.final("Out of your experiences at Atlantis and Profico, it was twenty"), from: .interviewer)
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { c.answers.count == 1 && c.answers[0].status == .done }
        let id = c.answers[0].id

        // Second fragment shifts topic/mode before the candidate speaks.
        host.transcript.apply(.final("it was 2021, which one did you enjoy the most?"), from: .interviewer)
        host.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { c.answers[0].question.contains("enjoy the most") && c.answers[0].status == .done }

        #expect(c.answers.count == 1 && c.answers[0].id == id)
        #expect(c.answers[0].mode == .motivation)
        #expect(c.answers[0].instant.isEmpty)
        #expect(c.answers[0].full == "I enjoyed Yalantis the most.")
        // Fresh plan.full used — not updateRequest carrying the wrong first-fragment draft.
        #expect(!requests.all.contains { $0.count == 3 && $0[1].contains("critical deliveries") })

        tracer.flush()
        let events = Tracer.parse((try? Data(contentsOf: tracer.dir.appendingPathComponent("trace.jsonl"))) ?? Data())
        let update = try #require(events.last { $0.type == TraceType.answerUpdate && $0.answerID == id })
        #expect(update["splitTurn"]?.bool == true)
        #expect(update["previous"] == .null)
    }
}
}
