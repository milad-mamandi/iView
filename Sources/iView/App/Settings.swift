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

/// Controls screenshot resize limit and JPEG byte budget for vision requests.
enum ScreenshotQuality: String, Codable, CaseIterable, Identifiable {
    case fast, balanced, high
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fast: "Fast (smaller upload)"
        case .balanced: "Balanced (recommended)"
        case .high: "High detail"
        }
    }
    var maxEdge: CGFloat {
        switch self {
        case .fast: 1280
        case .balanced: 1568
        case .high: 2000
        }
    }
    var initialQuality: Double {
        switch self {
        case .fast: 0.68
        case .balanced: 0.78
        case .high: 0.86
        }
    }
    var targetMaxBytes: Int {
        switch self {
        case .fast: 220_000
        case .balanced: 360_000
        case .high: 750_000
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
            "Prefer facts from the candidate's documents. For a requested illustrative story or hypothetical problem, add modest, plausible details and mark them as invented. If asked about actual work and evidence is missing, use honest transferable experience or describe an approach."
        case .bold:
            "Use the documents as the backbone. For explicitly illustrative stories and hypothetical problems, give vivid, specific, believable examples with marked invented details. Never convert an invented example into a claim about actual employment, production experience, metrics or personal circumstances."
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
    case startStop, answer, analyzeScreen, analyzeRegion, analyzeDesign, recaptureRegion
    case addScreenshot, addRegionScreenshot, analyzeQueue
    case toggleHidden, toggleClickThrough, toggleFocusMode, scrollUp, scrollDown, previous, next, recap, followUps, flag, readyAnswers
    var id: String { rawValue }
    var label: String {
        switch self {
        case .startStop: "Start / stop session"
        case .answer: "Answer now"
        case .analyzeScreen: "Analyze screen"
        case .analyzeRegion: "Analyze selected area"
        case .analyzeDesign: "Architecture / Draw screen"
        case .recaptureRegion: "Re-capture last area"
        case .addScreenshot: "Add screenshot to queue"
        case .addRegionScreenshot: "Add selected area to queue"
        case .analyzeQueue: "Analyze queued screenshots"
        case .toggleHidden: "Hide / show overlay"
        case .toggleClickThrough: "Toggle click-through"
        case .toggleFocusMode: "Toggle focus mode"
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
    /// AppKit mouse button number (`leftMouseButton`, `rightMouseButton`, `middleMouseButton`, 3 = Mouse 4 / Back, 4 = Mouse 5 / Forward…).
    var mouseButton: Int? = nil

    var isMouse: Bool { mouseButton != nil }

    private enum CodingKeys: String, CodingKey { case keyCode, modifiers, mouseButton }

    init(keyCode: UInt32, modifiers: UInt32, mouseButton: Int? = nil) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.mouseButton = mouseButton
    }

    /// A keyboard combo missing its key code, or an unsafe bare Left/Right click, is unusable and throws
    /// so the action falls back to its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.mouseButton), !(try c.decodeNil(forKey: .mouseButton)) {
            let button = try c.decode(Int.self, forKey: .mouseButton)
            let mods = (try? c.decode(UInt32.self, forKey: .modifiers)) ?? 0
            guard Self.isValidMouse(button: button, modifiers: mods) else {
                throw DecodingError.dataCorruptedError(forKey: .mouseButton, in: c, debugDescription: "Invalid mouse shortcut")
            }
            keyCode = 0
            modifiers = mods
            mouseButton = button
            return
        }
        let code = try c.decode(UInt32.self, forKey: .keyCode)
        let mods = (try? c.decode(UInt32.self, forKey: .modifiers)) ?? UInt32(controlKey | optionKey)
        guard (mods & Self.nonShiftModifierMask) != 0 || Self.isFunctionKey(Int(code)) else {
            throw DecodingError.dataCorruptedError(forKey: .modifiers, in: c, debugDescription: "Invalid keyboard shortcut")
        }
        keyCode = code
        modifiers = mods
        mouseButton = nil
    }

    static func cmdShift(_ keyCode: Int) -> KeyCombo {
        KeyCombo(keyCode: UInt32(keyCode), modifiers: UInt32(cmdKey | shiftKey))
    }

    static func ctrlOpt(_ keyCode: Int) -> KeyCombo {
        KeyCombo(keyCode: UInt32(keyCode), modifiers: UInt32(controlKey | optionKey))
    }

    static func ctrlOptShift(_ keyCode: Int) -> KeyCombo {
        KeyCombo(keyCode: UInt32(keyCode), modifiers: UInt32(controlKey | optionKey | shiftKey))
    }

    static func mouse(_ button: Int, modifiers: UInt32 = 0) -> KeyCombo {
        KeyCombo(keyCode: 0, modifiers: modifiers, mouseButton: button)
    }

    static func isFunctionKey(_ keyCode: Int) -> Bool {
        let fKeys: Set<Int> = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        return fKeys.contains(keyCode)
    }

    static let allModifiersMask = UInt32(cmdKey | shiftKey | optionKey | controlKey)
    static let nonShiftModifierMask = UInt32(cmdKey | optionKey | controlKey)
    static let escapeKeyCode = UInt32(kVK_Escape)
    static let leftMouseButton = 0
    static let rightMouseButton = 1
    static let middleMouseButton = 2

    static func isValidMouse(button: Int, modifiers: UInt32) -> Bool {
        button >= 0 && (button >= middleMouseButton || (modifiers & nonShiftModifierMask) != 0)
    }

    var isValid: Bool {
        if let button = mouseButton {
            return Self.isValidMouse(button: button, modifiers: modifiers)
        }
        return (modifiers & Self.nonShiftModifierMask) != 0 || Self.isFunctionKey(Int(keyCode))
    }

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + (mouseButton.map(Self.mouseName) ?? KeyCombo.keyName(Int(keyCode)))
    }

    static func mouseName(_ button: Int) -> String {
        switch button {
        case leftMouseButton: "Left Click"
        case rightMouseButton: "Right Click"
        case middleMouseButton: "Middle Click"
        default: "Mouse \(button + 1)"
        }
    }

    /// Names common macOS / Chrome shortcuts this binding would collide with.
    var knownClash: String? {
        guard mouseButton == nil else { return nil }
        let mods = modifiers & Self.allModifiersMask
        let code = Int(keyCode)
        let cmd = UInt32(cmdKey), shift = UInt32(shiftKey), opt = UInt32(optionKey), ctrl = UInt32(controlKey)

        if mods == cmd {
            let reserved: Set<Int> = [
                kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_A, kVK_ANSI_Z, kVK_ANSI_W, kVK_ANSI_Q,
                kVK_ANSI_T, kVK_ANSI_N, kVK_ANSI_R, kVK_ANSI_F, kVK_ANSI_L, kVK_ANSI_H, kVK_ANSI_M,
                kVK_ANSI_P, kVK_ANSI_S, kVK_ANSI_O, kVK_Space, kVK_Tab, kVK_ANSI_Comma, kVK_ANSI_Period,
                kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
            ]
            if reserved.contains(code) { return "macOS / Chrome shortcut" }
        } else if mods == (cmd | shift) {
            let map: [Int: String] = [
                kVK_ANSI_A: "Chrome Search Tabs",
                kVK_ANSI_B: "Chrome Bookmarks Bar",
                kVK_ANSI_D: "Chrome Bookmark All Tabs",
                kVK_ANSI_F: "Chrome Fullscreen",
                kVK_ANSI_G: "Find Previous",
                kVK_ANSI_H: "Chrome Home",
                kVK_ANSI_N: "Chrome Incognito",
                kVK_ANSI_R: "Chrome Hard Reload",
                kVK_ANSI_S: "Save As",
                kVK_ANSI_T: "Chrome Reopen Closed Tab",
                kVK_ANSI_W: "Close Window",
                kVK_ANSI_X: "Strikethrough",
                kVK_ANSI_Z: "Redo",
                kVK_ANSI_3: "macOS Screenshot",
                kVK_ANSI_4: "macOS Area Screenshot",
                kVK_ANSI_5: "macOS Screen Recording",
                kVK_UpArrow: "Select to Top",
                kVK_DownArrow: "Select to Bottom",
                kVK_LeftArrow: "Select to Line Start",
                kVK_RightArrow: "Select to Line End",
            ]
            if let hit = map[code] { return hit }
        } else if mods == (opt | cmd) {
            let map: [Int: String] = [
                kVK_ANSI_I: "Chrome DevTools",
                kVK_ANSI_J: "Chrome JS Console",
                kVK_ANSI_C: "Chrome Inspect Element",
                kVK_ANSI_U: "Chrome View Source",
                kVK_ANSI_L: "Chrome Downloads",
                kVK_LeftArrow: "Chrome Previous Tab",
                kVK_RightArrow: "Chrome Next Tab",
                kVK_ANSI_D: "macOS Toggle Dock",
                kVK_Escape: "macOS Force Quit",
            ]
            if let hit = map[code] { return hit }
        } else if mods == ctrl {
            let map: [Int: String] = [
                kVK_LeftArrow: "macOS Previous Space",
                kVK_RightArrow: "macOS Next Space",
                kVK_UpArrow: "macOS Mission Control",
                kVK_DownArrow: "macOS App Windows",
                kVK_Tab: "Chrome Next Tab",
                kVK_Space: "macOS Input Source",
            ]
            if let hit = map[code] { return hit }
        } else if mods == (ctrl | shift) {
            let map: [Int: String] = [
                kVK_Tab: "Chrome Previous Tab",
            ]
            if let hit = map[code] { return hit }
        } else if mods == (ctrl | cmd) {
            let map: [Int: String] = [
                kVK_ANSI_F: "macOS Fullscreen",
                kVK_ANSI_Q: "macOS Lock Screen",
                kVK_Space: "macOS Emoji Picker",
            ]
            if let hit = map[code] { return hit }
        }
        return nil
    }

    static func keyName(_ code: Int) -> String {
        let special: [Int: String] = [
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_Return: "↩", kVK_Space: "Space", kVK_Escape: "⎋", kVK_Tab: "⇥", kVK_Delete: "⌫",
            kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
            kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
            kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
            kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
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
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Grave: "`",
        ]
        return letters[code] ?? "Key\(code)"
    }
}

