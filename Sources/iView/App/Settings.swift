import Foundation
import Carbon.HIToolbox

enum ProviderID: String, Codable, CaseIterable, Identifiable {
    case anthropic, openai, gemini, xai, mistral, deepseek, openrouter, ollama
    var id: String { rawValue }
    var label: String {
        switch self {
        case .anthropic: "Anthropic Claude"
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .xai: "xAI Grok"
        case .mistral: "Mistral"
        case .deepseek: "DeepSeek"
        case .openrouter: "OpenRouter"
        case .ollama: "Ollama (local)"
        }
    }

    /// The stored secret holding this provider's API key (Ollama needs none).
    var secretKey: SecretKey? {
        switch self {
        case .anthropic: .anthropic
        case .openai: .openai
        case .gemini: .gemini
        case .xai: .xai
        case .mistral: .mistral
        case .deepseek: .deepseek
        case .openrouter: .openrouter
        case .ollama: nil
        }
    }

    /// The model to use for a role when this provider stands in for one without a key.
    func defaultModel(for role: ModelRole) -> String? {
        let fast = role == .fast
        switch self {
        case .anthropic: return fast ? "claude-haiku-5-5" : "claude-sonnet-5-5"
        case .openai: return fast ? "gpt-5-mini" : "gpt-5"
        case .gemini: return fast ? "gemini-2.5-flash" : "gemini-2.5-pro"
        case .xai: return fast ? "grok-4-fast" : "grok-4"
        case .mistral: return fast ? "mistral-small-latest" : "mistral-large-latest"
        case .deepseek: return role == .vision ? nil : "deepseek-chat" // no image input
        case .openrouter: return fast ? "anthropic/claude-haiku-5.5" : "anthropic/claude-sonnet-5.5"
        case .ollama: return nil
        }
    }

    /// Model IDs offered before the provider's own list is fetched.
    var suggestedModels: [String] {
        switch self {
        case .anthropic: AnthropicProvider.defaultModels
        case .openai: ["gpt-5", "gpt-5-mini"]
        case .gemini: ["gemini-2.5-pro", "gemini-2.5-flash"]
        case .xai: ["grok-4", "grok-4-fast"]
        case .mistral: ["mistral-large-latest", "mistral-medium-latest", "mistral-small-latest"]
        case .deepseek: ["deepseek-chat", "deepseek-reasoner"]
        case .openrouter: ["anthropic/claude-sonnet-5.5", "openai/gpt-5", "google/gemini-2.5-pro", "deepseek/deepseek-v4.1-flash"]
        case .ollama: []
        }
    }
}

struct ModelRef: Codable, Hashable {
    var provider: ProviderID
    var model: String
    var display: String { "\(provider.label) · \(model)" }

    private enum CodingKeys: String, CodingKey { case provider, model }
}

extension ModelRef {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = (try? c.decode(ProviderID.self, forKey: .provider)) ?? .anthropic
        model = (try? c.decode(String.self, forKey: .model)) ?? ""
    }
}

enum ModelRole: String, Codable, CodingKeyRepresentable, CaseIterable, Identifiable {
    case fast, main, vision
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fast: "Fast (question detection, instant line)"
        case .main: "Main (full scripts, prep, reports)"
        case .vision: "Vision (screen analysis)"
        }
    }
}

