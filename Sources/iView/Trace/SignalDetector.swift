import Foundation

/// Finds likely problems in a session's trace and turns them into automatic flags, so you don't
/// have to catch everything with the hotkey. Each rule has a stable `signal` name for filtering
/// and for aggregating across sessions.
enum SignalDetector {
    struct Thresholds {
        var instantTTFTms = 2_000
        var fullTTFTms = 4_000
        /// For heavier answers (coding, system design, SQL, product, screenshots), which run at higher effort.
        var heavyTTFTms = 4_000
        var detectMs = 2_500
        var answerNowWindow: TimeInterval = 20
        var supersededWithin: TimeInterval = 5
        var unansweredWindow: TimeInterval = 30
        var unansweredScore = 0.6
        var silentSeconds: TimeInterval = 45
        var silentOtherTurns = 2
        var scriptCoverage = 0.2
        var scriptPoints = 3
        var spokeSeconds: TimeInterval = 20
        var dedupeWindow: TimeInterval = 15

        init() {}

        /// The user-adjustable part comes from settings; the rest keeps its defaults.
        init(_ s: AutoFlagSettings) {
            instantTTFTms = Int(s.slowFirstLineSeconds * 1000)
            fullTTFTms = Int(s.slowAnswerSeconds * 1000)
            heavyTTFTms = Int(s.slowHeavyAnswerSeconds * 1000)
            silentSeconds = s.silentChannelSeconds
            silentOtherTurns = s.silentChannelOtherTurns
        }
    }

    /// Every signal name with what it means (shown in the debrief and in docs).
    static let descriptions: [String: String] = [
        "answerNowAfterSkip": "You pressed Answer now right after auto-detect decided not to answer.",
        "answerNowNoDetection": "You pressed Answer now and auto-detect hadn't run for this question.",
        "answerNowAfterAuto": "You pressed Answer now even though an automatic answer had just started (it probably answered the wrong question).",
        "unansweredQuestion": "The interviewer asked what looks like a question and no answer followed.",
        "supersededQuickly": "An automatic answer was replaced within seconds (probably triggered before the question was finished).",
        "slowDetection": "Detecting the question took too long.",
        "slowInstant": "The first line took too long to appear.",
        "slowAnswer": "The full answer took too long to start.",
        "refined": "You asked for the answer to be rewritten.",
        "answerFailed": "The answer failed with an error.",
        "detectFailed": "Question detection failed with an error.",
        "verifierContradiction": "The verifier found a contradiction with your resume or earlier claims.",
        "scriptUnused": "You spoke at length but covered little of the suggested script.",
        "sttLost": "The speech-to-text connection dropped.",
        "sttFallback": "Speech-to-text fell back to the on-device engine.",
        "systemAudioFailed": "The interviewer's audio couldn't be captured.",
        "silentChannel": "One audio channel was silent for minutes while the other side kept talking.",
        "deadChannel": "One audio channel never picked up any sound during the session.",
    ]

