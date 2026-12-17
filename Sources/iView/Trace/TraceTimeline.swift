import Foundation

/// A session reconstructed from its trace: what was said, what the copilot did, and how long it took.
/// Used to recover interrupted sessions, to build the debrief timeline, and by replay.
struct TraceTimeline {
    let sessionID: UUID
    let events: [TraceEvent]
    let blob: (String) -> String?

    var start: Date? { events.first { $0.type == TraceType.sessionStart }?.t ?? events.first?.t }
    var end: Date? { events.last { $0.type == TraceType.sessionStop }?.t ?? events.last?.t }
    var stopped: Bool { events.contains { $0.type == TraceType.sessionStop } }
    var startEvent: TraceEvent? { events.first { $0.type == TraceType.sessionStart } }

    init(sessionID: UUID, events: [TraceEvent], blob: @escaping (String) -> String?) {
        self.sessionID = sessionID
        self.events = events
        self.blob = blob
    }

    /// Loads a saved session's trace from disk.
    static func load(_ sessionID: UUID) -> TraceTimeline {
        TraceTimeline(sessionID: sessionID, events: Tracer.read(sessionID), blob: { Tracer.blob(sessionID, $0) })
    }

    func text(_ value: TraceValue?) -> String? { value?.string.flatMap(blob) }

    func hasBlob(_ hash: String) -> Bool {
        let disk = Tracer.directory(for: sessionID).appendingPathComponent("blobs/\(hash).txt").path
        return FileManager.default.fileExists(atPath: disk) || blob(hash) != nil
    }

    /// Whole-session coaching and notes can be reused only if we can attribute the entire round.
    func hasSingleProfile(_ id: UUID) -> Bool {
        guard startEvent?["profileID"]?.uuid == id else { return false }
        return !events.contains { event in
            if event.type == TraceType.contextProfile { return event["profileID"]?.uuid != id }
            return event.type == TraceType.uiAction && event["action"]?.string == "profileChanged"
        }
    }

    /// Settings in effect when the session started.
    var settings: AppSettings? {
        guard let json = startEvent?["settings"]?.string, let data = json.data(using: .utf8) else { return nil }
        return try? Store.decoder.decode(AppSettings.self, from: data)
    }

    /// Place, time zone and weather as known at `date` (from `context.local` events).
    func localFacts(at date: Date) -> LocalFacts? {
        guard let e = events.last(where: { $0.type == TraceType.contextLocal && $0.t <= date }),
              let obj = e["facts"], let data = try? Store.encoder.encode(obj) else { return nil }
        return try? Store.decoder.decode(LocalFacts.self, from: data)
    }

    /// The active profile as it was when the session started.
    var profile: Profile? { decodeProfile(startEvent?["profile"]) }

    /// The profile answers were written for at `date`: the start profile, or the one the copilot
    /// switched to later (`context.profile`, after a switch or an edit mid-session).
    func profile(at date: Date) -> Profile? {
        guard let e = events.last(where: { $0.type == TraceType.contextProfile && $0.t <= date }) else { return profile }
        return decodeProfile(e["profile"])
    }

    private func decodeProfile(_ value: TraceValue?) -> Profile? {
        guard let json = text(value), let data = json.data(using: .utf8) else { return nil }
        return try? Store.decoder.decode(Profile.self, from: data)
    }

    /// Attached project contexts when the session started.
    var projects: [ProjectContext] { decodeProjects(startEvent?["projects"]) }

    /// The attached projects in effect at `date`: the start snapshot, or the latest `context.project` update.
    func projects(at date: Date) -> [ProjectContext] {
        guard let e = events.last(where: { $0.type == TraceType.contextProject && $0.t <= date }) else { return projects }
        return decodeProjects(e["projects"])
    }

    private func decodeProjects(_ value: TraceValue?) -> [ProjectContext] {
        guard let json = text(value), let data = json.data(using: .utf8),
              let decoded = try? Store.decoder.decode([Lossy<ProjectContext>].self, from: data) else { return [] }
        return decoded.compactMap(\.value)
    }

