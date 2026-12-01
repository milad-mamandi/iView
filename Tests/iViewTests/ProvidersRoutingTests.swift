import Testing
import Foundation
@testable import iView

struct ProviderFlavorTests {
    let request = LLMRequest(system: "s", messages: [.user("u")], maxTokens: 123, effort: .low, minimalLatency: true)

    @Test func eachVendorGetsTheParametersItAccepts() {
        let openai = OpenAIProvider(apiKey: "k", flavor: .openai).body(for: request, model: "gpt-5")
        #expect(openai["max_completion_tokens"] as? Int == 123 && openai["stream_options"] != nil && openai["reasoning_effort"] as? String == "minimal")
        for flavor in [OpenAIProvider.Flavor.mistral, .openrouter] {
            let body = OpenAIProvider(apiKey: "k", flavor: flavor).body(for: request, model: "m")
            #expect(body["max_tokens"] as? Int == 123)
            #expect(body["max_completion_tokens"] == nil && body["stream_options"] == nil && body["reasoning_effort"] == nil)
        }
        let xai = OpenAIProvider(apiKey: "k", flavor: .xai).body(for: request, model: "grok-4")
        #expect(xai["max_tokens"] as? Int == 123 && xai["stream_options"] != nil && xai["reasoning_effort"] == nil)
    }

    @Test func endpointsAndKeys() {
        #expect(OpenAIProvider.Flavor.openrouter.base.appendingPathComponent("chat/completions").absoluteString
                == "https://openrouter.ai/api/v1/chat/completions")
        #expect(OpenAIProvider.Flavor.ollama(URL(string: "http://localhost:11434")!).base.absoluteString == "http://localhost:11434/v1")
        for p in ProviderID.allCases where p != .ollama {
            #expect(p.secretKey?.provider == p, "\(p)")
        }
        #expect(SecretKey.deepgram.provider == nil)
    }
}

struct ModelRoutingTests {
    @Test func speedFirstDefaults() {
        let r = ModelRouting()
        #expect(r.tier(for: .smallTalk) == .fast && r.tier(for: .screening) == .fast)
        #expect(r.tier(for: .technical) == .balanced && r.tier(for: .behavioral) == .balanced)
        #expect(r.tier(for: .coding) == .deep && r.tier(for: .systemDesign) == .deep)
        var off = r
        off.auto = false
        #expect(off.tier(for: .screening) == .balanced && off.tier(for: .coding) == .deep && off.tier(for: .smallTalk) == .fast)
    }

    @Test func followUpsNeverDropATier() {
        let r = ModelRouting()
        #expect(Copilot.tier(for: .smallTalk, kind: .answer, isFollowUp: true, previous: .deep, routing: r) == .deep)
        #expect(Copilot.tier(for: .coding, kind: .answer, isFollowUp: true, previous: .fast, routing: r) == .deep)
        #expect(Copilot.tier(for: .smallTalk, kind: .answer, isFollowUp: false, previous: .deep, routing: r) == .fast)
        #expect(Copilot.tier(for: .coding, kind: .recap, isFollowUp: false, previous: nil, routing: r) == .balanced)
    }

    @Test func tiersMapToRolesAndBudgets() {
        #expect(AnswerPrompt.role(for: .fast, hasImages: false) == .fast)
        #expect(AnswerPrompt.role(for: .deep, hasImages: false) == .main)
        #expect(AnswerPrompt.role(for: .fast, hasImages: true) == .vision)
        let fast = AnswerPrompt.fullRequest(system: "s", user: "u", tier: .fast)
        let deep = AnswerPrompt.fullRequest(system: "s", user: "u", tier: .deep)
        #expect(fast.minimalLatency && fast.maxTokens == 4_000 && deep.effort == .medium && deep.maxTokens == 12_000)
    }

    @Test func overridesRoundTripAndTolerateUnknownModes() throws {
        var r = ModelRouting()
        r.tiers[.technical] = .deep
        let back = try Store.decoder.decode(ModelRouting.self, from: Store.encoder.encode(r))
        #expect(back.tier(for: .technical) == .deep)
        let lenient = try Store.decoder.decode(ModelRouting.self, from: Data(#"{"tiers":{"coding":"fast","newMode":"deep"}}"#.utf8))
        #expect(lenient.auto && lenient.tier(for: .coding) == .fast)
    }
}
