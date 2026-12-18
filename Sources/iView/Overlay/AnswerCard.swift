import SwiftUI
import AppKit

private final class ScrollOffsetBox { var y: CGFloat = 0 }

private struct OverlayScrollNudge: ViewModifier {
    @Environment(AppState.self) private var state
    var scrollToID: Int? = nil
    var resetKeys: [AnyHashable] = []
    @Local private var position = ScrollPosition(edge: .top)
    @Local private var scrollBox = ScrollOffsetBox()

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in scrollBox.y = y }
            .onChange(of: state.scrollNudge) {
                withAnimation(.easeOut(duration: 0.15)) {
                    position.scrollTo(y: max(0, scrollBox.y + CGFloat(state.scrollDirection) * 140))
                }
            }
            .onChange(of: scrollToID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    position.scrollTo(id: id)
                }
            }
            .onChange(of: resetKeys) {
                position.scrollTo(edge: .top)
            }
    }
}

private extension View {
    func overlayScrollNudge(scrollToID: Int? = nil, resetWhen keys: [AnyHashable] = []) -> some View {
        modifier(OverlayScrollNudge(scrollToID: scrollToID, resetKeys: keys))
    }
}

/// Everything below the transcript: actions, the current answer and the input box.
struct CopilotPanel: View {
    var compact = false
    var focusMode = false
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !focusMode {
                ActionBar()
                ViewThatFits(in: .horizontal) {
                    tabsRow(compactProject: false)
                    tabsRow(compactProject: true)
                }
            }
            Group {
                switch state.overlayPage {
                case .facts:
                    ReadyPanel()
                case .introduction:
                    IntroductionPanel()
                case .answer:
                    if let answer = state.copilot.current {
                        AnswerCard(answer: answer, compact: compact, focusMode: focusMode)
                    } else {
                        EmptyCopilot()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if !focusMode {
                InputBar()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    private func tabsRow(compactProject: Bool) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                pageButton("Local facts", .facts, tip: "Local facts and ready answers")
                pageButton("Introduction", .introduction, tip: "Prepared self-introduction and walkthrough")
                answerPageButton
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(OV.well))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(OV.hairline))
            .animation(.easeOut(duration: 0.15), value: state.overlayPage)
            Spacer(minLength: 4)
            ProjectContextButton(compact: compactProject)
        }
    }

    private func pageButton(_ title: String, _ page: AppState.OverlayPage, tip: String) -> some View {
        Button(title) { state.overlayPage = page }
            .segmentTab(selected: state.overlayPage == page)
            .fixedSize()
            .tip(tip)
    }

    private var answerPageButton: some View {
        let count = state.copilot.answers.count
        let active = state.copilot.current?.isActive == true
        return Button { state.overlayPage = .answer } label: {
            HStack(spacing: 5) {
                if active {
                    Circle().fill(OV.accent).frame(width: 5.5, height: 5.5)
                }
                Text("Answer")
                if state.overlayPage != .answer && count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(OV.dim)
                }
            }
        }
        .segmentTab(selected: state.overlayPage == .answer)
        .fixedSize()
        .tip("Current question and answer script")
    }

}

private struct ActionBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        let copilot = state.copilot!
        HStack(spacing: 6) {
            Button { copilot.answerNow() } label: {
                HStack(spacing: 4) {
                    if copilot.detecting { ProgressView().controlSize(.mini) } else { Image(systemName: "sparkles") }
                    Text("Answer now")
                }
            }
            .chip(OV.accent, prominent: true)
            .fixedSize()
            .tip(state.settings.hotkeyLabel("Answer the last question", for: .answer))

            // Secondary actions: inline when there's room, otherwise folded into a menu.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Button("Recap") { copilot.recap() }.chip().fixedSize()
                        .tip(state.settings.hotkeyLabel("Recap so far", for: .recap))
                    Button("Follow-ups") { copilot.predictFollowUps() }.chip().fixedSize()
                        .tip(state.settings.hotkeyLabel("Predict follow-up questions", for: .followUps))
                    Button("Ask them") { copilot.questionsToAsk() }.chip().fixedSize().tip("Questions to ask the interviewer")
                    ScreenButtons()
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    ScreenButtons()
                    Menu {
                        Button("Recap So Far") { copilot.recap() }
                        Button("Predict Follow-ups") { copilot.predictFollowUps() }
                        Button("Questions to Ask Them") { copilot.questionsToAsk() }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .chipMenu()
                    .tip("Recap, follow-ups and questions to ask")
                    Spacer(minLength: 0)
                }
            }

            if let note = copilot.detectionNote {
                Text(note).font(.system(size: 10)).foregroundStyle(OV.dim).lineLimit(1).transition(.opacity)
            }
            Toggle(isOn: Binding(
                get: { state.isMockSession ? false : state.settings.autoAnswer },
                set: { if !state.isMockSession { state.settings.autoAnswer = $0 } }
            )) {
                Text("Auto").font(.system(size: 11, weight: .medium)).foregroundStyle(OV.dim)
            }
            .disabled(state.isMockSession) // a mock interview keeps auto-answer off for itself
            .toggleStyle(.switch).controlSize(.mini)
            .fixedSize()
            .tip("Answer automatically when the interviewer asks a question")
        }
    }
}

