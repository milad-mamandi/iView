import Foundation

/// A QA review of how the *copilot* did in a session (not how the candidate did): where it
/// missed or misread questions, was slow, or gave weak or inconsistent scripts, why, and what
/// to change in prompts, settings or code.
struct CopilotQAReport: Codable, Hashable {
    struct Finding: Codable, Hashable, Identifiable {
        var id = UUID()
        /// detection, routing, latency, answer quality, consistency, transcription, ux
        var category: String
        /// high, medium, low
        var severity: String
        var title: String
        /// Timestamps (mm:ss) and short quotes from the session.
        var evidence: [String]
        var likelyCause: String
        /// What to change: `prompt:<name>`, `setting:<name>`, `heuristic:<name>` or `code:<file or type>`.
        var fixTarget: String
        var fixChange: String

        private enum CodingKeys: String, CodingKey { case category, severity, title, evidence, likelyCause, fixTarget, fixChange }
        init(category: String, severity: String, title: String, evidence: [String], likelyCause: String, fixTarget: String, fixChange: String) {
            self.category = category; self.severity = severity; self.title = title; self.evidence = evidence
            self.likelyCause = likelyCause; self.fixTarget = fixTarget; self.fixChange = fixChange
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            category = (try? c.decode(String.self, forKey: .category)) ?? "other"
            severity = (try? c.decode(String.self, forKey: .severity)) ?? "medium"
            title = (try? c.decode(String.self, forKey: .title)) ?? ""
            evidence = (try? c.decode([String].self, forKey: .evidence)) ?? []
            likelyCause = (try? c.decode(String.self, forKey: .likelyCause)) ?? ""
            fixTarget = (try? c.decode(String.self, forKey: .fixTarget)) ?? ""
            fixChange = (try? c.decode(String.self, forKey: .fixChange)) ?? ""
        }
    }

    var generatedAt = Date()
    var promptVersion = ""
    var summary = ""
    /// 1–10 per area: detection, latency, answerQuality, transcription.
    var scores: [String: Int] = [:]
    var findings: [Finding] = []

    private enum CodingKeys: String, CodingKey { case generatedAt, promptVersion, summary, scores, findings }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = (try? c.decode(Date.self, forKey: .generatedAt)) ?? Date()
        promptVersion = (try? c.decode(String.self, forKey: .promptVersion)) ?? ""
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        scores = (try? c.decode([String: Int].self, forKey: .scores)) ?? [:]
        findings = (try? c.decode([Finding].self, forKey: .findings)) ?? []
    }
}

enum CopilotQA {
    static let system = """
    You are the QA engineer for iView, a real-time interview copilot. During live interviews it transcribes both sides, detects the \
    interviewer's questions, and streams a first-person script for the candidate (a fast "first line" plus a full answer). \
    You are reviewing one session's trace to improve the copilot itself, not to coach the candidate.

    Find where the copilot let the candidate down and explain why, using the evidence: detection decisions, timings, the scripts it wrote, \
    what the candidate actually said afterwards, the candidate's flags and ratings (strongest signal: they were there), automatic flags, \
    and speech-to-text problems. Prefer few, well-evidenced findings over many speculative ones. When the evidence is thin, say so.

    For each finding name a concrete fix the developer can apply and test: a specific prompt (by its registry name), a setting, a heuristic \
    threshold, or code. Write fixChange as the actual edit (new wording, new threshold), not "improve X".
    """

    static let outputSpec = """
    Return ONLY one JSON object:
    {
      "summary": "two or three sentences: how the copilot did and the biggest problem",
      "scores": {"detection": 1-10, "latency": 1-10, "answerQuality": 1-10, "transcription": 1-10},
      "findings": [ {"category": "detection | routing | latency | answer quality | consistency | transcription | ux",
                     "severity": "high | medium | low", "title": "short", "evidence": ["mm:ss what happened"],
                     "likelyCause": "why it happened", "fixTarget": "prompt:… | setting:… | heuristic:… | code:…",
                     "fixChange": "the concrete change"} ]
    }
    """