    func sessionDirective(at date: Date) -> String {
        events.last(where: { $0.type == TraceType.contextDirective && $0.t <= date })?["text"]?.string ?? ""
    }

    // MARK: Utterances

    /// Utterances rebuilt from final text and turn ends (turn ends are authoritative).
    var utterances: [Utterance] { utterances(asOf: .distantFuture) }

    /// The utterances as the live transcript held them at `date`: lines finished by then, and the
    /// finished words so far of a line still being spoken.
    func utterances(asOf date: Date) -> [Utterance] {
        var order: [UUID] = []
        var byID: [UUID: Utterance] = [:]
        for e in events where (e.type == TraceType.sttFinal || e.type == TraceType.sttTurnEnd) && e.t <= date {
            guard let id = e["utterance"]?.uuid, let speaker = e["speaker"]?.string.flatMap(Speaker.init(traceName:)) else { continue }
            let text = e["text"]?.string ?? ""
            if e.type == TraceType.sttTurnEnd {
                let start = e["start"]?.string.flatMap(Tracer.parseTimestamp) ?? byID[id]?.start ?? e.t
                let end = e["end"]?.string.flatMap(Tracer.parseTimestamp) ?? e.t
                if byID[id] == nil { order.append(id) }
                byID[id] = Utterance(id: id, speaker: speaker, text: text, start: start, end: end)
            } else if var u = byID[id] {
                u.text += (u.text.isEmpty ? "" : " ") + text
                u.end = e.t
                byID[id] = u
            } else {
                order.append(id)
                byID[id] = Utterance(id: id, speaker: speaker, text: text, start: e.t, end: e.t)
            }
        }
        return order.compactMap { byID[$0] }
    }

    // MARK: Answers

    /// Completed versions available when each answer's latest full plan was built.
    /// Event order disambiguates equal timestamps; an in-place plan rebuild excludes its own draft.
    func completedAnswersAtPlan() -> [UUID: [CopilotAnswer]] {
        var snapshots: [UUID: [CopilotAnswer]] = [:]
        var started: [UUID: CopilotAnswer] = [:]
        var completed: [CopilotAnswer] = []
        for event in events {
            guard let id = event.answerID else { continue }
            switch event.type {
            case TraceType.answerStart:
                snapshots[id] = completed
                var answer = CopilotAnswer(kind: event["kind"]?.string.flatMap(CopilotAnswer.Kind.init(rawValue:)) ?? .answer,
                                           question: event["question"]?.string ?? "",
                                           mode: event["mode"]?.string.flatMap(InterviewMode.init(rawValue:)) ?? .general)
                answer.id = id
                answer.createdAt = event.t
                started[id] = answer
            case TraceType.answerUpdate:
                if event["planRebuilt"]?.bool == true || event["splitTurn"]?.bool == true {
                    snapshots[id] = completed.filter { $0.id != id }
                }
                if let question = event["question"]?.string { started[id]?.question = question }
            case TraceType.answerDone:
                guard var answer = started[id], let full = text(event["full"]) else { continue }
                answer.full = full
                answer.status = .done
                if let index = completed.firstIndex(where: { $0.id == id }) {
                    completed[index] = answer
                } else {
                    completed.append(answer)
                }
            default: break
            }
        }
        return snapshots
    }