/// Attach a local project folder as context for project walkthrough interviews.
private struct ProjectContextButton: View {
    var compact = false
    @Environment(AppState.self) private var state

    var body: some View {
        if state.projectLoading {
            Button {} label: {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    if !compact { Text("Indexing…") }
                }
            }
            .chip()
            .disabled(true)
            .fixedSize()
        } else if state.projects.isEmpty {
            Button { state.pickProjectFolder() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder.badge.plus")
                    if !compact { Text("Project") }
                }
            }
            .chip()
            .fixedSize()
            .accessibilityLabel("Add project context")
            .tip("Add a local project folder as context for walkthrough interviews")
        } else {
            let first = state.projects[0]
            let maxName = compact ? 8 : 14
            let label = state.projects.count == 1
                ? ModelName.truncate(first.name, max: maxName)
                : "\(ModelName.truncate(first.name, max: compact ? 6 : 10)) +\(state.projects.count - 1)"
            Menu {
                ForEach(state.projects) { p in
                    Section("\(p.name) · \(p.files.count) files · \(p.formattedSize)") {
                        Button("Walk through \(p.name)") { state.walkThroughProject(p) }
                        Button("Copy MCP Prep Prompt") { state.copyProjectPrepPrompt(p) }
                        Button("Reload from Disk") { state.reloadProject(p.id) }
                        Button("Remove \(p.name)", role: .destructive) { state.removeProject(p.id) }
                    }
                }
                Divider()
                Button("Add Project Folder…") { state.pickProjectFolder() }
                Button("Manage Projects…") { state.windows?.showProjects() }
                if state.projects.count > 1 {
                    Button("Clear All Projects", role: .destructive) { state.clearProjects() }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder.fill")
                    Text(label)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(OV.dim)
                }
            }
            .chipMenu(OV.sourced)
            .accessibilityLabel("Project context: \(state.projects.map(\.name).joined(separator: ", "))")
            .tip("Active project context for walkthrough interviews")
        }
    }
}

/// Screen analysis: capture full screen, select a partial area, queue extra screenshots, or run a coding/design action.
struct ScreenButtons: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 2) {
            Button {
                state.analyzeScreen(.analyze, captureMode: .full)
            } label: {
                HStack(spacing: 4) {
                    if state.capturing { ProgressView().controlSize(.mini) } else { Image(systemName: "camera.viewfinder") }
                    Text(state.queuedShots.isEmpty ? "Screen" : "Screen +\(state.queuedShots.count)")
                }
            }
            .chip()
            .fixedSize()
            .tip(state.settings.hotkeyLabel("Analyze full screen", for: .analyzeScreen))

            Button {
                state.analyzeScreen(.analyze, captureMode: .region)
            } label: {
                Image(systemName: "rectangle.dashed")
            }
            .iconButton()
            .disabled(state.capturing)
            .accessibilityLabel("Select area to analyze")
            .tip(state.settings.hotkeyLabel("Select area to analyze", for: .analyzeRegion))

            Menu {
                Button(state.settings.hotkeyLabel("Analyze Full Screen", for: .analyzeScreen)) {
                    state.analyzeScreen(.analyze, captureMode: .full)
                }
                Button(state.settings.hotkeyLabel("Analyze Selected Area", for: .analyzeRegion)) {
                    state.analyzeScreen(.analyze, captureMode: .region)
                }
                if state.lastCaptureRegion != nil {
                    Button(state.settings.hotkeyLabel("Re-capture Last Area", for: .recaptureRegion)) {
                        state.analyzeScreen(.analyze, captureMode: .lastRegion)
                    }
                }
                if !state.queuedShots.isEmpty {
                    Button(state.settings.hotkeyLabel("Analyze Queue Only (\(state.queuedShots.count))", for: .analyzeQueue)) {
                        state.analyzeScreen(.analyze, captureMode: .queueOnly)
                    }
                    Button("Clear \(state.queuedShots.count) Queued Screenshots") {
                        state.clearQueuedShots()
                    }
                }
                Divider()
                ForEach(ScreenTask.allCases) { t in
                    let title = t == .design ? state.settings.hotkeyLabel(t.label, for: .analyzeDesign) : t.label
                    Button(title) { state.analyzeScreen(t, captureMode: .full) }
                }
                Menu("Select Area For…") {
                    ForEach(ScreenTask.allCases) { t in
                        Button(t.label) { state.analyzeScreen(t, captureMode: .region) }
                    }
                }
                Divider()
                Button(state.settings.hotkeyLabel("Queue Full Screen", for: .addScreenshot)) {
                    Task { await state.queueScreenshot(region: false) }
                }
                Button(state.settings.hotkeyLabel("Queue Selected Area", for: .addRegionScreenshot)) {
                    Task { await state.queueScreenshot(region: true) }
                }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .chipMenu()
            .accessibilityLabel("Screen actions")
            .tip("Partial area capture, coding/design tasks, and screenshot queue")
        }
    }
}

