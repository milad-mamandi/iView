import Foundation

/// Extracts high-signal technical vocabulary from the active profile and attached projects
/// for Deepgram Nova-3 `keyterm` prompting (zero LLM calls).
enum STTKeyterms {
    static let maxTerms = 50
    /// Conservative character cap so combined keyterms stay well below Nova-3's 500-token limit
    /// and WebSocket URL length limits.
    static let maxTotalChars = 900

    private static let ignoredAcronyms: Set<String> = [
        "US", "UK", "EU", "NY", "CA", "TX", "FL", "WA", "MA", "IL",
        "LLC", "INC", "LTD", "CO", "CORP", "AM", "PM", "EST", "EDT", "PST", "PDT", "UTC", "GMT",
        "HR", "PR", "CEO", "CTO", "CFO", "COO", "VP", "SVP", "EVP", "GM",
        "OK", "ID", "NO", "OR", "IN", "ON", "AT", "TO", "OF", "BY", "AS", "IS", "IT", "IF",
        "DO", "SO", "WE", "HE", "ME", "MY", "UP", "AN", "BE", "VS", "EG", "IE", "ET", "AL",
        "QA", "II", "III", "IV", "VI", "VII", "VIII", "IX", "XI", "XII",
        "SUMMARY", "REQUIRED", "PREFERRED", "OVERVIEW", "ABOUT", "SKILLS", "BENEFITS",
        "REMOTE", "HYBRID", "ONSITE", "SENIOR", "STAFF", "FULL", "TIME", "PART", "PLUS", "ROLE", "TEAM", "WORK",
        "MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN",
        "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC",
    ]

    /// Canonical terms whose spoken forms or lowercase occurrences often appear in resumes/JDs
    /// and get misheard by STT (e.g. "Gradle", "Eclipse", "JUnit", "pods", "optimistic locking").
    private static let curatedTerms: [String] = [
        "Kafka", "Kubernetes", "Docker", "Gradle", "Maven", "Hibernate", "Eclipse", "IntelliJ",
        "Spring Boot", "Spring", "Java", "Python", "Rust", "Swift", "TypeScript", "JavaScript",
        "React", "Angular", "Next.js", "Node.js", "Redis", "PostgreSQL", "Postgres", "MySQL",
        "MongoDB", "DynamoDB", "Snowflake", "Databricks", "Spark", "Airflow", "Terraform",
        "Jenkins", "GitHub", "GitLab", "Datadog", "Prometheus", "Grafana", "Elasticsearch",
        "RabbitMQ", "GraphQL", "gRPC", "WebSocket", "MapStruct", "JUnit", "IDE",
        "idempotent", "idempotency", "optimistic locking", "pessimistic locking",
        "microservices", "transactional", "serialization", "sharding", "partitioning",
        "pods", "dead-letter", "consumer group",
        "FastAPI", "Supabase", "Pydantic", "LangGraph", "LangChain", "Codex", "Claude", "Anthropic",
        "DeepSeek", "OpenAI", "Gemini", "JWT", "MCP", "RAG", "pgvector", "Ruff", "ECS", "Fargate",
    ]

    static func extract(profile: Profile?, projects: [ProjectContext] = [], limit: Int = maxTerms) -> [String] {
        let cap = min(max(0, limit), maxTerms)
        guard cap > 0 else { return [] }

        var sources: [String] = []
        if let profile {
            for text in [profile.jobDescription, profile.targetRole, profile.company, profile.resumeText, profile.companyNotes]
                where !text.isEmpty {
                sources.append(text)
            }
        }
        for project in projects {
            if !project.name.isEmpty { sources.append(project.name) }
            if !project.overview.isEmpty { sources.append(String(project.overview.prefix(4_000))) }
        }
        guard !sources.isEmpty else { return [] }

        var accumulator = TermAccumulator(maxCount: cap, maxChars: maxTotalChars)
        if let profile {
            accumulator.add(profile.company)
            for employer in employerNames(in: profile.resumeText).prefix(10) { accumulator.add(employer) }
        }
        // Canonical terms take priority over incidental acronyms found in long descriptions.
        let lowerSources = sources.map { $0.lowercased() }
        for term in curatedTerms where lowerSources.contains(where: { containsWholeTerm(term.lowercased(), in: $0) }) {
            accumulator.add(term)
            if accumulator.isFull { return accumulator.terms }
        }
        for source in sources {
            for token in extractTechnicalTokens(from: source) {
                accumulator.add(token)
                if accumulator.isFull { return accumulator.terms }
            }
        }
        return accumulator.terms
    }

