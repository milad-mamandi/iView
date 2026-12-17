import ImageIO
import Testing
import Foundation
@testable import iView

@Suite struct ModelAvailabilityTests {
    @Test func sendsAnImageOnlyForVision() throws {
        for role in ModelRole.allCases {
            let request = LLMService.availabilityRequest(for: role)
            let message = try #require(request.messages.first)
            #expect(message.images.count == (role == .vision ? 1 : 0))
            if role == .vision {
                let image = try #require(message.images.first)
                let source = try #require(CGImageSourceCreateWithData(image.data as CFData, nil))
                #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
            }
        }
    }
}

@Suite struct SSEParsingTests {
    @Test func extractsDataPayload() {
        #expect(SSE.payload("data: {\"a\":1}") == "{\"a\":1}")
        #expect(SSE.payload("event: message_start") == nil)
        #expect(SSE.payload("data:") == nil)
        #expect(SSE.payload("data: [DONE]") == "[DONE]")
    }

    @Test func anthropicTextDelta() throws {
        let line = #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hello"}}"#
        #expect(try AnthropicProvider.parse(line) == "Hello")
    }

    @Test func anthropicIgnoresThinkingAndMeta() throws {
        #expect(try AnthropicProvider.parse(#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"x"}}"#) == nil)
        #expect(try AnthropicProvider.parse(#"{"type":"message_start","message":{}}"#) == nil)
        #expect(try AnthropicProvider.parse(#"{"type":"message_stop"}"#) == nil)
    }

    @Test func anthropicRefusalThrows() {
        let line = #"{"type":"message_delta","delta":{"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber"}}}"#
        #expect(throws: LLMError.self) { try AnthropicProvider.parse(line) }
    }

    @Test func anthropicErrorEventThrows() {
        #expect(throws: LLMError.self) {
            try AnthropicProvider.parse(#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
        }
    }

    @Test func anthropicBodyCachesSystemAndSendsImages() {
        let p = AnthropicProvider(apiKey: "k")
        let req = LLMRequest(system: "sys", messages: [.user("hi", images: [LLMImage(data: Data([1, 2, 3]))])],
                             maxTokens: 100, effort: .low, minimalLatency: true)
        let (body, betas) = p.body(for: req, model: "claude-haiku-5-5")
        let system = body["system"] as? [[String: Any]]
        #expect((system?.first?["cache_control"] as? [String: String])?["type"] == "ephemeral")
        #expect((body["thinking"] as? [String: String])?["type"] == "disabled")
        #expect(betas.isEmpty)
        let content = (body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]
        #expect(content?.first?["type"] as? String == "image")
        #expect(body["temperature"] == nil)
    }

    @Test func anthropicSonnetUsesFallbacksAndKeepsThinking() {
        let p = AnthropicProvider(apiKey: "k")
        let (body, betas) = p.body(for: LLMRequest(system: "s", messages: [.user("q")], minimalLatency: true),
                                   model: "claude-sonnet-5-5")
        #expect(body["thinking"] == nil)
        #expect(body["fallbacks"] as? String == "default")
        #expect(betas.contains("server-side-fallback-2026-07-01"))
    }

    @Test func openAIDelta() throws {
        #expect(try OpenAIProvider.parse(#"{"choices":[{"delta":{"content":"Hi"}}]}"#) == "Hi")
        #expect(try OpenAIProvider.parse(#"{"choices":[{"delta":{"role":"assistant"}}]}"#) == nil)
    }

    @Test func geminiParts() throws {
        let line = #"{"candidates":[{"content":{"parts":[{"text":"thinking","thought":true},{"text":"Answer"}]}}]}"#
        #expect(try GeminiProvider.parse(line) == "Answer")
    }

    @Test func jsonExtraction() throws {
        let text = "Sure! ```json\n{\"a\": \"x}y\", \"b\": [1,2]}\n``` done"
        #expect(JSONExtract.firstObject(in: text) == "{\"a\": \"x}y\", \"b\": [1,2]}")
        #expect(JSONExtract.firstObject(in: "no json") == nil)
        struct Out: Decodable { var ok: Bool }
        #expect(try JSONExtract.decode(Out.self, from: #"Note [1]: {"ok": true}"#).ok)
    }

    @Test func sseParserHandlesMultilineAndUnicodeSeparators() {
        var parser = SSE.Parser()
        let raw = "data: {\"a\":\n" + "data: \"x\u{2028}y\"}\n\n"
        var events = parser.feed(Data(raw.utf8))
        events += parser.finish()
        #expect(events == ["{\"a\":\n\"x\u{2028}y\"}"])
        #expect(SSE.json(events[0])?["a"] as? String == "x\u{2028}y")
    }

    @Test func anthropicUsage() throws {
        let u = LLMUsage()
        _ = try AnthropicProvider.parse(#"{"type":"message_start","message":{"model":"claude-haiku-5-5","usage":{"input_tokens":1200,"cache_read_input_tokens":1000,"cache_creation_input_tokens":0,"output_tokens":1}}}"#, usage: u)
        _ = try AnthropicProvider.parse(#"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":87}}"#, usage: u)
        #expect(u.snapshot == LLMUsage.Snapshot(inputTokens: 1200, outputTokens: 87, cacheReadTokens: 1000, cacheWriteTokens: 0,
                                               stopReason: "end_turn", servedModel: "claude-haiku-5-5"))
    }

