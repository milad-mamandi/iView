import Testing
import Foundation
@testable import iView

struct TranscriptImportTests {
    typealias W = TranscriptImport.Word

    /// Words for one speaker, a word every 0.3 s from `at`.
    func say(_ speaker: String, _ text: String, at start: Double) -> [W] {
        text.split(separator: " ").enumerated().map { i, w in
            W(text: String(w), start: start + Double(i) * 0.3, end: start + Double(i) * 0.3 + 0.25, speaker: speaker)
        }
    }

    let answer = "Sure, I led the payments team at Acme for three years and we rebuilt the ledger service in Go."

    @Test func readsTheTranscriptFormatsSeenSoFar() throws {
        let scribe = #"{"words":[{"text":"Hi","start":0.5,"end":0.7,"type":"word","speaker_id":"speaker_0"},{"text":" ","start":0.7,"end":0.8,"type":"spacing","speaker_id":"speaker_0"},{"text":"there.","start":0.8,"end":1.0,"type":"word","speaker_id":"speaker_1"}]}"#
        let numbered = #"{"words":[{"word":"Hi","start":0.5,"end":0.7,"speaker":0},{"word":"there.","start":0.8,"end":1.0,"speaker":1}]}"#
        let deepgram = #"{"results":{"channels":[{"alternatives":[{"words":[{"word":"hi","punctuated_word":"Hi","start":0.5,"end":0.7,"speaker":0},{"word":"there","punctuated_word":"there.","start":0.8,"end":1.0,"speaker":1}]}]}]}}"#
        let expected = [W(text: "Hi", start: 0.5, end: 0.7, speaker: "speaker_0"), W(text: "there.", start: 0.8, end: 1.0, speaker: "speaker_1")]
        for json in [scribe, numbered, deepgram] {
            #expect(try TranscriptImport.words(from: Data(json.utf8)) == expected)
        }
        #expect(throws: TranscriptImport.ImportError.unreadable) { try TranscriptImport.words(from: Data("[1]".utf8)) }
        #expect(throws: TranscriptImport.ImportError.noWords) { try TranscriptImport.words(from: Data(#"{"words":[]}"#.utf8)) }
    }

    @Test func theCandidateIsWhoAnswersQuestions() throws {
        // The recruiter talks most and the candidate asks one question back; the answers decide.
        let words = say("speaker_0", "Welcome! Let me tell you all about the company and the team and the product we build.", at: 0)
            + say("speaker_0", "What is your notice period?", at: 10) + say("speaker_1", "Two weeks.", at: 12)
            + say("speaker_0", "And your salary expectations?", at: 14) + say("speaker_1", "Around five thousand a month.", at: 16)
            + say("speaker_1", "Is the role remote?", at: 19) + say("speaker_0", "Yes, fully remote.", at: 21)
        #expect(try TranscriptImport.candidate(in: words) == "speaker_1")
        #expect(throws: TranscriptImport.ImportError.oneSpeaker) { try TranscriptImport.candidate(in: say("speaker_0", "Only me talking here.", at: 0)) }
    }

    @Test func turnsSplitOnEachSidesOwnSilence() {
        let words = say("i", "Tell me about your last role,", at: 0)          // ends 1.75
            + say("c", "Mm-hmm.", at: 2.0)                                   // the candidate talking doesn't end the interviewer's turn
            + say("i", "what did you build there?", at: 2.6)                 // 0.85 s later: same turn
            + say("i", "And why did you leave?", at: 6.0)                    // 2.4 s later: a new turn
        let turns = TranscriptImport.turns(words, candidate: "c")
        #expect(turns.map(\.speaker) == [.interviewer, .me, .interviewer])
        #expect(turns[0].text == "Tell me about your last role, what did you build there?")
        #expect(turns[2].text == "And why did you leave?")
        // As of 1.4 s only the words final by then (said by 1.0 s, plus Deepgram's endpointing) are there.
        #expect(TranscriptImport.conversation(turns, asOf: 1.4).map(\.text) == ["Tell me about"])
    }