    /// Answers rebuilt from their lifecycle events (text comes from blobs).
    var answers: [CopilotAnswer] {
        var order: [UUID] = []
        var byID: [UUID: CopilotAnswer] = [:]
        for e in events {
            guard let id = e.answerID else { continue }
            switch e.type {
            case TraceType.answerStart:
                var a = CopilotAnswer(kind: e["kind"]?.string.flatMap(CopilotAnswer.Kind.init(rawValue:)) ?? .answer,
                                      question: e["question"]?.string ?? "",
                                      mode: InterviewMode(rawValue: e["mode"]?.string ?? "") ?? .general)
                a.id = id
                a.createdAt = e.t
                a.screenshotCount = e["screenshots"]?.int ?? 0
                a.tier = e["tier"]?.string.flatMap(AnswerTier.init(rawValue:))
                a.model = e["model"]?.string
                a.walkthroughProject = e["walkthroughProject"]?.string
                order.append(id)
                byID[id] = a
            case TraceType.answerDone:
                guard var a = byID[id] else { continue }
                a.full = text(e["full"]) ?? a.full
                a.instant = text(e["instant"]) ?? a.instant
                a.status = .done
                byID[id] = a
            case TraceType.answerCancelled:
                guard var a = byID[id] else { continue }
                if let full = text(e["full"]) { a.full = full }
                a.status = .cancelled
                byID[id] = a
            case TraceType.answerFailed:
                byID[id]?.status = .failed
                byID[id]?.error = e["error"]?.string
            case TraceType.answerVerify:
                let ok = e["ok"]?.bool ?? false
                byID[id]?.verification = ok ? CopilotAnswer.consistent : e["text"]?.string
            case TraceType.answerUpdate:
                byID[id]?.verification = nil
                // An early answer rewritten for the question as the interviewer finished it.
                if let q = e["question"]?.string { byID[id]?.question = q }
                if let mode = e["mode"]?.string.flatMap(InterviewMode.init(rawValue:)) { byID[id]?.mode = mode }
                if let tier = e["tier"]?.string.flatMap(AnswerTier.init(rawValue:)) { byID[id]?.tier = tier }
                if let model = e["model"]?.string { byID[id]?.model = model }
            case TraceType.answerRefine:
                byID[id]?.verification = nil
                if let i = e["instruction"]?.string { byID[id]?.refinements.append(i) }
            case TraceType.llmDone where e["purpose"]?.string == "instant":
                if byID[id]?.instant.isEmpty == true { byID[id]?.instant = text(e["response"]) ?? "" }
            case TraceType.llmDone where ["full", "refine", "update"].contains(e["purpose"]?.string ?? ""):
                // Covers a crash between the model finishing and answer.done.
                if let r = text(e["response"]), byID[id]?.full.isEmpty == true { byID[id]?.full = r }
            default: break
            }
        }
        return order.compactMap { byID[$0] }
    }

    // MARK: Flags

    /// Flags raised during the session (manual ones, with later category/note edits applied).
    var flags: [SessionFlag] {
        var order: [UUID] = []
        var byID: [UUID: SessionFlag] = [:]
        for e in events {
            if e.type == TraceType.flag, let id = e["flag"]?.uuid {
                let at = e["at"]?.string.flatMap(Tracer.parseTimestamp) ?? e.t
                byID[id] = SessionFlag(id: id, at: at, source: SessionFlag.Source(rawValue: e["source"]?.string ?? "") ?? .hotkey,
                                       category: e["category"]?.string.flatMap(SessionFlag.Category.init(rawValue:)),
                                       signal: e["signal"]?.string, note: e["note"]?.string ?? "",
                                       answerID: e["answer"]?.uuid, utteranceID: e["utterance"]?.uuid)
                order.append(id)
            } else if e.type == TraceType.flagUpdate, let id = e["flag"]?.uuid {
                if let c = e["category"]?.string { byID[id]?.category = SessionFlag.Category(rawValue: c) }
                if let n = e["note"]?.string { byID[id]?.note = n }
                if e["deleted"]?.bool == true { byID[id] = nil }
            }
        }
        return order.compactMap { byID[$0] }
    }

    // MARK: Model calls

    struct Call: Identifiable {
        var id: String
        var answerID: UUID?
        var purpose: String
        var role: String
        var provider: String
        var model: String
        var started: Date
        var effort: String
        var systemHash: String?
        var messagesHash: String?
        var responseHash: String?
        var ttftMs: Int?
        var totalMs: Int?
        var inputTokens: Int?
        var outputTokens: Int?
        var cacheReadTokens: Int?
        var stopReason: String?
        var error: String?
        var cancelled = false
    }

