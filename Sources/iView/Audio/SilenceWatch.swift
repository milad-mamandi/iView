import Foundation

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