/// Before the first answer: what to do next and the shortcuts worth knowing.
private struct EmptyCopilot: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(state.isRunning ? "Listening" : "Ready when you are")
                    .font(.system(size: 15, weight: .semibold))
                Text(state.isRunning
                     ? "When the interviewer asks something, your script appears here."
                     : "Start a session, or type a question below to try it out.")
                    .font(.system(size: 12)).foregroundStyle(OV.dim)
            }
            if state.activeProfile == nil {
                Button { state.windows?.showProfiles() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "person.crop.rectangle.badge.plus")
                            .font(.system(size: 18)).foregroundStyle(OV.invented)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Add your resume and the job").font(.system(size: 12, weight: .semibold))
                            Text("Answers are tailored to your experience and the role.")
                                .font(.system(size: 11)).foregroundStyle(OV.dim)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(OV.dim)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: OV.cardRadius, style: .continuous).fill(OV.invented.opacity(0.1)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow { hint(.startStop, "start / stop"); hint(.answer, "answer now") }
                GridRow { hint(.analyzeScreen, "analyze screen"); hint(.toggleHidden, "hide / show") }
                GridRow { hint(.previous, "previous answer"); hint(.next, "next answer") }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func hint(_ a: HotkeyAction, _ text: String) -> some View {
        KeyCaps(display: state.settings.hotkeyDisplay(a), size: 10)
            .gridColumnAlignment(.trailing)
        Text(text).font(.system(size: 11.5)).foregroundStyle(OV.dim)
    }
}

struct AnswerCard: View {
    @Environment(AppState.self) private var state
    let answer: CopilotAnswer
    var compact = false
    var focusMode = false
    @Local private var targetPointID: Int? = nil