struct AppSettings: Codable, Equatable {
    static let codingLanguages = [
        "auto", "Python", "Java", "JavaScript", "TypeScript", "C++", "C#", "Go", "Kotlin", "Swift", "Rust", "Ruby", "SQL",
    ]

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
        guard ModelPreset.matching(models) != nil, hasSavedCustomModels, let customModels else { return false }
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
    var scriptFontSize: Double = 13.5
    var hotkeys: [HotkeyAction: KeyCombo] = AppSettings.defaultHotkeys
    var disabledHotkeys: Set<HotkeyAction> = []
    /// Tracks default-shortcut migrations (0 = legacy ⇧⌘ defaults, 1 = clash-free ⌃⌥ defaults).
    var hotkeyDefaultsVersion: Int = 1
    var activeProfileID: UUID?
    /// Display to capture for screen analysis; nil = the display the overlay is on.
    var captureDisplayID: UInt32?
    /// Controls downscale resolution and JPEG byte budget for screenshots.
    var screenshotQuality: ScreenshotQuality = .balanced
    /// When problems are flagged automatically after a session (Settings → Automatic Flags).
    var autoFlags = AutoFlagSettings()
    /// Which model writes each kind of answer (Settings → Models → By question type).
    var routing = ModelRouting()
    /// Look up today's weather for the profile's city at session start (sends only the city name to Open-Meteo).
    var fetchWeather = true
    /// Switch the Mac's system time zone to match the active profile during a session, and restore it on stop.
    var syncSystemTimeZone = true
    /// When a role's provider has no API key, call the same model through OpenRouter, or another
    /// provider you've saved a key for (`ModelFallback`). Off: such calls fail instead.
    var useOtherProviders = true
    /// Your own prices per model ID, overriding the built-in ones (Settings → Models → Prices).
    var priceOverrides: [String: ModelPrice] = [:]
    /// Your Deepgram price per stream-minute; nil uses the built-in rate.
    var speechPricePerMinute: Double?

