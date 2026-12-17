import Foundation

/// What one model costs, in US dollars per million tokens.
struct ModelPrice: Codable, Equatable, Sendable {
    var input: Double
    var output: Double
    /// Cached input read back. Defaults to a tenth of `input`.
    var cacheRead: Double?
    /// Input written to the cache. Defaults to 1.25 × `input`.
    var cacheWrite: Double?
    /// Prompts longer than this many input tokens are billed at `longInput` / `longOutput`.
    var longAbove: Int?
    var longInput: Double?
    var longOutput: Double?

    init(_ input: Double, _ output: Double, cacheRead: Double? = nil, cacheWrite: Double? = nil,
         longAbove: Int? = nil, longInput: Double? = nil, longOutput: Double? = nil) {
        self.input = Self.clean(input)
        self.output = Self.clean(output)
        self.cacheRead = cacheRead.map(Self.clean)
        self.cacheWrite = cacheWrite.map(Self.clean)
        self.longAbove = longAbove
        self.longInput = longInput.map(Self.clean)
        self.longOutput = longOutput.map(Self.clean)
    }

    private static func clean(_ value: Double) -> Double {
        value.isFinite ? max(0, value) : 0
    }

    private enum CodingKeys: String, CodingKey { case input, output, cacheRead, cacheWrite, longAbove, longInput, longOutput }

    /// Dollars for one call. `input` excludes cached tokens (as Anthropic reports it; `Pricing.cost`
    /// converts other providers' counts first).
    func cost(input: Int, output: Int, cacheRead: Int = 0, cacheWrite: Int = 0) -> Double {
        let prompt = input + cacheRead + cacheWrite
        let long = longAbove.map { prompt > $0 } ?? false
        let inRate = long ? (longInput ?? self.input) : self.input
        let outRate = long ? (longOutput ?? self.output) : self.output
        let readRate = if let cr = self.cacheRead {
            long && self.input > 0 ? cr * (inRate / self.input) : cr
        } else {
            inRate * 0.1
        }
        let writeRate = self.cacheWrite ?? inRate * 1.25
        return (Double(input) * inRate + Double(output) * outRate
                + Double(cacheRead) * readRate + Double(cacheWrite) * writeRate) / 1_000_000
    }
}

extension ModelPrice {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        input = Self.clean((try? c.decode(Double.self, forKey: .input)) ?? 0)
        output = Self.clean((try? c.decode(Double.self, forKey: .output)) ?? 0)
        cacheRead = (try? c.decode(Double.self, forKey: .cacheRead)).map(Self.clean)
        cacheWrite = (try? c.decode(Double.self, forKey: .cacheWrite)).map(Self.clean)
        longAbove = try? c.decode(Int.self, forKey: .longAbove)
        longInput = (try? c.decode(Double.self, forKey: .longInput)).map(Self.clean)
        longOutput = (try? c.decode(Double.self, forKey: .longOutput)).map(Self.clean)
    }
}

/// Prices used to estimate what sessions cost: the built-in list, with the user's overrides on top.
/// Estimates only: providers change prices, and some bill extras (taxes, fees, minimums) iView can't see.
struct PriceBook: Equatable, Sendable {
    /// When the built-in prices were last checked.
    static let checked = "December 2026"

    /// Per-model overrides by model ID, from Settings → Models → Prices.
    var overrides: [String: ModelPrice] = [:]
    /// Deepgram's price per minute of audio per stream, overriding the built-in one.
    var speechPerMinute: Double?

