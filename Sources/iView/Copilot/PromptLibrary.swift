import Foundation

/// Prompt building blocks shared by prep, live answers, screen analysis and reports.
enum PromptLibrary {
    static let inventedOpen = "⟦", inventedClose = "⟧"
    static let sourcedOpen = "⟪", sourcedClose = "⟫"

    static let markerRules = """
    MARKING FACTS (the candidate sees these as colors; the markers are never spoken):
    - Wrap specific facts taken from the candidate's resume, documents or Story Bank in ⟪ ⟫, e.g. ⟪led the migration to Kafka at Acme⟫.
    - Wrap any specific detail you invented (project, metric, team size, tool, outcome, anecdote) in ⟦ ⟧, e.g. ⟦cut p99 latency by 40%⟧.
    - Leave general statements and opinions unmarked. Never put markers inside code blocks.
    """

    /// Keeps live answers, ready answers and prep scripts sounding like a real person talking on a call.
    static let spokenVoiceRules = """
    SOUND LIKE A REAL PERSON TALKING (not a resume, LinkedIn bio or cover letter):
    - Talk like you're speaking casually to a peer on a video call. Use contractions (I've, we're, that's), plain everyday verbs and varied sentence lengths.
    - Never open an introduction like a stiff resume header ("I'm a Senior X with over N years of experience…"). Instead, weave your years of experience in naturally ("I've been doing this kind of work for about ten years now, and right now I'm at…").
    - Translate resume jargon into plain speech about what you actually did day to day. Drop inflated buzzwords and filler ("provide leadership", "drive decisions", "leveraging", "seamlessly", "passionately", "cutting-edge", "end-to-end ownership").
    - Never rattle off a laundry list of 4+ tools, methods or acronyms in one sentence. Name only the 1–3 details that actually matter to the point you're making.
    - Avoid AI essay patterns:
      * no colon-reveal sentences ("combines both worlds: …", "All of that leads me here: …");
      * no neat moral-of-the-story wrap-ups ("That's where I learned how much X matters", "That X work is the part I enjoy most");
      * no polished rule-of-three closing lists ("bring my X, mentor Y, and help build Z");
      * no cover-letter flattery ("I'm excited about this role because…", "work that matters");
      * no robotic chronological openers repeating every paragraph ("In 2019 I joined… In 2021 I moved to… Since May 2024 I've been…"). Vary transitions and focus on what changed or why you moved.
    - Use natural native-English transitions, light workplace idioms, and occasional dry, understated humor where it fits ("fair point, though there's a catch…", "I get where you're going with that — the piece that usually bites you is…", "on paper it looks great until 3 a.m.", "honestly, that one's a trap"). Keep it sharp and professional — never forced slang or jokes that blur the technical point.
    - Keep it a two-way conversation, not a monologue. When a question is broad or has two valid angles, weave in a quick natural check-in or hand the floor back at the end ("are you thinking X or Y here?", "want me to dig into the IAM/policy side, or is that the level you wanted?", "is that roughly how your teams run it?"). Make the sharpest point, then stop and let them pull for depth.
    - Never repeat the same canned lead-ins across answers ("Short answer:", "Short version:", "Under the hood,", "Concretely,", "The trade-off is:"). Vary how you open and transition the way a real engineer thinks aloud.
    - If you haven't used a specific tool or pattern in production, admit it plainly in one breath ("haven't used X in prod yet, honestly") and bridge straight to the closest thing you know — never bluff.
    """

    /// Facts no creativity level may invent: the candidate's own terms and circumstances.
    static let factRules = """
    NEVER INVENT MY PERSONAL, LEGAL OR LOGISTICS FACTS, at any creativity level: salary or rate figures and their currency, period or gross/net; \
    notice period, start date, working hours, time off; where I live or can work, work authorization; contract terms; other interview processes. \
    State them only as the CANDIDATE PROFILE gives them. When it doesn't, give a short answer that names no figure, date or term and offers to \
    confirm and follow up (e.g. "I'd like to understand the full scope first, and I'm happy to come back with a number", or "Let me check the exact date and confirm it with you"). \
    Never mention "the profile" or missing notes when deflecting.
    """

