import Foundation

/// The stage of the conversation, for picking which ready answers to show.
enum InterviewPhase: String, Codable, CaseIterable, Identifiable {
    case opening, introduction, background, logistics, curveballs, closing
    var id: String { rawValue }
    var label: String {
        switch self {
        case .opening: "Opening"
        case .introduction: "Introduction"
        case .background: "Experience"
        case .logistics: "Logistics"
        case .curveballs: "Curveballs"
        case .closing: "Closing"
        }
    }

    /// The likely phase from the last question's type and how long the call has run.
    static func current(lastMode: InterviewMode?, elapsed: TimeInterval) -> InterviewPhase {
        switch lastMode {
        case nil: elapsed < 240 ? .opening : .introduction
        case .smallTalk: .opening
        case .screening, .motivation: .introduction
        case .salary: .logistics
        case .reverseQuestions: .closing
        default: .background
        }
    }

    /// Whether ready answers in this phase are compatible with a detected interview mode.
    func allows(_ mode: InterviewMode) -> Bool {
        switch self {
        case .opening: [.smallTalk, .screening, .general].contains(mode)
        case .introduction: [.screening, .general, .smallTalk].contains(mode)
        case .background: [.motivation, .resumeDeepDive, .behavioral, .screening, .culture, .general].contains(mode)
        case .logistics: [.screening, .salary, .general].contains(mode)
        case .curveballs: [.behavioral, .motivation, .culture, .screening, .resumeDeepDive, .general].contains(mode)
        case .closing: [.reverseQuestions, .smallTalk, .screening, .general].contains(mode)
        }
    }
}

/// A short answer prepared in advance for a question that tends to come up (or catch you off guard).
struct ReadyAnswer: Codable, Hashable, Identifiable {
    var id = UUID()
    var phase: InterviewPhase
    /// The question it answers, as the interviewer might put it.
    var prompt: String
    var answer: String
    /// Built live from your location, time and weather (not stored).
    var live = false

    private enum CodingKeys: String, CodingKey { case id, phase, prompt, answer }
    init(id: UUID = UUID(), phase: InterviewPhase, prompt: String, answer: String, live: Bool = false) {
        self.id = id; self.phase = phase; self.prompt = prompt; self.answer = answer; self.live = live
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        phase = (try? c.decode(InterviewPhase.self, forKey: .phase)) ?? .curveballs
        prompt = (try? c.decode(String.self, forKey: .prompt)) ?? ""
        answer = (try? c.decode(String.self, forKey: .answer)) ?? ""
    }
}

enum ReadyAnswers {
    /// Location, time and weather answers, rebuilt from the live facts whenever they're shown.
    static func live(_ facts: LocalFacts, now: Date = Date()) -> [ReadyAnswer] {
        var out: [ReadyAnswer] = []
        if !facts.place.isEmpty {
            out.append(ReadyAnswer(phase: .opening, prompt: "Where are you based? Where are you calling from?",
                                   answer: "I'm in \(facts.place).", live: true))
        }
        if facts.zone != nil {
            out.append(ReadyAnswer(phase: .opening, prompt: "What time is it there? What time zone are you in?",
                                   answer: "It's \(facts.localTime(now)) here, \(facts.timeZoneDescription(now)).", live: true))
        }
        if let w = facts.weatherSentence() {
            out.append(ReadyAnswer(phase: .opening, prompt: "How's the weather there?",
                                   answer: "It's \(w) here\(facts.city.isEmpty ? "" : " in \(facts.city)") today.", live: true))
        }
        return out
    }

    /// The ready answer for a question, if one clearly matches (shown instantly, no model call).
    static func match(_ question: String, in answers: [ReadyAnswer], mode: InterviewMode? = nil, threshold: Double = 0.5) -> ReadyAnswer? {
        let q = question.lowercased()
        let qTokens = Set(Retriever.tokens(q))
        let qWords = rawWords(q)
        var best: (ReadyAnswer, Double)?
        for a in answers where !a.answer.isEmpty {
            if let mode, !a.phase.allows(mode) { continue }
            // A ready prompt may list several phrasings ("Where are you based? Where are you calling from?").
            let phrasings = a.prompt.split(whereSeparator: { "?".contains($0) }).map(String.init).filter { !$0.isEmpty }
            let candidates = phrasings.isEmpty ? [a.prompt] : phrasings
            let score = candidates.map { phrasing -> Double in
                let pTokens = Set(Retriever.tokens(phrasing))
                if pTokens.count == 1, let only = pTokens.first {
                    guard qTokens.contains(only) else { return 0 }
                    let pWords = rawWords(phrasing)
                    guard !pWords.isEmpty else { return 0 }
                    let ratio = Double(pWords.intersection(qWords).count) / Double(pWords.count)
                    return ratio >= 0.7 ? ratio : 0
                }
                guard pTokens.intersection(qTokens).count >= 2 else { return 0 }
                return Retriever.overlap(q, phrasing)
            }.max() ?? 0
            if score >= threshold, score > (best?.1 ?? 0) { best = (a, score) }
        }
        return best?.0
    }

