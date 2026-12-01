import Foundation

/// Post-interview coaching: what was asked, how the candidate actually answered, how to do better.
struct ReportGenerator {
    static let systemIntro = """
    You are a candid, specific interview coach reviewing a real interview transcript. Speech-to-text errors are possible; read through them. \
    Judge what the candidate (Me) actually said, not the copilot's suggestions. Be concrete and actionable; no generic advice.
    """

    static let askSystem = """
    You answer questions about the user's past job interviews using only the session records provided. \
    Quote what was said when useful, cite which session, and say so when the records don't contain the answer.
    """

    static let outputSpec = """
    Return ONLY one JSON object:
    {
      "summary": "three or four sentences on how it went overall",
      "overallScore": 1-10,
      "strengths": ["specific things that landed well"],
      "improvements": ["specific, actionable fixes"],
      "interviewerSignals": ["what the interviewer seemed to care about, probe, or worry about"],
      "questions": [ { "question": "each substantive interviewer question", "mode": "behavioral | technical | coding | system design | screening | …", "yourAnswer": "a faithful one- or two-sentence summary of what I said", "score": 1-10, "feedback": "what was missing or weak", "betterAnswer": "a stronger first-person answer, consistent with the claims made; mark invented details ⟦ ⟧" } ],
      "nextSteps": ["what to prepare or follow up on next"],
      "thankYouEmail": "a short, specific thank-you email referencing topics discussed"
    }
    """

    var llm: any LLMClient
    var profile: Profile?
    var language: String

    func generate(for session: SessionRecord) async throws -> SessionReport {
        let system = """
        \(Self.systemIntro)

        \(profile?.brief(maxResumeChars: 10_000, maxJDChars: 6_000) ?? "## CANDIDATE PROFILE\n(not available)")
        \(PromptLibrary.languageRule(language))
        """
        let user = """
        ## TRANSCRIPT
        \(String(session.transcriptText.suffix(60_000)))

        ## CLAIMS MADE DURING THE INTERVIEW (Story Ledger)
        \(session.ledger.map { "- \($0.topic): \($0.detail)\($0.invented ? " [invented]" : "")" }.joined(separator: "\n"))

        \(Self.outputSpec)
        """
        let request = LLMRequest(system: system, messages: [.user(user)], maxTokens: 16_000, effort: .medium)
        var report = try await llm.completeJSON(.main, request, as: SessionReport.self, purpose: .report)
        report.generatedAt = Date()
        return report
    }

    /// Answers a question across saved sessions ("What did I say about Kafka at Stripe?").
    static func askAboutSessions(_ question: String, sessions: [SessionRecord], llm: any LLMClient) async throws -> String {
        var context = ""
        for s in sessions.prefix(30) {
            var block = "### \(s.title) — \(s.startedAt.formatted(date: .abbreviated, time: .omitted)) (\(Int(s.duration / 60)) min)\n"
            if let r = s.report {
                block += "Summary: \(r.summary)\nScore: \(r.overallScore)/10\nImprove: \(r.improvements.joined(separator: "; "))\n"
                block += "Questions: \(r.questions.map(\.question).joined(separator: " | "))\n"
            }
            block += "Transcript excerpt:\n\(String(s.transcriptText.prefix(s.report == nil ? 6_000 : 2_500)))\n"
            block += "Claims: \(s.ledger.map(\.detail).prefix(20).joined(separator: "; "))\n\n"
            if context.count + block.count > 150_000 { break }
            context += block
        }
        let request = LLMRequest(system: askSystem, messages: [.user("## SESSIONS\n\(context)\n## QUESTION\n\(question)")], maxTokens: 4_000, effort: .low)
        return try await llm.complete(.main, request, purpose: .ask)
    }
}
