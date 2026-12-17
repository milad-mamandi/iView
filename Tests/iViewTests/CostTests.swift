import Foundation
import Testing
@testable import iView

@Suite struct PricingTests {
    let book = PriceBook()

    @Test func matchesModelIDsLongestPrefixFirst() {
        #expect(book.price(provider: "anthropic", model: "claude-sonnet-5-5")?.input == 2)
        #expect(book.price(provider: "anthropic", model: "claude-opus-5-5")?.input == 4)
        #expect(book.price(provider: "anthropic", model: "claude-opus-4-1")?.input == 15)
        #expect(book.price(provider: "openai", model: "gpt-5-mini")?.input == 0.25)
        #expect(book.price(provider: "openai", model: "gpt-5")?.input == 1.25)
        // OpenRouter IDs, dotted versions, date suffixes and "-latest" all resolve.
        #expect(book.price(provider: "openrouter", model: "anthropic/claude-sonnet-5.5")?.input == 2)
        #expect(book.price(provider: "anthropic", model: "claude-haiku-4-5-20251001")?.input == 1)
        #expect(book.price(provider: "mistral", model: "mistral-small-latest")?.input == 0.10)
        #expect(book.price(provider: "openrouter", model: "deepseek/deepseek-v4.1-flash") == ModelPrice(0.0019, 0.50, cacheRead: 0.0019))
        #expect(book.price(provider: "openrouter", model: "deepseek/deepseek-v4.1-flash-1017") == ModelPrice(0.0019, 0.33, cacheRead: 0.0019))
        #expect(book.price(provider: "openai", model: "some-new-model") == nil)
        #expect(book.price(provider: "ollama", model: "llama3")?.input == 0)
    }

    @Test func anthropicCountsCacheSeparatelyOthersInclude() {
        // Sonnet 5.5: $2 in, $10 out, $0.10 cache read, cache write 1.25 × input.
        let a = book.cost(provider: "anthropic", model: "claude-sonnet-5-5",
                          input: 1_000_000, output: 100_000, cacheRead: 1_000_000, cacheWrite: 1_000_000)
        #expect(abs((a ?? 0) - (2 + 1 + 0.10 + 2.5)) < 1e-9)
        // GPT-5: the 1M prompt tokens include 400K cached ones.
        let o = book.cost(provider: "openai", model: "gpt-5", input: 1_000_000, output: 0, cacheRead: 400_000, cacheWrite: 0)
        #expect(abs((o ?? 0) - (0.6 * 1.25 + 0.4 * 0.125)) < 1e-9)
        // OpenRouter Sonnet 5.5: prompt_tokens (1M) includes both cacheRead (200K) and cacheWrite (300K),
        // leaving 500K uncached at $2/M + 200K read at $0.10/M + 300K write at 1.25 * $2/M ($2.50/M).
        let or = book.cost(provider: "openrouter", model: "anthropic/claude-sonnet-5.5",
                           input: 1_000_000, output: 0, cacheRead: 200_000, cacheWrite: 300_000)
        #expect(abs((or ?? 0) - (0.5 * 2 + 0.2 * 0.10 + 0.3 * 2.5)) < 1e-9)
    }

    @Test func longPromptsUseTheHigherTier() {
        let short = book.cost(provider: "anthropic", model: "claude-haiku-5-5", input: 100_000, output: 0, cacheRead: 0, cacheWrite: 0)
        let long = book.cost(provider: "anthropic", model: "claude-haiku-5-5", input: 100_001, output: 0, cacheRead: 0, cacheWrite: 0)
        #expect(abs((short ?? 0) - 0.01) < 1e-9)
        #expect(abs((long ?? 0) - 100_001 * 0.50 / 1_000_000) < 1e-9)
    }

    @Test func overridesWin() {
        var b = PriceBook()
        b.overrides["claude-sonnet-5-5"] = ModelPrice(1, 1)
        b.speechPerMinute = 0.01
        #expect(b.price(provider: "anthropic", model: "claude-sonnet-5-5")?.output == 1)
        #expect(b.speechRate(language: "en-US") == 0.01)
        #expect(PriceBook().speechRate(language: "en-US") == 0.0077)
    }

