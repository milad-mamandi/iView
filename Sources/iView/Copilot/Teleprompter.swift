import Foundation

/// Splits a script into points and tracks which ones the candidate has already said.
struct ScriptPoint: Identifiable, Hashable {
    static let openerID = -1
    enum Kind { case text, header, code }
    var id: Int
    var kind: Kind
    var text: String
}

enum ScriptParser {
    static func points(_ script: String) -> [ScriptPoint] {
        var out: [ScriptPoint] = []
        var inCode = false
        var code = ""
        for raw in script.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if inCode {
                    code += raw
                    out.append(ScriptPoint(id: out.count, kind: .code, text: code))
                    code = ""
                    inCode = false
                } else {
                    inCode = true
                    code = raw + "\n"
                }
                continue
            }
            if inCode { code += raw + "\n"; continue }
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") {
                out.append(ScriptPoint(id: out.count, kind: .header,
                                       text: line.trimmingCharacters(in: CharacterSet(charactersIn: "# "))))
            } else {
                out.append(ScriptPoint(id: out.count, kind: .text, text: line))
            }
        }
        if inCode, !code.isEmpty { out.append(ScriptPoint(id: out.count, kind: .code, text: code)) }
        return out
    }

    /// System-design style answers split into stages at `## ` headers.
    static func stages(_ script: String) -> [(title: String, body: String)] {
        var stages: [(String, String)] = []
        var title: String?
        var body = ""
        for line in script.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                if let t = title { stages.append((t, body.trimmingCharacters(in: .whitespacesAndNewlines))) }
                title = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                body = ""
            } else {
                body += line + "\n"
            }
        }
        if let t = title { stages.append((t, body.trimmingCharacters(in: .whitespacesAndNewlines))) }
        return stages
    }
}

/// A phrase located in the script. Word offsets ignore punctuation and styling.
struct SpokenPhrase: Equatable {
    let point: Int
    let words: Range<Int>

    static func separatesWords(_ character: Character) -> Bool { !character.isLetter && !character.isNumber }

    static func words(in text: String) -> [Substring] {
        text.split(whereSeparator: separatesWords)
    }
}

struct TeleprompterTracker {
    private(set) var covered: Set<Int> = []
    private(set) var referenced: Set<Int> = []
    private(set) var phrase: SpokenPhrase?
    private var scriptWords: [Int: [String]] = [:]
    private var finalWords: [String] = []
    private var finalReadThrough: [Int: Int] = [:]
    private var spoken: [String] = []
    private var pointPhrases: [Int: Set<[String]>] = [:]
    private var pointWords: [Int: Set<String>] = [:]

    /// How many words have been read in each point (including live provisional speech).
    var readThrough: [Int: Int] {
        var out = finalReadThrough
        if let phrase {
            out[phrase.point] = max(out[phrase.point] ?? 0, phrase.words.upperBound)
        }
        return out
    }

    /// Blocks whole-row dimming while the speaker is actively reading the first half of a point.
    func isDimmed(_ id: Int) -> Bool {
        guard covered.contains(id) else { return false }
        if let phrase, phrase.point == id, let total = scriptWords[id]?.count, total > 0 {
            return phrase.words.upperBound >= max(1, total - 2)
        }
        return true
    }

    var dimmed: Set<Int> {
        Set(covered.filter { isDimmed($0) })
    }

    init(points: [ScriptPoint], carrying previous: TeleprompterTracker? = nil) {
        var phraseCounts: [[String]: Int] = [:]
        for p in points where p.kind == .text {
            let plain = MarkedText.plain(p.text)
            scriptWords[p.id] = SpokenPhrase.words(in: plain).map { $0.lowercased() }
            let tokens = Retriever.tokens(plain)
            let words = Set(tokens)
            let phrases = Self.phrases(tokens)
            pointPhrases[p.id] = phrases
            for phrase in phrases { phraseCounts[phrase, default: 0] += 1 }
            if words.count >= 2 { pointWords[p.id] = words }
        }
        pointPhrases = pointPhrases.mapValues { $0.filter { phraseCounts[$0] == 1 } }
        if let previous {
            covered = previous.covered.filter { pointWords[$0] != nil }
            spoken = previous.spoken
            finalWords = previous.finalWords
            finalReadThrough = previous.finalReadThrough.filter { pointWords[$0.key] != nil }
            referenced = previous.referenced
            phrase = previous.phrase
        }
    }

    // A distinctive three-word phrase can identify a long bullet even when the speaker paraphrases the rest.
    private static func phrases(_ tokens: [String]) -> Set<[String]> {
        guard tokens.count >= 3 else { return [] }
        return Set((2..<tokens.count).compactMap { end in
            let phrase = Array(tokens[(end - 2)...end])
            return phrase.allSatisfy { $0.count >= 5 } && Set(phrase).count == 3 ? phrase : nil
        })
    }

    /// Feeds newly spoken words; returns true if coverage changed.
    mutating func hear(_ text: String, interim: Bool = false) -> Bool {
        // Interim transcripts replace one another. Only finals enter the rolling history.
        let words = SpokenPhrase.words(in: text).map { $0.lowercased() }
        let tail = Array((finalWords + words).suffix(8))
        phrase = words.isEmpty ? nil : locate(tail)
        if !interim {
            finalWords = tail
            if let phrase {
                finalReadThrough[phrase.point] = max(finalReadThrough[phrase.point] ?? 0, phrase.words.upperBound)
                if phrase.words.count >= 4 { referenced.insert(phrase.point) }
            }
        }
        let tokens = Retriever.tokens(text)
        let recent = Array((spoken + tokens).suffix(60))
        if !interim { spoken = recent }
        let window = Set(recent)
        let phrases = Self.phrases(tokens)
        var changed = false
        for (id, words) in pointWords where !covered.contains(id) {
            let hits = words.intersection(window).count
            let needed = max(2, Int((Double(words.count) * 0.45).rounded(.up)))
            // Require stronger evidence before committing coverage from a provisional transcript.
            if interim && (hits < 4 || hits * 4 < words.count * 3) { continue }
            let phraseMatch = !interim && pointPhrases[id]?.isDisjoint(with: phrases) == false
            if hits >= min(needed, words.count) || phraseMatch {
                covered.insert(id)
                changed = true
            }
        }
        return changed
    }

    /// Longest unambiguous phrase ending at the last spoken word. Revised interims
    /// are matched from the last final, so a correction can move or clear the highlight.
    private func locate(_ tail: [String]) -> SpokenPhrase? {
        guard tail.count >= 2 else { return nil }
        for length in stride(from: tail.count, through: 2, by: -1) {
            let suffix = tail.suffix(length)
            var match: SpokenPhrase?
            for (id, words) in scriptWords where words.count >= length {
                for end in length...words.count where words[end - 1] == tail.last {
                    let range = (end - length)..<end
                    guard words[range].elementsEqual(suffix) else { continue }
                    if match != nil { return nil }
                    match = SpokenPhrase(point: id, words: range)
                }
            }
            if let match { return match }
        }
        return nil
    }

    func next(in points: [ScriptPoint]) -> Int? {
        points.first { $0.kind == .text && pointWords[$0.id] != nil && !covered.contains($0.id) }?.id
    }
}
