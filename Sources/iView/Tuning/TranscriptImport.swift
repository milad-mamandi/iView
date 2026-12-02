import CryptoKit
import Foundation

/// Interviews recorded and transcribed outside iView (a word-timed JSON with speaker labels), turned into
/// detection eval cases, so detection can be measured on real interviews that iView never traced.
///
/// Each speaker's words are split into turns the way the live transcript splits them: a turn ends after
/// `turnGap` of that speaker's silence (the interviewer and the candidate are separate channels live, so the
/// other side talking doesn't end a turn). Each interviewer turn becomes a case whose input is built by
/// `QuestionDetector.input`, as live builds it, and whose label comes from what the candidate did next.
/// Re-importing a file replaces its cases, so a change to turn splitting shows up on the next import.
enum TranscriptImport {
    /// The silence that ends a live turn (Deepgram's `utterance_end_ms`).
    static let turnGap = DeepgramEngine.turnEndSeconds
    /// A candidate reply this long counts as answering, whatever the turn looked like.
    static let answerWords = 12
    /// A reply this short is no answer: "yeah", "mm-hmm", "okay sure".
    static let backchannelWords = 3
    /// The heuristic score of a turn that opens with a question starter ("if you", "can you"…).
    static let requestScore = 0.5
    /// Speakers with less of the talk than this are left out of the candidate choice (a note-taker bot, a cough).
    static let minSpeakerShare = 0.05

    struct Word: Equatable {
        var text: String
        var start: TimeInterval
        var end: TimeInterval
        var speaker: String
    }

    /// One speaker's stretch of talk, split as the live transcript splits it.
    struct Turn: Equatable {
        var speaker: Speaker
        var words: [Word]
        var start: TimeInterval { words.first?.start ?? 0 }
        var end: TimeInterval { words.last?.end ?? 0 }
        var text: String { words.map(\.text).joined(separator: " ") }
    }

    enum ImportError: LocalizedError, Equatable {
        case unreadable, noWords, oneSpeaker, unknownSpeaker(String)
        var errorDescription: String? {
            switch self {
            case .unreadable: "not a word-timed transcript (expected a JSON object with a \"words\" list)"
            case .noWords: "the transcript has no words"
            case .oneSpeaker: "only one speaker was transcribed, so there's no telling questions from answers"
            case .unknownSpeaker(let s): "no speaker \(s) in this transcript"
            }
        }
    }

    // MARK: Reading

