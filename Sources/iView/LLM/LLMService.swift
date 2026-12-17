import Foundation

/// Why a model call was made; recorded in traces so latency and cost can be broken down.
enum LLMPurpose: String, Codable, CaseIterable, Sendable {
    case instant, full, refine, update, verify, detect, report, qa, prep, mock, ask, judge, other

    /// What the call was for, in words (cost breakdowns).
    var label: String {
        switch self {
        case .full: "answers"
        case .instant: "first lines"
        case .detect: "question detection"
        case .refine: "refinements"
        case .update: "answer updates"
        case .verify: "answer checks"
        case .report: "report"
        case .qa: "Copilot QA"
        case .mock: "mock interviewer"
        case .ask: "questions"
        case .judge: "judging"
        case .prep: "prep"
        case .other: "other"
        }
    }
}

/// Anything that can stream text for a model role. `LLMService` talks to real providers;
/// `FakeLLM` returns scripted text for tests and key-free end-to-end runs.
/// Use `stream`/`complete`/`completeJSON` (from the extension), which trace every call.
protocol LLMClient: Sendable {
    func model(_ role: ModelRole) -> ModelRef
    func rawStream(_ role: ModelRole, _ request: LLMRequest) -> AsyncThrowingStream<String, Error>
}

extension LLMClient {
    /// Streams a call and records it in the current session trace: prompts, timings, tokens, outcome.
    func stream(_ role: ModelRole, _ request: LLMRequest, purpose: LLMPurpose = .other,
                answerID: UUID? = nil, trace: Bool? = nil) -> AsyncThrowingStream<String, Error> {
        var request = request
        let usage = LLMUsage()
        request.usage = usage
        let ref = model(role)
        let callID = UUID().uuidString
        let shouldTrace = trace ?? (purpose != .prep)
        let tracer = shouldTrace ? Trace.current : nil
        let started = Date()
        if let tracer {
            let convo = request.messages.map { "[\($0.role.rawValue)\($0.images.isEmpty ? "" : " +\($0.images.count) image(s)")]\n\($0.text)" }
                .joined(separator: "\n\n")
            tracer.log(TraceType.llmCall, answerID: answerID, [
                "call": .string(callID), "purpose": .string(purpose.rawValue), "role": .string(role.rawValue),
                "provider": .string(ref.provider.rawValue), "model": .string(ref.model),
                "system": .string(tracer.blob(request.system)), "messages": .string(tracer.blob(convo)),
                "images": .n(request.messages.reduce(0) { $0 + $1.images.count }),
                "maxTokens": .n(request.maxTokens), "effort": .string(request.effort.rawValue),
                "minimalLatency": .bool(request.minimalLatency),
            ])
        }
        let inner = rawStream(role, request)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var first: Date?
                var text = ""
                func ms(_ d: Date?) -> TraceValue { .n(d.map { Int($0.timeIntervalSince(started) * 1000) }) }
                // A call outside any session trace (prep, autofill, replays) goes to the usage log
                // instead, so its cost still counts.
                func logUsage(_ result: String) {
                    guard tracer == nil, let log = UsageLog.shared else { return }
                    let u = usage.snapshot
                    log.record(UsageLog.Entry(call: callID, purpose: purpose.rawValue, provider: ref.provider.rawValue, model: ref.model,
                                              inputTokens: u.inputTokens, outputTokens: u.outputTokens,
                                              cacheReadTokens: u.cacheReadTokens, cacheWriteTokens: u.cacheWriteTokens,
                                              cost: u.cost, outcome: result))
                }
                func outcome() -> [String: TraceValue] {
                    let u = usage.snapshot
                    var data: [String: TraceValue] = [
                        "call": .string(callID), "purpose": .string(purpose.rawValue), "model": .string(ref.model),
                        "ttftMs": ms(first), "totalMs": ms(Date()), "chars": .n(text.count),
                        "inputTokens": .n(u.inputTokens), "outputTokens": .n(u.outputTokens),
                        "cacheReadTokens": .n(u.cacheReadTokens), "cacheWriteTokens": .n(u.cacheWriteTokens),
                        "stopReason": .s(u.stopReason), "servedModel": .s(u.servedModel),
                    ]
                    if let cost = u.cost { data["cost"] = .number(cost) }
                    if let genID = u.generationID { data["generationID"] = .string(genID) }
                    return data
                }
                func finishCancelled() {
                    tracer?.log(TraceType.llmCancelled, answerID: answerID, outcome())
                    logUsage("cancelled")
                    let u = usage.snapshot
                    guard self is LLMService, ref.provider == .openrouter, u.cost == nil,
                          let genID = u.generationID,
                          let apiKey = Secrets.get(.openrouter) else { return }
                    guard tracer != nil || UsageLog.shared != nil else { return }
                    let sessionID = tracer?.sessionID
                    Task.detached(priority: .utility) { [callID, genID, tracer, answerID, apiKey, purpose = purpose.rawValue, provider = ref.provider.rawValue, model = ref.model, sessionID] in
                        for delay in [1.5, 2.0] {
                            try? await Task.sleep(for: .seconds(delay))
                            if let g = try? await OpenRouterBilling.fetchGenerationCost(id: genID, apiKey: apiKey) {
                                if let tracer {
                                    tracer.appendLate(TraceType.llmCost, answerID: answerID, [
                                        "call": .string(callID), "generationID": .string(genID),
                                        "cost": .number(g.totalCost), "inputTokens": .n(g.inputTokens),
                                        "outputTokens": .n(g.outputTokens), "cacheReadTokens": .n(g.cacheReadTokens),
                                    ]) {
                                        if let sessionID {
                                            NotificationCenter.default.post(name: .iViewTraceCostUpdated, object: sessionID)
                                        }
                                    }
                                } else {
                                    UsageLog.shared?.record(UsageLog.Entry(call: callID, purpose: purpose, provider: provider, model: model,
                                                                           inputTokens: g.inputTokens, outputTokens: g.outputTokens,
                                                                           cacheReadTokens: g.cacheReadTokens, cacheWriteTokens: nil,
                                                                           cost: g.totalCost, outcome: "cost"))
                                }
                                return
                            }
                        }
                    }
                }
                do {
                    for try await chunk in inner {
                        if first == nil {
                            first = Date()
                            tracer?.log(TraceType.llmFirst, answerID: answerID, ["call": .string(callID), "ttftMs": ms(first)])
                        }
                        text += chunk
                        continuation.yield(chunk)
                    }
                    if Task.isCancelled {
                        finishCancelled()
                    } else {
                        var data = outcome()
                        if let tracer { data["response"] = .string(tracer.blob(text)) }
                        tracer?.log(TraceType.llmDone, answerID: answerID, data)
                        logUsage("done")
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        finishCancelled()
                    } else {
                        var data = outcome()
                        data["error"] = .string(error.localizedDescription)
                        tracer?.log(TraceType.llmError, answerID: answerID, data)
                        logUsage("error")
                        Log.error(.llm, "\(purpose.rawValue) call to \(ref.provider.rawValue):\(ref.model) failed")
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { task.cancel() }
            }
        }
    }