    /// The prices session costs are estimated with.
    var priceBook: PriceBook { PriceBook(overrides: priceOverrides, speechPerMinute: speechPricePerMinute) }

    /// Legacy ⇧⌘ defaults replaced in v1 because they clashed with Chrome/macOS shortcuts.
    static let legacyDefaultHotkeys: [HotkeyAction: KeyCombo] = [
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

    static let defaultHotkeys: [HotkeyAction: KeyCombo] = [
        .startStop: .ctrlOpt(kVK_Return),
        .answer: .ctrlOpt(kVK_ANSI_A),
        .analyzeScreen: .ctrlOpt(kVK_ANSI_S),
        .analyzeRegion: .ctrlOptShift(kVK_ANSI_S),
        .analyzeDesign: .ctrlOpt(kVK_ANSI_W),
        .recaptureRegion: .ctrlOpt(kVK_ANSI_E),
        .addScreenshot: .ctrlOpt(kVK_ANSI_D),
        .addRegionScreenshot: .ctrlOptShift(kVK_ANSI_D),
        .analyzeQueue: .ctrlOpt(kVK_ANSI_Q),
        .toggleHidden: .ctrlOpt(kVK_ANSI_H),
        .toggleClickThrough: .ctrlOpt(kVK_ANSI_X),
        .toggleFocusMode: .ctrlOpt(kVK_ANSI_Z),
        .scrollUp: .ctrlOpt(kVK_UpArrow),
        .scrollDown: .ctrlOpt(kVK_DownArrow),
        .previous: .ctrlOpt(kVK_LeftArrow),
        .next: .ctrlOpt(kVK_RightArrow),
        .recap: .ctrlOpt(kVK_ANSI_R),
        .followUps: .ctrlOpt(kVK_ANSI_F),
        .flag: .ctrlOpt(kVK_ANSI_B),
        .readyAnswers: .ctrlOpt(kVK_ANSI_G),
    ]

    func activeHotkey(for action: HotkeyAction) -> KeyCombo? {
        disabledHotkeys.contains(action) ? nil : hotkeys[action]
    }

    var activeHotkeys: [HotkeyAction: KeyCombo] {
        hotkeys.filter { !disabledHotkeys.contains($0.key) }
    }

    func hotkeyDisplay(_ action: HotkeyAction) -> String {
        activeHotkey(for: action)?.display ?? ""
    }

    func hotkeyLabel(_ base: String, for action: HotkeyAction) -> String {
        let key = hotkeyDisplay(action)
        return key.isEmpty ? base : "\(base) (\(key))"
    }

    init() {}

    // Tolerant decoding: new fields added in later versions fall back to defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        stt = (try? c.decode(STTChoice.self, forKey: .stt)) ?? d.stt
        language = (try? c.decode(String.self, forKey: .language)) ?? d.language
        models = Self.decodeModels(from: c, forKey: .models, defaults: d.models) ?? d.models
        if let decodedCustom = Self.decodeModels(from: c, forKey: .customModels, defaults: d.models),
           ModelPreset.matching(decodedCustom) == nil {
            customModels = decodedCustom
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
        let decodedFontSize = (try? c.decode(Double.self, forKey: .scriptFontSize)) ?? d.scriptFontSize
        scriptFontSize = decodedFontSize.isFinite ? min(22.0, max(12.0, decodedFontSize)) : d.scriptFontSize
        let storedVersion = (try? c.decode(Int.self, forKey: .hotkeyDefaultsVersion)) ?? 0
        // Entry by entry, so one damaged or unknown entry doesn't reset every hotkey.
        let stored = (try? c.decode([String: Lossy<KeyCombo>].self, forKey: .hotkeys)) ?? [:]
        hotkeys = [:]
        for (key, combo) in stored {
            if let action = HotkeyAction(rawValue: key), let value = combo.value {
                if storedVersion < 1 && Self.legacyDefaultHotkeys[action] == value {
                    hotkeys[action] = d.hotkeys[action]
                } else {
                    hotkeys[action] = value
                }
            }
        }
        for action in HotkeyAction.allCases where hotkeys[action] == nil { hotkeys[action] = d.hotkeys[action] }
        let disabledRaw = (try? c.decode([Lossy<String>].self, forKey: .disabledHotkeys)) ?? []
        disabledHotkeys = Set(disabledRaw.compactMap { $0.value.flatMap(HotkeyAction.init(rawValue:)) })
        hotkeyDefaultsVersion = 1
        activeProfileID = try? c.decode(UUID.self, forKey: .activeProfileID)
        captureDisplayID = try? c.decode(UInt32.self, forKey: .captureDisplayID)
        screenshotQuality = (try? c.decode(ScreenshotQuality.self, forKey: .screenshotQuality)) ?? d.screenshotQuality
        autoFlags = (try? c.decode(AutoFlagSettings.self, forKey: .autoFlags)) ?? d.autoFlags
        routing = (try? c.decode(ModelRouting.self, forKey: .routing)) ?? d.routing
        fetchWeather = (try? c.decode(Bool.self, forKey: .fetchWeather)) ?? d.fetchWeather
        syncSystemTimeZone = (try? c.decode(Bool.self, forKey: .syncSystemTimeZone)) ?? d.syncSystemTimeZone
        useOtherProviders = (try? c.decode(Bool.self, forKey: .useOtherProviders)) ?? d.useOtherProviders
        let prices = (try? c.decode([String: Lossy<ModelPrice>].self, forKey: .priceOverrides)) ?? [:]
        priceOverrides = prices.compactMapValues(\.value)
        speechPricePerMinute = (try? c.decode(Double.self, forKey: .speechPricePerMinute))
            .flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    private static func decodeModels<K: CodingKey>(
        from c: KeyedDecodingContainer<K>,
        forKey key: K,
        defaults: [ModelRole: ModelRef]
    ) -> [ModelRole: ModelRef]? {
        guard let stored = try? c.decode([String: Lossy<ModelRef>].self, forKey: key) else { return nil }
        var decoded: [ModelRole: ModelRef] = [:]
        for (rawRole, entry) in stored {
            if let role = ModelRole(rawValue: rawRole), let ref = entry.value, !ref.model.isEmpty {
                decoded[role] = ref
            }
        }
        guard !decoded.isEmpty else { return nil }
        for role in ModelRole.allCases where decoded[role] == nil { decoded[role] = defaults[role] }
        return decoded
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
