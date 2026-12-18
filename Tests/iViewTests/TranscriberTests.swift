import Testing
import Foundation
import AVFoundation
@testable import iView

/// A speech engine that starts, fails or emits events on cue.
final class FakeSTTEngine: STTEngine {
    let name: String
    var onEvent: ((TranscriptEvent) -> Void)?
    var onError: ((Error) -> Void)?
    var startError: Error?
    private(set) var running = false

    init(name: String, startError: Error? = nil) { self.name = name; self.startError = startError }
    func start() async throws {
        if let startError { throw startError }
        running = true
    }
    var onAppend: ((AVAudioPCMBuffer) -> Void)?
    func append(_ buffer: AVAudioPCMBuffer) { onAppend?(buffer) }
    func stop() async { running = false }
}

@Suite struct EngineSlotTests {
    @Test func replaysOwnedSamplesBeforeNewAudioAndClearsOnStop() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800))
        buffer.frameLength = 800
        let samples = try #require(buffer.floatChannelData)[0]
        let slot = EngineSlot(limit: 0.25)
        let engine = FakeSTTEngine(name: "local")
        var received: [Float] = []
        engine.onAppend = { chunk in
            received.append(chunk.floatChannelData![0][0])
            if received.count == 1 {
                samples[0] = 4
                slot.append(buffer)
            }
        }

        _ = slot.detach(bufferDuringHandoff: true)
        for sample in 1...3 {
            samples[0] = Float(sample)
            slot.append(buffer)
        }
        slot.install(engine)
        samples[0] = 5
        slot.append(buffer)
        #expect(received == [2, 3, 4, 5])

        _ = slot.detach(bufferDuringHandoff: true)
        slot.append(buffer)
        _ = slot.detach(bufferDuringHandoff: false)
        slot.install(engine)
        #expect(received == [2, 3, 4, 5])
    }
}

struct FakeEngineError: LocalizedError { var errorDescription: String? { "connection refused" } }

/// Fake engines plus a record of what was made.
@MainActor
final class FakeEngines {
    var made: [FakeSTTEngine] = []
    var deepgramKey: String? = "key"
    var deepgramFails = false

    var engines: STTEngines {
        // Strong captures: a transcriber keeps its fakes alive (they don't hold it back).
        STTEngines(deepgramKey: { MainActor.assumeIsolated { self.deepgramKey } }, make: { kind, _ in
            MainActor.assumeIsolated {
                let e = kind == .onDevice ? FakeSTTEngine(name: "On-device")
                                          : FakeSTTEngine(name: "Deepgram", startError: self.deepgramFails ? FakeEngineError() : nil)
                self.made.append(e)
                return e
            }
        })
    }
}

@Suite struct SilenceWatchTests {
    @Test func reportsAQuietChannelOnceAndItsReturn() {
        let t0 = Date()
        var w = SilenceWatch(reportAfter: 45)
        w.start(at: t0)
        #expect(w.observe(.me, level: 0.5, at: t0) == nil)
        #expect(w.observe(.interviewer, level: 0, at: t0.addingTimeInterval(44)) == nil)
        #expect(w.observe(.interviewer, level: 0, at: t0.addingTimeInterval(46)) == .silent(.interviewer, since: t0, neverHeard: true))
        #expect(w.observe(.interviewer, level: 0, at: t0.addingTimeInterval(80)) == nil) // reported once
        #expect(w.observe(.interviewer, level: 0.2, at: t0.addingTimeInterval(90)) == .resumed(.interviewer, seconds: 90))
        // The mic was heard, so its silence isn't "never heard".
        #expect(w.observe(.me, level: 0, at: t0.addingTimeInterval(50)) == .silent(.me, since: t0, neverHeard: false))
    }
}