    func complete(_ role: ModelRole, _ request: LLMRequest, purpose: LLMPurpose = .other, answerID: UUID? = nil) async throws -> String {
        var out = ""
        for try await chunk in stream(role, request, purpose: purpose, answerID: answerID) { out += chunk }
        return out
    }

    /// Asks for JSON and decodes it, tolerating code fences or prose around the object.
    func completeJSON<T: Decodable>(_ role: ModelRole, _ request: LLMRequest, as type: T.Type,
                                    purpose: LLMPurpose = .other, answerID: UUID? = nil) async throws -> T {
        try JSONExtract.decode(T.self, from: try await complete(role, request, purpose: purpose, answerID: answerID))
    }
}

/// Resolves a model role (fast / main / vision) to a concrete provider using current settings and keys.
struct LLMService: LLMClient {
    var settings: AppSettings

    static let availabilityPrompt = "Reply with OK."

    static func availabilityRequest(for role: ModelRole) -> LLMRequest {
        // A synthetic 64 × 64 black PNG exercises image input without capturing the screen.
        let png = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAAAAACPAi4CAAAAG0lEQVR4nO3BgQAAAADDoPlT3+AEVQEAAAB8AxBAAAFGOA0dAAAAAElFTkSuQmCC"
        let images = role == .vision ? [LLMImage(data: Data(base64Encoded: png)!)] : []
        return LLMRequest(system: availabilityPrompt, messages: [.user("Ping", images: images)],
                          maxTokens: 128, minimalLatency: true)
    }