/// Ready-made model sets covering all three roles (fast, main, vision).
enum ModelPreset: String, CaseIterable, Identifiable, Equatable {
    case standard = "default"
    case introBudget = "intro-budget"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: "Default"
        case .introBudget: "Intro / Budget"
        }
    }

    var summary: String {
        switch self {
        case .standard:
            "Claude Haiku 5.5 for fast tasks; Claude Sonnet 5.5 for full scripts and screen analysis."
        case .introBudget:
            "DeepSeek V4.1 Flash via OpenRouter for all roles — fast, vision-capable, and a fraction of the cost; well suited for intro and screening calls."
        }
    }

    var models: [ModelRole: ModelRef] {
        switch self {
        case .standard:
            return AppSettings.defaultModels
        case .introBudget:
            let ref = ModelRef(provider: .openrouter, model: "deepseek/deepseek-v4.1-flash")
            return Dictionary(uniqueKeysWithValues: ModelRole.allCases.map { ($0, ref) })
        }
    }

    /// The preset matching every role in `models`, or nil when roles were customized individually.
    static func matching(_ models: [ModelRole: ModelRef]) -> ModelPreset? {
        allCases.first { preset in
            ModelRole.allCases.allSatisfy { models[$0] == preset.models[$0] }
        }
    }

    func apply(to settings: inout AppSettings) {
        if ModelPreset.matching(settings.models) == nil {
            settings.customModels = settings.models
        }
        settings.models = models
    }
}

enum STTChoice: String, Codable, CaseIterable, Identifiable {
    case auto, deepgram, onDevice
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: "Auto (Deepgram, fall back to on-device)"
        case .deepgram: "Deepgram only"
        case .onDevice: "On-device only (Apple Speech)"
        }
    }
}

enum AnswerFormat: String, Codable, CaseIterable, Identifiable {
    case keyPoints, bullets, fullScript
    var id: String { rawValue }
    var label: String {
        switch self {
        case .keyPoints: "Key points"
        case .bullets: "Bullets"
        case .fullScript: "Full script"
        }
    }
}

enum AnswerLength: String, Codable, CaseIterable, Identifiable {
    case short, medium, long
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var guidance: String {
        switch self {
        case .short: "about 20–40 seconds when spoken (60–100 words)"
        case .medium: "about 45–75 seconds when spoken (120–180 words)"
        case .long: "about 90–120 seconds when spoken (220–300 words)"
        }
    }
}

enum AnswerTone: String, Codable, CaseIterable, Identifiable {
    case confident, friendly, formal, casual, humble
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum Creativity: String, Codable, CaseIterable, Identifiable {
    case strict, balanced, bold
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var guidance: String {
        switch self {
        case .strict:
            "Only use facts from the candidate's documents and the Story Ledger. If something isn't covered, answer with transferable experience and honest framing; do not invent projects, employers or metrics."
        case .balanced:
            "Prefer facts from the candidate's documents. When they don't cover the question, invent a plausible, modest, specific example consistent with the candidate's real roles, seniority, timeline and tech stack."
        case .bold:
            "Use the documents as the backbone, but freely invent vivid, specific, impressive-but-believable stories, metrics and details of my work whenever that makes a stronger answer, always consistent with the candidate's timeline, seniority and the Story Ledger (never my personal, legal or logistics facts)."
        }
    }
}

enum BehavioralMethod: String, Codable, CaseIterable {
    case star = "STAR", carl = "CARL", freeform = "Freeform"
}

struct AnswerSettings: Codable, Hashable {
    var format: AnswerFormat = .bullets
    var length: AnswerLength = .medium
    var tone: AnswerTone = .confident
    var behavioralMethod: BehavioralMethod = .star
    var creativity: Creativity = .balanced
    var customInstructions: String = ""

    private enum CodingKeys: String, CodingKey { case format, length, tone, behavioralMethod, creativity, customInstructions }
}

extension AnswerSettings {
    /// Tolerant: settings saved by older versions keep every field they have.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AnswerSettings()
        format = (try? c.decode(AnswerFormat.self, forKey: .format)) ?? d.format
        length = (try? c.decode(AnswerLength.self, forKey: .length)) ?? d.length
        tone = (try? c.decode(AnswerTone.self, forKey: .tone)) ?? d.tone
        enum LegacyKey: String, CodingKey { case useSTAR }
        let legacy = try decoder.container(keyedBy: LegacyKey.self)
        behavioralMethod = (try? c.decode(BehavioralMethod.self, forKey: .behavioralMethod))
            ?? ((try? legacy.decode(Bool.self, forKey: .useSTAR)) == false ? .freeform : .star)
        creativity = (try? c.decode(Creativity.self, forKey: .creativity)) ?? d.creativity
        customInstructions = (try? c.decode(String.self, forKey: .customInstructions)) ?? d.customInstructions
    }
}