    static func targets() -> String {
        """
        PROMPTS (fixTarget "prompt:<name>"): \(PromptRegistry.entries.map(\.name).joined(separator: ", "))
        SETTINGS (fixTarget "setting:<name>"): models.fast / models.main / models.vision, autoAnswer, twoStageAnswers, verifyAnswers, \
        answer.creativity, answer.format, answer.length, stt, echoCancellation
        HEURISTICS (fixTarget "heuristic:<name>"): QuestionDetector.heuristicScore (starter phrases, weights), \
        QuestionDetector.prefilter (score ≥ 0.3 or ≥ 8 words), QuestionDetector.isTrivial word list, QuestionDetector.isRepeat (0.7 overlap), QuestionDetector.fallbackScore (0.6), \
        SignalDetector thresholds
        CODE (fixTarget "code:<file or type>"): anything else, e.g. code:QuestionDetector.decide, code:LiveTranscriber
        """
    }

    static func request(digest: String) -> LLMRequest {
        LLMRequest(system: system, messages: [.user("""
        \(targets())

        ## SESSION TRACE DIGEST
        \(digest)

        \(Self.outputSpec)
        """)], maxTokens: 8_000, effort: .medium)
    }

    static func generate(model: DebriefModel, llm: any LLMClient) async throws -> CopilotQAReport {
        var report = try await llm.completeJSON(.main, request(digest: digest(model)), as: CopilotQAReport.self, purpose: .qa)
        report.generatedAt = Date()
        report.promptVersion = model.session.promptVersion
        return report
    }

    // MARK: Digest

    /// A compact, chronological account of the session for QA (and for pasting into Claude Code).
    static func digest(_ m: DebriefModel, maxChars: Int = 60_000) -> String {
        let s = m.session
        let settings = m.timeline.settings ?? (try? Store.decoder.decode(AppSettings.self, from: Data(s.settingsSnapshot.utf8)))
        var out = "SESSION: \(s.title) · \(s.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(Int(s.duration / 60)) min"
        out += " · build \(s.appVersion.isEmpty ? "?" : s.appVersion) (\(s.gitCommit.isEmpty ? "?" : s.gitCommit)) · prompts \(s.promptVersion.isEmpty ? "?" : s.promptVersion)\n"
        if let st = settings {
            let models = ModelRole.allCases.map { "\($0.rawValue)=\(st.models[$0]?.model ?? "?")" }.joined(separator: " ")
            out += "SETTINGS: \(models) · stt=\(st.stt.rawValue) · autoAnswer=\(st.autoAnswer) · twoStage=\(st.twoStageAnswers) · verify=\(st.verifyAnswers) · creativity=\(st.answer.creativity.rawValue) · format=\(st.answer.format.rawValue) · length=\(st.answer.length.rawValue)\n"
        }
        let manual = s.flags.filter { !$0.isAuto }, auto = s.flags.filter(\.isAuto)
        out += "COUNTS: \(m.answers.count) answers · \(manual.count) flags by candidate · \(auto.count) automatic flags · "
        out += "\(s.ratings.filter(\.good).count) 👍 \(s.ratings.filter { !$0.good }.count) 👎\n"
        if m.timeline.events.isEmpty { out += "(No trace: timings and detection decisions unavailable.)\n" }
        out += "\nTIMELINE:\n"
        out += digestItems(m, items: m.items, maxChars: maxChars - out.count)
        return out
    }

