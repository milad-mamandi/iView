import Testing
import Foundation
@testable import iView

@Suite struct QuestionHeuristicTests {
    @Test(arguments: [
        "Tell me about a time you disagreed with your manager.",
        "So, how would you design a rate limiter",
        "Great. Walk me through your current architecture.",
        "What's the difference between a process and a thread?",
        "Do you have any questions for us?",
        "Draw the architecture for a distributed job scheduler.",
        "Trace this recursion on input [1, 2, 3].",
        "What if writes are 100x reads here",
    ])
    func questionsScoreHigh(_ text: String) {
        #expect(QuestionDetector.heuristicScore(text) >= 0.5)
    }

    @Test func screenAnswersSupportRefineCopyAndStages() {
        var a = CopilotAnswer(kind: .screen, question: "Screen · Architecture / Draw", mode: .systemDesign)
        a.full = "## 1 · Clarify\n- Scale\n## 2 · High-level design\n```diagram\n(Client) -> [API]\n```"
        a.status = .done
        #expect(a.canRefine && a.canCopy && a.supportsStages)
        #expect(ScriptParser.stages(a.full).count == 2)
    }

    @Test(arguments: ["Okay.", "Mm-hmm", "Great", "That makes sense", "Thanks"])
    func acknowledgementsScoreLow(_ text: String) {
        #expect(QuestionDetector.heuristicScore(text) < 0.3)
    }

    @Test func trivial() {
        #expect(QuestionDetector.isTrivial("Okay."))
        #expect(QuestionDetector.isTrivial("Got it!"))
        #expect(!QuestionDetector.isTrivial("Why Stripe?"))
    }

    @Test func classifierResultDecodes() throws {
        let json = #"{"needsAnswer":true,"question":"Design a URL shortener","mode":"system_design","isFollowUp":false}"#
        let r = try JSONDecoder().decode(QuestionDetector.Result.self, from: Data(json.utf8))
        #expect(r.interviewMode == .systemDesign)
        #expect(InterviewMode.from("Behavioral") == .behavioral)
        #expect(InterviewMode.from("nonsense") == .general)
    }
}

@Suite struct ScriptTests {
    @Test func interimPhraseRevisesAndOnlyFinalSpeechCountsAsReferenced() {
        let points = ScriptParser.points("I led the payments migration for the commerce platform across multiple teams.")
        var tracker = TeleprompterTracker(points: points)
        _ = tracker.hear("I led", interim: true)
        #expect(tracker.phrase == SpokenPhrase(point: 0, words: 0..<2))
        _ = tracker.hear("we built", interim: true)
        #expect(tracker.phrase == nil && tracker.referenced.isEmpty)
        _ = tracker.hear("the payments")
        _ = tracker.hear("migration for")
        #expect(tracker.phrase == SpokenPhrase(point: 0, words: 2..<6))
        #expect(tracker.referenced == [0])
    }

    let script = """
    ## 1 · Clarify
    - I'd confirm read vs write ratio.
    ## 2 · Estimates
    - 100M URLs a month.
    ```
    client -> api
    ```
    """

    @Test func pointsKeepCodeTogether() {
        let pts = ScriptParser.points(script)
        #expect(pts.map(\.kind) == [.header, .text, .header, .text, .code])
        #expect(pts.last?.text.contains("client -> api") == true)
    }

    @Test func stagesSplitOnHeaders() {
        let stages = ScriptParser.stages(script)
        #expect(stages.count == 2)
        #expect(stages[1].title == "2 · Estimates")
        #expect(stages[1].body.contains("100M"))
    }

    @Test func sharedPhraseAloneCannotAdvanceTwoLongBullets() {
        let points = ScriptParser.points("""
        Customer support tickets helped identify billing issues during the migration rollout.
        Customer support tickets showed different retention patterns across enterprise accounts.
        """)
        var tracker = TeleprompterTracker(points: points)
        let changed = tracker.hear("customer support tickets")
        #expect(!changed)
    }

    @Test func paraphrasedLongBulletCanMatchItsDistinctivePhrase() {
        let points = ScriptParser.points("I want production engineering roles with scoring pipelines, monitoring, retraining, controlled releases and ownership across the entire deployment lifecycle.")
        var tracker = TeleprompterTracker(points: points)
        let matched = tracker.hear("Mostly pipelines monitoring retraining, that's my focus")
        #expect(matched)
    }

