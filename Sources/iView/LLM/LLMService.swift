import Foundation

/// Resolves a model role (fast / main / vision) to a concrete provider using current settings and keys.
struct LLMService {
    var settings: AppSettings

    static func provider(for id: ProviderID, settings: AppSettings) throws -> LLMProvider {
        switch id {
        case .anthropic:
            guard let key = Keychain.get(.anthropic) else { throw LLMError.missingKey(.anthropic) }
            return AnthropicProvider(apiKey: key)
        case .openai:
            guard let key = Keychain.get(.openai) else { throw LLMError.missingKey(.openai) }
            return OpenAIProvider(apiKey: key)
        case .gemini:
            guard let key = Keychain.get(.gemini) else { throw LLMError.missingKey(.gemini) }
            return GeminiProvider(apiKey: key)
        case .ollama:
            let url = URL(string: settings.ollamaBaseURL) ?? URL(string: "http://localhost:11434")!
            return OpenAIProvider(apiKey: nil, baseURL: url, isOllama: true)
        }
    }

    func model(_ role: ModelRole) -> ModelRef {
        settings.models[role] ?? AppSettings().models[role]!
    }

    func stream(_ role: ModelRole, _ request: LLMRequest) -> AsyncThrowingStream<String, Error> {
        let ref = model(role)
        do {
            let p = try Self.provider(for: ref.provider, settings: settings)
            return p.stream(request, model: ref.model)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    func complete(_ role: ModelRole, _ request: LLMRequest) async throws -> String {
        var out = ""
        for try await chunk in stream(role, request) { out += chunk }
        return out
    }

    /// Asks for JSON and decodes it, tolerating code fences or prose around the object.
    func completeJSON<T: Decodable>(_ role: ModelRole, _ request: LLMRequest, as type: T.Type) async throws -> T {
        let text = try await complete(role, request)
        guard let json = JSONExtract.firstObject(in: text), let data = json.data(using: .utf8) else {
            throw LLMError.badResponse(text)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

enum JSONExtract {
    /// Returns the first balanced `{...}` or `[...]` in `text`, skipping braces inside strings.
    static func firstObject(in text: String) -> String? {
        let chars = Array(text)
        guard let start = chars.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        let open = chars[start], close: Character = open == "{" ? "}" : "]"
        var depth = 0, inString = false, escaped = false
        for i in start..<chars.count {
            let c = chars[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            if c == "\"" { inString = true } else if c == open { depth += 1 } else if c == close {
                depth -= 1
                if depth == 0 { return String(chars[start...i]) }
            }
        }
        return nil
    }
}
