import Testing
import Foundation
@testable import iView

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

    @Test func jsonExtraction() {
        let text = "Sure! ```json\n{\"a\": \"x}y\", \"b\": [1,2]}\n``` done"
        #expect(JSONExtract.firstObject(in: text) == "{\"a\": \"x}y\", \"b\": [1,2]}")
        #expect(JSONExtract.firstObject(in: "no json") == nil)
    }
}
