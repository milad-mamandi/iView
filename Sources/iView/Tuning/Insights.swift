import Foundation

/// Copilot quality across sessions, grouped by build (git commit) and prompt version, so you can
/// see whether a change helped. Computed locally from saved sessions and traces; no model calls.
struct InsightsGroup: Identifiable, Equatable {
    var gitCommit: String
    var promptVersion: String
    var id: String { "\(gitCommit)·\(promptVersion)" }
    var label: String { "\(gitCommit.isEmpty ? "unknown build" : gitCommit) · prompts \(promptVersion.isEmpty ? "?" : promptVersion)" }

    var sessions = 0
    var mockSessions = 0
    var minutes = 0.0
    var answers = 0
    var autoAnswers = 0
    var answerNow = 0
    var refines = 0
    var failures = 0
    var manualFlags = 0
    var autoFlags = 0
    var byCategory: [String: Int] = [:]
    var bySignal: [String: Int] = [:]
    var good = 0
    var bad = 0
    var detectMs: [Int] = []
    var instantTTFT: [Int] = []
    var fullTTFT: [Int] = []
    var ttftByModel: [String: [Int]] = [:]
    var inputTokens = 0
    var outputTokens = 0
    var first: Date = .distantFuture
    var last: Date = .distantPast

    /// Problems per 10 answers, for comparing groups of different sizes.
    func per10(_ n: Int) -> Double { answers == 0 ? 0 : Double(n) * 10 / Double(answers) }
    func count(_ c: SessionFlag.Category) -> Int { byCategory[c.rawValue] ?? 0 }
}

enum Insights {
    static func compute(sessions: [SessionRecord], timeline: (UUID) -> TraceTimeline = TraceTimeline.load) -> [InsightsGroup] {
        var groups: [String: InsightsGroup] = [:]
        for s in sessions where !s.inProgress {
            var g = groups["\(s.gitCommit)·\(s.promptVersion)"] ?? InsightsGroup(gitCommit: s.gitCommit, promptVersion: s.promptVersion)
            let tl = timeline(s.id)
            g.sessions += 1
            if s.isMock { g.mockSessions += 1 }
            g.minutes += s.duration / 60
            g.answers += s.answers.filter { $0.kind == .answer }.count
            g.first = min(g.first, s.startedAt)
            g.last = max(g.last, s.startedAt)
            for f in s.flags {
                if f.isAuto { g.autoFlags += 1 } else { g.manualFlags += 1 }
                if let c = f.category { g.byCategory[c.rawValue, default: 0] += 1 }
                if let sig = f.signal { g.bySignal[sig, default: 0] += 1 }
            }
            g.good += s.ratings.filter(\.good).count
            g.bad += s.ratings.filter { !$0.good }.count
            // A turn answered early whose answer had to be replaced still counts as one automatic answer.
            let replacements = Set(tl.events.compactMap { e in
                EarlyOutcome.recorded(in: e)?.outcome == .replaced ? e["answer"]?.uuid : nil
            })
            for e in tl.events {
                switch e.type {
                case TraceType.answerStart where (e["trigger"]?.string.flatMap(AnswerTrigger.init(rawValue:))?.isAutomatic ?? false)
                    && !replacements.contains(e.answerID ?? UUID()):
                    g.autoAnswers += 1
                case TraceType.uiAction where e["action"]?.string == "answerNow": g.answerNow += 1
                case TraceType.answerRefine: g.refines += 1
                case TraceType.answerFailed: g.failures += 1
                case TraceType.detectResult:
                    if case .answered? = Detection(event: e), let ms = e["ms"]?.int { g.detectMs.append(ms) }
                default: break
                }
            }
            for c in tl.calls where !c.cancelled && c.error == nil {
                g.inputTokens += c.inputTokens ?? 0
                g.outputTokens += c.outputTokens ?? 0
                guard let t = c.ttftMs else { continue }
                if c.purpose == "instant" { g.instantTTFT.append(t) }
                if c.purpose == "full" { g.fullTTFT.append(t) }
                if c.purpose == "instant" || c.purpose == "full" { g.ttftByModel["\(c.purpose) · \(c.model)", default: []].append(t) }
            }
            groups[g.id] = g
        }
        return groups.values.sorted { $0.last > $1.last }
    }

    static func percentile(_ values: [Int], _ p: Double) -> Int? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }

    static func markdown(_ groups: [InsightsGroup]) -> String {
        guard !groups.isEmpty else { return "No finished sessions yet." }
        var md = "# iView copilot insights\n\nNewest build first. Rates are per 10 answers.\n\n"
        md += "| Build · prompts | Sessions | Answers | Missed Q | Wrong Q | Too slow | Weak | 👍/👎 | Answer-now | Refines | First line p50/p90 | Answer p50/p90 | Detect p50 |\n"
        md += "|---|---|---|---|---|---|---|---|---|---|---|---|---|\n"
        for g in groups {
            func r(_ n: Int) -> String { String(format: "%.1f", g.per10(n)) }
            md += "| \(g.label) | \(g.sessions) | \(g.answers) | \(r(g.count(.missedQuestion))) | \(r(g.count(.wrongQuestion))) | "
            md += "\(r(g.count(.tooSlow))) | \(r(g.count(.weakAnswer))) | \(g.good)/\(g.bad) | \(r(g.answerNow)) | \(r(g.refines)) | "
            md += "\(ms(percentile(g.instantTTFT, 0.5)))/\(ms(percentile(g.instantTTFT, 0.9))) | "
            md += "\(ms(percentile(g.fullTTFT, 0.5)))/\(ms(percentile(g.fullTTFT, 0.9))) | \(ms(percentile(g.detectMs, 0.5))) |\n"
        }
        for g in groups.prefix(3) where !g.bySignal.isEmpty || !g.ttftByModel.isEmpty {
            md += "\n## Automatic signals · \(g.label)\n\n"
            if !g.bySignal.isEmpty {
                md += g.bySignal.sorted { $0.value > $1.value }.map { "- \($0.key): \($0.value)" }.joined(separator: "\n") + "\n"
            } else {
                md += "None.\n"
            }
            if !g.ttftByModel.isEmpty {
                md += "\nTime to first token by model:\n"
                md += g.ttftByModel.sorted { $0.key < $1.key }.map {
                    "- \($0.key): p50 \(ms(percentile($0.value, 0.5))), p90 \(ms(percentile($0.value, 0.9))) (n=\($0.value.count))"
                }.joined(separator: "\n") + "\n"
            }
        }
        return md
    }
}