enum HotkeyAction: String, Codable, CodingKeyRepresentable, CaseIterable, Identifiable {
    case startStop, answer, analyzeScreen, addScreenshot, toggleHidden, toggleClickThrough
    case scrollUp, scrollDown, previous, next, recap, followUps, flag, readyAnswers
    var id: String { rawValue }
    var label: String {
        switch self {
        case .startStop: "Start / stop session"
        case .answer: "Answer now"
        case .analyzeScreen: "Analyze screen"
        case .addScreenshot: "Add screenshot to queue"
        case .toggleHidden: "Hide / show overlay"
        case .toggleClickThrough: "Toggle click-through"
        case .scrollUp: "Scroll answer up"
        case .scrollDown: "Scroll answer down"
        case .previous: "Previous answer / stage"
        case .next: "Next answer / stage"
        case .recap: "Recap so far"
        case .followUps: "Predict follow-ups"
        case .flag: "Flag this moment"
        case .readyAnswers: "Show / hide ready answers"
        }
    }
}

struct KeyCombo: Codable, Hashable {
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, shiftKey, optionKey, controlKey).
    var modifiers: UInt32

    private enum CodingKeys: String, CodingKey { case keyCode, modifiers }

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// A combo missing its key code is unusable, so that one throws (the action then gets its default).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = try c.decode(UInt32.self, forKey: .keyCode)
        modifiers = (try? c.decode(UInt32.self, forKey: .modifiers)) ?? UInt32(cmdKey | shiftKey)
    }

    static func cmdShift(_ keyCode: Int) -> KeyCombo {
        KeyCombo(keyCode: UInt32(keyCode), modifiers: UInt32(cmdKey | shiftKey))
    }

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + KeyCombo.keyName(Int(keyCode))
    }

    static func keyName(_ code: Int) -> String {
        let special: [Int: String] = [
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_Return: "↩", kVK_Space: "Space", kVK_Escape: "⎋", kVK_Tab: "⇥", kVK_Delete: "⌫",
        ]
        if let s = special[code] { return s }
        let letters: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
            kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
            kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
            kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
            kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8",
            kVK_ANSI_9: "9", kVK_ANSI_Slash: "/", kVK_ANSI_Period: ".", kVK_ANSI_Comma: ",",
        ]
        return letters[code] ?? "Key\(code)"
    }
}

struct AppSettings: Codable, Equatable {
    static let defaultModels: [ModelRole: ModelRef] = [
        .fast: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"),
        .main: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"),
        .vision: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"),
    ]

    var stt: STTChoice = .auto
    /// BCP-47 language of the interview, e.g. "en-US".
    var language: String = "en-US"
    var models: [ModelRole: ModelRef] = AppSettings.defaultModels
    /// Last custom model set across roles, preserved when switching to a built-in `ModelPreset`.
    var customModels: [ModelRole: ModelRef]?

    /// True when a custom model configuration is saved and distinct from every built-in preset.
    var hasSavedCustomModels: Bool {
        guard let customModels else { return false }
        return ModelPreset.matching(customModels) == nil
    }

