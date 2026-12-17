import Testing
import Foundation
@testable import iView

struct LocalFactsTests {
    @Test func geocoderPrefersTheProfilesCountryAndRegion() {
        let json = #"{"results":[{"name":"Paris","latitude":33.66,"longitude":-95.55,"country":"United States","country_code":"US","admin1":"Texas","timezone":"America/Chicago"},{"name":"Paris","latitude":48.85,"longitude":2.35,"country":"France","country_code":"FR","admin1":"Île-de-France","timezone":"Europe/Paris"}]}"#
        let fr = WeatherService.bestPlace(Data(json.utf8), region: "", country: "France")
        #expect(fr?.timeZone == "Europe/Paris")
        let tx = WeatherService.bestPlace(Data(json.utf8), region: "Texas", country: "USA")
        #expect(tx?.countryCode == "US")
        let abbr = WeatherService.bestPlace(Data(json.utf8), region: "TX", country: "United States")
        #expect(abbr?.countryCode == "US")
        let romania = #"{"results":[{"name":"Paris","latitude":23.5,"longitude":58.4,"country":"Oman","country_code":"OM","admin1":"Muscat","timezone":"Asia/Muscat"},{"name":"Bucharest","latitude":44.43,"longitude":26.10,"country":"Romania","country_code":"RO","admin1":"Bucuresti","timezone":"Europe/Bucharest"}]}"#
        #expect(WeatherService.bestPlace(Data(romania.utf8), region: "", country: "Romania")?.countryCode == "RO")
        #expect(WeatherService.bestPlace(Data(#"{"generationtime_ms":0.1}"#.utf8), region: "", country: "") == nil)
    }

    @Test func forecastBecomesASentence() throws {
        let json = #"{"current":{"temperature_2m":23.6,"weather_code":2},"daily":{"temperature_2m_max":[27.1],"temperature_2m_min":[17.8]}}"#
        let w = try #require(WeatherService.parseForecast(Data(json.utf8), unit: "°C"))
        var facts = LocalFacts(city: "Austin", region: "Texas", country: "USA", timeZone: "America/Chicago")
        facts.weather = w
        #expect(facts.weatherSentence() == "partly cloudy, about 24°C (high 27, low 18)")
        #expect(WeatherService.usesFahrenheit(country: "United States", code: nil) && !WeatherService.usesFahrenheit(country: "Canada", code: "CA"))
        let block = facts.promptBlock(Date(timeIntervalSince1970: 1_800_000_000))
        #expect(block.contains("Based in: Austin, Texas, USA") && block.contains("Weather today: partly cloudy") && block.contains("UTC-"))
    }
}

struct ReadyAnswerTests {
    @Test func introductionAvailableWithOrWithoutPrep() {
        #expect(!SessionContext().introduction.isEmpty)
        #expect(!SessionContext().hasPreparedIntroduction)
        var p = Profile()
        p.candidateName = "Jane"
        p.targetRole = "Engineer"
        #expect(SessionContext(profile: p).introduction.contains("Jane"))
        #expect(!SessionContext(profile: p).hasPreparedIntroduction)
        p.prep = PrepPack(pitch: "My prepared pitch")
        #expect(SessionContext(profile: p).hasPreparedIntroduction)
        #expect(SessionContext(profile: p).introduction == "My prepared pitch")
        p.readyAnswers = [.init(phase: .introduction, prompt: "Tell me about yourself", answer: "My edited introduction")]
        #expect(SessionContext(profile: p).hasPreparedIntroduction)
        #expect(SessionContext(profile: p).introduction == "My edited introduction")

        var altOnly = Profile()
        altOnly.readyAnswers = [.init(phase: .introduction, prompt: "Walk me through your resume", answer: "First paragraph.\n\nSecond paragraph.")]
        #expect(SessionContext(profile: altOnly).hasPreparedIntroduction)
        #expect(SessionContext(profile: altOnly).preparedIntroductionEntry?.title == "Walk me through your resume")
        #expect(SessionContext(profile: altOnly).introduction == "First paragraph.\n\nSecond paragraph.")
        #expect(SessionContext(profile: altOnly).alternateIntroductions.isEmpty)
    }