    @Test func labelsComeFromWhatTheCandidateDidNext() {
        let words = say("i", "So that is the role and the team.", at: 0)            // statement, no reply
            + say("i", "Can you walk me through the project you are most proud of?", at: 5)
            + say("c", answer, at: 9)                                                // a real answer
            + say("i", "Mm-hmm.", at: 11)                                            // said while the candidate talks
            + say("i", "Okay, so if you had to add a fourth processor to it,", at: 16)  // a sentence cut by a pause…
            + say("i", "what is the first thing you would look at?", at: 21)       // …finished 1.45 s later
            + say("c", answer, at: 24)
            + say("i", "Does that sound good?", at: 30) + say("c", "Yeah.", at: 31.5)
        let turns = TranscriptImport.turns(words, candidate: "c")
        let labels = turns.indices.filter { turns[$0].speaker == .interviewer }.map { TranscriptImport.label($0, in: turns).shouldAnswer }
        // The sentence cut by a 1.45 s pause is one turn again (TurnJoin), and it's answered.
        #expect(turns.contains { $0.text == "Okay, so if you had to add a fourth processor to it, what is the first thing you would look at?" })
        #expect(labels == [false, true, false, true, nil])
    }

    @Test func theReplyDecidesWhenTheCandidateOnlyBackchanneled() {
        let words = say("c", "That was my last project.", at: 0)                        // the candidate just spoke…
            + say("i", "Great. Tell me about the team you worked with there.", at: 2) // …and the interviewer asks right after
            + say("c", answer, at: 6)
            + say("i", "Walk me through how you would design a rate limiter for our public API today.", at: 14)
            + say("c", "Mm-hmm.", at: 16)                                              // a backchannel mid-request
            + say("c", answer, at: 20)
            + say("i", "Okay.", at: 26.2)                                              // right after the candidate stopped
        let turns = TranscriptImport.turns(words, candidate: "c")
        let labels = turns.indices.filter { turns[$0].speaker == .interviewer }.map { TranscriptImport.label($0, in: turns).shouldAnswer }
        #expect(labels == [true, true, false])
    }

    @Test func anAcknowledgmentBeforeALongReplyIsAmbiguous() {
        let turns = TranscriptImport.turns(say("i", "Okay.", at: 0) + say("c", answer, at: 2), candidate: "c")
        let label = TranscriptImport.label(0, in: turns)
        #expect(label.replyWords >= TranscriptImport.answerWords && label.shouldAnswer == nil)
    }

    @Test func earlyChecksFollowTheLiveRules() {
        // 40 words over 12 s with no question in them: no early check.
        let words = (0..<40).map { W(text: "word\($0)", start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.25, speaker: "i") }
        #expect(TranscriptImport.earlyChecks(.init(speaker: .interviewer, words: words)) == 0)
        // A completed question earns the first check.
        let asked = words.prefix(20) + say("i", "So how would you scale it?", at: 6.5)
        #expect(TranscriptImport.earlyChecks(.init(speaker: .interviewer, words: Array(asked))) == 1)
        // Fewer than 10 words by the time the turn ends: none.
        #expect(TranscriptImport.earlyChecks(.init(speaker: .interviewer, words: say("i", "Well so um", at: 0) + say("i", "okay then", at: 6))) == 0)
    }

    @Test func casesUseTheLiveDetectionInputAndStableIDs() {
        let words = say("i", "Hello and welcome.", at: 0) + say("c", "Thanks, glad to be here.", at: 2)
            + say("i", "Can you walk me through the project you are most proud of?", at: 5) + say("c", answer, at: 9)
        let imported = TranscriptImport.cases(name: "Acme - First Step", words: words, candidate: "c")
        let (cases, stats) = (imported.cases, imported.stats)
        #expect(stats.interviewerTurns == 2 && stats.answer == 1)
        let c = cases.first { $0.shouldAnswer == true }!
        #expect(c.utteranceText == "Can you walk me through the project you are most proud of?")
        // Decided when live decides it, 1.2 s after the last word: the candidate's first word is final by then.
        #expect(c.transcript == "INTERVIEWER: Hello and welcome.\nCANDIDATE: Thanks, glad to be here.\nINTERVIEWER: \(c.utteranceText)\nCANDIDATE: Sure,")
        #expect(c.suite == "transcript:Acme - First Step" && c.lastQuestion == nil)
        #expect(c.id == TranscriptImport.caseID(name: "Acme - First Step", start: 5))
        #expect(c.id != TranscriptImport.caseID(name: "Other", start: 5))
        #expect(TranscriptImport.cases(name: "Acme - First Step", words: words, candidate: "c").cases.map(\.id) == cases.map(\.id))
    }