    var calls: [Call] {
        var order: [String] = []
        var byID: [String: Call] = [:]
        for e in events {
            guard let id = e["call"]?.string else { continue }
            switch e.type {
            case TraceType.llmCall:
                byID[id] = Call(id: id, answerID: e.answerID, purpose: e["purpose"]?.string ?? "other", role: e["role"]?.string ?? "",
                                provider: e["provider"]?.string ?? "", model: e["model"]?.string ?? "", started: e.t,
                                effort: e["effort"]?.string ?? "", systemHash: e["system"]?.string, messagesHash: e["messages"]?.string)
                order.append(id)
            case TraceType.llmFirst:
                byID[id]?.ttftMs = e["ttftMs"]?.int
            case TraceType.llmDone, TraceType.llmError, TraceType.llmCancelled:
                let ttft = e["ttftMs"]?.int ?? byID[id]?.ttftMs
                byID[id]?.ttftMs = ttft
                byID[id]?.totalMs = e["totalMs"]?.int
                byID[id]?.inputTokens = e["inputTokens"]?.int
                byID[id]?.outputTokens = e["outputTokens"]?.int
                byID[id]?.cacheReadTokens = e["cacheReadTokens"]?.int
                byID[id]?.stopReason = e["stopReason"]?.string
                byID[id]?.responseHash = e["response"]?.string
                byID[id]?.error = e["error"]?.string
                byID[id]?.cancelled = e.type == TraceType.llmCancelled
            case TraceType.llmCost:
                guard var c = byID[id] else { break }
                c.inputTokens = c.inputTokens ?? e["inputTokens"]?.int
                c.outputTokens = c.outputTokens ?? e["outputTokens"]?.int
                c.cacheReadTokens = c.cacheReadTokens ?? e["cacheReadTokens"]?.int
                byID[id] = c
            default: break
            }
        }
        return order.compactMap { byID[$0] }
    }

    func calls(for answerID: UUID) -> [Call] { calls.filter { $0.answerID == answerID } }

    /// The detection that led to an answer (if it was triggered by detection, a fallback included).
    func detection(for answerID: UUID) -> TraceEvent? {
        events.first { $0["answer"]?.uuid == answerID && Detection(event: $0) != nil }
    }

    /// The last decision recorded for an interviewer turn. `turnEndOnly` leaves out Answer now presses
    /// and the early checks made while the turn was still going.
    func detection(forUtterance id: UUID, turnEndOnly: Bool = false) -> TraceEvent? {
        events.last { e in
            e["utterance"]?.uuid == id && Detection(event: e) != nil && !(turnEndOnly && DetectionTrigger(event: e) != .turnEnd)
        }
    }

    /// The answer started early for an interviewer turn, before the turn ended.
    func earlyAnswer(forTurn id: UUID) -> UUID? {
        events.lazy.compactMap { e -> UUID? in
            guard e.type == TraceType.detectResult,
                  DetectionTrigger(event: e) == .earlyCheck,
                  e["utterance"]?.uuid == id else { return nil }
            return e["answer"]?.uuid
        }.first
    }

    /// An early answer's rewrite for the question as the interviewer finished it (`answer.update`):
    /// the question it was first written for, the draft it replaced, and the finished question.
    struct AnswerUpdate: Equatable {
        var askedFirst: String
        var draft: String
        var question: String
        var fromInstant = false
    }

    func answerUpdate(of answerID: UUID) -> AnswerUpdate? {
        guard let e = events.last(where: { $0.type == TraceType.answerUpdate && $0.answerID == answerID }),
              let start = events.first(where: { $0.type == TraceType.answerStart && $0.answerID == answerID }) else { return nil }
        return AnswerUpdate(askedFirst: start["question"]?.string ?? "", draft: text(e["previous"]) ?? "",
                            question: e["question"]?.string ?? "", fromInstant: e["fromInstant"]?.bool ?? false)
    }

    func firstRefinePrevious(of answerID: UUID) -> String? {
        guard let e = events.first(where: { $0.type == TraceType.answerRefine && $0.answerID == answerID }) else { return nil }
        return text(e["previous"])
    }
}
