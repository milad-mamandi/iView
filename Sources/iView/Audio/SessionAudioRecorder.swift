import AVFoundation
import Foundation

/// Optional (Settings → Privacy & Data → Record interview audio, off by default): saves each
/// side of the call as 16 kHz mono AAC next to the session's trace, so a flagged moment can be
/// replayed and transcription problems re-checked later. Each file's start time is traced
/// (`audio.start`) to line playback up with the timeline.
final class SessionAudioRecorder: @unchecked Sendable {
    let directory: URL
    private let queue = DispatchQueue(label: "app.iview.audio-recorder")
    private let lock = NSLock()
    private var files: [Speaker: AVAudioFile] = [:]
    private var resamplers: [Speaker: AudioResampler] = [:]
    private var lastEnd: [Speaker: Date] = [:]
    private var failed: Set<Speaker> = []
    private var finished = false

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func fileName(_ speaker: Speaker) -> String { "\(speaker.traceName).m4a" }

    static func url(sessionID: UUID, speaker: Speaker) -> URL {
        Tracer.directory(for: sessionID).appendingPathComponent(fileName(speaker))
    }

    /// Called on the audio thread of each source.
    func append(_ buffer: AVAudioPCMBuffer, from speaker: Speaker) {
        guard buffer.frameLength > 0, let copy = buffer.deepCopy() else { return }
        let arrived = Date()
        queue.async { [self] in
            guard !finished, !failed.contains(speaker) else { return }
            let resampler = resamplers[speaker] ?? {
                let r = AudioResampler(target: AudioResampler.speech16k)
                resamplers[speaker] = r
                return r
            }()
            guard let out = resampler.convert(copy) else { return }
            do {
                let file = try files[speaker] ?? open(speaker, startingAt: arrived)
                if let prev = lastEnd[speaker] {
                    let duration = Double(out.frameLength) / AudioResampler.speech16k.sampleRate
                    let gap = arrived.timeIntervalSince(prev) - duration
                    if gap > 0.5 {
                        try writeSilence(seconds: min(gap, 300), to: file)
                    }
                }
                try file.write(from: out)
                lastEnd[speaker] = arrived
            } catch {
                files.removeValue(forKey: speaker)?.close()
                failed.insert(speaker)
                Log.error(.audio, "Recording \(speaker.traceName) audio failed: \(error.localizedDescription)")
            }
        }
    }

    private func writeSilence(seconds: TimeInterval, to file: AVAudioFile) throws {
        var remaining = Int(seconds * AudioResampler.speech16k.sampleRate)
        let chunkFrames = 16_000
        guard let silence = AVAudioPCMBuffer(pcmFormat: AudioResampler.speech16k, frameCapacity: AVAudioFrameCount(chunkFrames)) else { return }
        while remaining > 0 {
            let count = min(remaining, chunkFrames)
            silence.frameLength = AVAudioFrameCount(count)
            if let ch = silence.int16ChannelData {
                memset(ch[0], 0, count * MemoryLayout<Int16>.size)
            }
            try file.write(from: silence)
            remaining -= count
        }
    }

    private func open(_ speaker: Speaker, startingAt start: Date) throws -> AVAudioFile {
        let url = directory.appendingPathComponent(Self.fileName(speaker))
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        files[speaker] = file
        Trace.log(TraceType.audioStart, ["speaker": .string(speaker.traceName), "file": .string(Self.fileName(speaker)),
                                         "start": .string(Tracer.formatTimestamp(start))])
        return file
    }

    /// Closes the files; returns true if anything was recorded.
    @discardableResult
    func finish() -> Bool {
        queue.sync {
            finished = true
            let any = !files.isEmpty
            for file in files.values { file.close() }
            files = [:]
            return any
        }
    }
}
