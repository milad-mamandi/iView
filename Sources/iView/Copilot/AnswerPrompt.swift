import Foundation

/// Builds the live-answer prompts from an explicit context, so the copilot (live) and the
/// replayer (from a recorded moment) produce exactly the same prompts.
struct AnswerPrompt {
    var profile: Profile?
    var settings: AppSettings
    var ledger: [LedgerFact]
    /// The conversation so far, formatted with `Transcript.format`.
    var conversation: String
    /// The interviewer's last words (added to the retrieval query).
    var lastInterviewerLine: String = ""
    var retriever: Retriever

    static let preamble = """
    You are a real-time interview copilot. During a live interview you write exactly what the candidate should say next, in the first person, \
    as natural spoken language: contractions, short sentences, concrete details, no corporate filler. Start immediately with the words to say. \
    Never add preambles like "Here's an answer", never refer to yourself or to "the candidate", never mention AI.
    """

    func system() -> String {
        var out = Self.preamble + "\n\n"
        if let p = profile {
            out += p.brief() + "\n"
            out += PromptLibrary.storiesBlock(p.stories) + "\n"
            out += PromptLibrary.docsBlock(p.extraDocs, maxChars: 8_000) + "\n"
            if let pitch = p.prep?.pitch, !pitch.isEmpty { out += "## PREPARED PITCH\n\(pitch)\n" }
        } else {
            out += "## CANDIDATE PROFILE\n(No resume or job description loaded. Infer a plausible, consistent background from the conversation.)\n"
        }
        out += "\n" + PromptLibrary.creativityRules(settings.answer.creativity)
        out += "\n\n" + PromptLibrary.markerRules
        out += "\n\n" + PromptLibrary.styleRules(settings.answer)
        let lang = PromptLibrary.languageRule(settings.language)
        if !lang.isEmpty { out += "\n" + lang }
        return out
    }

    func user(question: String, mode: InterviewMode, isFollowUp: Bool, extra: String? = nil, hasImages: Bool = false) -> String {
        var out = PromptLibrary.ledgerBlock(ledger) + "\n\n"
        let retrieved = retriever.block(for: question + " " + lastInterviewerLine)
        if !retrieved.isEmpty { out += retrieved + "\n\n" }
        out += "## CONVERSATION SO FAR\n\(conversation.isEmpty ? "(just started)" : conversation)\n\n"
        out += "## MODE: \(mode.label)\n\(mode.playbook(settings.answer, codingLanguage: settings.codingLanguage))\n\n"
        if hasImages {
            out += "## SCREENSHOTS\nThe attached screenshots show the candidate's screen (problem statement, code editor, quiz or diagram). Read them carefully; they take priority over the transcript for problem details.\n\n"
        }
        if let extra { out += "## TASK\n\(extra)\n" } else {
            out += "## QUESTION TO ANSWER NOW\n\(question)\n"
            if isFollowUp { out += "(This follows up on my previous answer: build on it and stay consistent.)\n" }
        }
        return out
    }

    /// Request parameters used for the full answer, by mode.
    static func fullRequest(system: String, user: String, mode: InterviewMode, images: [LLMImage] = []) -> LLMRequest {
        let heavy: Set<InterviewMode> = [.coding, .systemDesign, .sqlData, .productCase]
        let isHeavy = heavy.contains(mode) || !images.isEmpty
        return LLMRequest(system: system, messages: [.user(user, images: images)],
                          maxTokens: isHeavy ? 12_000 : 4_000, effort: isHeavy ? .medium : .low,
                          minimalLatency: mode == .smallTalk)
    }

    static func role(for mode: InterviewMode, hasImages: Bool) -> ModelRole {
        hasImages ? .vision : (mode == .smallTalk ? .fast : .main)
    }