    var body: some View {
        let copilot = state.copilot!
        let fontSize = CGFloat(state.settings.scriptFontSize)
        let selectable = !state.isRunning
        VStack(alignment: .leading, spacing: 8) {
            header(copilot, selectable: selectable)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !answer.instant.isEmpty {
                        InstantBlock(text: answer.instant, size: fontSize + 0.5, selectable: selectable)
                    }
                    let stages = answer.supportsStages ? ScriptParser.stages(answer.full) : []
                    if stages.count > 1 {
                        StagedScript(stages: stages, stageIndex: copilot.stageIndex, size: fontSize, selectable: selectable)
                    } else {
                        ScriptView(text: answer.full, size: fontSize, selectable: selectable,
                                   tracking: copilot.teleprompterState, next: copilot.nextPoint)
                    }
                    footer(selectable: selectable)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
            }
            .scrollIndicators(.automatic)
            .frame(minHeight: 90) // never squeezed out by the bars around it
            .overlayScrollNudge(scrollToID: targetPointID, resetWhen: [AnyHashable(answer.id), AnyHashable(copilot.stageIndex)])
            .onChange(of: copilot.nextPoint) { old, next in
                guard let old, let next, next > old, copilot.covered.contains(old) else { return }
                targetPointID = next
            }
            SayNextNudge()
            if !focusMode && (!compact || answer.kind != .answer) { RefineChips(answer: answer) }
        }
    }

    private func header(_ copilot: Copilot, selectable: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    let pillColor = answer.kind == .coach ? OV.you : OV.accent
                    Text(answer.kind == .coach ? "COACH" : answer.mode.label.uppercased())
                        .overlayEyebrow(pillColor)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(pillColor.opacity(0.18)))
                    if let model = answer.model {
                        Text("\(ModelName.short(model))\(answer.tier.map { " · \($0.label.lowercased())" } ?? "")")
                            .font(.system(size: 10)).foregroundStyle(OV.dim)
                            .tip("The model that wrote this answer, picked for the question type (Settings → Models)")
                    }
                    if answer.isActive {
                        ProgressView().controlSize(.mini)
                        Button { copilot.stopStreaming() } label: { Image(systemName: "stop.fill").font(.system(size: 9.5, weight: .bold)) }
                            .iconButton(OV.danger)
                            .accessibilityLabel("Stop generating")
                            .tip("Stop generating this answer")
                    }
                }
                Text(answer.question)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(3)
                    .textSelectionIf(selectable)
            }
            Spacer(minLength: 4)
            if compact && answer.canCopy {
                Menu {
                    if answer.canRefine {
                        let opts = RefineChips.options(for: answer.mode, kind: answer.kind)
                        ForEach(opts.quick + opts.more, id: \.self) { instruction in
                            Button(instruction) { copilot.refine(instruction.lowercased()) }
                        }
                        Divider()
                    }
                    Button("Copy Answer") { CopyIconButton.copy(MarkedText.plain(answer.full)) }
                } label: { Image(systemName: "ellipsis") }
                .chipMenu().accessibilityLabel("Answer actions").tip("Refine or copy answer")
            }
            if let index = copilot.currentIndex, index < copilot.answers.count - 1 {
                Button("Latest") { copilot.showLatestAnswer() }.chip(OV.accent)
                    .accessibilityLabel("Read the latest answer")
            }
            if copilot.answers.count > 1 {
                HStack(spacing: 0) {
                    Button { copilot.navigateAnswer(-1) } label: { Image(systemName: "chevron.left") }
                        .iconButton().disabled((copilot.currentIndex ?? 0) == 0)
                        .accessibilityLabel("Previous answer")
                        .tip(state.settings.hotkeyLabel("Previous answer", for: .previous))
                    Text("\((copilot.currentIndex ?? 0) + 1) of \(copilot.answers.count)")
                        .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(OV.dim)
                        .fixedSize()
                    Button { copilot.navigateAnswer(1) } label: { Image(systemName: "chevron.right") }
                        .iconButton().disabled((copilot.currentIndex ?? 0) >= copilot.answers.count - 1)
                        .accessibilityLabel("Next answer")
                        .tip(state.settings.hotkeyLabel("Next answer", for: .next))
                }
            }
        }
    }

    @ViewBuilder private func footer(selectable: Bool) -> some View {
        if answer.status == .failed, let error = answer.error {
            Label { Text(error).textSelectionIf(selectable) } icon: { Image(systemName: "xmark.octagon.fill") }
                .font(.system(size: 11.5)).foregroundStyle(OV.danger)
        }
        if answer.status == .thinking && answer.full.isEmpty && answer.instant.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Thinking…").font(.system(size: 12)).foregroundStyle(OV.dim)
            }
        }
        if let v = answer.verification {
            let ok = v.hasPrefix("✓")
            Text(v).font(.system(size: 11.5))
                .foregroundStyle(ok ? OV.you : OV.invented)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill((ok ? OV.you : OV.invented).opacity(0.1)))
        }
    }
}

struct TeleprompterState {
    var dimmed: Set<Int>
    var readThrough: [Int: Int]
    var phrase: SpokenPhrase?

    func isDimmed(_ id: Int) -> Bool { dimmed.contains(id) }
    func spokenWords(for id: Int) -> Range<Int>? { isDimmed(id) ? nil : (phrase?.point == id ? phrase?.words : nil) }
    func readUpTo(for id: Int) -> Int? { isDimmed(id) ? nil : readThrough[id] }
}

private extension Copilot {
    var teleprompterState: TeleprompterState {
        TeleprompterState(dimmed: dimmed, readThrough: readThrough, phrase: spokenPhrase)
    }
}

private extension AppState {
    var referenceTeleprompterState: TeleprompterState {
        TeleprompterState(dimmed: referenceDimmed, readThrough: referenceReadThrough, phrase: referencePhrase)
    }
}

private struct InstantBlock: View {
    @Environment(AppState.self) private var state
    let text: String
    var size: CGFloat = 14
    var selectable: Bool = true
    var body: some View {
        let teleprompter = state.copilot.teleprompterState
        let isDimmed = teleprompter.isDimmed(ScriptPoint.openerID)
        VStack(alignment: .leading, spacing: 4) {
            Text("OPTIONAL OPENER").overlayEyebrow()
            MarkedTextView(text: text, size: size, selectable: selectable,
                           spokenWords: teleprompter.spokenWords(for: ScriptPoint.openerID),
                           readUpTo: teleprompter.readUpTo(for: ScriptPoint.openerID))
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: OV.cardRadius, style: .continuous).fill(Color.white.opacity(0.04)))
        .teleprompterDimmed(isDimmed)
    }
}