    @Test func openAIUsage() throws {
        let u = LLMUsage()
        _ = try OpenAIProvider.parse(#"{"id":"gen-123","model":"gpt-5","choices":[{"delta":{},"finish_reason":"stop"}]}"#, usage: u, parsesCost: true)
        _ = try OpenAIProvider.parse(#"{"choices":[],"usage":{"prompt_tokens":50,"completion_tokens":9,"cost":0.00042,"prompt_tokens_details":{"cached_tokens":32}}}"#, usage: u, parsesCost: true)
        let s = u.snapshot
        #expect(s.generationID == "gen-123" && s.inputTokens == 50 && s.outputTokens == 9 && s.cacheReadTokens == 32)
        #expect(s.cost == 0.00042 && s.stopReason == "stop" && s.servedModel == "gpt-5")
        let body = OpenAIProvider(apiKey: "k").body(for: LLMRequest(system: "s", messages: [.user("u")]), model: "gpt-5")
        #expect((body["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true)

        // Non-OpenRouter flavors ignore `usage.cost`; OpenRouter keeps 0 and rejects booleans/negatives.
        let standardOpenAI = LLMUsage()
        _ = try OpenAIProvider.parse(#"{"usage":{"prompt_tokens":10,"completion_tokens":2,"cost":0.5}}"#, usage: standardOpenAI)
        #expect(standardOpenAI.snapshot.cost == nil)

        let zero = LLMUsage()
        _ = try OpenAIProvider.parse(#"{"usage":{"prompt_tokens":10,"completion_tokens":2,"cost":0}}"#, usage: zero, parsesCost: true)
        #expect(zero.snapshot.cost == 0)
        let invalid = LLMUsage()
        _ = try OpenAIProvider.parse(#"{"usage":{"prompt_tokens":10,"completion_tokens":2,"cost":true}}"#, usage: invalid, parsesCost: true)
        _ = try OpenAIProvider.parse(#"{"usage":{"prompt_tokens":10,"completion_tokens":2,"cost":-0.5}}"#, usage: invalid, parsesCost: true)
        #expect(invalid.snapshot.cost == nil)

        // OpenRouter prompt_tokens_details includes both cached_tokens and cache_write_tokens.
        let cached = LLMUsage()
        _ = try OpenAIProvider.parse(#"{"usage":{"prompt_tokens":1500,"completion_tokens":50,"cost":0.0021,"prompt_tokens_details":{"cached_tokens":900,"cache_write_tokens":400}}}"#, usage: cached, parsesCost: true)
        #expect(cached.snapshot.inputTokens == 1500)
        #expect(cached.snapshot.outputTokens == 50)
        #expect(cached.snapshot.cacheReadTokens == 900)
        #expect(cached.snapshot.cacheWriteTokens == 400)
        #expect(cached.snapshot.cost == 0.0021)
    }

    @Test func geminiUsage() throws {
        let u = LLMUsage()
        _ = try GeminiProvider.parse(#"{"candidates":[{"content":{"parts":[{"text":"A"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":4,"thoughtsTokenCount":6},"modelVersion":"gemini-3-flash"}"#, usage: u)
        let s = u.snapshot
        #expect(s.inputTokens == 10 && s.outputTokens == 10 && s.stopReason == "STOP" && s.servedModel == "gemini-3-flash")
    }
}

extension DataFolderTests {
/// Uses the global current trace, so it runs with the other global-state suites.
@MainActor @Suite struct TracedStreamTests {
    @Test func tracedStreamRecordsTheCall() async throws {
        useFreshDataDir()
        let tracer = tempTracer()
        Trace.current = tracer
        defer { Trace.current = nil }
        let llm = FakeLLM(delay: .milliseconds(1), responder: { _, _ in "hello there" })
        let answer = UUID()
        let text = try await llm.complete(.main, LLMRequest(system: "sys", messages: [.user("q")]), purpose: .full, answerID: answer)
        #expect(text == "hello there")
        tracer.flush()
        let events = Tracer.parse(try Data(contentsOf: tracer.dir.appendingPathComponent("trace.jsonl")))
            .filter { $0.answerID == answer }
        #expect(events.map(\.type) == [TraceType.llmCall, TraceType.llmFirst, TraceType.llmDone])
        let done = events[2]
        #expect(done["purpose"]?.string == "full")
        #expect(done["chars"]?.int == 11)
        #expect(done["outputTokens"]?.int != nil)
        #expect(done["ttftMs"]?.int != nil)
        let blob = try #require(done["response"]?.string)
        tracer.flush()
        #expect(try String(contentsOf: tracer.dir.appendingPathComponent("blobs/\(blob).txt"), encoding: .utf8) == "hello there")
    }
}
}