    @Test func effectiveLocalFactsWorkBeforeSessionStart() {
        #expect(SessionContext().effectiveLocalFacts == nil)
        #expect(SessionContext(profile: Profile()).effectiveLocalFacts == nil)
        var badZone = Profile()
        badZone.timeZone = "Not/ATimeZone"
        #expect(SessionContext(profile: badZone).effectiveLocalFacts == nil)
        var p = Profile()
        p.city = "Lisbon"
        p.country = "Portugal"
        let ctx = SessionContext(profile: p)
        #expect(ctx.effectiveLocalFacts?.place == "Lisbon, Portugal")
        #expect(ctx.effectiveLocalFacts?.zone?.identifier == "Europe/Lisbon")
        #expect(ctx.readyAnswers.contains { $0.phase == .opening && $0.answer == "I'm in Lisbon, Portugal." })
    }

    @Test func introductionPromptsAskForMultiParagraphScripts() {
        #expect(ReadyAnswers.system.contains(PromptLibrary.factRules))
        #expect(ReadyAnswers.system.contains(PromptLibrary.spokenVoiceRules))
        #expect(ReadyAnswers.system.contains("multi-paragraph"))
        #expect(ReadyAnswers.outputSpec.contains("60–90 second"))
        #expect(ReadyAnswers.outputSpec.contains("3–4 short paragraphs"))
        #expect(ReadyAnswers.outputSpec.contains("total years of experience"))
        #expect(ReadyAnswers.outputSpec.contains("general and high-level"))
        #expect(PrepGenerator.outputSpec.contains("3–4 short paragraphs"))
        #expect(PrepGenerator.outputSpec.contains("total years of experience"))
        #expect(PrepGenerator.outputSpec.contains("general and high-level"))
    }

    @Test func readyAnswersRequestAppliesSettingsAndLanguage() {
        var profile = Profile()
        profile.resumeText = "Backend developer"
        var settings = AppSettings()
        settings.answer.tone = .casual
        settings.answer.customInstructions = "Keep answers concrete"
        settings.language = "de-DE"
        let req = ReadyAnswers.request(profile: profile, settings: settings)
        let userText = req.messages.last?.text ?? ""
        #expect(userText.contains("Tone: casual."))
        #expect(userText.contains("Keep answers concrete"))
        #expect(userText.contains("Answer in German"))
        #expect(!ReadyAnswers.source(profile).contains("Keep answers concrete"))
    }

    let facts: LocalFacts = {
        var f = LocalFacts(city: "Lisbon", region: "", country: "Portugal", timeZone: "Europe/Lisbon")
        f.weather = LocalFacts.Weather(summary: "clear skies", temperature: 21, high: 24, low: 15, unit: "°C", fetchedAt: Date())
        return f
    }()

    @Test func liveAnswersComeFromLocationTimeAndWeather() {
        let live = ReadyAnswers.live(facts)
        #expect(live.allSatisfy { $0.phase == .opening && $0.live })
        #expect(live.contains { $0.answer == "I'm in Lisbon, Portugal." })
        #expect(live.contains { $0.answer.contains("clear skies, about 21°C") })
    }

    @Test func matchesPhrasingsButNotUnrelatedQuestions() {
        let answers = ReadyAnswers.live(facts) + [
            ReadyAnswer(phase: .introduction, prompt: "Tell me about yourself", answer: "I'm Jane."),
            ReadyAnswer(phase: .curveballs, prompt: "What's your greatest weakness?", answer: "I over-polish."),
        ]
        #expect(ReadyAnswers.match("So where are you calling from today?", in: answers)?.answer == "I'm in Lisbon, Portugal.")
        #expect(ReadyAnswers.match("What time is it there right now?", in: answers)?.answer.contains("here,") == true)
        #expect(ReadyAnswers.match("How's the weather over there?", in: answers)?.answer.contains("clear skies") == true)
        #expect(ReadyAnswers.match("Can you tell me about yourself?", in: answers)?.answer == "I'm Jane.")
        #expect(ReadyAnswers.match("What would you say is your greatest weakness?", in: answers)?.phase == .curveballs)
        #expect(ReadyAnswers.match("Design a rate limiter for our API", in: answers) == nil)
        // Single-content-word prompts must not hijack unrelated behavioral or technical questions.
        #expect(ReadyAnswers.match("Tell me about a time you failed", in: answers) == nil)
        #expect(ReadyAnswers.match("What's the time complexity?", in: answers) == nil)
        #expect(ReadyAnswers.match("Did you build it yourself?", in: answers) == nil)
        #expect(ReadyAnswers.match("Design a weather API", in: answers) == nil)
        // Mode gating blocks opening/introduction ready answers in incompatible modes.
        #expect(ReadyAnswers.match("What time is it there?", in: answers, mode: .coding) == nil)
        #expect(ReadyAnswers.match("What time is it there?", in: answers, mode: .smallTalk)?.phase == .opening)
    }

