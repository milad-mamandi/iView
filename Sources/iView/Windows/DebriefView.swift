import AVFoundation
import SwiftUI

/// Review a session moment by moment: what was asked, what the copilot did and how fast,
/// what you flagged (and what was flagged automatically). Rate answers and fix flags here;
/// replay and the Copilot QA report build on these labels.
struct DebriefTab: View {
    @Environment(AppState.self) private var state
    let session: SessionRecord
    @Local private var timeline: TraceTimeline?
    @Local private var model: DebriefModel?
    @Local private var filter = DebriefModel.Filter.problems
    @Local private var selection: String?
    @Local private var audio = DebriefAudio()

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(session.id)-\(session.endedAt.timeIntervalSince1970)") { await loadTimeline() }
        .onChange(of: session) {
            if let timeline {
                model = DebriefModel(RecordedSession(record: session, timeline: timeline))
            }
        }
        .onDisappear { audio.stop() }
    }

    private func loadTimeline() async {
        let id = session.id
        let events = await Task.detached(priority: .userInitiated) { Tracer.read(id) }.value
        guard !Task.isCancelled, session.id == id else { return }
        let tl = TraceTimeline(sessionID: id, events: events, blob: { Tracer.blob(id, $0) })
        timeline = tl
        let built = DebriefModel(RecordedSession(record: session, timeline: tl))
        if filter == .problems && built.filtered(.problems).isEmpty && !built.items.isEmpty {
            filter = .all
        }
        model = built
    }

    @ViewBuilder
    private func content(_ model: DebriefModel) -> some View {
        let items = model.filtered(filter)
        VStack(alignment: .leading, spacing: 8) {
            header(model)
            if session.inProgress {
                Label("This session is still running. Labels can be added once it stops.", systemImage: "record.circle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let qa = session.qa { QASection(report: qa) }
            if timeline?.events.isEmpty == true {
                Label("No trace for this session (it was recorded before tracing existed), so timings and model calls aren't available.",
                      systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
            HSplitView {
                List(items, selection: $selection) { item in
                    DebriefRow(model: model, item: item).tag(item.id)
                }
                .frame(minWidth: 340)
                .overlay {
                    if items.isEmpty {
                        ContentUnavailableView(filter == .all ? "Nothing recorded" : "Nothing here",
                                               systemImage: filter == .flags ? "flag" : "checkmark.circle",
                                               description: Text(filter == .problems ? "No flags, failures or bad ratings." : ""))
                    }
                }
                Group {
                    if let id = selection, let item = model.items.first(where: { $0.id == id }) {
                        ScrollView {
                            DebriefInspector(model: model, item: item, audio: audio, editable: !session.inProgress)
                                .id(item.id)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        ContentUnavailableView("Select a moment", systemImage: "text.magnifyingglass",
                                               description: Text("See the detected question, prompts, timings and tokens, and rate the answer."))
                    }
                }
                .frame(minWidth: 360, maxWidth: .infinity)
            }
        }
        .padding(.top, 8)
    }

    private func header(_ model: DebriefModel) -> some View {
        let s = model.summary
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Picker("Show", selection: $filter) {
                    ForEach(DebriefModel.Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer()
                if session.endReason == .interrupted {
                    Label("Recovered after a crash", systemImage: "exclamationmark.arrow.circlepath").foregroundStyle(.orange)
                }
                Button(state.qaInProgress.contains(session.id) ? "Reviewing…" : (session.qa == nil ? "Copilot QA" : "Redo QA")) {
                    state.generateQA(session.id)
                }
                .disabled(state.qaInProgress.contains(session.id) || session.inProgress)
                .help("Ask the main model where the copilot failed in this session and what to change (one model call)")
                Button("Copy for Claude Code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(CopilotQA.markdown(session.qa, model: model), forType: .string)
                    state.show(.info, "Copied the QA findings and trace digest.")
                }
                .help("Copies the QA findings, a digest of the trace and the replay command, for fixing iView with Claude Code")
            }
            HStack(spacing: 14) {
                Label("\(s.manual) flagged by you", systemImage: "flag.fill").foregroundStyle(.red)
                Label("\(s.auto) automatic", systemImage: "flag").foregroundStyle(.orange)
                Label("\(s.answers) answers", systemImage: "text.bubble")
                if let ttft = s.medianTTFT { Label("median first words \(ms(ttft))", systemImage: "timer") }
            }
        }
        .font(.caption)
        .labelStyle(.titleAndIcon)
    }
}

func ms(_ v: Int?) -> String {
    guard let v else { return "–" }
    return v >= 1000 ? String(format: "%.1f s", Double(v) / 1000) : "\(v) ms"
}

// MARK: Rows

private struct DebriefRow: View {
    let model: DebriefModel
    let item: DebriefItem

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(model.offset(item.at)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 42, alignment: .leading)
            Image(systemName: icon).foregroundStyle(color).frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: isBold ? .semibold : .regular)).lineLimit(3)
                badges
            }
        }
        .padding(.vertical, 2)
        .opacity(isDimmed ? 0.55 : 1)
    }

    private var isBold: Bool { if case .answer = item.kind { true } else if case .flag = item.kind { true } else { false } }

    private var isDimmed: Bool {
        if case .answer(let a) = item.kind { return a.status == .cancelled }
        return false
    }

    private var icon: String {
        switch item.kind {
        case .utterance(let u): u.speaker == .me ? "person.fill" : "person.wave.2.fill"
        case .answer(let a): a.status == .failed ? "exclamationmark.bubble.fill" : "text.bubble.fill"
        case .flag(let f): f.isAuto ? "flag" : "flag.fill"
        case .system: "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch item.kind {
        case .utterance(let u): u.speaker == .me ? .green : .orange
        case .answer(let a): a.status == .failed ? .red : .blue
        case .flag(let f): f.isAuto ? .orange : .red
        case .system: .yellow
        }
    }

    private var title: String {
        switch item.kind {
        case .utterance(let u): u.text
        case .answer(let a): a.question
        case .flag(let f):
            [f.category?.label ?? (f.isAuto ? "Automatic flag" : "Flag"), f.note].filter { !$0.isEmpty }.joined(separator: " · ")
        case .system(let e): DebriefInspector.describe(e)
        }
    }

    @ViewBuilder private var badges: some View {
        switch item.kind {
        case .answer(let a):
            let m = model.metrics(for: a.id)
            HStack(spacing: 6) {
                Text(a.mode.label)
                if let d = m.detectMs { Text("detect \(ms(d))") }
                if let i = m.instantTTFTms { Text("first line \(ms(i))") }
                if let f = m.fullTTFTms { Text("answer \(ms(f))") }
                if a.status == .cancelled { Text(model.cancelLabel(for: a.id)) }
                if let r = model.session.rating(for: a.id) { Image(systemName: r.good ? "hand.thumbsup.fill" : "hand.thumbsdown.fill") }
                if !model.flags(forAnswer: a.id).isEmpty { Image(systemName: "flag.fill").foregroundStyle(.red) }
            }
            .font(.caption2).foregroundStyle(.secondary)
        case .utterance(let u) where u.speaker == .interviewer:
            if let d = model.detection(forUtterance: u.id) {
                Text(Detection.describe(d)).font(.caption2).foregroundStyle(.secondary)
            }
        case .flag(let f) where f.isAuto:
            Text(f.signal ?? "").font(.caption2.monospaced()).foregroundStyle(.secondary)
        default: EmptyView()
        }
    }
}

