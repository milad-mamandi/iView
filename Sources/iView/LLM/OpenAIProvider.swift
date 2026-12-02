import Foundation

/// OpenAI Chat Completions streaming, plus every vendor that speaks the same API
/// (xAI, Mistral, DeepSeek, OpenRouter, Ollama). Each differs in small ways, captured by `Flavor`.
struct OpenAIProvider: LLMProvider {
    struct Flavor: Sendable {
        /// API root including the version segment, e.g. https://api.openai.com/v1.
        var base: URL
        /// "max_completion_tokens" (OpenAI) or "max_tokens" (everyone else).
        var maxTokensKey = "max_tokens"
        /// Sends `stream_options.include_usage` (only where it's accepted).
        var streamUsage = false
        /// Sends `reasoning_effort` for reasoning models (OpenAI only).
        var reasoningEffort = false
        /// OpenAI's model list mixes in embeddings, audio, image models… that need filtering.
        var filterChatModels = false
        /// Takes OpenRouter's `reasoning` object, which reaches every vendor's models (see `openRouterReasoning`).
        var reasoningObject = false

        static let openai = Flavor(base: URL(string: "https://api.openai.com/v1")!, maxTokensKey: "max_completion_tokens",
                                   streamUsage: true, reasoningEffort: true, filterChatModels: true)
        static let xai = Flavor(base: URL(string: "https://api.x.ai/v1")!, streamUsage: true)
        static let mistral = Flavor(base: URL(string: "https://api.mistral.ai/v1")!)
        static let deepseek = Flavor(base: URL(string: "https://api.deepseek.com/v1")!, streamUsage: true)
        static let openrouter = Flavor(base: URL(string: "https://openrouter.ai/api/v1")!, reasoningObject: true)
        static func ollama(_ root: URL) -> Flavor { Flavor(base: root.appendingPathComponent("v1")) }
    }

    let apiKey: String?
    var flavor: Flavor = .openai

    var headers: [String: String] {
        guard let apiKey else { return [:] }
        return ["authorization": "Bearer \(apiKey)"]
    }

    func body(for request: LLMRequest, model: String) -> [String: Any] {
        var messages: [[String: Any]] = [["role": "system", "content": request.system]]
        for m in request.messages {
            if m.images.isEmpty {
                messages.append(["role": m.role.rawValue, "content": m.text])
            } else {
                var parts: [[String: Any]] = [["type": "text", "text": m.text]]
                for img in m.images {
                    parts.append(["type": "image_url",
                                  "image_url": ["url": "data:\(img.mediaType);base64,\(img.base64)"]])
                }
                messages.append(["role": m.role.rawValue, "content": parts])
            }
        }
        var body: [String: Any] = ["model": model, "messages": messages, "stream": true]
        body[flavor.maxTokensKey] = request.maxTokens
        if flavor.streamUsage { body["stream_options"] = ["include_usage": true] }
        // Reasoning models accept this; others reject it, so send it only when the model name suggests one.
        if flavor.reasoningEffort, model.hasPrefix("o") || model.contains("gpt-5") || model.contains("gpt-6") {
            body["reasoning_effort"] = request.minimalLatency ? "minimal" : request.effort.rawValue
        }
        if flavor.reasoningObject, let reasoning = Self.openRouterReasoning(model: model, request: request) {
            body["reasoning"] = reasoning
        }
        return body
    }

    /// OpenRouter's reasoning setting for a request that must be fast (question detection, instant lines),
    /// matching what the direct providers send. Claude Haiku thinks by default there: in 1,690 detections it
    /// averaged 290 output tokens for a 50-token reply, and 1% spent the whole budget thinking and came back
    /// empty. Off, as `AnthropicProvider` turns it off; OpenAI reasoning models get "minimal", as the OpenAI
    /// flavor sends them. Other models, and requests that aren't latency-bound, keep their default.
    static func openRouterReasoning(model: String, request: LLMRequest) -> [String: Any]? {
        guard request.minimalLatency else { return nil }
        if model.contains("claude-haiku") { return ["enabled": false] }
        if model.hasPrefix("openai/o") || model.contains("gpt-5") || model.contains("gpt-6") { return ["effort": "minimal"] }
        return nil
    }

    static func parse(_ payload: String, usage: LLMUsage? = nil) throws -> String? {
        guard let obj = SSE.json(payload) else { return nil }
        if let err = obj["error"] as? [String: Any] {
            throw LLMError.badResponse((err["message"] as? String) ?? payload)
        }
        if let u = obj["usage"] as? [String: Any] {
            usage.set {
                $0.inputTokens = u["prompt_tokens"] as? Int ?? $0.inputTokens
                $0.outputTokens = u["completion_tokens"] as? Int ?? $0.outputTokens
                $0.cacheReadTokens = (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? $0.cacheReadTokens
            }
        }
        if let model = obj["model"] as? String { usage.set { $0.servedModel = model } }
        guard let choice = (obj["choices"] as? [[String: Any]])?.first else { return nil }
        if let reason = choice["finish_reason"] as? String { usage.set { $0.stopReason = reason } }
        guard let delta = choice["delta"] as? [String: Any] else { return nil }
        return delta["content"] as? String
    }

    func stream(_ request: LLMRequest, model: String) -> AsyncThrowingStream<String, Error> {
        SSE.streamPOST(url: flavor.base.appendingPathComponent("chat/completions"), headers: headers,
                       body: body(for: request, model: model), handle: { [usage = request.usage] in try Self.parse($0, usage: usage) })
    }

    func listModels() async throws -> [String] {
        let obj = try await SSE.getJSON(url: flavor.base.appendingPathComponent("models"), headers: headers)
        let ids = (obj["data"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
        guard flavor.filterChatModels else { return ids.sorted() }
        // Keep chat-capable families; the list endpoint also returns embeddings, audio, etc.
        let chat = ids.filter { id in
            !["embedding", "whisper", "tts", "dall-e", "moderation", "audio", "realtime", "transcribe", "image", "search"]
                .contains { id.contains($0) }
        }
        return chat.sorted()
    }
}