    /// Timeline lines for `items` (all of a session, or a window of it).
    static func digestItems(_ m: DebriefModel, items: [DebriefItem], maxChars: Int = 60_000) -> String {
        let s = m.session
        var out = ""
        for item in items {
            let t = "[\(m.offset(item.at))]"
            var line: String
            switch item.kind {
            case .utterance(let u) where u.speaker == .interviewer:
                line = "\(t) INTERVIEWER: \"\(u.text.prefix(500))\""
                if let d = m.detection(forUtterance: u.id) { line += "\n    auto-detect: \(detectionText(d))" }
            case .utterance(let u):
                line = "\(t) CANDIDATE SAID: \"\(u.text.prefix(400))\""
            case .answer(let a):
                let x = m.metrics(for: a.id)
                let trigger = m.timeline.events.first { $0.type == TraceType.answerStart && $0.answerID == a.id }?["trigger"]?.string ?? "?"
                line = "\(t) COPILOT \(a.kind.rawValue.uppercased()) [\(trigger), mode \(a.mode.rawValue), \(a.status.rawValue)]: \"\(a.question)\""
                line += "\n    timing: detect \(ms(x.detectMs)) · first line \(ms(x.instantTTFTms)) · answer starts \(ms(x.fullTTFTms)) · done \(ms(x.fullTotalMs)) · tokens \(x.inputTokens) in / \(x.outputTokens) out · \(x.models.joined(separator: ", "))"
                if !a.instant.isEmpty { line += "\n    first line: \"\(a.instant.prefix(200))\"" }
                line += "\n    script: \"\(a.full.prefix(700))\(a.full.count > 700 ? "…" : "")\""
                if let v = a.verification { line += "\n    verifier: \(v.prefix(300))" }
                if !a.refinements.isEmpty { line += "\n    refined: \(a.refinements.joined(separator: " → "))" }
                if let e = a.error { line += "\n    error: \(e)" }
                if let r = s.rating(for: a.id) { line += "\n    candidate rated: \(r.good ? "useful" : "NOT useful")\(r.wanted.isEmpty ? "" : "; needed instead: \(r.wanted)")" }
            case .flag(let f):
                let who = f.isAuto ? "AUTO FLAG \(f.signal ?? "")" : "CANDIDATE FLAG (\(f.source.rawValue))"
                line = "\(t) \(who): \(f.category?.label ?? "uncategorized")\(f.note.isEmpty ? "" : " — \(f.note)")"
            case .system(let e):
                line = "\(t) SYSTEM: \(e.type) \(e.data.compactMapValues(\.string).map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " "))"
            }
            if out.count + line.count > maxChars { out += "… (truncated)\n"; break }
            out += line + "\n"
        }
        return out
    }

    static func detectionText(_ e: TraceEvent) -> String {
        let took = e["ms"]?.int.map { " in \(ms($0))" } ?? ""
        switch Detection(event: e) {
        case .skipped(.emptyTranscript)?: return "skipped: nothing transcribed yet"
        case .skipped(let r)?:
            return "skipped before the model (\(r.rawValue), heuristic \(String(format: "%.2f", e["score"]?.double ?? 0)))"
        case .answered(let q, let m, _)?: return "answered as \"\(q)\" (\(m.rawValue))\(took)"
        case .noQuestion?: return "model said no answer needed\(took)"
        case .repeatQuestion?: return "skipped as a repeat of the previous question\(took)"
        case .fallback(let q, let err)?: return "detection failed (\(err)); answered the turn as said: \"\(q)\""
        case .failed(let err)?: return "detection failed: \(err)"
        case .unknown?, nil: return e["action"]?.string ?? "?"
        }
    }

    /// Markdown for pasting into Claude Code (or any assistant working on iView's source).
    static func markdown(_ r: CopilotQAReport?, model: DebriefModel) -> String {
        let s = model.session
        var md = "# iView copilot QA: \(s.title) (\(s.startedAt.formatted(date: .abbreviated, time: .shortened)))\n\n"
        md += "Session id `\(s.id.uuidString)` · build \(s.gitCommit) · prompts \(s.promptVersion)\n"
        md += "Trace: `\(Tracer.traceURL(for: s.id).path)`\n\n"
        if let r {
            md += "## Summary\n\n\(r.summary)\n\n"
            if !r.scores.isEmpty { md += r.scores.sorted { $0.key < $1.key }.map { "- \($0.key): \($0.value)/10" }.joined(separator: "\n") + "\n\n" }
            md += "## Findings\n\n"
            for f in r.findings {
                md += "### [\(f.severity)] \(f.title) (\(f.category))\n\n"
                if !f.evidence.isEmpty { md += f.evidence.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
                md += "**Likely cause:** \(f.likelyCause)\n\n**Fix (\(f.fixTarget)):** \(f.fixChange)\n\n"
            }
        }
        md += "## Trace digest\n\n```\n\(digest(model))\n```\n\n"
        md += "To check a fix: `scripts/replay.sh \(s.id.uuidString) --flagged`\n"
        return md
    }
}