// MARK: Inspector

private struct BlobSheet: Identifiable {
    var id: String { title }
    var title: String
    var text: String
}

private struct DebriefInspector: View {
    @Environment(AppState.self) private var state
    let model: DebriefModel
    let item: DebriefItem
    let audio: DebriefAudio
    let editable: Bool
    @Local private var sheet: BlobSheet?
    @Local private var wanted = ""
    @Local private var wantedDirty = false
    @Local private var wantedSaveTask: Task<Void, Never>?
    @Local private var noteText = ""
    @Local private var noteFlagID: UUID?
    @Local private var noteDirty = false
    @Local private var noteSaveTask: Task<Void, Never>?
    @Local private var pendingDeleteFlag: SessionFlag?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.offset(item.at)).font(.headline.monospacedDigit())
                Text(item.at.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary)
                Spacer()
                if model.session.hasAudio { audioButton }
            }
            switch item.kind {
            case .utterance(let u): utterance(u)
            case .answer(let a): answer(a)
            case .flag(let f): flag(f)
            case .system(let e): Text(Self.describe(e)).textSelection(.enabled)
            }
        }
        .sheet(item: $sheet) { s in
            VStack(alignment: .leading) {
                HStack {
                    Text(s.title).font(.headline)
                    Spacer()
                    Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.text, forType: .string) }
                    Button("Done") { sheet = nil }.keyboardShortcut(.defaultAction)
                }
                ScrollView { Text(s.text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .padding()
            .frame(minWidth: 640, minHeight: 480)
        }
    }

    private var audioButton: some View {
        Button {
            audio.isPlaying ? audio.stop() : audio.play(sessionID: model.session.id, at: item.at, starts: model.audioStarts)
        } label: {
            Label(audio.isPlaying ? "Stop" : "Play this moment", systemImage: audio.isPlaying ? "stop.fill" : "play.fill")
        }
    }

    // Utterance

    @ViewBuilder private func utterance(_ u: Utterance) -> some View {
        Text(u.speaker == .me ? "You said" : "Interviewer said").font(.caption.bold()).foregroundStyle(.secondary)
        Text(u.text).textSelection(.enabled)
        if u.speaker == .interviewer {
            Text("Auto-detect").font(.caption.bold()).foregroundStyle(.secondary)
            Text(model.detection(forUtterance: u.id).map(Detection.describe) ?? "No decision recorded for this turn.")
                .textSelection(.enabled)
            Text("Heuristic question score: \(String(format: "%.2f", QuestionDetector.heuristicScore(u.text)))")
                .font(.caption).foregroundStyle(.secondary)
        }
        if editable {
            HStack {
                flagMenu(answer: nil, utterance: u.id, at: u.end)
                if u.speaker == .interviewer {
                    Menu("Save as test case") {
                        Button("The copilot should answer this") { saveDetectionCase(u, shouldAnswer: true) }
                        Button("The copilot should not answer this") { saveDetectionCase(u, shouldAnswer: false) }
                    }
                    .fixedSize()
                    .help("Adds this moment to the regression suite (scripts/eval.sh)")
                }
            }
        }
    }

    // Answer

    @ViewBuilder private func answer(_ a: CopilotAnswer) -> some View {
        let m = model.metrics(for: a.id)
        let calls = model.calls(for: a.id)
        VStack(alignment: .leading, spacing: 4) {
            Text("Interviewer asked").font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(model.interviewerContext(before: a.createdAt)) { u in Text("“\(u.text)”").italic().textSelection(.enabled) }
            Text("Copilot answered").font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 4)
            Text(a.question).font(.system(size: 13, weight: .semibold)).textSelection(.enabled)
            Text("\(a.mode.label) · \(a.kind.rawValue) · \(a.status.rawValue)\(trigger(a).map { " · \($0)" } ?? "")")
                .font(.caption).foregroundStyle(.secondary)
        }
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
            GridRow { Text("Detect").bold(); Text(ms(m.detectMs)) }
            GridRow { Text("First line").bold(); Text(ms(m.instantTTFTms)) }
            GridRow { Text("Answer starts").bold(); Text(ms(m.fullTTFTms)) }
            GridRow { Text("Answer done").bold(); Text(ms(m.fullTotalMs)) }
            GridRow { Text("Tokens").bold(); Text("\(m.inputTokens) in (\(m.cacheReadTokens) cached) · \(m.outputTokens) out") }
        }
        .font(.caption)
        if !calls.isEmpty {
            Text("Model calls").font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(calls) { c in callRow(c) }
        }
        if !a.instant.isEmpty {
            Text("First line").font(.caption.bold()).foregroundStyle(.secondary)
            MarkedTextView.window(a.instant, size: 12)
        }
        Text("Script").font(.caption.bold()).foregroundStyle(.secondary)
        MarkedTextView.window(a.full.isEmpty ? "(no text)" : a.full, size: 12)
        if let v = a.verification {
            Text("Verifier: \(v)").font(.caption).foregroundStyle(v.hasPrefix("✓") ? .green : .orange).textSelection(.enabled)
        }
        if !a.refinements.isEmpty {
            Text("Refined: \(a.refinements.joined(separator: " → "))").font(.caption).foregroundStyle(.secondary)
        }
        if let e = a.error { Text("Error: \(e)").font(.caption).foregroundStyle(.red).textSelection(.enabled) }
        if editable {
            rating(a)
            HStack {
                flagMenu(answer: a.id, utterance: nil, at: a.createdAt)
                if a.kind == .answer {
                    let liveWanted = (wantedDirty ? wanted : (model.session.rating(for: a.id)?.wanted ?? ""))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    Button("Save as test case") { saveAnswerCase(a, wanted: liveWanted) }
                        .disabled(liveWanted.isEmpty)
                        .help(liveWanted.isEmpty ? "Rate it 👎 and say what you needed instead first; that's what future versions are judged against"
                                                 : "Adds this answer to the regression suite (scripts/eval.sh)")
                }
            }
        }
    }

    private func trigger(_ a: CopilotAnswer) -> String? {
        model.timeline.events.first { $0.type == TraceType.answerStart && $0.answerID == a.id }?["trigger"]?.string
    }

    private func callRow(_ c: TraceTimeline.Call) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(c.purpose).bold()
                Text("\(c.provider) · \(c.model)").foregroundStyle(.secondary)
                Text("effort \(c.effort)").foregroundStyle(.secondary)
                Spacer()
                Text("\(ms(c.ttftMs)) / \(ms(c.totalMs))")
            }
            HStack(spacing: 8) {
                Text("\(c.inputTokens ?? 0) in · \(c.cacheReadTokens ?? 0) cached · \(c.outputTokens ?? 0) out · \(c.stopReason ?? (c.cancelled ? "cancelled" : c.error != nil ? "error" : "–"))")
                    .foregroundStyle(.secondary)
                Spacer()
                blobButton("System", c.systemHash, title: "System prompt · \(c.purpose)")
                blobButton("Messages", c.messagesHash, title: "Messages · \(c.purpose)")
                blobButton("Response", c.responseHash, title: "Response · \(c.purpose)")
            }
            if let e = c.error { Text(e).foregroundStyle(.red).textSelection(.enabled) }
        }
        .font(.caption)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }

    @ViewBuilder private func blobButton(_ label: String, _ hash: String?, title: String) -> some View {
        if let hash, model.timeline.hasBlob(hash) {
            Button(label) {
                if let text = model.timeline.blob(hash) { sheet = BlobSheet(title: title, text: text) }
            }
            .buttonStyle(.link)
        }
    }

    @ViewBuilder private func rating(_ a: CopilotAnswer) -> some View {
        let current = model.session.rating(for: a.id)
        VStack(alignment: .leading, spacing: 4) {
            Text("Was this answer useful?").font(.caption.bold()).foregroundStyle(.secondary)
            HStack {
                Button { rate(a.id, good: true) } label: { Image(systemName: current?.good == true ? "hand.thumbsup.fill" : "hand.thumbsup") }
                Button { rate(a.id, good: false) } label: { Image(systemName: current?.good == false ? "hand.thumbsdown.fill" : "hand.thumbsdown") }
                if current != nil { Button("Clear") { clearRating(a.id) }.buttonStyle(.link) }
            }
            if current?.good == false {
                TextField("What did you need instead? (used to judge future versions)", text: Binding(
                    get: { wanted },
                    set: { v in
                        wanted = v
                        wantedDirty = true
                        wantedSaveTask?.cancel()
                        wantedSaveTask = Task {
                            try? await Task.sleep(for: .milliseconds(350))
                            guard !Task.isCancelled else { return }
                            flushWanted(for: a.id)
                        }
                    }), axis: .vertical)
                    .lineLimit(2...5)
                    .onAppear {
                        wanted = current?.wanted ?? ""
                        wantedDirty = false
                    }
                    .onChange(of: current?.wanted) { _, updated in
                        if !wantedDirty, let updated { wanted = updated }
                    }
                    .onSubmit { flushWanted(for: a.id) }
                    .onDisappear { flushWanted(for: a.id) }
                    .onReceive(NotificationCenter.default.publisher(for: .iViewFlushPendingSaves)) { _ in flushWanted(for: a.id) }
            }
        }
    }

    private func saveDetectionCase(_ u: Utterance, shouldAnswer: Bool) {
        guard let c = Replayer.turnEndCases(model.recorded).first(where: { $0.utterance.id == u.id }) else {
            state.show(.warning, "This turn has no trace data, so it can't become a test case.")
            return
        }
        EvalStore.saveReviewedDetection(c, shouldAnswer: shouldAnswer, record: model.session)
        state.show(.info, "Saved as a detection test case. Run scripts/eval.sh to check it.")
    }

    private func saveAnswerCase(_ a: CopilotAnswer, wanted: String) {
        flushWanted(for: a.id)
        guard let c = Replayer.answerCases(model.recorded, flaggedOnly: false).first(where: { $0.answer.id == a.id }) else {
            state.show(.warning, "This answer can't be rebuilt from the trace, so it can't become a test case.")
            return
        }
        EvalStore.save(.answer(c, wanted: wanted, record: model.session))
        state.show(.info, "Saved as an answer test case. Run scripts/eval.sh to check it.")
    }

    private func flushWanted(for id: UUID) {
        wantedSaveTask?.cancel()
        wantedSaveTask = nil
        guard wantedDirty else { return }
        wantedDirty = false
        let text = wanted
        state.sessions.update(model.session.id) { s in
            guard s.rating(for: id)?.good == false else { return }
            s.ratings.removeAll { $0.answerID == id }
            s.ratings.append(AnswerRating(answerID: id, good: false, wanted: text))
        }
    }

    private func rate(_ id: UUID, good: Bool) {
        wantedSaveTask?.cancel()
        wantedSaveTask = nil
        wantedDirty = false
        let newWanted: String
        if good {
            newWanted = ""
        } else if model.session.rating(for: id)?.good == false {
            newWanted = wanted
        } else {
            newWanted = ""
        }
        wanted = newWanted
        state.sessions.update(model.session.id) { s in
            s.ratings.removeAll { $0.answerID == id }
            s.ratings.append(AnswerRating(answerID: id, good: good, wanted: newWanted))
        }
    }

    private func clearRating(_ id: UUID) {
        wantedSaveTask?.cancel()
        wantedSaveTask = nil
        wantedDirty = false
        wanted = ""
        state.sessions.update(model.session.id) { $0.ratings.removeAll { $0.answerID == id } }
    }

    // Flag

    @ViewBuilder private func flag(_ f: SessionFlag) -> some View {
        Text(f.isAuto ? "Flagged automatically" : "Flagged by you (\(f.source.rawValue))").font(.caption.bold()).foregroundStyle(.secondary)
        if let signal = f.signal {
            Text("\(signal): \(SignalDetector.descriptions[signal] ?? "")").font(.caption).foregroundStyle(.secondary)
        }
        if let id = f.answerID, let a = model.answers[id] {
            Text("Answer on screen: \(a.question)").font(.caption).textSelection(.enabled)
        }
        if let id = f.utteranceID, let u = (model.session.utterances + model.timeline.utterances).first(where: { $0.id == id }) {
            Text("Last words: “\(u.text)”").font(.caption).italic().textSelection(.enabled)
        }
        if editable {
            Picker("What went wrong", selection: Binding(get: { f.category }, set: { c in updateFlag(f.id) { $0.category = c } })) {
                Text("Not set").tag(SessionFlag.Category?.none)
                ForEach(SessionFlag.Category.allCases) { Text($0.label).tag(Optional($0)) }
            }
            .fixedSize()
            TextField("Note", text: Binding(
                get: { noteFlagID == f.id ? noteText : f.note },
                set: { v in
                    noteFlagID = f.id
                    noteText = v
                    noteDirty = true
                    noteSaveTask?.cancel()
                    noteSaveTask = Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        guard !Task.isCancelled else { return }
                        flushNote()
                    }
                }), axis: .vertical)
                .lineLimit(2...6)
                .onAppear {
                    noteFlagID = f.id
                    noteText = f.note
                    noteDirty = false
                }
                .onChange(of: f.note) { _, updated in
                    if !noteDirty && noteFlagID == f.id { noteText = updated }
                }
                .onDisappear { flushNote() }
                .onReceive(NotificationCenter.default.publisher(for: .iViewFlushPendingSaves)) { _ in flushNote() }
            Button("Remove flag", role: .destructive) {
                let note = (noteFlagID == f.id ? noteText : f.note).trimmingCharacters(in: .whitespacesAndNewlines)
                if note.isEmpty && f.category == nil {
                    removeFlag(f.id)
                } else {
                    pendingDeleteFlag = f
                }
            }
            .confirmationDialog("Remove this flag?", isPresented: Binding(
                get: { pendingDeleteFlag?.id == f.id }, set: { if !$0 { pendingDeleteFlag = nil } }), titleVisibility: .visible) {
                Button("Remove Flag", role: .destructive) {
                    removeFlag(f.id)
                    pendingDeleteFlag = nil
                }
                Button("Cancel", role: .cancel) { pendingDeleteFlag = nil }
            } message: {
                Text("This flag's category and note will be permanently removed.")
            }
        } else {
            Text([f.category?.label, f.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }

    private func removeFlag(_ id: UUID) {
        noteSaveTask?.cancel()
        noteDirty = false
        state.sessions.update(model.session.id) { $0.flags.removeAll { $0.id == id } }
    }

    private func flushNote() {
        noteSaveTask?.cancel()
        noteSaveTask = nil
        guard noteDirty, let flagID = noteFlagID else { return }
        let text = noteText
        noteDirty = false
        updateFlag(flagID) { $0.note = text }
    }

    private func updateFlag(_ id: UUID, _ change: @escaping (inout SessionFlag) -> Void) {
        state.sessions.update(model.session.id) { s in
            if let i = s.flags.firstIndex(where: { $0.id == id }) { change(&s.flags[i]) }
        }
    }

    private func flagMenu(answer: UUID?, utterance: UUID?, at: Date) -> some View {
        Menu("Flag this…") {
            ForEach(SessionFlag.Category.allCases) { c in
                Button(c.label) {
                    state.sessions.update(model.session.id) {
                        $0.flags.append(SessionFlag(at: at, source: .review, category: c, answerID: answer, utteranceID: utterance))
                    }
                }
            }
        }
        .fixedSize()
    }

    // Descriptions

    static func describe(_ e: TraceEvent) -> String {
        switch e.type {
        case TraceType.sttEngine:
            switch e["state"]?.string {
            case "lost": "Speech-to-text dropped: \(e["error"]?.string ?? "")"
            case "fallback": "Switched to on-device speech-to-text"
            case "systemAudioFailed": "Interviewer audio unavailable: \(e["error"]?.string ?? "")"
            default: "Speech-to-text error: \(e["error"]?.string ?? "")"
            }
        case TraceType.audioSilent: "No \(e["speaker"]?.string == "me" ? "microphone" : "interviewer") audio for over a minute"
        case TraceType.detectError: "Question detection failed: \(e["error"]?.string ?? "")"
        case TraceType.notice: e["text"]?.string ?? "Notice"
        default: e.type
        }
    }

}

// MARK: Audio

/// Plays both recorded channels from a few seconds before a moment.
@MainActor
@Observable
final class DebriefAudio {
    private(set) var isPlaying = false
    @ObservationIgnored private var players: [AVAudioPlayer] = []
    @ObservationIgnored private var stopTask: Task<Void, Never>?

    func play(sessionID: UUID, at moment: Date, starts: [Speaker: Date], lead: TimeInterval = 4, length: TimeInterval = 40) {
        stop()
        var scheduled: [(player: AVAudioPlayer, delay: TimeInterval)] = []
        for (speaker, start) in starts {
            let url = SessionAudioRecorder.url(sessionID: sessionID, speaker: speaker)
            guard let p = try? AVAudioPlayer(contentsOf: url) else { continue }
            let offset = moment.timeIntervalSince(start) - lead
            guard offset < p.duration else { continue }
            let delay: TimeInterval
            if offset < 0 {
                delay = -offset
                guard delay < length else { continue }
                p.currentTime = 0
            } else {
                delay = 0
                p.currentTime = offset
            }
            p.prepareToPlay()
            scheduled.append((p, delay))
        }
        guard !scheduled.isEmpty else { return }
        players = scheduled.map(\.player)
        let base = scheduled[0].player.deviceCurrentTime + 0.05
        for item in scheduled { item.player.play(atTime: base + item.delay) }
        isPlaying = true
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(length))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        stopTask?.cancel()
        players.forEach { $0.stop() }
        players = []
        isPlaying = false
    }
}

