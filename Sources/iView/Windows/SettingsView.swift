import SwiftUI
import AppKit

/// The sections of the Settings window, listed in its sidebar.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, answers, models, providers, speech, overlay, shortcuts, privacy, flags, connectors
    var id: String { rawValue }

    enum Group: String, CaseIterable, Identifiable {
        case copilot = "Copilot", app = "App", advanced = "Advanced"
        var id: String { rawValue }
    }

    var group: Group {
        switch self {
        case .general, .answers, .models, .providers, .speech: .copilot
        case .overlay, .shortcuts, .privacy: .app
        case .flags, .connectors: .advanced
        }
    }

    var title: String {
        switch self {
        case .general: "General"
        case .answers: "Answer Style"
        case .models: "Models"
        case .providers: "AI Providers"
        case .speech: "Speech"
        case .overlay: "Overlay"
        case .shortcuts: "Shortcuts"
        case .privacy: "Privacy & Data"
        case .flags: "Automatic Flags"
        case .connectors: "Connectors"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .answers: "text.bubble.fill"
        case .models: "cpu.fill"
        case .providers: "key.fill"
        case .speech: "waveform"
        case .overlay: "macwindow"
        case .shortcuts: "command"
        case .privacy: "hand.raised.fill"
        case .flags: "flag.fill"
        case .connectors: "point.3.connected.trianglepath.dotted"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .answers: .blue
        case .models: .purple
        case .providers: .orange
        case .speech: .pink
        case .overlay: .teal
        case .shortcuts: .indigo
        case .privacy: .blue
        case .flags: .red
        case .connectors: .green
        }
    }

    var summary: String {
        switch self {
        case .general: "The profile, language and how the copilot reacts to questions."
        case .answers: "How scripts read: format, length, tone and how far they go beyond your resume."
        case .models: "Which model does what, and how much thinking each question type gets."
        case .providers: "Your API keys, stored only on this Mac (secrets.json in the data folder). Add just the ones you use."
        case .speech: "How your microphone and the call's audio are transcribed."
        case .overlay: "How the floating copilot looks, and what it can see on your screen."
        case .shortcuts: "System-wide keyboard and mouse shortcuts that work while the call or editor has focus."
        case .privacy: "What iView keeps on this Mac, and what it sends."
        case .flags: "When iView marks a moment in a session as worth reviewing."
        case .connectors: "Let Claude, ChatGPT, Antigravity and other MCP clients research, prep and review with iView."
        }
    }

    /// Extra words the sidebar search matches, so settings can be found by name.
    var keywords: String {
        switch self {
        case .general: "profile language auto answer instant line early verify coding time zone timezone clock resume"
        case .answers: "format length tone star carl behavioral creativity invented custom instructions"
        case .models: "fast main vision routing tier balanced deep claude gpt price prices cost dollars fallback missing key openrouter preset presets custom budget intro cheap deepseek"
        case .providers: "api key anthropic openai gemini xai grok mistral deepseek openrouter deepgram ollama keychain test"
        case .speech: "transcription engine deepgram apple on-device echo cancellation microphone"
        case .overlay: "opacity background stealth screen share hidden capture display screenshot quality compression partial area crop font size text focus"
        case .shortcuts: "hotkeys keyboard keys mouse button click side back forward"
        case .privacy: "data audio record weather delete folder"
        case .flags: "slow silent channel debrief threshold"
        case .connectors: "mcp claude desktop code chatgpt gpt codex antigravity cursor json toml project"
        }
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || title.lowercased().contains(q) || keywords.contains(q)
    }
}

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @Local private var query = ""

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                ForEach(SettingsPane.Group.allCases) { group in
                    let panes = SettingsPane.allCases.filter { $0.group == group && $0.matches(query) }
                    if !panes.isEmpty {
                        Section {
                            ForEach(panes) { pane in
                                Label { Text(pane.title).sidebarText() } icon: { SettingsIcon(symbol: pane.symbol, tint: pane.tint) }
                                    .tag(pane)
                            }
                        } header: {
                            Text(group.rawValue).sidebarText(secondary: true)
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Search")
            .onSubmit(of: .search) {
                if let first = SettingsPane.allCases.first(where: { $0.matches(query) }) { state.settingsPane = first }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 220, max: 280)
            .frame(minWidth: 210)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            SettingsDetail(pane: state.settingsPane)
                .id(state.settingsPane)
                .navigationTitle(state.settingsPane.title)
        }
        .frame(minWidth: 760, minHeight: 520)
        .safeAreaInset(edge: .top, spacing: 0) { WindowNoticeBanner() }
    }

    private var selection: Binding<SettingsPane?> {
        Binding(get: { state.settingsPane }, set: { if let p = $0 { state.settingsPane = p } })
    }
}

private struct SettingsDetail: View {
    let pane: SettingsPane

    var body: some View {
        Form {
            Section { PaneHeader(symbol: pane.symbol, tint: pane.tint, title: pane.title, summary: pane.summary) }
            switch pane {
            case .general: GeneralSettings()
            case .answers: AnswerStyleSettings()
            case .models: ModelsSettings()
            case .providers: ProvidersSettings()
            case .speech: SpeechSettings()
            case .overlay: OverlaySettings()
            case .shortcuts: ShortcutSettings()
            case .privacy: PrivacySettings()
            case .flags: FlagSettings()
            case .connectors: ConnectorSettings()
            }
        }
        .formStyle(.grouped)
    }
}

/// A toggle with a one-line explanation under its title.
private struct DetailToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
            Text(detail)
        }
    }
}

// MARK: General