private extension View {
    func teleprompterDimmed(_ covered: Bool) -> some View {
        opacity(covered ? 0.38 : 1).animation(.easeOut(duration: 0.2), value: covered)
    }
}

/// One script point or paragraph with an active-next capsule indicator and spoken-word dimming.
private struct TeleprompterRow: View {
    let text: String
    var size: CGFloat = 13.5
    var lineSpacing: CGFloat = 2.5
    var selectable: Bool = true
    var isNext: Bool
    var isDimmed: Bool
    var spokenWords: Range<Int>?
    var readUpTo: Int? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Capsule()
                .fill(isNext ? OV.accent : Color.white.opacity(0.12))
                .frame(width: 3)
            MarkedTextView(text: text, size: size, selectable: selectable,
                           spokenWords: isDimmed ? nil : spokenWords,
                           readUpTo: isDimmed ? nil : readUpTo)
                .lineSpacing(lineSpacing)
                .teleprompterDimmed(isDimmed)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The full script as points: said points dim, the next point is highlighted.
struct ScriptView: View {
    let text: String
    var size: CGFloat = 13.5
    var selectable: Bool = true
    var tracking = TeleprompterState(dimmed: [], readThrough: [:], phrase: nil)
    var next: Int?

    var body: some View {
        let points = ScriptParser.points(text)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(points) { p in
                switch p.kind {
                case .header:
                    Text(MarkedText.plain(p.text).uppercased()).overlayEyebrow()
                        .padding(.top, 4)
                case .code:
                    CodeBlock(code: p.text, selectable: selectable)
                case .text:
                    TeleprompterRow(
                        text: p.text,
                        size: size,
                        selectable: selectable,
                        isNext: p.id == next,
                        isDimmed: tracking.isDimmed(p.id),
                        spokenWords: tracking.spokenWords(for: p.id),
                        readUpTo: tracking.readUpTo(for: p.id)
                    )
                    .id(p.id)
                }
            }
        }
        .scrollTargetLayout()
    }
}

struct CopyIconButton: View {
    let text: String
    let tip: String
    @Local private var copied = false
    @Local private var resetTask: Task<Void, Never>?

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    var body: some View {
        Button {
            Self.copy(text)
            copied = true
            resetTask?.cancel()
            resetTask = Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
        .iconButton(copied ? OV.you : OV.dim)
        .onDisappear { resetTask?.cancel() }
        .accessibilityLabel(copied ? "Copied" : tip)
        .tip(copied ? "Copied" : tip)
    }
}

struct CodeBlock: View {
    let code: String
    var selectable: Bool = true

    var body: some View {
        let lines = code.components(separatedBy: "\n")
        let lang = lines.first.map {
            $0.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
        } ?? ""
        let body = lines.dropFirst().filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }.joined(separator: "\n")
        if ["diagram", "arch", "architecture"].contains(lang), let diagram = ArchDiagram.parse(body) {
            DiagramBlock(diagram: diagram, selectable: selectable)
        } else if lang == "prompt" || lang == "codex" {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(OV.accent)
                    Text("PROMPT")
                        .font(.system(size: 9, weight: .bold))
                        .kerning(0.6)
                        .foregroundStyle(OV.accent)
                    Spacer()
                    CopyIconButton(text: body, tip: "Copy prompt")
                }
                Text(body)
                    .font(.system(size: 12.5))
                    .foregroundStyle(OV.text)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelectionIf(selectable)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(OV.accent.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(OV.accent.opacity(0.28)))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    if !lang.isEmpty {
                        Text(lang.uppercased())
                            .font(.system(size: 9, weight: .bold))
                            .kerning(0.6)
                            .foregroundStyle(OV.dim)
                    }
                    Spacer()
                    CopyIconButton(text: body, tip: "Copy code")
                }
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 2)
                ScrollView(.horizontal) {
                    Text(body)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Color(red: 0.86, green: 0.9, blue: 0.98))
                        .textSelectionIf(selectable)
                        .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 2)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(OV.hairline))
        }
    }
}

private struct StagedScript: View {
    @Environment(AppState.self) private var state
    let stages: [(title: String, body: String)]
    let stageIndex: Int
    var size: CGFloat = 13.5
    var selectable: Bool = true