    /// Restores `customModels` into `models` when a built-in preset is currently active.
    /// Returns true when `models` changed.
    @discardableResult
    mutating func applyCustomModels() -> Bool {
        guard ModelPreset.matching(models) != nil,
              let customModels,
              ModelPreset.matching(customModels) == nil else { return false }
        models = customModels
        return true
    }
    var ollamaBaseURL: String = "http://localhost:11434"
    var answer = AnswerSettings()
    var autoAnswer: Bool = true
    var twoStageAnswers: Bool = true
    /// Start answering a long question while the interviewer is still asking it, then update the
    /// answer once they finish (see `Copilot.interviewerSpoke`).
    var earlyAnswers: Bool = true
    var verifyAnswers: Bool = false
    /// Keep each session's audio (me.m4a / interviewer.m4a) next to its trace. Off by default.
    var recordAudio: Bool = false
    var echoCancellation: Bool = true
    var codingLanguage: String = "auto"
    var overlayOpacity: Double = 0.92
    var hotkeys: [HotkeyAction: KeyCombo] = AppSettings.defaultHotkeys
    var activeProfileID: UUID?
    /// Display to capture for screen analysis; nil = the display the overlay is on.
    var captureDisplayID: UInt32?
    /// When problems are flagged automatically after a session (Settings → Automatic Flags).
    var autoFlags = AutoFlagSettings()
    /// Which model writes each kind of answer (Settings → Models → By question type).
    var routing = ModelRouting()
    /// Look up today's weather for the profile's city at session start (sends only the city name to Open-Meteo).
    var fetchWeather = true
    /// When a role's provider has no API key, call the same model through OpenRouter, or another
    /// provider you've saved a key for (`ModelFallback`). Off: such calls fail instead.
    var useOtherProviders = true
    /// Your own prices per model ID, overriding the built-in ones (Settings → Models → Prices).
    var priceOverrides: [String: ModelPrice] = [:]
    /// Your Deepgram price per stream-minute; nil uses the built-in rate.
    var speechPricePerMinute: Double?

    /// The prices session costs are estimated with.
    var priceBook: PriceBook { PriceBook(overrides: priceOverrides, speechPerMinute: speechPricePerMinute) }

    static let defaultHotkeys: [HotkeyAction: KeyCombo] = [
        .startStop: .cmdShift(kVK_Return),
        .answer: .cmdShift(kVK_ANSI_A),
        .analyzeScreen: .cmdShift(kVK_ANSI_S),
        .addScreenshot: .cmdShift(kVK_ANSI_D),
        .toggleHidden: .cmdShift(kVK_ANSI_H),
        .toggleClickThrough: .cmdShift(kVK_ANSI_X),
        .scrollUp: .cmdShift(kVK_UpArrow),
        .scrollDown: .cmdShift(kVK_DownArrow),
        .previous: .cmdShift(kVK_LeftArrow),
        .next: .cmdShift(kVK_RightArrow),
        .recap: .cmdShift(kVK_ANSI_R),
        .followUps: .cmdShift(kVK_ANSI_F),
        .flag: .cmdShift(kVK_ANSI_B),
        .readyAnswers: .cmdShift(kVK_ANSI_G),
    ]

    init() {}

