import SwiftUI
import UniformTypeIdentifiers

struct HistoryRootView: View {
    @Environment(AppState.self) private var state
    @Local private var selection: UUID?
    @Local private var showAsk = false
    @Local private var showInsights = false
    @Local private var searchQuery = ""
    @Local private var pendingDelete: SessionRecord?

    private var filteredSessions: [SessionRecord] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return state.sessions.sessions }
        return state.sessions.sessions.filter { s in
            s.title.lowercased().contains(q)
                || s.profileName.lowercased().contains(q)
                || s.company.lowercased().contains(q)
                || s.role.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(filteredSessions) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title).font(.headline).lineLimit(1).sidebarText()
                        HStack(spacing: 6) {
                            Text(s.startedAt.formatted(date: .abbreviated, time: .shortened))
                            Text("· \(max(1, Int(s.duration / 60))) min")
                            if let r = s.report { Text("· \(r.overallScore)/10").foregroundStyle(scoreColor(r.overallScore)) }
                            let flags = s.flags.filter { !$0.isAuto }.count
                            if flags > 0 { Label("\(flags)", systemImage: "flag.fill").foregroundStyle(.red).labelStyle(.titleAndIcon) }
                            if s.inProgress { Text("· recording").foregroundStyle(.red) }
                            if s.endReason == .interrupted { Text("· recovered").foregroundStyle(.orange) }
                            if let c = state.costs.cost(s.id), !c.isEmpty { Text("· \(SessionCost.format(c.total))") }
                        }
                        .font(.caption).lineLimit(1).sidebarText(secondary: true)
                    }
                    .tag(s.id)
                    .contextMenu {
                        Button("Delete…", role: .destructive) { pendingDelete = s }
                            .disabled(s.inProgress)
                    }
                }
            }
            .searchable(text: $searchQuery, placement: .sidebar, prompt: "Search sessions")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .safeAreaInset(edge: .bottom) { CostTotal() }
            .task(id: state.sessions.sessions.map(\.id)) {
                state.costs.ensure(state.sessions.sessions.map(\.id), prices: state.settings.priceBook)
            }
            .onChange(of: state.settings.priceBook) {
                state.costs.ensure(state.sessions.sessions.map(\.id), prices: state.settings.priceBook)
            }
            .toolbar {
                ToolbarItem {
                    Button { showInsights = true; showAsk = false; selection = nil } label: { Label("Insights", systemImage: "chart.bar.xaxis") }
                        .help("Copilot quality across sessions, by build and prompt version")
                }
                ToolbarItem {
                    Button { showAsk = true; showInsights = false; selection = nil } label: { Label("Ask about past sessions", systemImage: "sparkle.magnifyingglass") }
                }
            }
            .overlay {
                if state.sessions.sessions.isEmpty {
                    ContentUnavailableView("No sessions yet", systemImage: "clock",
                                           description: Text("Sessions are saved here when you stop listening."))
                } else if filteredSessions.isEmpty {
                    ContentUnavailableView.search(text: searchQuery)
                }
            }
        } detail: {
            if let id = selection, let s = state.sessions.session(id) {
                SessionDetail(session: s).id(id)
            } else if showInsights {
                InsightsView()
            } else if showAsk {
                AskPastSessions()
            } else {
                ContentUnavailableView("Select a session", systemImage: "sidebar.left")
            }
        }
        .onChange(of: selection) { if selection != nil { showAsk = false; showInsights = false } }
        .safeAreaInset(edge: .top, spacing: 0) { WindowNoticeBanner() }
        .confirmationDialog("Delete “\(pendingDelete?.title ?? "")”?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Delete session", role: .destructive) {
                if let s = pendingDelete {
                    state.sessions.delete(s.id)
                    if selection == s.id { selection = nil }
                }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Its transcript, answers, report, trace and any recorded audio are removed permanently.")
        }
    }
}

/// The estimated cost of every saved session, under the session list.
private struct CostTotal: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let ids = state.sessions.sessions.map(\.id)
        let total = state.costs.total(ids)
        let outside = state.costs.outside ?? SessionCost()
        if !ids.isEmpty || !outside.isEmpty {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Text("Total so far")
                    Spacer()
                    if total.computed < ids.count || state.costs.outside == nil {
                        ProgressView().controlSize(.mini)
                    }
                    Text(SessionCost.format(total.all.total) + (total.all.unpricedCalls > 0 ? "+" : ""))
                        .monospacedDigit().fontWeight(.semibold)
                }
                .font(.callout)
                .sidebarText()
                .padding(.horizontal, 14).padding(.vertical, 9)
                .help("""
                    Sessions: \(SessionCost.format(total.sessions.total)) across \(ids.count) saved session\(ids.count == 1 ? "" : "s"), their reports included.
                    Outside sessions: \(SessionCost.format(outside.total)) for \(SessionCost.count(outside.calls, "call")) (profile prep, ready answers, autofill, asking about past sessions, replays).
                    \(total.all.unpricedCalls > 0 ? "\(SessionCost.count(total.all.unpricedCalls, "call")) with no known price aren't included.\n" : "")\(total.all.costSourceNote)\(state.openRouterKeyInfo.map { "\n\($0.note)" } ?? "")
                    """)
            }
            .background(.bar)
            .onAppear { state.refreshOpenRouterKeyInfo() }
        }
    }
}