    @Test func provisionalSpeechFollowsStrongMatchesWithoutAccumulatingRevisions() {
        let points = ScriptParser.points("Kafka payments migration retries")
        var tracker = TeleprompterTracker(points: points)
        _ = tracker.hear("Kafka payments", interim: true)
        _ = tracker.hear("migration", interim: true)
        _ = tracker.hear("retries")
        #expect(tracker.covered.isEmpty)
        let advanced = tracker.hear("Kafka payments migration retries", interim: true)
        #expect(advanced)
        let repeated = tracker.hear("Kafka payments migration retries")
        #expect(!repeated)
    }

    @Test func teleprompterMarksSpokenPoints() {
        let pts = ScriptParser.points("""
        - At ⟪Acme⟫ I led the payments migration to Kafka.
        - We ⟦cut checkout latency by forty percent⟧.
        - The lesson was to measure before optimizing.
        """)
        var t = TeleprompterTracker(points: pts)
        #expect(t.next(in: pts) == 0)
        let changed = t.hear("yeah so at acme I led the payments migration over to kafka")
        #expect(changed)
        #expect(t.covered == [0])
        #expect(t.next(in: pts) == 1)
        _ = t.hear("and we cut checkout latency by about forty percent")
        #expect(t.covered.contains(1))
        let carried = TeleprompterTracker(points: pts, carrying: t)
        #expect(carried.covered == t.covered)
    }

    @Test func readThroughAdvancesAndLongBulletStaysUndimmedMidSentence() {
        let bullet = "I designed the distributed billing pipeline with idempotent retries, dead-letter recovery, and per-tenant isolation across twelve services."
        let next = "That cut reconciliation failures by ninety percent."
        let pts = ScriptParser.points("- \(bullet)\n- \(next)")
        var t = TeleprompterTracker(points: pts)

        _ = t.hear("I designed the distributed", interim: true)
        #expect(t.readThrough[0] == 4)
        _ = t.hear("we built something", interim: true)
        #expect(t.readThrough[0] == nil)

        _ = t.hear("I designed the distributed billing pipeline with idempotent retries")
        #expect(t.readThrough[0] == 9)
        #expect(t.covered.contains(0))
        #expect(!t.isDimmed(0))

        _ = t.hear("and per-tenant isolation across twelve services.")
        #expect(t.isDimmed(0))
        _ = t.hear("That cut reconciliation failures")
        #expect(t.isDimmed(0))
    }
}

@Suite struct RetrieverTests {
    @Test func ranksRelevantChunkFirst() {
        let r = Retriever(chunks: [
            .init(source: "Resume", text: "Built Kafka streaming pipelines for payments at Acme"),
            .init(source: "Resume", text: "Organized the office book club"),
            .init(source: "Story", text: "Resolved a conflict with product over the roadmap"),
        ])
        #expect(r.search("Tell me about your experience with Kafka streaming").first?.text.contains("Kafka") == true)
        #expect(r.search("conflict with a product manager").first?.source == "Story")
        #expect(r.search("").isEmpty)
    }

    @Test func splitsLongText() {
        let text = (0..<40).map { "Paragraph \($0) with some words about engineering." }.joined(separator: "\n")
        let chunks = Retriever.split(text, source: "Doc", target: 300)
        #expect(chunks.count > 3)
        #expect(chunks.allSatisfy { $0.text.count < 400 })
    }
}

@Suite struct CopilotHelperTests {
    @Test func similarity() {
        #expect(QuestionDetector.isRepeat("Can you tell me about yourself?", of: "Tell me about yourself"))
        #expect(!QuestionDetector.isRepeat("Why do you want to leave?", of: "Design a cache"))
    }

    @Test func sentenceExtraction() {
        let text = "I joined in 2020. We cut latency by 40% in a quarter. Then I moved teams."
        #expect(Copilot.sentence(containing: "40%", in: text) == "We cut latency by 40% in a quarter.")
        let decimal = "We improved p99 by 2.5x using Node.js workers. Then we scaled."
        #expect(Copilot.sentence(containing: "2.5x", in: decimal) == "We improved p99 by 2.5x using Node.js workers.")
    }

    @Test func twoLetterTechTokensAreKeptInRetriever() {
        #expect(Retriever.tokens("How do you use Go and C# with AI?").contains("go"))
        #expect(Retriever.tokens("How do you use Go and C# with AI?").contains("c#"))
        #expect(!QuestionDetector.isRepeat("How do you use Go?", of: "How do you use AI?"))
    }
}

