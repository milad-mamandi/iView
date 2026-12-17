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
        /// Sends OpenRouter's `reasoning` setting, which reaches every vendor's models (see `openRouterReasoning`).
        var sendsOpenRouterReasoning = false
        /// Parses OpenRouter's `usage.cost` field in chat completion SSE usage payloads.
        var parsesCost = false
        /// Sends `cache_control: {"type": "ephemeral"}` on the system prompt for Anthropic models routed through OpenRouter.
        var sendsOpenRouterCacheControl = false

        static let openai = Flavor(base: URL(string: "https://api.openai.com/v1")!, maxTokensKey: "max_completion_tokens",
                                   streamUsage: true, reasoningEffort: true, filterChatModels: true)
        static let xai = Flavor(base: URL(string: "https://api.x.ai/v1")!, streamUsage: true)
        static let mistral = Flavor(base: URL(string: "https://api.mistral.ai/v1")!)
        static let deepseek = Flavor(base: URL(string: "https://api.deepseek.com/v1")!, streamUsage: true)
        static let openrouter = Flavor(base: URL(string: "https://openrouter.ai/api/v1")!,
                                       sendsOpenRouterReasoning: true, parsesCost: true,
                                       sendsOpenRouterCacheControl: true)
        static func ollama(_ root: URL) -> Flavor {
            let trimmed = root.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return Flavor(base: trimmed.hasSuffix("v1") ? root : root.appendingPathComponent("v1"))
        }
    }

    let apiKey: String?
    var flavor: Flavor = .openai

    static func bearerHeaders(_ apiKey: String?) -> [String: String] {
        guard let apiKey else { return [:] }
        return ["authorization": "Bearer \(apiKey)"]
    }

    var headers: [String: String] { Self.bearerHeaders(apiKey) }

    static func usesOpenRouterPromptCaching(model: String) -> Bool {
        let lower = model.lowercased()
        return lower.hasPrefix("anthropic/") || lower.contains("claude-")
    }

    func body(for request: LLMRequest, model: String) -> [String: Any] {
        let systemContent: Any = if flavor.sendsOpenRouterCacheControl,
            Self.usesOpenRouterPromptCaching(model: model),
            !request.system.isEmpty
        {
            [["type": "text", "text": request.system, "cache_control": ["type": "ephemeral"]]]
        } else {
            request.system
        }
        var messages: [[String: Any]] = [["role": "system", "content": systemContent]]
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
        let lowerModel = model.lowercased()
        let isGPTReasoning = lowerModel.contains("gpt-5") || lowerModel.contains("gpt-6")
        let isOSeries = lowerModel.range(of: "^o\\d", options: .regularExpression) != nil
        if flavor.reasoningEffort, isGPTReasoning || isOSeries {
            body["reasoning_effort"] = request.minimalLatency ? (isGPTReasoning ? "minimal" : "low") : request.effort.rawValue
        }
        if flavor.sendsOpenRouterReasoning, let reasoning = Self.openRouterReasoning(model: model, request: request) {
            body["reasoning"] = reasoning
        }
        return body
    }

    /// OpenRouter's reasoning setting:
    /// - For latency-critical requests (`minimalLatency == true`: question detection, instant lines), Claude Haiku
    ///   and DeepSeek V4.1 Flash are verified to accept `{"enabled": false}`, turning reasoning off as
    ///   `AnthropicProvider` does (without it Haiku averaged 292 output tokens on 50-token detection replies).
    /// - For non-`minimalLatency` requests (full answers, updates, prep, reports), verified Anthropic and DeepSeek
    ///   models receive `{"effort": request.effort.rawValue}` so `low`/`medium` effort caps reasoning latency
    ///   instead of leaving the provider's unbounded default reasoning on.
    private static let openRouterNoReasoningModels = ["claude-haiku", "deepseek-v4.1-flash"]
    private static let openRouterEffortModels = ["claude-haiku", "claude-sonnet", "claude-opus", "deepseek-v4.1-flash"]

    static func openRouterReasoning(model: String, request: LLMRequest) -> [String: Any]? {
        let lower = model.lowercased()
        if request.minimalLatency {
            return openRouterNoReasoningModels.contains(where: lower.contains) ? ["enabled": false] : nil
        }
        return openRouterEffortModels.contains(where: lower.contains) ? ["effort": request.effort.rawValue] : nil
    }

    static func parse(_ payload: String, usage: LLMUsage? = nil, parsesCost: Bool = false) throws -> String? {
        guard let obj = SSE.json(payload) else { return nil }
        if let err = obj["error"] as? [String: Any] {
            throw LLMError.badResponse((err["message"] as? String) ?? payload)
        }
        if let id = obj["id"] as? String, !id.isEmpty { usage.set { $0.generationID = id } }
        if let u = obj["usage"] as? [String: Any] {
            usage.set {
                $0.inputTokens = u["prompt_tokens"] as? Int ?? $0.inputTokens
                $0.outputTokens = u["completion_tokens"] as? Int ?? $0.outputTokens
                if let details = u["prompt_tokens_details"] as? [String: Any] {
                    $0.cacheReadTokens = details["cached_tokens"] as? Int ?? $0.cacheReadTokens
                    $0.cacheWriteTokens = details["cache_write_tokens"] as? Int ?? $0.cacheWriteTokens
                }
                if parsesCost, let cost = OpenRouterBilling.nonNegativeDouble(u["cost"]) { $0.cost = cost }
            }
        }
        if let model = obj["model"] as? String { usage.set { $0.servedModel = model } }
        guard let choice = (obj["choices"] as? [[String: Any]])?.first else { return nil }
        if let reason = choice["finish_reason"] as? String {
            usage.set { $0.stopReason = reason }
            if reason == "content_filter" { throw LLMError.refused("content_filter") }
        }
        guard let delta = choice["delta"] as? [String: Any] else { return nil }
        if let refusal = delta["refusal"] as? String, !refusal.isEmpty {
            throw LLMError.refused(refusal)
        }
        return delta["content"] as? String
    }

    func stream(_ request: LLMRequest, model: String) -> AsyncThrowingStream<String, Error> {
        SSE.streamPOST(url: flavor.base.appendingPathComponent("chat/completions"), headers: headers,
                       body: body(for: request, model: model), usage: request.usage, timeout: request.minimalLatency ? 25 : 120,
                       handle: { [usage = request.usage, parsesCost = flavor.parsesCost] in try Self.parse($0, usage: usage, parsesCost: parsesCost) })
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
