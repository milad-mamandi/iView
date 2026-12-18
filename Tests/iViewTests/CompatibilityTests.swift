import Testing
import Foundation
@testable import iView

/// Files written by older (or newer) versions must keep loading with what they have.
struct CompatibilityTests {
    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try Store.decoder.decode(T.self, from: Data(json.utf8))
    }

    @Test func legacyProfileFreshnessAndSelectorOrder() throws {
        var p = try decode(Profile.self, #"{"candidateName":"Jane","company":"Acme","targetRole":"Engineer","name":"Second round"}"#)
        #expect(p.selectionLabel == "Jane · Acme · Engineer · Second round")
        #expect(p.prepSourceHash == nil && p.readySourceHash == nil)
        p.stage = .technical
        p.prep = PrepPack(pitch: "Hello")
        p.readyAnswers = [.init(phase: .introduction, prompt: "Introduce yourself", answer: "Hello")]
        p.prepSourceHash = Tracer.hash(PrepGenerator.source(p))
        p.readySourceHash = Tracer.hash(ReadyAnswers.source(p))
        let saved = try Store.decoder.decode(Profile.self, from: Store.encoder.encode(p))
        #expect(!saved.prepNeedsRefresh && !saved.readyNeedsRefresh)
        p.name = "Later round"
        #expect(!p.readyNeedsRefresh && !p.prepNeedsRefresh)
        p.extraDocs = [ContextDoc(name: "Notes", text: "A new project")]
        #expect(!p.readyNeedsRefresh && p.prepNeedsRefresh)
        p.company = "Other company"
        #expect(p.readyNeedsRefresh && p.prepNeedsRefresh)
    }

    @Test func answerSettingsKeepPresentFields() throws {
        let a = try decode(AnswerSettings.self, #"{"format":"fullScript","tone":"humble"}"#)
        let old = try JSONDecoder().decode(AnswerSettings.self, from: Data(#"{"useSTAR":false}"#.utf8))
        #expect(old.behavioralMethod == .freeform)
        let carl = try JSONDecoder().decode(AnswerSettings.self, from: Data(#"{"behavioralMethod":"CARL"}"#.utf8))
        #expect(InterviewMode.behavioral.playbook(carl, codingLanguage: "auto").contains("Learning"))
        #expect(a.format == .fullScript && a.tone == .humble && a.length == .medium && a.behavioralMethod == .star)
        let s = try decode(AppSettings.self, #"{"answer":{"creativity":"bold"},"autoAnswer":false}"#)
        #expect(s.answer.creativity == .bold && !s.autoAnswer)
    }

    @Test func autoFlagSettingsDefaultPerField() throws {
        let s = try decode(AppSettings.self, #"{"autoFlags":{"slowHeavyAnswerSeconds":9}}"#)
        #expect(s.autoFlags.slowHeavyAnswerSeconds == 9 && s.autoFlags.slowAnswerSeconds == 4 && s.autoFlags.silentChannelSeconds == 45)
        #expect(try decode(AppSettings.self, "{}").autoFlags == AutoFlagSettings())
    }

    @Test func earlyAnswersDefaultOnForOlderSettings() throws {
        #expect(try decode(AppSettings.self, "{}").earlyAnswers)
        #expect(!(try decode(AppSettings.self, #"{"earlyAnswers":false}"#).earlyAnswers))
    }

    @Test func evalCasesWithoutAPreviousTierStillLoad() throws {
        let c = try decode(EvalCase.self, #"{"kind":"answer","question":"Why us?","mode":"motivation"}"#)
        #expect(c.previousTier == nil && c.answerPlan.tier == .balanced)
        #expect(!c.isEarlyCheck && c.sessionDirective.isEmpty)
        let steered = try decode(EvalCase.self, #"{"kind":"detection","isEarlyCheck":true,"sessionDirective":"Short"}"#)
        #expect(steered.detectionInput.isEarlyCheck && steered.answerPrompt.sessionDirective == "Short")
        #expect(try decode(CopilotAnswer.self, #"{"kind":"coach"}"#).kind == .coach)
        let aiCodingAnswer = CopilotAnswer(kind: .answer, question: "Build with Codex", mode: .aiCoding)
        let rtAiCoding = try Store.decoder.decode(CopilotAnswer.self, from: Store.encoder.encode(aiCodingAnswer))
        #expect(rtAiCoding.mode == .aiCoding)
        #expect(c.suite == nil && c.inSuite(nil)) // cases saved before suites are your own
        #expect(try decode(EvalCase.self, #"{"kind":"detection","suite":"transcript:Acme"}"#).suite == "transcript:Acme")
        let bad = try decode(EvalCase.self, #"{"kind":"answer","previousTier":"ultra"}"#)
        #expect(bad.previousTier == nil)
    }

    @Test func oneBadHotkeyDoesNotResetTheOthers() throws {
        let s = try decode(AppSettings.self, #"{"hotkeys":{"answer":{"keyCode":12,"modifiers":256},"recap":{"modifiers":1},"futureAction":{"keyCode":1,"modifiers":1}}}"#)
        #expect(s.hotkeys[.answer] == KeyCombo(keyCode: 12, modifiers: 256))
        #expect(s.hotkeys[.recap] == AppSettings.defaultHotkeys[.recap]) // damaged → default
        #expect(s.hotkeys.count == HotkeyAction.allCases.count)
    }

    @Test func legacyDefaultsMigrateToClashFreeAndMouseHotkeysRoundTrip() throws {
        // Legacy v0 file using old ⇧⌘ defaults for answer/recap plus a custom binding for flag.
        let legacyAnswer = AppSettings.legacyDefaultHotkeys[.answer]!
        let legacyRecap = AppSettings.legacyDefaultHotkeys[.recap]!
        let legacyJSON = """
        {
            "hotkeys": {
                "answer": {"keyCode": \(legacyAnswer.keyCode), "modifiers": \(legacyAnswer.modifiers)},
                "recap": {"keyCode": \(legacyRecap.keyCode), "modifiers": \(legacyRecap.modifiers)},
                "flag": {"keyCode": 11, "modifiers": 2304}
            }
        }
        """
        let migrated = try decode(AppSettings.self, legacyJSON)
        #expect(migrated.hotkeyDefaultsVersion == 1)
        #expect(migrated.hotkeys[.answer] == AppSettings.defaultHotkeys[.answer])
        #expect(migrated.hotkeys[.recap] == AppSettings.defaultHotkeys[.recap])
        #expect(migrated.hotkeys[.flag] == KeyCombo(keyCode: 11, modifiers: 2304))

        // Mouse bindings round-trip; bare left click (button 0, modifiers 0) is rejected as damaged.
        var s = AppSettings()
        s.hotkeys[.analyzeRegion] = .mouse(3)
        s.hotkeys[.addRegionScreenshot] = .mouse(0, modifiers: 2048)
        s.disabledHotkeys = [.toggleClickThrough]
        let rt = try Store.decoder.decode(AppSettings.self, from: Store.encoder.encode(s))
        #expect(rt.hotkeys[.analyzeRegion] == .mouse(3))
        #expect(rt.hotkeys[.addRegionScreenshot] == .mouse(0, modifiers: 2048))
        #expect(rt.disabledHotkeys == [.toggleClickThrough])

        let unsafeMouse = try decode(AppSettings.self, #"{"hotkeys":{"answer":{"keyCode":0,"modifiers":0,"mouseButton":0}}}"#)
        #expect(unsafeMouse.hotkeys[.answer] == AppSettings.defaultHotkeys[.answer])

        let partialDisabled = try decode(AppSettings.self, #"{"disabledHotkeys":[123,"recap","unknownAction"]}"#)
        #expect(partialDisabled.disabledHotkeys == [.recap])

        let legacyScreen = try decode(CopilotAnswer.self, #"{"kind":"screen","question":"Screen · Analyze","full":"ok"}"#)
        #expect(!legacyScreen.screenWasRegion)
        var regionScreen = CopilotAnswer(kind: .screen, question: "Screen · Analyze", mode: .systemDesign)
        regionScreen.screenWasRegion = true
        let rtScreen = try Store.decoder.decode(CopilotAnswer.self, from: Store.encoder.encode(regionScreen))
        #expect(rtScreen.screenWasRegion)
    }

    @Test func screenshotQualityDecodesTolerantly() throws {
        #expect(try decode(AppSettings.self, "{}").screenshotQuality == .balanced)
        #expect(try decode(AppSettings.self, #"{"screenshotQuality":"fast"}"#).screenshotQuality == .fast)
        #expect(try decode(AppSettings.self, #"{"screenshotQuality":"ultra"}"#).screenshotQuality == .balanced)
    }

    @Test func modelRefAndContextDoc() throws {
        #expect(try decode(ModelRef.self, #"{"model":"m"}"#) == ModelRef(provider: .anthropic, model: "m"))
        let d = try decode(ContextDoc.self, #"{"text":"notes"}"#)
        #expect(d.name == "Document" && d.text == "notes")
    }

    @Test func sessionContentsSurviveMissingFields() throws {
        let u = try decode(Utterance.self, #"{"speaker":"me","text":"hi","start":"2026-11-01T10:00:00Z"}"#)
        #expect(u.speaker == .me && u.text == "hi" && u.end == u.start)
        let a = try decode(CopilotAnswer.self, #"{"question":"Why us?","full":"Because","status":"streaming"}"#)
        #expect(a.question == "Why us?" && a.kind == .answer && a.mode == .general && a.status == .done)
        let r = try decode(AnswerRating.self, #"{"answerID":"\#(UUID().uuidString)","good":true}"#)
        #expect(r.good && r.wanted.isEmpty)
        let p = try decode(PrepPack.self, #"{"pitch":"Hi, I'm…","questionsToAsk":["What's next?"]}"#)
        #expect(p.pitch == "Hi, I'm…" && p.questionsToAsk.count == 1 && p.questions.isEmpty)
    }

    @Test func screeningFactsLoadFromOlderAndDamagedProfiles() throws {
        let old = try decode(Profile.self, #"{"name":"P","salaryExpectation":"70k","logistics":"Remote"}"#)
        // A salary expectation saved before screening facts moves into them.
        #expect(old.screening.salary == "70k" && old.logistics == "Remote" && old.screening.salaryCurrency.isEmpty)
        let damaged = try decode(Profile.self,
            #"{"name":"P","screening":{"salaryCurrency":"EUR","salaryPeriod":"fortnight","salaryBasis":"net","noticePeriod":"One month"}}"#)
        #expect(damaged.screening.salaryCurrency == "EUR" && damaged.screening.salaryPeriod == .unspecified)
        #expect(damaged.screening.salaryBasis == .net && damaged.screening.noticePeriod == "One month")
        var p = Profile()
        p.screening.otherProcesses = "Two others"
        p.screening.salary = "70k"
        #expect(try Store.decoder.decode(Profile.self, from: Store.encoder.encode(p)).screening == p.screening)
    }

    @Test func damagedReviewEntriesKeepTheirNeighbors() throws {
        let report = try decode(SessionReport.self, #"{"questions":[null,{"question":"Why?"},7]}"#)
        let qa = try decode(CopilotQAReport.self, #"{"findings":[null,{"title":"Latency"},7]}"#)
        #expect(report.questions.map(\.question) == ["Why?"])
        #expect(qa.findings.map(\.title) == ["Latency"])
    }

    @Test func reviewedDetectionCasesDecodeAndKeepInferredLabels() throws {
        let old = try decode(EvalCase.self, #"{"kind":"detection","shouldAnswer":true}"#)
        #expect(old.detectionReview == nil && old.expectedAnswer == true)
        let reviewed = try decode(EvalCase.self, #"{"kind":"detection","shouldAnswer":true,"detectionReview":{"decision":"noAnswer","reason":"Commentary"}}"#)
        #expect(reviewed.shouldAnswer == true && reviewed.expectedAnswer == false)
        let roundTrip = try Store.decoder.decode(EvalCase.self, from: Store.encoder.encode(reviewed))
        #expect(roundTrip.detectionReview == reviewed.detectionReview && roundTrip.expectedAnswer == false)
        let uncertain = try decode(EvalCase.self, #"{"kind":"detection","shouldAnswer":true,"detectionReview":{"decision":"future"}}"#)
        #expect(!uncertain.isScorable)
    }

    @Test func olderEvalResultsRemainComparable() throws {
        let result = try decode(EvalRunner.Result.self,
            #"{"caseID":"00000000-0000-0000-0000-000000000001","kind":"detection","title":"Example","pass":false,"detail":"old","output":"no question"}"#)
        #expect(result.detectionFailure == nil && !result.pass && result.detectedAnswer == false)
        let damaged = try decode(EvalRunner.Result.self, #"{"caseID":"00000000-0000-0000-0000-000000000001","kind":"detection","answered":"bad","expectedAnswer":12}"#)
        #expect(damaged.answered == nil && damaged.expectedAnswer == nil)
    }

    @Test func invalidModelTextStaysOutOfDiagnostics() {
        do {
            _ = try JSONExtract.decode([String: String].self, from: "Synthetic private resume detail")
            Issue.record("Expected a decoding error")
        } catch {
            #expect(!error.localizedDescription.contains("Synthetic private resume detail"))
        }
    }

    @Test func roundTripsAreUnchanged() throws {
        var a = CopilotAnswer(kind: .recap, question: "Recap", mode: .general)
        a.full = "text"; a.status = .failed; a.error = "x"
        let back = try Store.decoder.decode(CopilotAnswer.self, from: Store.encoder.encode(a))
        #expect(back.kind == .recap && back.status == .failed && back.error == "x" && back.id == a.id)
        let s = AppSettings()
        #expect(try Store.decoder.decode(AppSettings.self, from: Store.encoder.encode(s)) == s)
    }

    @Test func damagedModelEntryAndOutOfRangeOpacityDecodeSafely() throws {
        let json = #"{"models":{"fast":{"provider":"openai","model":"gpt-5-mini"},"main":{"provider":"unknownProvider"},"vision":{"model":""}},"overlayOpacity":0}"#
        let s = try decode(AppSettings.self, json)
        #expect(s.models[.fast] == ModelRef(provider: .openai, model: "gpt-5-mini"))
        #expect(s.models[.main] == AppSettings().models[.main])
        #expect(s.models[.vision] == AppSettings().models[.vision])
        #expect(s.overlayOpacity >= 0.35)

        let w = try decode(LocalFacts.Weather.self, #"{"summary":"sunny","temperature":21}"#)
        #expect(w.summary == "sunny" && w.unit == "°C")
    }

    @Test func legacyModelRoutingDefaultsNewModes() throws {
        let routing = try decode(ModelRouting.self, #"{"auto":true,"tiers":{"coding":"balanced"}}"#)
        #expect(routing.tier(for: .coding) == .balanced && routing.tier(for: .debugging) == .deep)
    }

    @Test func customModelsDecodeTolerantlyAndRoundTrip() throws {
        #expect(try decode(AppSettings.self, "{}").customModels == nil)

        var s = AppSettings()
        s.models[.main] = ModelRef(provider: .openai, model: "gpt-5")
        let custom = s.models
        ModelPreset.standard.apply(to: &s)
        let roundTripped = try Store.decoder.decode(AppSettings.self, from: Store.encoder.encode(s))
        #expect(roundTripped.customModels == custom && roundTripped.hasSavedCustomModels)

        let partial = try decode(AppSettings.self,
            #"{"customModels":{"fast":{"provider":"openai","model":"gpt-5-mini"},"main":{"provider":"unknown"},"vision":{"model":""}}}"#)
        #expect(partial.customModels?[.fast] == ModelRef(provider: .openai, model: "gpt-5-mini"))
        #expect(partial.customModels?[.main] == AppSettings.defaultModels[.main])
        #expect(partial.customModels?[.vision] == AppSettings.defaultModels[.vision])

        let allBad = try decode(AppSettings.self, #"{"customModels":{"fast":{"model":""},"main":{"provider":"unknown"}}}"#)
        #expect(allBad.customModels == nil)

        let matchesDefault = try decode(AppSettings.self,
            #"{"customModels":{"fast":{"provider":"anthropic","model":"claude-haiku-5-5"},"main":{"provider":"anthropic","model":"claude-sonnet-5-5"},"vision":{"provider":"anthropic","model":"claude-sonnet-5-5"}}}"#)
        #expect(matchesDefault.customModels == nil)

        let matchesIntro = try decode(AppSettings.self,
            #"{"customModels":{"fast":{"provider":"openrouter","model":"deepseek/deepseek-v4.1-flash"},"main":{"provider":"openrouter","model":"deepseek/deepseek-v4.1-flash"},"vision":{"provider":"openrouter","model":"deepseek/deepseek-v4.1-flash"}}}"#)
        #expect(matchesIntro.customModels == nil)
    }

    @Test func projectContextAndLegacyEvalCaseDecodeTolerantly() throws {
        let file = try decode(ProjectFile.self, #"{"path":"src/main.swift"}"#)
        #expect(file.path == "src/main.swift" && file.text == "" && !file.truncated)

        let project = try decode(
            ProjectContext.self,
            #"{"name":"api","files":[null,{"path":"README.md","text":"Hi"},42]}"#
        )
        #expect(project.name == "api" && project.files.count == 1 && project.files[0].path == "README.md")
        #expect(project.totalFilesScanned == 1 && project.skippedFiles == 0)

        let eval = try decode(EvalCase.self, #"{"kind":"answer","question":"Explain the service"}"#)
        #expect(eval.projects.isEmpty && eval.walkthroughProject == nil)

        let answer = try decode(CopilotAnswer.self, #"{"question":"Walk through","walkthroughProject":"api"}"#)
        #expect(answer.walkthroughProject == "api")
    }

    @Test func rejectsCorruptHotkeysAndClampsRatesAndOverflowInts() throws {
        #expect(throws: (any Error).self) {
            try decode(KeyCombo.self, #"{"keyCode":0,"modifiers":0}"#)
        }
        #expect(throws: (any Error).self) {
            try decode(KeyCombo.self, #"{"mouseButton":"middle"}"#)
        }
        #expect(throws: (any Error).self) {
            try decode(KeyCombo.self, #"{"mouseButton":1.5}"#)
        }
        let f1 = try decode(KeyCombo.self, #"{"keyCode":122,"modifiers":0}"#)
        #expect(f1.keyCode == 122 && f1.modifiers == 0)
        let mouse = try decode(KeyCombo.self, #"{"mouseButton":3}"#)
        #expect(mouse.mouseButton == 3)

        let negSpeech = try decode(AppSettings.self, #"{"speechPricePerMinute":-0.5}"#)
        #expect(negSpeech.speechPricePerMinute == nil)
        let book = PriceBook(speechPerMinute: -0.5)
        #expect(book.speechRate(language: "en") > 0)

        #expect(TraceValue.number(1e30).int == nil)
        #expect(TraceValue.number(42).int == 42)
        #expect(OpenRouterBilling.nonNegativeInt(1e30) == nil)
        #expect(OpenRouterBilling.nonNegativeInt(12.9) == 12)
    }

    @Test func scriptFontSizeAndFocusHotkeyDecodeSafely() throws {
        #expect(try decode(AppSettings.self, "{}").scriptFontSize == 13.5)
        #expect(try decode(AppSettings.self, #"{"scriptFontSize":6}"#).scriptFontSize == 12.0)
        #expect(try decode(AppSettings.self, #"{"scriptFontSize":99}"#).scriptFontSize == 22.0)
        #expect(try decode(AppSettings.self, #"{"scriptFontSize":16.5}"#).scriptFontSize == 16.5)
        let defaults = try decode(AppSettings.self, "{}")
        #expect(defaults.hotkeys[.toggleFocusMode] == AppSettings.defaultHotkeys[.toggleFocusMode])
        #expect(defaults.syncSystemTimeZone)
        let noSync = try decode(AppSettings.self, #"{"syncSystemTimeZone":false}"#)
        #expect(!noSync.syncSystemTimeZone)

        let savedTZ = try decode(SavedTimeZone.self, #"{"originalTimeZone":"America/New_York","autoTimeZoneWasActive":true,"appliedTimeZone":"Europe/Bucharest"}"#)
        #expect(savedTZ.originalTimeZone == "America/New_York" && savedTZ.autoTimeZoneWasActive && savedTZ.appliedTimeZone == "Europe/Bucharest")
        #expect(try decode(SavedTimeZone.self, "{}").originalTimeZone == "")

        let legacyEval = try decode(EvalCase.self, #"{"kind":"detection","utteranceText":"Why?"}"#)
        #expect(!legacyEval.candidateRespondedSinceLastAnswer && legacyEval.language == "en")
        var modernEval = EvalCase(kind: .detection, title: "Follow-up")
        modernEval.candidateRespondedSinceLastAnswer = true
        modernEval.language = "de-DE"
        let roundTripped = try Store.decoder.decode(EvalCase.self, from: Store.encoder.encode(modernEval))
        #expect(roundTripped.candidateRespondedSinceLastAnswer && roundTripped.language == "de-DE")
    }
}