private struct GeneralSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        let hasLLMKey = ProviderID.allCases.contains { $0 != .ollama && LLMService.hasKey($0) }
            || state.settings.models.values.contains { $0.provider == .ollama }
        let hasResume = state.activeProfile.map { !$0.resumeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let stealthOK = state.stealth == .hidden
        if !hasLLMKey || !hasResume || !stealthOK {
            Section("Setup checklist") {
                checklistRow(done: hasLLMKey, title: "Add an AI provider key", detail: "Needed to detect questions and write scripts.", action: "AI Providers") {
                    state.settingsPane = .providers
                }
                checklistRow(done: hasResume, title: "Add a profile with your resume", detail: "Tailors scripts to your experience and role.", action: "Profiles & Prep") {
                    state.windows?.showProfiles(.resume)
                }
                checklistRow(done: stealthOK, title: "Verify screen-share stealth", detail: "Takes a quick capture to confirm the overlay stays hidden.", action: state.stealthChecking ? "Checking…" : "Verify", disabled: state.stealthChecking) {
                    state.runStealthCheck()
                }
            }
        }
        Section("Interview") {
            Picker(selection: $state.settings.activeProfileID) {
                Text("None").tag(UUID?.none)
                ForEach(state.profiles.profiles) { p in
                    Text(p.selectionLabel).tag(Optional(p.id))
                }
            } label: {
                Text("Profile")
                Text(state.isRunning ? "Stop the session to switch profiles." : "Your resume, the job and your prep.")
            }
            .disabled(state.isRunning)
            LabeledContent("") {
                Button("Manage Profiles…") { state.windows?.showProfiles() }
            }
            Picker("Interview language", selection: $state.settings.language) {
                ForEach(InterviewLanguage.all, id: \.code) { Text($0.name).tag($0.code) }
            }
            Picker("Coding language", selection: $state.settings.codingLanguage) {
                ForEach(AppSettings.codingLanguages, id: \.self) {
                    Text($0 == "auto" ? "Auto-detect" : $0).tag($0)
                }
            }
        }
        Section("System time zone") {
            DetailToggle(title: "Match Mac time zone to profile",
                         detail: "Switches your Mac's time zone to the profile's location when a session starts and restores it when you stop. UTC time is unchanged.",
                         isOn: $state.settings.syncSystemTimeZone)
            LabeledContent {
                if state.silentTimeZoneHelperInstalled {
                    Button("Remove helper") { state.removeTimeZoneHelper() }
                        .disabled(state.timeZoneHelperBusy)
                } else {
                    Button("Set up silent switching…") { state.installTimeZoneHelper() }
                        .disabled(state.timeZoneHelperBusy)
                }
            } label: {
                Text("Silent switching")
                Text(state.silentTimeZoneHelperInstalled
                     ? "Helper installed — switches without a password prompt."
                     : "Set up once so starting a session never pops an admin prompt.")
            }
            if let override = state.timeZoneSync.activeOverride {
                LabeledContent {
                    Button("Restore now") { state.restoreSystemTimeZoneNow() }
                        .disabled(state.timeZoneHelperBusy)
                } label: {
                    Text("Active override: \(override.appliedTimeZone)")
                    Text("Original: \(override.originalTimeZone)")
                }
            }
        }
        .task { state.refreshTimeZoneHelperStatus() }
        Section("When the interviewer asks a question") {
            DetailToggle(title: "Answer automatically",
                         detail: "Write a script as soon as a question is detected. Off: press Answer or the hotkey.",
                         isOn: $state.settings.autoAnswer)
            DetailToggle(title: "Instant line first",
                         detail: "A one-line opener appears in about a second, then the full script.",
                         isOn: $state.settings.twoStageAnswers)
            DetailToggle(title: "Start on long questions early",
                         detail: "Begin answering while a long question is still being asked; it updates if the question changes.",
                         isOn: $state.settings.earlyAnswers)
            DetailToggle(title: "Double-check answers",
                         detail: "Compare each answer with your resume and earlier claims, and warn on conflicts.",
                         isOn: $state.settings.verifyAnswers)
        }
    }

    private func checklistRow(done: Bool, title: String, detail: String, action: String, disabled: Bool = false, perform: @escaping () -> Void) -> some View {
        LabeledContent {
            if !done {
                Button(action, action: perform).disabled(disabled)
            }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(done ? .green : .secondary)
            }
        }
    }
}

// MARK: Answer style

