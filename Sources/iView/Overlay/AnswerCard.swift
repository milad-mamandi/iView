import SwiftUI
import AppKit

/// Everything below the transcript: actions, the current answer and the input box.
struct CopilotPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ActionBar()
            if state.showReady {
                ReadyPanel()
            } else if let answer = state.copilot.current {
                AnswerCard(answer: answer)
            } else if state.isRunning, !state.copilot.readyAnswers.isEmpty {
                ReadyPanel() // before the first question: the opening small talk is ready
            } else {
                EmptyCopilot()
            }
            InputBar()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct ActionBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        let copilot = state.copilot!
        HStack(spacing: 5) {
            Button { copilot.answerNow() } label: {
                HStack(spacing: 3) {
                    if copilot.detecting { ProgressView().controlSize(.mini) } else { Image(systemName: "sparkles") }
                    Text("Answer")
                }
            }
            .chip(OV.accent)
            .help("Answer the last question (\(state.settings.hotkeys[.answer]?.display ?? ""))")
            Button("Recap") { copilot.recap() }.chip().help("Recap so far (\(state.settings.hotkeys[.recap]?.display ?? ""))")
            Button("Follow-ups") { copilot.predictFollowUps() }.chip()
                .help("Predict follow-up questions (\(state.settings.hotkeys[.followUps]?.display ?? ""))")
            Button("Ask them") { copilot.questionsToAsk() }.chip().help("Questions to ask the interviewer")
            ScreenButtons()
            Spacer(minLength: 2)
            if let note = copilot.detectionNote {
                Text(note).font(.system(size: 10)).foregroundStyle(OV.dim).transition(.opacity)
            }
            Toggle(isOn: $state.settings.autoAnswer) { Text("Auto").font(.system(size: 11)) }
                .disabled(state.isMockSession) // a mock interview keeps auto-answer off for itself
                .toggleStyle(.switch).controlSize(.mini)
                .help("Answer automatically when the interviewer asks a question")
        }
    }
}

/// Screen analysis: capture now, queue extra screenshots, or run a coding action.
struct ScreenButtons: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(ScreenTask.allCases) { t in Button(t.label) { state.analyzeScreen(t) } }
                Divider()
                Button("Add screenshot to queue (\(state.settings.hotkeys[.addScreenshot]?.display ?? ""))") {
                    Task { await state.queueScreenshot() }
                }
                if !state.queuedShots.isEmpty {
                    Button("Clear \(state.queuedShots.count) queued screenshots") { state.queuedShots = [] }
                }
            } label: {
                HStack(spacing: 3) {
                    if state.capturing { ProgressView().controlSize(.mini) } else { Image(systemName: "camera.viewfinder") }
                    Text(state.queuedShots.isEmpty ? "Screen" : "Screen +\(state.queuedShots.count)")
                }
                .font(.system(size: 11, weight: .medium))
            } primaryAction: {
                state.analyzeScreen(.analyze)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Analyze the screen (\(state.settings.hotkeys[.analyzeScreen]?.display ?? "")); click the arrow for Solve, Explain, Debug, Optimize or Hint")
        }
    }
}

private struct EmptyCopilot: View {
    @Environment(AppState.self) private var state
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let p = state.activeProfile {
                Text("Profile: \(p.name)").font(.system(size: 12, weight: .semibold))
            } else {
                Button("Set up a profile with your resume and JD →") { state.windows?.showProfiles() }
                    .buttonStyle(.link).font(.system(size: 12))
            }
            Text(state.isRunning
                 ? "Listening. When the interviewer asks something, your script appears here."
                 : "Start a session (\(state.settings.hotkeys[.startStop]?.display ?? "")) or type a question below to try it.")
                .font(.system(size: 12)).foregroundStyle(OV.dim)
            VStack(alignment: .leading, spacing: 2) {
                hint(.answer, "answer now")
                hint(.analyzeScreen, "analyze screen")
                hint(.toggleHidden, "hide / show")
                hint(.previous, "previous / next")
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func hint(_ a: HotkeyAction, _ text: String) -> some View {
        HStack(spacing: 6) {
            Text(state.settings.hotkeys[a]?.display ?? "").font(.system(size: 11, design: .monospaced)).foregroundStyle(OV.accent)
                .frame(width: 44, alignment: .leading)
            Text(text).font(.system(size: 11)).foregroundStyle(OV.dim)
        }
    }
}

struct AnswerCard: View {
    @Environment(AppState.self) private var state
    let answer: CopilotAnswer
    @Local private var position = ScrollPosition(edge: .top)
    @Local private var offset: CGFloat = 0

