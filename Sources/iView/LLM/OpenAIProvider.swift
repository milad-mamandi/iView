import Foundation

/// OpenAI Chat Completions streaming. Also used for Ollama's OpenAI-compatible endpoint.
struct OpenAIProvider: LLMProvider {
    let apiKey: String?
    var baseURL: URL = URL(string: "https://api.openai.com")!
    var isOllama = false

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
        if isOllama {
            body["max_tokens"] = request.maxTokens
        } else {
            body["max_completion_tokens"] = request.maxTokens
            // Reasoning models accept this; others ignore unknown effort only if omitted,
            // so send it only when the model name suggests a reasoning model.
            if model.hasPrefix("o") || model.contains("gpt-5") || model.contains("gpt-6") {
                body["reasoning_effort"] = request.minimalLatency ? "minimal" : request.effort.rawValue
            }
        }
        return body
    }

    static func parse(_ payload: String) throws -> String? {
        guard let obj = SSE.json(payload) else { return nil }
        if let err = obj["error"] as? [String: Any] {
            throw LLMError.badResponse((err["message"] as? String) ?? payload)
        }
        guard let choice = (obj["choices"] as? [[String: Any]])?.first,
              let delta = choice["delta"] as? [String: Any] else { return nil }
        return delta["content"] as? String
    }

    func stream(_ request: LLMRequest, model: String) -> AsyncThrowingStream<String, Error> {
        SSE.streamPOST(url: baseURL.appendingPathComponent("v1/chat/completions"), headers: headers,
                       body: body(for: request, model: model), handle: { try Self.parse($0) })
    }

    func listModels() async throws -> [String] {
        let obj = try await SSE.getJSON(url: baseURL.appendingPathComponent("v1/models"), headers: headers)
        let ids = (obj["data"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
        if isOllama { return ids.sorted() }
        // Keep chat-capable families; the list endpoint also returns embeddings, audio, etc.
        let chat = ids.filter { id in
            !["embedding", "whisper", "tts", "dall-e", "moderation", "audio", "realtime", "transcribe", "image", "search"]
                .contains { id.contains($0) }
        }
        return chat.sorted()
    }
}
