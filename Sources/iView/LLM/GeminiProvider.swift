import Foundation

/// Gemini generateContent streaming (SSE via `alt=sse`).
struct GeminiProvider: LLMProvider {
    let apiKey: String
    var baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!

    var headers: [String: String] { ["x-goog-api-key": apiKey] }

    func body(for request: LLMRequest, model: String) -> [String: Any] {
        let contents: [[String: Any]] = request.messages.map { m in
            var parts: [[String: Any]] = m.images.map { ["inlineData": ["mimeType": $0.mediaType, "data": $0.base64]] }
            parts.append(["text": m.text])
            return ["role": m.role == .assistant ? "model" : "user", "parts": parts]
        }
        var config: [String: Any] = ["maxOutputTokens": request.maxTokens]
        if request.minimalLatency { config["thinkingConfig"] = ["thinkingBudget": 0] }
        return [
            "systemInstruction": ["parts": [["text": request.system]]],
            "contents": contents,
            "generationConfig": config,
        ]
    }

    static func parse(_ payload: String, usage: LLMUsage? = nil) throws -> String? {
        guard let obj = SSE.json(payload) else { return nil }
        if let err = obj["error"] as? [String: Any] {
            throw LLMError.badResponse((err["message"] as? String) ?? payload)
        }
        if let u = obj["usageMetadata"] as? [String: Any] {
            usage.set {
                $0.inputTokens = u["promptTokenCount"] as? Int ?? $0.inputTokens
                let out = (u["candidatesTokenCount"] as? Int ?? 0) + (u["thoughtsTokenCount"] as? Int ?? 0)
                if out > 0 { $0.outputTokens = out }
                $0.cacheReadTokens = u["cachedContentTokenCount"] as? Int ?? $0.cacheReadTokens
            }
        }
        if let model = obj["modelVersion"] as? String { usage.set { $0.servedModel = model } }
        guard let cand = (obj["candidates"] as? [[String: Any]])?.first else { return nil }
        if let reason = cand["finishReason"] as? String { usage.set { $0.stopReason = reason } }
        if cand["finishReason"] as? String == "SAFETY" { throw LLMError.refused("safety") }
        let parts = (cand["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        // Skip thought summaries; only return answer text.
        return parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
    }

    func stream(_ request: LLMRequest, model: String) -> AsyncThrowingStream<String, Error> {
        var comps = URLComponents(url: baseURL.appendingPathComponent("models/\(model):streamGenerateContent"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        return SSE.streamPOST(url: comps.url!, headers: headers, body: body(for: request, model: model),
                              handle: { [usage = request.usage] in try Self.parse($0, usage: usage) })
    }

    func listModels() async throws -> [String] {
        let obj = try await SSE.getJSON(url: baseURL.appendingPathComponent("models"), headers: headers)
        let models = obj["models"] as? [[String: Any]] ?? []
        return models.compactMap { m -> String? in
            let methods = m["supportedGenerationMethods"] as? [String] ?? []
            guard methods.contains("generateContent"), let name = m["name"] as? String else { return nil }
            return name.replacingOccurrences(of: "models/", with: "")
        }.sorted()
    }
}
