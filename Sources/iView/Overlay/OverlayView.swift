import SwiftUI

struct OverlayView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ZStack {
            HUDBackground(opacity: state.settings.overlayOpacity)
            GeometryReader { geometry in
                let compact = geometry.size.height < 420 || state.focusMode
                VStack(alignment: .leading, spacing: compact ? 5 : 10) {
                    OverlayToolbar(narrow: geometry.size.width < 480)
                    if let notice = state.notice { NoticeBanner(notice: notice) }
                    if let flag = state.pendingFlag { FlagToast(flag: flag) }
                    if state.mock.active { MockBar() }
                    if !state.focusMode || state.warnedAboutMissingMicWords {
                        TranscriptStrip(maxLines: compact ? 1 : 2, compact: compact)
                    }
                    CopilotPanel(compact: compact, focusMode: state.focusMode)
                }
                .padding(compact ? 8 : 12)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: OV.panelRadius, style: .continuous)
                .strokeBorder(
                    state.clickThrough ? OV.accent.opacity(0.65) : Color.white.opacity(0.12),
                    style: state.clickThrough ? StrokeStyle(lineWidth: 1.5, dash: [6, 4]) : StrokeStyle(lineWidth: 1)
                )
        )
        .ignoresSafeArea() // the title bar is hidden; use the whole panel
        .environment(\.colorScheme, .dark)
        .foregroundStyle(OV.text)
    }
}

struct NoticeBanner: View {
    @Environment(AppState.self) private var state
    let notice: AppState.Notice
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icon)
            Text(notice.text).lineLimit(8).textSelectionIf(!state.isRunning)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { state.notice = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(OV.dim)
                .accessibilityLabel("Dismiss notice")
                .tip("Dismiss")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(color)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: OV.cardRadius, style: .continuous).fill(color.opacity(0.13)))
    }
    var icon: String {
        switch notice.kind {
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
    var color: Color {
        switch notice.kind {
        case .info: OV.accent
        case .warning: OV.invented
        case .error: OV.danger
        }
    }
}

struct OverlayToolbar: View {
    var narrow = false
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 6) {
            SessionButton()
            SessionContextMenu(narrow: narrow)
            Spacer(minLength: 4)
            if state.clickThrough {
                Text("Click-through")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(OV.accent)
                    .padding(.horizontal, 7).frame(height: 20)
                    .background(Capsule(style: .continuous).fill(OV.accent.opacity(0.16)))
                    .allowsHitTesting(false)
            }
            StealthBadge()
            Button { state.focusMode.toggle() } label: {
                Image(systemName: state.focusMode ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
            }
            .iconButton(active: state.focusMode)
            .accessibilityLabel(state.focusMode ? "Exit focus mode" : "Focus mode")
            .tip(state.settings.hotkeyLabel("Focus mode: hide chrome and maximize script", for: .toggleFocusMode))
            if state.isRunning {
                Button { state.flag(source: .overlay) } label: { Image(systemName: "flag") }
                    .iconButton(OV.invented)
                    .accessibilityLabel("Flag this moment")
                    .tip(state.settings.hotkeyLabel("Flag this moment to review later", for: .flag))
            }
            Button { state.windows?.showSettings() } label: { Image(systemName: "gearshape") }
                .iconButton()
                .accessibilityLabel("Settings")
                .tip("Settings")
            Button { state.overlayHidden = true } label: { Image(systemName: "minus") }
                .iconButton()
                .accessibilityLabel("Hide overlay")
                .tip(state.settings.hotkeyLabel("Hide", for: .toggleHidden))
        }
    }
}

/// Start, or the running session's timer with a stop button.
private struct SessionButton: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Button { state.toggleSession() } label: {
            HStack(spacing: 5) {
                if state.isRunning, let start = state.sessionStart {
                    RecordingDot()
                    Text(timerInterval: start...Date.distantFuture, countsDown: false)
                        .monospacedDigit()
                    Image(systemName: "stop.fill").font(.system(size: 8, weight: .bold)).opacity(0.8)
                } else {
                    Image(systemName: "mic.fill").font(.system(size: 10, weight: .semibold))
                    Text("Start")
                }
            }
        }
        .chip(state.isRunning ? OV.danger : OV.you, prominent: !state.isRunning)
        .fixedSize()
        .tip(state.settings.hotkeyLabel("\(state.isRunning ? "Stop" : "Start") listening", for: .startStop))
    }
}

