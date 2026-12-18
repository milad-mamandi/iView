import Foundation

/// Saved eval cases and runs in the data folder.
enum EvalStore {
    static var casesDir: URL { Store.dir("evals").appendingPathComponent("cases", isDirectory: true) }
    static var runsDir: URL { Store.dir("evals").appendingPathComponent("runs", isDirectory: true) }  // see RunReport

    static func all() -> [EvalCase] {
        try? FileManager.default.createDirectory(at: casesDir, withIntermediateDirectories: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: casesDir, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.compactMap { Store.load(EvalCase.self, from: $0) }.sorted { $0.createdAt < $1.createdAt }
    }

    static func save(_ c: EvalCase) {
        try? FileManager.default.createDirectory(at: casesDir, withIntermediateDirectories: true)
        Store.save(c, to: casesDir.appendingPathComponent("\(c.id.uuidString).json"))
    }

    /// Replaces every case of a suite with these (a re-import), returning how many were removed.
    @discardableResult
    static func replace(suite: String, with cases: [EvalCase]) -> Int {
        let existing = all()
        let old = existing.filter { $0.suite == suite }
        let previous = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var currentIDs: Set<UUID> = []
        for var c in cases {
            if let saved = previous[c.id], saved.detectionReview != nil, saved.utteranceText != c.utteranceText {
                // Preserve both the old reviewed text and its original evaluation identity.
                c.id = TranscriptImport.revisedCaseID(anchor: saved.id, text: c.utteranceText)
            }
            if let saved = previous[c.id], saved.utteranceText == c.utteranceText {
                c.detectionReview = c.detectionReview ?? saved.detectionReview
            }
            currentIDs.insert(c.id)
            save(c)
        }
        for var c in old where !currentIDs.contains(c.id) {
            if c.detectionReview != nil {
                // A revised import may no longer label this turn. Keep the reviewed snapshot.
                c.suite = "reviewed"
                save(c)
            } else {
                delete(c.id)
            }
        }
        return old.count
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
            let recorded = RecordedSession.load(s)
            guard recorded.hasTrace else { continue }
            for c in Replayer.detectionCases(recorded) where c.expected != nil && !known.contains(c.utterance.id) {
                save(.detection(c, shouldAnswer: c.expected!, record: s, note: c.labelReason ?? ""))
                known.insert(c.utterance.id)
                added += 1
            }
            for c in Replayer.answerCases(recorded, flaggedOnly: true) where !known.contains(c.answer.id) {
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

    /// Saving an explicit debrief label updates a promoted case in place.
    static func saveReviewedDetection(_ detection: Replayer.DetectionCase, shouldAnswer: Bool, record: SessionRecord) {
        var c = all().last {
            $0.kind == .detection && $0.sessionID == record.id && $0.sourceID == detection.utterance.id
                && $0.utteranceText == detection.utterance.text
        } ?? .detection(detection, shouldAnswer: shouldAnswer, record: record)
        c.detectionReview = .init(decision: shouldAnswer ? .answer : .noAnswer, reason: "Explicit debrief label")
        save(c)
    }

    /// Reviewed recorded-session turns, keyed by their source utterance. Later reviews win.
    static func reviewedTurns() -> [UUID: EvalCase] {
        Dictionary(all().filter { $0.kind == .detection && $0.detectionReview != nil }
            .compactMap { c in c.sourceID.map { ($0, c) } }, uniquingKeysWith: { _, newer in newer })
    }

    /// Pass/fail of each case the last time it ran, for showing what changed. Runs cover different
    /// suites and limits, so each case's result comes from the newest run that included it.
    /// Re-score a prior binary decision against the current reviewed expectation, so correcting
    /// a label never counts as a model fix or regression.
    static func lastRun(scoring cases: [EvalCase] = []) -> [UUID: Bool] {
        let runs = ((try? FileManager.default.contentsOfDirectory(at: runsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix("-eval") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        var last: [UUID: Bool] = [:]
        var seen: Set<UUID> = []
        let current = Dictionary(cases.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for run in runs {
            guard let data = try? Data(contentsOf: run.appendingPathComponent("results.json")),
                  let results = try? JSONDecoder().decode([Lossy<EvalRunner.Result>].self, from: data) else { continue }
            for r in results.compactMap(\.value) where seen.insert(r.caseID).inserted {
                if let c = current[r.caseID], c.kind == .detection,
                   c.expectedMode == nil, c.expectedQuestion == nil,
                   let expected = c.expectedAnswer {
                    if let answered = r.detectedAnswer { last[r.caseID] = answered == expected }
                } else {
                    last[r.caseID] = r.pass
                }
            }
        }
        return last
    }
}