    var body: some View {
        let copilot = state.copilot!
        VStack(alignment: .leading, spacing: 6) {
            header(copilot)
            SayNextNudge()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !answer.instant.isEmpty {
                        InstantBlock(text: answer.instant)
                    }
                    if answer.mode == .systemDesign, ScriptParser.stages(answer.full).count > 1 {
                        StagedScript(answer: answer, stageIndex: copilot.stageIndex)
                    } else {
                        ScriptView(text: answer.full, covered: copilot.covered, next: copilot.nextPoint)
                    }
                    footer
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in offset = y }
            .onChange(of: state.scrollNudge) {
                position.scrollTo(y: max(0, offset + CGFloat(state.scrollDirection) * 140))
            }
            .onChange(of: answer.id) { position.scrollTo(edge: .top) }
            RefineChips(answer: answer)
        }
    }

    private func header(_ copilot: Copilot) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(answer.mode.label.uppercased())
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Capsule().fill(OV.accent.opacity(0.25)))
                .foregroundStyle(OV.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(answer.question)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(3)
                    .textSelection(.enabled)
                if let model = answer.model {
                    Text("\(ModelMenu.short(model))\(answer.tier.map { " · \($0.label.lowercased())" } ?? "")")
                        .font(.system(size: 9)).foregroundStyle(OV.dim)
                        .help("The model that wrote this answer, picked for the question type (Settings → Models)")
                }
            }
            Spacer(minLength: 4)
            if answer.isActive { ProgressView().controlSize(.mini) }
            HStack(spacing: 2) {
                Button { copilot.navigate(-1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain).disabled((copilot.currentIndex ?? 0) == 0)
                Text("\((copilot.currentIndex ?? 0) + 1)/\(copilot.answers.count)")
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(OV.dim)
                Button { copilot.navigate(1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.plain).disabled((copilot.currentIndex ?? 0) >= copilot.answers.count - 1)
            }
            .font(.system(size: 11))
        }
    }

    @ViewBuilder private var footer: some View {
        if answer.status == .failed, let error = answer.error {
            Text(error).font(.system(size: 11)).foregroundStyle(OV.danger).textSelection(.enabled)
        }
        if answer.status == .thinking && answer.full.isEmpty && answer.instant.isEmpty {
            Text("Thinking…").font(.system(size: 12)).foregroundStyle(OV.dim)
        }
        if let v = answer.verification {
            Text(v).font(.system(size: 11))
                .foregroundStyle(v.hasPrefix("✓") ? OV.you : OV.invented)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))
        }
    }
}

private struct InstantBlock: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("SAY FIRST").font(.system(size: 9, weight: .bold)).foregroundStyle(OV.accent)
            MarkedTextView(text: text, size: 13.5)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(OV.accent.opacity(0.12)))
    }
}

/// The full script as points: said points dim, the next point is highlighted.
struct ScriptView: View {
    let text: String
    var covered: Set<Int> = []
    var next: Int?

    var body: some View {
        let points = ScriptParser.points(text)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(points) { p in
                switch p.kind {
                case .header:
                    Text(MarkedText.plain(p.text)).font(.system(size: 12, weight: .bold)).foregroundStyle(OV.accent)
                        .padding(.top, 2)
                case .code:
                    CodeBlock(code: p.text)
                case .text:
                    HStack(alignment: .top, spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(p.id == next ? OV.accent : Color.clear)
                            .frame(width: 3)
                        MarkedTextView(text: p.text, size: 13.5)
                            .opacity(covered.contains(p.id) ? 0.38 : 1)
                    }
                }
            }
        }
    }
}

struct CodeBlock: View {
    let code: String
    var body: some View {
        let lines = code.components(separatedBy: "\n")
        let body = lines.dropFirst().filter { !$0.hasPrefix("```") }.joined(separator: "\n")
        VStack(alignment: .trailing, spacing: 0) {
            ScrollView(.horizontal) {
                Text(body)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(red: 0.86, green: 0.9, blue: 0.98))
                    .textSelection(.enabled)
                    .padding(8)
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(body, forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(OV.dim).padding(4)
                .help("Copy code")
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.35)))
    }
}

private struct StagedScript: View {
    @Environment(AppState.self) private var state
    let answer: CopilotAnswer
    let stageIndex: Int

