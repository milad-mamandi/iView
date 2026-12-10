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

/// Everything the debrief shows for a session (the record joined with its trace by `RecordedSession`).
struct DebriefModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "Everything", flags = "Flags", problems = "Problems", questions = "Questions & answers"
        var id: String { rawValue }
    }

    /// The session this debrief shows.
    let recorded: RecordedSession
    var session: SessionRecord { recorded.record }
    var timeline: TraceTimeline { recorded.timeline }
    let items: [DebriefItem]
    let answers: [UUID: CopilotAnswer]
    private let callsByAnswer: [UUID: [TraceTimeline.Call]]
    private let detectionByAnswer: [UUID: TraceEvent]
    private let detectionByUtterance: [UUID: TraceEvent]
    private let flagsByAnswer: [UUID: [SessionFlag]]
    private let flagsByUtterance: [UUID: [SessionFlag]]
    private let metricsByAnswer: [UUID: AnswerMetrics]
    private let cancelledReasonByAnswer: [UUID: String]
    /// Summary counts shown above the timeline.
    let summary: (manual: Int, auto: Int, answers: Int, medianTTFT: Int?)

    init(_ recorded: RecordedSession) {
        self.recorded = recorded
        answers = Dictionary(recorded.answers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var callsByAnswer: [UUID: [TraceTimeline.Call]] = [:]
        for c in recorded.timeline.calls {
            if let aid = c.answerID { callsByAnswer[aid, default: []].append(c) }
        }
        var detByAnswer: [UUID: TraceEvent] = [:]
        var detByUtterance: [UUID: TraceEvent] = [:]
        for e in recorded.timeline.events where Detection(event: e) != nil {
            if let aid = e["answer"]?.uuid, detByAnswer[aid] == nil { detByAnswer[aid] = e }
            if let uid = e["utterance"]?.uuid { detByUtterance[uid] = e }
        }
        var flagsByAnswer: [UUID: [SessionFlag]] = [:]
        var flagsByUtterance: [UUID: [SessionFlag]] = [:]
        for f in recorded.record.flags {
            if let aid = f.answerID { flagsByAnswer[aid, default: []].append(f) }
            if let uid = f.utteranceID { flagsByUtterance[uid, default: []].append(f) }
        }
        var metricsByAnswer: [UUID: AnswerMetrics] = [:]
        for id in answers.keys {
            metricsByAnswer[id] = Self.computeMetrics(for: id, detByAnswer: detByAnswer, callsByAnswer: callsByAnswer)
        }
        var cancelledReasonByAnswer: [UUID: String] = [:]
        for e in recorded.timeline.events where e.type == TraceType.answerCancelled {
            if let aid = e.answerID, let reason = e["reason"]?.string {
                cancelledReasonByAnswer[aid] = reason
            }
        }

        self.callsByAnswer = callsByAnswer
        self.detectionByAnswer = detByAnswer
        self.detectionByUtterance = detByUtterance
        self.flagsByAnswer = flagsByAnswer
        self.flagsByUtterance = flagsByUtterance
        self.metricsByAnswer = metricsByAnswer
        self.cancelledReasonByAnswer = cancelledReasonByAnswer

        let ttfts = answers.keys.compactMap { metricsByAnswer[$0]?.instantTTFTms ?? metricsByAnswer[$0]?.fullTTFTms }.sorted()
        self.summary = (recorded.record.flags.filter { !$0.isAuto }.count,
                        recorded.record.flags.filter(\.isAuto).count,
                        answers.count,
                        ttfts.isEmpty ? nil : ttfts[ttfts.count / 2])

        var items: [DebriefItem] = []
        items += recorded.utterances.map { DebriefItem(id: "u-\($0.id)", at: $0.start, kind: .utterance($0)) }
        items += recorded.answers.map { DebriefItem(id: "a-\($0.id)", at: $0.createdAt, kind: .answer($0)) }
        items += recorded.flags.map { DebriefItem(id: "f-\($0.id)", at: $0.at, kind: .flag($0)) }
        for e in recorded.timeline.events where Self.isSystemEvent(e) {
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

    func calls(for answerID: UUID) -> [TraceTimeline.Call] { callsByAnswer[answerID] ?? [] }

    func metrics(for answerID: UUID) -> AnswerMetrics {
        metricsByAnswer[answerID] ?? Self.computeMetrics(for: answerID, detByAnswer: detectionByAnswer, callsByAnswer: callsByAnswer)
    }

    private static func computeMetrics(for answerID: UUID, detByAnswer: [UUID: TraceEvent],
                                       callsByAnswer: [UUID: [TraceTimeline.Call]]) -> AnswerMetrics {
        var m = AnswerMetrics()
        m.detectMs = detByAnswer[answerID]?["ms"]?.int
        for c in callsByAnswer[answerID] ?? [] {
            switch c.purpose {
            case "instant": m.instantTTFTms = c.ttftMs
            case "full", "refine", "update":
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

    func flags(forAnswer id: UUID) -> [SessionFlag] { flagsByAnswer[id] ?? [] }
    func flags(forUtterance id: UUID) -> [SessionFlag] { flagsByUtterance[id] ?? [] }
    func cancelLabel(for answerID: UUID) -> String { cancelledReasonByAnswer[answerID] == "user" ? "stopped" : "replaced" }

    /// What auto-detect decided for an interviewer turn (skip, no question, answered…).
    func detection(forUtterance id: UUID) -> TraceEvent? {
        detectionByUtterance[id]
    }

    /// The interviewer's words just before an answer started (what was actually asked).
    func interviewerContext(before date: Date, maxTurns: Int = 2) -> [Utterance] {
        Array(recorded.utterances.filter { $0.speaker == .interviewer && $0.start <= date }.suffix(maxTurns))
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
               let d = e["start"]?.string.flatMap(Tracer.parseTimestamp) { out[s] = d }
        }
        return out
    }
}
