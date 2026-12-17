import Foundation

/// Claude Messages API over raw HTTP (there is no official Swift SDK).
struct AnthropicProvider: LLMProvider {
    let apiKey: String
    var baseURL = URL(string: "https://api.anthropic.com")!

    static let apiVersion = "2026-10-21"
    static let defaultModels = ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5"]

    var headers: [String: String] {
        ["x-api-key": apiKey, "anthropic-version": Self.apiVersion]
    }

    func body(for request: LLMRequest, model: String) -> (body: [String: Any], betas: [String]) {
        var encodedMessages = request.messages.map(Self.encode)
        // On multi-turn requests (refine, update, instant continuation), cache the prior prefix
        // (including any screenshots in earlier turns) so turns aren't re-processed uncached.
        if encodedMessages.count >= 2,
           var content = encodedMessages[encodedMessages.count - 2]["content"] as? [[String: Any]],
           !content.isEmpty {
            content[content.count - 1]["cache_control"] = ["type": "ephemeral"]
            encodedMessages[encodedMessages.count - 2]["content"] = content
        }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": request.maxTokens,
            "stream": true,
            // The system prompt (profile + documents) is stable across a session, so cache it.
            "system": [["type": "text", "text": request.system, "cache_control": ["type": "ephemeral"]]],
            "messages": encodedMessages,
        ]
        var betas: [String] = []
        let isHaiku = model.contains("haiku")
        if isHaiku && request.minimalLatency {
            // Haiku 5.5 accepts disabled thinking at effort high or below.
            body["thinking"] = ["type": "disabled"]
        }
        body["output_config"] = ["effort": request.effort.rawValue]
        // Opus/Sonnet 5.5 and Fable can decline in safety categories; route those to a fallback model.
        if model.contains("opus-5") || model.contains("sonnet-5-5") || model.contains("fable") {
            betas.append("server-side-fallback-2026-07-01")
            body["fallbacks"] = "default"
        }
        return (body, betas)
    }

    static func encode(_ m: LLMMessage) -> [String: Any] {
        var content: [[String: Any]] = m.images.map {
            ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.base64]]
        }
        content.append(["type": "text", "text": m.text.isEmpty ? "(no text)" : m.text])
        return ["role": m.role.rawValue, "content": content]
    }

    /// Extracts visible text from one SSE payload; throws on error and refusal events.
    static func parse(_ payload: String, usage: LLMUsage? = nil) throws -> String? {
        guard let obj = SSE.json(payload), let type = obj["type"] as? String else { return nil }
        switch type {
        case "message_start":
            let message = obj["message"] as? [String: Any]
            let u = message?["usage"] as? [String: Any] ?? [:]
            usage.set {
                $0.servedModel = message?["model"] as? String ?? $0.servedModel
                $0.inputTokens = u["input_tokens"] as? Int ?? $0.inputTokens
                $0.outputTokens = u["output_tokens"] as? Int ?? $0.outputTokens
                $0.cacheReadTokens = u["cache_read_input_tokens"] as? Int ?? $0.cacheReadTokens
                $0.cacheWriteTokens = u["cache_creation_input_tokens"] as? Int ?? $0.cacheWriteTokens
            }
            return nil
        case "content_block_delta":
            guard let delta = obj["delta"] as? [String: Any], delta["type"] as? String == "text_delta" else { return nil }
            return delta["text"] as? String
        case "message_delta":
            let u = obj["usage"] as? [String: Any] ?? [:]
            usage.set {
                $0.outputTokens = u["output_tokens"] as? Int ?? $0.outputTokens
                $0.inputTokens = u["input_tokens"] as? Int ?? $0.inputTokens
                $0.stopReason = (obj["delta"] as? [String: Any])?["stop_reason"] as? String ?? $0.stopReason
            }
            if let delta = obj["delta"] as? [String: Any], delta["stop_reason"] as? String == "refusal" {
                let details = delta["stop_details"] as? [String: Any]
                throw LLMError.refused(details?["category"] as? String)
            }
            return nil
        case "error":
            let err = obj["error"] as? [String: Any]
            throw LLMError.badResponse((err?["message"] as? String) ?? payload)
        case "message_stop":
            usage.set { $0.stopReason = $0.stopReason ?? "end_turn" }
            return nil
        default:
            return nil
        }
    }

    func stream(_ request: LLMRequest, model: String) -> AsyncThrowingStream<String, Error> {
        let (body, betas) = body(for: request, model: model)
        var h = headers
        if !betas.isEmpty { h["anthropic-beta"] = betas.joined(separator: ",") }
        return SSE.streamPOST(url: baseURL.appendingPathComponent("v1/messages"), headers: h, body: body,
                              usage: request.usage, timeout: request.minimalLatency ? 25 : 120,
                              handle: { [usage = request.usage] in try Self.parse($0, usage: usage) })
    }

    func listModels() async throws -> [String] {
        let obj = try await SSE.getJSON(url: baseURL.appendingPathComponent("v1/models"), headers: headers)
        let ids = (obj["data"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
        return ids.isEmpty ? Self.defaultModels : ids
    }
}