    static func creativityRules(_ c: Creativity) -> String {
        """
        GOING BEYOND THE RESUME (\(c.label)):
        \(c.guidance)
        Invented illustrative details must be clearly marked, credible for the candidate's skill level, and must never contradict documented facts or the STORY LEDGER. Do not present an illustration as a factual account of past employment.
        \(c == .strict ? "" : "When an illustrative AI project example is appropriate, start from the business decision, workflow and measurable outcome. Choose a fitting application such as forecasting demand, triaging incidents or detecting defects. Use document retrieval when the problem calls for it. On follow-ups keep the same project, but for a fresh scenario vary the example.")
        \(factRules)
        """
    }

    static func standingInstructionsLine(_ a: AnswerSettings) -> String? {
        a.customInstructions.isEmpty ? nil : "CANDIDATE'S STANDING INSTRUCTIONS: \(a.customInstructions.prefix(2_000))"
    }

    static func styleRules(_ a: AnswerSettings) -> String {
        var s = "STYLE (unless the MODE says otherwise): tone \(a.tone.label.lowercased()); spoken length \(a.length.guidance). "
        switch a.format {
        case .keyPoints: s += "Format as 3–5 terse key points the candidate can glance at and expand on aloud."
        case .bullets: s += "Format as short first-person bullets, each a sentence the candidate can say as-is."
        case .fullScript: s += "Format as a natural first-person spoken script in short paragraphs."
        }
        if let custom = standingInstructionsLine(a) { s += "\n" + custom }
        return s
    }

    static func ledgerBlock(_ facts: [LedgerFact]) -> String {
        guard !facts.isEmpty else { return "## STORY LEDGER\n(empty)" }
        let lines = facts.suffix(80).map { "- [\($0.invented ? "invented" : "real")] \($0.topic): \($0.detail)" }
        return "## STORY LEDGER (facts already claimed; stay consistent with them)\n" + lines.joined(separator: "\n")
    }

    static let maxStoriesChars = 6_000
    static let maxAnswerExtraDocsChars = 8_000

    static func storiesBlock(_ stories: [Story], maxChars: Int = maxStoriesChars) -> String {
        guard !stories.isEmpty else { return "" }
        var out = "## STORY BANK\n"
        for s in stories {
            let line = "- " + s.asText + "\n"
            guard out.count < maxChars else { break }
            out += String(line.prefix(maxChars - out.count))
        }
        return out.trimmingCharacters(in: .newlines)
    }

    static func docsBlock(_ docs: [ContextDoc], maxChars: Int = 12_000) -> String {
        guard !docs.isEmpty else { return "" }
        var out = "## EXTRA DOCUMENTS\n"
        for d in docs {
            guard out.count < maxChars else { break }
            out += "### \(d.name)\n\(d.text.prefix(maxChars - out.count))\n"
        }
        return out
    }

    static func projectsBlock(_ projects: [ProjectContext], maxChars: Int = 10_000) -> String {
        guard !projects.isEmpty else { return "" }
        var out = ""
        let perProject = max(1_500, maxChars / projects.count)
        for p in projects {
            guard out.count < maxChars else { break }
            let header = "## ATTACHED PROJECT: \(p.name) (\(p.files.count) files indexed)\n"
            let remaining = maxChars - out.count
            guard remaining > header.count else { break }
            let budget = min(perProject, remaining - header.count)
            out += header + p.overview.prefix(budget) + "\n\n"
        }
        return out.trimmingCharacters(in: .newlines)
    }

    static func languageRule(_ code: String) -> String {
        code.hasPrefix("en") ? "" : "Answer in \(InterviewLanguage.name(code)), the language of the interview."
    }
}

/// Converts model text with ⟦invented⟧ / ⟪sourced⟫ markers into segments for colored display.
enum MarkedText {
    enum Kind: Equatable { case plain, invented, sourced }
    struct Segment: Equatable { var kind: Kind; var text: String }

    static func segments(_ text: String) -> [Segment] {
        var out: [Segment] = []
        var current = ""
        var kind = Kind.plain
        func flush() {
            if !current.isEmpty { out.append(Segment(kind: kind, text: current)) }
            current = ""
        }
        for ch in text {
            switch ch {
            case "⟦": flush(); kind = .invented
            case "⟪": flush(); kind = .sourced
            case "⟧", "⟫": flush(); kind = .plain
            default: current.append(ch)
            }
        }
        flush()
        return out
    }

    /// Text with markers removed (for copying, speech tracking and TTS).
    static func plain(_ text: String) -> String {
        text.filter { !"⟦⟧⟪⟫".contains($0) }
    }
}
