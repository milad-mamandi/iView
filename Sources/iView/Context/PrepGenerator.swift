import Foundation

/// Builds a prep pack (pitch, gap analysis, stories, question bank…) from the resume and JD.
struct PrepGenerator {
    var llm: any LLMClient
    var answer: AnswerSettings
    var language: String

    struct Output: Decodable {
        var pitch: String?
        var gapAnalysis: [GapItem]?
        var stories: [Story]?
        var questions: [PrepQA]?
        var questionsToAsk: [String]?
        var salaryTalkingPoints: [String]?
        var ledger: [LedgerFact]?

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case pitch, gapAnalysis, stories, questions, questionsToAsk, salaryTalkingPoints, ledger
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard CodingKeys.allCases.contains(where: { c.contains($0) }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "No prep pack keys found"))
            }
            pitch = try? c.decode(String.self, forKey: .pitch)
            gapAnalysis = (try? c.decode([Lossy<GapItem>].self, forKey: .gapAnalysis))?.compactMap(\.value)
            stories = (try? c.decode([Lossy<Story>].self, forKey: .stories))?.compactMap(\.value)
            questions = (try? c.decode([Lossy<PrepQA>].self, forKey: .questions))?.compactMap(\.value)
            questionsToAsk = (try? c.decode([Lossy<String>].self, forKey: .questionsToAsk))?.compactMap(\.value)
            salaryTalkingPoints = (try? c.decode([Lossy<String>].self, forKey: .salaryTalkingPoints))?.compactMap(\.value)
            ledger = (try? c.decode([Lossy<LedgerFact>].self, forKey: .ledger))?.compactMap(\.value)
        }
    }

    static let coachIntro = """
    You are an elite interview coach and career strategist. You prepare one candidate for one specific interview, turning their resume and the job description into ready-to-speak material. Everything you write is said by the candidate, in the first person, and must sound like a real person talking, not a cover letter.
    """

    /// The JSON the prep pack must come back as, and the rules for each part.
    static let outputSpec = """
    Return ONLY one JSON object, no prose, with exactly these keys:

    {
      "pitch": "A 60–90 second (~140–190 words) first-person 'tell me about yourself' spoken script tailored to this JD, in 3–4 short paragraphs separated by blank lines (\\n\\n): naturally mention total years of experience from the resume, keep it general and high-level (domains, problems, scope — lighter on technical details, saving depth for follow-ups), covering what you're doing now, 1–2 earlier roles, and what caught your eye about this role. Use ⟪ ⟫ / ⟦ ⟧ markers.",
      "gapAnalysis": [ { "requirement": "a key JD requirement", "evidence": "what in the resume proves it, or 'none'", "status": "strong | partial | gap", "bridge": "how the candidate should talk about it, including a concrete example (invented if needed, marked ⟦ ⟧)" } ],
      "stories": [ { "title": "short name", "situation": "...", "task": "...", "action": "what I specifically did, with technical detail", "result": "quantified outcome", "tags": ["leadership","conflict","failure","ownership","impact","ambiguity","technical depth", "..."], "invented": false } ],
      "questions": [ { "stage": "screening | hiring manager | behavioral | technical | system design | coding | culture", "question": "a likely question for this role", "answer": "the first-person answer to say, matching the style rules" } ],
      "questionsToAsk": ["sharp, specific questions the candidate should ask the interviewer"],
      "salaryTalkingPoints": ["how to handle compensation questions given the candidate's expectation; deflect-then-anchor phrasing on its figure, currency, gross or net and period; with no figure in the profile, phrasing that names no number"],
      "ledger": [ { "topic": "e.g. 'Acme payments team size'", "detail": "the specific claim", "invented": true } ]
    }

    Requirements:
    - gapAnalysis: the 6–10 most important JD requirements.
    - stories: 8–12 STAR stories covering leadership, conflict, failure, ambiguity, ownership, impact, collaboration and technical depth. Base them on the resume; where the resume lacks a story the JD will probe, invent a plausible one and set "invented": true.
    - questions: 20–28 likely questions spread across stages, weighted toward the stage named above, each with a ready answer that follows the style rules below.
    - ledger: every specific invented detail you used (names, numbers, team sizes, tools, outcomes), plus the most important real facts, so later answers stay consistent.
    """

    static func fingerprint(_ profile: Profile) -> String { Tracer.hash(source(profile)) }

    static func source(_ profile: Profile) -> String {
        """
        \(profile.brief())
        \(PromptLibrary.storiesBlock(profile.stories))
        \(PromptLibrary.docsBlock(profile.extraDocs))
        """
    }

    func system(for profile: Profile) -> String {
        """
        \(Self.coachIntro)

        \(Self.source(profile))

        \(PromptLibrary.creativityRules(answer.creativity))

        \(PromptLibrary.markerRules)

        \(PromptLibrary.spokenVoiceRules)
        \(PromptLibrary.languageRule(language))
        """
    }

    func userPrompt(for profile: Profile) -> String {
        """
        Build the prep pack for the \(profile.stage.label) stage\(profile.company.isEmpty ? "" : " at \(profile.company)"). \(Self.outputSpec)
        \(PromptLibrary.styleRules(answer))
        """
    }

    /// Streams the generation; `progress` receives the number of characters received so far.
    func generate(for profile: Profile, progress: @escaping @MainActor (Int) -> Void) async throws -> (PrepPack, [Story]) {
        let request = LLMRequest(system: system(for: profile), messages: [.user(userPrompt(for: profile))],
                                 maxTokens: 32_000, effort: .medium)
        var text = ""
        for try await chunk in llm.stream(.main, request, purpose: .prep) {
            text += chunk
            let n = text.count
            await progress(n)
        }
        let out = try JSONExtract.decode(Output.self, from: text)
        let pack = PrepPack(pitch: out.pitch ?? "", gapAnalysis: out.gapAnalysis ?? [], questions: out.questions ?? [],
                            questionsToAsk: out.questionsToAsk ?? [], salaryTalkingPoints: out.salaryTalkingPoints ?? [],
                            ledger: out.ledger ?? [])
        let stories = out.stories ?? []
        guard !pack.pitch.isEmpty || !pack.gapAnalysis.isEmpty || !pack.questions.isEmpty || !stories.isEmpty else {
            throw LLMError.badResponse("The prep pack reply was empty or truncated.")
        }
        return (pack, stories)
    }
}
