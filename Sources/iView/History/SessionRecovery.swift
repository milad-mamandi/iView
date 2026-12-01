import Foundation

/// Finishes sessions that never got a clean Stop (crash, force quit, power loss).
/// The trace is written continuously, so the session is rebuilt from it.
@MainActor
enum SessionRecovery {
    /// Returns how many sessions were recovered.
    @discardableResult
    static func run(sessions: SessionStore, skipping current: UUID? = nil) -> Int {
        var recovered = 0
        var handled = Set<UUID>()
        // Only sessions without a finished record can be unfinished; don't parse every trace ever recorded.
        let finished = Set(sessions.sessions.filter { !$0.inProgress }.map(\.id))
        for id in Tracer.allSessionIDs() where id != current && !finished.contains(id) {
            let tl = TraceTimeline.load(id)
            guard !tl.events.isEmpty, !tl.stopped else { continue }
            handled.insert(id)
            var r = tl.record(base: sessions.session(id))
            r.endReason = .interrupted
            r.flags += SignalDetector.flags(in: tl).filter { auto in !r.flags.contains { $0.signal == auto.signal && $0.at == auto.at } }
            let t = Tracer(sessionID: id, start: tl.start ?? r.startedAt)
            t.log(TraceType.sessionStop, at: max(r.endedAt, tl.end ?? r.endedAt), ["reason": "interrupted", "recovered": true])
            t.close()
            sessions.save(r)
            recovered += 1
            Log.warning(.session, "Recovered interrupted session \(id): \(r.utterances.count) utterances, \(r.answers.count) answers")
        }
        // A record still marked as running with no trace left to finish it.
        for s in sessions.sessions where s.inProgress && s.id != current && !handled.contains(s.id) {
            sessions.update(s.id) { $0.endReason = .interrupted }
            recovered += 1
        }
        return recovered
    }
}