    @Test func formatsSmallAmounts() {
        #expect(SessionCost.format(0) == "$0.00")
        #expect(SessionCost.format(0.004) == "<$0.01")
        #expect(SessionCost.format(1.234) == "$1.23")
        #expect(SessionCost.format(-1) == "$0.00")
        #expect(SessionCost.format(.nan) == "$0.00")
    }

    @Test func clampsNegativeAndNaNPricesAndScalesLongCacheRead() throws {
        let clamped = ModelPrice(-2, .nan, cacheRead: -0.5, longInput: .infinity)
        #expect(clamped.input == 0 && clamped.output == 0 && clamped.cacheRead == 0 && clamped.longInput == 0)

        let decoded = try JSONDecoder().decode(ModelPrice.self, from: Data(#"{"input":-3,"output":5}"#.utf8))
        #expect(decoded.input == 0 && decoded.output == 5)

        // Gemini 2.5 Pro long tier doubles input ($1.25 -> $2.50), so cacheRead ($0.31) scales proportionally to $0.62/M.
        let longCost = book.cost(provider: "gemini", model: "gemini-2-5-pro", input: 0, output: 0, cacheRead: 250_000, cacheWrite: 0)
        #expect(abs((longCost ?? 0) - 0.155) < 1e-9)

        #expect(PriceBook.normalize("qwen/qwen-2.5:7b") == "qwen-2-5")
        #expect(book.price(provider: "openrouter", model: "meta-llama/llama-3.3:free")?.input == 0)

        var withNormalizedOverride = PriceBook()
        withNormalizedOverride.overrides["claude-sonnet-5-5"] = ModelPrice(7, 9)
        #expect(withNormalizedOverride.price(provider: "openrouter", model: "anthropic/claude-sonnet-5.5")?.input == 7)
    }
}

@Suite struct SessionCostTests {
    private func call(_ b: inout TraceBuilder, _ id: String, at s: Double, model: String = "claude-sonnet-5-5",
                      provider: String = "anthropic", purpose: String = "full", end: String = TraceType.llmDone,
                      input: Int? = 1_000_000, output: Int? = 100_000) {
        b.add(TraceType.llmCall, at: s, ["call": .string(id), "provider": .string(provider), "model": .string(model),
                                         "purpose": .string(purpose)])
        b.add(end, at: s + 1, ["call": .string(id), "inputTokens": .n(input), "outputTokens": .n(output)])
    }

    @Test func sumsModelCallsByPurposeAndModel() {
        var b = TraceBuilder()
        call(&b, "a", at: 1)                                                   // $3.00
        call(&b, "b", at: 5, model: "claude-haiku-5-5", purpose: "detect", input: 100_000) // $0.01 + $0.05
        call(&b, "c", at: 9, end: TraceType.llmCancelled, input: 1_000_000, output: 0) // $2.00, billed though cut off
        call(&b, "d", at: 12, model: "mystery-model")                         // unpriced
        call(&b, "e", at: 14, end: TraceType.llmError, input: nil, output: nil) // never reached the provider
        let cost = SessionCost(events: b.events, prices: PriceBook())
        #expect(cost.calls == 5)
        #expect(cost.unpricedCalls == 1)
        #expect(abs(cost.models - 5.06) < 1e-9)
        #expect(abs((cost.byPurpose[.detect] ?? 0) - 0.06) < 1e-9)
        #expect(abs((cost.byModel["claude-sonnet-5-5"] ?? 0) - 5) < 1e-9)
    }

    @Test func deepgramIsBilledPerStreamMinuteUntilFallback() {
        var b = TraceBuilder()
        b.add(TraceType.sttEngine, at: 0, ["state": "started", "engine": "Deepgram", "mic": true, "systemAudio": true])
        b.add(TraceType.sttEngine, at: 600, ["state": "fallback", "from": "Deepgram", "engine": "On-device"])
        b.add(TraceType.sessionStop, at: 1200, [:])
        let cost = SessionCost(events: b.events, prices: PriceBook())
        #expect(abs(cost.speechMinutes - 20) < 1e-9) // 10 minutes × 2 streams
        #expect(abs(cost.speech - 20 * 0.0077) < 1e-9)
    }

    @Test func sttEngineErrorClosesDeepgramBillingAndFreeOrNilTokenCallsAreNotUnpriced() {
        var b = TraceBuilder()
        b.add(TraceType.sttEngine, at: 0, ["state": "started", "engine": "Deepgram", "mic": true, "systemAudio": false])
        b.add(TraceType.sttEngine, at: 120, ["state": "error", "error": "dropped"])
        b.add(TraceType.sessionStop, at: 600, [:])
        call(&b, "ol", at: 10, model: "llama3.2", provider: "ollama", input: nil, output: nil)
        call(&b, "cx", at: 20, end: TraceType.llmCancelled, input: nil, output: nil)
        call(&b, "uk", at: 30, model: "mystery-model", input: nil, output: nil)
        let cost = SessionCost(events: b.events, prices: PriceBook())
        #expect(abs(cost.speechMinutes - 2) < 1e-9)
        #expect(cost.calls == 3 && cost.unpricedCalls == 1)
    }

    @Test func deepgramBillingResumesAfterReconnect() {
        var b = TraceBuilder()
        b.add(TraceType.sttEngine, at: 0, ["state": "started", "engine": "Deepgram", "mic": true, "systemAudio": true])
        b.add(TraceType.sttEngine, at: 120, ["state": "lost", "engine": "Deepgram"])
        b.add(TraceType.sttEngine, at: 180, ["state": "reconnected", "engine": "Deepgram", "mic": true, "systemAudio": true])
        b.add(TraceType.sessionStop, at: 300, [:])
        let cost = SessionCost(events: b.events, prices: PriceBook())
        #expect(abs(cost.speechMinutes - 8) < 1e-9) // (2 + 2) minutes × 2 streams
    }

    @Test func exactReportedCostWinsOverEstimatesAndReconcilesCancelledCalls() {
        var b = TraceBuilder()
        // 1. Unknown model with exact provider cost (OpenRouter): exact, never unpriced.
        b.add(TraceType.llmCall, at: 1, ["call": "ex", "provider": "openrouter", "model": "vendor/new-model", "purpose": "full"])
        b.add(TraceType.llmDone, at: 2, ["call": "ex", "inputTokens": 100, "outputTokens": 50, "cost": 0.015])
        // 2. Cancelled unpriced call later reconciled with llm.cost: clears unpricedCalls and adds tokens once.
        b.add(TraceType.llmCall, at: 3, ["call": "cx", "provider": "openrouter", "model": "vendor/new-model", "purpose": "full"])
        b.add(TraceType.llmCancelled, at: 4, ["call": "cx", "generationID": "gen-cx"])
        b.add(TraceType.llmCost, at: 6, ["call": "cx", "generationID": "gen-cx", "cost": 0.005, "inputTokens": 40, "outputTokens": 10])
        // Duplicate llm.cost for the same call does not double count.
        b.add(TraceType.llmCost, at: 7, ["call": "cx", "generationID": "gen-cx", "cost": 0.005])
        // 3. Cancelled call that had estimated tokens, later reconciled with exact cost: replaces estimate.
        b.add(TraceType.llmCall, at: 8, ["call": "est", "provider": "openrouter", "model": "anthropic/claude-sonnet-5.5", "purpose": "refine"])
        b.add(TraceType.llmCancelled, at: 9, ["call": "est", "inputTokens": 1_000_000, "outputTokens": 0]) // $2.00 estimate
        b.add(TraceType.llmCost, at: 10, ["call": "est", "generationID": "gen-est", "cost": 0.42])

        let cost = SessionCost(events: b.events, prices: PriceBook())
        #expect(cost.calls == 3)
        #expect(cost.exactCalls == 3 && cost.estimatedCalls == 0 && cost.unpricedCalls == 0)
        #expect(cost.hasExactModelCosts)
        #expect(abs(cost.models - 0.44) < 1e-9)
        #expect(abs((cost.byPurpose[.refine] ?? 0) - 0.42) < 1e-9)
        #expect(cost.inputTokens == 1_000_140 && cost.outputTokens == 60)
        #expect(cost.tooltip.contains("Exact cost reported by OpenRouter."))
    }

    @Test func openRouterBillingParsesKeyAndGenerationPayloads() {
        let limited = OpenRouterBilling.parseKeyInfo([
            "data": [
                "usage": 12.34,
                "usage_daily": 0.56,
                "usage_monthly": 8.90,
                "limit_remaining": 37.66,
            ]
        ])
        #expect(limited?.limitRemaining == 37.66)
        #expect(limited?.summary == "Today $0.56 · Month $8.90 · $37.66 left")

        let overLimit = OpenRouterBilling.parseKeyInfo(["data": ["usage": 51.0, "limit_remaining": -1.25]])
        #expect(overLimit?.summary == "$0.00 left")

        let unlimited = OpenRouterBilling.parseKeyInfo(["data": ["usage": 4.2, "usage_daily": 0.0]])
        #expect(unlimited?.summary == "Today $0.00 · Total $4.20")
        #expect(OpenRouterBilling.parseKeyInfo(["data": ["usage": true]]) == nil)

        let gen = OpenRouterBilling.parseGenerationCost([
            "data": [
                "id": "gen-99",
                "total_cost": 0.00123,
                "native_tokens_prompt": 320,
                "native_tokens_completion": 80,
                "native_tokens_cached": 128,
            ]
        ])
        #expect(gen == OpenRouterGenerationCost(id: "gen-99", totalCost: 0.00123, inputTokens: 320, outputTokens: 80, cacheReadTokens: 128))
        #expect(OpenRouterBilling.parseGenerationCost(["data": ["id": "", "total_cost": 1.0]]) == nil)
    }

    @Test func liveSessionsCountSpeechUntilNow() {
        var b = TraceBuilder()
        b.add(TraceType.sttEngine, at: 0, ["state": "started", "engine": "Deepgram", "mic": true, "systemAudio": false])
        let cost = SessionCost(events: b.events, prices: PriceBook(), now: b.at(300))
        #expect(abs(cost.speechMinutes - 5) < 1e-9)
    }

    @Test func onDeviceSpeechIsFree() {
        var b = TraceBuilder()
        b.add(TraceType.sttEngine, at: 0, ["state": "started", "engine": "On-device", "mic": true, "systemAudio": true])
        b.add(TraceType.sessionStop, at: 600, [:])
        #expect(SessionCost(events: b.events, prices: PriceBook()).speech == 0)
    }

    @Test func tracerKeepsCostEventsForTheLiveEstimate() throws {
        let tracer = tempTracer()
        tracer.log(TraceType.llmCall, ["call": "x", "provider": "anthropic", "model": "claude-sonnet-5-5",
                                       "purpose": "full", "system": "hash"])
        tracer.log(TraceType.llmDone, ["call": "x", "inputTokens": 1_000_000, "outputTokens": 0, "response": "hash"])
        tracer.log(TraceType.sttFinal, ["text": "hello"])
        #expect(tracer.costEvents.count == 2)
        #expect(tracer.costEvents.first?["system"] == nil)
        #expect(abs(SessionCost(events: tracer.costEvents, prices: PriceBook()).models - 2) < 1e-9)
    }

    @Test func priceOverridesSurviveOlderAndDamagedSettings() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"language":"de-DE"}"#.utf8))
        #expect(old.priceOverrides.isEmpty)
        #expect(old.speechPricePerMinute == nil)
        let json = #"{"priceOverrides":{"good":{"input":1,"output":2},"bad":"nope"},"speechPricePerMinute":0.004}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(s.priceOverrides["good"]?.output == 2)
        #expect(s.priceOverrides["bad"] == nil)
        #expect(s.speechPricePerMinute == 0.004)
    }
}