    @Test func phaseFollowsTheConversation() {
        #expect(InterviewPhase.current(lastMode: nil, elapsed: 30) == .opening)
        #expect(InterviewPhase.current(lastMode: nil, elapsed: 600) == .introduction)
        #expect(InterviewPhase.current(lastMode: .salary, elapsed: 900) == .logistics)
        #expect(InterviewPhase.current(lastMode: .coding, elapsed: 900) == .background)
        #expect(InterviewPhase.current(lastMode: .reverseQuestions, elapsed: 2400) == .closing)
    }

    @Test func generatorParsesAndPromptsAreRegistered() async throws {
        var p = Profile()
        p.resumeText = "Senior engineer at Acme"
        p.city = "Lisbon"
        let llm = FakeLLM(delay: .zero, responder: { _, req in
            #expect(req.messages.last?.text.contains("Lisbon") == true)
            return #"{"readyAnswers":[{"phase":"curveballs","prompt":"Why should we hire you?","answer":"Because…"},{"phase":"nope","prompt":"","answer":""}]}"#
        })
        let out = try await ReadyAnswers.generate(profile: p, settings: AppSettings(), llm: llm)
        #expect(out.map(\.prompt) == ["Why should we hire you?"])
        #expect(PromptRegistry.text("ready.system") != nil && PromptRegistry.text("ready.output") != nil)
    }