    @Test func theLastQuestionIsTheLastOneAnswered() {
        let words = say("i", "What are you working on now?", at: 0) + say("c", answer, at: 3)
            + say("i", "And why are you looking to leave?", at: 12) + say("c", answer, at: 15)
        let cases = TranscriptImport.cases(name: "Acme", words: words, candidate: "c").cases
        #expect(cases.map(\.lastQuestion) == [nil, "What are you working on now?"])
    }

    @Test func reviewedLabelsAreScoredAndUncertainLabelsAreNotSent() async {
        let requests = Recorder<Int>()
        let llm = FakeLLM(delay: .zero, responder: { _, _ in
            requests.add(1)
            return #"{"needsAnswer":false,"question":""}"#
        })
        var c = EvalCase(kind: .detection, title: "Inferred question")
        c.utteranceText = "We have a distributed team and use the cloud, right?"
        c.transcript = "INTERVIEWER: " + c.utteranceText
        c.shouldAnswer = true
        c.detectionReview = .init(decision: .noAnswer, reason: "Commentary")
        let runner = EvalRunner(llm: llm)
        let result = await runner.run(c)
        #expect(c.inSuite("reviewed") && result.pass && result.reviewed == true)
        #expect(result.expectedAnswer == false && result.answered == false)
        c.detectionReview = .init(decision: .uncertain, reason: "Unclear")
        #expect(!c.isScorable)
        _ = await runner.run(c)
        #expect(requests.all.count == 1)
    }

    @Test func unavailableDetectionCannotPassANoAnswerCase() async {
        let llm = FakeLLM(delay: .zero, responder: { _, _ in "invalid JSON" })
        var c = EvalCase(kind: .detection, title: "Commentary")
        c.utteranceText = "We have a distributed team and work across a few offices."
        c.transcript = "INTERVIEWER: " + c.utteranceText
        c.shouldAnswer = false
        let result = await EvalRunner(llm: llm).run(c)
        #expect(!result.pass && result.detectedAnswer == nil)
        #expect(result.detectionFailure == "Missed · detection unavailable")
    }

    @Test func suitesRunOnlyWhenAskedFor() {
        let mine = EvalCase(kind: .detection, title: "mine")
        var imported = EvalCase(kind: .detection, title: "imported")
        imported.suite = "transcript:Acme - First Step"
        #expect(mine.inSuite(nil) && !imported.inSuite(nil))
        #expect(imported.importedFrom == "Acme - First Step" && mine.importedFrom == nil)
        #expect(imported.inSuite("transcript") && imported.inSuite("acme - first step") && imported.inSuite("Acme*"))
        #expect(!imported.inSuite("Acme") && !imported.inSuite("Globex") && !imported.inSuite("transcript:"))
        #expect(mine.inSuite("all") && imported.inSuite("all") && !mine.inSuite("transcript"))
    }

    @Test func importOptionsParse() throws {
        let o = try CLI.parse(["--import-transcript", "a.json", "dir", "--candidate", "speaker_1", "--dry-run"])
        #expect(o.importing == CLI.ImportOptions(paths: ["a.json", "dir"], candidate: "speaker_1", dryRun: true))
        #expect(throws: CLI.UsageError.self) { try CLI.parse(["--import-transcript", "--dry-run"]) }
        let e = try CLI.parse(["--eval", "--suite", "transcript", "--limit", "20", "--dry-run"])
        #expect(e.suite == "transcript" && e.limit == 20 && e.dryRun)
    }

    @Test func detectionCasesRunInParallelAndKeepTheirOrder() async {
        let llm = FakeLLM(delay: .milliseconds(5), responder: { _, _ in
            #"{"needsAnswer": true, "question": "Why us?", "mode": "motivation", "isFollowUp": false}"#
        })
        let cases = (0..<9).map { i -> EvalCase in
            var c = EvalCase(kind: .detection, title: "case \(i)")
            c.transcript = "INTERVIEWER: Why do you want to work with us, given everything you know?"
            c.utteranceText = "Why do you want to work with us, given everything you know?"
            c.shouldAnswer = i % 2 == 0
            return c
        }
        let results = await EvalRunner(llm: llm).run(cases, jobs: 4)
        #expect(results.map(\.title) == cases.map(\.title))
        #expect(results.map(\.pass) == cases.map { $0.shouldAnswer == true })
    }
}