extension DataFolderTests {
@MainActor
@Suite struct TranscriberTests {
    func transcriber(_ fakes: FakeEngines, stt: STTChoice = .auto) -> (LiveTranscriber, AppSettings, [String]) {
        let t = LiveTranscriber(transcript: Transcript())
        t.useAudioDevices = false
        t.engines = fakes.engines
        var s = AppSettings()
        s.stt = stt
        return (t, s, [])
    }

    func traced(_ tracer: Tracer, state: String) -> [TraceEvent] {
        tracer.flush()
        return TraceTimeline(sessionID: tracer.sessionID, events: Tracer.parse((try? Data(contentsOf: tracer.dir.appendingPathComponent("trace.jsonl"))) ?? Data()),
                             blob: { _ in nil }).events.filter { $0.type == TraceType.sttEngine && $0["state"]?.string == state }
    }

    @Test func deepgramThatCantStartFallsBackToOnDevice() async throws {
        let tracer = tempTracer()
        Trace.current = tracer
        defer { Trace.current = nil }
        let fakes = FakeEngines()
        fakes.deepgramFails = true
        let (t, s, _) = transcriber(fakes)
        var notices: [String] = []
        t.onNotice = { _, text in notices.append(text) }
        try await t.start(settings: s)
        #expect(t.engineName == "On-device" && fakes.made.filter(\.running).count == 2)
        // Said with the "Listening" notice, not before it (where it would be replaced at once).
        let startWarnings = t.takeStartWarnings().map(\.text)
        #expect(traced(tracer, state: "fallback").count == 1 && startWarnings.contains { $0.contains("Deepgram unavailable") })
        #expect(notices.isEmpty && t.takeStartWarnings().isEmpty)
        await t.stop()
        #expect(fakes.made.allSatisfy { !$0.running })
    }

    @Test func aDroppedDeepgramConnectionSwitchesMidSession() async throws {
        let tracer = tempTracer()
        Trace.current = tracer
        defer { Trace.current = nil }
        let fakes = FakeEngines()
        let (t, s, _) = transcriber(fakes)
        try await t.start(settings: s)
        #expect(t.engineName == "Deepgram")
        // Transcription still flows from whichever engine is current.
        fakes.made[0].onEvent?(.final("Hello there"))
        fakes.made[0].onEvent?(.utteranceEnd)
        try await waitUntil { t.transcript.utterances.count == 1 }

        fakes.made[1].onError?(FakeEngineError())
        try await waitUntil { t.engineName == "On-device" }
        #expect(fakes.made.prefix(2).allSatisfy { !$0.running } && fakes.made.suffix(2).allSatisfy(\.running))
        #expect(traced(tracer, state: "lost").count == 1 && traced(tracer, state: "fallback").count == 1)
        await t.stop()
    }

    @Test func deepgramWithoutAKeyRefusesToStart() async {
        let fakes = FakeEngines()
        fakes.deepgramKey = nil
        let (t, s, _) = transcriber(fakes, stt: .deepgram)
        await #expect(throws: STTError.self) { try await t.start(settings: s) }
        #expect(fakes.made.isEmpty && !t.running)
        // Auto without a key just uses on-device.
        let (auto, a, _) = transcriber(fakes, stt: .auto)
        try? await auto.start(settings: a)
        #expect(auto.engineName == "On-device")
        await auto.stop()
    }

    @Test func aChannelThatNeverCarriesSoundIsTraced() async throws {
        let tracer = tempTracer()
        Trace.current = tracer
        defer { Trace.current = nil }
        let (t, s, _) = transcriber(FakeEngines(), stt: .onDevice)
        try await t.start(settings: s)
        let start = Date()
        t.noteLevels([.me: 0.2], at: start.addingTimeInterval(10)) // you talk; the interviewer's channel stays quiet
        t.noteLevels([.me: 0.2], at: start.addingTimeInterval(50))
        tracer.flush()
        let silent = Tracer.parse(try Data(contentsOf: tracer.dir.appendingPathComponent("trace.jsonl")))
            .filter { $0.type == TraceType.audioSilent && $0["state"]?.string == "silent" }
        #expect(silent.count == 1 && silent[0]["speaker"]?.string == Speaker.interviewer.traceName && silent[0]["neverHeard"]?.bool == true)
        await t.stop()
    }