    /// Reads the formats seen so far: ElevenLabs Scribe (`words[]` with `text`, `type`, `speaker_id`), a
    /// `words[]` list with `word` and a numeric `speaker`, and Deepgram's prerecorded response
    /// (`results.channels[0].alternatives[0].words` with `punctuated_word`).
    static func words(from data: Data) throws -> [Word] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ImportError.unreadable }
        let deepgram = ((((root["results"] as? [String: Any])?["channels"] as? [[String: Any]])?.first?["alternatives"]
            as? [[String: Any]])?.first?["words"]) as? [[String: Any]]
        guard let raw = (root["words"] as? [[String: Any]]) ?? deepgram else { throw ImportError.unreadable }
        let words: [Word] = raw.compactMap { w in
            if let type = w["type"] as? String, type != "word" { return nil } // spacing, audio events
            guard let text = ((w["punctuated_word"] ?? w["text"] ?? w["word"]) as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  let start = (w["start"] as? NSNumber)?.doubleValue, let end = (w["end"] as? NSNumber)?.doubleValue else { return nil }
            let speaker = (w["speaker_id"] as? String) ?? (w["speaker"] as? String)
                ?? (w["speaker"] as? NSNumber).map { "speaker_\($0.intValue)" } ?? "speaker_0"
            return Word(text: text, start: start, end: max(start, end), speaker: speaker)
        }
        guard !words.isEmpty else { throw ImportError.noWords }
        // Stable by start time: words of one instant keep the file's order.
        return words.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    // MARK: Who is the candidate

    /// The candidate is the speaker who answers other people's questions: each turn ending in "?" that
    /// another speaker answers counts for the one answering and against the one asking. Ties go to the
    /// speaker who asks fewest questions for how much they talk.
    static func candidate(in words: [Word]) throws -> String {
        var share: [String: Int] = [:]
        for w in words { share[w.speaker, default: 0] += 1 }
        let speakers = share.filter { Double($0.value) >= minSpeakerShare * Double(words.count) }.keys.sorted()
        guard speakers.count >= 2 else { throw ImportError.oneSpeaker }
        var runs: [(speaker: String, text: String)] = []
        for w in words {
            if runs.last?.speaker == w.speaker { runs[runs.count - 1].text += " " + w.text } else { runs.append((w.speaker, w.text)) }
        }
        var answered: [String: Int] = [:]
        var asked: [String: Int] = [:]
        for (a, b) in zip(runs, runs.dropFirst()) where a.text.hasSuffix("?") && a.speaker != b.speaker {
            answered[b.speaker, default: 0] += 1
            answered[a.speaker, default: 0] -= 1
        }
        for r in runs { asked[r.speaker, default: 0] += r.text.filter { $0 == "?" }.count }
        return speakers.max { a, b in
            let (sa, sb) = (answered[a] ?? 0, answered[b] ?? 0)
            if sa != sb { return sa < sb }
            // Fewer questions per word wins the tie, so it must compare as larger.
            return Double(asked[a] ?? 0) / Double(share[a]!) > Double(asked[b] ?? 0) / Double(share[b]!)
        }!
    }

    // MARK: Turns

    /// Splits each side into turns at `gap` of that side's silence; every speaker but the candidate is the
    /// interviewer (one call-audio channel live). Sorted by start.
    static func turns(_ words: [Word], candidate: String, gap: TimeInterval = turnGap) -> [Turn] {
        var turns: [Turn] = []
        var open: [Speaker: Int] = [:]
        for w in words {
            let side: Speaker = w.speaker == candidate ? .me : .interviewer
            if let i = open[side], w.start - turns[i].end < gap {
                turns[i].words.append(w)
            } else {
                turns.append(Turn(speaker: side, words: [w]))
                open[side] = turns.count - 1
            }
        }
        return turns.sorted { $0.start < $1.start }
    }

    /// The conversation as the live transcript held it at `t`: turns begun by then, cut to the words said by then.
    static func conversation(_ turns: [Turn], asOf t: TimeInterval) -> [Utterance] {
        turns.compactMap { turn in
            let said = turn.words.filter { $0.end <= t }
            guard !said.isEmpty else { return nil }
            let cut = Turn(speaker: turn.speaker, words: said)
            return Utterance(speaker: cut.speaker, text: cut.text, start: date(cut.start), end: date(cut.end))
        }
    }

    static func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    // MARK: Labels

    /// What the candidate did after an interviewer turn, as a label: answered it (true), let it pass
    /// (false), or unclear (nil, left out). The reply is what the candidate said from the turn's end until
    /// the interviewer next said something worth classifying, so an interviewer's "mm-hmm" in the middle
    /// of an answer doesn't cut it short.
    /// - A reply of `answerWords` or more is an answer.
    /// - A short reply answers a turn that asked something ("?" or a strong question score), else it's unclear.
    /// - A backchannel or silence lets a statement pass; after a question ("Does that sound good?" "Yeah.") or a
    ///   request (a question starter, `requestScore`) it's unclear.
    /// - A turn said while the candidate was talking, with no question in it, is an interjection: let it pass.
    static func label(_ index: Int, in turns: [Turn]) -> (shouldAnswer: Bool?, replyWords: Int) {
        let turn = turns[index]
        guard turn.speaker == .interviewer else { return (nil, 0) }
        let asked = turn.text.contains("?")
        let mine = turns.filter { $0.speaker == .me }.flatMap(\.words)
        let interjection = mine.contains { $0.start >= turn.start - 1 && $0.start < turn.end - 0.3 }
        if interjection && !asked { return (false, 0) }
        let until = turns[(index + 1)...].first { $0.speaker == .interviewer && QuestionDetector.prefilter($0.text) == nil }?.start
            ?? .infinity
        let reply = mine.filter { $0.start >= turn.end - 0.3 && $0.start < until }.count
        if reply >= answerWords { return (true, reply) }
        if reply >= backchannelWords {
            return (asked || QuestionDetector.heuristicScore(turn.text) >= QuestionDetector.fallbackScore ? true : nil, reply)
        }
        // No spoken reply to a request ("And if you could write the SQL for this.") may be the candidate typing.
        return (asked || QuestionDetector.heuristicScore(turn.text) >= requestScore ? nil : false, reply)
    }

    // MARK: Cases

    struct Stats: Equatable {
        var name = ""
        var candidate = ""
        var minutes = 0.0
        var interviewerTurns = 0
        /// Turns the free pre-check skips (no model call).
        var skippedFree = 0
        /// Interviewer turns that end without closing punctuation: often a sentence cut by a pause.
        var unfinished = 0
        /// Early checks the turns' length allows, at most (5 s and 10 words, then every 3 s).
        var earlyChecks = 0
        var answer = 0
        var dontAnswer = 0
        var unclear = 0

        mutating func add(_ o: Stats) {
            minutes += o.minutes; interviewerTurns += o.interviewerTurns; skippedFree += o.skippedFree
            unfinished += o.unfinished; earlyChecks += o.earlyChecks; answer += o.answer; dontAnswer += o.dontAnswer; unclear += o.unclear
        }

        var line: String {
            "\(Int(minutes.rounded())) min · \(interviewerTurns) interviewer turns (\(skippedFree) skipped free, \(unfinished) end mid-sentence, "
                + "≤\(earlyChecks) early checks) · labeled \(answer) answer, \(dontAnswer) don't answer, \(unclear) unclear (left out)"
        }
    }

    /// The suite an imported file's cases belong to.
    static func suite(_ name: String) -> String { "transcript:\(name)" }

    /// One detection case per labeled interviewer turn. Case IDs come from the file name and the turn's
    /// start, so a re-import keeps the IDs of unchanged turns and eval runs can say what changed.
    static func cases(name: String, words: [Word], candidate: String) -> (cases: [EvalCase], stats: Stats) {
        let turns = turns(words, candidate: candidate)
        var stats = Stats(name: name, candidate: candidate, minutes: ((words.last?.end ?? 0) - (words.first?.start ?? 0)) / 60)
        var cases: [EvalCase] = []
        for (i, turn) in turns.enumerated() where turn.speaker == .interviewer {
            stats.interviewerTurns += 1
            let text = turn.text
            if QuestionDetector.prefilter(text) != nil { stats.skippedFree += 1 }
            if let last = text.last, !".?!".contains(last) { stats.unfinished += 1 }
            let length = turn.end - turn.start
            if length >= Copilot.earlyAfterSeconds, turn.words.count >= Copilot.earlyAfterWords {
                stats.earlyChecks += 1 + Int((length - Copilot.earlyAfterSeconds) / 3)
            }
            let (label, reply) = label(i, in: turns)
            guard let shouldAnswer = label else { stats.unclear += 1; continue }
            if shouldAnswer { stats.answer += 1 } else { stats.dontAnswer += 1 }
            let utterance = Utterance(speaker: .interviewer, text: text, start: date(turn.start), end: date(turn.end))
            let input = QuestionDetector.input(turn: utterance, conversation: conversation(turns, asOf: turn.end), answers: [])
            var c = EvalCase(kind: .detection, title: "\(shouldAnswer ? "Answer" : "Don't answer"): “\(text.prefix(80))”")
            c.id = caseID(name: name, start: turn.start)
            c.suite = suite(name)
            c.note = "Imported from \(name) at \(clock(turn.start)); the candidate replied with \(reply) word\(reply == 1 ? "" : "s")."
            c.transcript = input.transcript
            c.utteranceText = input.turn
            c.shouldAnswer = shouldAnswer
            cases.append(c)
        }
        return (cases, stats)
    }

    static func caseID(name: String, start: TimeInterval) -> UUID {
        let bytes = Array(SHA256.hash(data: Data("\(suite(name))@\(Int((start * 1000).rounded()))".utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: Files

    /// The transcripts to import: files as given, and the `.json` files in folders given.
    static func files(_ paths: [String]) -> [URL] {
        paths.flatMap { path -> [URL] in
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return [url] }
            let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            return items.filter { $0.pathExtension.lowercased() == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    /// Reads one file and builds its cases. `candidate` names the candidate's speaker label; nil picks it.
    static func load(_ url: URL, candidate: String? = nil) throws -> (cases: [EvalCase], stats: Stats) {
        let words = try words(from: Data(contentsOf: url))
        let who: String
        if let candidate {
            guard words.contains(where: { $0.speaker == candidate }) else { throw ImportError.unknownSpeaker(candidate) }
            who = candidate
        } else {
            who = try self.candidate(in: words)
        }
        return cases(name: url.deletingPathExtension().lastPathComponent, words: words, candidate: who)
    }
}
