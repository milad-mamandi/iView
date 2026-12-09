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
        questions = (try? c.decode([Lossy<QuestionReview>].self, forKey: .questions))?.compactMap(\.value) ?? []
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
    var flags: [SessionFlag] = []
    var ratings: [AnswerRating] = []
    var appVersion: String = ""
    var gitCommit: String = ""
    /// Settings in effect (JSON), so results can be compared across configurations.
    var settingsSnapshot: String = ""
    /// nil while the session is still running.
    var endReason: EndReason? = .completed
    var hasAudio = false
    /// `PromptRegistry.version` when the session ran.
    var promptVersion: String = ""
    /// Copilot QA review (how the copilot did), generated on demand.
    var qa: CopilotQAReport?

    enum EndReason: String, Codable { case completed, interrupted }

    var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }
    var inProgress: Bool { endReason == nil }
    func rating(for answerID: UUID) -> AnswerRating? { ratings.first { $0.answerID == answerID } }
    var title: String {
        let who = [role, company].filter { !$0.isEmpty }.joined(separator: " · ")
        return (isMock ? "Mock · " : "") + (who.isEmpty ? profileName : who)
    }

    static func priorRounds(for profileID: UUID?, in records: [SessionRecord],
                            timeline: (UUID) -> TraceTimeline = TraceTimeline.load) -> [ContextDoc] {
        guard let profileID else { return [] }
        let candidates = records.filter { $0.profileID == profileID && !$0.isMock && !$0.inProgress }
            .sorted { $0.startedAt > $1.startedAt }
        var docs: [ContextDoc] = []
        for base in candidates {
            let trace = timeline(base.id)
            guard trace.hasSingleProfile(profileID) else { continue }
            let speech = RecordedSession.utterances(in: trace, fallback: base.utterances)
            if let doc = base.priorRoundDocument(utterances: speech) {
                docs.append(doc)
                if docs.count == 3 { break }
            }
        }
        return docs
    }

    private func priorRoundDocument(utterances: [Utterance]) -> ContextDoc? {
        func line(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var lines: [String] = []
        for tip in (report?.improvements ?? []).map(line).filter({ !$0.isEmpty }).prefix(4) {
            lines.append("Coaching: \(tip.prefix(200))")
        }
        let note = line(notes)
        if !note.isEmpty { lines.append("Session notes: \(note.prefix(500))") }
        var question = ""
        for turn in utterances {
            let text = line(turn.text)
            guard !text.isEmpty else { continue }
            if turn.speaker == .interviewer {
                question = String(text.prefix(250))
            } else {
                if !question.isEmpty { lines.append("Interviewer: " + question) }
                lines.append("I said: " + text)
                question = ""
            }
        }
        guard !lines.isEmpty else { return nil }
        return ContextDoc(id: id, name: "Earlier interview · " + startedAt.formatted(date: .abbreviated, time: .omitted),
                          text: String(lines.joined(separator: "\n").prefix(24_000)))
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
        if !flags.isEmpty {
            md += "## Flags\n\n"
            for f in flags.sorted(by: { $0.at < $1.at }) {
                let t = max(0, Int(f.at.timeIntervalSince(startedAt)))
                let what = [f.category?.label, f.signal.map { "`\($0)`" }, f.note.isEmpty ? nil : f.note].compactMap { $0 }.joined(separator: " · ")
                let answer = f.answerID.flatMap { id in answers.first { $0.id == id } }.map { " (answer: \($0.question))" } ?? ""
                md += "- \(String(format: "%02d:%02d", t / 60, t % 60)) \(f.isAuto ? "auto" : "by me, \(f.source.rawValue)"): \(what)\(answer)\n"
            }
            md += "\n"
        }
        if !ratings.isEmpty {
            md += "## Answer ratings\n\n"
            for r in ratings {
                let q = answers.first { $0.id == r.answerID }?.question ?? "answer"
                md += "- \(r.good ? "👍" : "👎") \(q)\(r.wanted.isEmpty ? "" : " — needed instead: \(r.wanted)")\n"
            }
            md += "\n"
        }
        md += "## Transcript\n\n" + utterances.map { "**\($0.speaker == .me ? "Me" : "Interviewer"):** \($0.text)" }.joined(separator: "\n\n") + "\n\n"
        md += "## Suggested answers\n\n"
        for a in answers where !a.full.isEmpty {
            let cut = a.status == .cancelled ? " — cut off by the next question" : ""
            md += "### \(a.question) _(\(a.mode.label)\(cut))_\n\n\(MarkedText.plain(a.full))\n\n"
        }
        return md
    }
}

extension SessionRecord {
    private enum CodingKeys: String, CodingKey {
        case id, startedAt, endedAt, profileID, profileName, role, company, language, isMock, utterances, answers, ledger
        case report, notes, flags, ratings, appVersion, gitCommit, settingsSnapshot, endReason, hasAudio, promptVersion, qa
    }