    // Tolerant decoding: new fields added in later versions fall back to defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        stt = (try? c.decode(STTChoice.self, forKey: .stt)) ?? d.stt
        language = (try? c.decode(String.self, forKey: .language)) ?? d.language
        let storedModels = (try? c.decode([String: Lossy<ModelRef>].self, forKey: .models)) ?? [:]
        models = [:]
        for (key, entry) in storedModels {
            if let role = ModelRole(rawValue: key), let ref = entry.value, !ref.model.isEmpty {
                models[role] = ref
            }
        }
        for role in ModelRole.allCases where models[role] == nil { models[role] = d.models[role] }
        if let storedCustom = try? c.decode([String: Lossy<ModelRef>].self, forKey: .customModels) {
            var decoded: [ModelRole: ModelRef] = [:]
            for (key, entry) in storedCustom {
                if let role = ModelRole(rawValue: key), let ref = entry.value, !ref.model.isEmpty {
                    decoded[role] = ref
                }
            }
            if !decoded.isEmpty {
                for role in ModelRole.allCases where decoded[role] == nil { decoded[role] = d.models[role] }
                customModels = ModelPreset.matching(decoded) == nil ? decoded : nil
            }
        }
        ollamaBaseURL = (try? c.decode(String.self, forKey: .ollamaBaseURL)) ?? d.ollamaBaseURL
        answer = (try? c.decode(AnswerSettings.self, forKey: .answer)) ?? d.answer
        autoAnswer = (try? c.decode(Bool.self, forKey: .autoAnswer)) ?? d.autoAnswer
        twoStageAnswers = (try? c.decode(Bool.self, forKey: .twoStageAnswers)) ?? d.twoStageAnswers
        earlyAnswers = (try? c.decode(Bool.self, forKey: .earlyAnswers)) ?? d.earlyAnswers
        verifyAnswers = (try? c.decode(Bool.self, forKey: .verifyAnswers)) ?? d.verifyAnswers
        recordAudio = (try? c.decode(Bool.self, forKey: .recordAudio)) ?? d.recordAudio
        echoCancellation = (try? c.decode(Bool.self, forKey: .echoCancellation)) ?? d.echoCancellation
        codingLanguage = (try? c.decode(String.self, forKey: .codingLanguage)) ?? d.codingLanguage
        let decodedOpacity = (try? c.decode(Double.self, forKey: .overlayOpacity)) ?? d.overlayOpacity
        overlayOpacity = decodedOpacity.isFinite ? min(1.0, max(0.35, decodedOpacity)) : d.overlayOpacity
        // Entry by entry, so one damaged or unknown entry doesn't reset every hotkey.
        let stored = (try? c.decode([String: Lossy<KeyCombo>].self, forKey: .hotkeys)) ?? [:]
        hotkeys = [:]
        for (key, combo) in stored {
            if let action = HotkeyAction(rawValue: key), let value = combo.value { hotkeys[action] = value }
        }
        for action in HotkeyAction.allCases where hotkeys[action] == nil { hotkeys[action] = d.hotkeys[action] }
        activeProfileID = try? c.decode(UUID.self, forKey: .activeProfileID)
        captureDisplayID = try? c.decode(UInt32.self, forKey: .captureDisplayID)
        autoFlags = (try? c.decode(AutoFlagSettings.self, forKey: .autoFlags)) ?? d.autoFlags
        routing = (try? c.decode(ModelRouting.self, forKey: .routing)) ?? d.routing
        fetchWeather = (try? c.decode(Bool.self, forKey: .fetchWeather)) ?? d.fetchWeather
        useOtherProviders = (try? c.decode(Bool.self, forKey: .useOtherProviders)) ?? d.useOtherProviders
        let prices = (try? c.decode([String: Lossy<ModelPrice>].self, forKey: .priceOverrides)) ?? [:]
        priceOverrides = prices.compactMapValues(\.value)
        speechPricePerMinute = try? c.decode(Double.self, forKey: .speechPricePerMinute)
    }

    static var fileURL: URL { Store.root.appendingPathComponent("settings.json") }
    static func load() -> AppSettings { Store.load(AppSettings.self, from: fileURL) ?? AppSettings() }
    func save() { Store.save(self, to: AppSettings.fileURL) }
}

/// Languages supported by both Deepgram streaming and Apple on-device speech.
enum InterviewLanguage {
    static let all: [(code: String, name: String)] = [
        ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("en-AU", "English (Australia)"),
        ("en-IN", "English (India)"), ("es-ES", "Spanish (Spain)"), ("es-419", "Spanish (Latin America)"),
        ("fr-FR", "French"), ("de-DE", "German"), ("it-IT", "Italian"), ("pt-BR", "Portuguese (Brazil)"),
        ("pt-PT", "Portuguese (Portugal)"), ("nl-NL", "Dutch"), ("hi-IN", "Hindi"), ("ja-JP", "Japanese"),
        ("ko-KR", "Korean"), ("zh-CN", "Chinese (Mandarin)"), ("ru-RU", "Russian"), ("tr-TR", "Turkish"),
        ("pl-PL", "Polish"), ("uk-UA", "Ukrainian"), ("sv-SE", "Swedish"), ("da-DK", "Danish"),
        ("no-NO", "Norwegian"), ("fi-FI", "Finnish"), ("id-ID", "Indonesian"), ("vi-VN", "Vietnamese"),
        ("th-TH", "Thai"), ("ar-SA", "Arabic"), ("he-IL", "Hebrew"),
    ]
    static func name(_ code: String) -> String { all.first { $0.code == code }?.name ?? code }
}