private struct AnswerStyleSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Section("Style") {
            Picker("Format", selection: $state.settings.answer.format) {
                ForEach(AnswerFormat.allCases) { Text($0.label).tag($0) }
            }
            Picker("Length", selection: $state.settings.answer.length) {
                ForEach(AnswerLength.allCases) { Text($0.label).tag($0) }
            }
            Picker("Tone", selection: $state.settings.answer.tone) {
                ForEach(AnswerTone.allCases) { Text($0.label).tag($0) }
            }
            Picker("Behavioral answer method", selection: $state.settings.answer.behavioralMethod) {
                ForEach(BehavioralMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
        Section {
            Picker("Creativity", selection: $state.settings.answer.creativity) {
                ForEach(Creativity.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(state.settings.answer.creativity.guidance).font(.callout).foregroundStyle(.secondary)
        } header: {
            Text("Going beyond the resume")
        } footer: {
            Text("Invented details show in orange in the overlay and are remembered for the rest of the session, so later answers stay consistent.")
        }
        Section {
            TextEditor(text: $state.settings.answer.customInstructions)
                .font(.body)
                .frame(minHeight: 90)
                .scrollContentBackground(.hidden)
        } header: {
            Text("Custom instructions")
        } footer: {
            Text("Added to every answer, e.g. “Mention my AWS certification where relevant.”")
        }
    }
}

// MARK: Models

struct ModelsSettings: View {
    @Environment(AppState.self) private var state
    @Local private var available: [ProviderID: [String]] = [:]
    @Local private var loading: Set<ProviderID> = []

    var body: some View {
        presetSection
        ForEach(ModelRole.allCases) { role in
            roleSection(role)
        }
        Section {
            @Bindable var state = state
            DetailToggle(title: "Use another provider when a key is missing",
                         detail: "Calls the same model through OpenRouter, or another provider you've saved a key for. Off: those calls fail.",
                         isOn: $state.settings.useOtherProviders)
        }
        routingSection
        pricesSection
    }

    @ViewBuilder private var presetSection: some View {
        let active = ModelPreset.matching(state.settings.models)
        let hasCustom = active == nil || state.settings.hasSavedCustomModels
        Section {
            Picker("Preset", selection: Binding<ModelPreset?>(
                get: { active },
                set: { preset in
                    if let preset {
                        state.applyModelPreset(preset)
                    } else {
                        state.applyCustomModels()
                    }
                    for provider in Set(state.settings.models.values.map(\.provider)) where available[provider] == nil {
                        refresh(provider)
                    }
                })) {
                ForEach(ModelPreset.allCases) { preset in
                    Text(preset.label).tag(Optional(preset))
                }
                if hasCustom {
                    Text("Custom").tag(ModelPreset?.none)
                }
            }
            .pickerStyle(.segmented)
            Text(active?.summary ?? "Custom model choices across roles. Saved under Custom when you switch to another preset.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } header: {
            Text("Preset")
        } footer: {
            Text("Applies a model set to Fast, Main and Vision at once. You can still adjust any role below.")
        }
    }

    /// Prices for the models in use and for Deepgram; blank fields use the built-in price.
    @ViewBuilder private var pricesSection: some View {
        @Bindable var state = state
        let used = ModelRole.allCases.compactMap { state.settings.models[$0] }
        let unique = used.reduce(into: [ModelRef]()) { if !$0.contains($1) { $0.append($1) } }
        Section {
            ForEach(unique, id: \.self) { ref in
                let builtIn = PriceBook().price(provider: ref.provider.rawValue, model: ref.model)
                LabeledContent {
                    HStack(spacing: 6) {
                        priceField(ref.model, provider: ref.provider.rawValue, \.input, placeholder: builtIn?.input)
                        Text("in").foregroundStyle(.secondary)
                        priceField(ref.model, provider: ref.provider.rawValue, \.output, placeholder: builtIn?.output)
                        Text("out").foregroundStyle(.secondary)
                    }
                } label: {
                    Text(ref.model)
                    Text(builtIn == nil && state.settings.priceOverrides[ref.model] == nil
                         ? "No built-in price: enter one to include it in costs"
                         : "$ per million tokens")
                }
            }
            LabeledContent {
                TextField("", value: $state.settings.speechPricePerMinute, format: .number,
                          prompt: Text(String(PriceBook().speechRate(language: state.settings.language))))
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 80)
            } label: {
                Text("Deepgram")
                Text("$ per minute of audio, per side")
            }
        } header: {
            Text("Prices")
        } footer: {
            Text("Used to estimate what each session costs (Session History, and live in the overlay). Leave a field blank to use the built-in price, last checked \(PriceBook.checked). Your provider's bill is the final word.")
        }
    }

    private func priceField(_ model: String, provider: String, _ key: WritableKeyPath<ModelPrice, Double>, placeholder: Double?) -> some View {
        let binding = Binding<Double?>(
            get: { state.settings.priceOverrides[model]?[keyPath: key] },
            set: { value in
                let base = PriceBook().price(provider: provider, model: model) ?? ModelPrice(0, 0)
                var price = state.settings.priceOverrides[model] ?? base
                if let value {
                    price[keyPath: key] = value
                    state.settings.priceOverrides[model] = price
                } else if state.settings.priceOverrides[model] != nil {
                    // Clearing a field drops the override only if the other one is back to built-in too.
                    price[keyPath: key] = base[keyPath: key]
                    state.settings.priceOverrides[model] = price == base ? nil : price
                }
            })
        return TextField("", value: binding, format: .number, prompt: Text(placeholder.map { String($0) } ?? "—"))
            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 70)
    }

    private func roleTitle(_ role: ModelRole) -> String {
        switch role {
        case .fast: "Fast model"
        case .main: "Main model"
        case .vision: "Vision model"
        }
    }

    private func roleDetail(_ role: ModelRole) -> String {
        switch role {
        case .fast: "Classifies every interviewer utterance and writes the instant line. Pick something quick and cheap."
        case .main: "Writes full scripts, prep and reports."
        case .vision: "Reads the screen for coding and design questions. Must accept images."
        }
    }

    @ViewBuilder
    private func roleSection(_ role: ModelRole) -> some View {
        @Bindable var state = state
        let ref = state.settings.models[role] ?? AppSettings().models[role]!
        Section {
            Picker("Provider", selection: Binding(
                get: { ref.provider },
                set: { p in
                    let first = available[p]?.first ?? p.suggestedModels.first ?? ""
                    state.settings.models[role] = ModelRef(provider: p, model: first)
                    refresh(p)
                })) {
                ForEach(ProviderID.allCases) { Text($0.label).tag($0) }
            }
            LabeledContent("Model") {
                HStack(spacing: 6) {
                    TextField("Model ID", text: Binding(
                        get: { ref.model },
                        set: { state.settings.models[role] = ModelRef(provider: ref.provider, model: $0) }))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: 260)
                    Menu {
                        ForEach(available[ref.provider] ?? ref.provider.suggestedModels, id: \.self) { m in
                            Button { state.settings.models[role] = ModelRef(provider: ref.provider, model: m) } label: {
                                if m == ref.model { Label(m, systemImage: "checkmark") } else { Text(m) }
                            }
                        }
                        Divider()
                        Button("Refresh List") { refresh(ref.provider) }
                    } label: {
                        if loading.contains(ref.provider) { ProgressView().controlSize(.small) } else { Image(systemName: "list.bullet") }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Choose from the provider's models")
                    ModelTestButton(role: role, settings: state.settings)
                        .id(ref)
                }
            }
        } header: {
            Text(roleTitle(role))
        } footer: {
            Text(roleDetail(role))
        }
        .onAppear { if available[ref.provider] == nil { refresh(ref.provider) } }
    }

    @ViewBuilder private var routingSection: some View {
        @Bindable var state = state
        Section {
            DetailToggle(title: "Pick the model by question type",
                         detail: "Each question's type is detected live, so you don't need to know the interview type in advance.",
                         isOn: $state.settings.routing.auto)
            if state.settings.routing.auto {
                ForEach(InterviewMode.allCases) { mode in
                    Picker(mode.label, selection: Binding(
                        get: { state.settings.routing.tier(for: mode) },
                        set: { state.settings.routing.tiers[mode] = $0 })) {
                        ForEach(AnswerTier.allCases) { Text($0.label).tag($0) }
                    }
                }
                LabeledContent("") {
                    Button("Reset to Speed-First Defaults") { state.settings.routing.tiers = [:] }
                }
            }
        } header: {
            Text("By question type")
        } footer: {
            Text("Fast = the fast model, no extra thinking (quickest). Balanced = the main model with light thinking. Deep = the main model with more thinking and room for code. Automatic short factual résumé follow-ups use Fast unless you choose a tier for that question type. Follow-ups skip the optional opener. Screenshots use the vision model.")
        }
    }

    private func refresh(_ provider: ProviderID) {
        loading.insert(provider)
        let settings = state.settings
        Task {
            defer { loading.remove(provider) }
            if let p = try? LLMService.provider(for: provider, settings: settings),
               let models = try? await p.listModels() {
                available[provider] = models
            }
        }
    }
}

private struct ModelTestButton: View {
    let role: ModelRole
    let settings: AppSettings
    @Local private var result: (kind: StatusLine.Kind, text: String)? = nil
    @Local private var testing = false

    var body: some View {
        VStack(alignment: .leading) {
            Button("Test") {
                testing = true
                result = (.progress, "Testing…")
                Task {
                    defer { testing = false }
                    do {
                        let tested = try await LLMService(settings: settings).checkAvailability(role)
                        let configured = LLMService(settings: settings).configured(role)
                        let msg = tested == configured
                            ? "Available"
                            : "Available via \(tested.provider.label) (\(tested.model))"
                        result = (.ok, msg)
                    } catch {
                        result = (.failure, error.localizedDescription)
                    }
                }
            }
            .disabled(testing || LLMService(settings: settings).configured(role).model
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Send a short test request to the selected model")
            if let result {
                StatusLine(kind: result.kind, text: result.text)
            }
        }
    }
}

// MARK: Providers

private struct ProvidersSettings: View {
    @Environment(AppState.self) private var state
    @Local private var values: [SecretKey: String] = [:]
    @Local private var loaded = false
    /// Keys typed since the last save; flushed after a pause and when the pane closes.
    @Local private var edited: Set<SecretKey> = []
    @Local private var results: [String: TestResult] = [:]
    @Local private var revealed: Set<SecretKey> = []
    @Local private var testing: Set<String> = []

    struct TestResult { var kind: StatusLine.Kind; var text: String }

    var body: some View {
        @Bindable var state = state
        Section {
            ForEach(SecretKey.allCases.filter { $0 != .deepgram }) { keyRow($0) }
        } header: {
            Text("Answer models")
        } footer: {
            Text("OpenRouter gives one key for models from every vendor. Keys save as you type.")
        }
        Section("Transcription") {
            keyRow(.deepgram)
        }
        Section("Local models") {
            LabeledContent {
                HStack(spacing: 6) {
                    TextField("Ollama URL", text: $state.settings.ollamaBaseURL)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: 240)
                    Button("Test") { test(.ollama) }
                        .disabled(testing.contains(ProviderID.ollama.rawValue))
                }
            } label: {
                Text("Ollama")
                status(ProviderID.ollama.rawValue, placeholder: "Runs models on this Mac; no key needed.")
            }
        }
        .onAppear {
            guard !loaded else { return }
            for k in SecretKey.allCases { values[k] = Secrets.get(k) ?? "" }
            loaded = true
            state.refreshOpenRouterKeyInfo()
        }
        .onDisappear { save() }
        .onReceive(NotificationCenter.default.publisher(for: .iViewFlushPendingSaves)) { _ in save() }
    }

    private func keyRow(_ key: SecretKey) -> some View {
        let show = revealed.contains(key)
        return LabeledContent {
            HStack(spacing: 6) {
                Group {
                    if show {
                        TextField("", text: binding(key), prompt: Text("Paste API key"))
                    } else {
                        SecureField("", text: binding(key), prompt: Text("Paste API key"))
                    }
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 240)
                Button {
                    if show { revealed.remove(key) } else { revealed.insert(key) }
                } label: {
                    Image(systemName: show ? "eye.slash" : "eye").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(show ? "Hide \(name(key)) API key" : "Show \(name(key)) API key")
                .help(show ? "Hide API key" : "Show API key")
                if let provider = key.provider {
                    Button("Test") { test(provider) }
                        .disabled((values[key] ?? "").isEmpty || testing.contains(provider.rawValue))
                } else if key == .deepgram {
                    Button("Test") { testDeepgram() }
                        .disabled((values[key] ?? "").isEmpty || testing.contains(key.rawValue))
                }
            }
        } label: {
            Text(name(key))
            status(key.rawValue, placeholder: placeholderText(for: key))
        }
        .task(id: values[key]) {
            // Save shortly after typing stops.
            guard edited.contains(key) else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            save()
        }
    }

    @ViewBuilder
    private func status(_ id: String, placeholder: String) -> some View {
        if let result = results[id] {
            StatusLine(kind: result.kind, text: result.text)
        } else {
            Text(placeholder)
        }
    }

    private func name(_ key: SecretKey) -> String {
        key.provider?.label ?? key.label.replacingOccurrences(of: " API key", with: "")
    }

    private func binding(_ key: SecretKey) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: {
            values[key] = $0
            edited.insert(key)
            results[key.rawValue] = nil
        })
    }

    private func placeholderText(for key: SecretKey) -> String {
        guard !(values[key] ?? "").isEmpty else { return "Not set" }
        if key == .openrouter, let info = state.openRouterKeyInfo { return info.summary }
        return "Saved on this Mac"
    }

    private func save() {
        let refreshOpenRouter = edited.contains(.openrouter)
        for key in edited { Secrets.set(key, values[key]) }
        edited = []
        if refreshOpenRouter { state.refreshOpenRouterKeyInfo() }
    }

    private func test(_ provider: ProviderID) {
        save()
        testing.insert(provider.rawValue)
        results[provider.rawValue] = TestResult(kind: .progress, text: "Testing…")
        let settings = state.settings
        Task {
            defer { testing.remove(provider.rawValue) }
            do {
                let p = try LLMService.provider(for: provider, settings: settings)
                let models = try await p.listModels()
                if provider == .openrouter { state.refreshOpenRouterKeyInfo() }
                results[provider.rawValue] = TestResult(kind: .ok, text: "Connected · \(models.count) models")
            } catch {
                results[provider.rawValue] = TestResult(kind: .failure, text: error.localizedDescription)
            }
        }
    }

    private func testDeepgram() {
        save()
        let keyID = SecretKey.deepgram.rawValue
        testing.insert(keyID)
        results[keyID] = TestResult(kind: .progress, text: "Testing…")
        let rawKey = values[.deepgram] ?? ""
        Task {
            defer { testing.remove(keyID) }
            do {
                try await DeepgramEngine.testKey(rawKey)
                results[keyID] = TestResult(kind: .ok, text: "Connected")
            } catch {
                results[keyID] = TestResult(kind: .failure, text: error.localizedDescription)
            }
        }
    }
}

// MARK: Speech

private struct SpeechSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Section("Transcription") {
            Picker("Engine", selection: $state.settings.stt) {
                ForEach(STTChoice.allCases) { Text($0.label).tag($0) }
            }
            Picker("Interview language", selection: $state.settings.language) {
                ForEach(InterviewLanguage.all, id: \.code) { Text($0.name).tag($0.code) }
            }
        }
        Section {
            DetailToggle(title: "Echo cancellation",
                         detail: "Without headphones, stops the interviewer's voice leaking into your microphone.",
                         isOn: $state.settings.echoCancellation)
        } header: {
            Text("Microphone")
        } footer: {
            Text("Your microphone is labeled “You” and the call's audio “Interviewer”.")
        }
        AudioCheckSection()
    }
}

