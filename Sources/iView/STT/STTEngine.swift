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

/// Makes the speech engines. `live` builds Deepgram or on-device engines with the stored key;
/// tests supply fakes to exercise the fallback rules without a network or a microphone.
struct STTEngines {
    enum Kind: Equatable {
        case deepgram(apiKey: String, keyterms: [String] = [])
        case onDevice
    }

    /// The Deepgram key, if one is set.
    var deepgramKey: () -> String?
    var make: (_ kind: Kind, _ language: String) -> STTEngine

    static let live = STTEngines(deepgramKey: { Secrets.get(.deepgram) }, make: { kind, language in
        switch kind {
        case .deepgram(let key, let keyterms): DeepgramEngine(apiKey: key, language: language, keyterms: keyterms)
        case .onDevice: AppleSpeechEngine(language: language)
        }
    })
}

enum STTError: LocalizedError {
    case deepgramKeyMissing
    var errorDescription: String? {
        "Deepgram is selected but no Deepgram API key is set. Add one in Settings → AI Providers, or switch Speech to Auto or On-device."
    }
}
