import Foundation

/// Interviewers pause mid-sentence: "So if you had to add a fourth processor to it, … what's the first thing
/// you'd look at?" The speech engine ends the turn at the pause, so the copilot would answer half a question.
/// A turn that ends looking unfinished waits a little longer for the interviewer to go on, and speech that
/// comes in that time joins the same turn. Live (`Transcript`) and imported transcripts (`TranscriptImport`)
/// use the same rule.
enum TurnJoin {
    /// The extra wait, on top of the engine's own end of turn, for a turn that ends mid-sentence. With
    /// Deepgram's 1.2 s that's 2.5 s of silence in all: in 72 recorded interviews, 79% of the sentences cut by
    /// a pause went on within it. Turns that end like a finished sentence don't wait.
    static let extraWait: TimeInterval = 1.3

    /// Words a sentence never ends on, even when the engine put a period after them ("…to the.", "…and."):
    /// streaming speech-to-text punctuates each piece without the words that follow, so a pause can end a
    /// piece with a period mid-sentence.
    static let neverLast: Set<String> = [
        "and", "or", "but", "because", "if", "than", "the", "an", "your", "my", "our", "their",
        "um", "uh", "er", "erm", "uhm",
    ]

    /// Words a sentence doesn't usually end on: conjunctions, articles, prepositions, fillers, and the like.
    /// Without closing punctuation, a turn ending on one of these is unfinished.
    static let continuations: Set<String> = neverLast.union([
        "so", "cause", "then", "that", "which", "who", "whom", "whose",
        "what", "when", "where", "how", "why", "whether", "while", "as", "like",
        "a", "this", "these", "those", "his", "her", "its",
        "of", "to", "for", "with", "in", "on", "at", "from", "by", "about", "into", "onto", "over", "under",
        "between", "through", "during", "without", "within", "via", "per",
        "is", "are", "was", "were", "be", "been", "being", "am", "do", "does", "did", "have", "has", "had",
        "can", "could", "would", "should", "will", "might", "must", "you", "we", "i", "they",
        "hmm",
    ])

    /// Whether a turn's text ends mid-sentence: on a comma, dash, colon or trailing dots, or on a word a
    /// sentence doesn't end on. "?" and "!" are finished; "." is finished unless it follows a word in `neverLast`.
    static func looksUnfinished(_ text: String) -> Bool {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, "\"”’')".contains(last) { t.removeLast() }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return false }
        if t.hasSuffix("...") || t.hasSuffix("…") { return true }
        if ",;:-–—".contains(last) { return true }
        if "?!".contains(last) { return false }
        guard let word = t.split(whereSeparator: { $0.isWhitespace }).last else { return false }
        let lastWord = word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols))
        return (last == "." ? neverLast : continuations).contains(lastWord)
    }

    /// How much longer than the engine's own end of turn a turn waits: `extraWait` for an interviewer turn that
    /// looks unfinished, none otherwise (finished sentences, and the candidate's turns, which trigger nothing).
    static func wait(after text: String, from speaker: Speaker) -> TimeInterval {
        speaker == .interviewer && looksUnfinished(text) ? extraWait : 0
    }

    /// Whether, in a recorded transcript, speech `silence` seconds after a turn's last word is still the same
    /// turn: within the engine's own `turnGap`, plus `wait(after:from:)`. The text is read only past `turnGap`.
    static func continues(_ text: @autoclosure () -> String, from speaker: Speaker, after silence: TimeInterval,
                          turnGap: TimeInterval) -> Bool {
        silence < turnGap || silence < turnGap + wait(after: text(), from: speaker)
    }
}
