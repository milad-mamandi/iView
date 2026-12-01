import AVFoundation
import Foundation
import Speech

/// On-device transcription with SpeechAnalyzer / SpeechTranscriber (macOS 26+).
/// Free, private and offline. Downloads the language model once if needed.
final class AppleSpeechEngine: STTEngine {
    let name = "On-device"
    var onEvent: ((TranscriptEvent) -> Void)?
    var onError: ((Error) -> Void)?

    private let locale: Locale
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var resampler: AudioResampler?
    private var silenceTimer: DispatchSourceTimer?
    private let lock = NSLock()
    private var lastFinalAt: Date?
    private var pendingEnd = false
    /// The SpeechAnalyzer emits finals at its own pace, so a pause is inferred from quiet time.
    private let silenceGap: TimeInterval = 1.1

    init(language: String) { self.locale = Locale(identifier: language) }

    func start() async throws {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw LLMError.badResponse("On-device speech doesn't support \(locale.identifier)")
        }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            ?? AudioResampler.speech16k
        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
        lock.withLock {
            resampler = AudioResampler(target: format)
            inputBuilder = builder
        }
        self.analyzer = analyzer
        self.transcriber = transcriber
        try await analyzer.start(inputSequence: stream)

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty else { continue }
                    if result.isFinal {
                        self.onEvent?(.final(text))
                        self.lock.withLock { self.lastFinalAt = Date(); self.pendingEnd = true }
                    } else {
                        self.onEvent?(.interim(text))
                        self.lock.withLock { self.lastFinalAt = Date() }
                    }
                }
            } catch {
                self?.onError?(error)
            }
        }
        startSilenceTimer()
    }

    private func startSilenceTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 0.3, repeating: 0.3)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let fire: Bool = self.lock.withLock {
                guard self.pendingEnd, let t = self.lastFinalAt, Date().timeIntervalSince(t) >= self.silenceGap else { return false }
                self.pendingEnd = false
                return true
            }
            if fire { self.onEvent?(.utteranceEnd) }
        }
        timer.resume()
        silenceTimer = timer
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        // Called on the audio thread; `stop` clears these on another thread.
        let (resampler, builder) = lock.withLock { (self.resampler, self.inputBuilder) }
        guard let resampler, let builder, let out = resampler.convert(buffer) else { return }
        builder.yield(AnalyzerInput(buffer: out))
    }

    func stop() async {
        silenceTimer?.cancel()
        silenceTimer = nil
        let builder = lock.withLock { () -> AsyncStream<AnalyzerInput>.Continuation? in
            let b = inputBuilder
            inputBuilder = nil
            resampler = nil
            return b
        }
        builder?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        resultsTask?.cancel()
        analyzer = nil
        transcriber = nil
    }
}
