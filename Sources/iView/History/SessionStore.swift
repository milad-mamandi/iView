import Foundation
import Observation

struct QuestionReview: Codable, Hashable, Identifiable {
    var id = UUID()
    var question: String
    var mode: String
    var yourAnswer: String
    var score: Int
    var feedback: String
    var betterAnswer: String

    private enum CodingKeys: String, CodingKey { case question, mode, yourAnswer, score, feedback, betterAnswer }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        question = (try? c.decode(String.self, forKey: .question)) ?? ""
        mode = (try? c.decode(String.self, forKey: .mode)) ?? ""
        yourAnswer = (try? c.decode(String.self, forKey: .yourAnswer)) ?? ""
        score = (try? c.decode(Int.self, forKey: .score)) ?? 0
        feedback = (try? c.decode(String.self, forKey: .feedback)) ?? ""
        betterAnswer = (try? c.decode(String.self, forKey: .betterAnswer)) ?? ""
    }
}

struct SessionReport: Codable, Hashable {
    var generatedAt = Date()
    var summary: String = ""
    var overallScore: Int = 0
    var strengths: [String] = []
    var improvements: [String] = []
    var questions: [QuestionReview] = []
    var interviewerSignals: [String] = []
    var thankYouEmail: String = ""
    var nextSteps: [String] = []

    private enum CodingKeys: String, CodingKey {
        case generatedAt, summary, overallScore, strengths, improvements, questions, interviewerSignals, thankYouEmail, nextSteps
    }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = (try? c.decode(Date.self, forKey: .generatedAt)) ?? Date()
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        overallScore = (try? c.decode(Int.self, forKey: .overallScore)) ?? 0
        strengths = (try? c.decode([String].self, forKey: .strengths)) ?? []
        improvements = (try? c.decode([String].self, forKey: .improvements)) ?? []
        questions = (try? c.decode([QuestionReview].self, forKey: .questions)) ?? []
        interviewerSignals = (try? c.decode([String].self, forKey: .interviewerSignals)) ?? []
        thankYouEmail = (try? c.decode(String.self, forKey: .thankYouEmail)) ?? ""
        nextSteps = (try? c.decode([String].self, forKey: .nextSteps)) ?? []
    }
}

struct SessionRecord: Codable, Hashable, Identifiable {
    var id = UUID()
    var startedAt: Date
    var endedAt: Date
    var profileID: UUID?
    var profileName: String
    var role: String
    var company: String
    var language: String
    var isMock = false
    var utterances: [Utterance]
    var answers: [CopilotAnswer]
    var ledger: [LedgerFact]
    var report: SessionReport?
    var notes: String = ""

    var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }
    var title: String {
        let who = [role, company].filter { !$0.isEmpty }.joined(separator: " · ")
        return (isMock ? "Mock · " : "") + (who.isEmpty ? profileName : who)
    }

    var transcriptText: String {
        utterances.map { "\($0.speaker == .me ? "Me" : "Interviewer"): \($0.text)" }.joined(separator: "\n")
    }

    /// A Markdown document with the report, transcript and suggested answers.
    func markdown() -> String {
        var md = "# \(title)\n\n"
        md += "\(startedAt.formatted(date: .long, time: .shortened)) · \(Int(duration / 60)) min · \(InterviewLanguage.name(language))\n\n"
        if let r = report {
            md += "## Report (score \(r.overallScore)/10)\n\n\(r.summary)\n\n"
            if !r.strengths.isEmpty { md += "### Strengths\n" + r.strengths.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
            if !r.improvements.isEmpty { md += "### To improve\n" + r.improvements.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
            if !r.interviewerSignals.isEmpty { md += "### Interviewer signals\n" + r.interviewerSignals.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
            for q in r.questions {
                md += "### \(q.question) (\(q.score)/10)\n\n**What I said:** \(q.yourAnswer)\n\n**Feedback:** \(q.feedback)\n\n**Stronger answer:** \(MarkedText.plain(q.betterAnswer))\n\n"
            }
            if !r.nextSteps.isEmpty { md += "### Next steps\n" + r.nextSteps.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
            if !r.thankYouEmail.isEmpty { md += "### Thank-you email\n\n\(r.thankYouEmail)\n\n" }
        }
        if !notes.isEmpty { md += "## Notes\n\n\(notes)\n\n" }
        md += "## Transcript\n\n" + utterances.map { "**\($0.speaker == .me ? "Me" : "Interviewer"):** \($0.text)" }.joined(separator: "\n\n") + "\n\n"
        md += "## Suggested answers\n\n"
        for a in answers where !a.full.isEmpty {
            md += "### \(a.question) _(\(a.mode.label))_\n\n\(MarkedText.plain(a.full))\n\n"
        }
        return md
    }
}

@MainActor
@Observable
final class SessionStore {
    private(set) var sessions: [SessionRecord] = []

    init() { reload() }

    func reload() {
        let loaded = Store.loadAll(SessionRecord.self, in: "sessions").sorted { $0.startedAt > $1.startedAt }
        if loaded.map(\.id) != sessions.map(\.id) || loaded.map(\.report) != sessions.map(\.report) { sessions = loaded }
    }

    func session(_ id: UUID?) -> SessionRecord? { sessions.first { $0.id == id } }

    func save(_ s: SessionRecord) {
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.insert(s, at: 0) }
        Store.save(s, to: url(s.id))
    }

    func delete(_ id: UUID) {
        sessions.removeAll { $0.id == id }
        Store.delete(url(id))
    }

    private func url(_ id: UUID) -> URL { Store.dir("sessions").appendingPathComponent("\(id.uuidString).json") }
}
