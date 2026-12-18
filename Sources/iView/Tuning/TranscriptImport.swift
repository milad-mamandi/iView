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
    /// How long after a word is said its final text reaches the transcript (Deepgram's endpointing).
    static let finalDelay = DeepgramEngine.endpointingSeconds
    /// A candidate reply this long usually indicates an answer, unless the turn was a backchannel or filler.
    static let answerWords = 12
    /// A reply this short is no answer: "yeah", "mm-hmm", "okay sure".
    static let backchannelWords = 3
    /// The heuristic score of a turn that opens with a question starter ("if you", "can you"…).
    static let requestScore = 0.5
    /// A reply may start this much before the turn's last word ends (people answer a question they see coming).
    static let replyOverlap: TimeInterval = 0.3
    /// A turn the pre-check skips, said this soon after the candidate spoke, is a backchannel to them.
    static let backchannelWindow: TimeInterval = 1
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

    /// The JSON shapes seen so far: ElevenLabs Scribe (`words[]` with `text`, `type`, `speaker_id`), a
    /// `words[]` list with `word` and a numeric `speaker`, and Deepgram's prerecorded response
    /// (`results.channels[0].alternatives[0].words` with `punctuated_word`).
    private struct File: Decodable {
        var words: [RawWord]?
        var results: Results?
        struct Results: Decodable { var channels: [Channel] }
        struct Channel: Decodable { var alternatives: [Alternative] }
        struct Alternative: Decodable { var words: [RawWord] }

        /// Deepgram's words, if this is a Deepgram response.
        var deepgramWords: [RawWord]? { results?.channels.first?.alternatives.first?.words }
    }

    private struct RawWord: Decodable {
        var text: String?
        var start: Double?
        var end: Double?
        var type: String?
        var speaker: String?

        private enum CodingKeys: String, CodingKey { case text, word, punctuated_word, start, end, type, speaker_id, speaker }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = (try? c.decode(String.self, forKey: .punctuated_word)) ?? (try? c.decode(String.self, forKey: .text))
                ?? (try? c.decode(String.self, forKey: .word))
            start = try? c.decode(Double.self, forKey: .start)
            end = try? c.decode(Double.self, forKey: .end)
            type = try? c.decode(String.self, forKey: .type)
            speaker = (try? c.decode(String.self, forKey: .speaker_id)) ?? (try? c.decode(String.self, forKey: .speaker))
                ?? (try? c.decode(Int.self, forKey: .speaker)).map { "speaker_\($0)" }
        }

        var word: Word? {
            guard type == nil || type == "word", // not spacing or an audio event
                  let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  let start, let end else { return nil }
            return Word(text: text, start: start, end: max(start, end), speaker: speaker ?? "speaker_0")
        }
    }

    static func words(from data: Data) throws -> [Word] {
        guard let file = try? JSONDecoder().decode(File.self, from: data), let raw = file.words ?? file.deepgramWords else {
            throw ImportError.unreadable
        }
        let words = raw.compactMap(\.word)
        guard !words.isEmpty else { throw ImportError.noWords }
        // Stable by start time: words of one instant keep the file's order.
        return words.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    // MARK: Who is the candidate

    /// The speakers with enough of the talk to be the candidate or the interviewer.
    static func speakers(in words: [Word]) -> [String: Int] {
        var share: [String: Int] = [:]
        for w in words { share[w.speaker, default: 0] += 1 }
        return share.filter { Double($0.value) >= minSpeakerShare * Double(words.count) }
    }

    /// The candidate is the speaker who answers other people's questions: each turn ending in "?" that
    /// another speaker answers counts for the one answering and against the one asking. Ties go to the
    /// speaker who asks fewest questions for how much they talk.
    static func candidate(in words: [Word]) throws -> String {
        let share = speakers(in: words)
        guard share.count >= 2 else { throw ImportError.oneSpeaker }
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
        func questionRate(_ s: String) -> Double { Double(asked[s] ?? 0) / Double(share[s]!) }
        return share.keys.sorted().max { a, b in
            let (sa, sb) = (answered[a] ?? 0, answered[b] ?? 0)
            return sa != sb ? sa < sb : questionRate(a) > questionRate(b) // fewer questions per word is the larger
        }!
    }

    // MARK: Turns

    /// Splits each side into turns at `gap` of that side's silence; every speaker but the candidate is the
    /// interviewer (one call-audio channel live). An interviewer turn that ends mid-sentence waits longer, as
    /// live does (`TurnJoin`). Sorted by start.
    static func turns(_ words: [Word], candidate: String, gap: TimeInterval = turnGap) -> [Turn] {
        var turns: [Turn] = []
        var open: [Speaker: Int] = [:]
        for w in words {
            let side: Speaker = w.speaker == candidate ? .me : .interviewer
            if let i = open[side], TurnJoin.continues(turns[i].text, from: side, after: w.start - turns[i].end, turnGap: gap) {
                turns[i].words.append(w)
            } else {
                turns.append(Turn(speaker: side, words: [w]))
                open[side] = turns.count - 1
            }
        }
        return turns.sorted { $0.start < $1.start }
    }

    /// When live detection decides a turn: at the turn's end, `turnGap` after its last word, and `TurnJoin.extraWait`
    /// later for a turn that ended mid-sentence.
    static func decidedAt(_ turn: Turn) -> TimeInterval {
        turn.end + turnGap + TurnJoin.wait(after: turn.text, from: turn.speaker)
    }

    /// The conversation as the live transcript held it at `t`: turns begun by then, cut to the words whose
    /// final text had arrived by then (`finalDelay` after they were said).
    static func conversation(_ turns: [Turn], asOf t: TimeInterval) -> [Utterance] {
        turns.compactMap { turn in
            let said = turn.words.filter { $0.end + finalDelay <= t }
            guard !said.isEmpty else { return nil }
            let cut = Turn(speaker: turn.speaker, words: said)
            return Utterance(speaker: cut.speaker, text: cut.text, start: date(cut.start), end: date(cut.end))
        }
    }

    static func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    // MARK: Labels

    struct Label: Equatable {
        /// true: answer it; false: let it pass; nil: unclear (left out).
        var shouldAnswer: Bool?
        /// Words the candidate said in reply.
        var replyWords: Int
    }

    /// What the candidate did after an interviewer turn. The reply is what the candidate said from the turn's
    /// end until the interviewer next said something worth classifying, so an interviewer's "mm-hmm" in the
    /// middle of an answer doesn't cut it short.
    /// - A turn without a "?" that the candidate talked through (their own turn began before it and goes on
    ///   past it), or that the pre-check skips and came right after the candidate spoke, is a backchannel to
    ///   the candidate: let it pass.
    /// - A reply of `answerWords` or more is an answer, except after a trivial non-question.
    /// - A short reply answers a turn that asked something ("?" or a strong question score), else it's unclear.
    /// - A backchannel or silence lets a statement pass; after a question ("Does that sound good?" "Yeah.") or a
    ///   request (a question starter, `requestScore`: the candidate may be typing) it's unclear.
    static func label(_ index: Int, in turns: [Turn]) -> Label {
        let turn = turns[index]
        guard turn.speaker == .interviewer else { return Label(shouldAnswer: nil, replyWords: 0) }
        let asked = turn.text.contains("?")
        let mine = turns.filter { $0.speaker == .me }
        if !asked {
            let talkedThrough = mine.contains { $0.start < turn.start && $0.end > turn.end }
            let afterMe = QuestionDetector.prefilter(turn.text) != nil
                && mine.contains { $0.end <= turn.start && $0.end > turn.start - backchannelWindow }
            if talkedThrough || afterMe { return Label(shouldAnswer: false, replyWords: 0) }
        }
        let until = turns[(index + 1)...].first { $0.speaker == .interviewer && QuestionDetector.prefilter($0.text) == nil }?.start
            ?? .infinity
        let reply = mine.flatMap(\.words).filter { $0.start >= turn.end - replyOverlap && $0.start < until }.count
        let score = QuestionDetector.heuristicScore(turn.text)
        // A following monologue cannot establish that a filler or acknowledgment requested an answer.
        if !asked, QuestionDetector.isTrivial(turn.text), reply >= backchannelWords {
            return Label(shouldAnswer: nil, replyWords: reply)
        }
        let shouldAnswer: Bool? = if reply >= answerWords { true }
            else if reply >= backchannelWords { asked || score >= QuestionDetector.fallbackScore ? true : nil }
            else { asked || score >= requestScore ? nil : false }
        return Label(shouldAnswer: shouldAnswer, replyWords: reply)
    }

    // MARK: Cases

    struct Stats: Equatable {
        var minutes = 0.0
        var interviewerTurns = 0
        /// Turns the free pre-check skips (no model call).
        var skippedFree = 0
        /// Interviewer turns that end without closing punctuation: often a sentence cut by a pause.
        var unfinished = 0
        /// Early checks live would make at most (`earlyChecks(_:)`).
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
                + "~\(earlyChecks) early checks) · labeled \(answer) answer, \(dontAnswer) don't answer, \(unclear) unclear (left out)"
        }
    }

    /// One imported interview.
    struct Imported {
        var name: String
        var candidate: String
        var cases: [EvalCase]
        var stats: Stats
    }

    /// The suite an imported file's cases belong to.
    static func suite(_ name: String) -> String { EvalCase.importedSuitePrefix + name }

    /// About the early checks live would make on a turn if none found a question, by `EarlyCheck`: each as
    /// soon as the words said by then are due one, at least `EarlyCheck.recheckSeconds` apart. (Live checks
    /// only when a piece of speech becomes final, so its count can differ a little.)
    static func earlyChecks(_ turn: Turn) -> Int {
        var record = EarlyCheck.Record()
        var t = turn.start + EarlyCheck.afterSeconds
        while t <= turn.end {
            let said = Turn(speaker: .interviewer, words: turn.words.filter { $0.end <= t }).text
            if EarlyCheck.isDue(said, duration: t - turn.start, after: record) {
                record.checked(said)
                t += EarlyCheck.recheckSeconds
            } else if let next = turn.words.first(where: { $0.end > t }) {
                t = next.end // wait for more speech
            } else { break }
        }
        return record.checks
    }

    /// One detection case per labeled interviewer turn. Case IDs come from the file name and the turn's
    /// start, so a re-import keeps the IDs of unchanged turns and eval runs can say what changed. The last
    /// question is the most recent earlier turn the candidate answered, standing in for live's last answer.
    static func cases(name: String, words: [Word], candidate: String) -> Imported {
        let turns = turns(words, candidate: candidate)
        var stats = Stats(minutes: ((words.last?.end ?? 0) - (words.first?.start ?? 0)) / 60)
        var cases: [EvalCase] = []
        var lastAnswered: String?
        var lastAnsweredAt: TimeInterval?
        for (i, turn) in turns.enumerated() where turn.speaker == .interviewer {
            stats.interviewerTurns += 1
            let text = turn.text
            if QuestionDetector.prefilter(text) != nil { stats.skippedFree += 1 }
            if let last = text.last, !".?!".contains(last) { stats.unfinished += 1 }
            stats.earlyChecks += earlyChecks(turn)
            let label = label(i, in: turns)
            defer {
                if label.shouldAnswer == true {
                    lastAnswered = text
                    lastAnsweredAt = turn.end
                }
            }
            guard let shouldAnswer = label.shouldAnswer else { stats.unclear += 1; continue }
            if shouldAnswer { stats.answer += 1 } else { stats.dontAnswer += 1 }
            let utterance = Utterance(speaker: .interviewer, text: text, start: date(turn.start), end: date(turn.end))
            var input = QuestionDetector.input(turn: utterance, conversation: conversation(turns, asOf: decidedAt(turn)), answers: [])
            input.lastQuestion = lastAnswered
            var candidateResponded = false
            if let lastAnsweredAt {
                let wordsSpoken = turns
                    .filter { $0.speaker == .me && $0.end > lastAnsweredAt && $0.start < turn.start }
                    .reduce(0) { $0 + $1.words.count }
                candidateResponded = wordsSpoken >= QuestionDetector.minCandidateWordsForReask
            }
            input.candidateRespondedSinceLastAnswer = candidateResponded
            var c = EvalCase(kind: .detection, title: "\(shouldAnswer ? "Answer" : "Don't answer"): “\(text.prefix(80))”")
            c.id = caseID(name: name, start: turn.start)
            c.suite = suite(name)
            c.note = "Imported from \(name) at \(clock(turn.start)); the candidate replied with \(label.replyWords) "
                + "word\(label.replyWords == 1 ? "" : "s")."
            c.transcript = input.transcript
            c.utteranceText = input.turn
            c.lastQuestion = input.lastQuestion
            c.candidateRespondedSinceLastAnswer = input.candidateRespondedSinceLastAnswer
            c.shouldAnswer = shouldAnswer
            cases.append(c)
        }
        return Imported(name: name, candidate: candidate, cases: cases, stats: stats)
    }

    static func caseID(name: String, start: TimeInterval) -> UUID {
        stableID("\(suite(name))@\(Int((start * 1000).rounded()))")
    }

    /// The timestamp-based ID of a reviewed snapshot stays with that text and its history.
    /// A later import of a changed turn at the same timestamp gets its own repeatable ID.
    static func revisedCaseID(anchor: UUID, text: String) -> UUID {
        stableID("\(anchor.uuidString)@\(text)")
    }

    private static func stableID(_ value: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(value.utf8))).prefix(16)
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

    /// A file's name, which is also its suite: two files with one name are one interview to the importer.
    static func name(of url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    /// Reads one file and builds its cases. `candidate` names the candidate's speaker label; nil picks it.
    static func load(_ url: URL, candidate: String? = nil) throws -> Imported {
        let words = try words(from: Data(contentsOf: url))
        let who: String
        if let candidate {
            guard words.contains(where: { $0.speaker == candidate }) else { throw ImportError.unknownSpeaker(candidate) }
            guard speakers(in: words).count >= 2 else { throw ImportError.oneSpeaker }
            who = candidate
        } else {
            who = try self.candidate(in: words)
        }
        return cases(name: name(of: url), words: words, candidate: who)
    }
}
