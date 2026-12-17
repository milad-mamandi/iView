import Foundation

/// BM25 search over the profile's documents, stories and prep answers, so each live answer
/// gets the most relevant excerpts without sending everything every time.
struct Retriever {
    struct Chunk: Hashable {
        var source: String
        var text: String
    }

    private(set) var chunks: [Chunk] = []
    private var termFreqs: [[String: Int]] = []
    private var docFreq: [String: Int] = [:]
    private var avgLen: Double = 1

    init(profile: Profile?, projects: [ProjectContext] = []) {
        var c: [Chunk] = []
        if let profile {
            // `AnswerPrompt.system()` already includes the leading brief and story/doc budgets;
            // only index overflow tails plus unincluded material.
            if profile.resumeText.count > Profile.maxResumeBriefChars {
                c += Self.split(String(profile.resumeText.dropFirst(Profile.maxResumeBriefChars)), source: "Resume (continued)")
            }
            if profile.jobDescription.count > Profile.maxJDBriefChars {
                c += Self.split(String(profile.jobDescription.dropFirst(Profile.maxJDBriefChars)), source: "Job description (continued)")
            }
            if profile.companyNotes.count > Profile.maxCompanyNotesBriefChars {
                c += Self.split(String(profile.companyNotes.dropFirst(Profile.maxCompanyNotesBriefChars)), source: "Company notes (continued)")
            }
            var docChars = "## EXTRA DOCUMENTS\n".count
            for d in profile.extraDocs {
                let headerLen = "### \(d.name)\n".count
                if docChars >= PromptLibrary.maxAnswerExtraDocsChars {
                    c += Self.split(d.text, source: d.name)
                } else {
                    let prefixBudget = max(0, PromptLibrary.maxAnswerExtraDocsChars - docChars)
                    if d.text.count > prefixBudget {
                        c += Self.split(String(d.text.dropFirst(prefixBudget)), source: "\(d.name) (continued)")
                    }
                }
                docChars += headerLen + d.text.count + 1
            }
            for round in profile.priorRounds ?? [] { c += Self.exchangeChunks(round) }
            var storyChars = "## STORY BANK\n".count
            for s in profile.stories {
                let line = "- " + s.asText + "\n"
                if storyChars + line.count > PromptLibrary.maxStoriesChars {
                    c.append(Chunk(source: "Story: \(s.title)", text: s.asText))
                }
                storyChars += line.count
            }
            for r in profile.readyAnswers { c.append(Chunk(source: "Ready answer", text: "Q: \(r.prompt)\nA: \(r.answer)")) }
            if let prep = profile.prep {
                for qa in prep.questions { c.append(Chunk(source: "Prepared answer", text: "Q: \(qa.question)\nA: \(qa.answer)")) }
                for g in prep.gapAnalysis { c.append(Chunk(source: "Gap analysis", text: "\(g.requirement): \(g.bridge)")) }
                if !prep.questionsToAsk.isEmpty {
                    c.append(Chunk(source: "Questions to ask", text: prep.questionsToAsk.joined(separator: "\n")))
                }
                if !prep.salaryTalkingPoints.isEmpty {
                    c.append(Chunk(source: "Salary talking points", text: prep.salaryTalkingPoints.joined(separator: "\n")))
                }
            }
        }
        for project in projects {
            if !project.tree.isEmpty {
                c.append(Chunk(source: "Project \(project.name): structure", text: project.tree))
            }
            for file in project.files {
                c += Self.split(file.text, source: "Project \(project.name): \(file.path)", target: 900)
            }
        }
        index(c)
    }

    init(chunks: [Chunk]) { index(chunks) }

    private mutating func index(_ c: [Chunk]) {
        chunks = c
        termFreqs = c.map { chunk in
            var tf: [String: Int] = [:]
            for t in Self.indexTokens(chunk.source + "\n" + chunk.text) { tf[t, default: 0] += 1 }
            return tf
        }
        docFreq = [:]
        for tf in termFreqs { for t in tf.keys { docFreq[t, default: 0] += 1 } }
        let total = termFreqs.reduce(0) { $0 + $1.values.reduce(0, +) }
        avgLen = max(1, Double(total) / Double(max(1, termFreqs.count)))
    }

    /// Keep the interviewer’s wording searchable on every fragment of a spoken reply.
    private static func exchangeChunks(_ doc: ContextDoc) -> [Chunk] {
        var chunks: [Chunk] = []
        var question = ""
        for line in doc.text.split(separator: "\n") {
            if line.hasPrefix("Interviewer: ") {
                question = String(line) + "\n"
            } else if line.hasPrefix("I said: ") {
                let prefix = question + "I said: "
                var fragment = ""
                for word in line.dropFirst("I said: ".count).split(whereSeparator: \.isWhitespace) {
                    if !fragment.isEmpty && prefix.count + fragment.count + word.count > 700 {
                        chunks.append(Chunk(source: doc.name, text: prefix + fragment))
                        fragment = ""
                    }
                    if !fragment.isEmpty { fragment += " " }
                    fragment += word
                }
                if !fragment.isEmpty { chunks.append(Chunk(source: doc.name, text: prefix + fragment)) }
            } else {
                chunks.append(Chunk(source: doc.name, text: String(line)))
            }
        }
        return chunks
    }

