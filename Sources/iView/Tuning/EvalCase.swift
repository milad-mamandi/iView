import Foundation

/// A moment from a real interview turned into a regression test. Cases keep the *context*
/// (transcript, profile, ledger, settings), not the prompts, so each run tests the current prompt code.
/// Stored as `evals/cases/<id>.json` in the data folder (they contain personal data; keep them out of git).
struct EvalCase: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable { case detection, answer }

    var id = UUID()
    var kind: Kind
    var createdAt = Date()
    var title: String
    var note: String = ""
    var sessionID: UUID?
    /// The utterance (detection) or answer (answer) this case came from.
    var sourceID: UUID?
    var sourcePromptVersion: String = ""

    // Detection
    var transcript: String = ""
    var utteranceText: String = ""
    var lastQuestion: String?
    var shouldAnswer: Bool?
    var expectedMode: String?
    var expectedQuestion: String?

    // Answer
    var question: String = ""
    var mode: String = ""
    var isFollowUp = false
    var interviewer: String = ""
    var conversation: String = ""
    var profile: Profile?
    var settings: AppSettings?
    var ledger: [LedgerFact] = []
    var wanted: String = ""
    var mustInclude: [String] = []
    var mustAvoid: [String] = []
    /// The answer the copilot gave at the time.
    var baseline: String = ""

    private enum CodingKeys: String, CodingKey {
        case id, kind, createdAt, title, note, sessionID, sourceID, sourcePromptVersion, transcript, utteranceText, lastQuestion
        case shouldAnswer, expectedMode, expectedQuestion, question, mode, isFollowUp, interviewer, conversation, profile, settings
        case ledger, wanted, mustInclude, mustAvoid, baseline
    }

    init(kind: Kind, title: String) { self.kind = kind; self.title = title }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        kind = try c.decode(Kind.self, forKey: .kind)
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        sessionID = try? c.decode(UUID.self, forKey: .sessionID)
        sourceID = try? c.decode(UUID.self, forKey: .sourceID)
        sourcePromptVersion = (try? c.decode(String.self, forKey: .sourcePromptVersion)) ?? ""
        transcript = (try? c.decode(String.self, forKey: .transcript)) ?? ""
        utteranceText = (try? c.decode(String.self, forKey: .utteranceText)) ?? ""
        lastQuestion = try? c.decode(String.self, forKey: .lastQuestion)
        shouldAnswer = try? c.decode(Bool.self, forKey: .shouldAnswer)
        expectedMode = try? c.decode(String.self, forKey: .expectedMode)
        expectedQuestion = try? c.decode(String.self, forKey: .expectedQuestion)
        question = (try? c.decode(String.self, forKey: .question)) ?? ""
        mode = (try? c.decode(String.self, forKey: .mode)) ?? ""
        isFollowUp = (try? c.decode(Bool.self, forKey: .isFollowUp)) ?? false
        interviewer = (try? c.decode(String.self, forKey: .interviewer)) ?? ""
        conversation = (try? c.decode(String.self, forKey: .conversation)) ?? ""
        profile = try? c.decode(Profile.self, forKey: .profile)
        settings = try? c.decode(AppSettings.self, forKey: .settings)
        ledger = (try? c.decode([LedgerFact].self, forKey: .ledger)) ?? []
        wanted = (try? c.decode(String.self, forKey: .wanted)) ?? ""
        mustInclude = (try? c.decode([String].self, forKey: .mustInclude)) ?? []
        mustAvoid = (try? c.decode([String].self, forKey: .mustAvoid)) ?? []
        baseline = (try? c.decode(String.self, forKey: .baseline)) ?? ""
    }

    // MARK: From recorded moments

    static func detection(_ c: Replayer.DetectionCase, shouldAnswer: Bool, record: SessionRecord?, note: String = "") -> EvalCase {
        var e = EvalCase(kind: .detection, title: "\(shouldAnswer ? "Answer" : "Don't answer"): “\(c.utterance.text.prefix(80))”")
        e.note = note
        e.sessionID = c.sessionID
        e.sourceID = c.utterance.id
        e.sourcePromptVersion = record?.promptVersion ?? ""
        e.transcript = c.transcript
        e.utteranceText = c.utterance.text
        e.lastQuestion = c.lastQuestion
        e.shouldAnswer = shouldAnswer
        return e
    }

    static func answer(_ c: Replayer.AnswerCase, wanted: String, record: SessionRecord?) -> EvalCase {
        var e = EvalCase(kind: .answer, title: "Answer: \(c.answer.question.prefix(80))")
        e.sessionID = c.sessionID
        e.sourceID = c.answer.id
        e.sourcePromptVersion = record?.promptVersion ?? ""
        e.question = c.answer.question
        e.mode = c.mode.rawValue
        e.isFollowUp = c.isFollowUp
        e.interviewer = c.interviewer
        e.conversation = c.prompt.conversation
        e.profile = c.prompt.profile
        e.settings = c.prompt.settings
        e.ledger = c.prompt.ledger
        e.wanted = wanted
        e.baseline = c.answer.full
        return e
    }

    /// The prompt context to answer with the current prompt code.
    var answerPrompt: AnswerPrompt {
        AnswerPrompt(profile: profile, settings: settings ?? AppSettings(), ledger: ledger, conversation: conversation,
                     lastInterviewerLine: interviewer.components(separatedBy: "\n").last ?? "", retriever: Retriever(profile: profile))
    }
}