    @Test func profileKeepsLocationAndReadyAnswers() throws {
        var p = Profile()
        p.city = "Lisbon"; p.country = "Portugal"
        p.readyAnswers = [ReadyAnswer(phase: .closing, prompt: "Any questions?", answer: "Yes…")]
        let back = try Store.decoder.decode(Profile.self, from: Store.encoder.encode(p))
        #expect(back.city == "Lisbon" && back.readyAnswers.first?.phase == .closing)
        #expect(back.brief().contains("Based in: Lisbon, Portugal"))
        let old = try Store.decoder.decode(Profile.self, from: Data(#"{"name":"Old"}"#.utf8))
        #expect(old.readyAnswers.isEmpty && old.city.isEmpty)
    }
}

extension DataFolderTests {
@MainActor
@Suite struct ReadyAnswerFlowTests {
    @Test func micHighlightsTheIntroductionAndClearsWhenLeaving() {
        useFreshDataDir()
        let app = AppState()
        app.overlayPage = .introduction
        let text = app.sessionContext.introduction
        let phrase = SpokenPhrase.words(in: text).prefix(4).joined(separator: " ")
        app.transcript.apply(.interim(phrase), from: .interviewer)
        #expect(app.referencePhrase == nil)
        app.transcript.apply(.interim(phrase), from: .me)
        #expect(app.referencePhrase?.words == 0..<4)
        app.overlayPage = .facts
        #expect(app.referencePhrase == nil)
    }

    @Test func micHighlightsMultiParagraphIntroduction() {
        useFreshDataDir()
        let app = AppState()
        var p = Profile()
        p.readyAnswers = [ReadyAnswer(phase: .introduction, prompt: "Tell me about yourself",
                                      answer: "First paragraph covers my current backend leadership role.\n\nSecond paragraph highlights scaling payments reliability by forty percent.")]
        _ = app.profiles.add(p)
        app.settings.activeProfileID = p.id
        #expect(app.sessionContext.introductionParagraphs.count == 2)
        app.overlayPage = .introduction
        app.transcript.apply(.final("First paragraph covers my current backend leadership role."), from: .me)
        #expect(app.referenceCovered == [0])
        app.transcript.apply(.interim("highlights scaling payments reliability"), from: .me)
        #expect(app.referencePhrase?.point == 1)
        #expect(!app.referenceCovered.contains(1))
        app.overlayPage = .answer
        #expect(app.referencePhrase == nil && app.referenceCovered.isEmpty)
        app.overlayPage = .introduction
        #expect(app.referenceCovered == [0])

        var p2 = Profile()
        p2.city = "Lisbon"
        p2.country = "Portugal"
        p2.readyAnswers = [ReadyAnswer(phase: .opening, prompt: "How are you?", answer: "Doing great thanks, happy to be here today.")]
        _ = app.profiles.add(p2)
        app.settings.activeProfileID = p2.id
        app.overlayPage = .facts
        app.readyPhase = .opening
        app.transcript.apply(.final("Doing great thanks happy to be here today"), from: .me)
        #expect(app.referenceCovered == [0])

        // Async weather or minute ticks change scripts on .facts; existing read progress carries over.
        app.localFacts = LocalFacts(city: "Lisbon", region: "", country: "Portugal",
                                    weather: .init(summary: "Sunny", temperature: 22, unit: "°C", fetchedAt: Date()))
        app.transcript.apply(.final("Checking in from Lisbon"), from: .me)
        #expect(app.referenceCovered.contains(0))
    }

    @Test func switchingProfileWhileIdleClearsStaleLocalFacts() {
        useFreshDataDir()
        let app = AppState()
        app.settings.fetchWeather = false
        var a = Profile(); a.city = "Berlin"; a.country = "Germany"
        var b = Profile(); b.city = "Lisbon"; b.country = "Portugal"
        _ = app.profiles.add(a); _ = app.profiles.add(b)
        app.settings.activeProfileID = a.id
        app.refreshLocalFacts()
        #expect(app.localFacts?.city == "Berlin")
        app.settings.activeProfileID = b.id
        #expect(app.localFacts == nil)
        #expect(app.sessionContext.effectiveLocalFacts?.city == "Lisbon")
    }

    @Test func aMatchingQuestionShowsTheReadyAnswerInstantly() async throws {
        useFreshDataDir()
        let app = AppState()
        var p = Profile()
        p.resumeText = "Engineer"
        p.city = "Lisbon"; p.country = "Portugal"
        p.readyAnswers = [ReadyAnswer(phase: .curveballs, prompt: "What's your greatest weakness?", answer: "I over-polish my work.")]
        _ = app.profiles.add(p)
        app.settings.activeProfileID = p.id
        app.settings.fetchWeather = false
        app.llmOverride = FakeLLM(delay: .zero)
        app.refreshLocalFacts()
        app.copilot.startAnswer(question: "What would you say is your greatest weakness?", mode: .behavioral, isFollowUp: false)
        #expect(app.copilot.current?.instant == "I over-polish my work.") // before any model call returns
        app.copilot.startAnswer(question: "Where are you based?", mode: .smallTalk, isFollowUp: false)
        #expect(app.copilot.current?.instant == "I'm in Lisbon, Portugal.")
        #expect(app.copilot.answerPrompt(app.settings).user(question: "q", mode: .smallTalk, isFollowUp: false).contains("## RIGHT NOW"))
        // Let the streams finish before the app state goes away (the copilot holds it unowned).
        try await waitUntil { app.copilot.current?.isActive == false }
        app.copilot.cancelAll()
    }
}
}

struct ProfileAutofillTests {
    @Test func fillsOnlyEmptyFields() {
        var p = ProfileAutofill.draft(resume: ("Jane_Doe_CV.pdf", "Jane Doe, Lisbon"), job: "Senior Engineer at Acme", extras: [("brief.txt", "x")], notes: "second round")
        #expect(p.name == "New profile" && p.extraDocs.map(\.name) == ["brief.txt", "Notes"])
        p.targetRole = "Staff Engineer" // typed by you: kept
        let f = ProfileAutofill.Fields(profileName: "Acme – Senior Engineer", candidateName: "Jane Doe", targetRole: "Senior Engineer",
                                       company: "Acme", city: "Lisbon", region: "", country: "Portugal", stage: "systemDesign")
        ProfileAutofill.apply(f, to: &p)
        #expect(p.name == "Acme – Senior Engineer" && p.candidateName == "Jane Doe" && p.company == "Acme")
        #expect(p.targetRole == "Staff Engineer" && p.city == "Lisbon" && p.country == "Portugal" && p.stage == .systemDesign)
        #expect(PromptRegistry.text("profile.autofill") != nil)
    }
}

extension DataFolderTests {
@MainActor
@Suite struct QuickProfileFlowTests {
    @Test func aResumeIsEnoughToGetAReadyProfile() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .zero, responder: { _, req in
            if req.system == ProfileAutofill.system {
                return #"{"profileName":"Acme – Backend","candidateName":"Jane Doe","targetRole":"Backend Engineer","company":"Acme","city":"Lisbon","region":"","country":"Portugal","stage":"general"}"#
            }
            if req.system == ReadyAnswers.system {
                return #"{"readyAnswers":[{"phase":"introduction","prompt":"Tell me about yourself","answer":"I'm Jane…"}]}"#
            }
            return "{}"
        })
        let id = app.createQuickProfile(resume: ("cv.pdf", "Jane Doe — Backend Engineer — Lisbon, Portugal"), job: "We're hiring at Acme",
                                        jobURL: "", extras: [], notes: "")
        #expect(app.settings.activeProfileID == id)
        try await waitUntil { app.profiles.profile(id)?.readyAnswers.isEmpty == false }
        let p = try #require(app.profiles.profile(id))
        #expect(p.name == "Acme – Backend" && p.city == "Lisbon" && p.company == "Acme" && p.jobDescription == "We're hiring at Acme")
        #expect(p.readyAnswers.first?.prompt == "Tell me about yourself")
        try await waitUntil { app.setupInProgress.isEmpty && app.readyInProgress.isEmpty }
    }
}
}