/// "Check audio": a few seconds of both channels, with a sound played, before an interview.
private struct AudioCheckSection: View {
    @Environment(AppState.self) private var state
    @Local private var checking = false
    @Local private var lines: [String] = []
    @Local private var needsPermission = false
    @Local private var needsMicPermission = false

    var body: some View {
        Section {
            HStack {
                Button(checking ? "Checking…" : "Check audio") { run() }
                    .disabled(checking || state.isRunning)
                if needsMicPermission {
                    Button("Open Microphone Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                }
                if needsPermission {
                    Button("Open Privacy Settings") { NSWorkspace.shared.open(SystemAudioPermission.settingsURL) }
                }
            }
            ForEach(lines, id: \.self) { line in
                Label(line, systemImage: line.hasSuffix("OK.") ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(line.hasSuffix("OK.") ? Color.green : Color.orange)
                    .font(.callout)
            }
        } header: {
            Text("Before an interview")
        } footer: {
            Text("Plays a short sound and listens to your microphone and the Mac's audio for 3 seconds. Run it with the copy of iView you'll interview with: macOS grants these permissions per build.")
        }
    }

    private func run() {
        checking = true
        lines = []
        let echo = state.settings.echoCancellation
        Task {
            let r = await AudioCheck.run(play: true, askPermission: true, echoCancellation: echo)
            lines = r.lines
            needsMicPermission = !r.micAllowed
            needsPermission = r.needsSystemPermission
            checking = false
        }
    }
}

// MARK: Overlay

private struct OverlaySettings: View {
    @Environment(AppState.self) private var state
    @Local private var displays: [ScreenCapture.DisplayInfo] = []

    var body: some View {
        @Bindable var state = state
        Section("Appearance") {
            LabeledContent("Background opacity") {
                HStack {
                    Slider(value: $state.settings.overlayOpacity, in: 0.35...1.0)
                        .frame(maxWidth: 220)
                    Text("\(Int((state.settings.overlayOpacity * 100).rounded())) %")
                        .monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                }
            }
            LabeledContent("Script font size") {
                HStack {
                    Slider(value: $state.settings.scriptFontSize, in: 12.0...22.0, step: 0.5)
                        .frame(maxWidth: 220)
                    Text("\(state.settings.scriptFontSize, format: .number.precision(.fractionLength(0...1))) pt")
                        .monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                    if state.settings.scriptFontSize != 13.5 {
                        Button("Reset") { state.settings.scriptFontSize = 13.5 }
                    }
                }
            }
        }
        Section {
            LabeledContent {
                Button(state.stealthChecking ? "Checking…" : "Verify Now") { state.runStealthCheck() }
                    .disabled(state.stealthChecking)
            } label: {
                Text("Hidden from screen sharing")
                stealthStatus
            }
        } header: {
            Text("Stealth")
        } footer: {
            Text("The overlay and every iView window are excluded from screen sharing, screenshots and recordings. Verify takes a real capture to prove it.")
        }
        Section {
            Picker("Display to capture", selection: Binding(
                get: { state.settings.captureDisplayID ?? 0 },
                set: { state.settings.captureDisplayID = $0 == 0 ? nil : $0 })) {
                Text("The display the overlay is on").tag(UInt32(0))
                ForEach(displays) { Text($0.name).tag($0.id) }
                if let saved = state.settings.captureDisplayID, !displays.contains(where: { $0.id == saved }) {
                    Text("Disconnected display (\(saved))").tag(saved)
                }
            }
            Picker("Screenshot quality", selection: $state.settings.screenshotQuality) {
                ForEach(ScreenshotQuality.allCases) { Text($0.label).tag($0) }
            }
        } header: {
            Text("Screen analysis")
        } footer: {
            Text("iView's own windows are left out of every screenshot (including partial area selection). Balanced compresses screenshots in sRGB JPEG for fast uploads without losing text legibility.")
        }
        .task { displays = await ScreenCapture.displays() }
    }

    @ViewBuilder private var stealthStatus: some View {
        switch state.stealth {
        case .hidden: StatusLine(kind: .ok, text: "Verified hidden")
        case .visible: StatusLine(kind: .failure, text: "Screen capture can see the overlay")
        case .unavailable(let why): StatusLine(kind: .warning, text: why)
        case nil: StatusLine(kind: .neutral, text: "Not verified yet")
        }
    }
}

// MARK: Shortcuts

private struct ShortcutSettings: View {
    @Environment(AppState.self) private var state
    @Local private var recording: HotkeyAction?
    @Local private var justCancelledAction: HotkeyAction?
    @Local private var monitor: Any?
    @Local private var mouseUpCleanupMonitor: Any?
    @Local private var resignObserver: Any?
    @Local private var activeObserver: Any?
    @Local private var hasAccessibility = HotkeyManager.hasAccessibilityPermission
    @Local private var confirmRestore = false

    private static let groups: [(String, [HotkeyAction])] = [
        ("Session", [.startStop, .flag, .toggleHidden, .toggleClickThrough, .toggleFocusMode]),
        ("Answers", [.answer, .recap, .followUps, .readyAnswers]),
        ("Navigation", [.previous, .next, .scrollUp, .scrollDown]),
        ("Screen", [.analyzeScreen, .analyzeRegion, .analyzeDesign, .recaptureRegion, .addScreenshot, .addRegionScreenshot, .analyzeQueue]),
    ]

    private var duplicateActions: Set<HotkeyAction> {
        var counts: [KeyCombo: [HotkeyAction]] = [:]
        for (action, combo) in state.settings.activeHotkeys { counts[combo, default: []].append(action) }
        return Set(counts.values.filter { $0.count > 1 }.flatMap { $0 })
    }

    private var usesMouseShortcut: Bool {
        state.settings.activeHotkeys.values.contains(where: \.isMouse)
    }

    var body: some View {
        let dupes = duplicateActions
        ForEach(Self.groups, id: \.0) { title, actions in
            Section(title) {
                ForEach(actions) { row($0, duplicate: dupes.contains($0)) }
            }
        }
        if !dupes.isEmpty {
            Section {
                StatusLine(kind: .warning, text: "Two actions share the same shortcut; only one will fire.")
            }
        }
        if usesMouseShortcut {
            Section {
                LabeledContent {
                    if !hasAccessibility {
                        Button("Open Accessibility Settings") {
                            NSWorkspace.shared.open(HotkeyManager.accessibilitySettingsURL)
                        }
                    }
                } label: {
                    Text("Mouse button interception")
                    StatusLine(kind: hasAccessibility ? .ok : .warning,
                               text: hasAccessibility
                                   ? "Accessibility granted — bound mouse clicks are blocked from reaching Chrome or other apps."
                                   : "Without Accessibility, Mouse 4/5 still trigger iView, but Chrome also receives the click (e.g. Back/Forward).")
                }
            } header: {
                Text("Mouse shortcuts")
            }
        }
        Section {
            LabeledContent("") {
                Button("Restore Defaults") { confirmRestore = true }
            }
        } footer: {
            Text("Click a shortcut, then press keys (include ⌘, ⌃, ⌥ or an F-key) or a mouse button (Middle, Mouse 4/5, or modifier + click). Esc cancels.")
        }
        .confirmationDialog("Restore default shortcuts?", isPresented: $confirmRestore) {
            Button("Restore Defaults", role: .destructive) {
                state.settings.hotkeys = AppSettings.defaultHotkeys
                state.settings.disabledHotkeys = []
            }
        } message: {
            Text("All custom keyboard and mouse shortcuts will be reset to their defaults.")
        }
        .onAppear {
            hasAccessibility = HotkeyManager.hasAccessibilityPermission
            if activeObserver == nil {
                activeObserver = NotificationCenter.default.addObserver(
                    forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
                ) { _ in
                    MainActor.assumeIsolated {
                        hasAccessibility = HotkeyManager.hasAccessibilityPermission
                        HotkeyManager.shared.refreshMouseTap()
                    }
                }
            }
        }
        .onDisappear {
            stopRecording()
            clearMouseUpCleanup()
            if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
            activeObserver = nil
        }
    }

    private func row(_ action: HotkeyAction, duplicate: Bool) -> some View {
        let combo = state.settings.activeHotkey(for: action)
        let clash = combo?.knownClash
        let isCustom = state.settings.disabledHotkeys.contains(action)
            || state.settings.hotkeys[action] != AppSettings.defaultHotkeys[action]
        let hasWarning = duplicate || clash != nil
        return LabeledContent(action.label) {
            HStack(spacing: 6) {
                if hasWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help(duplicate ? "This shortcut is already used by another action" : "May clash with \(clash ?? "")")
                }
                Button {
                    if justCancelledAction == action {
                        justCancelledAction = nil
                        return
                    }
                    recording == action ? stopRecording() : startRecording(action)
                } label: {
                    Group {
                        if recording == action {
                            Text("Press keys or mouse…").foregroundStyle(Color.accentColor)
                        } else if let combo {
                            Text(combo.display).kerning(combo.isMouse ? 0 : 1.5)
                        } else {
                            Text("Disabled").foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(.body, design: .rounded).weight(.medium))
                    .frame(minWidth: 112, minHeight: 22)
                    .padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.7)))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(recording == action ? Color.accentColor : (hasWarning ? .orange : .clear), lineWidth: 1.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if combo != nil {
                    Button {
                        if recording == action { stopRecording() }
                        state.settings.disabledHotkeys.insert(action)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Disable this shortcut")
                }

                if isCustom {
                    Button {
                        if recording == action { stopRecording() }
                        state.settings.disabledHotkeys.remove(action)
                        state.settings.hotkeys[action] = AppSettings.defaultHotkeys[action]
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Reset to default (\(AppSettings.defaultHotkeys[action]?.display ?? ""))")
                }
            }
        }
    }

    private func commitRecording(_ combo: KeyCombo, for action: HotkeyAction) {
        state.settings.hotkeys[action] = combo
        state.settings.disabledHotkeys.remove(action)
        stopRecording()
    }

    private func startRecording(_ action: HotkeyAction) {
        stopRecording()
        clearMouseUpCleanup()
        justCancelledAction = nil
        recording = action
        HotkeyManager.shared.suspend()
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { stopRecording() }
        }
        let nonShift = KeyCombo.nonShiftModifierMask
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .otherMouseDown, .rightMouseDown, .leftMouseDown]) { event in
            let mods = HotkeyManager.carbonModifiers(event.modifierFlags)
            switch event.type {
            case .keyDown:
                if UInt32(event.keyCode) == KeyCombo.escapeKeyCode { stopRecording(); return nil }
                let combo = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
                guard combo.isValid else { NSSound.beep(); return nil }
                commitRecording(combo, for: action)
                return nil
            case .otherMouseDown:
                commitRecording(KeyCombo.mouse(event.buttonNumber, modifiers: mods), for: action)
                return nil
            case .rightMouseDown:
                if (mods & nonShift) != 0 {
                    commitRecording(KeyCombo.mouse(KeyCombo.rightMouseButton, modifiers: mods), for: action)
                } else {
                    stopRecording()
                }
                return nil
            case .leftMouseDown:
                if (mods & nonShift) != 0 {
                    commitRecording(KeyCombo.mouse(KeyCombo.leftMouseButton, modifiers: mods), for: action)
                    return nil
                }
                let cancelled = recording
                stopRecording()
                justCancelledAction = cancelled
                clearMouseUpCleanup()
                mouseUpCleanupMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { upEvent in
                    MainActor.assumeIsolated {
                        clearMouseUpCleanup()
                        DispatchQueue.main.async { justCancelledAction = nil }
                    }
                    return upEvent
                }
                return event
            default:
                return event
            }
        }
    }

    private func clearMouseUpCleanup() {
        if let mouseUpCleanupMonitor { NSEvent.removeMonitor(mouseUpCleanupMonitor) }
        mouseUpCleanupMonitor = nil
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        recording = nil
        if HotkeyManager.shared.isSuspended { HotkeyManager.shared.resume() }
    }
}

// MARK: Privacy & data

private struct PrivacySettings: View {
    @Environment(AppState.self) private var state
    @Local private var confirmDelete = false