    private static let separatorRegex = try? NSRegularExpression(pattern: #"\s+[–—|\-]\s+"#)
    private static let dateRangeRegex = try? NSRegularExpression(pattern: #"(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec|\b\d{4})\s*[^–—\-]{0,10}[–—\-]\s*(?:Present|\w*\s*\d{4})"#)

    /// Common resume headers are "Employer – City, Country", "Role – Employer | Dates", or
    /// "● Employer Role Title Oct 2023 – Present". Restrict extraction to short capitalized
    /// names and exclude generic job/section titles.
    private static func employerNames(in resume: String) -> [String] {
        let generic: Set<String> = [
            "experience", "education", "skills", "summary", "profile", "projects", "professional", "work",
            "software", "engineer", "engineering", "developer", "senior", "junior", "lead", "manager",
            "architect", "analyst", "consultant", "backend", "frontend", "full", "stack", "technical",
            "remote", "hybrid", "present", "employment", "certifications", "university", "bachelor", "master",
            "principal", "staff", "scientist", "product", "director", "vp", "head", "founder", "cto", "ceo",
        ]
        let twoWordRoleStarts: Set<String> = [
            "data scientist", "data engineer", "product manager", "machine learning", "ai engineer",
        ]

        func isEmployerCandidate(_ raw: String) -> String? {
            let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty, candidate.count <= 32,
                  !candidate.contains(","), !candidate.contains("@"), !candidate.contains("/"),
                  !candidate.contains(where: \.isNumber),
                  candidate.first?.isUppercase == true else { return nil }
            let words = candidate.split(whereSeparator: { $0.isWhitespace })
            guard (1...4).contains(words.count),
                  !words.contains(where: { generic.contains($0.lowercased()) }),
                  words.allSatisfy({ $0.first?.isUppercase == true || $0 == "of" || $0 == "and" || $0 == "&" }) else { return nil }
            return candidate
        }

        func splitSeparators(_ heading: String) -> [String] {
            guard let regex = separatorRegex else { return [heading] }
            let ns = heading as NSString
            let matches = regex.matches(in: heading, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return [heading] }
            var parts: [String] = []
            var start = 0
            for m in matches {
                parts.append(ns.substring(with: NSRange(location: start, length: m.range.location - start)))
                start = m.range.location + m.range.length
            }
            parts.append(ns.substring(from: start))
            return parts
        }

        return resume.components(separatedBy: .newlines).compactMap { line in
            var heading = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !heading.isEmpty else { return nil }
            if ["-", "•", "›", "*", "▪", "▸"].contains(where: { heading.hasPrefix($0) }) { return nil }
            if heading.hasPrefix("●") || heading.hasPrefix("○") {
                heading = String(heading.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let segments = splitSeparators(heading)
            if segments.count >= 2 {
                if let match = isEmployerCandidate(segments[0]) { return match }
                // Only inspect later segments when there are 3+ parts ("Role – Employer | Dates")
                // so 2-part "Role – City" headings don't emit the city name.
                if segments.count >= 3 {
                    for seg in segments.dropFirst() {
                        if let match = isEmployerCandidate(seg) { return match }
                    }
                }
            }
            if let regex = dateRangeRegex,
               let match = regex.firstMatch(in: heading, range: NSRange(location: 0, length: (heading as NSString).length)),
               let range = Range(match.range, in: heading) {
                let prefix = String(heading[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let words = prefix.split(whereSeparator: { $0.isWhitespace })
                var companyWords: [Substring] = []
                for idx in words.indices {
                    let clean = words[idx].lowercased().trimmingCharacters(in: .punctuationCharacters)
                    let pair = idx + 1 < words.count
                        ? "\(clean) \(words[idx + 1].lowercased().trimmingCharacters(in: .punctuationCharacters))" : ""
                    if generic.contains(clean) || twoWordRoleStarts.contains(pair) { break }
                    companyWords.append(words[idx])
                }
                if let match = isEmployerCandidate(companyWords.joined(separator: " ")) { return match }
            }
            return nil
        }
    }

    static func bounded(_ terms: [String], maxCount: Int = maxTerms, maxChars: Int = maxTotalChars) -> [String] {
        var accumulator = TermAccumulator(maxCount: maxCount, maxChars: maxChars)
        for raw in terms {
            accumulator.add(raw)
            if accumulator.isFull { break }
        }
        return accumulator.terms
    }

    private struct TermAccumulator {
        let maxCount: Int
        let maxChars: Int
        private(set) var terms: [String] = []
        private var seen: Set<String> = []
        private var chars = 0

        var isFull: Bool { terms.count >= maxCount || chars >= maxChars }

        mutating func add(_ raw: String) {
            guard terms.count < maxCount else { return }
            guard let clean = sanitize(raw) else { return }
            let key = clean.lowercased()
            guard !seen.contains(key), chars + clean.count <= maxChars else { return }
            seen.insert(key)
            terms.append(clean)
            chars += clean.count
        }
    }

    private static func containsWholeTerm(_ lowerTerm: String, in lowerText: String) -> Bool {
        var searchStart = lowerText.startIndex
        while let range = lowerText.range(of: lowerTerm, range: searchStart..<lowerText.endIndex) {
            let beforeOK = range.lowerBound == lowerText.startIndex
                || !isWordChar(lowerText[lowerText.index(before: range.lowerBound)])
            let afterOK = range.upperBound == lowerText.endIndex
                || !isWordChar(lowerText[range.upperBound])
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func extractTechnicalTokens(from text: String) -> [String] {
        var out: [String] = []
        for rawSlice in text.split(whereSeparator: { $0.isWhitespace }) {
            let raw = String(rawSlice)
            let lower = raw.lowercased()
            if lower.contains("://") || lower.hasPrefix("www.") || (raw.contains("@") && !raw.hasPrefix("@")) {
                continue
            }
            var token = raw
            if token.hasPrefix("@") { token.removeFirst() }
            guard let clean = sanitize(token) else { continue }
            if isAcronym(clean) || isMixedOrSymbolicTech(clean) {
                out.append(clean)
            }
        }
        return out
    }

    private static func isAcronym(_ s: String) -> Bool {
        guard (2...8).contains(s.count), !ignoredAcronyms.contains(s) else { return false }
        let letters = s.filter(\.isLetter)
        guard letters.count >= 2 else { return false }
        return s.allSatisfy { ($0.isLetter && $0.isUppercase) || $0.isNumber }
    }

    private static func isMixedOrSymbolicTech(_ s: String) -> Bool {
        if s.contains("#") || s.contains("++") { return s.contains(where: \.isLetter) }
        guard s.filter(\.isLetter).count >= 2 else { return false }
        if s.contains("."), !s.hasSuffix(".") {
            let lower = s.lowercased()
            if lower.hasSuffix(".js") || lower.hasSuffix(".ts") || lower.hasSuffix(".py") || lower.hasSuffix(".io") {
                return true
            }
            return false
        }
        // CamelCase / PascalCase / internal uppercase (e.g. SpringBoot, IntelliJ, JUnit, GraphQL)
        let afterFirst = s.dropFirst()
        let hasInternalUpper = afterFirst.contains { $0.isLetter && $0.isUppercase }
        let hasLower = s.contains { $0.isLetter && $0.isLowercase }
        return hasInternalUpper && hasLower
    }

    private static func sanitize(_ raw: String) -> String? {
        var chars = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = chars.first, !first.isLetter && !first.isNumber { chars.removeFirst() }
        while let last = chars.last, !last.isLetter && !last.isNumber && last != "+" && last != "#" { chars.removeLast() }
        let clean = String(chars)
        guard clean.count >= 2, clean.count <= 32 else { return nil }
        guard clean.contains(where: \.isLetter) else { return nil }
        return clean
    }

    private static func isWordChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" || c == "-"
    }
}