extension DataFolderTests {
@MainActor @Suite struct TranscriptImportStoreTests {
    @Test func reimportReplacesOnlyThatFilesCases() throws {
        useFreshDataDir()
        var own = EvalCase(kind: .detection, title: "own")
        own.shouldAnswer = true
        EvalStore.save(own)
        func imported(_ suite: String, _ n: Int) -> [EvalCase] {
            (0..<n).map { i in
                var c = EvalCase(kind: .detection, title: "\(suite) \(i)")
                c.id = TranscriptImport.caseID(name: suite, start: Double(i))
                c.suite = TranscriptImport.suite(suite)
                return c
            }
        }
        EvalStore.replace(suite: TranscriptImport.suite("A"), with: imported("A", 3))
        EvalStore.replace(suite: TranscriptImport.suite("B"), with: imported("B", 2))
        #expect(EvalStore.replace(suite: TranscriptImport.suite("A"), with: imported("A", 1)) == 3)
        let all = EvalStore.all()
        #expect(all.filter { $0.suite == "transcript:A" }.count == 1)
        #expect(all.filter { $0.suite == "transcript:B" }.count == 2)
        #expect(all.contains { $0.id == own.id })
    }

    @Test func reimportKeepsReviewedLabelAndRetainsUnlabeledSnapshot() {
        useFreshDataDir()
        var c = EvalCase(kind: .detection, title: "generated")
        c.suite = "transcript:Example"
        c.shouldAnswer = true
        c.utteranceText = "That's the role, okay?"
        var reviewed = c
        reviewed.detectionReview = .init(decision: .noAnswer, reason: "A process check")
        EvalStore.save(reviewed)
        EvalStore.replace(suite: "transcript:Example", with: [c])
        #expect(EvalStore.all().first?.expectedAnswer == false)
        #expect(EvalStore.all().first?.shouldAnswer == true)
        EvalStore.replace(suite: "transcript:Example", with: [])
        #expect(EvalStore.all().first?.inSuite("reviewed") == true)
        #expect(EvalStore.all().first?.inSuite("transcript") == false)
        EvalStore.replace(suite: "transcript:Example", with: [c])
        #expect(EvalStore.all().first?.expectedAnswer == false)
    }

    @Test func changedTurnKeepsReviewAsSeparateSnapshot() {
        useFreshDataDir()
        var c = EvalCase(kind: .detection, title: "Short turn")
        c.suite = "transcript:Example"
        c.shouldAnswer = true
        c.utteranceText = "What would you"
        c.detectionReview = .init(decision: .noAnswer, reason: "Cutoff")
        EvalStore.save(c)
        var expanded = c
        expanded.detectionReview = nil
        expanded.utteranceText = "What would you do with these results?"
        EvalStore.replace(suite: "transcript:Example", with: [expanded])
        let all = EvalStore.all()
        #expect(all.count == 2)
        #expect(all.first { $0.id == c.id }?.detectionReview == c.detectionReview)
        #expect(all.first { $0.inSuite("reviewed") }?.utteranceText == c.utteranceText)
        let revisedID = TranscriptImport.revisedCaseID(anchor: c.id, text: expanded.utteranceText)
        #expect(all.first { $0.id == revisedID }?.detectionReview == nil)
        EvalStore.replace(suite: "transcript:Example", with: [expanded])
        #expect(Set(EvalStore.all().map(\.id)) == [c.id, revisedID])
    }

