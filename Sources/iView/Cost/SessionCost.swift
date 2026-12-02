import Foundation

/// The estimated cost of one session, from its trace: every model call it made (answers, detection,
/// the instant line, refinements, mock questions, and the report and Copilot QA written afterwards),
/// plus Deepgram transcription per stream-minute. Works on a finished trace or a live one.
struct SessionCost: Equatable, Sendable {
    /// Dollars for model calls that could be priced.
    var models: Double = 0
    /// Dollars for Deepgram transcription (on-device transcription is free).
    var speech: Double = 0
    var calls = 0
    /// Calls whose model has no known price, or that reported no token counts.
    var unpricedCalls = 0
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadTokens = 0
    /// Minutes of audio sent to Deepgram, summed over streams (two when both sides are captured).
    var speechMinutes: Double = 0
    /// Model dollars by purpose ("full", "instant", "detect", "report"…).
    var byPurpose: [String: Double] = [:]
    /// Model dollars by model ID.
    var byModel: [String: Double] = [:]

    var total: Double { models + speech }
    var isEmpty: Bool { calls == 0 && speechMinutes == 0 }

    static let relevantTypes: Set<String> = [
        TraceType.sessionStart, TraceType.sessionStop, TraceType.sttEngine,
        TraceType.llmCall, TraceType.llmDone, TraceType.llmError, TraceType.llmCancelled,
    ]

    /// Costs a session's events. `now` closes Deepgram time that is still running (a live session);
    /// without it, open time ends at the session's stop or its last event.
    init(events: [TraceEvent], prices: PriceBook, now: Date? = nil) {
        var calls: [String: (provider: String, model: String, purpose: String)] = [:]
        var language = "en-US"
        var deepgramSince: Date?
        var streams = 0
        var lastEvent: Date?

        func closeSpeech(at end: Date) {
            guard let since = deepgramSince else { return }
            let minutes = max(0, end.timeIntervalSince(since)) / 60 * Double(streams)
            speechMinutes += minutes
            speech += minutes * prices.speechRate(language: language)
            deepgramSince = nil
        }

        for e in events {
            lastEvent = e.t
            switch e.type {
            case TraceType.sessionStart:
                language = e["language"]?.string ?? language
            case TraceType.sessionStop:
                closeSpeech(at: e.t)
            case TraceType.sttEngine:
                switch e["state"]?.string {
                case "started":
                    closeSpeech(at: e.t)
                    streams = (e["mic"]?.bool == true ? 1 : 0) + (e["systemAudio"]?.bool == true ? 1 : 0)
                    if e["engine"]?.string == "Deepgram" { deepgramSince = e.t }
                case "systemAudioFailed":
                    if deepgramSince != nil { closeSpeech(at: e.t); deepgramSince = e.t }
                    streams = min(streams, 1)
                case "languageChanged":
                    let wasOn = deepgramSince != nil
                    closeSpeech(at: e.t)
                    language = e["language"]?.string ?? language
                    if wasOn { deepgramSince = e.t }
                case "fallback", "lost", "stopped":
                    closeSpeech(at: e.t)
                default: break
                }
            case TraceType.llmCall:
                guard let id = e["call"]?.string else { continue }
                calls[id] = (e["provider"]?.string ?? "", e["model"]?.string ?? "", e["purpose"]?.string ?? "other")
            case TraceType.llmDone, TraceType.llmError, TraceType.llmCancelled:
                guard let id = e["call"]?.string, let call = calls.removeValue(forKey: id) else { continue }
                self.calls += 1
                let input = e["inputTokens"]?.int, output = e["outputTokens"]?.int
                let read = e["cacheReadTokens"]?.int ?? 0, write = e["cacheWriteTokens"]?.int ?? 0
                inputTokens += input ?? 0
                outputTokens += output ?? 0
                cacheReadTokens += read
                guard input != nil || output != nil,
                      let dollars = prices.cost(provider: call.provider, model: call.model, input: input ?? 0,
                                                output: output ?? 0, cacheRead: read, cacheWrite: write) else {
                    // A failed call that never reached the provider costs nothing; anything else is unpriced.
                    if e.type != TraceType.llmError || input != nil { unpricedCalls += 1 }
                    continue
                }
                models += dollars
                byPurpose[call.purpose, default: 0] += dollars
                byModel[call.model, default: 0] += dollars
            default: break
            }
        }
        if let end = now ?? lastEvent { closeSpeech(at: end) }
    }

    /// A one-line breakdown for tooltips and notices.
    var summary: String {
        var parts: [String] = []
        parts.append("models \(Self.format(models)) (\(calls) call\(calls == 1 ? "" : "s"))")
        if speechMinutes > 0 {
            parts.append("transcription \(Self.format(speech)) (\(Int(speechMinutes.rounded())) stream-min)")
        }
        if unpricedCalls > 0 { parts.append("\(unpricedCalls) call\(unpricedCalls == 1 ? "" : "s") with no known price") }
        return parts.joined(separator: " · ")
    }

    /// "$0.42", "<$0.01" or "$0.00".
    static func format(_ dollars: Double) -> String {
        if dollars == 0 { return "$0.00" }
        if dollars < 0.01 { return "<$0.01" }
        return String(format: "$%.2f", dollars)
    }
}
