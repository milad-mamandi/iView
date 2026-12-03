import Testing
import Foundation
@testable import iView

extension DataFolderTests {
@MainActor
@Suite struct ReviewFixTests {
    @Test func startWaitsUntilTheStoppedSessionIsSaved() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .zero)
        app.transcriber.audioEnabled = false
        app.startSession()
        try await waitUntil { app.transcriber.running }
        let first = try #require(app.currentSessionID)
        app.stopSession()
        app.startSession() // pressed again before the stop finished
        #expect(!app.isRunning)
        try await waitUntil { !app.stopping }
        #expect(app.currentSessionID == nil)
        #expect(app.sessions.session(first)?.endReason == .completed)
        #expect(TraceTimeline.load(first).stopped)
    }

    @Test func lateMicrophonePermissionCannotStartCaptureOrStopANewerSession() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .zero)
        let engines = FakeEngines()
        app.transcriber.engines = engines.engines
        var permission: CheckedContinuation<Bool, Never>?
        app.transcriber.microphonePermission = { await withCheckedContinuation { permission = $0 } }
        app.startSession()
        try await waitUntil { permission != nil }
        let firstStartup = app.startupTask
        app.stopSession()
        try await waitUntil { !app.stopping }
        app.transcriber.audioEnabled = false
        app.startSession()
        let second = try #require(app.currentSessionID)
        try await waitUntil { app.transcriber.running }
        permission?.resume(returning: true)
        await firstStartup?.value
        #expect(engines.made.isEmpty && app.currentSessionID == second && app.isRunning)
        app.stopSession()
        try await waitUntil { !app.stopping }
    }

    @Test func completedTraceRecoversMissingRecordExactlyOnce() {
        useFreshDataDir()
        let store = SessionStore()
        let tracer = Tracer(sessionID: UUID())
        tracer.log(TraceType.sessionStart, ["profileName": "Sample"])
        tracer.log(TraceType.sessionStop, ["reason": "completed"])
        tracer.close()
        #expect(SessionRecovery.run(sessions: store) == 1)
        #expect(store.session(tracer.sessionID)?.endReason == .completed)
        #expect(store.session(tracer.sessionID)?.profileName == "Sample")
        #expect(SessionRecovery.run(sessions: store) == 0)
        #expect(TraceTimeline.load(tracer.sessionID).events.filter { $0.type == TraceType.sessionStop }.count == 1)
    }

    @Test func cancelledTypedQuestionsCannotStartAnswers() async throws {
        useFreshDataDir()
        let host = TestHost()
        host.llm = FakeLLM(delay: .milliseconds(10))
        let copilot = host.copilot()
        copilot.ask("First question")
        await Task.yield()
        copilot.ask("Second question")
        try await waitUntil { copilot.current?.status == .done }
        #expect(copilot.answers.map(\.question) == ["Second question"])
        copilot.ask("Prior session")
        await Task.yield()
        copilot.reset(context: host.sessionContext)
        try await Task.sleep(for: .milliseconds(150))
        #expect(copilot.answers.isEmpty && !copilot.detecting)
    }

    @Test func lateAutofillKeepsUserEdits() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(40), responder: { _, request in
            request.system == ProfileAutofill.system ? #"{"company":"Original","targetRole":"Engineer"}"# : "{}"
        })
        let id = app.createQuickProfile(resume: ("cv.txt", "Sample Resume"), job: "", jobURL: "", extras: [], notes: "")
        await Task.yield()
        var profile = try #require(app.profiles.profile(id))
        profile.company = "User edit"
        profile.companyNotes = "Keep this"
        app.profiles.update(profile)
        try await waitUntil { !app.setupInProgress.contains(id) && !app.readyInProgress.contains(id) }
        let result = try #require(app.profiles.profile(id))
        #expect(result.company == "User edit" && result.companyNotes == "Keep this" && result.targetRole == "Engineer")
    }

    @Test func refinementReplacesFactsAndCancelsTheOldVerification() async throws {
        useFreshDataDir()
        let host = TestHost()
        host.copilotSettings.verifyAnswers = true
        host.llm = FakeLLM(delay: .milliseconds(5), responder: { _, request in
            let message = request.messages.last?.text ?? ""
            if message.contains("PROPOSED ANSWER:") {
                return message.contains("20%") ? "OK" : String(repeating: "obsolete ", count: 40)
            }
            return request.messages.count > 1 ? "Improved by ⟦20%⟧." : "Improved by ⟦30%⟧."
        })
        let copilot = host.copilot()
        copilot.startAnswer(question: "What improved?", mode: .behavioral, isFollowUp: false)
        try await waitUntil { copilot.current?.status == .done }
        #expect(copilot.ledger.contains { $0.detail.contains("30%") })
        copilot.refine("Correct the result")
        try await waitUntil { copilot.current?.verification == CopilotAnswer.consistent }
        try await Task.sleep(for: .milliseconds(240))
        #expect(copilot.current?.verification == CopilotAnswer.consistent)
        #expect(copilot.ledger.contains { $0.detail.contains("20%") })
        #expect(!copilot.ledger.contains { $0.detail.contains("30%") })
    }

    @Test func emptyRewriteKeepsTheLastReadableScript() async throws {
        useFreshDataDir()
        let host = TestHost()
        host.llm = FakeLLM(delay: .zero, responder: { _, _ in "Original script" })
        let copilot = host.copilot()
        copilot.startAnswer(question: "Question?", mode: .general, isFollowUp: false)
        try await waitUntil { copilot.current?.status == .done }
        host.llm = FakeLLM(delay: .zero, responder: { _, _ in " " })
        copilot.refine("Shorter")
        try await waitUntil { copilot.current?.status == .failed }
        #expect(copilot.current?.full == "Original script")
    }

    @Test func aPriceChangeWhileLoadingUsesNewPrices() async throws {
        useFreshDataDir()
        let tracer = Tracer(sessionID: UUID())
        tracer.log(TraceType.llmCall, ["call": "c", "model": "sample", "provider": "anthropic"])
        tracer.log(TraceType.llmDone, ["call": "c", "inputTokens": 1000000])
        tracer.close()
        let cache = SessionCosts()
        cache.ensure([tracer.sessionID], prices: PriceBook(overrides: ["sample": ModelPrice(1, 1)]))
        cache.ensure([tracer.sessionID], prices: PriceBook(overrides: ["sample": ModelPrice(2, 2)]))
        try await waitUntil { cache.cost(tracer.sessionID) != nil }
        #expect(cache.cost(tracer.sessionID)?.models == 2)
    }

    @Test func ownWritesAreNotExternalChanges() throws {
        useFreshDataDir()
        let store = SessionStore()
        let before = Store.watchedFiles()
        let r = SessionRecord(startedAt: Date(), endedAt: Date(), profileID: nil, profileName: "P", role: "", company: "",
                              language: "en-US", utterances: [], answers: [], ledger: [])
        store.save(r) // this process: ignored
        let afterOwn = Store.watchedFiles()
        #expect(Store.externalChanges(from: before, to: afterOwn).isEmpty)
        // Another process (MCP) writes a profile.
        let other = Store.dir("profiles").appendingPathComponent("\(UUID().uuidString).json")
        try Data(#"{"name":"From Claude"}"#.utf8).write(to: other)
        let changed = Store.externalChanges(from: afterOwn, to: Store.watchedFiles())
        #expect(changed == [other.standardizedFileURL.path])
    }

    @Test func recoveryLeavesFinishedSessionsAlone() {
        useFreshDataDir()
        let store = SessionStore()
        let t = Tracer(sessionID: UUID())
        t.log(TraceType.sessionStart) // trace without a stop…
        t.close()
        var r = SessionRecord(startedAt: Date(), endedAt: Date(), profileID: nil, profileName: "P", role: "", company: "",
                              language: "en-US", utterances: [], answers: [], ledger: [])
        r.id = t.sessionID
        store.save(r) // …but its record is finished, so the trace isn't parsed or touched
        #expect(SessionRecovery.run(sessions: store) == 0)
        #expect(!TraceTimeline.load(t.sessionID).stopped)
    }
}
}