    @discardableResult
    func checkAvailability(_ role: ModelRole) async throws -> ModelRef {
        let effective = model(role)
        let client = Self.client(settings: settings)
        let reply = try await client.complete(role, Self.availabilityRequest(for: role), purpose: .other)
        guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMError.badResponse("The model returned no text.")
        }
        return effective
    }

    static func provider(for id: ProviderID, settings: AppSettings) throws -> LLMProvider {
        switch id {
        case .anthropic:
            guard let key = Secrets.get(.anthropic) else { throw LLMError.missingKey(.anthropic) }
            return AnthropicProvider(apiKey: key)
        case .openai, .xai, .mistral, .deepseek, .openrouter:
            guard let secret = id.secretKey, let key = Secrets.get(secret) else { throw LLMError.missingKey(id) }
            let flavor: OpenAIProvider.Flavor = switch id {
            case .xai: .xai
            case .mistral: .mistral
            case .deepseek: .deepseek
            case .openrouter: .openrouter
            default: .openai
            }
            return OpenAIProvider(apiKey: key, flavor: flavor)
        case .gemini:
            guard let key = Secrets.get(.gemini) else { throw LLMError.missingKey(.gemini) }
            return GeminiProvider(apiKey: key)
        case .ollama:
            let raw = settings.ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = normalizedOllamaURL(raw)
            return OpenAIProvider(apiKey: nil, flavor: .ollama(url))
        }
    }

    static func normalizedOllamaURL(_ raw: String) -> URL {
        let fallback = URL(string: "http://localhost:11434")!
        guard !raw.isEmpty else { return fallback }
        let withScheme = raw.contains("://") ? raw : "http://\(raw)"
        guard var comps = URLComponents(string: withScheme), comps.host != nil else { return fallback }
        if comps.path == "/v1" || comps.path == "/v1/" || comps.path == "/" {
            comps.path = ""
        }
        return comps.url ?? fallback
    }

    func model(_ role: ModelRole) -> ModelRef {
        guard settings.useOtherProviders else { return configured(role) }
        return ModelFallback.effective(configured(role), role: role, hasKey: Self.hasKey)
    }

    func configured(_ role: ModelRole) -> ModelRef {
        settings.models[role] ?? AppSettings().models[role]!
    }

    static func hasKey(_ id: ProviderID) -> Bool {
        guard let secret = id.secretKey else { return true } // Ollama needs none
        return Secrets.get(secret) != nil
    }

    func rawStream(_ role: ModelRole, _ request: LLMRequest) -> AsyncThrowingStream<String, Error> {
        let ref = model(role)
        do {
            let p = try Self.provider(for: ref.provider, settings: settings)
            return p.stream(request, model: ref.model)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    /// The client the app should use: real providers, or `FakeLLM` when `IVIEW_FAKE_LLM=1`.
    static func client(settings: AppSettings) -> any LLMClient {
        ProcessInfo.processInfo.environment["IVIEW_FAKE_LLM"] == "1" ? FakeLLM(settings: settings) : LLMService(settings: settings)
    }
}

/// When the provider a role is set to has no API key, the call goes to one that has: the same
/// model through OpenRouter if that key exists, else another provider's model for the role.
/// So a model choice that doesn't match the saved keys degrades instead of failing every call.
enum ModelFallback {
    /// Where substitutes come from after OpenRouter (which keeps the same model), in order.
    static let order: [ProviderID] = [.anthropic, .openai, .gemini, .xai, .mistral, .deepseek]

    static func effective(_ ref: ModelRef, role: ModelRole, hasKey: (ProviderID) -> Bool) -> ModelRef {
        guard ref.provider != .ollama, !hasKey(ref.provider) else { return ref }
        if hasKey(.openrouter), let id = openRouterID(ref) { return ModelRef(provider: .openrouter, model: id) }
        for p in order where p != ref.provider && hasKey(p) {
            if let m = p.defaultModel(for: role) { return ModelRef(provider: p, model: m) }
        }
        return ref // nothing usable: the call fails with "No API key set for …"
    }

    /// The model's OpenRouter ID: "claude-sonnet-5-5" → "anthropic/claude-sonnet-5.5".
    static func openRouterID(_ ref: ModelRef) -> String? {
        var m = ref.model.trimmingCharacters(in: .whitespaces)
        guard !m.isEmpty else { return nil }
        switch ref.provider {
        case .anthropic:
            m = m.replacingOccurrences(of: "-\\d{8}$", with: "", options: .regularExpression) // dated snapshot
                .replacingOccurrences(of: "-(\\d+)-(\\d+)$", with: "-$1.$2", options: .regularExpression)
            return "anthropic/\(m)"
        case .openai: return "openai/\(m)"
        case .gemini: return "google/\(m)"
        case .xai: return "x-ai/\(m)"
        case .mistral: return "mistralai/\(m.replacingOccurrences(of: "-latest", with: ""))"
        case .deepseek: return "deepseek/\(m)"
        case .openrouter: return m
        case .ollama: return nil
        }
    }

    /// The roles a session needs that will run on a substitute, for a notice when it starts.
    static func substitutions(_ settings: AppSettings, hasKey: (ProviderID) -> Bool) -> [(role: ModelRole, from: ModelRef, to: ModelRef)] {
        ModelRole.allCases.compactMap { role in
            let from = settings.models[role] ?? AppSettings().models[role]!
            let to = settings.useOtherProviders ? effective(from, role: role, hasKey: hasKey) : from
            let usable = hasKey(to.provider)
            return to == from && usable ? nil : (role, from, to) // moved, or can't run at all
        }
    }
}

/// Scripted, key-free model for tests and end-to-end runs (`IVIEW_FAKE_LLM=1`).
/// Classification prompts get a JSON verdict; everything else gets a short canned answer.
struct FakeLLM: LLMClient {
    var settings = AppSettings()
    var delay: Duration = .milliseconds(15)
    var responder: @Sendable (ModelRole, LLMRequest) -> String = { FakeLLM.defaultResponse($0, $1) }

    func model(_ role: ModelRole) -> ModelRef { ModelRef(provider: .anthropic, model: "fake-\(role.rawValue)") }

    func rawStream(_ role: ModelRole, _ request: LLMRequest) -> AsyncThrowingStream<String, Error> {
        let text = responder(role, request)
        let usage = request.usage
        let delay = delay
        return AsyncThrowingStream { continuation in
            let task = Task {
                usage.set { $0.inputTokens = (request.system.count + request.messages.reduce(0) { $0 + $1.text.count }) / 4 }
                var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                for i in words.indices.dropLast() { words[i] += " " }
                for w in words {
                    try? await Task.sleep(for: delay)
                    if Task.isCancelled { break }
                    continuation.yield(w)
                }
                usage.set { $0.outputTokens = text.count / 4; $0.stopReason = "end_turn"; $0.servedModel = "fake" }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @Sendable static func defaultResponse(_ role: ModelRole, _ request: LLMRequest) -> String {
        let prompt = request.messages.last?.text ?? ""
        if request.system == QuestionDetector.systemPrompt {
            let last = prompt.components(separatedBy: "\n").last { $0.hasPrefix("INTERVIEWER") } ?? ""
            let q = last.components(separatedBy: ": ").dropFirst().joined(separator: ": ")
            let needs = QuestionDetector.heuristicScore(q) >= 0.5 || prompt.contains("pressed 'answer now'")
            let escaped = q.replacingOccurrences(of: "\"", with: "'")
            return #"{"needsAnswer": \#(needs), "question": "\#(escaped)", "mode": "behavioral", "isFollowUp": false}"#
        }
        if prompt.contains("Reply with exactly \"OK\"") { return "OK" }
        if request.system == AnswerJudge.system {
            return prompt.contains("## SCRIPT A")
                ? #"{"winner": "tie", "scoreA": 6, "scoreB": 6, "reason": "Fake judge: no real comparison."}"#
                : #"{"score": 6, "pass": false, "reason": "Fake judge: no real grading."}"#
        }
        if request.system == CopilotQA.system {
            return #"{"summary": "Fake QA review.", "scores": {"detection": 5}, "findings": []}"#
        }
        if prompt.contains("INSTANT MODE") { return "At my last role I led this project." }
        return "At my last company I ⟦led a team of five⟧ to rebuild the payments service. We cut latency by ⟦40%⟧ and I'd do it the same way again."
    }
}

enum JSONExtract {
    /// The first JSON object in a model's reply, decoded. A reply without one is `badResponse`, and an empty
    /// one says so (a reasoning model can spend its whole output budget thinking and write nothing).
    static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        let candidates = balancedCandidates(in: text)
        if !candidates.isEmpty {
            let decoder = JSONDecoder()
            var lastError: Error?
            for candidate in candidates {
                guard let data = candidate.data(using: .utf8) else { continue }
                do {
                    return try decoder.decode(T.self, from: data)
                } catch {
                    lastError = error
                }
            }
            if let lastError { throw lastError }
        }
        throw LLMError.badResponse(text.isEmpty ? "an empty reply (the model may have spent its whole output budget thinking)" : "no JSON object in the reply")
    }

    /// Returns the first balanced `{...}` (preferring fenced JSON blocks and objects over arrays), skipping braces inside strings.
    static func firstObject(in text: String) -> String? {
        balancedCandidates(in: text).first
    }

    private static func balancedCandidates(in text: String) -> [String] {
        var out: [String] = []
        if let regex = try? NSRegularExpression(pattern: "```(?:json)?\\s*\\n([\\s\\S]*?)```", options: .caseInsensitive) {
            let ns = text as NSString
            for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let inner = ns.substring(with: m.range(at: 1))
                out += scanBalanced(in: inner, preferred: "{")
                out += scanBalanced(in: inner, preferred: "[")
            }
        }
        out += scanBalanced(in: text, preferred: "{")
        out += scanBalanced(in: text, preferred: "[")
        var seen: Set<String> = []
        return out.filter { seen.insert($0).inserted }
    }

    private static func scanBalanced(in text: String, preferred open: Character) -> [String] {
        let close: Character = open == "{" ? "}" : "]"
        let chars = Array(text)
        var results: [String] = []
        var i = 0
        while i < chars.count {
            if chars[i] == open {
                var depth = 0, inString = false, escaped = false
                var end: Int?
                for j in i..<chars.count {
                    let c = chars[j]
                    if inString {
                        if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                        continue
                    }
                    if c == "\"" { inString = true } else if c == open { depth += 1 } else if c == close {
                        depth -= 1
                        if depth == 0 { end = j; break }
                    }
                }
                if let end {
                    results.append(String(chars[i...end]))
                    i = end + 1
                    continue
                }
            }
            i += 1
        }
        return results
    }
}