    /// Tolerant: files from older versions (or hand-edited ones) still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = (try? c.decode(Date.self, forKey: .endedAt)) ?? startedAt
        profileID = try? c.decode(UUID.self, forKey: .profileID)
        profileName = (try? c.decode(String.self, forKey: .profileName)) ?? ""
        role = (try? c.decode(String.self, forKey: .role)) ?? ""
        company = (try? c.decode(String.self, forKey: .company)) ?? ""
        language = (try? c.decode(String.self, forKey: .language)) ?? "en"
        isMock = (try? c.decode(Bool.self, forKey: .isMock)) ?? false
        utterances = (try? c.decodeIfPresent([Lossy<Utterance>].self, forKey: .utterances))?.compactMap(\.value) ?? []
        answers = (try? c.decodeIfPresent([Lossy<CopilotAnswer>].self, forKey: .answers))?.compactMap(\.value) ?? []
        ledger = (try? c.decodeIfPresent([Lossy<LedgerFact>].self, forKey: .ledger))?.compactMap(\.value) ?? []
        report = try? c.decode(SessionReport.self, forKey: .report)
        notes = (try? c.decode(String.self, forKey: .notes)) ?? ""
        flags = (try? c.decodeIfPresent([Lossy<SessionFlag>].self, forKey: .flags))?.compactMap(\.value) ?? []
        ratings = (try? c.decodeIfPresent([Lossy<AnswerRating>].self, forKey: .ratings))?.compactMap(\.value) ?? []
        appVersion = (try? c.decode(String.self, forKey: .appVersion)) ?? ""
        gitCommit = (try? c.decode(String.self, forKey: .gitCommit)) ?? ""
        settingsSnapshot = (try? c.decode(String.self, forKey: .settingsSnapshot)) ?? ""
        // Missing key = an older, finished session; an explicit null = still running; unknown value = completed.
        if c.contains(.endReason) {
            if (try? c.decodeNil(forKey: .endReason)) == true {
                endReason = nil
            } else {
                endReason = (try? c.decode(EndReason.self, forKey: .endReason)) ?? .completed
            }
        } else {
            endReason = .completed
        }
        hasAudio = (try? c.decode(Bool.self, forKey: .hasAudio)) ?? false
        promptVersion = (try? c.decode(String.self, forKey: .promptVersion)) ?? ""
        qa = try? c.decode(CopilotQAReport.self, forKey: .qa)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(endedAt, forKey: .endedAt)
        try c.encodeIfPresent(profileID, forKey: .profileID)
        try c.encode(profileName, forKey: .profileName)
        try c.encode(role, forKey: .role)
        try c.encode(company, forKey: .company)
        try c.encode(language, forKey: .language)
        try c.encode(isMock, forKey: .isMock)
        try c.encode(utterances, forKey: .utterances)
        try c.encode(answers, forKey: .answers)
        try c.encode(ledger, forKey: .ledger)
        try c.encodeIfPresent(report, forKey: .report)
        try c.encode(notes, forKey: .notes)
        try c.encode(flags, forKey: .flags)
        try c.encode(ratings, forKey: .ratings)
        try c.encode(appVersion, forKey: .appVersion)
        try c.encode(gitCommit, forKey: .gitCommit)
        try c.encode(settingsSnapshot, forKey: .settingsSnapshot)
        if let endReason { try c.encode(endReason, forKey: .endReason) } else { try c.encodeNil(forKey: .endReason) }
        try c.encode(hasAudio, forKey: .hasAudio)
        try c.encode(promptVersion, forKey: .promptVersion)
        try c.encodeIfPresent(qa, forKey: .qa)
    }
}

@MainActor
@Observable
final class SessionStore {
    private(set) var sessions: [SessionRecord] = []

    init() { reload() }

    func reload() {
        let loaded = Store.loadAll(SessionRecord.self, in: "sessions").sorted { $0.startedAt > $1.startedAt }
        if loaded != sessions { sessions = loaded }
    }

    func session(_ id: UUID?) -> SessionRecord? { sessions.first { $0.id == id } }

    func save(_ s: SessionRecord) {
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.insert(s, at: 0) }
        sessions.sort { $0.startedAt > $1.startedAt }
        Store.save(s, to: url(s.id))
    }

    func delete(_ id: UUID) {
        sessions.removeAll { $0.id == id }
        Store.delete(url(id))
        Tracer.delete(id)
    }

    /// Applies a change to a saved session and writes it.
    func update(_ id: UUID, _ change: (inout SessionRecord) -> Void) {
        guard var s = session(id) else { return }
        change(&s)
        save(s)
    }

    private func url(_ id: UUID) -> URL { Store.dir("sessions").appendingPathComponent("\(id.uuidString).json") }
}