    var body: some View {
        @Bindable var state = state
        Section {
            DetailToggle(title: "Record interview audio",
                         detail: state.settings.recordAudio
                            ? "Both sides are saved next to each session, so you can replay a flagged moment."
                            : "Audio is never written to disk.",
                         isOn: $state.settings.recordAudio)
            DetailToggle(title: "Look up today's weather",
                         detail: "For small talk. Only your profile's city is sent to Open-Meteo (free, no account).",
                         isOn: $state.settings.fetchWeather)
        } header: {
            Text("Recording")
        } footer: {
            Text("Every session saves its transcript, suggested answers, flags and a trace of what the copilot did. Screenshots are never saved.")
        }
        Section("Storage") {
            LabeledContent("Data folder") {
                HStack {
                    Text(Store.root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Button("Show in Finder") { NSWorkspace.shared.open(Store.root) }
                }
            }
            LabeledContent("Sessions") {
                Button("Open Session History…") { state.windows?.showHistory() }
            }
        }
        Section {
            LabeledContent {
                Button("Delete All Data…", role: .destructive) { confirmDelete = true }
                    .disabled(state.isRunning || state.stopping)
            } label: {
                Text("Delete everything")
                Text("Profiles, sessions, settings and API keys.")
            }
        }
        .confirmationDialog("Delete all iView data?", isPresented: $confirmDelete) {
            Button("Delete Profiles, Sessions, Settings and API Keys", role: .destructive) {
                let removed = Store.deleteAll()
                Secrets.removeAll()
                state.settings = AppSettings()
                state.dataWasReset()
                if !removed {
                    state.show(.error, "Some files couldn't be removed from the data folder.")
                }
            }
        } message: {
            Text("This permanently removes every profile, resume, saved session and API key. It can't be undone.")
        }
    }
}

// MARK: Automatic flags

private struct FlagSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Section {
            stepper("Slow first line", "No instant line within", $state.settings.autoFlags.slowFirstLineSeconds, 0.5...10, 0.5)
            stepper("Slow answer", "No full script within", $state.settings.autoFlags.slowAnswerSeconds, 1...30, 0.5)
            stepper("Slow coding or design answer", "These think longer by design", $state.settings.autoFlags.slowHeavyAnswerSeconds, 1...60, 1)
        } header: {
            Text("Latency")
        }
        Section {
            stepper("Silent channel", "A side that says nothing for", $state.settings.autoFlags.silentChannelSeconds, 15...600, 15)
            Stepper(value: $state.settings.autoFlags.silentChannelOtherTurns, in: 0...10) {
                Text("Only while the other side talks")
                Text(state.settings.autoFlags.silentChannelOtherTurns == 0
                     ? "Flag any silence that long"
                     : "At least \(state.settings.autoFlags.silentChannelOtherTurns) turn\(state.settings.autoFlags.silentChannelOtherTurns == 1 ? "" : "s") from the other side")
            }
        } header: {
            Text("Audio")
        } footer: {
            Text("After each session these moments show up in the Debrief. The interviewer is often quiet during a long answer, so raise these if a rule flags too often. A channel that never picks up any sound is always flagged.")
        }
        Section {
            LabeledContent("") {
                Button("Restore Defaults") { state.settings.autoFlags = AutoFlagSettings() }
            }
        }
    }

