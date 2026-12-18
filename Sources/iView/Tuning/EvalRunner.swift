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
        var detectionFailure: String?
        /// Binary detection outcome and expectation, for comparing across label reviews.
        var answered: Bool?
        var expectedAnswer: Bool?
        var reviewed: Bool?

        fileprivate enum CodingKeys: String, CodingKey {
            case caseID, kind, title, pass, detail, score, output, detectionFailure, answered, expectedAnswer, reviewed
        }

        /// Legacy reports contain the binary result in Detection.text.
        var detectedAnswer: Bool? {
            guard kind == .detection else { return nil }
            if let answered { return answered }
            if output.hasPrefix("answered ") { return true }
            if output == "no question" || output == "repeat of the last question"
                || output.hasPrefix("skipped (") { return false }
            return nil
        }
    }

    /// Runs every case and returns the results in the cases' order. Detection cases (one small call each)
    /// run `jobs` at a time; answer cases (an answer and a judge each) run one at a time.
    func run(_ cases: [EvalCase], jobs: Int) async -> [Result] {
        var results = [Result?](repeating: nil, count: cases.count)
        let detection = cases.indices.filter { cases[$0].kind == .detection }
        var next = detection.makeIterator()
        await withTaskGroup(of: (Int, Result).self) { group in
            func startNext() -> Bool {
                guard let i = next.next() else { return false }
                group.addTask { (i, await run(cases[i])) }
                return true
            }
            for _ in 0..<max(1, jobs) where !startNext() { break }
            for await (i, r) in group {
                results[i] = r
                _ = startNext()
            }
        }
        for i in cases.indices where cases[i].kind == .answer { results[i] = await run(cases[i]) }
        return results.compactMap { $0 }
    }

    func run(_ c: EvalCase) async -> Result {
        switch c.kind {
        case .detection:
            guard let expected = c.expectedAnswer else {
                return Result(caseID: c.id, kind: c.kind, title: c.title, pass: false,
                              detail: "No definite detection label", score: nil, output: "")
            }
            let d = await QuestionDetector(llm: llm).decide(c.detectionInput, answerNow: false)
            let available = d.isAvailable
            var pass = available && d.answers == expected
            var why = "expected \(expected == false ? "no answer" : "an answer"), got \(d.text)"
            if pass, case .answered(let q, let m, _, _) = d {
                if let mode = c.expectedMode, m != InterviewMode.from(mode) {
                    pass = false; why += "; expected mode \(mode)"
                }
                if let eq = c.expectedQuestion, !eq.isEmpty, Retriever.overlap(eq, q) < 0.4 {
                    pass = false; why += "; expected question “\(eq)”"
                }
            }
            var failure: String?
            if !pass {
                switch d {
                case .skipped(let reason): failure = "Missed · prefilter (" + reason.rawValue + ")"
                case .noQuestion: failure = "Missed · model found no question"
                case .repeatQuestion: failure = "Missed · repeat check"
                case .failed, .unknown: failure = "Missed · detection unavailable"
                case .answered, .fallback: failure = expected == false ? "Unwanted answer" : "Question or mode mismatch"
                }
            }
            return Result(caseID: c.id, kind: .detection, title: c.evaluationTitle, pass: pass, detail: why, score: nil,
                          output: d.text, detectionFailure: failure, answered: available ? d.answers : nil,
                          expectedAnswer: expected, reviewed: c.detectionReview != nil)
        case .answer:
            do {
                let plan = c.answerPlan
                let answer = try await llm.complete(plan.role, plan.full, purpose: .full)
                let plain = MarkedText.plain(answer).lowercased()
                let missing = c.mustInclude.filter { !plain.contains($0.lowercased()) }
                let banned = c.mustAvoid.filter { plain.contains($0.lowercased()) }
                let g = try await AnswerJudge(llm: llm).grade(question: c.question, interviewer: c.interviewer,
                                                               profileBrief: c.profile?.brief(maxResumeChars: 6_000, maxJDChars: 3_000) ?? "",
                                                               wanted: c.wanted, answer: answer, conversation: c.conversation,
                                                               evidence: c.answerPrompt.judgingEvidence(for: c.question))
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
        let reviewed = results.filter { $0.reviewed == true }
        if !reviewed.isEmpty {
            md += "- reviewed detection: \(reviewed.filter(\.pass).count)/\(reviewed.count) pass (other detection labels are inferred or session labels)\n"
        }
        let failures = Dictionary(grouping: results.compactMap(\.detectionFailure), by: { $0 })
        for (reason, cases) in failures.sorted(by: { $0.key < $1.key }) {
            md += "- \(reason): \(cases.count)\n"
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


extension EvalRunner.Result {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        caseID = try c.decode(UUID.self, forKey: .caseID)
        kind = try c.decode(EvalCase.Kind.self, forKey: .kind)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        pass = (try? c.decode(Bool.self, forKey: .pass)) ?? false
        detail = (try? c.decode(String.self, forKey: .detail)) ?? ""
        score = try? c.decode(Int.self, forKey: .score)
        output = (try? c.decode(String.self, forKey: .output)) ?? ""
        detectionFailure = try? c.decode(String.self, forKey: .detectionFailure)
        answered = try? c.decode(Bool.self, forKey: .answered)
        expectedAnswer = try? c.decode(Bool.self, forKey: .expectedAnswer)
        reviewed = try? c.decode(Bool.self, forKey: .reviewed)
    }
}
