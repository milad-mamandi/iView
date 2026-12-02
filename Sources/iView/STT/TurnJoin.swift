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

    /// Words a sentence doesn't end on: conjunctions, articles, prepositions, fillers, and the like.
    static let continuations: Set<String> = [
        "and", "or", "but", "so", "because", "cause", "if", "then", "than", "that", "which", "who", "whom", "whose",
        "what", "when", "where", "how", "why", "whether", "while", "as", "like",
        "the", "a", "an", "this", "these", "those", "your", "my", "our", "their", "his", "her", "its",
        "of", "to", "for", "with", "in", "on", "at", "from", "by", "about", "into", "onto", "over", "under",
        "between", "through", "during", "without", "within", "via", "per",
        "is", "are", "was", "were", "be", "been", "being", "am", "do", "does", "did", "have", "has", "had",
        "can", "could", "would", "should", "will", "might", "must", "you", "we", "i", "they",
        "um", "uh", "er", "erm", "uhm", "hmm",
    ]

    /// Whether a turn's text ends mid-sentence: on a comma, dash, colon or trailing dots, or on a word a
    /// sentence doesn't end on. Closing punctuation (". ? !") is finished, whatever comes before it.
    static func looksUnfinished(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return false }
        if t.hasSuffix("...") || t.hasSuffix("…") { return true }
        if ".?!".contains(last) { return false }
        if ",;:-–—".contains(last) { return true }
        guard let word = t.split(whereSeparator: { $0.isWhitespace }).last else { return false }
        let bare = word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols))
        return continuations.contains(bare)
    }

    /// Whether, in a recorded transcript, speech `silence` seconds after a turn's last word is still the same
    /// turn: always within the engine's own `turnGap`, and within `extraWait` more when the turn looks unfinished.
    static func continues(_ text: String, after silence: TimeInterval, turnGap: TimeInterval) -> Bool {
        silence < turnGap || (silence < turnGap + extraWait && looksUnfinished(text))
    }
}