private struct RecordingDot: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.8)) { context in
            let on = Int(context.date.timeIntervalSinceReferenceDate / 0.8) % 2 == 0
            Circle().fill(OV.danger).frame(width: 7, height: 7).opacity(on ? 1 : 0.35)
                .animation(.easeInOut(duration: 0.4), value: on)
        }
    }
}

/// Profile, language, interview type and model in one menu, labeled with what's in effect.
private struct SessionContextMenu: View {
    let narrow: Bool
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        let active = state.activeProfile
        let main = state.settings.models[.main] ?? AppSettings().models[.main]!
        let activePreset = ModelPreset.matching(state.settings.models)
        let language = InterviewLanguage.all.first { $0.code == state.settings.language }?.name ?? state.settings.language
        Menu {
            Section(state.isRunning ? "Profile (stop the session to switch)" : "Profile") {
                ForEach(state.profiles.profiles) { p in
                    Button { state.settings.activeProfileID = p.id } label: {
                        let title = p.selectionLabel
                        if p.id == active?.id { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                    .disabled(state.isRunning)
                }
                Button(state.profiles.profiles.isEmpty ? "New Profile…" : "Manage Profiles…") { state.windows?.showProfiles() }
            }
            Divider()
            Menu("Language: \(language)") {
                ForEach(InterviewLanguage.all, id: \.code) { lang in
                    Button { state.settings.language = lang.code } label: {
                        if lang.code == state.settings.language { Label(lang.name, systemImage: "checkmark") } else { Text(lang.name) }
                    }
                }
            }
            Menu("Interview type: \(state.copilot.modeLock?.label ?? "Auto-detect")") {
                Button { state.copilot.modeLock = nil } label: {
                    if state.copilot.modeLock == nil { Label("Auto-detect", systemImage: "checkmark") } else { Text("Auto-detect") }
                }
                Divider()
                ForEach(InterviewMode.allCases) { m in
                    Button { state.copilot.modeLock = m } label: {
                        if state.copilot.modeLock == m { Label(m.label, systemImage: "checkmark") } else { Text(m.label) }
                    }
                }
            }
            Menu("Coding language: \(state.settings.codingLanguage == "auto" ? "Auto" : state.settings.codingLanguage)") {
                ForEach(AppSettings.codingLanguages, id: \.self) { lang in
                    Button { state.settings.codingLanguage = lang } label: {
                        let title = lang == "auto" ? "Auto-detect" : lang
                        if state.settings.codingLanguage == lang { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
            }
            Menu("Model: \(activePreset?.label ?? ModelName.short(main.model))") {
                Section("Preset") {
                    ForEach(ModelPreset.allCases) { preset in
                        Button { state.applyModelPreset(preset) } label: {
                            if activePreset == preset { Label(preset.label, systemImage: "checkmark") } else { Text(preset.label) }
                        }
                    }
                    if activePreset == nil || state.settings.hasSavedCustomModels {
                        Button { state.applyCustomModels() } label: {
                            if activePreset == nil { Label("Custom", systemImage: "checkmark") } else { Text("Custom") }
                        }
                    }
                }
                Divider()
                Toggle("Pick the model by question type", isOn: $state.settings.routing.auto)
                let models = main.provider.suggestedModels
                if !models.isEmpty {
                    Section("Main model") {
                        ForEach(models, id: \.self) { m in
                            Button { state.settings.models[.main] = ModelRef(provider: main.provider, model: m) } label: {
                                if m == main.model { Label(m, systemImage: "checkmark") } else { Text(m) }
                            }
                        }
                    }
                }
                Divider()
                Button("Model Settings…") { state.windows?.showSettings(.models) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: active == nil ? "person.crop.circle.badge.exclamationmark" : "person.crop.circle")
                if !narrow {
                    Text(active.map { ModelName.truncate($0.selectionName, max: 16) } ?? "Choose profile")
                    Text("· \(state.copilot.modeLock?.label ?? "Auto") · \(state.settings.language)")
                        .foregroundStyle(OV.dim)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(OV.dim)
            }
        }
        .chipMenu(active == nil ? OV.invented : OV.text)
        .accessibilityLabel("Interview settings, " + (active?.selectionLabel ?? "Choose profile"))
        .tip("Profile, language, interview type and model for this interview")
    }
}

struct StealthBadge: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Button { state.runStealthCheck() } label: {
            HStack(spacing: 4) {
                if state.stealthChecking {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: icon)
                }
                if state.stealth == .visible {
                    Text("Visible in screen share").font(.system(size: 10.5, weight: .bold))
                }
            }
            .padding(.horizontal, state.stealth == .visible ? 6 : 0)
        }
        .iconButton(color)
        .fixedSize()
        .accessibilityLabel("Stealth status: \(help)")
        .tip(help)
    }

    private var icon: String {
        switch state.stealth {
        case .visible: "exclamationmark.triangle.fill"
        case .hidden: "checkmark.shield.fill"
        default: "shield"
        }
    }

    private var color: Color {
        switch state.stealth {
        case .visible: OV.danger
        case .hidden: OV.you
        default: OV.dim
        }
    }

    private var help: String {
        switch state.stealth {
        case .hidden: "Verified hidden from screen capture. Click to re-check."
        case .visible: "Screen capture can see this window. Click to re-check."
        case .unavailable(let why): "Stealth check unavailable: \(why)"
        case nil: "Hidden from screen sharing. Click to verify with a real capture."
        }
    }
}

/// Controls shown during a mock interview.
struct MockBar: View {
    @Environment(AppState.self) private var state
    var body: some View {
        let mock = state.mock!
        HStack(spacing: 6) {
            Image(systemName: "person.wave.2.fill").foregroundStyle(OV.them)
            Text("Mock interview").font(.system(size: 11.5, weight: .semibold))
            Text("Q\(mock.asked) of \(mock.config.questionCount)").font(.system(size: 11)).foregroundStyle(OV.dim)
            if mock.generating { ProgressView().controlSize(.mini) }
            if mock.speaking { Image(systemName: "speaker.wave.2.fill").font(.system(size: 10)).foregroundStyle(OV.dim) }
            Spacer()
            Button("Repeat") { mock.repeatQuestion() }.chip()
            Button("Next question") { mock.skip() }.chip(OV.accent, prominent: true)
            Button("End") { mock.end() }.chip(OV.danger)
        }
    }
}

/// Shown for a few seconds after a flag: optionally say what went wrong with one click.
struct FlagToast: View {
    @Environment(AppState.self) private var state
    let flag: SessionFlag

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "flag.fill").foregroundStyle(OV.invented)
                Text("Flagged \(flag.at.formatted(date: .omitted, time: .shortened)). What went wrong? (optional)")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Button { state.pendingFlag = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(OV.dim)
                    .accessibilityLabel("Dismiss")
                    .tip("Dismiss")
            }
            FlowChips(items: SessionFlag.Category.allCases) { c in
                Button(c.label) { state.updateFlag(flag.id, category: c) }.chip()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: OV.cardRadius, style: .continuous).fill(OV.invented.opacity(0.11)))
    }
}

/// Wrapping row of chips.
struct FlowChips<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        WrapLayout(spacing: 4) { ForEach(items) { content($0) } }
    }
}

struct WrapLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row { var indices: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

enum ModelName {
    /// "claude-sonnet-5-5" → "sonnet-5-5", "anthropic/claude-haiku-5.5" → "haiku-5.5".
    static func short(_ model: String) -> String {
        let base = model.lastIndex(of: "/").map { String(model[model.index(after: $0)...]) } ?? model
        return base.hasPrefix("claude-") ? String(base.dropFirst(7)) : base
    }

    static func truncate(_ name: String, max: Int = 18) -> String {
        name.count > max ? String(name.prefix(max - 1)) + "…" : name
    }
}
