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

    init(transcript: Transcript) { self.transcript = transcript }

    func start(settings: AppSettings) async throws {
        self.settings = settings
        guard await MicCapture.requestPermission() else { throw AudioError.micDenied }

        try await startEngines(useDeepgram: wantsDeepgram)

        let mic = MicCapture(echoCancellation: settings.echoCancellation)
        mic.onBuffer = { [weak self, slot = slots[.me]!] buffer in
            slot.engine?.append(buffer)
            self?.recordLevel(buffer, .me)
        }
        try mic.start()
        self.mic = mic
        micOK = true

        let system = SystemAudioTap()
        system.onBuffer = { [weak self, slot = slots[.interviewer]!] buffer in
            slot.engine?.append(buffer)
            self?.recordLevel(buffer, .interviewer)
        }
        do {
            try system.start()
            self.system = system
            systemAudioOK = true
        } catch {
            systemAudioOK = false
            onNotice?(.warning, error.localizedDescription)
        }

        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.publishLevels() }
        }
        running = true
    }

    func stop() async {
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
                if useDeepgram && settings.stt == .auto {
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
        if settings.stt == .auto, engineName == "Deepgram" {
            switchingToLocal = true
            onNotice?(.warning, "Lost Deepgram connection. Switched to on-device speech.")
            Task {
                for slot in slots.values {
                    let old = slot.engine
                    slot.engine = nil
                    await old?.stop()
                }
                do { try await startEngines(useDeepgram: false) } catch {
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
        for speaker in [Speaker.me, .interviewer] {
            let target = min(1, (snapshot[speaker] ?? 0) * 6)
            levels[speaker] = max(target, (levels[speaker] ?? 0) * 0.6)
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
