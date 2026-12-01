import Foundation

/// A session reconstructed from its trace: what was said, what the copilot did, and how long it took.
/// Used to recover interrupted sessions, to build the debrief timeline, and by replay.
struct TraceTimeline {
    let sessionID: UUID
    let events: [TraceEvent]
    let blob: (String) -> String?

    var start: Date? { events.first { $0.type == TraceType.sessionStart }?.t ?? events.first?.t }
    var end: Date? { events.last?.t }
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

    // MARK: Utterances

    /// Utterances rebuilt from final text and turn ends (turn ends are authoritative).
    var utterances: [Utterance] {
        var order: [UUID] = []
        var byID: [UUID: Utterance] = [:]
        for e in events where e.type == TraceType.sttFinal || e.type == TraceType.sttTurnEnd {
            guard let id = e["utterance"]?.uuid, let speaker = e["speaker"]?.string.flatMap(Speaker.init(traceName:)) else { continue }
            let text = e["text"]?.string ?? ""
            if e.type == TraceType.sttTurnEnd {
                let start = e["start"]?.string.flatMap(Tracer.timestamp.date(from:)) ?? byID[id]?.start ?? e.t
                let end = e["end"]?.string.flatMap(Tracer.timestamp.date(from:)) ?? e.t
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
                byID[id]?.verification = ok ? "✓ Consistent with your resume and earlier claims" : e["text"]?.string
            case TraceType.answerRefine:
                if let i = e["instruction"]?.string { byID[id]?.refinements.append(i) }
            case TraceType.llmDone where e["purpose"]?.string == "instant":
                if byID[id]?.instant.isEmpty == true { byID[id]?.instant = text(e["response"]) ?? "" }
            case TraceType.llmDone where e["purpose"]?.string == "full" || e["purpose"]?.string == "refine":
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
                let at = e["at"]?.string.flatMap(Tracer.timestamp.date(from:)) ?? e.t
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
            default: break
            }
        }
        return order.compactMap { byID[$0] }
    }

    func calls(for answerID: UUID) -> [Call] { calls.filter { $0.answerID == answerID } }

    /// The detection that led to an answer (if it was triggered by detection).
    func detection(for answerID: UUID) -> TraceEvent? {
        events.first { $0.type == TraceType.detectResult && $0["answer"]?.uuid == answerID }
    }

    /// Rebuilds a full session record (used when the app quit before saving one).
    func record(base: SessionRecord?) -> SessionRecord {
        let start = self.start ?? base?.startedAt ?? Date()
        let traced = utterances
        let tracedAnswers = answers.filter { !$0.full.isEmpty }
        var r = base ?? SessionRecord(startedAt: start, endedAt: start, profileID: nil, profileName: "No profile", role: "",
                                      company: "", language: "en", utterances: [], answers: [], ledger: [])
        r.id = sessionID
        if let p = startEvent {
            r.profileID = p["profileID"]?.uuid ?? r.profileID
            r.profileName = p["profileName"]?.string ?? r.profileName
            r.role = p["role"]?.string ?? r.role
            r.company = p["company"]?.string ?? r.company
            r.language = p["language"]?.string ?? r.language
            r.isMock = p["mock"]?.bool ?? r.isMock
            r.appVersion = p["version"]?.string ?? r.appVersion
            r.gitCommit = p["commit"]?.string ?? r.gitCommit
            r.settingsSnapshot = p["settings"]?.string ?? r.settingsSnapshot
            r.promptVersion = p["promptVersion"]?.string ?? r.promptVersion
        }
        // The trace is written continuously; the record only every few seconds.
        if traced.count >= r.utterances.count { r.utterances = traced }
        if tracedAnswers.count >= r.answers.count { r.answers = tracedAnswers }
        let manual = flags
        r.flags = manual + r.flags.filter { f in !manual.contains { $0.id == f.id } }
        r.endedAt = max(end ?? start, r.endedAt)
        return r
    }
}