    var body: some View {
        let stages = ScriptParser.stages(answer.full)
        let i = min(stageIndex, stages.count - 1)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                ForEach(Array(stages.enumerated()), id: \.offset) { idx, s in
                    Button { state.copilot.setStage(idx) } label: {
                        Text("\(idx + 1)").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 16)
                    }
                    .buttonStyle(.plain)
                    .background(RoundedRectangle(cornerRadius: 4).fill(idx == i ? OV.accent.opacity(0.5) : Color.white.opacity(0.08)))
                    .help(s.title)
                }
                Text(stages[i].title).font(.system(size: 12, weight: .bold)).foregroundStyle(OV.accent).padding(.leading, 4)
            }
            ScriptView(text: stages[i].body, covered: state.copilot.covered, next: state.copilot.nextPoint)
            Text("\(state.settings.hotkeys[.previous]?.display ?? "") / \(state.settings.hotkeys[.next]?.display ?? "") to move between stages")
                .font(.system(size: 10)).foregroundStyle(OV.dim)
        }
    }
}

private struct RefineChips: View {
    @Environment(AppState.self) private var state
    let answer: CopilotAnswer

    var body: some View {
        if answer.status == .done && answer.kind == .screen {
            HStack(spacing: 4) {
                ForEach([ScreenTask.explain, .debug, .optimize, .hint]) { t in
                    Button(t.label) { state.analyzeScreen(t) }.chip(OV.accent)
                }
                Spacer()
            }
        }
        if answer.status == .done && answer.kind == .answer {
            HStack(spacing: 4) {
                ForEach(["Shorter", "More detail", "Add an example", "Simpler", "More technical", "Add metrics"], id: \.self) { r in
                    Button(r) { state.copilot.refine(r.lowercased()) }.chip()
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MarkedText.plain(answer.full), forType: .string)
                } label: { Image(systemName: "doc.on.doc") }.chip().help("Copy answer")
            }
        }
    }
}

private struct InputBar: View {
    @Environment(AppState.self) private var state
    @Local private var text = ""
    @Local private var refineMode = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Picker("", selection: $refineMode) {
                Text("Ask").tag(false)
                Text("Refine").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 104)
            .disabled(state.copilot.current == nil && !refineMode)
            TextField(refineMode ? "How should the answer change?" : "Type a question…", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                .focused($focused)
                .onSubmit(submit)
        }
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        if refineMode, state.copilot.current != nil { state.copilot.refine(t) } else { state.copilot.ask(t) }
        text = ""
    }
}

/// "Say this next": when you pause mid-answer without covering anything new, the next point appears here.
private struct SayNextNudge: View {
    @Environment(AppState.self) private var state

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            if let text = state.copilot.sayNext(at: context.date) {
                HStack(alignment: .top, spacing: 6) {
                    Text("SAY NEXT").font(.system(size: 9, weight: .bold)).foregroundStyle(OV.accent)
                    Text(text).font(.system(size: 13, weight: .medium)).lineLimit(2)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(OV.accent.opacity(0.18)))
            }
        }
    }
}

/// Prepared answers for the current phase of the interview (or any phase you pick), including
/// your place, local time and today's weather for small talk.
struct ReadyPanel: View {
    @Environment(AppState.self) private var state
    @Local private var pinned: InterviewPhase?

    var body: some View {
        let copilot = state.copilot!
        let all = copilot.readyAnswers
        let auto = InterviewPhase.current(lastMode: copilot.answers.last { $0.kind == .answer }?.mode,
                                          elapsed: state.sessionStart.map { Date().timeIntervalSince($0) } ?? 0)
        let phase = pinned ?? auto
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("READY").font(.system(size: 9, weight: .bold)).foregroundStyle(OV.accent)
                ForEach(InterviewPhase.allCases) { p in
                    let count = all.filter { $0.phase == p }.count
                    Button(p.label) { pinned = (pinned == p ? nil : p) }
                        .chip(p == phase ? OV.accent : OV.dim)
                        .disabled(count == 0)
                        .help(p == auto ? "Current phase (follows the conversation)" : "\(count) ready answers")
                }
                Spacer()
                Button { state.showReady = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(OV.dim)
                    .help("Close (\(state.settings.hotkeys[.readyAnswers]?.display ?? ""))")
            }
            if all.isEmpty {
                Text("No ready answers yet. Open Profiles & Prep → Ready answers and click Generate, and add your city for small talk.")
                    .font(.system(size: 12)).foregroundStyle(OV.dim)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(all.filter { $0.phase == phase }) { r in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.prompt).font(.system(size: 10, weight: .semibold)).foregroundStyle(OV.dim)
                                MarkedTextView(text: r.answer, size: 13)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