/// Decodes a value if it can, or nil instead of failing the surrounding container.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// Thresholds for the automatic flags `SignalDetector` raises. Defaults follow the plan; raise them
/// if a rule flags too often for how you interview.
struct AutoFlagSettings: Codable, Hashable {
    /// The instant first line took longer than this to start.
    var slowFirstLineSeconds: Double = 2
    /// A full answer took longer than this to start (quick modes: behavioral, screening, technical…).
    var slowAnswerSeconds: Double = 4
    /// The same, for answers that think longer by design (coding, system design, SQL, product, screenshots).
    var slowHeavyAnswerSeconds: Double = 4
    /// A channel was silent this long…
    var silentChannelSeconds: Double = 45
    /// …while the other side took at least this many turns (0 = flag any silence that long).
    var silentChannelOtherTurns: Int = 2

    private enum CodingKeys: String, CodingKey {
        case slowFirstLineSeconds, slowAnswerSeconds, slowHeavyAnswerSeconds, silentChannelSeconds, silentChannelOtherTurns
    }
}

extension AutoFlagSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AutoFlagSettings()
        slowFirstLineSeconds = (try? c.decode(Double.self, forKey: .slowFirstLineSeconds)) ?? d.slowFirstLineSeconds
        slowAnswerSeconds = (try? c.decode(Double.self, forKey: .slowAnswerSeconds)) ?? d.slowAnswerSeconds
        slowHeavyAnswerSeconds = (try? c.decode(Double.self, forKey: .slowHeavyAnswerSeconds)) ?? d.slowHeavyAnswerSeconds
        silentChannelSeconds = (try? c.decode(Double.self, forKey: .silentChannelSeconds)) ?? d.silentChannelSeconds
        silentChannelOtherTurns = (try? c.decode(Int.self, forKey: .silentChannelOtherTurns)) ?? d.silentChannelOtherTurns
    }
}

/// How much model a full answer gets. Speed comes first: the instant line already covers the wait,
/// and a good prompt carries most technical questions, so extra reasoning is kept for problems
/// that need it (coding, debugging, system design).
enum AnswerTier: String, Codable, CaseIterable, Identifiable, Comparable {
    case fast, balanced, deep
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fast: "Fast"
        case .balanced: "Balanced"
        case .deep: "Deep"
        }
    }
    var detail: String {
        switch self {
        case .fast: "Fast model, no extra thinking: quickest"
        case .balanced: "Main model, light thinking"
        case .deep: "Main model, more thinking and room for code"
        }
    }
    /// The model role this tier uses (screenshots always use the vision role).
    var role: ModelRole { self == .fast ? .fast : .main }

    static func < (a: AnswerTier, b: AnswerTier) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// Picks the model tier for each answer from the question's type, as detected live, so you don't
/// need to know the interview type in advance.
struct ModelRouting: Codable, Hashable {
    /// Off: every answer uses the main model, with more thinking only for coding, debugging and system design.
    var auto = true
    /// Per-type overrides of `defaults`.
    var tiers: [InterviewMode: AnswerTier] = [:]

    /// Each type's own tier (`InterviewMode.defaultTier`).
    static let defaults: [InterviewMode: AnswerTier] = Dictionary(uniqueKeysWithValues: InterviewMode.allCases.map { ($0, $0.defaultTier) })

    func tier(for mode: InterviewMode) -> AnswerTier {
        guard auto else { return mode == .smallTalk ? .fast : (mode.defaultTier == .deep ? .deep : .balanced) }
        return tiers[mode] ?? Self.defaults[mode] ?? .balanced
    }

    private enum CodingKeys: String, CodingKey { case auto, tiers }
}

extension ModelRouting {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        auto = (try? c.decode(Bool.self, forKey: .auto)) ?? true
        let stored = (try? c.decode([String: Lossy<AnswerTier>].self, forKey: .tiers)) ?? [:]
        tiers = [:]
        for (key, tier) in stored {
            if let mode = InterviewMode(rawValue: key), let t = tier.value { tiers[mode] = t }
        }
    }
}
