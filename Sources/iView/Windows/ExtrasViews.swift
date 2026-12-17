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
                    .disabled(state.isRunning || state.stopping)
                    if state.isRunning {
                        Text("Stop the current session first.").font(.caption).foregroundStyle(.secondary)
                    } else if state.stopping {
                        Text("Wait for the previous session to finish stopping.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { stage = state.activeProfile?.stage ?? .general }
    }
}
