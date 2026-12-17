import AVFoundation
import Foundation
import Observation

private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// Thread-safe holder so the audio thread can feed whichever engine is current.
final class EngineSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: STTEngine?
    private var buffering = false
    private var pending: [AVAudioPCMBuffer] = []
    private var seconds = 0.0
    private var generation: UInt64 = 0
    private let limit: TimeInterval

    init(limit: TimeInterval = 10) { self.limit = limit }

    func currentGeneration() -> UInt64 { lock.withLock { generation } }

    func append(_ buffer: AVAudioPCMBuffer) {
        let live: STTEngine? = lock.withLock {
            guard buffering else { return engine }
            guard buffer.frameLength > 0, let copy = buffer.deepCopy() else { return nil }
            pending.append(copy)
            seconds += duration(copy)
            while seconds > limit, !pending.isEmpty {
                seconds -= duration(pending.removeFirst())
            }
            return nil
        }
        live?.append(buffer)
    }

    private func duration(_ buffer: AVAudioPCMBuffer) -> Double {
        Double(buffer.frameLength) / buffer.format.sampleRate
    }

    /// The session actor owns engine changes. Capture keeps queuing until replay catches up.
    @discardableResult
    func install(_ replacement: STTEngine, expectedGeneration: UInt64? = nil) -> Bool {
        while true {
            enum Action { case cancelled, installed, replay([AVAudioPCMBuffer]) }
            let action: Action = lock.withLock {
                if let expectedGeneration, generation != expectedGeneration { return .cancelled }
                guard !pending.isEmpty else {
                    engine = replacement
                    buffering = false
                    return .installed
                }
                let batch = pending
                pending = []
                seconds = 0
                return .replay(batch)
            }
            switch action {
            case .cancelled: return false
            case .installed: return true
            case .replay(let batch):
                for buffer in batch { replacement.append(buffer) }
            }
        }
    }

    @discardableResult
    func installAsync(_ replacement: STTEngine, expectedGeneration: UInt64? = nil) async -> Bool {
        let box = UncheckedBox(replacement)
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(returning: self.install(box.value, expectedGeneration: expectedGeneration))
            }
        }
    }

    func detach(bufferDuringHandoff: Bool) -> STTEngine? {
        lock.withLock {
            let previous = engine
            engine = nil
            buffering = bufferDuringHandoff
            if !bufferDuringHandoff { generation &+= 1 }
            pending = []
            seconds = 0
            return previous
        }
    }

    func detachPreservingBuffer() -> STTEngine? {
        lock.withLock {
            let previous = engine
            engine = nil
            buffering = true
            return previous
        }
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
    private(set) var micRestarting = false
    var micEchoCancellationActive: Bool { mic?.echoCancellation == true }

    @ObservationIgnored var onNotice: ((NoticeKind, String) -> Void)?

    @ObservationIgnored private var mic: MicCapture?
    @ObservationIgnored private var system: SystemAudioTap?
    @ObservationIgnored private let slots: [Speaker: EngineSlot] = [.me: EngineSlot(), .interviewer: EngineSlot()]
    @ObservationIgnored private var settings = AppSettings()
    @ObservationIgnored private var switchingToLocal = false
    @ObservationIgnored private var pendingLanguageSettings: AppSettings?
    @ObservationIgnored private var keyterms: [String] = []
    @ObservationIgnored private var levelTimer: Timer?
    @ObservationIgnored private let levelLock = NSLock()
    @ObservationIgnored private nonisolated(unsafe) var rawLevels: [Speaker: Float] = [:]
    /// Buffers received, and whether any wasn't digital silence, per channel since capture started
    /// (under `levelLock`). Real microphones and playing calls are never exactly zero.
    @ObservationIgnored private nonisolated(unsafe) var buffersSeen: [Speaker: Int] = [:]
    @ObservationIgnored private nonisolated(unsafe) var soundSeen: Set<Speaker> = []
    @ObservationIgnored private var deviceListener: DefaultDeviceListener?
    @ObservationIgnored private var micObserver: NSObjectProtocol?
    @ObservationIgnored private var healthTask: Task<Void, Never>?
    @ObservationIgnored private var startupDeviceChanges: [Speaker: String] = [:]
    @ObservationIgnored private var restartTask: [Speaker: Task<Void, Never>] = [:]
    @ObservationIgnored private var micRestartID: UUID?
    /// Recent capture restarts per channel, to stop a device that keeps changing from looping.
    @ObservationIgnored private var restarts: [Speaker: [Date]] = [:]
    @ObservationIgnored private var micStartedAt = Date.distantPast
    /// Health checks in a row that saw the tap silent while another app played audio.
    @ObservationIgnored private var silentWhilePlaying = 0
    /// Problems found while starting, shown with the "Listening" notice (see `takeStartWarnings`).
    @ObservationIgnored private var startWarnings: [(kind: NoticeKind, text: String)] = []
    /// Problems already reported this session (each is said once).
    @ObservationIgnored private var reported: Set<String> = []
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
    @ObservationIgnored var microphonePermission = MicCapture.requestPermission
    @ObservationIgnored private var captureID = UUID()
    // Accept final words while the engines drain on Stop.
    @ObservationIgnored private var transcriptID: UUID?
    @ObservationIgnored var engines = STTEngines.live
    /// Whether the running engines are Deepgram (on-device is the fallback).
    @ObservationIgnored private var onDeepgram = false
    @ObservationIgnored private var silence = SilenceWatch(reportAfter: 45)

    init(transcript: Transcript) { self.transcript = transcript }

    @ObservationIgnored private var captureInterviewer = true

    private func captures(_ speaker: Speaker) -> Bool { speaker == .me || captureInterviewer }

    func start(settings: AppSettings, captureInterviewer: Bool = true, keyterms: [String] = []) async throws {
        self.captureInterviewer = captureInterviewer
        self.keyterms = keyterms
        try Task.checkCancellation()
        let id = UUID()
        captureID = id
        transcriptID = id
        switchingToLocal = false
        pendingLanguageSettings = nil
        startWarnings = []
        self.settings = settings
        guard audioEnabled else {
            engineName = "No audio"
            running = true
            Trace.log(TraceType.sttEngine, ["state": "started", "engine": "none", "mic": false, "systemAudio": false])
            return
        }
        if useAudioDevices {
            guard await microphonePermission() else { throw AudioError.micDenied }
        }
        try await startEngines(useDeepgram: wantsDeepgram, id: id)
        try Task.checkCancellation()
        if useAudioDevices { try await startCapture(id: id) }
        try checkCapture(id)
        Trace.log(TraceType.sttEngine, ["state": "started", "engine": .string(engineName), "mic": .bool(micOK),
                                        "systemAudio": .bool(systemAudioOK), "stt": .string(settings.stt.rawValue),
                                        "defaultInputTransport": .s(micOK ? MicCapture.defaultInputTransport : nil),
                                        "keyterms": .n(keyterms.count)])
        Log.info(.stt, "Transcription started with \(engineName)")
        silence = SilenceWatch(reportAfter: max(15, settings.autoFlags.silentChannelSeconds)) // never under 15 s
        silence.start(at: Date())

        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.publishLevels() }
        }
        running = true
        for (speaker, reason) in startupDeviceChanges { scheduleRestart(speaker, reason: reason) }
        startupDeviceChanges = [:]
    }

    private func checkCapture(_ id: UUID) throws {
        try Task.checkCancellation()
        guard id == captureID else { throw CancellationError() }
    }

    private func startCapture(id: UUID) async throws {
        reported = []
        restarts = [:]
        silentWhilePlaying = 0
        levelLock.withLock { buffersSeen = [:]; soundSeen = [] }
        deviceListener = DefaultDeviceListener(
            output: { [weak self] in self?.scheduleRestart(.interviewer, reason: "output device changed") },
            input: { [weak self] in self?.scheduleRestart(.me, reason: "input device changed") })
        try startMic(voiceProcessing: settings.echoCancellation)
        if captureInterviewer { await startSystemAudio() }
        try checkCapture(id)
        watchCaptureHealth()
    }

    private func watchCaptureHealth() {
        healthTask?.cancel()
        healthTask = Task { [weak self] in
            // Early and then every few seconds until both channels have carried sound.
            var checks = 0
            while !Task.isCancelled {
                let wait = checks < 2 ? 4 : 8
                checks += 1
                try? await Task.sleep(for: .seconds(wait))
                guard let self, self.running, !Task.isCancelled else { return }
                if self.checkHealth() { return }
            }
        }
    }

    private func startMic(voiceProcessing: Bool) throws {
        stopMic()
        let mic = MicCapture(echoCancellation: voiceProcessing)
        mic.onBuffer = { [weak self, slot = slots[.me]!, rec = recorderSlot] buffer in
            slot.append(buffer)
            rec.recorder?.append(buffer, from: .me)
            self?.recordLevel(buffer, .me)
        }
        try mic.start()
        self.mic = mic
        micOK = true
        micStartedAt = Date()
        // The engine stops itself when the input device or its format changes: start it again.
        micObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: mic.engine,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Starting voice processing reconfigures the engine once: not a device change.
                guard let self, self.mic?.engine.isRunning == false || Date().timeIntervalSince(self.micStartedAt) > 2 else { return }
                self.scheduleRestart(.me, reason: "audio configuration changed")
            }
        }
    }

    private func stopMic() {
        if let micObserver { NotificationCenter.default.removeObserver(micObserver) }
        micObserver = nil
        mic?.stop()
        mic = nil
        micOK = false
    }

    private func startSystemAudio() async {
        stopSystemAudio()
        let id = captureID
        switch SystemAudioPermission.status {
        case .denied:
            report("systemAudioDenied", .error, "iView isn't allowed to record system audio, so it can't hear the interviewer. \(SystemAudioPermission.howToAllow)")
        case .unknown:
            let granted = await SystemAudioPermission.request()
            guard id == captureID, !Task.isCancelled else { return }
            if !granted, SystemAudioPermission.status == .denied {
                report("systemAudioDenied", .error, "iView isn't allowed to record system audio, so it can't hear the interviewer. \(SystemAudioPermission.howToAllow)")
            }
        case .authorized:
            break
        }
        guard !Task.isCancelled else { return }
        let system = SystemAudioTap()
        system.onFormatChange = { [weak self] in
            self?.scheduleRestart(.interviewer, reason: "system audio format changed")
        }
        system.onBuffer = { [weak self, slot = slots[.interviewer]!, rec = recorderSlot] buffer in
            slot.append(buffer)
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
            notify(.warning, error.localizedDescription)
        }
    }

    private func stopSystemAudio() {
        system?.stop()
        system = nil
        systemAudioOK = false
    }

    /// Turns off Apple's voice processing once per session when the mic produced audio buffers
    /// (so digital-silence checks didn't fire) yet yielded no transcribed words.
    @discardableResult
    func retryMicWithoutEchoCancellation() -> Bool {
        guard running, mic?.echoCancellation == true, !reported.contains("micVoiceProcessing") else { return false }
        scheduleMicWithoutEchoCancellation(reason: "no mic words with voice processing")
        return true
    }

    /// User-triggered mic restart without Apple's voice processing (echo cancellation).
    func restartMicWithoutEchoCancellation() {
        guard running else { return }
        scheduleMicWithoutEchoCancellation(reason: "manual mic retry")
    }

    private func scheduleMicWithoutEchoCancellation(reason: String) {
        reported.insert("micVoiceProcessing")
        levelLock.withLock { buffersSeen[.me] = 0; soundSeen.remove(.me) }
        restartTask[.me]?.cancel()
        let token = UUID()
        micRestartID = token
        micRestarting = true
        restartTask[.me] = Task { [weak self] in
            defer {
                if let self, self.micRestartID == token { self.micRestarting = false }
            }
            await self?.restart(.me, reason: reason, voiceProcessing: false)
        }
    }

    /// Restarts one channel's capture shortly after a device change (changes come in bursts).
    private func scheduleRestart(_ speaker: Speaker, reason: String) {
        guard useAudioDevices, captures(speaker) else { return }
        guard running else {
            startupDeviceChanges[speaker] = reason
            return
        }
        restartTask[speaker]?.cancel()
        restartTask[speaker] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, self.running, !Task.isCancelled else { return }
            await self.restart(speaker, reason: reason)
        }
    }

    private func restart(_ speaker: Speaker, reason: String, voiceProcessing: Bool? = nil) async {
        guard running, !Task.isCancelled else { return }
        let now = Date()
        let recent = (restarts[speaker] ?? []).filter { now.timeIntervalSince($0) < 60 }
        guard recent.count < 5 else {
            report("restartLoop.\(speaker.traceName)", .warning, "The \(speaker == .me ? "microphone" : "system audio device") keeps changing; stopped restarting its capture.")
            return
        }
        restarts[speaker] = recent + [now]
        Trace.log(TraceType.sttEngine, ["state": "captureRestarted", "speaker": .string(speaker.traceName), "reason": .string(reason),
                                       "defaultInputTransport": .s(MicCapture.defaultInputTransport)])
        Log.info(.audio, "Restarting \(speaker.traceName) capture: \(reason)")
        levelLock.withLock {
            buffersSeen[speaker] = 0
            soundSeen.remove(speaker)
            rawLevels[speaker] = nil
        }
        if reason == "input device changed" {
            reported.remove("micVoiceProcessing")
            reported.remove("micSilent")
            reported.remove("micRestart")
        }
        watchCaptureHealth()
        switch speaker {
        case .me:
            let vp = voiceProcessing ?? (reason == "input device changed" ? settings.echoCancellation : mic?.echoCancellation ?? settings.echoCancellation)
            stopMic()
            do {
                try startMic(voiceProcessing: vp)
            } catch {
                // Bluetooth can announce the input before its voice format is available.
                // A newer route notification or Stop cancels this pending retry.
                let id = captureID
                do {
                    try await Task.sleep(for: .seconds(1))
                    guard id == captureID, running, mic == nil else { return }
                    try startMic(voiceProcessing: vp)
                } catch is CancellationError {
                    return
                } catch {
                    report("micRestart", .error, "Lost the microphone (\(error.localizedDescription)). Check the selected input device.")
                }
            }
        case .interviewer:
            stopSystemAudio()
            await startSystemAudio()
        }
    }

    /// Looks for channels that carry nothing, says why and fixes what it can. True once both have
    /// carried sound (nothing left to watch).
    private func checkHealth() -> Bool {
        let (counts, sound) = levelLock.withLock { (buffersSeen, soundSeen) }
        let now = Date()
        func conversationUnderway(on speaker: Speaker) -> Bool {
            let turns = transcript.utterances.filter { $0.speaker == speaker }
            return turns.count >= max(2, settings.autoFlags.silentChannelOtherTurns)
                && turns.first.map { now.timeIntervalSince($0.start) >= silence.reportAfter } == true
        }
        if mic != nil, !sound.contains(.me),
           counts[.me, default: 0] == 0 || conversationUnderway(on: .interviewer) {
            if mic?.echoCancellation == true, !reported.contains("micVoiceProcessing") {
                // Voice processing sometimes yields silence (some Bluetooth headsets, another app holding the mic).
                reported.insert("micVoiceProcessing")
                levelLock.withLock { buffersSeen[.me] = 0 }
                notify(.warning, "Your microphone was silent with echo cancellation on. Turned it off for this session.")
                restartTask[.me]?.cancel()
                restartTask[.me] = Task { [weak self] in
                    await self?.restart(.me, reason: "silent with voice processing", voiceProcessing: false)
                }
            } else if reported.contains("micVoiceProcessing") || mic?.echoCancellation == false {
                report("micSilent", .error, counts[.me, default: 0] == 0
                       ? "No audio from your microphone. Check the input device in System Settings → Sound."
                       : "Your microphone is sending only silence. Check it isn't muted, and that iView is allowed in System Settings → Privacy & Security → Microphone.")
            }
        }
        if system != nil, !sound.contains(.interviewer) {
            if counts[.interviewer, default: 0] == 0 {
                if !reported.contains("tapRestarted") {
                    reported.insert("tapRestarted")
                    restartTask[.interviewer]?.cancel()
                    restartTask[.interviewer] = Task { [weak self] in
                        await self?.restart(.interviewer, reason: "no buffers")
                    }
                } else {
                    report("tapDead", .error, "System audio capture isn't delivering any audio, so the interviewer can't be heard. Stop and start the session; if it persists, restart the Mac's audio (or the Mac).")
                }
            } else if conversationUnderway(on: .me) {
                // Exact zeros while another app outputs audio, without a known grant. Call apps keep
                // their output running through silence (a lobby, nobody talking yet), so only a
                // silence that lasts several checks counts, and it's said as a likelihood.
                guard SystemAudioPermission.status != .authorized, SystemAudioTap.otherProcessIsPlaying() else {
                    silentWhilePlaying = 0
                    report("interviewerQuiet", .warning, "No interviewer audio yet. If the call has started, check that its sound is playing on this Mac.")
                    return false
                }
                silentWhilePlaying += 1
                if silentWhilePlaying >= 3 {
                    report("interviewerPermission", .warning, "Another app is playing audio but iView hears only silence. If the interviewer is talking, iView probably lacks permission to record system audio. \(SystemAudioPermission.howToAllow)")
                }
            } else {
                silentWhilePlaying = 0
            }
        }
        return (mic == nil || sound.contains(.me)) && (!captureInterviewer || system == nil || sound.contains(.interviewer))
    }

    private func report(_ key: String, _ kind: NoticeKind, _ text: String) {
        guard reported.insert(key).inserted else { return }
        Trace.log(TraceType.sttEngine, ["state": "audioProblem", "problem": .string(key)])
        Log.warning(.audio, "Audio problem: \(key)")
        notify(kind, text)
    }

    private func notify(_ kind: NoticeKind, _ text: String) {
        if running { onNotice?(kind, text) } else { startWarnings.append((kind, text)) }
    }

    /// What went wrong while starting (once): the caller shows it with its "Listening" notice.
    func takeStartWarnings() -> [(kind: NoticeKind, text: String)] {
        defer { startWarnings = [] }
        return startWarnings
    }

    func stop() async {
        if running { Trace.log(TraceType.sttEngine, ["state": "stopped", "engine": .string(engineName)]) }
        let stoppedID = UUID()
        captureID = stoppedID
        running = false
        switchingToLocal = false
        pendingLanguageSettings = nil
        levelTimer?.invalidate()
        levelTimer = nil
        healthTask?.cancel()
        healthTask = nil
        restartTask.values.forEach { $0.cancel() }
        restartTask = [:]
        micRestartID = nil
        micRestarting = false
        startupDeviceChanges = [:]
        deviceListener?.cancel()
        deviceListener = nil
        stopMic()
        stopSystemAudio()
        await stopEngines()
        guard captureID == stoppedID else { return }
        transcriptID = nil
        levels = [.me: 0, .interviewer: 0]
    }

    /// Restarts both speech engines in a new language, mid-session (the toolbar's language menu).
    func changeLanguage(to settings: AppSettings) async {
        guard running, audioEnabled else {
            self.settings = settings
            return
        }
        if switchingToLocal {
            pendingLanguageSettings = settings
            return
        }
        guard settings.language != self.settings.language else {
            self.settings = settings
            return
        }
        let id = captureID
        let keepDeepgram = onDeepgram
        let previousSettings = self.settings
        self.settings = settings
        switchingToLocal = true // blocks fallback handling while engines restart
        await stopEngines(bufferDuringHandoff: true)
        do {
            try await startEngines(useDeepgram: keepDeepgram, id: id)
            guard id == captureID else { return }
            Trace.log(TraceType.sttEngine, ["state": "languageChanged", "engine": .string(engineName), "language": .string(settings.language)])
            Log.info(.stt, "Transcription language changed to \(settings.language)")
        } catch {
            guard id == captureID else { return }
            self.settings = previousSettings
            if (try? await startEngines(useDeepgram: keepDeepgram, id: id)) == nil {
                await stopEngines()
                Trace.log(TraceType.sttEngine, ["state": "error", "error": .string(error.localizedDescription)])
            }
            onNotice?(.error, "Couldn't switch transcription language: \(error.localizedDescription)")
        }
        await finishSwitching(for: id)
    }

    private func finishSwitching(for id: UUID) async {
        guard id == captureID else { return }
        switchingToLocal = false
        if let next = pendingLanguageSettings {
            pendingLanguageSettings = nil
            if running, next.language != settings.language {
                await changeLanguage(to: next)
            }
        }
    }

    private var wantsDeepgram: Bool {
        switch settings.stt {
        case .onDevice: false
        case .deepgram, .auto: engines.deepgramKey() != nil
        }
    }

    private func stopEngines(bufferDuringHandoff: Bool = false) async {
        let previous = slots.values.compactMap { $0.detach(bufferDuringHandoff: bufferDuringHandoff) }
        await stopEngineInstances(previous)
    }

    private func stopEnginesPreservingBuffer() async {
        let previous = slots.values.compactMap { $0.detachPreservingBuffer() }
        await stopEngineInstances(previous)
    }

    private func stopEngineInstances(_ previous: [STTEngine]) async {
        await withTaskGroup(of: Void.self) { group in
            for engine in previous {
                let box = UncheckedBox(engine)
                group.addTask { await box.value.stop() }
            }
        }
    }

    /// Starts one engine per speaker concurrently. With Auto, a Deepgram engine that can't start falls back to on-device.
    private func startEngines(useDeepgram: Bool, id: UUID) async throws {
        try checkCapture(id)
        let key = engines.deepgramKey()
        if settings.stt == .deepgram && key == nil { throw STTError.deepgramKeyMissing }
        let kind: STTEngines.Kind = useDeepgram ? key.map { .deepgram(apiKey: $0, keyterms: keyterms) } ?? .onDevice : .onDevice
        let speakers = [Speaker.me, .interviewer].filter { captures($0) }
        let prepared: [(speaker: Speaker, slotGen: UInt64, engine: STTEngine)] = speakers.map { speaker in
            let slotGen = slots[speaker]!.currentGeneration()
            let engine = engines.make(kind, settings.language)
            engine.onEvent = { [weak self] event in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.transcriptID == id else { return }
                        self.transcript.apply(event, from: speaker)
                    }
                }
            }
            engine.onError = { [weak self] error in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.captureID == id else { return }
                        self.engineFailed(error)
                    }
                }
            }
            return (speaker, slotGen, engine)
        }
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for entry in prepared {
                    let box = UncheckedBox(entry.engine)
                    group.addTask { try await box.value.start() }
                }
                try await group.waitForAll()
            }
            try checkCapture(id)
        } catch {
            await stopEngineInstances(prepared.map(\.engine))
            try checkCapture(id)
            guard kind != .onDevice, settings.stt == .auto else { throw error }
            notify(.warning, "Deepgram unavailable (\(error.localizedDescription)). Using on-device speech.")
            Log.warning(.stt, "Deepgram unavailable, falling back to on-device: \(error.localizedDescription)")
            try await fallBackToOnDevice(after: error, id: id)
            return
        }
        var startedSpeakers: [Speaker] = []
        for entry in prepared {
            let installed = await slots[entry.speaker]!.installAsync(entry.engine, expectedGeneration: entry.slotGen)
            guard installed, captureID == id else {
                await stopEngineInstances(prepared.filter { !startedSpeakers.contains($0.speaker) }.map(\.engine))
                for s in startedSpeakers {
                    if let prior = slots[s]?.detach(bufferDuringHandoff: false) {
                        await prior.stop()
                    }
                }
                throw CancellationError()
            }
            startedSpeakers.append(entry.speaker)
            engineName = entry.engine.name
        }
        onDeepgram = kind != .onDevice
    }

    /// Replaces every engine with on-device ones (Deepgram failed to start, or dropped mid-session).
    private func fallBackToOnDevice(after error: Error, id: UUID) async throws {
        try checkCapture(id)
        await stopEngines(bufferDuringHandoff: true)
        do {
            try await startEngines(useDeepgram: false, id: id)
        } catch {
            if captureID == id { await stopEngines() }
            throw error
        }
        Trace.log(TraceType.sttEngine, ["state": "fallback", "from": "Deepgram", "engine": .string(engineName),
                                        "error": .string(error.localizedDescription)])
    }

    /// Mid-session failure (network drop): fall back to on-device if allowed, or reconnect Deepgram with backoff.
    private func engineFailed(_ error: Error) {
        guard running, !switchingToLocal else { return }
        Trace.log(TraceType.sttEngine, ["state": "lost", "engine": .string(engineName), "error": .string(error.localizedDescription)])
        Log.error(.stt, "\(engineName) failed mid-session: \(error.localizedDescription)")
        let id = captureID
        if settings.stt == .deepgram, onDeepgram {
            switchingToLocal = true
            onNotice?(.warning, "Lost Deepgram connection. Reconnecting…")
            Task {
                defer { if id == captureID { switchingToLocal = false } }
                await stopEngines(bufferDuringHandoff: true)
                var lastError: Error = error
                for attempt in 1...3 {
                    guard id == captureID, running else { await finishSwitching(for: id); return }
                    try? await Task.sleep(for: .milliseconds(500 * attempt))
                    guard id == captureID, running else { await finishSwitching(for: id); return }
                    await stopEnginesPreservingBuffer()
                    do {
                        try await startEngines(useDeepgram: true, id: id)
                        guard id == captureID else { return }
                        Trace.log(TraceType.sttEngine, ["state": "reconnected", "engine": .string(engineName),
                                                        "mic": .bool(micOK), "systemAudio": .bool(systemAudioOK)])
                        onNotice?(.info, "Reconnected to Deepgram.")
                        await finishSwitching(for: id)
                        return
                    } catch {
                        lastError = error
                    }
                }
                guard id == captureID else { return }
                await stopEngines()
                Trace.log(TraceType.sttEngine, ["state": "error", "error": .string(lastError.localizedDescription)])
                onNotice?(.error, "Deepgram disconnected: \(lastError.localizedDescription)")
                await finishSwitching(for: id)
            }
            return
        }
        guard settings.stt == .auto, onDeepgram else {
            onNotice?(.error, "Transcription error: \(error.localizedDescription)")
            return
        }
        switchingToLocal = true
        onNotice?(.warning, "Lost Deepgram connection. Switching to on-device speech.")
        Task {
            defer { if id == captureID { switchingToLocal = false } }
            do {
                try await fallBackToOnDevice(after: error, id: id)
            } catch {
                if id == captureID {
                    Trace.log(TraceType.sttEngine, ["state": "error", "error": .string(error.localizedDescription)])
                    onNotice?(.error, "Transcription stopped: \(error.localizedDescription)")
                }
            }
            await finishSwitching(for: id)
        }
    }

    // MARK: Levels

    private nonisolated func recordLevel(_ buffer: AVAudioPCMBuffer, _ speaker: Speaker) {
        guard buffer.frameLength > 0 else { return }
        let rms = Self.rms(buffer)
        levelLock.withLock {
            rawLevels[speaker] = max(rawLevels[speaker] ?? 0, rms)
            buffersSeen[speaker, default: 0] += 1
            if rms > 0 { soundSeen.insert(speaker) }
        }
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
        for speaker in [Speaker.me, .interviewer] where captures(speaker) {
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
                                              "since": .string(Tracer.formatTimestamp(since)), "neverHeard": .bool(neverHeard)])
            Log.warning(.audio, "No \(speaker.traceName) audio for \(Int(silence.reportAfter)) s")
        case .resumed(let speaker, let seconds)?:
            Trace.log(TraceType.audioSilent, ["speaker": .string(speaker.traceName), "state": "resumed", "seconds": .n(seconds)])
        case nil:
            break
        }
    }

    nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        let n = Int(buffer.frameLength)
        let channels = max(1, Int(buffer.format.channelCount))
        let stride = max(1, buffer.stride)
        let interleaved = buffer.format.isInterleaved
        guard n > 0 else { return 0 }
        if let data = buffer.floatChannelData {
            return channelRMS(data, frames: n, channels: channels, stride: stride, interleaved: interleaved) { $0 }
        }
        if let data = buffer.int16ChannelData {
            return channelRMS(data, frames: n, channels: channels, stride: stride, interleaved: interleaved) { Float($0) / 32768 }
        }
        if let data = buffer.int32ChannelData {
            let scale = Float(Int32.max)
            return channelRMS(data, frames: n, channels: channels, stride: stride, interleaved: interleaved) { Float($0) / scale }
        }
        return 0
    }

    private nonisolated static func channelRMS<Sample>(
        _ data: UnsafePointer<UnsafeMutablePointer<Sample>>,
        frames: Int, channels: Int, stride: Int, interleaved: Bool,
        toFloat: (Sample) -> Float
    ) -> Float {
        var sum: Float = 0
        if interleaved {
            let p = data[0]
            for i in 0..<(frames * channels) {
                let v = toFloat(p[i])
                sum += v * v
            }
        } else {
            for ch in 0..<channels {
                let p = data[ch]
                for i in 0..<frames {
                    let v = toFloat(p[i * stride])
                    sum += v * v
                }
            }
        }
        return (sum / Float(frames * channels)).squareRoot()
    }
}
