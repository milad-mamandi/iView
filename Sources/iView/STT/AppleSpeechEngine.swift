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
    private var hasVolatile = false
    private var stopped = false
    /// The SpeechAnalyzer emits finals at its own pace, so a pause is inferred from quiet time.
    private let silenceGap: TimeInterval = 1.1

    init(language: String) { self.locale = Locale(identifier: language) }

    deinit {
        silenceTimer?.cancel()
        resultsTask?.cancel()
    }

    func start() async throws {
        guard SpeechTranscriber.isAvailable else {
            throw LLMError.badResponse("On-device speech isn't available on this Mac")
        }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw LLMError.badResponse("On-device speech doesn't support \(locale.identifier)")
        }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await withTaskCancellationHandler {
                try await request.downloadAndInstall()
            } onCancel: {
                request.progress.cancel()
            }
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            ?? AudioResampler.speech16k
        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(64))
        lock.withLock {
            stopped = false
            pendingEnd = false
            hasVolatile = false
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
                        self.lock.withLock {
                            self.lastFinalAt = Date()
                            self.hasVolatile = false
                            self.pendingEnd = true
                        }
                    } else {
                        self.onEvent?(.interim(text))
                        self.lock.withLock {
                            self.lastFinalAt = Date()
                            self.hasVolatile = true
                        }
                    }
                }
            } catch {
                guard let self else { return }
                let isStopped = self.lock.withLock { self.stopped }
                if !isStopped, !Task.isCancelled, !(error is CancellationError) {
                    self.onError?(error)
                }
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
                guard !self.stopped, let t = self.lastFinalAt else { return false }
                let elapsed = Date().timeIntervalSince(t)
                if self.pendingEnd && !self.hasVolatile && elapsed >= self.silenceGap {
                    self.pendingEnd = false
                    return true
                }
                if self.hasVolatile && elapsed >= self.silenceGap * 2 {
                    self.hasVolatile = false
                    self.pendingEnd = false
                    return true
                }
                return false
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
            stopped = true
            let b = inputBuilder
            inputBuilder = nil
            resampler = nil
            return b
        }
        builder?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        if let task = resultsTask {
            let timeout = Task {
                try? await Task.sleep(for: .milliseconds(500))
                task.cancel()
            }
            _ = await task.value
            timeout.cancel()
        }
        let flushEnd = lock.withLock { () -> Bool in
            let p = pendingEnd || hasVolatile
            pendingEnd = false
            hasVolatile = false
            return p
        }
        if flushEnd { onEvent?(.utteranceEnd) }
        analyzer = nil
        transcriber = nil
    }
}
