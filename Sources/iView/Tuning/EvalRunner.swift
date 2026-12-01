import Foundation

/// Runs eval cases against the current code, prompts and models.
struct EvalRunner {
    var llm: any LLMClient

    struct Result: Codable, Equatable {
        var caseID: UUID
        var kind: EvalCase.Kind
        var title: String
        var pass: Bool
        var detail: String
        var score: Int?
        var output: String
    }

    func run(_ c: EvalCase) async -> Result {
        switch c.kind {
        case .detection:
            let u = Utterance(speaker: .interviewer, text: c.utteranceText, start: c.createdAt, end: c.createdAt)
            let dc = Replayer.DetectionCase(sessionID: c.sessionID ?? c.id, utterance: u, at: c.createdAt, transcript: c.transcript,
                                            lastQuestion: c.lastQuestion, original: .unknown, expected: c.shouldAnswer, labelReason: nil)
            let d = await Replayer(llm: llm).decide(dc)
            var pass = c.shouldAnswer.map { d.answers == $0 } ?? true
            var why = "expected \(c.shouldAnswer == false ? "no answer" : "an answer"), got \(d.text)"
            if pass, case .answered(let q, let m) = d {
                if let mode = c.expectedMode, InterviewMode.from(m) != InterviewMode.from(mode) {
                    pass = false; why += "; expected mode \(mode)"
                }
                if let eq = c.expectedQuestion, !eq.isEmpty, Retriever.overlap(eq, q) < 0.4 {
                    pass = false; why += "; expected question “\(eq)”"
                }
            }
            return Result(caseID: c.id, kind: .detection, title: c.title, pass: pass, detail: why, score: nil, output: d.text)
        case .answer:
            do {
                let p = c.answerPrompt
                let mode = InterviewMode.from(c.mode)
                let tier = Copilot.tier(for: mode, kind: .answer, isFollowUp: c.isFollowUp, previous: nil,
                                        routing: (c.settings ?? AppSettings()).routing)
                let answer = try await llm.complete(AnswerPrompt.role(for: tier, hasImages: false),
                                                    AnswerPrompt.fullRequest(system: p.system(),
                                                                             user: p.user(question: c.question, mode: mode, isFollowUp: c.isFollowUp),
                                                                             tier: tier), purpose: .full)
                let plain = MarkedText.plain(answer).lowercased()
                let missing = c.mustInclude.filter { !plain.contains($0.lowercased()) }
                let banned = c.mustAvoid.filter { plain.contains($0.lowercased()) }
                let g = try await AnswerJudge(llm: llm).grade(question: c.question, interviewer: c.interviewer,
                                                               profileBrief: c.profile?.brief(maxResumeChars: 6_000, maxJDChars: 3_000) ?? "",
                                                               wanted: c.wanted, answer: answer)
                var detail = "judge \(g.score)/10: \(g.reason)"
                if !missing.isEmpty { detail += " · missing: \(missing.joined(separator: ", "))" }
                if !banned.isEmpty { detail += " · contains: \(banned.joined(separator: ", "))" }
                return Result(caseID: c.id, kind: .answer, title: c.title, pass: g.pass && missing.isEmpty && banned.isEmpty,
                              detail: detail, score: g.score, output: answer)
            } catch {
                return Result(caseID: c.id, kind: .answer, title: c.title, pass: false, detail: "error: \(error.localizedDescription)", score: nil, output: "")
            }
        }
    }

    static func markdown(_ results: [Result], previous: [UUID: Bool]) -> String {
        var md = "# iView eval · prompts \(PromptRegistry.version) · \(Date().formatted(date: .abbreviated, time: .shortened))\n\n"
        for kind in EvalCase.Kind.allCases {
            let r = results.filter { $0.kind == kind }
            guard !r.isEmpty else { continue }
            md += "- \(kind.rawValue): \(r.filter(\.pass).count)/\(r.count) pass\n"
        }
        md += "\n"
        for r in results.sorted(by: { !$0.pass && $1.pass }) {
            let change = previous[r.caseID].map { $0 == r.pass ? "" : ($0 ? " (REGRESSED)" : " (FIXED)") } ?? " (new)"
            md += "## \(r.pass ? "✅" : "❌") \(r.title)\(change)\n\n\(r.detail)\n\n"
            if r.kind == .answer, !r.output.isEmpty { md += "```\n\(r.output)\n```\n\n" }
        }
        return md
    }
}
