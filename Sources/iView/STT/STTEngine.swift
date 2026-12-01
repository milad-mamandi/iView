import AVFoundation

enum TranscriptEvent: Equatable {
    /// Words still being recognized; replaced by the next interim or final.
    case interim(String)
    /// A stable chunk of text.
    case final(String)
    /// The speaker paused long enough to count as the end of a turn.
    case utteranceEnd
}

/// One engine instance transcribes one audio stream (one speaker).
protocol STTEngine: AnyObject {
    var name: String { get }
    var onEvent: ((TranscriptEvent) -> Void)? { get set }
    var onError: ((Error) -> Void)? { get set }
    func start() async throws
    /// Called from the audio thread.
    func append(_ buffer: AVAudioPCMBuffer)
    func stop() async
}

enum STTError: LocalizedError {
    case deepgramKeyMissing
    var errorDescription: String? {
        "Deepgram is selected but no Deepgram API key is set. Add one in Settings → Providers, or switch Speech to Auto or On-device."
    }
}