/// Saved eval cases and runs in the data folder.
enum EvalStore {
    static var casesDir: URL { Store.dir("evals").appendingPathComponent("cases", isDirectory: true) }
    static var runsDir: URL { Store.dir("evals").appendingPathComponent("runs", isDirectory: true) }

    static func all() -> [EvalCase] {
        try? FileManager.default.createDirectory(at: casesDir, withIntermediateDirectories: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: casesDir, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.compactMap { Store.load(EvalCase.self, from: $0) }.sorted { $0.createdAt < $1.createdAt }
    }

    static func save(_ c: EvalCase) {
        try? FileManager.default.createDirectory(at: casesDir, withIntermediateDirectories: true)
        Store.save(c, to: casesDir.appendingPathComponent("\(c.id.uuidString).json"))
    }

    static func delete(_ id: UUID) { Store.delete(casesDir.appendingPathComponent("\(id.uuidString).json")) }

    static func contains(source: UUID) -> Bool { all().contains { $0.sourceID == source } }

    /// Turns every labeled moment into a case (once): missed / premature detections, and answers
    /// you rated 👎 with what you needed instead (or flagged with a note).
    @discardableResult
    static func promoteLabels(sessions: [SessionRecord]) -> Int {
        var known = Set(all().compactMap(\.sourceID))
        var added = 0
        for s in sessions {
            let tl = TraceTimeline.load(s.id)
            guard !tl.events.isEmpty else { continue }
            for c in Replayer.detectionCases(tl, record: s) where c.expected != nil && !known.contains(c.utterance.id) {
                save(.detection(c, shouldAnswer: c.expected!, record: s, note: c.labelReason ?? ""))
                known.insert(c.utterance.id)
                added += 1
            }
            for c in Replayer.answerCases(tl, record: s, flaggedOnly: true) where !known.contains(c.answer.id) {
                let wanted = [c.rating?.wanted ?? ""] + c.flags.filter { !$0.isAuto }.map(\.note)
                let text = wanted.filter { !$0.isEmpty }.joined(separator: "; ")
                guard !text.isEmpty else { continue } // nothing to judge against yet
                save(.answer(c, wanted: text, record: s))
                known.insert(c.answer.id)
                added += 1
            }
        }
        return added
    }

    /// Pass/fail of each case in the most recent eval run, for showing what changed.
    static func lastRun() -> [UUID: Bool] {
        let runs = ((try? FileManager.default.contentsOfDirectory(at: runsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix("-eval") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        guard let latest = runs.first,
              let data = try? Data(contentsOf: latest.appendingPathComponent("results.json")),
              let results = try? JSONDecoder().decode([EvalRunner.Result].self, from: data) else { return [:] }
        return Dictionary(results.map { ($0.caseID, $0.pass) }, uniquingKeysWith: { a, _ in a })
    }
}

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
                if let eq = c.expectedQuestion, !eq.isEmpty, Self.overlap(eq, q) < 0.4 {
                    pass = false; why += "; expected question “\(eq)”"
                }
            }
            return Result(caseID: c.id, kind: .detection, title: c.title, pass: pass, detail: why, score: nil, output: d.text)
        case .answer:
            do {
                let p = c.answerPrompt
                let mode = InterviewMode.from(c.mode)
                let answer = try await llm.complete(AnswerPrompt.role(for: mode, hasImages: false),
                                                    AnswerPrompt.fullRequest(system: p.system(),
                                                                             user: p.user(question: c.question, mode: mode, isFollowUp: c.isFollowUp),
                                                                             mode: mode), purpose: .full)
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

    static func overlap(_ a: String, _ b: String) -> Double {
        let x = Set(Retriever.tokens(a)), y = Set(Retriever.tokens(b))
        guard !x.isEmpty, !y.isEmpty else { return a == b ? 1 : 0 }
        return Double(x.intersection(y).count) / Double(x.union(y).count)
    }

    func runCLI(_ o: CLI.Options) async throws -> Int32 {
        if o.fromFlags {
            print("Added \(EvalStore.promoteLabels(sessions: CLI.loadSessions())) test case(s) from your labels.")
        }
        var cases = EvalStore.all()
        if let k = o.kind {
            guard let kind = EvalCase.Kind(rawValue: k) else { throw CLI.UsageError(description: "--kind must be detection or answer") }
            cases = cases.filter { $0.kind == kind }
        }
        guard !cases.isEmpty else {
            print("No test cases yet. Flag moments and rate answers in the debrief, then run with --from-flags (or use Save as test case).")
            return 0
        }
        let answerCount = cases.filter { $0.kind == .answer }.count
        print("Running \(cases.count) case(s): \(cases.count - answerCount) detection, \(answerCount) answer (≈\(cases.count - answerCount + answerCount * 2) model calls).")
        if answerCount > 10 && !o.yes && !(llm is FakeLLM) {
            print("That's \(answerCount * 2) calls for answer cases. Re-run with --yes, or use --kind detection.")
            return 2
        }
        let previous = EvalStore.lastRun()
        var results: [Result] = []
        for c in cases { results.append(await run(c)) }
        let dir = o.out ?? EvalStore.runsDir.appendingPathComponent("\(Replayer.Report.stamp())-eval", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(results).write(to: dir.appendingPathComponent("results.json"))
        let md = Self.markdown(results, previous: previous)
        try md.write(to: dir.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
        for kind in EvalCase.Kind.allCases {
            let r = results.filter { $0.kind == kind }
            guard !r.isEmpty else { continue }
            print("\(kind.rawValue): \(r.filter(\.pass).count)/\(r.count) pass")
        }
        let newlyFailing = results.filter { !$0.pass && previous[$0.caseID] == true }
        let newlyPassing = results.filter { $0.pass && previous[$0.caseID] == false }
        if !previous.isEmpty { print("Since last run: \(newlyPassing.count) now pass, \(newlyFailing.count) now fail") }
        for r in newlyFailing { print("  REGRESSED: \(r.title) — \(r.detail)") }
        print("Report: \(dir.appendingPathComponent("report.md").path)")
        return results.allSatisfy(\.pass) ? 0 : 3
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
