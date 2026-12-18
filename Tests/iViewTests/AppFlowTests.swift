import Testing
import Foundation
@testable import iView

@MainActor
func waitUntil(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { Issue.record("Timed out waiting"); return }
        try await Task.sleep(for: .milliseconds(20))
    }
}

extension DataFolderTests {
/// A whole session through the real app state, with a scripted model and no audio.
@MainActor
@Suite struct AppFlowTests {
    @Test func sessionIsSavedWithTraceFlagsAndSignals() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(1))
        app.transcriber.audioEnabled = false

        app.startSession()
        try await waitUntil { app.transcriber.running }
        let id = try #require(app.currentSessionID)
        #expect(app.sessions.session(id)?.inProgress == true)

        // A clear question gets answered automatically.
        app.transcript.apply(.final("Tell me about a time you led a project?"), from: .interviewer)
        app.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { app.copilot.answers.first?.status == .done }

        // A fragment auto-detect skips; the candidate presses Answer now.
        app.transcript.apply(.final("and the outcome."), from: .interviewer)
        app.transcript.apply(.utteranceEnd, from: .interviewer)
        app.copilot.answerNow()
        try await waitUntil { app.copilot.answers.count == 2 && app.copilot.answers[1].status == .done }

        app.flag(source: .hotkey)
        let flag = try #require(app.flags.first)
        app.updateFlag(flag.id, category: .weakAnswer, note: "too generic")

        app.stopSession()
        try await waitUntil { app.currentSessionID == nil }

        let r = try #require(app.sessions.session(id))
        #expect(r.endReason == .completed)
        #expect(r.utterances.map(\.text) == ["Tell me about a time you led a project?", "and the outcome."])
        #expect(r.answers.count == 2)
        #expect(r.flags.contains { $0.source == .hotkey && $0.category == .weakAnswer && $0.note == "too generic" })
        #expect(r.flags.contains { $0.signal == "answerNowAfterSkip" })
        #expect(r.settingsSnapshot.contains("autoAnswer"))

        let tl = TraceTimeline.load(id)
        #expect(tl.stopped)
        #expect(Set(tl.calls.map(\.purpose)).isSuperset(of: ["detect", "instant", "full"]))
        #expect(tl.calls.allSatisfy { $0.totalMs != nil && $0.outputTokens != nil })
        #expect(tl.events.contains { $0.type == TraceType.detectSkip && $0["reason"]?.string == "lowScore" })
        #expect(tl.answers.map(\.id) == r.answers.map(\.id))
        #expect(tl.profile == nil) // no active profile in a fresh data folder