    /// Splits text into ~700-character chunks on paragraph boundaries (sub-splitting long paragraphs).
    static func split(_ text: String, source: String, target: Int = 700) -> [Chunk] {
        let paras = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out: [Chunk] = []
        var current = ""
        for p in paras {
            if p.count > target {
                if !current.isEmpty {
                    out.append(Chunk(source: source, text: current))
                    current = ""
                }
                var fragment = ""
                for word in p.split(whereSeparator: \.isWhitespace) {
                    if !fragment.isEmpty && fragment.count + word.count + 1 > target {
                        out.append(Chunk(source: source, text: fragment))
                        fragment = ""
                    }
                    fragment += (fragment.isEmpty ? "" : " ") + word
                }
                if !fragment.isEmpty {
                    if fragment.count > target {
                        var start = fragment.startIndex
                        while start < fragment.endIndex {
                            let end = fragment.index(start, offsetBy: target, limitedBy: fragment.endIndex) ?? fragment.endIndex
                            out.append(Chunk(source: source, text: String(fragment[start..<end])))
                            start = end
                        }
                    } else {
                        current = fragment
                    }
                }
                continue
            }
            if current.count + p.count > target, !current.isEmpty {
                out.append(Chunk(source: source, text: current))
                current = ""
            }
            current += (current.isEmpty ? "" : "\n") + p
        }
        if !current.isEmpty { out.append(Chunk(source: source, text: current)) }
        return out
    }

    private static let stop: Set<String> = ["the", "and", "for", "you", "your", "with", "that", "this", "have", "are", "was", "were",
                                            "what", "how", "why", "when", "can", "about", "tell", "would", "could", "from", "they",
                                            "their", "there", "been", "into", "also", "our", "will", "did", "does", "any", "some",
                                            "is", "to", "in", "of", "on", "at", "by", "an", "as", "or", "it", "we", "be", "do",
                                            "my", "so", "if", "no", "up", "us", "he", "me"]

    /// Jaccard overlap of the content words of two texts (1 = same words). Two texts without
    /// content words count as identical only if they're equal.
    static func overlap(_ a: String, _ b: String) -> Double {
        let x = Set(tokens(a)), y = Set(tokens(b))
        guard !x.isEmpty, !y.isEmpty else { return a == b ? 1 : 0 }
        return Double(x.intersection(y).count) / Double(x.union(y).count)
    }

    private static func isIndexableToken(_ lower: String) -> Bool {
        (lower.count >= 2 || lower.contains("#") || lower.contains("+")) && !stop.contains(lower)
    }

    static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "+" || $0 == "#") })
            .map(String.init)
            .filter(isIndexableToken)
    }

    /// Emits standard tokens plus camelCase / PascalCase split parts for code symbol & path matching.
    static func indexTokens(_ text: String) -> [String] {
        let rawParts = text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "+" || $0 == "#") })
        var out: [String] = []
        out.reserveCapacity(rawParts.count)
        for part in rawParts {
            let s = String(part)
            let lower = s.lowercased()
            if isIndexableToken(lower) { out.append(lower) }
            let subwords = splitCamelCase(s)
            if subwords.count > 1 {
                for sub in subwords {
                    let subLower = sub.lowercased()
                    if isIndexableToken(subLower) { out.append(subLower) }
                }
            }
        }
        return out
    }

    private static func splitCamelCase(_ s: String) -> [String] {
        let chars = Array(s)
        guard chars.count > 1 else { return [s] }
        var out: [String] = []
        var start = 0
        for i in 1..<chars.count {
            let prev = chars[i - 1]
            let cur = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            let isLowerOrDigitToUpper = (prev.isLowercase || prev.isNumber) && cur.isUppercase
            let isAcronymBoundary = prev.isUppercase && cur.isUppercase && (next?.isLowercase == true)
            if isLowerOrDigitToUpper || isAcronymBoundary {
                out.append(String(chars[start..<i]))
                start = i
            }
        }
        out.append(String(chars[start..<chars.count]))
        return out
    }

    func search(_ query: String, k: Int = 6) -> [Chunk] {
        let q = Set(Self.indexTokens(query))
        guard !q.isEmpty, !chunks.isEmpty else { return [] }
        let n = Double(chunks.count), k1 = 1.4, b = 0.75
        var scored: [(Int, Double)] = []
        for (i, tf) in termFreqs.enumerated() {
            let len = Double(tf.values.reduce(0, +))
            var score = 0.0
            for t in q {
                guard let f = tf[t] else { continue }
                let df = Double(docFreq[t] ?? 0)
                let idf = log(1 + (n - df + 0.5) / (df + 0.5))
                score += idf * (Double(f) * (k1 + 1)) / (Double(f) + k1 * (1 - b + b * len / avgLen))
            }
            if score > 0 { scored.append((i, score)) }
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(k).map { chunks[$0.0] }
    }

    func block(for query: String, k: Int = 6) -> String {
        let hits = search(query, k: k)
        guard !hits.isEmpty else { return "" }
        return "## MOST RELEVANT EXCERPTS\n" + hits.map { "[\($0.source)] \($0.text)" }.joined(separator: "\n---\n")
    }
}