extension DataFolderTests {
@Suite struct ScopedTraceTests {
    @Test func scopedTracerTakesOverInsideItsTask() {
        let past = tempTracer()
        let inside = Trace.$scoped.withValue(past) {
            Trace.log(TraceType.llmCall, ["call": "r", "provider": "anthropic", "model": "m", "purpose": "report"])
            return Trace.current
        }
        #expect(inside === past)
        #expect(past.costEvents.count == 1)
    }
}
}

@Suite struct SessionCostSumTests {
    @Test func sessionCostsAddUpEveryField() {
        var a = SessionCost()
        a.models = 1; a.calls = 2; a.inputTokens = 10; a.byPurpose[.full] = 1; a.byModel["m"] = 1
        var b = a
        b.speech = 0.5; b.speechMinutes = 3; b.unpricedCalls = 1
        a.add(b)
        #expect(a.models == 2 && a.speech == 0.5 && a.calls == 4 && a.inputTokens == 20)
        #expect(a.speechMinutes == 3 && a.unpricedCalls == 1)
        #expect(a.byPurpose[.full] == 2 && a.byModel["m"] == 2)
    }
}

@Suite struct UsageLogTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("iview-usage-\(UUID().uuidString).jsonl")
    }

    @Test func entriesRoundTripAndArePricedLikeASession() {
        let url = tempURL()
        let log = UsageLog(url: url)
        log.record(.init(purpose: "prep", provider: "anthropic", model: "claude-sonnet-5-5", inputTokens: 1_000_000,
                         outputTokens: 100_000, cacheReadTokens: nil, cacheWriteTokens: nil, outcome: "done"))
        log.record(.init(purpose: "ask", provider: "openai", model: "unknown-model", inputTokens: 10, outputTokens: 10,
                         cacheReadTokens: nil, cacheWriteTokens: nil, outcome: "done"))
        log.record(.init(call: "cx-1", purpose: "prep", provider: "openrouter", model: "vendor/exact-model", inputTokens: nil, outputTokens: nil,
                         cacheReadTokens: nil, cacheWriteTokens: nil, outcome: "cancelled"))
        log.record(.init(call: "cx-1", purpose: "prep", provider: "openrouter", model: "vendor/exact-model", inputTokens: 50, outputTokens: 10,
                         cacheReadTokens: nil, cacheWriteTokens: nil, cost: 0.012, outcome: "cost"))
        log.flush()
        #expect(UsageLog.read(url).map(\.purpose) == ["prep", "ask", "prep", "prep"])
        let cost = UsageLog.cost(url, prices: PriceBook())
        #expect(abs(cost.models - 3.012) < 1e-9) // $2 in + $1 out + $0.012 reconciled exact
        #expect(cost.calls == 3 && cost.exactCalls == 1 && cost.estimatedCalls == 1 && cost.unpricedCalls == 1)
        #expect(cost.byPurpose[.prep] != nil)
    }

    @Test func damagedAndOlderLinesAreTolerated() throws {
        let url = tempURL()
        let lines = """
        {"model":"claude-haiku-5-5","inputTokens":100}
        not json
        {"t":"2026-12-02T10:00:00Z","purpose":"prep","provider":"anthropic","model":"claude-sonnet-5-5","outcome":"done","future":1}
        """
        try lines.write(to: url, atomically: true, encoding: .utf8)
        let entries = UsageLog.read(url)
        #expect(entries.count == 2)
        #expect(entries[0].purpose == "other" && entries[0].outcome == "done")
    }
}