    static let verifyInstruction = """
    Check the proposed answer against the resume, the job description and the STORY LEDGER. Flag contradictions (dates, employers, titles, numbers, team sizes), \
    timeline or seniority implausibility, and claims an interviewer could easily disprove. Reply with exactly "OK" if there are none, otherwise up to three terse bullet points.
    """
}

/// Facts the copilot invented in an answer, which later answers must stay consistent with.
enum LedgerBuilder {
    static func facts(from a: CopilotAnswer, existing: [LedgerFact]) -> [LedgerFact] {
        guard a.kind == .answer || a.kind == .screen else { return [] }
        let plain = MarkedText.plain(a.full)
        let topic = String(a.question.prefix(70))
        var out: [LedgerFact] = []
        for seg in MarkedText.segments(a.full) where seg.kind == .invented {
            let detail = Copilot.sentence(containing: seg.text, in: plain) ?? seg.text
            if !existing.contains(where: { $0.detail == detail }) && !out.contains(where: { $0.detail == detail }) {
                out.append(LedgerFact(topic: topic, detail: detail, invented: true))
            }
        }
        return out
    }

    /// The ledger as it stood just before `date`: prep facts plus everything invented earlier.
    static func ledger(before date: Date, answers: [CopilotAnswer], profile: Profile?) -> [LedgerFact] {
        var ledger = profile?.prep?.ledger ?? []
        for a in answers where a.createdAt < date && !a.full.isEmpty {
            ledger += facts(from: a, existing: ledger)
        }
        return ledger
    }
}

/// Every named prompt piece, hashed, so each session and replay records which prompt version it used.
/// Prompts live in source; this only gives them stable names.
enum PromptRegistry {
    static var entries: [(name: String, text: String)] {
        var out: [(String, String)] = [
            ("copilot.preamble", AnswerPrompt.preamble),
            ("copilot.instant", Copilot.instantInstruction),
            ("copilot.markers", PromptLibrary.markerRules),
            ("copilot.verify", AnswerPrompt.verifyInstruction),
            ("detector.system", QuestionDetector.systemPrompt),
            ("report.system", ReportGenerator.systemIntro),
            ("qa.system", CopilotQA.system),
            ("judge.system", AnswerJudge.system),
        ]
        out += Creativity.allCases.map { ("creativity.\($0.rawValue)", PromptLibrary.creativityRules($0)) }
        out += InterviewMode.allCases.map { ("mode.\($0.rawValue)", $0.playbook(AnswerSettings(), codingLanguage: "auto")) }
        return out
    }

    static func text(_ name: String) -> String? { entries.first { $0.name == name }?.text }

    /// Where a prompt is defined, for whoever edits it.
    static func sourceFile(_ name: String) -> String {
        switch name.split(separator: ".").first.map(String.init) ?? "" {
        case "copilot":
            name == "copilot.instant" ? "Sources/iView/Copilot/Copilot.swift (instantInstruction)"
                : name == "copilot.markers" ? "Sources/iView/Copilot/PromptLibrary.swift (markerRules)"
                : "Sources/iView/Copilot/AnswerPrompt.swift"
        case "detector": "Sources/iView/Copilot/QuestionDetector.swift (systemPrompt)"
        case "report": "Sources/iView/History/ReportGenerator.swift (systemIntro)"
        case "qa": "Sources/iView/History/CopilotQA.swift (system)"
        case "judge": "Sources/iView/Tuning/AnswerJudge.swift (system)"
        case "creativity": "Sources/iView/App/Settings.swift (Creativity.guidance) and PromptLibrary.creativityRules"
        case "mode": "Sources/iView/Copilot/InterviewMode.swift (playbook)"
        default: "Sources/iView"
        }
    }

    static func fingerprints() -> [String: String] {
        Dictionary(uniqueKeysWithValues: entries.map { ($0.name, Tracer.hash($0.text)) })
    }

    /// One short hash for the whole prompt set; changes whenever any prompt changes.
    static var version: String {
        Tracer.hash(fingerprints().sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")).prefix(8).description
    }
}
