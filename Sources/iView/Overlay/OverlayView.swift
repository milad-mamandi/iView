import SwiftUI

struct OverlayView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ZStack {
            HUDBackground()
            VStack(alignment: .leading, spacing: 8) {
                OverlayToolbar()
                if let notice = state.notice { NoticeBanner(notice: notice) }
                if let flag = state.pendingFlag { FlagToast(flag: flag) }
                if state.mock.active { MockBar() }
                TranscriptStrip()
                Divider().overlay(Color.white.opacity(0.12))
                CopilotPanel()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 10)
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(OV.text)
    }
}

struct NoticeBanner: View {
    let notice: AppState.Notice
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(notice.text).lineLimit(3).textSelection(.enabled)
        }
        .font(.system(size: 11))
        .foregroundStyle(color)
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.12)))
    }
    var icon: String {
        switch notice.kind {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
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
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        HStack(spacing: 6) {
            Button {
                state.toggleSession()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: state.isRunning ? "stop.fill" : "record.circle")
                    if state.isRunning, let start = state.sessionStart {
                        Text(timerInterval: start...Date.distantFuture, countsDown: false)
                            .monospacedDigit()
                    } else {
                        Text("Start")
                    }
                }
            }
            .chip(state.isRunning ? OV.danger : OV.you)
            .help("Start / stop listening (\(state.settings.hotkeys[.startStop]?.display ?? ""))")

            Menu {
                ForEach(InterviewLanguage.all, id: \.code) { lang in
                    Button(lang.name) { state.settings.language = lang.code }
                }
            } label: {
                Text(state.settings.language).font(.system(size: 11, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Interview language (changes transcription and answers, also mid-call)")

            Menu {
                Button("Auto-detect") { state.copilot.modeLock = nil }
                Divider()
                ForEach(InterviewMode.allCases) { m in Button(m.label) { state.copilot.modeLock = m } }
            } label: {
                Text(state.copilot.modeLock?.label ?? "Auto mode").font(.system(size: 11, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Lock the answer playbook to one interview type")

            ModelMenu()

            Spacer(minLength: 4)

            StealthBadge()

            Button { state.showReady.toggle() } label: { Image(systemName: state.showReady ? "text.book.closed.fill" : "text.book.closed") }
                .chip()
                .help("Ready answers for this phase: small talk, location, time, weather, curveballs (\(state.settings.hotkeys[.readyAnswers]?.display ?? ""))")

            if state.isRunning {
                Button { state.flag(source: .overlay) } label: { Image(systemName: "flag") }
                    .chip(OV.invented)
                    .help("Flag this moment to review later (\(state.settings.hotkeys[.flag]?.display ?? ""))")
            }

            ProfileMenu()
            Button { state.windows?.showSettings() } label: { Image(systemName: "gearshape") }
                .chip().help("Settings")
            Button { state.overlayHidden = true } label: { Image(systemName: "eye.slash") }
                .chip().help("Hide (\(state.settings.hotkeys[.toggleHidden]?.display ?? ""))")
        }
    }
}

struct StealthBadge: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Button { state.runStealthCheck() } label: {
            HStack(spacing: 3) {
                if state.stealthChecking {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: icon)
                }
                if state.stealth == .visible {
                    Text("Visible in screen share").font(.system(size: 10, weight: .bold))
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(color)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var icon: String {
        switch state.stealth {
        case .visible: "exclamationmark.triangle.fill"
        case .hidden: "eye.slash.circle.fill"
        default: "eye.slash.circle"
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
            Image(systemName: "person.wave.2").foregroundStyle(OV.them)
            Text("Mock · Q\(mock.asked)/\(mock.config.questionCount)").font(.system(size: 11, weight: .semibold))
            if mock.generating { ProgressView().controlSize(.mini) }
            if mock.speaking { Image(systemName: "speaker.wave.2.fill").font(.system(size: 10)).foregroundStyle(OV.dim) }
            Spacer()
            Button("Repeat") { mock.repeatQuestion() }.chip()
            Button("Next question") { mock.skip() }.chip(OV.accent)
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
            }
            FlowChips(items: SessionFlag.Category.allCases) { c in
                Button(c.label) { state.updateFlag(flag.id, category: c) }.chip()
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(OV.invented.opacity(0.10)))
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

/// The models in use; switch the main model without opening Settings.
struct ModelMenu: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        let main = state.settings.models[.main] ?? AppSettings().models[.main]!
        Menu {
            Toggle("Pick the model by question type", isOn: $state.settings.routing.auto)
            Divider()
            ForEach(ModelRole.allCases) { role in
                Text("\(role.rawValue.capitalized): \(state.settings.models[role]?.display ?? "–")")
            }
            if main.provider == .anthropic {
                Divider()
                Section("Main model") {
                    ForEach(AnthropicProvider.defaultModels, id: \.self) { m in
                        Button { state.settings.models[.main] = ModelRef(provider: .anthropic, model: m) } label: {
                            if m == main.model { Label(m, systemImage: "checkmark") } else { Text(m) }
                        }
                    }
                }
            }
            Divider()
            Button("Model settings…") { state.windows?.showSettings() }
        } label: {
            Text(state.settings.routing.auto ? "Auto · \(Self.short(main.model))" : Self.short(main.model))
                .font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Models: fast for detection and the first line, main for scripts, vision for the screen")
    }

    /// "claude-sonnet-5-5" → "sonnet-5-5".
    static func short(_ model: String) -> String {
        model.hasPrefix("claude-") ? String(model.dropFirst(7)) : model
    }
}

/// Which profile this interview uses; picked before the session starts.
struct ProfileMenu: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let active = state.activeProfile
        Menu {
            if state.profiles.profiles.isEmpty {
                Text("No profiles yet")
            }
            ForEach(state.profiles.profiles) { p in
                Button { state.settings.activeProfileID = p.id } label: {
                    let detail = [p.targetRole, p.company].filter { !$0.isEmpty }.joined(separator: " · ")
                    let title = detail.isEmpty ? p.name : "\(p.name) — \(detail)"
                    if p.id == active?.id { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
            Divider()
            Button("New profile…") { state.windows?.showProfiles() }
            Button("Edit profiles…") { state.windows?.showProfiles() }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "person.text.rectangle")
                Text(active.map { Self.short($0.name) } ?? "No profile")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(active == nil ? OV.invented : OV.text)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(state.isRunning) // chosen before the interview starts
        .help(state.isRunning ? "Profile for this interview: \(active?.name ?? "none"). Stop the session to pick another."
              : active == nil ? "Pick the profile for this interview" : "Profile for this interview: \(active!.name). Click to switch")
    }

    static func short(_ name: String, max: Int = 18) -> String {
        name.count > max ? String(name.prefix(max - 1)) + "…" : name
    }
}