    var body: some View {
        let i = min(stageIndex, stages.count - 1)
        let diagramStage = stages.firstIndex { $0.body.contains("```diagram") || $0.body.contains("```arch") }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(Array(stages.enumerated()), id: \.offset) { idx, s in
                    Button { state.copilot.setStage(idx) } label: {
                        Text("\(idx + 1)").font(.system(size: 10.5, weight: .bold)).frame(width: 25, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(idx == i ? Color.black.opacity(0.8) : OV.text)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(idx == i ? OV.accent : Color.white.opacity(0.08)))
                    .accessibilityLabel("Stage \(idx + 1): \(s.title)")
                    .tip(s.title)
                }
                Text(stages[i].title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(OV.accent)
                    .lineLimit(1)
                    .padding(.leading, 4)
                Spacer(minLength: 4)
                if let diagramStage, diagramStage != i {
                    Button("Diagram") { state.copilot.setStage(diagramStage) }
                        .chip(OV.accent)
                        .tip("Jump to architecture diagram")
                }
            }
            ScriptView(text: stages[i].body, size: size, selectable: selectable,
                       tracking: state.copilot.teleprompterState, next: state.copilot.nextPoint)
            let navHint = [HotkeyAction.previous, .next].map(state.settings.hotkeyDisplay).filter { !$0.isEmpty }.joined(separator: " / ")
            if !navHint.isEmpty {
                Text("\(navHint) to move between stages")
                    .font(.system(size: 10)).foregroundStyle(OV.dim)
            }
        }
    }
}

private struct RefineChips: View {
    @Environment(AppState.self) private var state
    let answer: CopilotAnswer

    static func options(for mode: InterviewMode, kind: CopilotAnswer.Kind) -> (quick: [String], more: [String]) {
        if kind == .coach {
            return (["Give prompt", "Next step", "Shorter"],
                    ["More detail", "Checklist", "What to say"])
        }
        switch mode {
        case .systemDesign:
            return (["Update diagram", "Deeper dive", "Failure modes", "Shorter"],
                    ["Add estimates", "Trade-offs", "Multi-region", "Simpler"])
        case .coding, .debugging:
            return (["Optimize", "Dry run", "Edge cases", "Simpler"],
                    ["Shorter", "More detail", "Line by line"])
        case .aiCoding:
            return (["Next prompt", "Parallel move", "Diff checks", "Shorter"],
                    ["Simpler prompt", "Add tests", "Explain aloud", "Switch to code"])
        default:
            if kind == .screen {
                return (["Optimize", "Update diagram", "Shorter", "More detail"],
                        ["Dry run", "Edge cases", "Simpler", "Failure modes"])
            }
            return (["Shorter", "More detail", "Add an example"],
                    ["Simpler", "More technical", "Add metrics"])
        }
    }

    private var screenTasks: [ScreenTask] {
        switch answer.mode {
        case .systemDesign: [.design, .explain, .hint]
        case .aiCoding: [.prompt, .debug, .explain, .hint]
        default: [.prompt, .explain, .debug, .optimize, .design, .hint]
        }
    }

    var body: some View {
        if answer.status == .done && answer.kind == .screen {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(screenTasks) { t in
                        Button(t.label) {
                            state.analyzeScreen(t, captureMode: answer.screenWasRegion ? .lastRegion : .full)
                        }.chip(OV.accent)
                    }
                }
            }
        }
        if answer.canCopy {
            let opts = Self.options(for: answer.mode, kind: answer.kind)
            HStack(spacing: 6) {
                if answer.canRefine {
                    ForEach(opts.quick, id: \.self) { r in
                        Button(r) { state.copilot.refine(r.lowercased()) }.chip()
                    }
                    Menu {
                        ForEach(opts.more, id: \.self) { r in Button(r) { state.copilot.refine(r.lowercased()) } }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .chipMenu()
                    .tip("More ways to rework this answer")
                }
                Spacer()
                CopyIconButton(text: MarkedText.plain(answer.full), tip: "Copy answer")
            }
        }
    }
}

/// One field for typed interview questions, refinements, private coaching and session steering.
private struct InputBar: View {
    private enum Mode: String, CaseIterable {
        case ask = "Ask", refine = "Refine", coach = "Coach", steer = "Steer"

        var placeholder: String {
            switch self {
            case .ask: "Type an interview question…"
            case .refine: "How should the answer change?"
            case .coach: "What do you need help with?"
            case .steer: "Instruction for this session…"
            }
        }
    }

    @Environment(AppState.self) private var state
    @Local private var text = ""
    @Local private var mode = Mode.ask
    @FocusState private var focused: Bool