extension DataFolderTests {
@MainActor
@Suite struct ProfileSwitchTests {
    @Test func olderSavedAnswersAreCheckedAgainstRecordedJobInputs() async throws {
        useFreshDataDir()
        let app = AppState()
        var before = Profile()
        before.company = "First company"
        before.readyAnswers = [.init(phase: .introduction, prompt: "Why here?", answer: "First company builds tools.")]
        var current = before
        current.company = "Next company"
        _ = app.profiles.add(current)
        let record = SessionRecord(startedAt: Date(), endedAt: Date(), profileID: current.id, profileName: before.name,
                                   role: before.targetRole, company: before.company, language: "en-US",
                                   utterances: [], answers: [], ledger: [])
        app.sessions.save(record)
        let tracer = Tracer(sessionID: record.id)
        tracer.log(TraceType.sessionStart, ["profile": .string(tracer.blob(try #require(before.json)))])
        tracer.close()
        await app.checkPreparationHistory(for: current.id)
        let checked = try #require(app.profiles.profile(current.id))
        #expect(checked.readyNeedsRefresh)
        #expect(checked.readyAnswers == current.readyAnswers)
    }

    @Test func editingTheActiveProfileRefreshesLocalFactsAndFlagsLegacyReadyAnswers() {
        useFreshDataDir()
        let app = AppState()
        app.settings.fetchWeather = false
        var p = Profile()
        p.city = "Berlin"
        p.readyAnswers = [.init(phase: .introduction, prompt: "Introduce yourself", answer: "Hi")]
        _ = app.profiles.add(p)
        app.settings.activeProfileID = p.id
        app.isRunning = true
        p.city = "Lisbon"
        app.profiles.update(p)
        #expect(app.localFacts?.city == "Lisbon")
        #expect(app.activeProfile?.readyNeedsRefresh == true)
        #expect(app.activeProfile?.readyAnswers == p.readyAnswers)
    }

    @Test func switchingProfileMidInterviewKeepsClaimsAndSwapsContext() async throws {
        useFreshDataDir()
        let app = AppState()
        app.llmOverride = FakeLLM(delay: .zero)
        app.transcriber.audioEnabled = false
        app.settings.fetchWeather = false
        var a = Profile(); a.name = "Wrong job"; a.city = "Berlin"
        a.prep = PrepPack(ledger: [LedgerFact(topic: "old", detail: "Old prep fact", invented: true)])
        var b = Profile(); b.name = "Right job"; b.city = "Lisbon"
        b.prep = PrepPack(ledger: [LedgerFact(topic: "new", detail: "New prep fact", invented: true)])
        _ = app.profiles.add(a); _ = app.profiles.add(b)
        app.settings.activeProfileID = a.id
        app.startSession()
        try await waitUntil { app.transcriber.running }
        app.copilot.startAnswer(question: "Tell me about a project", mode: .behavioral, isFollowUp: false)
        try await waitUntil { app.copilot.current?.status == .done }
        let claim = try #require(app.copilot.ledger.first { $0.detail.contains("team of five") })

        app.settings.activeProfileID = b.id // picked from the overlay mid-interview
        let details = app.copilot.ledger.map(\.detail)
        #expect(details.contains("New prep fact") && !details.contains("Old prep fact"))
        #expect(details.contains(claim.detail)) // what was already said stays
        #expect(app.localFacts?.city == "Lisbon")
        app.copilot.startAnswer(question: "Why this job?", mode: .motivation, isFollowUp: false)
        try await waitUntil { app.copilot.current?.status == .done }

        let id = try #require(app.currentSessionID)
        app.stopSession()
        try await waitUntil { app.currentSessionID == nil }
        let record = try #require(app.sessions.session(id))
        #expect(record.profileName == "Right job")
        let tl = TraceTimeline.load(id)
        #expect(tl.events.contains { $0["action"]?.string == "profileChanged" })
        // Replay rebuilds each answer from the profile it was written for.
        let cases = Replayer.answerCases(RecordedSession(record: record, timeline: tl), flaggedOnly: false)
        #expect(cases.map { $0.prompt.profile?.name } == ["Wrong job", "Right job"])
        #expect(cases[1].prompt.ledger.contains { $0.detail == "New prep fact" })
    }
}
}
