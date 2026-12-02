import SwiftUI
import AppKit

struct SettingsView: View {
    var body: some View {
        TabView {
            ProvidersSettings().tabItem { Label("Providers", systemImage: "key") }
            ModelsSettings().tabItem { Label("Models", systemImage: "cpu") }
            SpeechSettings().tabItem { Label("Speech", systemImage: "waveform") }
            AnswerSettingsView().tabItem { Label("Answers", systemImage: "text.bubble") }
            HotkeySettings().tabItem { Label("Hotkeys", systemImage: "keyboard") }
            PrivacySettings().tabItem { Label("Overlay & Privacy", systemImage: "lock.shield") }
            ConnectorSettings().tabItem { Label("Connectors", systemImage: "point.3.connected.trianglepath.dotted") }
        }
        .padding()
        .frame(minWidth: 640, minHeight: 480)
    }
}

// MARK: Providers

struct ProvidersSettings: View {
    @Environment(AppState.self) private var state
    @Local private var values: [SecretKey: String] = [:]
    @Local private var results: [String: String] = [:]

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                ForEach(SecretKey.allCases) { key in
                    HStack {
                        SecureField(key.label, text: binding(key))
                            .onSubmit { Keychain.set(key, values[key]) }
                        Button("Save") { Keychain.set(key, values[key]); results[key.rawValue] = "Saved" }
                        if let provider = provider(for: key) {
                            Button("Test") { test(provider) }
                        }
                    }
                    if let r = results[key.rawValue] {
                        Text(r).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            } header: {
                Text("API keys (stored in your Keychain)")
            } footer: {
                Text("Anthropic, OpenAI, Gemini, xAI, Mistral, DeepSeek and OpenRouter power the answers (OpenRouter gives one key for models from every vendor); Deepgram powers fast cloud transcription. You only need the ones you use.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Local models") {
                HStack {
                    TextField("Ollama URL", text: $state.settings.ollamaBaseURL)
                    Button("Test") { test(.ollama) }
                }
                if let r = results[ProviderID.ollama.rawValue] {
                    Text(r).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            for k in SecretKey.allCases { values[k] = Keychain.get(k) ?? "" }
        }
    }

    private func binding(_ key: SecretKey) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func provider(for key: SecretKey) -> ProviderID? { key.provider }

    private func test(_ provider: ProviderID) {
        if let key = SecretKey(rawValue: provider.rawValue) { Keychain.set(key, values[key]) }
        results[provider.rawValue] = "Testing…"
        let settings = state.settings
        Task {
            do {
                let p = try LLMService.provider(for: provider, settings: settings)
                let models = try await p.listModels()
                results[provider.rawValue] = "Connected · \(models.count) models available"
            } catch {
                results[provider.rawValue] = "Failed: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: Models

struct ModelsSettings: View {
    @Environment(AppState.self) private var state
    @Local private var available: [ProviderID: [String]] = [.anthropic: AnthropicProvider.defaultModels]
    @Local private var loading: Set<ProviderID> = []

    var body: some View {
        Form {
            Section {
                ForEach(ModelRole.allCases) { role in
                    roleRow(role)
                }
            } header: {
                Text("Model roles")
            } footer: {
                Text("Fast should be quick and cheap (it classifies every interviewer utterance and writes the instant line). Main writes full scripts. Vision must accept images.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            routingSection
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var routingSection: some View {
        @Bindable var state = state
        Section {
            Toggle("Pick the model by question type", isOn: $state.settings.routing.auto)
            if state.settings.routing.auto {
                ForEach(InterviewMode.allCases) { mode in
                    Picker(mode.label, selection: Binding(
                        get: { state.settings.routing.tier(for: mode) },
                        set: { state.settings.routing.tiers[mode] = $0 })) {
                        ForEach(AnswerTier.allCases) { Text($0.label).tag($0) }
                    }
                }
                Button("Reset to speed-first defaults") { state.settings.routing.tiers = [:] }
            }
        } header: {
            Text("By question type")
        } footer: {
            Text("Each question's type is detected live, so you don't need to know the interview type in advance. Fast = the fast model with no extra thinking (quickest); Balanced = the main model with light thinking; Deep = the main model with more thinking and room for code. Speed comes first: the instant line covers the wait, a follow-up never drops below the tier of the answer it follows, and screenshots always use the vision model.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func roleRow(_ role: ModelRole) -> some View {
        @Bindable var state = state
        let ref = state.settings.models[role] ?? AppSettings().models[role]!
        VStack(alignment: .leading, spacing: 6) {
            Text(role.label).font(.headline)
            HStack {
                Picker("Provider", selection: Binding(
                    get: { ref.provider },
                    set: { p in
                        let first = available[p]?.first ?? p.suggestedModels.first ?? ""
                        state.settings.models[role] = ModelRef(provider: p, model: first)
                        refresh(p)
                    })) {
                    ForEach(ProviderID.allCases) { Text($0.label).tag($0) }
                }
                .frame(width: 220)
                TextField("Model ID", text: Binding(
                    get: { ref.model },
                    set: { state.settings.models[role] = ModelRef(provider: ref.provider, model: $0) }))
                Menu {
                    ForEach(available[ref.provider] ?? ref.provider.suggestedModels, id: \.self) { m in
                        Button(m) { state.settings.models[role] = ModelRef(provider: ref.provider, model: m) }
                    }
                    Divider()
                    Button("Refresh list") { refresh(ref.provider) }
                } label: {
                    if loading.contains(ref.provider) { ProgressView().controlSize(.small) } else { Text("Choose") }
                }
                .fixedSize()
            }
        }
        .padding(.vertical, 2)
        .onAppear { if available[ref.provider] == nil { refresh(ref.provider) } }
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

// MARK: Speech

struct SpeechSettings: View {
    @Environment(AppState.self) private var state
    var body: some View {
        @Bindable var state = state
        Form {
            Section("Transcription engine") {
                Picker("Engine", selection: $state.settings.stt) {
                    ForEach(STTChoice.allCases) { Text($0.label).tag($0) }
                }
                Picker("Interview language", selection: $state.settings.language) {
                    ForEach(InterviewLanguage.all, id: \.code) { Text($0.name).tag($0.code) }
                }
            }
            Section {
                Toggle("Echo cancellation on my microphone", isOn: $state.settings.echoCancellation)
            } footer: {
                Text("Your microphone is labeled “You” and the call's audio is labeled “Interviewer”. If you aren't wearing headphones, echo cancellation stops the interviewer's voice from leaking into your mic.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Answers

struct AnswerSettingsView: View {
    @Environment(AppState.self) private var state
    var body: some View {
        @Bindable var state = state
        Form {
            Section("Behavior") {
                Toggle("Auto-answer when the interviewer asks a question", isOn: $state.settings.autoAnswer)
                Toggle("Instant line first, then the full script", isOn: $state.settings.twoStageAnswers)
                Toggle("Start answering long questions before they're finished", isOn: $state.settings.earlyAnswers)
                    .help("While the interviewer is still asking a long question, the answer starts; when they finish, it's updated if the question changed.")
                Toggle("Double-check answers against my resume and earlier claims", isOn: $state.settings.verifyAnswers)
            }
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
                Toggle("Use STAR for behavioral questions", isOn: $state.settings.answer.useSTAR)
            }
            Section {
                Picker("Creativity", selection: $state.settings.answer.creativity) {
                    ForEach(Creativity.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(state.settings.answer.creativity.guidance).font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Going beyond the resume")
            } footer: {
                Text("Invented details are shown in orange in the overlay and remembered for the rest of the session, so later answers stay consistent.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Custom instructions") {
                TextEditor(text: $state.settings.answer.customInstructions)
                    .font(.body).frame(minHeight: 80)
            }
            Section("Coding") {
                Picker("Coding language", selection: $state.settings.codingLanguage) {
                    ForEach(["auto", "Python", "Java", "JavaScript", "TypeScript", "C++", "C#", "Go", "Kotlin", "Swift", "Rust", "Ruby", "SQL"], id: \.self) {
                        Text($0 == "auto" ? "Auto-detect" : $0).tag($0)
                    }
                }
            }
            Section {
                Stepper(value: $state.settings.autoFlags.slowFirstLineSeconds, in: 0.5...10, step: 0.5) {
                    Text("Slow first line: over \(seconds(state.settings.autoFlags.slowFirstLineSeconds))")
                }
                Stepper(value: $state.settings.autoFlags.slowAnswerSeconds, in: 1...30, step: 0.5) {
                    Text("Slow answer: over \(seconds(state.settings.autoFlags.slowAnswerSeconds))")
                }
                Stepper(value: $state.settings.autoFlags.slowHeavyAnswerSeconds, in: 1...60, step: 1) {
                    Text("Slow coding / system design answer: over \(seconds(state.settings.autoFlags.slowHeavyAnswerSeconds))")
                }
                Stepper(value: $state.settings.autoFlags.silentChannelSeconds, in: 15...600, step: 15) {
                    Text("Silent channel: over \(seconds(state.settings.autoFlags.silentChannelSeconds))")
                }
                Stepper(value: $state.settings.autoFlags.silentChannelOtherTurns, in: 0...10) {
                    Text(state.settings.autoFlags.silentChannelOtherTurns == 0
                         ? "…flag any silence that long"
                         : "…while the other side takes at least \(state.settings.autoFlags.silentChannelOtherTurns) turn\(state.settings.autoFlags.silentChannelOtherTurns == 1 ? "" : "s")")
                }
                Button("Reset to defaults") { state.settings.autoFlags = AutoFlagSettings() }
            } header: {
                Text("Automatic flags")
            } footer: {
                Text("After each session, iView flags moments that look wrong so you can review them in the Debrief. Coding and system-design answers think longer by design, and the interviewer is often quiet while you give a long answer, so raise these if a rule flags too often. A channel that never picks up any sound is always flagged.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func seconds(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(v)) s" : String(format: "%.1f s", v)
    }
}

// MARK: Hotkeys

struct HotkeySettings: View {
    @Environment(AppState.self) private var state
    @Local private var recording: HotkeyAction?
    @Local private var monitor: Any?

    var body: some View {
        Form {
            Section {
                ForEach(HotkeyAction.allCases) { action in
                    HStack {
                        Text(action.label)
                        Spacer()
                        Button(recording == action ? "Press keys…" : (state.settings.hotkeys[action]?.display ?? "—")) {
                            startRecording(action)
                        }
                        .frame(minWidth: 110)
                    }
                }
            } footer: {
                HStack {
                    Text("Hotkeys work system-wide, even while the call or editor is focused. Include ⌘, ⌃ or ⌥.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset to defaults") { state.settings.hotkeys = AppSettings.defaultHotkeys }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { stopRecording() }
    }

    private func startRecording(_ action: HotkeyAction) {
        stopRecording()
        recording = action
        HotkeyManager.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stopRecording(); return nil } // Escape cancels
            let mods = HotkeyManager.carbonModifiers(event.modifierFlags)
            guard mods != 0 && mods != UInt32(1 << 9) else { NSSound.beep(); return nil } // need a non-shift modifier
            state.settings.hotkeys[action] = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        if HotkeyManager.shared.isSuspended { HotkeyManager.shared.resume() }
    }
}

// MARK: Privacy

struct PrivacySettings: View {
    @Environment(AppState.self) private var state
    @Local private var confirmDelete = false
    @Local private var displays: [ScreenCapture.DisplayInfo] = []

    var body: some View {
        @Bindable var state = state
        Form {
            Section("Overlay") {
                HStack {
                    Text("Opacity")
                    Slider(value: $state.settings.overlayOpacity, in: 0.35...1.0)
                }
                Text("The overlay and all iView windows are excluded from screen sharing, screenshots and recordings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Screen analysis") {
                Picker("Display to capture", selection: Binding(
                    get: { state.settings.captureDisplayID ?? 0 },
                    set: { state.settings.captureDisplayID = $0 == 0 ? nil : $0 })) {
                    Text("The display the overlay is on").tag(UInt32(0))
                    ForEach(displays) { Text($0.name).tag($0.id) }
                }
                Text("iView's own windows are left out of every screenshot. Screenshots stay in memory and are never saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Data") {
                Text("Every session is saved: transcript, suggested answers, flags, and a trace of what the copilot did and how long it took. Delete any session from Session History.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Look up today's weather for my city", isOn: $state.settings.fetchWeather)
                Text("For small talk. At session start, only your profile's city name is sent to Open-Meteo (free, no account) to get the forecast.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Record interview audio", isOn: $state.settings.recordAudio)
                Text(state.settings.recordAudio
                     ? "Both sides are saved as audio files next to each session, so you can replay a flagged moment. Screenshots are never saved."
                     : "Audio and screenshots are never written to disk.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Saved data lives in ~/Library/Application Support/iView.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Open data folder") { NSWorkspace.shared.open(Store.root) }
                Button("Delete all data…", role: .destructive) { confirmDelete = true }
            }
        }
        .formStyle(.grouped)
        .task { displays = await ScreenCapture.displays() }
        .confirmationDialog("Delete all iView data?", isPresented: $confirmDelete) {
            Button("Delete profiles, sessions, settings and API keys", role: .destructive) {
                Store.deleteAll()
                SecretKey.allCases.forEach { Keychain.set($0, nil) }
                state.settings = AppSettings()
                state.dataWasReset()
            }
        } message: {
            Text("This permanently removes every profile, resume, saved session and API key. It can't be undone.")
        }
    }
}

// MARK: Connectors

struct ConnectorSettings: View {
    @Local private var status = ConnectorInstaller.claudeDesktopStatus()
    @Local private var message: String?
    @Local private var copied: String?

    var body: some View {
        Form {
            Section {
                Text("Let Claude (or any MCP client) work with iView: research a company and save notes, stories and prepared answers into your profile, import your resume, or review past interview reports. Changes show up in iView immediately.")
                    .font(.callout)
                if ConnectorInstaller.pathLooksTemporary {
                    Label("iView is running from a build folder. Move iView.app to /Applications first so the connector keeps working after rebuilds.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.caption)
                }
                LabeledContent("Server command") {
                    Text("\(ConnectorInstaller.executablePath) --mcp")
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                }
            } header: {
                Text("MCP connector")
            }

            Section("Claude Desktop") {
                HStack {
                    switch status {
                    case .current: Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .outdated: Label("Points to an old copy of iView", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    case .notInstalled: Label("Not added", systemImage: "circle").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if status != .notInstalled {
                        Button("Remove") { run { try ConnectorInstaller.uninstallFromClaudeDesktop() } }
                    }
                    Button(status == .current ? "Re-add" : "Add to Claude Desktop") {
                        run { try ConnectorInstaller.installInClaudeDesktop() }
                    }
                    .disabled(!ConnectorInstaller.claudeDesktopInstalled)
                }
                Text(ConnectorInstaller.claudeDesktopInstalled
                     ? "Adds an “iview” entry to claude_desktop_config.json (other entries are kept; a .bak copy is saved). Restart Claude Desktop afterwards."
                     : "Claude Desktop doesn't appear to be installed.")
                    .font(.caption).foregroundStyle(.secondary)
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            }

            Section("Claude Code, Cursor, VS Code and other clients") {
                copyRow("Claude Code command", ConnectorInstaller.claudeCodeCommand)
                copyRow("JSON config (mcpServers)", ConnectorInstaller.jsonSnippet)
            }

            Section("Try it") {
                Text("In Claude, run the “prepare_interview” prompt from the iView connector, or just ask: “Research Globex and load notes and likely questions into my iView profile.”")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { status = ConnectorInstaller.claudeDesktopStatus() }
    }

    private func copyRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Button(copied == label ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    copied = label
                }
            }
            Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
        }
    }

    private func run(_ action: () throws -> Void) {
        do {
            try action()
            status = ConnectorInstaller.claudeDesktopStatus()
            message = "Done. Restart Claude Desktop to load the change."
        } catch {
            message = error.localizedDescription
        }
    }
}
