import Foundation

/// When an interviewer turn still in progress is checked for a question, so a long question is answered
/// before the interviewer stops. Each check is a fast-model call. In 72 recorded interviews, checking every
/// few seconds while the speech passed the pre-check would have made five times as many calls as deciding
/// the turns themselves, most of them over long stretches with no question in them (introductions, the
/// company, the role). So after a turn's first check it's checked again only when what was said since then
/// sounds like a question: 75% fewer checks, with the first check after a question as likely and sooner
/// after it (a few turns asked with "walk me through…" and a period lose theirs, and are answered when they
/// end). `maxPerTurn` bounds a long turn full of questions. Live (`Copilot.interviewerSpoke`) and
/// imported transcripts (`TranscriptImport.earlyChecks`) use the same rule.
enum EarlyCheck {
    /// A turn earns its first check once it has run this long and has this many words…
    static let afterSeconds: TimeInterval = 5
    static let afterWords = 10
    /// …and is checked again at most this often while the interviewer keeps talking…
    static let recheckSeconds: TimeInterval = 3
    /// …and no more than this many times in all.
    static let maxPerTurn = 8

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

    private static let trailingIncompleteWords: Set<String> = [
        "and", "or", "but", "so", "if", "when", "while", "because", "since", "that", "which", "who",
        "of", "to", "for", "with", "in", "on", "at", "by", "from", "about", "into", "as",
        "the", "a", "an", "your", "our", "my", "this", "these", "those",
        "is", "are", "was", "were", "be", "will", "would", "could", "should",
        "want", "trying", "going",
    ]

    private static let subordinateOpeners = ["while ", "although ", "unless ", "because ", "since "]

    /// True when the speech in progress clearly cuts off mid-clause (trailing ellipsis, comma, dash,
    /// conjunction/preposition/article/auxiliary, or an unclosed subordinate clause), so an early check
    /// should wait for the interviewer to finish.
    static func endsIncomplete(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if ["...", "…", ",", ":", ";", "—", "–", "-"].contains(where: { trimmed.hasSuffix($0) }) { return true }
        if let last = trimmed.last, ".?!。？！؟".contains(last) { return false }
        let lastWord = trimmed.split(whereSeparator: { $0.isWhitespace }).last
            .map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
        if trailingIncompleteWords.contains(lastWord) { return true }
        let trailingClause = trimmed.lastIndex(where: { ".?!。？！؟".contains($0) })
            .map { String(trimmed[trimmed.index(after: $0)...]) } ?? trimmed
        let lowerClause = trailingClause.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lowerClause.contains(",") {
            if subordinateOpeners.contains(where: { lowerClause.hasPrefix($0) }) { return true }
            if lowerClause.hasPrefix("if "),
               lowerClause.range(of: #"\b(what|how|why|which|where|who|would|could|can|do|does|did|is|are)\b"#,
                                 options: .regularExpression) == nil {
                return true
            }
        }
        return false
    }

    /// Whether a turn's speech so far, `duration` after its first words, is due a check (the time between
    /// checks aside).
    static func isDue(_ text: String, duration: TimeInterval, after record: Record, language: String = "en") -> Bool {
        guard record.checks < maxPerTurn, duration >= afterSeconds, QuestionDetector.effectiveUnitCount(text) >= afterWords,
              !endsIncomplete(text), QuestionDetector.prefilter(text, language: language) == nil else { return false }
        return record.checks == 0 || soundsLikeAQuestion(newSpeech(text, since: record.checkedText))
    }

    /// What was said since `checked`, from the start of the sentence the last check read unfinished: a check
    /// can fall mid-sentence ("…so can you walk me" | "through the ledger design."), and the rest of that
    /// sentence alone may not sound like a question.
    static func newSpeech(_ text: String, since checked: String) -> String {
        var idx = text.startIndex
        var cIdx = checked.startIndex
        while idx < text.endIndex && cIdx < checked.endIndex && text[idx] == checked[cIdx] {
            idx = text.index(after: idx)
            cIdx = checked.index(after: cIdx)
        }
        guard idx < text.endIndex else { return "" }
        let sentenceStart = text[..<idx].lastIndex(where: { ".?!。？！؟".contains($0) }).map { text.index(after: $0) } ?? text.startIndex
        return String(text[sentenceStart...]).trimmingCharacters(in: .whitespaces)
    }

    /// A "?", a question starter or phrase (`QuestionDetector.questionScore`; length alone doesn't count), or a
    /// request for more.
    static func soundsLikeAQuestion(_ speech: String) -> Bool {
        QuestionDetector.hasQuestionMark(speech) || QuestionDetector.heuristicScore(speech) >= QuestionDetector.questionScore
            || QuestionDetector.asksForMore(speech)
    }
}
