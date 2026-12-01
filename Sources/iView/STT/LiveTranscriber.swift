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

    @ObservationIgnored var onNotice: ((AppState.Notice.Kind, String) -> Void)?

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

    init(transcript: Transcript) { self.transcript = transcript }

    func start(settings: AppSettings) async throws {
        self.settings = settings
        guard audioEnabled else {
            engineName = "No audio"
            running = true
            Trace.log(TraceType.sttEngine, ["state": "started", "engine": "none", "mic": false, "systemAudio": false])
            return
        }
        guard await MicCapture.requestPermission() else { throw AudioError.micDenied }

        try await startEngines(useDeepgram: wantsDeepgram)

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
        Trace.log(TraceType.sttEngine, ["state": "started", "engine": .string(engineName), "mic": .bool(micOK),
                                        "systemAudio": .bool(systemAudioOK), "stt": .string(settings.stt.rawValue)])
        Log.info(.stt, "Transcription started with \(engineName)")
        lastLoud = [.me: Date(), .interviewer: Date()]
        silentSince = [:]
        heardAny = []

        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.publishLevels() }
        }
        running = true
    }

    func stop() async {
        if running { Trace.log(TraceType.sttEngine, ["state": "stopped", "engine": .string(engineName)]) }
        levelTimer?.invalidate()
        levelTimer = nil
        mic?.stop()
        system?.stop()
        mic = nil
        system = nil
        for slot in slots.values {
            let engine = slot.engine
            slot.engine = nil
            await engine?.stop()
        }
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
        let keepDeepgram = engineName == "Deepgram"
        self.settings = settings
        switchingToLocal = true // blocks fallback handling while engines restart
        defer { switchingToLocal = false }
        for slot in slots.values {
            let old = slot.engine
            slot.engine = nil
            await old?.stop()
        }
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
        case .deepgram, .auto: Keychain.get(.deepgram) != nil
        }
    }

    private func startEngines(useDeepgram: Bool) async throws {
        if settings.stt == .deepgram && Keychain.get(.deepgram) == nil {
            throw STTError.deepgramKeyMissing
        }
        for speaker in [Speaker.me, .interviewer] {
            let engine: STTEngine
            if useDeepgram, let key = Keychain.get(.deepgram) {
                engine = DeepgramEngine(apiKey: key, language: settings.language)
            } else {
                engine = AppleSpeechEngine(language: settings.language)
            }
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
                if useDeepgram && settings.stt == .auto {
                    // Stop engines already started for the other speaker before switching every stream.
                    for slot in slots.values {
                        let started = slot.engine
                        slot.engine = nil
                        await started?.stop()
                    }
                    Trace.log(TraceType.sttEngine, ["state": "fallback", "from": "Deepgram", "error": .string(error.localizedDescription)])
                    Log.warning(.stt, "Deepgram unavailable, falling back to on-device: \(error.localizedDescription)")
                    onNotice?(.warning, "Deepgram unavailable (\(error.localizedDescription)). Using on-device speech.")
                    try await startEngines(useDeepgram: false)
                    return
                }
                throw error
            }
            slots[speaker]!.engine = engine
            engineName = engine.name
        }
    }

    /// Mid-session failure (network drop): fall back to on-device if allowed.
    private func engineFailed(_ error: Error) {
        guard running, !switchingToLocal else { return }
        Trace.log(TraceType.sttEngine, ["state": "lost", "engine": .string(engineName), "error": .string(error.localizedDescription)])
        Log.error(.stt, "\(engineName) failed mid-session: \(error.localizedDescription)")
        if settings.stt == .auto, engineName == "Deepgram" {
            switchingToLocal = true
            onNotice?(.warning, "Lost Deepgram connection. Switched to on-device speech.")
            Task {
                for slot in slots.values {
                    let old = slot.engine
                    slot.engine = nil
                    await old?.stop()
                }
                do {
                    try await startEngines(useDeepgram: false)
                    Trace.log(TraceType.sttEngine, ["state": "fallback", "from": "Deepgram", "engine": .string(engineName)])
                } catch {
                    Trace.log(TraceType.sttEngine, ["state": "error", "error": .string(error.localizedDescription)])
                    onNotice?(.error, "Transcription stopped: \(error.localizedDescription)")
                }
                switchingToLocal = false
            }
        } else {
            onNotice?(.error, "Transcription error: \(error.localizedDescription)")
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
        let now = Date()
        for speaker in [Speaker.me, .interviewer] {
            let target = min(1, (snapshot[speaker] ?? 0) * 6)
            levels[speaker] = max(target, (levels[speaker] ?? 0) * 0.6)
            trackSilence(speaker, loud: target > Self.silenceThreshold, now: now)
        }
    }

    // MARK: Silence watch (a dead audio channel is the most common cause of a missed question)

    static let silenceThreshold: Float = 0.01
    /// Silence long enough to trace (Settings → Answers → Automatic flags; never under 15 s).
    private var silenceReportAfter: TimeInterval { max(15, settings.autoFlags.silentChannelSeconds) }
    @ObservationIgnored private var lastLoud: [Speaker: Date] = [:]
    @ObservationIgnored private var silentSince: [Speaker: Date] = [:]
    /// Channels that have carried sound at least once this session.
    @ObservationIgnored private var heardAny: Set<Speaker> = []

    private func trackSilence(_ speaker: Speaker, loud: Bool, now: Date) {
        if loud {
            if let since = silentSince.removeValue(forKey: speaker) {
                Trace.log(TraceType.audioSilent, ["speaker": .string(speaker.traceName), "state": "resumed",
                                                  "seconds": .n(Int(now.timeIntervalSince(since)))])
            }
            lastLoud[speaker] = now
            heardAny.insert(speaker)
        } else if silentSince[speaker] == nil, let last = lastLoud[speaker],
                  now.timeIntervalSince(last) >= silenceReportAfter {
            silentSince[speaker] = last
            Trace.log(TraceType.audioSilent, ["speaker": .string(speaker.traceName), "state": "silent",
                                              "since": .string(Tracer.timestamp.string(from: last)),
                                              "neverHeard": .bool(!heardAny.contains(speaker))])
            Log.warning(.audio, "No \(speaker.traceName) audio for \(Int(silenceReportAfter)) s")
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
