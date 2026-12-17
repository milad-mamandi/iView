import Foundation

/// A past interview session as one thing: its saved record joined with its trace, by one rule.
/// The debrief, Copilot QA, replay, evals, MCP, the CLI and crash recovery all read sessions through it.
///
/// The rule:
/// - **Utterances and answers** come from the trace when it has them. It is written continuously,
///   survives a crash and keeps millisecond times; the record is autosaved every few seconds and keeps
///   whole seconds. Answers only the record has are kept, and an answer's tier and model fill in from
///   the record when an older trace lacks them.
/// - **A finished record is authoritative for everything else**: profile, settings, flags (review adds
///   and deletes them in the record), ratings, notes, report and QA.
/// - **An unfinished record** (still running, or a crash) takes its metadata from the trace's
///   `session.start` and adds the trace's manual flags to its own.
struct RecordedSession {
    let timeline: TraceTimeline
    /// The merged record. Its `answers` are those with text, as a saved record keeps them.
    let record: SessionRecord
    let utterances: [Utterance]
    /// Every answer, including ones cut off or failed before any text.
    let answers: [CopilotAnswer]
    private let hasTracedUtterances: Bool
    var flags: [SessionFlag] { record.flags }
    var id: UUID { record.id }
    var hasTrace: Bool { !timeline.events.isEmpty }

    init(record base: SessionRecord?, timeline tl: TraceTimeline) {
        timeline = tl
        let start = tl.start ?? base?.startedAt ?? Date()
        let finished = base.map { !$0.inProgress } ?? false
        var r = base ?? SessionRecord(startedAt: start, endedAt: start, profileID: nil, profileName: "No profile", role: "",
                                      company: "", language: "en", utterances: [], answers: [], ledger: [])
        r.id = tl.sessionID
        if !finished, let p = tl.startEvent {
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
        let tracedUtterances = tl.utterances
        hasTracedUtterances = !tracedUtterances.isEmpty
        utterances = tracedUtterances.isEmpty ? r.utterances : tracedUtterances
        answers = Self.merge(traced: tl.answers, saved: r.answers)
        if !finished {
            let manual = tl.flags
            r.flags = manual + r.flags.filter { f in !manual.contains { $0.id == f.id } }
        }
        r.utterances = utterances
        r.answers = answers.filter { !$0.full.isEmpty }
        if !finished {
            r.endedAt = max(tl.end ?? start, r.endedAt)
        }
        record = r
    }

    /// Readers that need only speech can use the same merge rule without loading answer blobs.
    static func utterances(in timeline: TraceTimeline, fallback: [Utterance]) -> [Utterance] {
        let traced = timeline.utterances
        return traced.isEmpty ? fallback : traced
    }

    /// Loads a saved session's trace and joins the two.
    static func load(_ record: SessionRecord) -> RecordedSession {
        RecordedSession(record: record, timeline: .load(record.id))
    }

    private static func merge(traced: [CopilotAnswer], saved: [CopilotAnswer]) -> [CopilotAnswer] {
        let savedByID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out = traced.map { a in
            var a = a
            if let s = savedByID[a.id] {
                if a.full.isEmpty { a.full = s.full }
                if a.instant.isEmpty { a.instant = s.instant }
                if a.status == .thinking || a.status == .streaming { a.status = s.status }
                a.error = a.error ?? s.error
                a.verification = a.verification ?? s.verification
                if a.refinements.isEmpty { a.refinements = s.refinements }
                a.screenWasRegion = a.screenWasRegion || s.screenWasRegion
                a.tier = a.tier ?? s.tier
                a.model = a.model ?? s.model
                a.walkthroughProject = a.walkthroughProject ?? s.walkthroughProject
            }
            return a
        }
        let tracedIDs = Set(traced.map(\.id))
        out += saved.filter { !tracedIDs.contains($0.id) }
        return out.sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: The session at a moment

    /// Settings in effect when the session started.
    var settings: AppSettings? {
        timeline.settings ?? (try? Store.decoder.decode(AppSettings.self, from: Data(record.settingsSnapshot.utf8)))
    }

    /// The profile answers were written for at `date`.
    func profile(at date: Date) -> Profile? { timeline.profile(at: date) }

    /// Attached project contexts in effect at `date`.
    func projects(at date: Date) -> [ProjectContext] { timeline.projects(at: date) }

    func localFacts(at date: Date) -> LocalFacts? { timeline.localFacts(at: date) }

    func rating(for answerID: UUID) -> AnswerRating? { record.rating(for: answerID) }

    /// The conversation as the live copilot saw it at `date` (see `TraceTimeline.utterances(asOf:)`);
    /// without a trace, the record's lines that had started by then.
    func utterances(asOf date: Date) -> [Utterance] {
        hasTrace && hasTracedUtterances ? timeline.utterances(asOf: date) : utterances.filter { $0.start <= date }
    }

    /// The detection that led to an answer.
    func detection(for answerID: UUID) -> TraceEvent? { timeline.detection(for: answerID) }

    /// The last decision recorded for an interviewer turn; `turnEndOnly` leaves out Answer now presses
    /// and early checks.
    func detection(forUtterance id: UUID, turnEndOnly: Bool = false) -> TraceEvent? {
        timeline.detection(forUtterance: id, turnEndOnly: turnEndOnly)
    }
}