/// The Copilot QA findings for a session.
private struct QASection: View {
    let report: CopilotQAReport
    @Local private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(report.summary).textSelection(.enabled)
                if !report.scores.isEmpty {
                    HStack(spacing: 12) {
                        ForEach(report.scores.sorted { $0.key < $1.key }, id: \.key) { k, v in
                            Text("\(k) \(v)/10").foregroundStyle(scoreColor(v))
                        }
                    }
                    .font(.caption.bold())
                }
                ForEach(report.findings) { f in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(f.severity.uppercased()).font(.caption2.bold())
                                .foregroundStyle(f.severity == "high" ? .red : f.severity == "medium" ? .orange : .secondary)
                            Text(f.title).font(.system(size: 12, weight: .semibold))
                            Text(f.category).font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(Array(f.evidence.enumerated()), id: \.offset) { _, line in Text("• \(line)").font(.caption).foregroundStyle(.secondary) }
                        Text("Cause: \(f.likelyCause)").font(.caption)
                        Text("Fix \(f.fixTarget): \(f.fixChange)").font(.caption.monospaced()).textSelection(.enabled)
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        } label: {
            Text("Copilot QA · \(report.findings.count) findings · prompts \(report.promptVersion.isEmpty ? "?" : report.promptVersion)")
                .font(.headline)
        }
    }
}
