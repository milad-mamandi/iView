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
    private var stagedBuffer: AVAudioPCMBuffer?
    private var minChunkFrames: AVAudioFrameCount = 1600
    private var silenceTimer: DispatchSourceTimer?
    private let lock = NSLock()
    private var lastFinalAt: Date?
    private var pendingEnd = false
    private var hasVolatile = false
    private var stopped = false
    private var cancelled = false
    /// The SpeechAnalyzer emits finals at its own pace, so a pause is inferred from quiet time.
    private let silenceGap: TimeInterval = 1.1

    init(language: String) { self.locale = Locale(identifier: language) }

    deinit {
        silenceTimer?.cancel()
        resultsTask?.cancel()
    }

    func start() async throws {
        guard !lock.withLock({ self.cancelled }) else { throw CancellationError() }
        guard SpeechTranscriber.isAvailable else {
            throw LLMError.badResponse("On-device speech isn't available on this Mac")
        }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw LLMError.badResponse("On-device speech doesn't support \(locale.identifier)")
        }
        guard !lock.withLock({ self.cancelled }) else { throw CancellationError() }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await withTaskCancellationHandler {
                try await request.downloadAndInstall()
            } onCancel: {
                request.progress.cancel()
            }
        }
        guard !lock.withLock({ self.cancelled }) else { throw CancellationError() }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            ?? AudioResampler.speech16k
        guard !lock.withLock({ self.cancelled }) else { throw CancellationError() }
        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(256))
        lock.withLock {
            stopped = false
            pendingEnd = false
            hasVolatile = false
            resampler = AudioResampler(target: format)
            stagedBuffer = nil
            minChunkFrames = max(1, AVAudioFrameCount(format.sampleRate * 0.1))
            inputBuilder = builder
        }
        self.analyzer = analyzer
        self.transcriber = transcriber
        try await analyzer.start(inputSequence: stream)
        if lock.withLock({ self.cancelled }) {
            await analyzer.cancelAndFinishNow()
            throw CancellationError()
        }

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty else { continue }
                    if result.isFinal {
                        self.lock.withLock {
                            self.lastFinalAt = Date()
                            self.hasVolatile = false
                            self.pendingEnd = true
                        }
                        self.onEvent?(.final(text))
                    } else {
                        self.lock.withLock {
                            self.lastFinalAt = Date()
                            self.hasVolatile = true
                        }
                        self.onEvent?(.interim(text))
                    }
                }
                guard let self else { return }
                let isStopped = self.lock.withLock { self.stopped || self.cancelled }
                if !isStopped, !Task.isCancelled {
                    self.onError?(LLMError.badResponse("On-device speech stopped unexpectedly"))
                }
            } catch {
                guard let self else { return }
                let isStopped = self.lock.withLock { self.stopped || self.cancelled }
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
        // Called on the audio thread and replay queue; `stop` clears these on another thread.
        let (builder, ready): (AsyncStream<AnalyzerInput>.Continuation?, [AVAudioPCMBuffer]) = lock.withLock {
            guard !stopped, !cancelled, let resampler, let builder = inputBuilder,
                  let out = resampler.convert(buffer) else { return (nil, []) }
            if stagedBuffer == nil, out.frameLength >= minChunkFrames {
                return (builder, [out])
            }
            var toYield: [AVAudioPCMBuffer] = []
            if let staged = stagedBuffer {
                if staged.frameLength + out.frameLength > staged.frameCapacity || !Self.appendPCM(out, to: staged) {
                    if staged.frameLength > 0 { toYield.append(staged) }
                    stagedBuffer = nil
                } else if staged.frameLength >= minChunkFrames {
                    toYield.append(staged)
                    stagedBuffer = nil
                    return (builder, toYield)
                }
            }
            if stagedBuffer == nil {
                if out.frameLength >= minChunkFrames {
                    toYield.append(out)
                } else if let copy = AVAudioPCMBuffer(pcmFormat: out.format, frameCapacity: minChunkFrames * 2) {
                    if Self.appendPCM(out, to: copy) {
                        stagedBuffer = copy
                    } else {
                        toYield.append(out)
                    }
                } else {
                    toYield.append(out)
                }
            }
            return (builder, toYield)
        }
        guard let builder else { return }
        for chunk in ready { builder.yield(AnalyzerInput(buffer: chunk)) }
    }

    private static func appendPCM(_ src: AVAudioPCMBuffer, to dst: AVAudioPCMBuffer) -> Bool {
        let bytesPerFrame = Int(src.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0, dst.frameLength + src.frameLength <= dst.frameCapacity else { return false }
        let srcList = UnsafeMutableAudioBufferListPointer(src.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(dst.mutableAudioBufferList)
        guard srcList.count == dstList.count else { return false }
        let copyBytes = Int(src.frameLength) * bytesPerFrame
        let dstOffset = Int(dst.frameLength) * bytesPerFrame
        for (s, d) in zip(srcList, dstList) {
            guard let sp = s.mData, let dp = d.mData,
                  Int(s.mDataByteSize) >= copyBytes else { return false }
            memcpy(dp.advanced(by: dstOffset), sp, copyBytes)
        }
        dst.frameLength += src.frameLength
        return true
    }

    func stop() async {
        silenceTimer?.cancel()
        silenceTimer = nil
        let (builder, tail) = lock.withLock { () -> (AsyncStream<AnalyzerInput>.Continuation?, AVAudioPCMBuffer?) in
            stopped = true
            cancelled = true
            let b = inputBuilder
            let t = stagedBuffer
            inputBuilder = nil
            resampler = nil
            stagedBuffer = nil
            return (b, t)
        }
        if let tail, tail.frameLength > 0 { builder?.yield(AnalyzerInput(buffer: tail)) }
        builder?.finish()
        if let analyzer {
            nonisolated(unsafe) let target = analyzer
            let finalizeTask = Task {
                try? await target.finalizeAndFinishThroughEndOfInput()
            }
            let timeout = Task {
                try? await Task.sleep(for: .milliseconds(600))
                if !finalizeTask.isCancelled {
                    await target.cancelAndFinishNow()
                    finalizeTask.cancel()
                }
            }
            _ = await finalizeTask.value
            timeout.cancel()
        }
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
