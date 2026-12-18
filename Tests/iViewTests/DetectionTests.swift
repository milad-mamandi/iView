import Testing
import Foundation
@testable import iView

/// `QuestionDetector.decide`: every outcome from one table, with a scripted model.
@Suite struct DetectionTests {
    static let clear = "How did you scale the payments service?"
    static let reply = #"{"needsAnswer": true, "question": "How did you scale the payments service?", "mode": "technical", "isFollowUp": true}"#
    static let noQuestion = #"{"needsAnswer": false, "question": "", "mode": "general", "isFollowUp": false}"#
    static let broken = "the model is down"

    func decide(_ turn: String, transcript: String? = nil, last: String? = nil, candidateResponded: Bool = false, answerNow: Bool = false, reply: String) async -> Detection {
        let llm = FakeLLM(delay: .zero, responder: { _, _ in reply })
        let input = QuestionDetector.Input(turn: turn, transcript: transcript ?? "INTERVIEWER: \(turn)",
                                           lastQuestion: last, candidateRespondedSinceLastAnswer: candidateResponded)
        return await QuestionDetector(llm: llm).decide(input, answerNow: answerNow)
    }

    @Test func outcomes() async {
        let answered = Detection.answered(question: Self.clear, mode: .technical, isFollowUp: true)
        #expect(await decide("okay", reply: Self.reply) == .skipped(.trivial))
        #expect(await decide("and the outcome", reply: Self.reply) == .skipped(.lowScore))
        // Answer now skips the free pre-check.
        #expect(await decide("and the outcome", answerNow: true, reply: Self.reply) == answered)
        #expect(await decide("", transcript: "", answerNow: true, reply: Self.reply) == .skipped(.emptyTranscript))
        #expect(await decide(Self.clear, reply: Self.noQuestion) == .noQuestion)
        #expect(await decide(Self.clear, reply: Self.reply) == answered)
        // The same question as the last answer's isn't answered again, unless the candidate asks.
        #expect(await decide(Self.clear, last: "How did you scale the payments service", reply: Self.reply)
            == .repeatQuestion(question: Self.clear))
        #expect(await decide(Self.clear, last: "How did you scale the payments service", answerNow: true, reply: Self.reply) == answered)
        // A re-ask after the candidate already gave a substantive turn is not suppressed as a repeat.
        #expect(await decide(Self.clear, last: "How did you scale the payments service", candidateResponded: true, reply: Self.reply) == answered)
    }

    @Test func renewedRequestAfterShortReplyIsNotSuppressed() async {
        let reask = #"{"needsAnswer":true,"question":"Are you available for a full-time role?","mode":"screening","isReask":true}"#
        let transcript = "INTERVIEWER: Are you available for a full-time role?\nCANDIDATE: Sorry?\nINTERVIEWER: Are you available for a full-time role?"
        let outcome = await decide("Are you available for a full-time role?", transcript: transcript,
                                   last: "Are you available for a full-time role?", reply: reask)
        #expect(outcome.answers)
    }

    @Test func previousScriptIsNotLabeledAsSpokenAnswer() async throws {
        let seen = Recorder<String>()
        let llm = FakeLLM(delay: .zero, responder: { _, request in
            seen.add(request.messages.last?.text ?? "")
            return Self.reply
        })
        _ = await QuestionDetector(llm: llm).decide(.init(turn: Self.clear, transcript: "INTERVIEWER: " + Self.clear,
            lastQuestion: Self.clear, candidateRespondedSinceLastAnswer: true), answerNow: false)
        let prompt = try #require(seen.all.first)
        #expect(prompt.contains(QuestionDetector.previousQuestionLabel))
        #expect(prompt.contains(QuestionDetector.candidateRespondedLabel + " yes"))
        #expect(QuestionDetector.systemPrompt.contains("What is your notice period? How-"))
    }

    @Test func earlyDriftAndCandidateTurnReaskInput() {
        #expect(!QuestionDetector.earlyDrift(
            early: "How would you scale the read path?",
            full: "How would you scale the read path, and what about writes?"
        ))
        #expect(QuestionDetector.earlyDrift(
            early: "If you want to guarantee Kafka message delivery, how do you configure it?",
            full: "While trying to process a consumer message, the database is down — how do you handle it?"
        ))

        let t0 = Date()
        let ans = CopilotAnswer(kind: .answer, question: "Which version are you using?", mode: .technical, createdAt: t0)
        let shortMe = Utterance(speaker: .me, text: "Sure, okay.", start: t0.addingTimeInterval(2), end: t0.addingTimeInterval(3))
        let reask = Utterance(speaker: .interviewer, text: "How do you find out which version?", start: t0.addingTimeInterval(20), end: t0.addingTimeInterval(22))
        #expect(!QuestionDetector.input(turn: reask, conversation: [shortMe, reask], answers: [ans]).candidateRespondedSinceLastAnswer)

        let longMe = Utterance(speaker: .me, text: "First I look at the scanner finding and check whether it is direct.", start: t0.addingTimeInterval(4), end: t0.addingTimeInterval(15))
        #expect(QuestionDetector.input(turn: reask, conversation: [shortMe, longMe, reask], answers: [ans]).candidateRespondedSinceLastAnswer)
    }

    @Test func askingForMoreIsNeverSkippedAsARepeat() async {
        let last = "What challenges did you face scaling the payments service?"
        let more = #"{"needsAnswer": true, "question": "What other challenges did you face scaling the payments service?", "mode": "behavioral", "isFollowUp": true}"#
        let answered = Detection.answered(question: "What other challenges did you face scaling the payments service?", mode: .behavioral, isFollowUp: true)
        #expect(await decide("What else?", last: last, reply: more) == answered)
        #expect(await decide("Anything else", last: last, reply: more) == answered) // no "?", short: still classified
        #expect(await decide("Any other challenges there", last: last, reply: more) == answered)
        // The same question asked again is still a repeat.
        #expect(await decide("So what challenges did you face scaling it", last: last, reply: more)
            == .repeatQuestion(question: "What other challenges did you face scaling the payments service?"))
        #expect(!QuestionDetector.asksForMore("We'll get back to you else we'd lose time"))
    }

    @Test func whatCountsAsAskingForMore() {
        for more in ["What else?", "Anything else", "Any others?", "Others?", "Any more?", "What more could you do there?",
                     "One more example?", "Any other challenges you hit?", "Is there more?", "any additional tools"] {
            #expect(QuestionDetector.asksForMore(more), "\(more)")
        }
        // Statements, and longer turns without a question.
        for not in ["I don't think I have anything else", "Let's talk about something else now", "We don't have any more questions",
                    "Okay, another one for you: how would you shard it?", "We'll get back to you else we'd lose time"] {
            #expect(!QuestionDetector.asksForMore(not), "\(not)")
        }
        #expect(QuestionDetector.prefilter("Anything else") == nil && QuestionDetector.prefilter("I don't have anything else") != nil)
    }

    @Test func incompleteStubFragmentsAreRejectedUnlessForced() async {
        for stub in [
            "Can you tell me which...",
            "[How has working remotely gone for you?]",
            "So you've been working, obviously, remotely. [How has working remotely gone for you?]",
            "Finally, have you had a need to make?",
            "We talked about transactions, so how do you use?",
            "How would you manage …",
            "If AI can write code for you, ...?",
            "How would you work with it? (Please restate the full question you're asking.)",
        ] {
            #expect(QuestionDetector.isIncompleteStub(stub), "\(stub)")
            let json = #"{"needsAnswer": true, "question": "\#(stub)", "mode": "technical", "isFollowUp": false}"#
            #expect(await decide("Can you tell me which", reply: json) == .noQuestion)
            #expect(await decide("Can you tell me which", answerNow: true, reply: json)
                == .answered(question: stub, mode: .technical, isFollowUp: false))
        }
        for complete in [
            "How would you deploy a real-time endpoint?",
            "Build a multi-[tenant/user] application.",
            "Why?",
            "What else?",
        ] {
            #expect(!QuestionDetector.isIncompleteStub(complete), "\(complete)")
        }
    }

    @Test func detectionTargetsTheInterviewerEvenWhenCandidateSpokeLast() async throws {
        let seen = Recorder<String>()
        let llm = FakeLLM(delay: .zero, responder: { _, request in
            seen.add(request.messages.last?.text ?? "")
            return Self.reply
        })
        let detector = QuestionDetector(llm: llm)
        var input = QuestionDetector.Input(turn: Self.clear,
                                           transcript: "INTERVIEWER: \(Self.clear)\nCANDIDATE: What about Kafka?",
                                           lastQuestion: nil, isEarlyCheck: true)
        #expect((await detector.decide(input, answerNow: false)).answers)
        let prompt = try #require(seen.all.first)
        #expect(prompt.contains("LATEST INTERVIEWER TURN:\n" + Self.clear))
        #expect(prompt.contains(QuestionDetector.earlyCheckInstruction))
        input.turn = "Finally, have you had a need to make"
        #expect(await detector.decide(input, answerNow: false) == .noQuestion)
        #expect(seen.all.count == 1)
    }

    @Test func aQuestionWithMorePartsIsNotTheSameQuestion() {
        let first = "Walk me through how you designed the ledger service at Acme for idempotency"
        #expect(QuestionDetector.parts(first) == 1)
        #expect(QuestionDetector.isSameQuestion("Can you walk me through how you designed the ledger service at Acme for idempotency?", as: first))
        let more = first + ", and what would you do differently?"
        #expect(QuestionDetector.parts(more) == 2 && QuestionDetector.isRepeat(more, of: first))
        #expect(!QuestionDetector.isSameQuestion(more, as: first))
        #expect(QuestionDetector.parts("How did you test it? And how did you roll it out?") == 3)
    }

    @Test func aFailedModelStillAnswersAClearQuestion() async {
        // The turn itself is scored and answered: not the transcript's last line.
        guard case .fallback(let q, _) = await decide(Self.clear, transcript: "INTERVIEWER: \(Self.clear)\nCANDIDATE: Sure",
                                                      reply: Self.broken) else { Issue.record("expected a fallback"); return }
        #expect(q == Self.clear)
        let statement = "So we mostly use Kafka for our events and it scales well enough."
        guard case .failed = await decide(statement, reply: Self.broken) else { Issue.record("expected a failure"); return }
        guard case .fallback(let pressed, _) = await decide(statement, answerNow: true, reply: Self.broken) else {
            Issue.record("Answer now always falls back"); return
        }
        #expect(pressed == statement)
    }

    @Test func inputSkipsRecapsAndInterimText() {
        let t0 = Date()
        let q = Utterance(speaker: .interviewer, text: "Why this company?", start: t0, end: t0)
        let me = Utterance(speaker: .me, text: "Because of the mission.", start: t0.addingTimeInterval(2), end: t0.addingTimeInterval(4))
        let answers = [CopilotAnswer(kind: .answer, question: "Why this company?", mode: .motivation),
                       CopilotAnswer(kind: .recap, question: "Recap so far", mode: .general)]
        let input = QuestionDetector.input(turn: q, conversation: [q, me], answers: answers)
        #expect(input.turn == "Why this company?")
        #expect(input.lastQuestion == "Why this company?") // the recap in between doesn't count
        #expect(input.transcript == "INTERVIEWER: Why this company?\nCANDIDATE: Because of the mission.")
        #expect(QuestionDetector.input(turn: nil, conversation: [], answers: []).turn.isEmpty)
    }

    @Test func everyDecisionSurvivesTheTrace() {
        let all: [Detection] = [
            .skipped(.autoAnswerOff), .skipped(.trivial), .skipped(.lowScore), .skipped(.emptyTranscript),
            .noQuestion, .repeatQuestion(question: "q"), .answered(question: "q", mode: .systemDesign, isFollowUp: true),
            .fallback(question: "q", error: "boom"), .failed("boom"), .unknown,
        ]
        for d in all {
            let (type, data) = d.trace(turn: "okay")
            #expect(Detection(event: TraceEvent(t: Date(), ms: 0, type: type, answerID: nil, data: data)) == d, "\(d)")
        }
        // Older traces: a fallback was an error with an answer id; superseded isn't a decision.
        let old = TraceEvent(t: Date(), ms: 0, type: TraceType.detectError, answerID: nil, data: ["error": "boom", "answer": .id(UUID())])
        #expect(Detection(event: old) == .fallback(question: "", error: "boom"))
        #expect(Detection(event: TraceEvent(t: Date(), ms: 0, type: TraceType.detectResult, answerID: nil, data: ["action": "superseded"])) == nil)
        #expect(Detection(event: TraceEvent(t: Date(), ms: 0, type: TraceType.answerStart, answerID: nil, data: [:])) == nil)
    }

    @Test func shortContextualConstraintsReachTheClassifier() async {
        let reply = #"{"needsAnswer":true,"question":"How would you deploy a new version of the model without downtime?","mode":"technical","isFollowUp":true}"#
        #expect(QuestionDetector.prefilter("Without the downtime,") == nil)
        #expect(QuestionDetector.prefilter("Without the") != nil)
        #expect(await decide("Without the downtime,", transcript: "INTERVIEWER: How would you deploy the new version?\nINTERVIEWER: Without the downtime,", reply: reply).answers)
        #expect(QuestionDetector.likelyMissedPrompt("Can you share your experience with AWS?"))
        #expect(QuestionDetector.likelyMissedPrompt("deployment types would be the best for which use case?"))
        #expect(QuestionDetector.likelyMissedPrompt("Can you automate training?"))
        #expect(QuestionDetector.likelyMissedPrompt("¿Cómo diseñarías el sistema?", language: "es"))
        #expect(!QuestionDetector.likelyMissedPrompt("Can you share your screen?"))
    }

    @Test func wordBoundaryStartersAndUnicodeQuestions() {
        #expect(QuestionDetector.heuristicScore("However, we decided to wait.") == 0)
        #expect(QuestionDetector.heuristicScore("Building systems is fun.") == 0)
        #expect(QuestionDetector.heuristicScore("Okay, so tell me about your background") >= 0.5)
        #expect(QuestionDetector.heuristicScore("你能介绍一下你的项目经验吗？") >= 0.6)
        #expect(QuestionDetector.prefilter("你能介绍一下你的项目经验吗？") == nil)
        for prompt in ["Redis?", "Euros?", "Datashift?", "Debug this race condition", "Review this pull request", "Refactor this handler",
                       "Optimize this query", "Think about two threads hitting that map"] {
            #expect(QuestionDetector.heuristicScore(prompt) >= QuestionDetector.questionScore, "\(prompt)")
            #expect(QuestionDetector.prefilter(prompt) == nil, "\(prompt)")
        }
        // Thai, Hebrew, and short non-English Latin questions pass prefilter.
        #expect(QuestionDetector.prefilter("คุณออกแบบระบบนี้อย่างไร?", language: "th-TH") == nil)
        #expect(QuestionDetector.prefilter("איך בנית את המערכת?", language: "he-IL") == nil)
        #expect(QuestionDetector.prefilter("Warum?", language: "de-DE") == nil)
        #expect(QuestionDetector.prefilter("Erzähl mir von deinem letzten Projekt.", language: "de-DE") == nil)
    }

    @Test func resultDecodesMissingOrNullQuestion() throws {
        let missing = try JSONDecoder().decode(QuestionDetector.Result.self, from: Data(#"{"needsAnswer": false}"#.utf8))
        #expect(!missing.needsAnswer && missing.question.isEmpty)
        let nullQ = try JSONDecoder().decode(QuestionDetector.Result.self, from: Data(#"{"needsAnswer": false, "question": null}"#.utf8))
        #expect(!nullQ.needsAnswer && nullQ.question.isEmpty)
    }
}

extension DataFolderTests {
/// The promise behind replay: on the same model, it makes exactly the decisions live made.
@MainActor
@Suite struct DetectionParityTests {
    @Test func replayDecidesLikeLive() async throws {
        useFreshDataDir()
        let app = AppState()
        let llm = FakeLLM(delay: .milliseconds(1))
        app.llmOverride = llm
        app.transcriber.audioEnabled = false
        app.startSession()
        try await waitUntil { app.transcriber.running }
        let id = try #require(app.currentSessionID)

        func interviewer(_ text: String) async throws {
            app.transcript.apply(.final(text), from: .interviewer)
            app.transcript.apply(.utteranceEnd, from: .interviewer)
            try await waitUntil { !app.copilot.detecting && !app.copilot.answers.contains(where: \.isActive) }
        }
        try await interviewer("Tell me about a time you led a project?")
        try await interviewer("okay great")
        app.copilot.recap()
        try await waitUntil { app.copilot.answers.count == 2 && !app.copilot.answers[1].isActive }
        try await interviewer("Tell me about a time you led a project?") // a repeat, even with the recap in between
        try await interviewer("So we mostly use Kafka for our events and it scales well enough.")
        app.stopSession()
        try await waitUntil { app.currentSessionID == nil }

        let tl = TraceTimeline.load(id)
        let cases = Replayer.detectionCases(RecordedSession(record: app.sessions.session(id), timeline: tl))
        #expect(cases.map(\.original.answers) == [true, false, false, false])
        #expect(cases[2].original == .repeatQuestion(question: "Tell me about a time you led a project?"))
        let results = await Replayer(llm: llm).replayDetection(cases)
        for r in results { #expect(r.new == r.c.original, "\(r.c.utterance.text): live \(r.c.original.text), replay \(r.new.text)") }
    }

    /// A long question answered early and updated when finished: replay still decides like live, and
    /// replays the answer as the draft plus its rewrite.
    @Test func earlyAnswersReplayLikeLive() async throws {
        useFreshDataDir()
        let app = AppState()
        let llm = FakeLLM(delay: .milliseconds(1))
        app.llmOverride = llm
        app.transcriber.audioEnabled = false
        app.startSession()
        try await waitUntil { app.transcriber.running }
        let id = try #require(app.currentSessionID)

        app.transcript.apply(.final("So we run a payments platform that handles a lot of traffic at peak, how would you scale the read path?"),
                             from: .interviewer, at: Date().addingTimeInterval(-8))
        try await waitUntil { app.copilot.answers.first?.status == .done }
        app.transcript.apply(.final("And what would you change for writes across three regions with strict consistency?"), from: .interviewer)
        app.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { !app.copilot.detecting && app.copilot.answers.first?.question.contains("three regions") == true
            && app.copilot.answers.first?.status == .done }
        app.stopSession()
        try await waitUntil { app.currentSessionID == nil }

        let recorded = RecordedSession.load(try #require(app.sessions.session(id)))
        let cases = Replayer.detectionCases(recorded)
        // The early check that started the answer, then the turn's end.
        #expect(cases.map(\.earlyCheck) == [true, false] && cases.allSatisfy(\.original.answers))
        let results = await Replayer(llm: llm).replayDetection(cases)
        for r in results { #expect(r.new == r.c.original, "\(r.c.earlyCheck ? "early" : "end"): \(r.c.original.text) vs \(r.new.text)") }
        #expect(recorded.timeline.events.contains { $0["earlyOutcome"]?.string == "updated" })
        let answer = try #require(Replayer.answerCases(recorded, flaggedOnly: false).first)
        #expect(answer.update?.askedFirst.contains("read path") == true && answer.update?.draft.isEmpty == false)
        #expect(answer.request.messages.last?.text.hasPrefix("THE FULL QUESTION") == true)
        #expect(!recorded.flags.contains { $0.signal == "unansweredQuestion" })
    }
}
}
