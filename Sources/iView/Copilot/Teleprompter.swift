import Foundation

/// Splits a script into points and tracks which ones the candidate has already said.
struct ScriptPoint: Identifiable, Hashable {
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

struct TeleprompterTracker {
    private(set) var covered: Set<Int> = []
    private var spoken: [String] = []
    private var pointPhrases: [Int: Set<[String]>] = [:]
    private var pointWords: [Int: Set<String>] = [:]

    init(points: [ScriptPoint], carrying previous: TeleprompterTracker? = nil) {
        var phraseCounts: [[String]: Int] = [:]
        for p in points where p.kind == .text {
            let tokens = Retriever.tokens(MarkedText.plain(p.text))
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

    func next(in points: [ScriptPoint]) -> Int? {
        points.first { $0.kind == .text && pointWords[$0.id] != nil && !covered.contains($0.id) }?.id
    }
}