struct OneWordQuestionTests {
    @Test func oneWordQuestionsAreClassified() {
        for q in ["Why?", "How?", " when? "] {
            #expect(!QuestionDetector.isTrivial(q) && QuestionDetector.prefilter(q) == nil)
        }
        for q in ["What?", "Sorry?", "Why", "Okay?"] { #expect(QuestionDetector.prefilter(q) != nil) }
    }
}

struct EarlyCheckTests {
    let intro = "So we run a payments platform that handles a lot of traffic at peak times"

    @Test func theFirstCheckWaitsForTimeAndWords() {
        #expect(!EarlyCheck.isDue(intro, duration: 4, after: .init()))
        #expect(!EarlyCheck.isDue("So we run payments here", duration: 8, after: .init()))
        #expect(!EarlyCheck.isDue(intro, duration: 6, after: .init()))
        #expect(!EarlyCheck.isDue(intro + ".", duration: 6, after: .init()))
        #expect(EarlyCheck.isDue(intro + ". How would you scale it?", duration: 6, after: .init()))
    }

    @Test func laterChecksNeedWhatWasSaidSinceToSoundLikeAQuestion() {
        var record = EarlyCheck.Record()
        record.checked(intro)
        #expect(!EarlyCheck.isDue(intro, duration: 9, after: record)) // nothing new
        #expect(!EarlyCheck.isDue(intro + " and the team is twelve engineers across two offices", duration: 9, after: record))
        #expect(EarlyCheck.isDue(intro + " so how would you scale the read path?", duration: 9, after: record))
        #expect(EarlyCheck.isDue(intro + " and it gets slow at peak, any thoughts?", duration: 9, after: record))
        // Text that doesn't continue the last check's is read from where they part.
        #expect(EarlyCheck.isDue("Tell me about the read path and how you would scale it.", duration: 9, after: record))
    }

    @Test func aSentenceTheLastCheckCutOffIsReadWhole() {
        var record = EarlyCheck.Record()
        let cut = "We had a rough quarter with the ledger. So can you walk me"
        record.checked(cut)
        #expect(EarlyCheck.newSpeech(cut + " through how you'd design it.", since: cut) == "So can you walk me through how you'd design it.")
        #expect(EarlyCheck.isDue(cut + " through how you'd design it.", duration: 9, after: record))
        let finished = "We had a rough quarter with the ledger and the payouts. It was slow."
        record.checked(finished)
        #expect(EarlyCheck.newSpeech(finished + " Mostly batch jobs.", since: finished) == "Mostly batch jobs.")
        #expect(!EarlyCheck.isDue(finished + " Mostly batch jobs.", duration: 9, after: record))
        #expect(EarlyCheck.newSpeech(finished, since: finished).isEmpty)
    }

    @Test func aTurnIsCheckedAtMostMaxPerTurnTimes() {
        var record = EarlyCheck.Record()
        var text = intro
        for _ in 0..<EarlyCheck.maxPerTurn {
            text += " what would you do?"
            #expect(EarlyCheck.isDue(text, duration: 9, after: record))
            record.checked(text)
        }
        #expect(!EarlyCheck.isDue(text + " and why?", duration: 9, after: record))
    }

    @Test func newSpeechHandlesNonASCIIAndCurlyQuotesSafely() {
        let cut = "We hit “latency” limits — specifically café spikes. So can you walk"
        let next = cut + " me through that?"
        #expect(EarlyCheck.newSpeech(next, since: cut) == "So can you walk me through that?")
    }

    @Test func incompleteClausesWaitForMoreSpeechBeforeEarlyCheck() {
        for partial in [
            "So... But if you want...",
            "If you want to guarantee that your Kafka message is processed one way or the other,",
            "So, yeah, let me rephrase my question. While trying to process",
            "How do you know what version of the",
            "Okay. So if you want to guarantee that your Kafka message is",
            "If you want to guarantee Kafka message delivery",
            "Can you tell me which Spring dependency you are using or",
            "So for the system we discussed finally have you had a need to make",
            "We talked about how you are handling transactions, so how do you use",
            "It was twenty",
            "Who was deciding",
        ] {
            #expect(EarlyCheck.endsIncomplete(partial), "\(partial)")
            #expect(!EarlyCheck.isDue(partial, duration: 8, after: .init()), "\(partial)")
        }
        for complete in [
            "How do you make sure pods don't consume the same message?",
            "Tell me what that distributed system architecture for payments looks like.",
        ] {
            #expect(!EarlyCheck.endsIncomplete(complete), "\(complete)")
            #expect(EarlyCheck.isDue(complete, duration: 8, after: .init()), "\(complete)")
        }
    }
}