    @Test func mockAudioOnlyTranscribesTheCandidate() async throws {
        let fakes = FakeEngines()
        let (t, settings, _) = transcriber(fakes, stt: .onDevice)
        try await t.start(settings: settings, captureInterviewer: false)
        #expect(fakes.made.count == 1)
        await t.stop()
    }

    /// A mock interview whose start really fails: nothing is left running or changed.
    @Test func aMockThatFailsToStartLeavesNothingBehind() async throws {
        useFreshDataDir()
        let app = AppState()
        let mockQuestions = Recorder<String>()
        app.llmOverride = FakeLLM(delay: .zero, responder: { role, req in
            if req.messages.last?.text == MockInterviewer.openingRequest { mockQuestions.add("opening") }
            return FakeLLM.defaultResponse(role, req)
        })
        let fakes = FakeEngines()
        fakes.deepgramKey = nil
        app.transcriber.useAudioDevices = false
        app.transcriber.engines = fakes.engines
        app.settings.stt = .deepgram // selected, but no key: the start fails

        app.mock.start(.init(speak: false))
        try await waitUntil { app.session == nil }
        #expect(!app.mock.active && !app.isRunning && app.notice?.kind == .error)
        #expect(AppSettings.load().autoAnswer && app.effectiveSettings.autoAnswer)
        try await Task.sleep(for: .seconds(1.8))
        #expect(mockQuestions.all.isEmpty)
        #expect(app.sessions.sessions.isEmpty) // the empty session is gone
    }

    @Test func resamplerDownmixesStereoAndRmsDetectsInterleavedAndInt32() throws {
        let stereoFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false))
        let stereo = try #require(AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: 480))
        stereo.frameLength = 480
        let ch = try #require(stereo.floatChannelData)
        for i in 0..<480 {
            ch[0][i] = 0
            ch[1][i] = 0.5
        }
        #expect(LiveTranscriber.rms(stereo) > 0.2)
        let resampler = AudioResampler(target: AudioResampler.speech16k)
        let downmixed = try #require(resampler.convert(stereo))
        #expect(LiveTranscriber.rms(downmixed) > 0.1)

