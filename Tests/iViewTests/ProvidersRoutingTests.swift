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

    @Test func fastRequestsTurnReasoningDownOnOpenRouter() {
        let router = OpenAIProvider(apiKey: "k", flavor: .openrouter)
        // Claude Haiku and DeepSeek V4.1 Flash disable reasoning on OpenRouter for latency-sensitive requests.
        #expect(router.body(for: request, model: "anthropic/claude-haiku-5.5")["reasoning"] as? [String: Bool] == ["enabled": false])
        #expect(router.body(for: request, model: "Anthropic/Claude-Haiku-5.5")["reasoning"] as? [String: Bool] == ["enabled": false])
        #expect(router.body(for: request, model: "deepseek/deepseek-v4.1-flash")["reasoning"] as? [String: Bool] == ["enabled": false])
        #expect(router.body(for: request, model: "DeepSeek/DeepSeek-V4.1-Flash-1017")["reasoning"] as? [String: Bool] == ["enabled": false])
        // Other models keep their default on minimalLatency until verified.
        for model in ["google/gemini-3-flash", "openai/o3", "openai/gpt-5-mini", "anthropic/claude-sonnet-5.5"] {
            #expect(router.body(for: request, model: model)["reasoning"] == nil, "\(model)")
        }
        // Non-minimalLatency calls send effort on verified Anthropic/DeepSeek models, and other vendors stay nil.
        var full = request
        full.minimalLatency = false
        for model in ["anthropic/claude-haiku-5.5", "anthropic/claude-sonnet-5.5", "anthropic/claude-opus-5.5", "deepseek/deepseek-v4.1-flash"] {
            #expect(router.body(for: full, model: model)["reasoning"] as? [String: String] == ["effort": "low"], "\(model)")
        }
        var medium = full
        medium.effort = .medium
        #expect(router.body(for: medium, model: "deepseek/deepseek-v4.1-flash")["reasoning"] as? [String: String] == ["effort": "medium"])
        for model in ["google/gemini-3-flash", "openai/o3", "openai/gpt-5-mini"] {
            #expect(router.body(for: full, model: model)["reasoning"] == nil, "\(model)")
        }
        #expect(OpenAIProvider(apiKey: "k", flavor: .mistral).body(for: request, model: "claude-haiku")["reasoning"] == nil)
        #expect(OpenAIProvider(apiKey: "k", flavor: .deepseek).body(for: full, model: "deepseek-v4.1-flash")["reasoning"] == nil)
    }

    @Test func openRouterCachesSystemPromptForAnthropicModels() {
        let router = OpenAIProvider(apiKey: "k", flavor: .openrouter)
        for model in ["anthropic/claude-sonnet-5.5", "anthropic/claude-haiku-5.5", "Anthropic/Claude-Opus-5.5"] {
            let body = router.body(for: request, model: model)
            let messages = body["messages"] as? [[String: Any]]
            #expect(messages?.first?["role"] as? String == "system")
            let blocks = messages?.first?["content"] as? [[String: Any]]
            #expect(blocks?.count == 1, "\(model)")
            #expect(blocks?.first?["type"] as? String == "text")
            #expect(blocks?.first?["text"] as? String == "s")
            #expect((blocks?.first?["cache_control"] as? [String: String]) == ["type": "ephemeral"])
        }

        // Empty system prompt stays a plain string rather than sending an empty cached block.
        let emptySystem = LLMRequest(system: "", messages: [.user("u")], maxTokens: 123, effort: .low, minimalLatency: true)
        let emptyBody = router.body(for: emptySystem, model: "anthropic/claude-sonnet-5.5")
        let emptyMessages = emptyBody["messages"] as? [[String: Any]]
        #expect(emptyMessages?.first?["content"] as? String == "")

        // Non-Anthropic models on OpenRouter and non-OpenRouter flavors keep plain string system content.
        for model in ["deepseek/deepseek-v4.1-flash", "openai/gpt-5", "google/gemini-2.5-flash"] {
            let msgs = router.body(for: request, model: model)["messages"] as? [[String: Any]]
            #expect(msgs?.first?["content"] as? String == "s", "\(model)")
        }
        for flavor in [OpenAIProvider.Flavor.openai, .mistral, .deepseek] {
            let msgs = OpenAIProvider(apiKey: "k", flavor: flavor).body(for: request, model: "anthropic/claude-sonnet-5.5")["messages"] as? [[String: Any]]
            #expect(msgs?.first?["content"] as? String == "s")
        }
    }

    @Test func anEmptyReplySaysSo() {
        struct Out: Decodable { var ok: Bool }
        #expect(throws: LLMError.self) { try JSONExtract.decode(Out.self, from: "") }
        do { _ = try JSONExtract.decode(Out.self, from: "") } catch { #expect(error.localizedDescription.contains("empty reply")) }
        #expect((try? JSONExtract.decode(Out.self, from: #"Sure: {"ok": true}"#))?.ok == true)
    }

    @Test func endpointsAndKeys() {
        #expect(OpenAIProvider.Flavor.openrouter.base.appendingPathComponent("chat/completions").absoluteString
                == "https://openrouter.ai/api/v1/chat/completions")
        #expect(OpenAIProvider.Flavor.ollama(URL(string: "http://localhost:11434")!).base.absoluteString == "http://localhost:11434/v1")
        #expect(OpenAIProvider.Flavor.ollama(URL(string: "http://localhost:11434/v1")!).base.absoluteString == "http://localhost:11434/v1")
        #expect(LLMService.normalizedOllamaURL("localhost:11434/v1").absoluteString == "http://localhost:11434")

        // Gemini thinkingBudget: 0 only on 2.5+ flash, never on pro.
        let gemini = GeminiProvider(apiKey: "k")
        let proBody = gemini.body(for: request, model: "gemini-2.5-pro")
        #expect((proBody["generationConfig"] as? [String: Any])?["thinkingConfig"] == nil)
        let flashBody = gemini.body(for: request, model: "gemini-2.5-flash")
        #expect(((flashBody["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Int])?["thinkingBudget"] == 0)

        // OpenAI o-series models get "low" instead of "minimal" on minimalLatency.
        let o3 = OpenAIProvider(apiKey: "k", flavor: .openai).body(for: request, model: "o3")
        #expect(o3["reasoning_effort"] as? String == "low")
        let nonReasoning = OpenAIProvider(apiKey: "k", flavor: .openai).body(for: request, model: "omni-moderation-latest")
        #expect(nonReasoning["reasoning_effort"] == nil)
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
        #expect(r.tier(for: .coding) == .deep && r.tier(for: .aiCoding) == .deep && r.tier(for: .debugging) == .deep && r.tier(for: .systemDesign) == .deep)
        var off = r
        off.auto = false
        #expect(off.tier(for: .screening) == .balanced && off.tier(for: .coding) == .deep && off.tier(for: .debugging) == .deep && off.tier(for: .smallTalk) == .fast)
        #expect(r.tier(for: .aiTools) == .balanced && r.tier(for: .assessment) == .balanced)
    }

    @Test func followUpsNeverDropATier() {
        let r = ModelRouting()
        #expect(AnswerPrompt.tier(for: .smallTalk, kind: .answer, isFollowUp: true, previous: .deep, routing: r) == .deep)
        #expect(AnswerPrompt.tier(for: .coding, kind: .answer, isFollowUp: true, previous: .fast, routing: r) == .deep)
        #expect(AnswerPrompt.tier(for: .smallTalk, kind: .answer, isFollowUp: false, previous: .deep, routing: r) == .fast)
        #expect(AnswerPrompt.tier(for: .coding, kind: .recap, isFollowUp: false, previous: nil, routing: r) == .balanced)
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

/// `AnswerPrompt.plan`: the one place that decides tier, role, the instant line and the requests.
@Suite struct AnswerPlanTests {
    func prompt(twoStage: Bool = true) -> AnswerPrompt {
        var s = AppSettings()
        s.twoStageAnswers = twoStage
        return AnswerPrompt(profile: nil, settings: s, ledger: [], conversation: "INTERVIEWER: q", retriever: Retriever(profile: nil))
    }

    @Test func instantLineOnlyWhenItHelps() {
        let p = prompt()
        #expect(p.plan(question: "Tell me about a conflict", mode: .behavioral, isFollowUp: false, previousTier: nil).instant != nil)
        #expect(p.plan(question: "Debug this race condition", mode: .debugging, isFollowUp: false, previousTier: nil).instant != nil)
        #expect(p.plan(question: "What if two threads write at once?", mode: .debugging, isFollowUp: true, previousTier: .deep).instant == nil)
        #expect(p.plan(question: "How are you?", mode: .smallTalk, isFollowUp: false, previousTier: nil).instant == nil) // fast tier
        #expect(p.plan(question: "q", mode: .assessment, isFollowUp: false, previousTier: nil).instant == nil)
        #expect(p.plan(question: "q", mode: .behavioral, isFollowUp: false, previousTier: nil, hasReadyAnswer: true).instant == nil)
        #expect(p.plan(question: "Recap", mode: .general, kind: .recap, isFollowUp: false, previousTier: nil).instant == nil)
        #expect(prompt(twoStage: false).plan(question: "q", mode: .behavioral, isFollowUp: false, previousTier: nil).instant == nil)
    }

    @Test func resumeFollowUpsSkipTheOpenerAndUseFastUnlessOverridden() {
        let plan = prompt().plan(question: "What was your role?", mode: .resumeDeepDive, isFollowUp: true, previousTier: .deep)
        #expect(plan.role == .fast && plan.instant == nil)
        let complex = prompt().plan(question: "Why did you choose the smaller model?", mode: .resumeDeepDive, isFollowUp: true, previousTier: .balanced)
        #expect(complex.role == .main && complex.instant == nil)
        let multipart = prompt().plan(question: "What bottleneck did you find, and how did you prove the fix worked?",
                                      mode: .resumeDeepDive, isFollowUp: true, previousTier: .deep)
        #expect(multipart.tier == .deep)
        var routing = ModelRouting()
        routing.tiers[.resumeDeepDive] = .balanced
        #expect(AnswerPrompt.tier(for: .resumeDeepDive, kind: .answer, isFollowUp: true, previous: .deep, routing: routing) == .balanced)
        #expect(prompt().plan(question: "Design the cache", mode: .systemDesign, isFollowUp: true, previousTier: .balanced).instant == nil)
    }

    @Test func followUpsKeepTheirTierAndRefineKeepsTheModel() {
        let p = prompt()
        let followUp = p.plan(question: "Why that cache?", mode: .smallTalk, isFollowUp: true, previousTier: .deep)
        #expect(followUp.tier == .deep && followUp.role == .main && followUp.full.maxTokens == 12_000)
        let fast = p.plan(question: "Where are you based?", mode: .smallTalk, isFollowUp: false, previousTier: .deep)
        #expect(fast.tier == .fast && fast.role == .fast)
        let refine = fast.refineRequest(previous: "Berlin.", instruction: "shorter")
        #expect(refine.maxTokens == fast.full.maxTokens && refine.minimalLatency == fast.full.minimalLatency)
        #expect(refine.messages.count == 3 && refine.messages[2].text.contains("shorter"))
        let screen = p.plan(question: "Solve", mode: .coding, kind: .screen, isFollowUp: false, previousTier: nil,
                            images: [LLMImage(data: Data([1]))])
        #expect(screen.role == .vision && screen.refineRequest(previous: "x", instruction: "y").messages[0].images.count == 1)
        #expect(screen.full.effort == .medium && screen.full.maxTokens == 12_000)

        let hint = p.plan(question: "Screen · Next hint", mode: ScreenTask.hint.defaultMode, kind: .screen, isFollowUp: false,
                          previousTier: nil, extra: ScreenTask.hint.instruction,
                          images: [LLMImage(data: Data([1]))],
                          budgetOverride: ScreenTask.hint.budgetOverride,
                          includeModePlaybook: ScreenTask.hint.usesModePlaybook)
        #expect(hint.role == .vision && hint.full.effort == .low && hint.full.maxTokens == 1_500)

        let design = p.plan(question: "Screen · Architecture / Draw", mode: ScreenTask.design.defaultMode, kind: .screen, isFollowUp: false,
                            previousTier: nil, extra: ScreenTask.design.instruction,
                            images: [LLMImage(data: Data([1]))],
                            budgetOverride: ScreenTask.design.budgetOverride,
                            includeModePlaybook: ScreenTask.design.usesModePlaybook)
        #expect(design.role == .vision && design.full.effort == .low && design.full.maxTokens == 4_000)
        #expect(!design.user.contains("## 1 · Clarify"))
        #expect(ScreenTask.design.defaultMode == .systemDesign)
        #expect(PromptRegistry.text("screen.design") == ScreenTask.design.instruction)

        let nextPrompt = p.plan(question: "Screen · Next prompt", mode: ScreenTask.prompt.defaultMode, kind: .screen,
                                isFollowUp: false, previousTier: nil, extra: ScreenTask.prompt.instruction,
                                images: [LLMImage(data: Data([1]))],
                                budgetOverride: ScreenTask.prompt.budgetOverride,
                                includeModePlaybook: ScreenTask.prompt.usesModePlaybook)
        #expect(nextPrompt.role == .vision && nextPrompt.full.effort == .low && nextPrompt.full.maxTokens == 2_000)
        #expect(ScreenTask.prompt.defaultMode == .aiCoding)
        #expect(PromptRegistry.text("screen.prompt") == ScreenTask.prompt.instruction)

        var goSettings = AppSettings()
        goSettings.codingLanguage = "Go"
        let goPrompt = AnswerPrompt(profile: nil, settings: goSettings, ledger: [], conversation: "", retriever: Retriever(profile: nil))
        let analyze = goPrompt.plan(question: "Screen · Analyze", mode: ScreenTask.analyze.defaultMode, kind: .screen,
                                    isFollowUp: false, previousTier: nil, extra: ScreenTask.analyze.instruction,
                                    images: [LLMImage(data: Data([1]))],
                                    includeModePlaybook: ScreenTask.analyze.usesModePlaybook)
        #expect(analyze.user.contains("Preferred coding language for any code block: Go."))
        #expect(!analyze.user.contains("## MODE:"))

        let solve = goPrompt.plan(question: "Screen · Solve", mode: ScreenTask.solve.defaultMode, kind: .screen,
                                  isFollowUp: false, previousTier: nil, extra: ScreenTask.solve.instruction,
                                  images: [LLMImage(data: Data([1]))],
                                  includeModePlaybook: ScreenTask.solve.usesModePlaybook)
        #expect(solve.user.contains("## MODE: Coding"))
    }

    @Test func instantRequestOmitsPlaybookAndContinuesCleanly() throws {
        let p = prompt()
        let plan = p.plan(question: "Tell me about a conflict", mode: .behavioral, isFollowUp: false, previousTier: nil)
        let instantPrompt = try #require(plan.instant?.messages.first?.text)
        #expect(!instantPrompt.contains("## MODE:"))
        #expect(!instantPrompt.contains("CARL"))
        #expect(instantPrompt.contains(AnswerPrompt.instantInstruction))

        let cont = plan.continueFromInstantRequest(instant: "At Acme two teams wanted opposite thresholds.",
                                                   question: "Tell me about a conflict and how you resolved it?")
        let lastMsg = try #require(cont.messages.last?.text)
        #expect(cont.messages.count == 3)
        #expect(lastMsg.contains("THE FULL QUESTION: Tell me about a conflict and how you resolved it?"))
        #expect(lastMsg.contains("At Acme two teams wanted opposite thresholds."))
    }
}

extension ReplayerTests {
    @Test func replayedFollowUpsKeepThePreviousTier() {
        var b = TraceBuilder()
        b.utterance(.interviewer, "Design a URL shortener", from: 1, to: 3)
        let first = b.answer(at: 4, question: "Design a URL shortener")
        b.utterance(.interviewer, "Where are you based by the way?", from: 30, to: 32)
        let second = b.answer(at: 33, question: "Where are you based by the way?")
        b.add(TraceType.detectResult, at: 33, ["action": "answered", "answer": .id(second), "isFollowUp": true])
        var r = RecordedSession(record: nil, timeline: b.timeline).record
        // An older trace without tiers: the record's tier fills in.
        r.answers = r.answers.map { a in var a = a; if a.id == first { a.tier = .deep }; return a }
        let c = Replayer.answerCases(RecordedSession(record: r, timeline: b.timeline), flaggedOnly: false).first { $0.answer.id == second }
        #expect(c?.previousTier == .deep && c?.tier == .deep)
        #expect(EvalCase.answer(c!, wanted: "", record: r).answerPlan.tier == .deep)
    }

    @Test func fromInstantAnswerUpdateReplaysWithContinuationPrompt() {
        var b = TraceBuilder()
        b.utterance(.interviewer, "How would you scale reads across regions?", from: 1, to: 3)
        let id = b.answer(at: 4, question: "How would you scale reads")
        let openingHash = b.blob("I'd start with regional read replicas.")
        b.add(TraceType.answerUpdate, at: 6, answer: id, [
            "question": "How would you scale reads across regions?",
            "previous": openingHash,
            "partial": true,
            "fromInstant": true,
        ])
        let r = RecordedSession(record: nil, timeline: b.timeline).record
        let c = Replayer.answerCases(RecordedSession(record: r, timeline: b.timeline), flaggedOnly: false).first { $0.answer.id == id }
        #expect(c?.update?.fromInstant == true)
        #expect(c?.request.messages.last?.text.contains("I'd start with regional read replicas.") == true)
        #expect(c?.request.messages.last?.text.contains("THE FULL QUESTION: How would you scale reads across regions?") == true)
    }
}

struct ModelPresetTests {
    @Test func presetsMatchAndApplyWithoutDisturbingOtherSettings() {
        var settings = AppSettings()
        #expect(ModelPreset.standard.models == settings.models)
        #expect(ModelPreset.matching(settings.models) == .standard)

        let expectedIntro = ModelRef(provider: .openrouter, model: "deepseek/deepseek-v4.1-flash")
        for role in ModelRole.allCases {
            #expect(ModelPreset.introBudget.models[role] == expectedIntro)
        }

        settings.routing.auto = false
        settings.answer.tone = .friendly
        ModelPreset.introBudget.apply(to: &settings)
        #expect(ModelPreset.matching(settings.models) == .introBudget)
        #expect(!settings.routing.auto && settings.answer.tone == .friendly)

        // Customizing any single role returns nil from matching.
        settings.models[.vision] = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")
        #expect(ModelPreset.matching(settings.models) == nil)
    }

    @Test func switchingToPresetPreservesCustomModels() {
        var settings = AppSettings()
        #expect(settings.customModels == nil && !settings.hasSavedCustomModels)

        // Switching between built-in presets does not fabricate a custom profile.
        ModelPreset.introBudget.apply(to: &settings)
        #expect(settings.customModels == nil && !settings.hasSavedCustomModels)

        // Customizing a role then switching to Default saves the custom models.
        let customMain = ModelRef(provider: .openai, model: "gpt-5")
        settings.models[.main] = customMain
        let firstCustom = settings.models
        ModelPreset.standard.apply(to: &settings)
        #expect(ModelPreset.matching(settings.models) == .standard)
        #expect(settings.hasSavedCustomModels && settings.customModels == firstCustom)

        // Switching to another built-in preset keeps the saved custom models intact.
        ModelPreset.introBudget.apply(to: &settings)
        #expect(settings.customModels == firstCustom)

        // Restoring Custom brings back the saved models.
        let restored = settings.applyCustomModels()
        #expect(restored)
        #expect(settings.models == firstCustom)
        #expect(ModelPreset.matching(settings.models) == nil)

        // Editing while on Custom is not overwritten by applyCustomModels(), and becomes the saved
        // custom set next time a built-in preset is chosen.
        settings.models[.fast] = ModelRef(provider: .gemini, model: "gemini-3-flash")
        let editedCustom = settings.models
        let unchanged = settings.applyCustomModels()
        #expect(!unchanged)
        #expect(settings.models == editedCustom)

        ModelPreset.standard.apply(to: &settings)
        #expect(settings.customModels == editedCustom)
    }

    @Test func modelNameShortStripsVendorAndClaudePrefix() {
        #expect(ModelName.short("claude-sonnet-5-5") == "sonnet-5-5")
        #expect(ModelName.short("anthropic/claude-haiku-5.5") == "haiku-5.5")
        #expect(ModelName.short("deepseek/deepseek-v4.1-flash") == "deepseek-v4.1-flash")
        #expect(ModelName.short("gpt-5") == "gpt-5")
    }

    @Test func anthropicCachesPenultimateMessageOnMultiTurnRequests() {
        let provider = AnthropicProvider(apiKey: "k")
        let single = provider.body(for: LLMRequest(system: "s", messages: [.user("hi")], maxTokens: 100), model: "claude-sonnet-5-5").body
        let singleMsgs = single["messages"] as? [[String: Any]] ?? []
        let singleContent = singleMsgs.first?["content"] as? [[String: Any]] ?? []
        #expect(singleContent.last?["cache_control"] == nil)

        let multiReq = LLMRequest(system: "s", messages: [.user("hi"), .assistant("ok"), .user("refine")], maxTokens: 100)
        let multi = provider.body(for: multiReq, model: "claude-sonnet-5-5").body
        let multiMsgs = multi["messages"] as? [[String: Any]] ?? []
        #expect(multiMsgs.count == 3)
        let m0 = multiMsgs[0]["content"] as? [[String: Any]] ?? []
        let m1 = multiMsgs[1]["content"] as? [[String: Any]] ?? []
        let m2 = multiMsgs[2]["content"] as? [[String: Any]] ?? []
        #expect(m0.last?["cache_control"] == nil)
        #expect((m1.last?["cache_control"] as? [String: String]) == ["type": "ephemeral"])
        #expect(m2.last?["cache_control"] == nil)
    }

    @Test func retrieverIndexesOverflowAndPrepWithoutDuplicatingShortResume() {
        var profile = Profile()
        profile.resumeText = "Built Zephyr short resume project."
        profile.prep = PrepPack(questions: [PrepQA(stage: "general", question: "Why Zephyr?", answer: "Scale.")])
        let shortRetriever = Retriever(profile: profile)
        #expect(shortRetriever.chunks.count == 1)
        #expect(shortRetriever.chunks.first?.source == "Prepared answer")

        profile.resumeText = String(repeating: "a", count: 24_050) + " overflow_sentinel_token"
        let longRetriever = Retriever(profile: profile)
        #expect(longRetriever.search("overflow_sentinel_token", k: 2).contains { $0.source == "Resume (continued)" })
    }
}
