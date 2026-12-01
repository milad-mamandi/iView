import SwiftUI

struct MockSetupView: View {
    @Environment(AppState.self) private var state
    @Local private var stage: InterviewStage = .general
    @Local private var count = 6
    @Local private var speak = true
    @Local private var hints = false

    var body: some View {
        Form {
            Section {
                if let p = state.activeProfile {
                    LabeledContent("Profile", value: p.name)
                } else {
                    Text("No active profile: questions will be generic. Set one up in Profiles & Prep.")
                        .foregroundStyle(.secondary)
                }
                Picker("Interview type", selection: $stage) {
                    ForEach(InterviewStage.allCases) { Text($0.label).tag($0) }
                }
                Stepper("Questions: \(count)", value: $count, in: 2...20)
                Toggle("Interviewer speaks questions aloud", isOn: $speak)
                Toggle("Show copilot hints while I answer", isOn: $hints)
            } footer: {
                Text("Answer out loud. When you pause for about three seconds the interviewer moves on, following up if your answer was thin. A scored report appears in Session History when it ends.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                if state.mock.active {
                    Button("End mock interview", role: .destructive) { state.mock.end() }
                } else {
                    Button("Start mock interview") {
                        state.mock.start(.init(stage: stage, questionCount: count, speak: speak, showHints: hints))
                        state.windows?.closeMock()
                    }
                    .disabled(state.isRunning)
                    if state.isRunning { Text("Stop the current session first.").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { stage = state.activeProfile?.stage ?? .general }
    }
}

struct PhoneModeView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 14) {
            Toggle("Phone Mode", isOn: Binding(get: { state.settings.phoneModeEnabled }, set: { state.setPhoneMode($0) }))
                .toggleStyle(.switch)
                .font(.headline)
            if state.settings.phoneModeEnabled, let url = state.phoneURL {
                if let qr = PhoneServer.qrCode(for: url.absoluteString) {
                    Image(nsImage: qr).interpolation(.none).resizable().frame(width: 240, height: 240)
                        .padding(10).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                Text(url.absoluteString).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Text("Scan with your phone's camera while on the same Wi-Fi. Answers stream to the phone live, and its buttons trigger Answer, Screen and Recap here, so nothing needs to be on your shared screen.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if state.settings.phoneModeEnabled {
                Text("Couldn't find this Mac's network address. Connect to Wi-Fi and toggle Phone Mode again.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Shows your answers on your phone instead of (or as well as) the overlay. The link contains a secret token and only works on your local network.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Spacer()
        }
        .padding(20)
    }
}