extension DataFolderTests {
/// Sets the shared usage log and the current trace, so it runs with the other global-state suites.
@MainActor @Suite struct UsageLogRecordingTests {
    @Test func callsOutsideASessionAreLoggedOnlyThere() async throws {
        useFreshDataDir()
        let log = UsageLog(url: Store.root.appendingPathComponent("usage.jsonl"))
        UsageLog.shared = log
        defer { UsageLog.shared = nil }
        let llm = FakeLLM(delay: .zero, responder: { _, _ in "notes" })

        _ = try await llm.complete(.main, LLMRequest(system: "s", messages: [.user("q")]), purpose: .prep)
        log.flush()
        let outside = UsageLog.read(log.url).filter { $0.purpose == "prep" }
        #expect(outside.count == 1)
        #expect(outside.first?.outputTokens != nil)

        // Inside a session (or work scoped to one), the call goes to that trace instead.
        let tracer = tempTracer()
        try await Trace.$scoped.withValue(tracer) {
            _ = try await llm.complete(.main, LLMRequest(system: "s", messages: [.user("q")]), purpose: .report)
        }
        log.flush()
        #expect(UsageLog.read(log.url).filter { $0.purpose == "report" }.isEmpty)
        #expect(tracer.costEvents.contains { $0["purpose"]?.string == "report" })
    }
}
}
