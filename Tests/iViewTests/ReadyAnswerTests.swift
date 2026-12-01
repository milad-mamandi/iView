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
        let answers = ReadyAnswers.live(facts) + [ReadyAnswer(phase: .curveballs, prompt: "What's your greatest weakness?", answer: "I over-polish.")]
        #expect(ReadyAnswers.match("So where are you calling from today?", in: answers)?.answer == "I'm in Lisbon, Portugal.")
        #expect(ReadyAnswers.match("How's the weather over there?", in: answers)?.answer.contains("clear skies") == true)
        #expect(ReadyAnswers.match("What would you say is your greatest weakness?", in: answers)?.phase == .curveballs)
        #expect(ReadyAnswers.match("Design a rate limiter for our API", in: answers) == nil)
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
