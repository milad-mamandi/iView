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
            if tl.events.isEmpty {
                if sessions.session(id) == nil,
                   let attrs = try? FileManager.default.attributesOfItem(atPath: Tracer.directory(for: id).path),
                   let date = (attrs[.modificationDate] as? Date) ?? (attrs[.creationDate] as? Date),
                   Date().timeIntervalSince(date) > 300 {
                    Tracer.delete(id)
                }
                continue
            }
            let stop = tl.events.last { $0.type == TraceType.sessionStop }
            if stop?["reason"]?.string == "startFailed" {
                sessions.delete(id)
                continue
            }
            if sessions.session(id) == nil, tl.startEvent == nil {
                continue
            }
            handled.insert(id)
            var r = RecordedSession(record: sessions.session(id), timeline: tl).record
            r.endReason = stop?["reason"]?.string == "completed" ? .completed : .interrupted
            r.hasAudio = [Speaker.me, .interviewer].contains {
                FileManager.default.fileExists(atPath: SessionAudioRecorder.url(sessionID: id, speaker: $0).path)
            }
            if !tl.answers.isEmpty {
                r.ledger = LedgerBuilder.ledger(before: .distantFuture, answers: r.answers.filter { $0.status == .done },
                                               profile: tl.profile(at: r.endedAt))
            }
            r.addSignals(from: tl)
            if stop == nil {
                let t = Tracer(sessionID: id, start: tl.start ?? r.startedAt)
                t.log(TraceType.sessionStop, at: max(r.endedAt, tl.end ?? r.endedAt), ["reason": "interrupted", "recovered": true])
                t.close()
            }
            sessions.save(r)
            recovered += 1
            Log.warning(.session, "Recovered session \(id): \(r.utterances.count) utterances, \(r.answers.count) answers")
        }
        // A record still marked as running with no trace left to finish it.
        for s in sessions.sessions where s.inProgress && s.id != current && !handled.contains(s.id) {
            sessions.update(s.id) { $0.endReason = .interrupted }
            recovered += 1
        }
        return recovered
    }
}