struct CutOffAnswerTests {
    @Test func cutOffAnswersStayCancelledAndAreNotReplayed() {
        var b = TraceBuilder()
        b.utterance(.interviewer, "Tell me about a conflict?", from: 1, to: 3)
        let a = UUID()
        b.add(TraceType.answerStart, at: 4, answer: a, ["kind": "answer", "mode": "behavioral", "question": "Conflict", "trigger": "auto"])
        let partial = b.blob("At Acme I")
        b.add(TraceType.answerCancelled, at: 5, answer: a, ["supersededBy": .id(UUID()), "chars": 9, "full": partial])
        let tl = b.timeline
        #expect(tl.answers.first?.status == .cancelled)
        let record = RecordedSession(record: nil, timeline: tl).record
        #expect(record.answers.first?.status == .cancelled)
        #expect(Replayer.answerCases(RecordedSession(record: record, timeline: tl), flaggedOnly: false).isEmpty)
        #expect(LedgerBuilder.ledger(before: Date.distantFuture, answers: [{
            var x = CopilotAnswer(kind: .answer, question: "q", mode: .behavioral); x.full = "I ⟦led ten people⟧."; x.status = .cancelled; return x
        }()], profile: nil).isEmpty)
        #expect(record.markdown().contains("cut off by the next question"))
    }

    @Test func formerlyInlinePromptsAreRegistered() {
        for name in ["detector.answerNow", "report.output", "qa.output", "judge.compare", "judge.grade"] {
            #expect(PromptRegistry.text(name) != nil, "\(name)")
        }
    }
}
