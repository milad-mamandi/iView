import AVFoundation
import Foundation
import Observation

/// Thread-safe holder so the audio thread can feed whichever engine is current.
private final class EngineSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var _engine: STTEngine?
    var engine: STTEngine? {
        get { lock.withLock { _engine } }
        set { lock.withLock { _engine = newValue } }
    }
}

/// Thread-safe holder for the optional session audio recorder.
private final class RecorderSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var _recorder: SessionAudioRecorder?
    var recorder: SessionAudioRecorder? {
        get { lock.withLock { _recorder } }
        set { lock.withLock { _recorder = newValue } }
    }
}

/// Runs mic → "You" and system audio → "Interviewer", each through its own STT engine.
@MainActor
@Observable
final class LiveTranscriber {
    let transcript: Transcript
    private(set) var engineName = "—"
    private(set) var levels: [Speaker: Float] = [.me: 0, .interviewer: 0]
    private(set) var running = false
    private(set) var systemAudioOK = false
    private(set) var micOK = false

    @ObservationIgnored var onNotice: ((NoticeKind, String) -> Void)?

    @ObservationIgnored private var mic: MicCapture?
    @ObservationIgnored private var system: SystemAudioTap?
    @ObservationIgnored private let slots: [Speaker: EngineSlot] = [.me: EngineSlot(), .interviewer: EngineSlot()]
    @ObservationIgnored private var settings = AppSettings()
    @ObservationIgnored private var switchingToLocal = false
    @ObservationIgnored private var levelAccumulator: [Speaker: Float] = [:]
    @ObservationIgnored private var levelTimer: Timer?
    @ObservationIgnored private let levelLock = NSLock()
    @ObservationIgnored private nonisolated(unsafe) var rawLevels: [Speaker: Float] = [:]
    @ObservationIgnored private let recorderSlot = RecorderSlot()

    /// Set before `start` to also save the audio (see `SessionAudioRecorder`).
    var recorder: SessionAudioRecorder? {
        get { recorderSlot.recorder }
        set { recorderSlot.recorder = newValue }
    }

    /// Off with `IVIEW_NO_AUDIO=1` (tests and scripted runs): sessions run on typed input only.
    @ObservationIgnored var audioEnabled = ProcessInfo.processInfo.environment["IVIEW_NO_AUDIO"] != "1"
    /// Whether to open the microphone and the system audio tap. `audioEnabled` turns transcription off
    /// altogether; this one only skips the devices (tests drive fake engines with it off).
    @ObservationIgnored var useAudioDevices = true
    @ObservationIgnored var engines = STTEngines.live
    /// Whether the running engines are Deepgram (on-device is the fallback).
    @ObservationIgnored private var onDeepgram = false
    @ObservationIgnored private var silence = SilenceWatch(reportAfter: 45)

    init(transcript: Transcript) { self.transcript = transcript }

