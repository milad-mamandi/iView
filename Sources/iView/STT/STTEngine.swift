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

/// Makes the speech engines. `live` builds Deepgram or on-device engines with the Keychain's key;
/// tests supply fakes to exercise the fallback rules without a network or a microphone.
struct STTEngines {
    enum Kind: Equatable {
        case deepgram(apiKey: String)
        case onDevice
    }

    /// The Deepgram key, if one is set.
    var deepgramKey: () -> String?
    var make: (_ kind: Kind, _ language: String) -> STTEngine

    static let live = STTEngines(deepgramKey: { Keychain.get(.deepgram) }, make: { kind, language in
        switch kind {
        case .deepgram(let key): DeepgramEngine(apiKey: key, language: language)
        case .onDevice: AppleSpeechEngine(language: language)
        }
    })
}

/// Notices channels that go quiet: a dead audio channel is the most common cause of a missed question.
/// Fed with one loud/quiet sample per channel at a time; returns what changed.
struct SilenceWatch {
    enum Change: Equatable {
        /// Quiet since `since`; `neverHeard` when the channel never carried sound this session.
        case silent(Speaker, since: Date, neverHeard: Bool)
        case resumed(Speaker, seconds: Int)
    }

    static let threshold: Float = 0.01
    /// How long a channel must be quiet before it's reported.
    var reportAfter: TimeInterval
    private var lastLoud: [Speaker: Date] = [:]
    private var silentSince: [Speaker: Date] = [:]
    private var heardAny: Set<Speaker> = []

    init(reportAfter: TimeInterval) { self.reportAfter = reportAfter }

    /// Starts watching: both channels count as loud now.
    mutating func start(at now: Date) {
        lastLoud = [.me: now, .interviewer: now]
        silentSince = [:]
        heardAny = []
    }

    mutating func observe(_ speaker: Speaker, level: Float, at now: Date) -> Change? {
        if level > Self.threshold {
            heardAny.insert(speaker)
            lastLoud[speaker] = now
            guard let since = silentSince.removeValue(forKey: speaker) else { return nil }
            return .resumed(speaker, seconds: Int(now.timeIntervalSince(since)))
        }
        guard silentSince[speaker] == nil, let last = lastLoud[speaker], now.timeIntervalSince(last) >= reportAfter else { return nil }
        silentSince[speaker] = last
        return .silent(speaker, since: last, neverHeard: !heardAny.contains(speaker))
    }
}

enum STTError: LocalizedError {
    case deepgramKeyMissing
    var errorDescription: String? {
        "Deepgram is selected but no Deepgram API key is set. Add one in Settings → Providers, or switch Speech to Auto or On-device."
    }
}
