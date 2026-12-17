import Foundation

/// Usage and budget information for an OpenRouter API key (`GET /api/v1/key`).
struct OpenRouterKeyInfo: Equatable, Sendable {
    var usage: Double
    var usageDaily: Double?
    var usageMonthly: Double?
    var limitRemaining: Double?

    var summary: String {
        var parts: [String] = []
        if let usageDaily { parts.append("Today \(SessionCost.format(usageDaily))") }
        if let usageMonthly { parts.append("Month \(SessionCost.format(usageMonthly))") }
        if let limitRemaining {
            parts.append("\(SessionCost.format(limitRemaining)) left")
        } else {
            parts.append("Total \(SessionCost.format(usage))")
        }
        return parts.joined(separator: " · ")
    }

    var note: String { "OpenRouter key: \(summary)" }
}

/// Exact cost and token breakdown for one OpenRouter generation (`GET /api/v1/generation?id=…`).
struct OpenRouterGenerationCost: Equatable, Sendable {
    var id: String
    var totalCost: Double
    var inputTokens: Int?
    var outputTokens: Int?
    var cacheReadTokens: Int?
}

/// OpenRouter billing helpers (exact response parsing plus key and generation lookups).
enum OpenRouterBilling {
    static func finiteDouble(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    static func nonNegativeDouble(_ value: Any?) -> Double? {
        guard let d = finiteDouble(value), d >= 0 else { return nil }
        return d
    }

    static func nonNegativeInt(_ value: Any?) -> Int? {
        guard let d = nonNegativeDouble(value), d < Double(Int.max) else { return nil }
        return Int(d)
    }

    static func parseKeyInfo(_ json: [String: Any]) -> OpenRouterKeyInfo? {
        guard let data = json["data"] as? [String: Any],
              let usage = nonNegativeDouble(data["usage"]) else { return nil }
        return OpenRouterKeyInfo(
            usage: usage,
            usageDaily: nonNegativeDouble(data["usage_daily"]),
            usageMonthly: nonNegativeDouble(data["usage_monthly"]),
            limitRemaining: finiteDouble(data["limit_remaining"])
        )
    }

    static func parseGenerationCost(_ json: [String: Any]) -> OpenRouterGenerationCost? {
        guard let data = json["data"] as? [String: Any],
              let id = data["id"] as? String, !id.isEmpty,
              let totalCost = nonNegativeDouble(data["total_cost"]) else { return nil }
        return OpenRouterGenerationCost(
            id: id,
            totalCost: totalCost,
            inputTokens: nonNegativeInt(data["native_tokens_prompt"]) ?? nonNegativeInt(data["tokens_prompt"]),
            outputTokens: nonNegativeInt(data["native_tokens_completion"]) ?? nonNegativeInt(data["tokens_completion"]),
            cacheReadTokens: nonNegativeInt(data["native_tokens_cached"])
        )
    }

    static func fetchKeyInfo(apiKey: String) async throws -> OpenRouterKeyInfo {
        let url = OpenAIProvider.Flavor.openrouter.base.appendingPathComponent("key")
        let obj = try await SSE.getJSON(url: url, headers: OpenAIProvider.bearerHeaders(apiKey))
        guard let info = parseKeyInfo(obj) else {
            throw LLMError.badResponse("Unexpected OpenRouter key response")
        }
        return info
    }

    static func fetchGenerationCost(id: String, apiKey: String) async throws -> OpenRouterGenerationCost? {
        let base = OpenAIProvider.Flavor.openrouter.base.appendingPathComponent("generation")
        var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "id", value: id)]
        guard let url = comps.url else { return nil }
        let obj = try await SSE.getJSON(url: url, headers: OpenAIProvider.bearerHeaders(apiKey))
        return parseGenerationCost(obj)
    }
}
