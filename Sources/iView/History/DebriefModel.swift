import Foundation

/// One row of the debrief timeline.
struct DebriefItem: Identifiable {
    enum Kind {
        case utterance(Utterance)
        case answer(CopilotAnswer)
        case flag(SessionFlag)
        /// Something the system did that matters for review: STT drops, silences, errors, notices.
        case system(TraceEvent)
    }

    var id: String
    var at: Date
    var kind: Kind
}

/// Latency and cost of one answer, from its traced model calls.
struct AnswerMetrics: Equatable {
    var detectMs: Int?
    var instantTTFTms: Int?
    var fullTTFTms: Int?
    var fullTotalMs: Int?
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadTokens = 0
    var models: [String] = []
}

/// Everything the debrief shows for a session: the saved record joined with its trace.
struct DebriefModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "Everything", flags = "Flags", problems = "Problems", questions = "Questions & answers"
        var id: String { rawValue }
    }

    let session: SessionRecord
    let timeline: TraceTimeline
    let items: [DebriefItem]
    let answers: [UUID: CopilotAnswer]

    init(session: SessionRecord, timeline: TraceTimeline) {
        self.session = session
        self.timeline = timeline
        var answers: [UUID: CopilotAnswer] = [:]
        for a in timeline.answers { answers[a.id] = a }
        for a in session.answers { answers[a.id] = a } // saved copy wins (has refinements, ledger…)
        self.answers = answers

        var items: [DebriefItem] = []
        let utterances = session.utterances.isEmpty ? timeline.utterances : session.utterances
        items += utterances.map { DebriefItem(id: "u-\($0.id)", at: $0.start, kind: .utterance($0)) }
        items += answers.values.map { DebriefItem(id: "a-\($0.id)", at: $0.createdAt, kind: .answer($0)) }
        items += session.flags.map { DebriefItem(id: "f-\($0.id)", at: $0.at, kind: .flag($0)) }
        for e in timeline.events where Self.isSystemEvent(e) {
            items.append(DebriefItem(id: "e-\(e.type)-\(e.ms)-\(items.count)", at: e.t, kind: .system(e)))
        }
        self.items = items.sorted { $0.at < $1.at }
    }

    static func isSystemEvent(_ e: TraceEvent) -> Bool {
        switch e.type {
        case TraceType.sttEngine: ["lost", "fallback", "error", "systemAudioFailed"].contains(e["state"]?.string ?? "")
        case TraceType.audioSilent: e["state"]?.string == "silent"
        case TraceType.detectError: true
        case TraceType.notice: e["kind"]?.string != "info"
        default: false
        }
    }

    var start: Date { timeline.start ?? session.startedAt }

    func offset(_ date: Date) -> String {
        let s = max(0, Int(date.timeIntervalSince(start)))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    func metrics(for answerID: UUID) -> AnswerMetrics {
        var m = AnswerMetrics()
        m.detectMs = timeline.detection(for: answerID)?["ms"]?.int
        for c in timeline.calls(for: answerID) {
            switch c.purpose {
            case "instant": m.instantTTFTms = c.ttftMs
            case "full", "refine":
                if m.fullTTFTms == nil { m.fullTTFTms = c.ttftMs; m.fullTotalMs = c.totalMs }
            default: break
            }
            m.inputTokens += c.inputTokens ?? 0
            m.outputTokens += c.outputTokens ?? 0
            m.cacheReadTokens += c.cacheReadTokens ?? 0
            if !m.models.contains(c.model) { m.models.append(c.model) }
        }
        return m
    }

    func flags(forAnswer id: UUID) -> [SessionFlag] { session.flags.filter { $0.answerID == id } }
    func flags(forUtterance id: UUID) -> [SessionFlag] { session.flags.filter { $0.utteranceID == id } }

    /// What auto-detect decided for an interviewer turn (skip, no question, answered…).
    func detection(forUtterance id: UUID) -> TraceEvent? {
        timeline.events.last { ($0.type == TraceType.detectSkip || $0.type == TraceType.detectResult) && $0["utterance"]?.uuid == id }
    }

    /// The interviewer's words just before an answer started (what was actually asked).
    func interviewerContext(before date: Date, maxTurns: Int = 2) -> [Utterance] {
        let utterances = session.utterances.isEmpty ? timeline.utterances : session.utterances
        return Array(utterances.filter { $0.speaker == .interviewer && $0.start <= date }.suffix(maxTurns))
    }

    func isProblem(_ item: DebriefItem) -> Bool {
        switch item.kind {
        case .flag, .system: return true
        case .answer(let a):
            return a.status == .failed || !flags(forAnswer: a.id).isEmpty || session.rating(for: a.id)?.good == false
        case .utterance(let u): return !flags(forUtterance: u.id).isEmpty
        }
    }

    func filtered(_ filter: Filter) -> [DebriefItem] {
        switch filter {
        case .all: items
        case .flags: items.filter { if case .flag = $0.kind { true } else { false } }
        case .problems: items.filter(isProblem)
        case .questions: items.filter {
            switch $0.kind {
            case .answer: true
            case .utterance(let u): u.speaker == .interviewer
            default: false
            }
        }
        }
    }

    /// When each audio file started, for seeking.
    var audioStarts: [Speaker: Date] {
        var out: [Speaker: Date] = [:]
        for e in timeline.events where e.type == TraceType.audioStart {
            if let s = e["speaker"]?.string.flatMap(Speaker.init(traceName:)),
               let d = e["start"]?.string.flatMap(Tracer.timestamp.date(from:)) { out[s] = d }
        }
        return out
    }

    /// Summary counts shown above the timeline.
    var summary: (manual: Int, auto: Int, answers: Int, medianTTFT: Int?) {
        let ttfts = answers.keys.compactMap { metrics(for: $0).instantTTFTms ?? metrics(for: $0).fullTTFTms }.sorted()
        return (session.flags.filter { !$0.isAuto }.count, session.flags.filter(\.isAuto).count, answers.count,
                ttfts.isEmpty ? nil : ttfts[ttfts.count / 2])
    }
}
