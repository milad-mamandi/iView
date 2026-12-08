import Foundation
import Observation

struct Utterance: Identifiable, Codable, Hashable {
    var id = UUID()
    var speaker: Speaker
    var text: String
    var start: Date
    var end: Date

    private enum CodingKeys: String, CodingKey { case id, speaker, text, start, end }
}

extension Utterance {
    var wordCount: Int { text.split(separator: " ").count }

    /// How long the speaker has been at it by `now` (from the first words heard).
    func duration(until now: Date) -> TimeInterval { now.timeIntervalSince(start) }
}

extension Utterance {
    /// Tolerant: a damaged or older entry still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        speaker = (try? c.decode(Speaker.self, forKey: .speaker)) ?? .interviewer
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        start = (try? c.decode(Date.self, forKey: .start)) ?? .distantPast
        end = (try? c.decode(Date.self, forKey: .end)) ?? start
    }
}

/// The running conversation, built from both speakers' transcript events.
@MainActor
@Observable
final class Transcript {
    private(set) var utterances: [Utterance] = []
    private(set) var interim: [Speaker: String] = [:]
    /// Index of the utterance each speaker is still in the middle of.
    private var open: [Speaker: Int] = [:]
    /// When each speaker's first words of a new utterance were heard (interim text comes before finals).
    private var heardSince: [Speaker: Date] = [:]

    /// How much longer an interviewer turn that ends mid-sentence waits for more speech before it ends:
    /// `TurnJoin.extraWait` (tests shorten it).
    @ObservationIgnored var joinWait: TimeInterval = TurnJoin.extraWait
    /// Interviewer turns the engine ended mid-sentence, waiting out `joinWait` for the rest of it.
    @ObservationIgnored private var holds: [Speaker: Task<Void, Never>] = [:]

    /// Fires when a speaker finishes a turn (pause detected).
    @ObservationIgnored var onTurnEnd: ((Utterance) -> Void)?
    /// Fires on every new piece of text from a speaker (used for teleprompter tracking).
    /// The flag is true for interim (still-changing) text.
    @ObservationIgnored var onText: ((Speaker, String, Bool) -> Void)?

    /// A running interview with no candidate transcript, even if the mic meter is moving.
    func missingMicWords(after turn: Utterance) -> Bool {
        guard turn.speaker == .interviewer, interim[.me, default: ""].isEmpty,
              utterances.count >= 3, let first = utterances.first,
              turn.end.timeIntervalSince(first.start) >= 60 else { return false }
        return !utterances.contains { $0.speaker == .me }
    }

    func apply(_ event: TranscriptEvent, from speaker: Speaker, at now: Date = Date()) {
        switch event {
        case .interim(let text):
            // The interviewer went on: the held turn waits again from now, so speech that never becomes final
            // (an engine that only ends turns after a final) can't keep it open for good.
            if !text.isEmpty, holds[speaker] != nil { hold(speaker) }
            if open[speaker] == nil, heardSince[speaker] == nil { heardSince[speaker] = now }
            interim[speaker] = text
            onText?(speaker, text, true)
        case .final(let text):
            resume(speaker)
            interim[speaker] = nil
            if let i = open[speaker], utterances.indices.contains(i) {
                utterances[i].text += (utterances[i].text.isEmpty ? "" : " ") + text
                utterances[i].end = now
            } else {
                // An utterance starts when its first words were heard, not when they were final.
                let start = min(heardSince.removeValue(forKey: speaker) ?? now, now)
                utterances.append(Utterance(speaker: speaker, text: text, start: start, end: now))
                open[speaker] = utterances.count - 1
            }
            if let i = open[speaker] {
                Trace.log(TraceType.sttFinal, ["utterance": .id(utterances[i].id), "speaker": .string(speaker.traceName),
                                               "text": .string(text)])
            }
            onText?(speaker, text, false)
        case .utteranceEnd:
            heardSince[speaker] = nil
            guard holds[speaker] == nil, let i = open[speaker], utterances.indices.contains(i) else { return }
            let pending = interim[speaker] ?? ""
            let text = pending.isEmpty ? utterances[i].text : utterances[i].text + " " + pending
            if TurnJoin.wait(after: text, from: speaker) > 0 {
                Trace.log(TraceType.sttTurnHeld, ["utterance": .id(utterances[i].id), "speaker": .string(speaker.traceName),
                                                  "waitMs": .n(Int(joinWait * 1000))])
                hold(speaker)
            } else {
                endTurn(speaker)
            }
        }
    }

