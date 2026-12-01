import SwiftUI

struct OverlayView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ZStack {
            HUDBackground()
            VStack(alignment: .leading, spacing: 8) {
                OverlayToolbar()
                if let notice = state.notice { NoticeBanner(notice: notice) }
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
            .help("Interview language")

            Spacer(minLength: 4)

            StealthBadge()

            Button { state.windows?.showProfiles() } label: { Image(systemName: "person.text.rectangle") }
                .chip().help("Profiles & Prep")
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