        // Nothing left to recover on the next launch.
        #expect(SessionRecovery.run(sessions: app.sessions) == 0)
    }

    @Test func aTurnHeldForTheRestOfASentenceEndsWithTheSession() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(1))
        app.transcriber.audioEnabled = false
        app.startSession()
        try await waitUntil { app.transcriber.running }
        let id = try #require(app.currentSessionID)
        app.transcript.apply(.final("So if you had to add a fourth processor to the"), from: .interviewer)
        app.transcript.apply(.utteranceEnd, from: .interviewer) // held: it ends mid-sentence
        app.stopSession()
        try await waitUntil { app.currentSessionID == nil }
        let r = try #require(app.sessions.session(id))
        #expect(r.utterances.map(\.text) == ["So if you had to add a fourth processor to the"])
        let tl = TraceTimeline.load(id)
        #expect(tl.events.contains { $0.type == TraceType.sttTurnHeld })
        #expect(tl.events.contains { $0.type == TraceType.sttTurnEnd && $0["text"]?.string == r.utterances.first?.text })
    }

    @Test func aFullScreenshotQueueIsSentWithoutAnEleventh() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(1))
        app.queuedShots = Array(repeating: LLMImage(data: Data([1, 2, 3])), count: AppState.maxScreenshots)
        app.analyzeScreen(.solve)
        try await waitUntil { app.copilot.answers.first?.status == .done }
        #expect(app.copilot.answers.first?.screenshotCount == AppState.maxScreenshots)
        #expect(app.queuedShots.isEmpty)
    }

    @Test func screenDesignQueueFlowSupportsStagesCopyAndRefinement() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(1), responder: { _, req in
            if req.messages.count > 1 {
                return "## 1 · Diagram\n```diagram\n(Client) -> [API] -> [(DB)]\n```"
            }
            return "## 1 · Clarify\n- Check QPS\n## 2 · Diagram\n```diagram\n(Client) -> [API]\n```"
        })
        app.queuedShots = [LLMImage(data: Data([1, 2, 3]))]
        app.queuedHasRegion = true
        app.analyzeScreen(.design, captureMode: .queueOnly)
        try await waitUntil { app.copilot.current?.status == .done }
        let answer = try #require(app.copilot.current)
        #expect(answer.kind == .screen && answer.mode == .systemDesign && answer.screenWasRegion)
        #expect(answer.canRefine && answer.canCopy && answer.supportsStages)
        #expect(!app.queuedHasRegion && app.queuedShots.isEmpty)

        app.copilot.refine("add database")
        try await waitUntil { app.copilot.current?.status == .done && app.copilot.current?.refinements == ["add database"] }
        #expect(app.copilot.current?.full.contains("[(DB)]") == true)
    }

    @Test func sayNextAppearsWhenTheCandidateStalls() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .zero, responder: { _, req in
            req.messages.last?.text.contains("INSTANT MODE") == true ? "Sure."
                : "- Led the payments rebuild at Acme\n- Cut checkout latency by forty percent\n- Mentored three junior engineers"
        })
        app.copilot.startAnswer(question: "Tell me about a project", mode: .behavioral, isFollowUp: false)
        try await waitUntil { app.copilot.current?.status == .done }
        let later = Date().addingTimeInterval(10)
        #expect(app.copilot.sayNext(at: later) == nil) // hasn't spoken yet
        app.copilot.heard("So yes I led the payments rebuild at Acme last year", interim: false)
        #expect(app.copilot.sayNext(at: Date()) == nil) // just made progress
        let nudge = app.copilot.sayNext(at: Date().addingTimeInterval(10))
        #expect(nudge?.contains("latency") == true)
    }

    @Test func stagedAnswersTrackTheVisibleStage() async throws {
        useFreshDataDir()
        let app = AppState()
        app.settings.twoStageAnswers = false
        app.llmOverride = FakeLLM(delay: .zero, responder: { _, _ in
            "## 1 · Clarify\n- Confirm read heavy traffic patterns\n## 2 · Estimates\n- Ten million daily active users"
        })
        app.copilot.startAnswer(question: "Design a feed", mode: .systemDesign, isFollowUp: false)
        try await waitUntil { app.copilot.current?.status == .done }
        app.copilot.heard("first confirm read heavy traffic patterns", interim: false)
        #expect(app.copilot.covered.count == 1)
        app.copilot.setStage(1)
        #expect(app.copilot.stageIndex == 1 && app.copilot.covered.isEmpty)
        app.copilot.heard("about ten million daily active users", interim: false)
        #expect(app.copilot.covered.count == 1)
    }

    @Test func autoDetectSaysWhenThereIsNoQuestion() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .zero)
        app.transcriber.audioEnabled = false
        app.startSession()
        try await waitUntil { app.transcriber.running }
        app.transcript.apply(.final("So we mostly use Kafka for our events and it scales well enough."), from: .interviewer)
        app.transcript.apply(.utteranceEnd, from: .interviewer)
        try await waitUntil { app.copilot.detectionNote != nil }
        #expect(app.copilot.detectionNote == "No question detected")
        #expect(app.copilot.answers.isEmpty)
        app.stopSession()
        try await waitUntil { app.currentSessionID == nil }
    }

    @Test func missingMicWarningClearsOnceCandidateSpeaks() {
        useFreshDataDir()
        let app = AppState()
        app.warnedAboutMissingMicWords = true
        app.transcript.apply(.interim("Hi, thanks for having me"), from: .me)
        #expect(!app.warnedAboutMissingMicWords)
    }

    @Test func emptySessionsAreStillSaved() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(1))
        app.transcriber.audioEnabled = false
        app.startSession()
        try await waitUntil { app.transcriber.running }
        let id = try #require(app.currentSessionID)
        app.stopSession()
        try await waitUntil { app.currentSessionID == nil }
        let r = try #require(app.sessions.session(id))
        #expect(r.endReason == .completed && r.utterances.isEmpty)
        #expect(TraceTimeline.load(id).stopped)
    }

    @Test func dataResetAndExternalReloadPreserveSettings() throws {
        useFreshDataDir()
        let app = AppState()
        var p = app.profiles.add()
        p.name = "Target"
        app.profiles.update(p)
        app.settings.activeProfileID = p.id
        app.queuedShots = [LLMImage(data: Data([1, 2]))]
        app.priorRounds = [ContextDoc(name: "Round", text: "Q")]
        app.localFacts = LocalFacts(profile: p)

        // Writing a profile externally must not clobber settings.json even if settings.json is unreadable.
        try Data("{corrupt".utf8).write(to: AppSettings.fileURL)
        var extProfile = Profile()
        extProfile.name = "External"
        try Store.encoder.encode(extProfile).write(to: Store.dir("profiles").appendingPathComponent("\(extProfile.id.uuidString).json"))
        app.reloadExternalChanges()
        #expect(app.settings.activeProfileID == p.id)
        #expect(try String(contentsOf: AppSettings.fileURL, encoding: .utf8) == "{corrupt")

        Store.deleteAll()
        app.settings = AppSettings()
        app.dataWasReset()
        #expect(app.queuedShots.isEmpty && app.priorRounds.isEmpty && app.localFacts == nil)
    }

    @Test func applyingModelPresetPersistsAndTracesWhenRunning() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(1))
        app.transcriber.audioEnabled = false

        app.applyModelPreset(.introBudget)
        #expect(app.settings.models == ModelPreset.introBudget.models)
        #expect(AppSettings.load().models == ModelPreset.introBudget.models)

        app.startSession()
        try await waitUntil { app.transcriber.running }
        let id = try #require(app.currentSessionID)

        app.applyModelPreset(.standard)
        #expect(app.settings.models == ModelPreset.standard.models)
        #expect(AppSettings.load().models == ModelPreset.standard.models)

        app.stopSession()
        try await waitUntil { app.currentSessionID == nil }

        let tl = TraceTimeline.load(id)
        #expect(tl.events.contains {
            $0.type == TraceType.uiAction && $0["action"]?.string == "modelPreset" && $0["preset"]?.string == "default"
        })
    }

    @Test func applyingCustomModelsRestoresSavedProfilePersistsAndTraces() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(1))
        app.transcriber.audioEnabled = false

        app.settings.models[.main] = ModelRef(provider: .openai, model: "gpt-5")
        let custom = app.settings.models
        app.applyModelPreset(.standard)
        #expect(app.settings.models == ModelPreset.standard.models)
        #expect(app.settings.customModels == custom)
        #expect(AppSettings.load().customModels == custom)

        app.startSession()
        try await waitUntil { app.transcriber.running }
        let id = try #require(app.currentSessionID)

        app.applyCustomModels()
        #expect(app.settings.models == custom)
        #expect(AppSettings.load().models == custom)

        app.stopSession()
        try await waitUntil { app.currentSessionID == nil }

        let tl = TraceTimeline.load(id)
        #expect(tl.events.contains {
            $0.type == TraceType.uiAction && $0["action"]?.string == "modelPreset" && $0["preset"]?.string == "custom"
        })
    }

    @Test func sessionStartSwitchesSystemTimeZoneToProfileAndStopRestoresIt() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(1))
        app.transcriber.audioEnabled = false
        app.settings.fetchWeather = false
        let backend = TestTimeZoneBackend(current: "America/New_York", autoActive: true)
        app.timeZoneSync.backend = backend

        var p = Profile()
        p.name = "Bucharest Role"
        p.city = "Bucharest"
        p.country = "Romania"
        _ = app.profiles.add(p)
        app.settings.activeProfileID = p.id

        // Mock sessions do not switch the Mac's timezone.
        app.startSession(mock: true)
        try await waitUntil { app.transcriber.running }
        try await Task.sleep(for: .milliseconds(40))
        #expect(backend.currentTimeZone() == "America/New_York" && backend.applied.isEmpty)
        app.endSession(.completed)
        app.isRunning = false

        // Real session switches to the profile's timezone and restores on stop.
        app.startSession()
        try await waitUntil { app.transcriber.running && backend.currentTimeZone() == "Europe/Bucharest" }
        #expect(!backend.isAutoTimeZoneActive())
        #expect(app.timeZoneSync.activeOverride?.originalTimeZone == "America/New_York")

        app.stopSession()
        try await waitUntil { app.currentSessionID == nil && !app.stopping }
        #expect(backend.currentTimeZone() == "America/New_York" && backend.isAutoTimeZoneActive())
        #expect(!app.timeZoneSync.hasPendingRestore)
    }

    @Test func didLaunchRestoresPendingSystemTimeZoneAfterCrash() async throws {
        useFreshDataDir()
        let pending = SavedTimeZone(originalTimeZone: "America/Los_Angeles", autoTimeZoneWasActive: true,
                                  appliedTimeZone: "Europe/Bucharest", savedAt: Date())
        Store.save(pending, to: SystemTimeZoneSync.restoreFileURL)

        let app = AppState()
        app.llmOverride = FakeLLM(delay: .milliseconds(1))
        app.transcriber.audioEnabled = false
        let backend = TestTimeZoneBackend(current: "Europe/Bucharest", autoActive: false)
        app.timeZoneSync.backend = backend

        app.didLaunch()
        try await waitUntil { !app.timeZoneSync.hasPendingRestore }
        #expect(backend.currentTimeZone() == "America/Los_Angeles" && backend.isAutoTimeZoneActive())
    }
}
}

private final class TestTimeZoneBackend: SystemTimeZoneBackend, @unchecked Sendable {
    private let lock = NSLock()
    let isLiveHostAllowed = true
    var current: String
    var autoActive: Bool
    var applied: [String] = []

    init(current: String, autoActive: Bool) {
        self.current = current
        self.autoActive = autoActive
    }

    func currentTimeZone() -> String { lock.withLock { current } }
    func isAutoTimeZoneActive() -> Bool { lock.withLock { autoActive } }
    func isSilentHelperInstalled() async -> Bool { true }
    func apply(timeZone: String) async throws {
        lock.withLock {
            current = timeZone
            autoActive = false
            applied.append(timeZone)
        }
    }
    func restore(timeZone: String, enableAuto: Bool) async throws {
        lock.withLock {
            current = timeZone
            autoActive = enableAuto
        }
    }
    func installSilentHelper() async throws {}
    func removeSilentHelper() async throws {}
}