    /// Keeps a turn that ended mid-sentence open for `joinWait` (again, if it was already held): speech in
    /// that time joins it, otherwise it ends.
    private func hold(_ speaker: Speaker) {
        holds[speaker]?.cancel()
        let wait = joinWait
        holds[speaker] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            holds[speaker] = nil
            endTurn(speaker)
        }
    }

    /// The speaker went on during a hold: the turn stays open until the engine ends it again.
    private func resume(_ speaker: Speaker) {
        holds.removeValue(forKey: speaker)?.cancel()
    }

    /// Ends every held turn now (the session is ending), so it's decided and saved with the session
    /// instead of firing after it.
    func endHeldTurns() {
        for speaker in Array(holds.keys) {
            resume(speaker)
            endTurn(speaker)
        }
    }

    private func endTurn(_ speaker: Speaker) {
        guard let i = open.removeValue(forKey: speaker), utterances.indices.contains(i) else { return }
        if let pending = interim.removeValue(forKey: speaker), !pending.isEmpty {
            utterances[i].text += " " + pending
        }
        Trace.log(TraceType.sttTurnEnd, Self.traceData(utterances[i]))
        onTurnEnd?(utterances[i])
    }

    /// Adds a typed question as if the interviewer had said it (manual mode / mock interview).
    func addManual(_ text: String, speaker: Speaker) -> Utterance {
        let u = Utterance(speaker: speaker, text: text, start: Date(), end: Date())
        utterances.append(u)
        var data = Self.traceData(u)
        data["manual"] = true
        Trace.log(TraceType.sttTurnEnd, data)
        return u
    }

    func reset() {
        holds.values.forEach { $0.cancel() }
        holds = [:]
        heardSince = [:]
        utterances = []
        interim = [:]
        open = [:]
    }

    /// The last `maxChars` characters of conversation, formatted for prompts.
    func formatted(maxChars: Int = 6000, includeInterim: Bool = true) -> String {
        Self.format(utterances, interim: includeInterim ? interim : [:], maxChars: maxChars)
    }

    /// Prompt formatting of a conversation (also used by replay to rebuild a past moment).
    nonisolated static func format(_ utterances: [Utterance], interim: [Speaker: String] = [:], maxChars: Int = 6000) -> String {
        var lines = utterances.map { "\($0.speaker == .me ? "CANDIDATE" : "INTERVIEWER"): \($0.text)" }
        for speaker in [Speaker.me, .interviewer] {
            if let text = interim[speaker], !text.isEmpty {
                lines.append("\(speaker == .me ? "CANDIDATE" : "INTERVIEWER") (still speaking): \(text)")
            }
        }
        var out = ""
        for line in lines.reversed() {
            if out.count + line.count > maxChars { break }
            out = line + "\n" + out
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func lastUtterance(of speaker: Speaker) -> Utterance? { utterances.last { $0.speaker == speaker } }

    /// The utterance a speaker is still in the middle of (its finished words so far), if any.
    func openUtterance(of speaker: Speaker) -> Utterance? {
        open[speaker].flatMap { utterances.indices.contains($0) ? utterances[$0] : nil }
    }

    static func traceData(_ u: Utterance) -> [String: TraceValue] {
        ["utterance": .id(u.id), "speaker": .string(u.speaker.traceName), "text": .string(u.text),
         "start": .string(Tracer.timestamp.string(from: u.start)), "end": .string(Tracer.timestamp.string(from: u.end))]
    }
}

extension Speaker {
    /// Stable name used in traces ("me" / "interviewer").
    var traceName: String { self == .me ? "me" : "interviewer" }
    init?(traceName: String) {
        switch traceName {
        case "me": self = .me
        case "interviewer": self = .interviewer
        default: return nil
        }
    }
}
