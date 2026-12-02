import Foundation

/// When an interviewer turn still in progress is checked for a question, so a long question is answered
/// before the interviewer stops. Each check is a fast-model call. In 72 recorded interviews, checking every
/// few seconds while the speech passed the pre-check would have made five times as many calls as deciding
/// the turns themselves, most of them over long stretches with no question in them (introductions, the
/// company, the role). So after a turn's first check it's checked again only when what was said since then
/// sounds like a question: 79% fewer checks, and as many turns checked after their question mark, sooner
/// after it. `maxPerTurn` bounds a long turn full of questions. Live (`Copilot.interviewerSpoke`) and
/// imported transcripts (`TranscriptImport.earlyChecks`) use the same rule.
enum EarlyCheck {
    /// A turn earns its first check once it has run this long and has this many words…
    static let afterSeconds: TimeInterval = 5
    static let afterWords = 10
    /// …and is checked again at most this often while the interviewer keeps talking…
    static let recheckSeconds: TimeInterval = 3
    /// …and no more than this many times in all.
    static let maxPerTurn = 8
    /// What was said since the last check sounds like a question when it holds a "?" or scores this much on
    /// `QuestionDetector.heuristicScore` (a question starter or phrase, not just length).
    static let recheckScore = 0.3

    /// A turn's checks so far.
    struct Record: Equatable {
        var checks = 0
        /// The speech the last check read.
        var checkedText = ""

        mutating func checked(_ text: String) {
            checks += 1
            checkedText = text
        }
    }

    /// Whether a turn's speech so far, `duration` after its first words, is due a check (the time between
    /// checks aside).
    static func isDue(_ text: String, duration: TimeInterval, after record: Record) -> Bool {
        guard record.checks < maxPerTurn, duration >= afterSeconds,
              text.split(whereSeparator: { $0.isWhitespace }).count >= afterWords,
              QuestionDetector.prefilter(text) == nil else { return false }
        guard record.checks > 0 else { return true }
        // Finals only add to a turn's text, so what's new is what follows the text last checked.
        let new = text.hasPrefix(record.checkedText) ? String(text.dropFirst(record.checkedText.count)) : text
        return soundsLikeAQuestion(new)
    }

    static func soundsLikeAQuestion(_ speech: String) -> Bool {
        speech.contains("?") || QuestionDetector.heuristicScore(speech) >= recheckScore
    }
}