    var body: some View {
        let canRefine = state.copilot.current?.canRefine == true
        let selected = mode == .refine && !canRefine ? Mode.ask : mode
        let canSubmit = !text.trimmingCharacters(in: .whitespaces).isEmpty
            || (selected == .steer && !state.copilot.sessionDirective.isEmpty)
        VStack(alignment: .leading, spacing: 4) {
            if !state.copilot.sessionDirective.isEmpty {
                HStack(spacing: 5) {
                    Button {
                        mode = .steer
                        text = state.copilot.sessionDirective
                        focused = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "pin.fill")
                            Text(state.copilot.sessionDirective).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit session directive")
                    Spacer(minLength: 4)
                    Button { state.copilot.setSessionDirective("") } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear session directive")
                }
                .font(.system(size: 11)).foregroundStyle(OV.accent)
                .padding(.horizontal, 8)
                .tip("Session directive: " + state.copilot.sessionDirective)
            }
            HStack(spacing: 6) {
                Menu {
                    ForEach(Mode.allCases, id: \.self) { item in
                        Button(item.rawValue) {
                            mode = item
                            if item == .steer { text = state.copilot.sessionDirective }
                        }
                        .disabled(item == .refine && !canRefine)
                    }
                } label: {
                    Text(selected.rawValue)
                        .font(.system(size: 11, weight: .semibold))
                }
                .chipMenu()
                .accessibilityLabel("Input mode: " + selected.rawValue)
                TextField(selected.placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .font(.system(size: 12.5))
                    .focused($focused)
                    .onSubmit(submit)
                    .onExitCommand {
                        focused = false
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 17))
                        .foregroundStyle(canSubmit ? OV.accent : OV.dim.opacity(0.6))
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                .accessibilityLabel(selected.rawValue)
            }
            .padding(.leading, 6).padding(.trailing, 5)
            .frame(height: 32)
            .background(Capsule(style: .continuous).fill(OV.well))
            .overlay(Capsule(style: .continuous).strokeBorder(focused ? OV.accent.opacity(0.5) : OV.hairline))
        }
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespaces)
        let clearingSteer = mode == .steer && t.isEmpty && !state.copilot.sessionDirective.isEmpty
        guard !t.isEmpty || clearingSteer else { return }
        if mode != .steer { state.overlayPage = .answer }
        switch mode {
        case .refine where state.copilot.current?.canRefine == true: state.copilot.refine(t)
        case .coach: state.copilot.coach(t)
        case .steer: state.copilot.setSessionDirective(t); mode = .ask
        default: state.copilot.ask(t)
        }
        text = ""
        focused = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
}

/// "Say this next": when you pause mid-answer without covering anything new, the next point appears here.
private struct SayNextNudge: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if state.isRunning && state.copilot.current != nil && state.copilot.nextPoint != nil {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                if let text = state.copilot.sayNext(at: context.date) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("SAY NEXT").overlayEyebrow()
                        Text(text).font(.system(size: 13, weight: .medium)).lineLimit(2)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(OV.accent.opacity(0.18)))
                }
            }
        }
    }
}

/// Button to generate or refresh a profile's ready answers (including self-introductions).
private struct GenerateReadyButton: View {
    @Environment(AppState.self) private var state
    let profileID: UUID
    let title: String
    var tint: Color = OV.accent
    var prominent: Bool = true
    var showSparkles: Bool = true
    var tip: String

    var body: some View {
        let generating = state.readyInProgress.contains(profileID)
        Button { state.generateReadyAnswers(for: profileID) } label: {
            HStack(spacing: 4) {
                if generating {
                    ProgressView().controlSize(.mini)
                } else if showSparkles {
                    Image(systemName: "sparkles")
                }
                Text(generating ? "Generating…" : title)
            }
        }
        .chip(tint, prominent: prominent)
        .disabled(generating)
        .tip(tip)
    }
}