func scoreColor(_ score: Int) -> Color {
    score >= 8 ? .green : score >= 5 ? .orange : .red
}

/// The views of a past session, shown one at a time.
enum SessionSection: String, CaseIterable, Identifiable {
    case debrief, report, transcript, answers, notes
    var id: String { rawValue }

    func title(_ s: SessionRecord) -> String {
        switch self {
        case .debrief: s.flags.isEmpty ? "Debrief" : "Debrief · \(s.flags.count) flags"
        case .report: "Report"
        case .transcript: "Transcript"
        case .answers: s.answers.isEmpty ? "Answers" : "Answers \(s.answers.count)"
        case .notes: "Notes & Claims"
        }
    }
}

private struct SessionDetail: View {
    @Environment(AppState.self) private var state
    let session: SessionRecord
    @Local private var confirmDelete = false
    @Local private var section: SessionSection = .debrief

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text(session.title).font(.title2.weight(.semibold))
                    HStack(spacing: 0) {
                        Text("\(session.startedAt.formatted(date: .complete, time: .shortened)) · \(max(1, Int(session.duration / 60))) min · \(session.utterances.count) turns")
                        if let cost = state.costs.cost(session.id), !cost.isEmpty {
                            Text(" · \(SessionCost.format(cost.total))")
                            Image(systemName: "info.circle").font(.caption).padding(.leading, 3)
                                .help(cost.tooltip)
                        }
                    }
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(state.reportsInProgress.contains(session.id) ? "Generating…" : (session.report == nil ? "Generate report" : "Regenerate report")) {
                    state.generateReport(session.id)
                }
                .disabled(state.reportsInProgress.contains(session.id) || session.utterances.isEmpty || session.inProgress)
                Button("Export…") { export() }
                Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                    .disabled(session.inProgress)
                    .help(session.inProgress ? "Stop the session before deleting it" : "Delete this session")
            }
            .padding()
            SectionTabs(items: SessionSection.allCases, selection: $section) { $0.title(session) }
                .padding(.horizontal).padding(.bottom, 10)
            Divider()
            Group {
                switch section {
                case .debrief: DebriefTab(session: session)
                case .report: ReportTab(session: session)
                case .transcript: TranscriptTab(session: session)
                case .answers: AnswersTab(session: session)
                case .notes: NotesTab(session: session)
                }
            }
            .padding(EdgeInsets(top: 4, leading: 20, bottom: 16, trailing: 20))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .confirmationDialog("Delete this session?", isPresented: $confirmDelete) {
            Button("Delete session", role: .destructive) { state.sessions.delete(session.id) }
        } message: {
            Text("Its transcript, answers, report, trace and any recorded audio are removed permanently.")
        }
    }

    private func export() {
        let panel = NSSavePanel()
        applyStealth(panel)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let safe = session.title.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression)
        panel.nameFieldStringValue = "\(safe) \(session.startedAt.formatted(.iso8601.year().month().day())).md"
        NSApp.activate()
        let content = session.markdown()
        Task {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                state.show(.error, "Couldn't export session: \(error.localizedDescription)")
            }
        }
    }
}

private struct ReportTab: View {
    let session: SessionRecord
    var body: some View {
        if let r = session.report {
            List {
                Section {
                    HStack(alignment: .top) {
                        Text("\(r.overallScore)/10").font(.largeTitle.bold()).foregroundStyle(scoreColor(r.overallScore))
                        Text(r.summary).padding(.leading, 8)
                    }
                }
                if !r.strengths.isEmpty { Section("Strengths") { ForEach(Array(r.strengths.enumerated()), id: \.offset) { _, s in Text("• \(s)") } } }
                if !r.improvements.isEmpty { Section("To improve") { ForEach(Array(r.improvements.enumerated()), id: \.offset) { _, s in Text("• \(s)") } } }
                if !r.interviewerSignals.isEmpty {
                    Section("Interviewer signals") { ForEach(Array(r.interviewerSignals.enumerated()), id: \.offset) { _, s in Text("• \(s)") } }
                }
                Section("Question by question") {
                    ForEach(r.questions) { q in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 6) {
                                LabeledText(label: "What you said", text: q.yourAnswer)
                                LabeledText(label: "Feedback", text: q.feedback)
                                Text("Stronger answer").font(.caption.bold()).foregroundStyle(.secondary)
                                MarkedTextView.window(q.betterAnswer, size: 12)
                            }
                            .padding(.vertical, 4)
                        } label: {
                            HStack {
                                Text(q.question).font(.system(size: 13, weight: .medium))
                                Spacer()
                                Text(q.mode).font(.caption).foregroundStyle(.secondary)
                                Text("\(q.score)/10").font(.caption.bold()).foregroundStyle(scoreColor(q.score))
                            }
                        }
                    }
                }
                if !r.nextSteps.isEmpty { Section("Next steps") { ForEach(Array(r.nextSteps.enumerated()), id: \.offset) { _, s in Text("• \(s)") } } }
                if !r.thankYouEmail.isEmpty {
                    Section("Thank-you email draft") {
                        Text(r.thankYouEmail).textSelection(.enabled)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(r.thankYouEmail, forType: .string)
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView("No report yet", systemImage: "doc.text.magnifyingglass",
                                   description: Text("Generate one to see each question scored, with stronger answers."))
        }
    }
}

private struct LabeledText: View {
    let label: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.bold()).foregroundStyle(.secondary)
            Text(text).font(.system(size: 12)).textSelection(.enabled)
        }
    }
}