    private func stepper(_ title: String, _ detail: String, _ value: Binding<Double>,
                         _ range: ClosedRange<Double>, _ step: Double) -> some View {
        Stepper(value: value, in: range, step: step) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(seconds(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    private func seconds(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(v)) s" : String(format: "%.1f s", v)
    }
}

// MARK: Connectors

private struct ConnectorSettings: View {
    private struct ClientState {
        let status: ConnectorInstaller.Status
        let installed: Bool
    }

    @Local private var states: [ConnectorInstaller.Client: ClientState] = Self.loadStates()
    @Local private var message: String?
    @Local private var copied: String?

    var body: some View {
        if ConnectorInstaller.pathLooksTemporary {
            Section {
                Label("iView is running from a build folder. Move iView.app to /Applications first so the connector keeps working after rebuilds.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
        Section {
            ForEach(ConnectorInstaller.Client.allCases) { client in
                let clientState = states[client] ?? ClientState(status: .notInstalled, installed: false)
                LabeledContent {
                    HStack {
                        if clientState.status != .notInstalled {
                            Button("Remove") {
                                run(for: client) { try ConnectorInstaller.uninstall(from: client) }
                            }
                        }
                        Button(clientState.status == .current ? "Re-add" : client.addButtonTitle) {
                            run(for: client) { try ConnectorInstaller.install(in: client) }
                        }
                        .disabled(!clientState.installed)
                    }
                } label: {
                    Text(client.displayName)
                    switch clientState.status {
                    case .current: StatusLine(kind: .ok, text: "Connected")
                    case .outdated: StatusLine(kind: .warning, text: "Points to an old copy of iView")
                    case .notInstalled:
                        StatusLine(kind: .neutral, text: clientState.installed ? "Not added" : "Not installed")
                    }
                }
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        } header: {
            Text("One click")
        } footer: {
            Text("Merges an “iview” entry into each app’s config (claude_desktop_config.json, ~/.codex/config.toml, or ~/.gemini/config/mcp_config.json); other entries are kept and a .bak copy is saved. Restart the app afterwards.")
        }

        Section {
            copyRow("Claude Code command", ConnectorInstaller.claudeCodeCommand)
            copyRow("JSON config (mcpServers)", ConnectorInstaller.jsonSnippet)
            copyRow("Server command", "\(ConnectorInstaller.executablePath) --mcp")
        } header: {
            Text("Claude Code, Cursor, VS Code and other clients")
        } footer: {
            Text("Then, in your assistant, run “prepare_interview” or “prepare_project”, or paste the prompt below.")
        }

        Section {
            copyRow("Prepare a project via MCP", ConnectorInstaller.projectPrepPrompt())
        } header: {
            Text("Ready-to-paste prompts")
        } footer: {
            Text("Uses your Claude / ChatGPT / Antigravity subscription to read a local repo and save a concise brief, stories, and Q&As into iView without spending live API tokens.")
        }
        .onAppear { states = Self.loadStates() }
    }

    private func copyRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    copied = label
                } label: {
                    Label(copied == label ? "Copied" : "Copy", systemImage: copied == label ? "checkmark" : "doc.on.doc")
                }
                .controlSize(.small)
            }
            Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.6)))
        }
    }

    private static func loadStates() -> [ConnectorInstaller.Client: ClientState] {
        Dictionary(uniqueKeysWithValues: ConnectorInstaller.Client.allCases.map {
            ($0, ClientState(status: ConnectorInstaller.status(for: $0), installed: $0.isInstalled))
        })
    }

    private func run(for client: ConnectorInstaller.Client, _ action: () throws -> Void) {
        do {
            try action()
            states = Self.loadStates()
            message = client.restartNotice
        } catch {
            message = error.localizedDescription
        }
    }
}