    @Test func correctedLabelsRescorePriorBinaryDecisions() throws {
        useFreshDataDir()
        var c = EvalCase(kind: .detection, title: "a case")
        c.shouldAnswer = true
        c.detectionReview = .init(decision: .noAnswer, reason: "Acknowledgment")
        let run = EvalStore.runsDir.appendingPathComponent("20260101-000000-eval", isDirectory: true)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        let prior = EvalRunner.Result(caseID: c.id, kind: .detection, title: "a case", pass: false,
                                      detail: "expected an answer, got no question", output: "no question")
        try JSONEncoder().encode([prior]).write(to: run.appendingPathComponent("results.json"))
        #expect(EvalStore.lastRun(scoring: [c])[c.id] == true)
        #expect(EvalStore.lastRun()[c.id] == false)
        let newer = EvalStore.runsDir.appendingPathComponent("20260102-000000-eval", isDirectory: true)
        try FileManager.default.createDirectory(at: newer, withIntermediateDirectories: true)
        let failed = EvalRunner.Result(caseID: c.id, kind: .detection, title: "a case", pass: false,
                                       detail: "unavailable", output: "failed: API error")
        try JSONEncoder().encode([failed]).write(to: newer.appendingPathComponent("results.json"))
        #expect(EvalStore.lastRun(scoring: [c])[c.id] == nil)
    }

    @Test func importsAFolderFromTheCommandLine() throws {
        useFreshDataDir()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iview-transcripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = #"{"words":[{"word":"Where","start":0,"end":0.2,"speaker":0},{"word":"are","start":0.3,"end":0.4,"speaker":0},{"word":"you","start":0.5,"end":0.6,"speaker":0},{"word":"based?","start":0.7,"end":0.9,"speaker":0},{"word":"I","start":1.5,"end":1.6,"speaker":1},{"word":"am","start":1.7,"end":1.8,"speaker":1},{"word":"in","start":1.9,"end":2.0,"speaker":1},{"word":"Lisbon.","start":2.1,"end":2.3,"speaker":1}]}"#
        try Data(json.utf8).write(to: dir.appendingPathComponent("Acme.json"))
        try Data("not json".utf8).write(to: dir.appendingPathComponent("Broken.json"))
        try Data("ignored".utf8).write(to: dir.appendingPathComponent("Acme.txt"))
        #expect(CLI.importTranscripts(try CLI.parse(["--import-transcript", dir.path, "--dry-run"]).importing) == 0)
        #expect(EvalStore.all().isEmpty)
        #expect(CLI.importTranscripts(try CLI.parse(["--import-transcript", dir.path]).importing) == 0)
        let cases = EvalStore.all()
        #expect(cases.count == 1 && cases[0].shouldAnswer == true && cases[0].suite == "transcript:Acme")
        #expect(CLI.importTranscripts(try CLI.parse(["--import-transcript", dir.appendingPathComponent("Broken.json").path]).importing) == 1)
        // A one-speaker file is refused even when the candidate is named, and its earlier import stays.
        let alone = dir.appendingPathComponent("Acme.json")
        try Data(#"{"words":[{"word":"Hello?","start":0,"end":0.3,"speaker":0}]}"#.utf8).write(to: alone)
        #expect(throws: TranscriptImport.ImportError.oneSpeaker) { try TranscriptImport.load(alone, candidate: "speaker_0") }
        #expect(CLI.importTranscripts(.init(paths: [alone.path], candidate: "speaker_0")) == 1)
        #expect(EvalStore.all().count == 1)
        // Two files with one name in one run: the second is skipped.
        let other = dir.appendingPathComponent("again", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: alone)
        try Data(json.utf8).write(to: other.appendingPathComponent("Acme.json"))
        #expect(CLI.importTranscripts(.init(paths: [alone.path, other.path], dryRun: true)) == 0)
    }

    @Test func eachCaseIsComparedWithTheLastRunThatIncludedIt() throws {
        useFreshDataDir()
        let (a, b) = (UUID(), UUID())
        func write(_ stamp: String, _ results: [(UUID, Bool)]) throws {
            let dir = EvalStore.runsDir.appendingPathComponent("\(stamp)-eval", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let r = results.map { EvalRunner.Result(caseID: $0.0, kind: .detection, title: "", pass: $0.1, detail: "", score: nil, output: "") }
            try JSONEncoder().encode(r).write(to: dir.appendingPathComponent("results.json"))
        }
        try write("20260101-000000", [(a, true), (b, true)])
        try write("20260102-000000", [(b, false)]) // a later run of another suite
        #expect(EvalStore.lastRun() == [a: true, b: false])
    }
}
}