private struct TranscriptTab: View {
    let session: SessionRecord
    var body: some View {
        if session.utterances.isEmpty {
            ContentUnavailableView("No transcript yet", systemImage: "text.bubble")
        } else {
            List(session.utterances) { u in
                HStack(alignment: .top) {
                    Text(u.speaker == .me ? "Me" : "Interviewer")
                        .font(.caption.bold())
                        .foregroundStyle(u.speaker == .me ? .green : .orange)
                        .frame(width: 74, alignment: .leading)
                    Text(u.text).textSelection(.enabled)
                    Spacer()
                    Text(u.start.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

private struct AnswersTab: View {
    let session: SessionRecord
    var body: some View {
        if session.answers.isEmpty {
            ContentUnavailableView("No answers yet", systemImage: "sparkles")
        } else {
            List(session.answers) { a in
                DisclosureGroup {
                    MarkedTextView.window(a.full, size: 12)
                } label: {
                    HStack {
                        Text(a.question).font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(a.mode.label).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct NotesTab: View {
    @Environment(AppState.self) private var state
    let session: SessionRecord
    @Local private var notesText = ""
    @Local private var dirty = false
    @Local private var saveTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading) {
            Text("Your notes").font(.headline)
            TextArea(text: Binding(
                get: { notesText },
                set: { v in
                    notesText = v
                    dirty = true
                    saveTask?.cancel()
                    saveTask = Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        guard !Task.isCancelled else { return }
                        flush()
                    }
                }), placeholder: "How it went, what they asked, what to do differently next time.", minHeight: 120)
            Text("Claims made (Story Ledger)").font(.headline).padding(.top, 6)
            if session.ledger.isEmpty {
                ContentUnavailableView("No claims recorded", systemImage: "list.bullet.rectangle")
            } else {
                List(session.ledger) { f in
                    HStack(alignment: .top) {
                        Text(f.invented ? "invented" : "real").font(.caption).foregroundStyle(f.invented ? .orange : .blue)
                            .frame(width: 54, alignment: .leading)
                        Text("**\(f.topic):** \(f.detail)").font(.system(size: 12))
                    }
                }
            }
        }
        .padding(.top, 8)
        .onAppear {
            notesText = state.sessions.session(session.id)?.notes ?? session.notes
            dirty = false
        }
        .onChange(of: state.sessions.session(session.id)?.notes) { _, updated in
            if let updated, !dirty { notesText = updated }
        }
        .onDisappear { flush() }
        .onReceive(NotificationCenter.default.publisher(for: .iViewFlushPendingSaves)) { _ in flush() }
    }

    private func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard dirty else { return }
        let text = notesText
        dirty = false
        state.sessions.update(session.id) { $0.notes = text }
    }
}

private struct AskPastSessions: View {
    @Environment(AppState.self) private var state
    @Local private var question = ""
    @Local private var answer = ""
    @Local private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask about your past interviews").font(.title2.weight(.semibold))
            Text("For example: “Which questions did I struggle with?”, “What did I tell Stripe about my team size?”, “Draft a follow-up email for my last interview.”")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Your question", text: $question).textFieldStyle(.roundedBorder).onSubmit(ask)
                Button(asking ? "Thinking…" : "Ask", action: ask)
                    .disabled(asking || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.sessions.sessions.isEmpty)
            }
            ScrollView {
                let parsed = (try? AttributedString(markdown: answer, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                    ?? AttributedString(answer)
                Text(parsed).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
    }

    private func ask() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asking, !q.isEmpty, !state.sessions.sessions.isEmpty else { return }
        asking = true
        let sessions = state.sessions.sessions
        let llm = state.llm
        Task {
            do { answer = try await ReportGenerator.askAboutSessions(q, sessions: sessions, llm: llm) } catch {
                answer = "Error: \(error.localizedDescription)"
            }
            asking = false
        }
    }
}