/// Prepared self-introductions for the Introduction section, with quick generation when none exist yet.
private struct IntroductionPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let context = state.sessionContext
        let intro = context.introduction
        let paragraphs = context.introductionParagraphs
        let firstUnread = (0..<paragraphs.count).first { !state.referenceCovered.contains($0) }
        let tracking = state.referenceTeleprompterState
        let fontSize = CGFloat(state.settings.scriptFontSize)
        let selectable = !state.isRunning
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let entry = context.preparedIntroductionEntry {
                    HStack(spacing: 6) {
                        Text(entry.title.uppercased()).overlayEyebrow()
                        Spacer()
                        if let profile = state.activeProfile, profile.readyNeedsRefresh {
                            GenerateReadyButton(
                                profileID: profile.id,
                                title: "Refresh",
                                tint: OV.invented,
                                prominent: false,
                                showSparkles: false,
                                tip: "Profile changed — regenerate ready answers and introductions"
                            )
                        }
                        if state.activeProfile != nil {
                            Button("Edit") { state.windows?.showProfiles(.ready) }
                                .chip()
                                .tip("Edit ready answers in Profiles & Prep")
                        }
                        CopyIconButton(text: MarkedText.plain(entry.body), tip: "Copy introduction")
                    }
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { idx, paragraph in
                        TeleprompterRow(
                            text: paragraph,
                            size: fontSize,
                            lineSpacing: 3,
                            selectable: selectable,
                            isNext: idx == firstUnread,
                            isDimmed: tracking.isDimmed(idx),
                            spokenWords: tracking.spokenWords(for: idx),
                            readUpTo: tracking.readUpTo(for: idx)
                        )
                    }
                    ForEach(Array(context.alternateIntroductions.enumerated()), id: \.element.id) { index, r in
                        let point = paragraphs.count + index
                        let isDimmed = tracking.isDimmed(point)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.prompt).overlayEyebrow()
                            MarkedTextView(text: r.answer, size: fontSize, selectable: selectable,
                                           spokenWords: tracking.spokenWords(for: point),
                                           readUpTo: tracking.readUpTo(for: point))
                                .lineSpacing(2.5)
                        }
                        .padding(.top, 4)
                        .teleprompterDimmed(isDimmed)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        if let profile = state.activeProfile, !profile.isEmpty {
                            Text("No tailored introduction generated for this profile yet.")
                                .font(.system(size: 12)).foregroundStyle(OV.dim)
                            HStack(spacing: 6) {
                                GenerateReadyButton(
                                    profileID: profile.id,
                                    title: "Generate introduction",
                                    tip: "Generate ready answers including a multi-paragraph introduction"
                                )
                                Button("Profiles…") { state.windows?.showProfiles(.ready) }
                                    .chip()
                                    .tip("Open Ready Answers in Profiles & Prep")
                            }
                        } else {
                            Text("Add your resume in Profiles & Prep to generate a tailored introduction.")
                                .font(.system(size: 12)).foregroundStyle(OV.dim)
                            Button("Open Profiles…") { state.windows?.showProfiles(.resume) }
                                .chip(OV.accent)
                                .tip("Open Profiles & Prep to add a resume")
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: OV.cardRadius, style: .continuous).fill(OV.invented.opacity(0.1)))
                    Text("QUICK GREETING (FALLBACK)").overlayEyebrow(OV.dim)
                    let isDimmed = tracking.isDimmed(0)
                    MarkedTextView(text: intro, size: fontSize, selectable: selectable,
                                   spokenWords: tracking.spokenWords(for: 0),
                                   readUpTo: tracking.readUpTo(for: 0))
                        .lineSpacing(3)
                        .teleprompterDimmed(isDimmed)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlayScrollNudge()
    }
}

/// Prepared answers grouped by phase, opening with
/// your place, local time and today's weather for small talk.
struct ReadyPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let copilot = state.copilot!
        let all = copilot.readyAnswers
        let phase = state.readyPhase
        let fontSize = CGFloat(state.settings.scriptFontSize)
        let selectable = !state.isRunning
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("READY").overlayEyebrow()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(InterviewPhase.allCases.filter { $0 != .introduction }) { p in
                            let count = all.filter { $0.phase == p }.count
                            Button(p.label) { state.readyPhase = p }
                                .chip(p == phase ? OV.accent : OV.dim)
                                .disabled(count == 0)
                                .tip("\(count) ready answers")
                        }
                    }
                }
            }
            if phase == .opening && state.sessionContext.effectiveLocalFacts?.zone == nil {
                Text(Date.now.formatted(date: .complete, time: .shortened) + " (Mac time)").font(.system(size: 13))
            }
            if let p = state.activeProfile, !p.isEmpty, p.readyAnswers.isEmpty {
                HStack(spacing: 8) {
                    Text("No ready answers generated yet.")
                        .font(.system(size: 11.5)).foregroundStyle(OV.dim)
                    Spacer(minLength: 4)
                    GenerateReadyButton(
                        profileID: p.id,
                        title: "Generate",
                        tip: "Generate ready answers for all interview phases"
                    )
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: OV.cardRadius, style: .continuous).fill(OV.invented.opacity(0.1)))
            }
            if !all.contains(where: { $0.phase == phase }) {
                Text("No ready answers yet. Open Profiles & Prep → Ready answers and click Generate, and add your city for small talk.")
                    .font(.system(size: 12)).foregroundStyle(OV.dim)
            } else {
                ScrollView {
                    let tracking = state.referenceTeleprompterState
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(all.filter { $0.phase == phase }.enumerated()), id: \.offset) { index, r in
                            let isDimmed = tracking.isDimmed(index)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.prompt).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(OV.dim)
                                MarkedTextView(text: r.answer, size: max(12, fontSize - 0.5), selectable: selectable,
                                               spokenWords: tracking.spokenWords(for: index),
                                               readUpTo: tracking.readUpTo(for: index))
                            }
                            .teleprompterDimmed(isDimmed)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlayScrollNudge(resetWhen: [AnyHashable(phase)])
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