    private static let matchFillers: Set<String> = [
        "there", "over", "today", "so", "actually", "currently", "just", "right", "now", "bit",
    ]

    private static func rawWords(_ text: String) -> Set<String> {
        Set(
            text.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
                .filter { $0.count >= 2 && !matchFillers.contains($0) }
        )
    }

    // MARK: Generation

    static let system = """
    You prepare a job candidate for the questions that come up in almost every interview, and the ones that catch people off \
    guard. Write what the candidate would say: first person, natural spoken language, specific to this candidate's resume, \
    location and the job. No preambles. Keep most answers crisp (one to four short sentences), except the main self-introduction \
    and resume walkthrough, which must be full multi-paragraph spoken scripts.

    \(PromptLibrary.spokenVoiceRules)

    \(PromptLibrary.factRules)
    """

    static let outputSpec = """
    Return ONLY one JSON object: {"readyAnswers": [ {"phase": "opening | introduction | background | logistics | curveballs | closing", "prompt": "the question as an interviewer might ask it", "answer": "what I say"} ]}

    Cover, at least:
    - opening: how are you / how's your day or week going; what do you like about where you live; something you did recently (light, personal, safe).
    - introduction:
      * "Tell me about yourself": a 60–90 second (~140–190 words) spoken script in 3–4 short paragraphs separated by blank lines (\\n\\n). Naturally mention total years of experience from the resume, and keep it general and high-level (domains, products, the kinds of problems you solve, team/leadership scope — lighter on technical implementation details, saving deep tech for follow-ups). Cover what you're doing now, 1–2 earlier roles at a high level, and what caught your eye about this role. Never compress this into one short paragraph.
      * "Walk me through your resume": a 90–120 second (~170–220 words) spoken story of your career in 3–4 short paragraphs separated by blank lines (\\n\\n). Mention total years of experience naturally, focus each role on the domain, scope, and main shift between roles rather than deep technical implementation lists, and end with why this role makes sense next.
      * "Describe your current role in one sentence": one plain, conversational sentence you'd say to a peer.
    - background: one highlight per recent role; biggest achievement; a project you're proud of; why you're leaving; why this company and role.
    - logistics: notice period and start date; remote, hybrid or relocation; work authorization or visa; salary expectations (deflect, then anchor on the \
    profile's figure in its currency, gross or net and period; with no figure, name no number); contract types and B2B rate; working hours and time-zone \
    overlap; planned time off; other interview processes. Every figure, date and term comes from the profile, never made up.
    - curveballs: greatest weakness; a failure; gaps in the resume; why should we hire you; where you see yourself in five years; what you know about us; \
    a disagreement with a manager; something not on your resume; hobbies outside work; something you learned recently; questions you can't answer about your current employer.
    - closing: smart questions for them; a 15-second closing pitch; thank you and next steps.

    Use facts from the profile wherever they exist. Where the profile is silent, give a graceful, honest answer rather than inventing facts, \
    except for light personal small talk. Never contradict the resume.
    """

    struct Output: Decodable {
        var readyAnswers: [ReadyAnswer]?

        private enum CodingKeys: String, CodingKey { case readyAnswers }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard c.contains(.readyAnswers) else {
                throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Missing readyAnswers"))
            }
            readyAnswers = (try? c.decode([Lossy<ReadyAnswer>].self, forKey: .readyAnswers))?.compactMap(\.value)
        }
    }

    static func fingerprint(_ profile: Profile) -> String { Tracer.hash(source(profile)) }

    static func source(_ profile: Profile) -> String {
        var user = profile.brief(maxResumeChars: 12_000, maxJDChars: 6_000)
        let place = LocalFacts(profile: profile).place
        if !place.isEmpty { user += "\n## WHERE THE CANDIDATE LIVES\n\(place)\n" }
        if let pitch = profile.prep?.pitch, !pitch.isEmpty { user += "\n## PREPARED PITCH\n\(pitch)\n" }
        return user
    }

    static func request(profile: Profile, settings: AppSettings) -> LLMRequest {
        var guidance: [String] = ["Tone: \(settings.answer.tone.label.lowercased())."]
        if let custom = PromptLibrary.standingInstructionsLine(settings.answer) { guidance.append(custom) }
        let lang = PromptLibrary.languageRule(settings.language)
        if !lang.isEmpty { guidance.append(lang) }
        let user = source(profile) + "\n" + guidance.joined(separator: "\n") + "\n\n" + outputSpec
        return LLMRequest(system: system, messages: [.user(user)], maxTokens: 10_000, effort: .low)
    }

    static func generate(profile: Profile, settings: AppSettings, llm: any LLMClient) async throws -> [ReadyAnswer] {
        let out = try await llm.completeJSON(.main, request(profile: profile, settings: settings), as: Output.self, purpose: .prep)
        let items = (out.readyAnswers ?? []).filter { !$0.prompt.isEmpty && !$0.answer.isEmpty }
        guard !items.isEmpty else { throw LLMError.badResponse("The model returned no ready answers.") }
        return items
    }
}