    /// Uses the thresholds from the session's own settings unless `thresholds` is given.
    static func flags(in tl: TraceTimeline, thresholds: Thresholds? = nil) -> [SessionFlag] {
        let th = thresholds ?? Thresholds(tl.settings?.autoFlags ?? AutoFlagSettings())
        let events = tl.events
        guard !events.isEmpty else { return [] }
        let autoAnswer = tl.settings?.autoAnswer ?? true
        let utterances = tl.utterances
        let calls = tl.calls
        let answerStarts = events.filter { $0.type == TraceType.answerStart }
        var out: [SessionFlag] = []

        func add(_ signal: String, _ category: SessionFlag.Category, at: Date, answer: UUID? = nil, utterance: UUID? = nil, note: String? = nil) {
            if out.contains(where: { $0.signal == signal && abs($0.at.timeIntervalSince(at)) < th.dedupeWindow
                && ($0.answerID == answer || answer == nil || $0.answerID == nil) }) { return }
            out.append(SessionFlag(at: at, source: .auto, category: category, signal: signal,
                                   note: note ?? descriptions[signal] ?? "", answerID: answer, utteranceID: utterance))
        }

        func answerTriggered(after t: Date) -> UUID? {
            answerStarts.first { $0.t >= t && $0.t.timeIntervalSince(t) < 10 && $0["trigger"]?.string == "answerNow" }?.answerID
        }

        // 1. Answer-now presses: the clearest sign auto-detection missed or misread a question.
        for e in events where e.type == TraceType.uiAction && e["action"]?.string == "answerNow" {
            // The latest automatic decision just before the press (errors aside: a failed model isn't a judgement).
            let recent: (event: TraceEvent, decision: Detection)? = events.lazy.reversed().compactMap { d in
                guard d.type != TraceType.detectError, d.t <= e.t, e.t.timeIntervalSince(d.t) <= th.answerNowWindow,
                      d["force"]?.bool != true, let decision = Detection(event: d) else { return nil }
                return (d, decision)
            }.first
            let recentError = events.lazy.reversed().first { d in
                d.type == TraceType.detectError && d.t <= e.t && e.t.timeIntervalSince(d.t) <= th.answerNowWindow
            }
            let answer = answerTriggered(after: e.t)
            let utterance = recent?.event["utterance"]?.uuid
            guard autoAnswer else { continue }
            if let recentError, recentError.t > (recent?.event.t ?? .distantPast) {
                continue
            }
            switch recent?.decision {
            case .skipped(.emptyTranscript)?, nil:
                add("answerNowNoDetection", .missedQuestion, at: e.t, answer: answer)
            case .skipped(let reason)?:
                add("answerNowAfterSkip", .missedQuestion, at: e.t, answer: answer, utterance: utterance,
                    note: "You pressed Answer now right after auto-detect skipped the turn (\(reason.rawValue)).")
            case .noQuestion?, .repeatQuestion?:
                add("answerNowAfterSkip", .missedQuestion, at: e.t, answer: answer, utterance: utterance,
                    note: "You pressed Answer now right after auto-detect said: \(recent?.decision.text ?? "").")
            case .answered?:
                add("answerNowAfterAuto", .wrongQuestion, at: e.t, answer: recent?.event["answer"]?.uuid)
            case .fallback?, .failed?, .unknown?:
                add("answerNowNoDetection", .missedQuestion, at: e.t, answer: answer)
            }
        }

        // 2. Interviewer questions that got no answer at all.
        let language = tl.settings?.language ?? "en"
        if autoAnswer {
            for e in events where e.type == TraceType.sttTurnEnd && e["speaker"]?.string == "interviewer" && e["manual"]?.bool != true {
                let text = e["text"]?.string ?? ""
                guard QuestionDetector.prefilter(text, language: language) == nil else { continue }
                guard QuestionDetector.heuristicScore(text) >= th.unansweredScore,
                      QuestionDetector.likelyMissedPrompt(text, language: language) else { continue }
                // An answer started early, while the question was still being asked, counts too.
                let asked = e["start"]?.string.flatMap(Tracer.parseTimestamp) ?? e.t
                let from = min(asked, e.t.addingTimeInterval(-2))
                let answered = answerStarts.contains { $0.t >= from && $0.t.timeIntervalSince(e.t) <= th.unansweredWindow }
                    || events.contains {
                        $0.type == TraceType.detectResult && $0["utterance"]?.uuid == e["utterance"]?.uuid
                            && $0["answer"]?.uuid != nil && $0.t >= from && $0.t.timeIntervalSince(e.t) <= th.unansweredWindow
                            && ($0["splitTurnUpdate"]?.bool == true || EarlyOutcome.recorded(in: $0)?.outcome == .updated)
                    }
                if !answered {
                    add("unansweredQuestion", .missedQuestion, at: e.t, utterance: e["utterance"]?.uuid,
                        note: "No answer followed: “\(text.prefix(120))”")
                }
            }
        }

        // 3. Automatic answers replaced within seconds.
        for e in events where e.type == TraceType.answerCancelled {
            guard let id = e.answerID, let start = answerStarts.first(where: { $0.answerID == id }),
                  start["trigger"]?.string.flatMap(AnswerTrigger.init(rawValue:))?.isAutomatic == true,
                  e["supersededBy"]?.uuid != nil,
                  e.t.timeIntervalSince(start.t) < th.supersededWithin else { continue }
            add("supersededQuickly", .wrongQuestion, at: start.t, answer: id)
        }

        // 4. Latency.
        for e in events {
            guard case .answered? = Detection(event: e) else { continue }
            if let ms = e["ms"]?.int, ms > th.detectMs {
                add("slowDetection", .tooSlow, at: e.t, answer: e["answer"]?.uuid, note: "Detecting the question took \(ms) ms.")
            }
        }
        for c in calls {
            guard let ttft = c.ttftMs, !c.cancelled, c.error == nil else { continue }
            if c.purpose == "instant", ttft > th.instantTTFTms {
                add("slowInstant", .tooSlow, at: c.started, answer: c.answerID, note: "First line took \(ttft) ms (\(c.model)).")
            } else if c.purpose == "full" {
                let limit = c.effort == "low" ? th.fullTTFTms : th.heavyTTFTms
                if ttft > limit {
                    add("slowAnswer", .tooSlow, at: c.started, answer: c.answerID, note: "The answer took \(ttft) ms to start (\(c.model)).")
                }
            }
        }

        // 5. Answer quality signals.
        for e in events {
            switch e.type {
            case TraceType.answerRefine:
                add("refined", .weakAnswer, at: e.t, answer: e.answerID, note: "You asked to rewrite it: “\(e["instruction"]?.string ?? "")”")
            case TraceType.answerFailed:
                add("answerFailed", .other, at: e.t, answer: e.answerID, note: "Answer failed: \(e["error"]?.string ?? "unknown error")")
            case TraceType.detectError:
                add("detectFailed", .other, at: e.t, answer: e["answer"]?.uuid, note: "Detection failed: \(e["error"]?.string ?? "unknown error")")
            case TraceType.answerVerify where e["ok"]?.bool == false:
                add("verifierContradiction", .wrongFacts, at: e.t, answer: e.answerID, note: e["text"]?.string)
            default: break
            }
        }

        // 6. Scripts you didn't follow while talking at length.
        for e in events where e.type == TraceType.teleprompter {
            guard let id = e.answerID, let start = answerStarts.first(where: { $0.answerID == id }),
                  (start["kind"]?.string ?? "answer") == "answer",
                  let total = e["total"]?.int, total >= th.scriptPoints else { continue }
            let referenced = Double(e["referenced"]?.int ?? e["covered"]?.int ?? 0) / Double(total)
            let spoke = utterances.filter { $0.speaker == .me && $0.start >= start.t && $0.start <= e.t }
                .reduce(0) { $0 + max(0, $1.end.timeIntervalSince($1.start)) }
            if referenced < th.scriptCoverage, spoke >= th.spokeSeconds {
                add("scriptUnused", .weakAnswer, at: start.t, answer: id,
                    note: "You spoke for \(Int(spoke)) s but matched \(Int(referenced * 100))% of the script points.")
            }
        }

        // 7. Speech-to-text and audio problems.
        for e in events where e.type == TraceType.sttEngine {
            switch e["state"]?.string {
            case "lost": add("sttLost", .transcriptError, at: e.t, note: "Speech-to-text dropped: \(e["error"]?.string ?? "")")
            case "fallback": add("sttFallback", .transcriptError, at: e.t)
            case "systemAudioFailed": add("systemAudioFailed", .transcriptError, at: e.t, note: e["error"]?.string)
            default: break
            }
        }
        for e in events where e.type == TraceType.audioSilent && e["state"]?.string == "silent" {
            guard let name = e["speaker"]?.string, let speaker = Speaker(traceName: name) else { continue }
            let since = e["since"]?.string.flatMap(Tracer.parseTimestamp) ?? e.t
            let recovery = events.first { $0.type == TraceType.audioSilent && $0["state"]?.string == "resumed"
                && $0["speaker"]?.string == name && $0.t > e.t }?.t
            let resumed = recovery ?? tl.end ?? e.t
            let seconds = resumed.timeIntervalSince(since)
            let otherTurns = utterances.filter { $0.speaker != speaker && $0.start >= since && $0.start <= resumed }.count
            if e["neverHeard"]?.bool == true {
                guard recovery == nil, otherTurns >= max(1, th.silentOtherTurns) else { continue }
                add("deadChannel", .transcriptError, at: since,
                    note: "No \(speaker == .me ? "microphone" : "interviewer") audio at all this session. Check the input device, or the call app's output device.")
            } else {
                // A channel that has worked normally can be quiet while the candidate explains
                // an answer across several STT turns. Still flag prolonged silence.
                let interviewerPreviouslyHeard = speaker == .interviewer &&
                    utterances.contains { $0.speaker == speaker && $0.start < since }
                let secondsRequired = interviewerPreviouslyHeard ? max(120, th.silentSeconds * 2) : th.silentSeconds
                let turnsRequired = interviewerPreviouslyHeard && th.silentOtherTurns > 0
                    ? max(3, th.silentOtherTurns) : th.silentOtherTurns
                guard seconds >= secondsRequired, otherTurns >= turnsRequired else { continue }
                let label = seconds < 60 ? "\(Int(seconds.rounded())) s" : "\(Int(seconds / 60)) min"
                add("silentChannel", .transcriptError, at: since,
                    note: "No \(speaker == .me ? "microphone" : "interviewer") audio for \(label) while the other side took \(otherTurns) turns.")
            }
        }

        return out.sorted { $0.at < $1.at }
    }
}
