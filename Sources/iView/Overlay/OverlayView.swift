import SwiftUI

struct OverlayView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ZStack {
            HUDBackground()
            VStack(alignment: .leading, spacing: 8) {
                OverlayToolbar()
                if let notice = state.notice { NoticeBanner(notice: notice) }
                TranscriptStrip()
                Divider().overlay(Color.white.opacity(0.12))
                OverlayContent()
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
    var body: some View {
        Label("Hidden from share", systemImage: "eye.slash.circle")
            .labelStyle(.iconOnly)
            .font(.system(size: 13))
            .foregroundStyle(OV.you)
            .help("This window is excluded from screen sharing and recordings")
    }
}

/// Placeholder body; the live copilot replaces this in later milestones.
struct OverlayContent: View {
    @Environment(AppState.self) private var state
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(state.isRunning ? "Listening…" : "Ready")
                .font(.system(size: 15, weight: .semibold))
            Text("Press \(state.settings.hotkeys[.startStop]?.display ?? "⇧⌘↩") to start a session.")
                .font(.system(size: 12)).foregroundStyle(OV.dim)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