    func start(settings: AppSettings) async throws {
        self.settings = settings
        guard audioEnabled else {
            engineName = "No audio"
            running = true
            Trace.log(TraceType.sttEngine, ["state": "started", "engine": "none", "mic": false, "systemAudio": false])
            return
        }
        if useAudioDevices {
            guard await MicCapture.requestPermission() else { throw AudioError.micDenied }
        }
        try await startEngines(useDeepgram: wantsDeepgram)
        if useAudioDevices { try startCapture() }
        Trace.log(TraceType.sttEngine, ["state": "started", "engine": .string(engineName), "mic": .bool(micOK),
                                        "systemAudio": .bool(systemAudioOK), "stt": .string(settings.stt.rawValue)])
        Log.info(.stt, "Transcription started with \(engineName)")
        silence = SilenceWatch(reportAfter: max(15, settings.autoFlags.silentChannelSeconds)) // never under 15 s
        silence.start(at: Date())

        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.publishLevels() }
        }
        running = true
    }

    private func startCapture() throws {
        let mic = MicCapture(echoCancellation: settings.echoCancellation)
        mic.onBuffer = { [weak self, slot = slots[.me]!, rec = recorderSlot] buffer in
            slot.engine?.append(buffer)
            rec.recorder?.append(buffer, from: .me)
            self?.recordLevel(buffer, .me)
        }
        try mic.start()
        self.mic = mic
        micOK = true

        let system = SystemAudioTap()
        system.onBuffer = { [weak self, slot = slots[.interviewer]!, rec = recorderSlot] buffer in
            slot.engine?.append(buffer)
            rec.recorder?.append(buffer, from: .interviewer)
            self?.recordLevel(buffer, .interviewer)
        }
        do {
            try system.start()
            self.system = system
            systemAudioOK = true
        } catch {
            systemAudioOK = false
            Trace.log(TraceType.sttEngine, ["state": "systemAudioFailed", "error": .string(error.localizedDescription)])
            Log.error(.audio, "System audio tap failed: \(error.localizedDescription)")
            onNotice?(.warning, error.localizedDescription)
        }
    }

    func stop() async {
        if running { Trace.log(TraceType.sttEngine, ["state": "stopped", "engine": .string(engineName)]) }
        levelTimer?.invalidate()
        levelTimer = nil
        mic?.stop()
        system?.stop()
        mic = nil
        system = nil
        await stopEngines()
        running = false
        micOK = false
        systemAudioOK = false
        levels = [.me: 0, .interviewer: 0]
    }

    /// Restarts both speech engines in a new language, mid-session (the toolbar's language menu).
    func changeLanguage(to settings: AppSettings) async {
        guard running, audioEnabled, settings.language != self.settings.language, !switchingToLocal else {
            self.settings = settings
            return
        }
        let keepDeepgram = onDeepgram
        self.settings = settings
        switchingToLocal = true // blocks fallback handling while engines restart
        defer { switchingToLocal = false }
        await stopEngines()
        do {
            try await startEngines(useDeepgram: keepDeepgram)
            Trace.log(TraceType.sttEngine, ["state": "languageChanged", "engine": .string(engineName), "language": .string(settings.language)])
            Log.info(.stt, "Transcription language changed to \(settings.language)")
        } catch {
            Trace.log(TraceType.sttEngine, ["state": "error", "error": .string(error.localizedDescription)])
            onNotice?(.error, "Couldn't switch transcription language: \(error.localizedDescription)")
        }
    }

    private var wantsDeepgram: Bool {
        switch settings.stt {
        case .onDevice: false
        case .deepgram, .auto: engines.deepgramKey() != nil
        }
    }

    private func stopEngines() async {
        for slot in slots.values {
            let engine = slot.engine
            slot.engine = nil
            await engine?.stop()
        }
    }

    /// Starts one engine per speaker. With Auto, a Deepgram engine that can't start falls back to on-device.
    private func startEngines(useDeepgram: Bool) async throws {
        let key = engines.deepgramKey()
        if settings.stt == .deepgram && key == nil { throw STTError.deepgramKeyMissing }
        let kind: STTEngines.Kind = useDeepgram ? key.map { .deepgram(apiKey: $0) } ?? .onDevice : .onDevice
        for speaker in [Speaker.me, .interviewer] {
            let engine = engines.make(kind, settings.language)
            engine.onEvent = { [weak self] event in
                Task { @MainActor in self?.transcript.apply(event, from: speaker) }
            }
            engine.onError = { [weak self] error in
                Task { @MainActor in self?.engineFailed(error) }
            }
            do {
                try await engine.start()
            } catch {
                await engine.stop()
                guard kind != .onDevice, settings.stt == .auto else { throw error }
                onNotice?(.warning, "Deepgram unavailable (\(error.localizedDescription)). Using on-device speech.")
                Log.warning(.stt, "Deepgram unavailable, falling back to on-device: \(error.localizedDescription)")
                try await fallBackToOnDevice(after: error)
                return
            }
            slots[speaker]!.engine = engine
            engineName = engine.name
        }
        onDeepgram = kind != .onDevice
    }

    /// Replaces every engine with on-device ones (Deepgram failed to start, or dropped mid-session).
    private func fallBackToOnDevice(after error: Error) async throws {
        await stopEngines() // including any already started for the other speaker
        try await startEngines(useDeepgram: false)
        Trace.log(TraceType.sttEngine, ["state": "fallback", "from": "Deepgram", "engine": .string(engineName),
                                        "error": .string(error.localizedDescription)])
    }

    /// Mid-session failure (network drop): fall back to on-device if allowed.
    private func engineFailed(_ error: Error) {
        guard running, !switchingToLocal else { return }
        Trace.log(TraceType.sttEngine, ["state": "lost", "engine": .string(engineName), "error": .string(error.localizedDescription)])
        Log.error(.stt, "\(engineName) failed mid-session: \(error.localizedDescription)")
        guard settings.stt == .auto, onDeepgram else {
            onNotice?(.error, "Transcription error: \(error.localizedDescription)")
            return
        }
        switchingToLocal = true
        onNotice?(.warning, "Lost Deepgram connection. Switched to on-device speech.")
        Task {
            defer { switchingToLocal = false }
            do {
                try await fallBackToOnDevice(after: error)
            } catch {
                Trace.log(TraceType.sttEngine, ["state": "error", "error": .string(error.localizedDescription)])
                onNotice?(.error, "Transcription stopped: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Levels

    private nonisolated func recordLevel(_ buffer: AVAudioPCMBuffer, _ speaker: Speaker) {
        let rms = Self.rms(buffer)
        levelLock.withLock { rawLevels[speaker] = max(rawLevels[speaker] ?? 0, rms) }
    }

    private func publishLevels() {
        let snapshot: [Speaker: Float] = levelLock.withLock {
            let s = rawLevels
            rawLevels = [:]
            return s
        }
        noteLevels(snapshot, at: Date())
    }

    /// Takes one level sample per channel (raw RMS): updates the meters and the silence watch.
    func noteLevels(_ raw: [Speaker: Float], at now: Date) {
        for speaker in [Speaker.me, .interviewer] {
            let target = min(1, (raw[speaker] ?? 0) * 6)
            levels[speaker] = max(target, (levels[speaker] ?? 0) * 0.6)
            noteSilence(silence.observe(speaker, level: target, at: now))
        }
    }

    // MARK: Silence watch

    private func noteSilence(_ change: SilenceWatch.Change?) {
        switch change {
        case .silent(let speaker, let since, let neverHeard)?:
            Trace.log(TraceType.audioSilent, ["speaker": .string(speaker.traceName), "state": "silent",
                                              "since": .string(Tracer.timestamp.string(from: since)), "neverHeard": .bool(neverHeard)])
            Log.warning(.audio, "No \(speaker.traceName) audio for \(Int(silence.reportAfter)) s")
        case .resumed(let speaker, let seconds)?:
            Trace.log(TraceType.audioSilent, ["speaker": .string(speaker.traceName), "state": "resumed", "seconds": .n(seconds)])
        case nil:
            break
        }
    }

    nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        if let data = buffer.floatChannelData {
            var sum: Float = 0
            for i in 0..<n { sum += data[0][i] * data[0][i] }
            return (sum / Float(n)).squareRoot()
        }
        if let data = buffer.int16ChannelData {
            var sum: Float = 0
            for i in 0..<n { let v = Float(data[0][i]) / 32768; sum += v * v }
            return (sum / Float(n)).squareRoot()
        }
        return 0
    }
}