        let interleavedFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: true))
        let interleaved = try #require(AVAudioPCMBuffer(pcmFormat: interleavedFormat, frameCapacity: 100))
        interleaved.frameLength = 100
        let iData = try #require(interleaved.floatChannelData)[0]
        for i in 0..<100 {
            iData[i * 2] = 0
            iData[i * 2 + 1] = 0.4
        }
        #expect(LiveTranscriber.rms(interleaved) > 0.2)

        let int32Format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 16_000, channels: 1, interleaved: false))
        let int32Buf = try #require(AVAudioPCMBuffer(pcmFormat: int32Format, frameCapacity: 100))
        int32Buf.frameLength = 100
        let sData = try #require(int32Buf.int32ChannelData)[0]
        for i in 0..<100 { sData[i] = Int32.max / 2 }
        #expect(LiveTranscriber.rms(int32Buf) > 0.4)
    }

    @Test func changeLanguageRevertsAndReportsWhenRestartFails() async throws {
        let fakes = FakeEngines()
        let (t, s, _) = transcriber(fakes, stt: .deepgram)
        var notices: [(NoticeKind, String)] = []
        t.onNotice = { notices.append(($0, $1)) }
        try await t.start(settings: s)
        fakes.deepgramFails = true
        var next = s
        next.language = "fr-FR"
        await t.changeLanguage(to: next)
        #expect(notices.contains { $0.0 == .error && $0.1.contains("language") })
        await t.stop()
    }

    @Test func keytermsIncludeEmployerHeadersAndModernAITerms() {
        var p = Profile()
        p.company = "Northwind365"
        p.resumeText = """
        Fabrikam – Seattle, WA
        Contoso – Vancouver, Canada
        Senior Software Engineer – Remote
        Senior Software Engineer – London
        ● Asterion AI Systems Principal Software Engineer, AI Platforms Oct 2023 – Present
        › LLM platform architecture — Designed multi-tenant RAG services
        ○ Northbridge Cloud Technologies Staff Software Engineer May 2020 – Aug 2023
        ● Acme Data Systems Data Scientist Jan 2022 – Apr 2023
        Senior AI Engineer – Yalantis | 2024 – Present
        """
        p.jobDescription = "FastAPI, Supabase, Pydantic, LangGraph, LangChain, Codex, Claude, Anthropic, DeepSeek, OpenAI, Gemini, JWT, MCP, RAG, pgvector, Ruff, Terraform, ECS, Fargate"
        let terms = Set(STTKeyterms.extract(profile: p))
        for term in ["Northwind365", "Fabrikam", "Contoso", "Asterion AI Systems", "Northbridge Cloud Technologies", "Acme Data Systems", "Yalantis", "FastAPI", "Supabase", "Pydantic", "LangGraph", "LangChain", "Codex", "Claude", "Anthropic", "DeepSeek", "OpenAI", "Gemini", "JWT", "MCP", "RAG", "pgvector", "Ruff", "Terraform", "ECS", "Fargate"] {
            #expect(terms.contains(term), "\(term)")
        }
        #expect(!terms.contains("Senior Software Engineer") && !terms.contains("Remote") && !terms.contains("London") && !terms.contains("Senior AI Engineer"))
        #expect(!terms.contains("LLM platform architecture"))
        #expect(STTKeyterms.extract(profile: p, limit: 3).count == 3)
    }

    @Test func sttKeytermsExtractsProfileTechTermsAndRespectsDeepgramModelAndCaps() {
        var profile = Profile()
        profile.targetRole = "Senior Java Backend Engineer"
        profile.jobDescription = "Experience with Spring Boot, Kafka, Kubernetes pods, Gradle, Maven, Hibernate, JPA, DTOs, JUnit, IntelliJ IDEA or Eclipse, and optimistic locking. US LLC PM."
        profile.resumeText = "Built microservices with SpringBoot, PostgreSQL, C++, C#, and GraphQL. IDE workflow."
        let project = ProjectContext(
            name: "LedgerService",
            rootPath: "/tmp/ledger",
            tree: "pom.xml",
            overview: "Uses MapStruct and Redis.",
            files: [],
            totalFilesScanned: 1,
            skippedFiles: 0
        )

        let terms = STTKeyterms.extract(profile: profile, projects: [project])
        let lower = Set(terms.map { $0.lowercased() })
        for expected in ["spring boot", "kafka", "kubernetes", "pods", "gradle", "maven", "hibernate", "jpa", "junit", "intellij", "eclipse", "optimistic locking", "ide", "c++", "c#", "mapstruct", "redis"] {
            #expect(lower.contains(expected), "Expected keyterm \(expected) in \(terms)")
        }
        for excluded in ["us", "llc", "pm"] {
            #expect(!lower.contains(excluded), "Did not expect \(excluded)")
        }
        #expect(terms.count <= STTKeyterms.maxTerms)
        #expect(terms.reduce(0) { $0 + $1.count } <= STTKeyterms.maxTotalChars)

        // Nova-3 URL includes keyterms; Nova-2 omits them.
        let nova3 = DeepgramEngine.url(language: "en-US", keyterms: terms)
        let nova3Items = URLComponents(url: nova3, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "keyterm" } ?? []
        #expect(nova3Items.count == terms.count)

        let nova2 = DeepgramEngine.url(language: "ko-KR", keyterms: terms)
        let nova2Items = URLComponents(url: nova2, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "keyterm" } ?? []
        #expect(nova2Items.isEmpty)
    }
}
}