    /// Built-in prices by model ID prefix; the longest matching prefix wins.
    static let builtIn: [String: ModelPrice] = [
        // Anthropic (first-party API rates).
        "claude-fable-5-2": ModelPrice(8, 40, cacheRead: 0.20),
        "claude-mythos-5-2": ModelPrice(8, 40, cacheRead: 0.20),
        "claude-fable-5": ModelPrice(10, 50),
        "claude-mythos-5": ModelPrice(10, 50),
        "claude-opus-5-5": ModelPrice(4, 20, cacheRead: 0.20),
        "claude-opus-5": ModelPrice(5, 25),
        "claude-opus-4-8": ModelPrice(5, 25),
        "claude-opus-4-7": ModelPrice(5, 25),
        "claude-opus-4-6": ModelPrice(5, 25),
        "claude-opus-4-5": ModelPrice(5, 25),
        "claude-opus-4": ModelPrice(15, 75),
        "claude-sonnet-5-5": ModelPrice(2, 10, cacheRead: 0.10),
        "claude-sonnet-5": ModelPrice(2, 10),
        "claude-sonnet-4": ModelPrice(3, 15),
        "claude-haiku-5-5": ModelPrice(0.10, 0.50, longAbove: 100_000, longInput: 0.50, longOutput: 2.50),
        "claude-haiku-4-5": ModelPrice(1, 5),
        // OpenAI.
        "gpt-5": ModelPrice(1.25, 10, cacheRead: 0.125),
        "gpt-5-mini": ModelPrice(0.25, 2, cacheRead: 0.025),
        "gpt-5-nano": ModelPrice(0.05, 0.40, cacheRead: 0.005),
        // Google.
        "gemini-2-5-pro": ModelPrice(1.25, 10, cacheRead: 0.31, longAbove: 200_000, longInput: 2.50, longOutput: 15),
        "gemini-2-5-flash": ModelPrice(0.30, 2.50, cacheRead: 0.075),
        "gemini-2-5-flash-lite": ModelPrice(0.10, 0.40, cacheRead: 0.025),
        // xAI.
        "grok-4": ModelPrice(3, 15, cacheRead: 0.75),
        "grok-4-fast": ModelPrice(0.20, 0.50, cacheRead: 0.05),
        // Mistral.
        "mistral-large": ModelPrice(0.50, 1.50),
        "mistral-medium": ModelPrice(0.40, 2),
        "mistral-small": ModelPrice(0.10, 0.30),
        // DeepSeek (cache misses; hits are a tenth).
        "deepseek-chat": ModelPrice(0.28, 0.42, cacheRead: 0.028),
        "deepseek-reasoner": ModelPrice(0.28, 0.42, cacheRead: 0.028),
        "deepseek-v4-1-flash": ModelPrice(0.0019, 0.50, cacheRead: 0.0019),
        "deepseek-v4-1-flash-1017": ModelPrice(0.0019, 0.33, cacheRead: 0.0019),
        // The scripted model used for tests and key-free runs.
        "fake": ModelPrice(0, 0),
    ]

    /// Deepgram streaming, per minute of audio per stream (pay-as-you-go, not promotional rates).
    static let deepgramPerMinute: [String: Double] = ["nova-3": 0.0077, "nova-2": 0.0058]

    /// "anthropic/claude-sonnet-5.5" or "Claude-Sonnet-5.5-20260101" → "claude-sonnet-5-5".
    static func normalize(_ model: String) -> String {
        var m = model.lowercased()
        if let slash = m.lastIndex(of: "/") { m = String(m[m.index(after: slash)...]) }
        if let colon = m.firstIndex(of: ":") { m = String(m[..<colon]) }
        m = m.replacingOccurrences(of: ".", with: "-")
        m = m.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
        if m.hasSuffix("-latest") { m = String(m.dropLast(7)) }
        return m
    }

    /// The price for a model, or nil when it isn't known (shown as "unpriced").
    func price(provider: String, model: String) -> ModelPrice? {
        if provider == ProviderID.ollama.rawValue { return ModelPrice(0, 0) } // runs on this Mac
        let m = Self.normalize(model)
        if let p = overrides[model] ?? overrides[m] { return p }
        if model.lowercased().hasSuffix(":free") { return ModelPrice(0, 0) }
        let key = Self.builtIn.keys.filter { m == $0 || m.hasPrefix($0 + "-") }.max { $0.count < $1.count }
        return key.flatMap { Self.builtIn[$0] }
    }

    /// Dollars for one call as its provider reported the tokens, or nil if the model isn't priced.
    /// Anthropic reports cached read/write tokens separately from `input`; OpenAI-compatible providers
    /// (including OpenRouter) include both `cached_tokens` and `cache_write_tokens` inside `prompt_tokens`.
    func cost(provider: String, model: String, input: Int, output: Int, cacheRead: Int, cacheWrite: Int) -> Double? {
        guard let price = price(provider: provider, model: model) else { return nil }
        let uncached = provider == ProviderID.anthropic.rawValue ? input : max(0, input - cacheRead - cacheWrite)
        return price.cost(input: uncached, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
    }

    /// Deepgram's price per stream-minute for an interview language.
    func speechRate(language: String) -> Double {
        let override = speechPerMinute.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return override ?? Self.deepgramPerMinute[DeepgramEngine.model(for: language)] ?? 0.0077
    }
}
