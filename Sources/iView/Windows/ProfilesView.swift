import SwiftUI

struct ProfilesRootView: View {
    @Environment(AppState.self) private var state
    @Local private var selection: UUID?
    @Local private var showQuick = false
    /// The profile waiting for delete confirmation (right-click menu or the Delete button).
    @Local private var pendingDelete: Profile?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(state.profiles.profiles) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(p.selectionName).font(.headline).sidebarText()
                            if state.setupInProgress.contains(p.id) || state.readyInProgress.contains(p.id) {
                                ProgressView().controlSize(.small).help("Filling in details and ready answers…")
                            }
                            if p.id == state.settings.activeProfileID {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Active profile")
                            }
                        }
                        Text(p.selectionDetails.joined(separator: " · "))
                            .font(.caption).sidebarText(secondary: true)
                    }
                    .tag(p.id)
                    .contextMenu {
                        Button("Use for interviews") { state.settings.activeProfileID = p.id }.disabled(state.isRunning)
                        Button("Duplicate") { selection = state.profiles.duplicate(p.id)?.id }
                        Divider()
                        Button("Delete…", role: .destructive) { pendingDelete = p }
                            .disabled(state.isRunning && state.settings.activeProfileID == p.id)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            .toolbar {
                ToolbarItem {
                    Button { showQuick = true } label: { Label("New profile", systemImage: "plus") }
                }
            }
            .overlay {
                if state.profiles.profiles.isEmpty {
                    ContentUnavailableView {
                        Label("No profiles yet", systemImage: "person.text.rectangle")
                    } description: {
                        Text("Drop your resume to create one. Add the job description if you have it.")
                    } actions: {
                        Button("New profile") { showQuick = true }
                    }
                }
            }
        } detail: {
            if let id = selection, state.profiles.profile(id) != nil {
                ProfileEditor(id: id, onDelete: { pendingDelete = state.profiles.profile(id) }).id(id)
            } else {
                ContentUnavailableView("Select a profile", systemImage: "sidebar.left")
            }
        }
        .onAppear {
            if state.requestedProfileSection != nil {
                selection = state.settings.activeProfileID ?? selection ?? state.profiles.profiles.first?.id
            } else {
                selection = selection ?? state.settings.activeProfileID ?? state.profiles.profiles.first?.id
            }
        }
        .onChange(of: state.requestedProfileSection) { _, requested in
            if requested != nil, let active = state.settings.activeProfileID {
                selection = active
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { WindowNoticeBanner() }
        .confirmationDialog("Delete “\(pendingDelete?.name ?? "")”?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Delete profile", role: .destructive) {
                if let p = pendingDelete { delete(p.id) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDelete?.id == state.settings.activeProfileID
                 ? "This is the profile used for interviews. Its resume, job description, stories, ready answers and prep are removed; saved interview sessions stay. This can't be undone."
                 : "Its resume, job description, stories, ready answers and prep are removed; saved interview sessions stay. This can't be undone.")
        }
        .sheet(isPresented: $showQuick) {
            QuickProfileSheet { id in
                if let id { selection = id } else { newProfile() }
            }
            .environment(state)
        }
    }

    private func newProfile() {
        let p = state.profiles.add()
        selection = p.id
        if state.settings.activeProfileID == nil { state.settings.activeProfileID = p.id }
    }

    private func delete(_ id: UUID) {
        state.profiles.delete(id)
        if state.settings.activeProfileID == id { state.settings.activeProfileID = state.profiles.profiles.first?.id }
        if selection == id { selection = state.profiles.profiles.first?.id }
    }
}

/// The parts of a profile, shown one at a time in the editor.
enum ProfileSection: String, CaseIterable, Identifiable {
    case basics, resume, job, stories, documents, ready, prep
    var id: String { rawValue }

    func title(_ p: Profile) -> String {
        switch self {
        case .basics: "Basics"
        case .resume: "Resume"
        case .job: "Job & Company"
        case .stories: p.stories.isEmpty ? "Stories" : "Stories \(p.stories.count)"
        case .documents: "Documents"
        case .ready where p.readyNeedsRefresh: "Review Ready Answers"
        case .prep where p.prepNeedsRefresh: "Review Prep"
        case .ready: p.readyAnswers.isEmpty ? "Ready Answers" : "Ready Answers \(p.readyAnswers.count)"
        case .prep: "Prep"
        }
    }
}

struct ProfileEditor: View {
    @Environment(AppState.self) private var state
    @Local private var section: ProfileSection
    @Local private var draft: Profile?
    @Local private var base: Profile?
    @Local private var dirty = false
    @Local private var saveTask: Task<Void, Never>?
    let id: UUID
    /// Asks the profile list to confirm and delete this profile.
    var onDelete: () -> Void

    init(id: UUID, section: ProfileSection = .basics, onDelete: @escaping () -> Void = {}) {
        self.id = id
        self.onDelete = onDelete
        _section = Local(wrappedValue: section)
    }

    var body: some View {
        let profile = binding
        VStack(spacing: 0) {
            HStack {
                TextField("Profile name", text: profile.name).font(.title2.weight(.semibold)).textFieldStyle(.plain)
                Spacer()
                if state.settings.activeProfileID == id {
                    Label("Active", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Use for interviews") { state.settings.activeProfileID = id }
                        .disabled(state.isRunning)
                        .help(state.isRunning ? "Stop the session to switch profiles" : "Use this profile for the next interview")
                }
                let inUse = state.isRunning && state.settings.activeProfileID == id
                Button(role: .destructive) { onDelete() } label: { Label("Delete", systemImage: "trash") }
                    .disabled(inUse)
                    .help(inUse ? "This profile is in use by the running interview" : "Delete this profile")
            }
            .padding()
            SectionTabs(items: ProfileSection.allCases, selection: $section) { $0.title(profile.wrappedValue) }
                .padding(.horizontal).padding(.bottom, 10)
            Divider()
            Group {
                switch section {
                case .basics: BasicsTab(profile: profile)
                case .resume: ResumeTab(profile: profile)
                case .job: JobTab(profile: profile)
                case .stories: StoriesTab(profile: profile)
                case .documents: DocsTab(profile: profile)
                case .ready: ReadyTab(id: id, profile: profile, flush: flushSave)
                case .prep: PrepTab(profile: profile, flush: flushSave)
                }
            }
            .padding(section == .basics ? EdgeInsets() : EdgeInsets(top: 4, leading: 20, bottom: 16, trailing: 20))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            let loaded = state.profiles.profile(id)
            draft = loaded
            base = loaded
            dirty = false
            applyRequestedSection()
        }
        .onChange(of: state.requestedProfileSection) { _, _ in applyRequestedSection() }
        .onChange(of: state.profiles.profile(id)) { _, updated in
            if let updated {
                if dirty, let currentDraft = draft, let currentBase = base {
                    draft = updated.mergingEdits(from: currentDraft, since: currentBase)
                    base = updated
                } else if updated != draft {
                    draft = updated
                    base = updated
                }
            }
        }
        .onChange(of: section) { flushSave() }
        .onDisappear { flushSave() }
        .onReceive(NotificationCenter.default.publisher(for: .iViewFlushPendingSaves)) { _ in flushSave() }
        .task(id: id) { await state.checkPreparationHistory(for: id) }
    }

    private func applyRequestedSection() {
        guard let requested = state.requestedProfileSection else { return }
        section = requested
        state.requestedProfileSection = nil
    }

    private var binding: Binding<Profile> {
        Binding(
            get: { draft ?? state.profiles.profile(id) ?? Profile() },
            set: { updated in
                draft = updated
                dirty = true
                saveTask?.cancel()
                saveTask = Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    flushSave()
                }
            }
        )
    }

    private func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        guard dirty, let currentDraft = draft else { return }
        dirty = false
        guard let latest = state.profiles.profile(id) else { return }
        let merged = latest.mergingEdits(from: currentDraft, since: base ?? currentDraft)
        draft = merged
        base = merged
        state.profiles.update(merged)
    }
}

// MARK: Tabs

private struct BasicsTab: View {
    @Binding var profile: Profile
    var body: some View {
        Form {
            Section("Interview") {
                TextField("Your name", text: $profile.candidateName, prompt: Text("As you introduce yourself"))
                TextField("Target role", text: $profile.targetRole, prompt: Text("e.g. Senior iOS Engineer"))
                TextField("Company", text: $profile.company, prompt: Text("e.g. Globex"))
                Picker("Stage", selection: $profile.stage) {
                    ForEach(InterviewStage.allCases) { Text($0.label).tag($0) }
                }
            }
            Section {
                TextField("City", text: $profile.city, prompt: Text("e.g. Berlin"))
                TextField("State or region", text: $profile.region, prompt: Text("Optional"))
                TextField("Country", text: $profile.country, prompt: Text("e.g. Germany"))
                TimeZonePicker(city: profile.city, region: profile.region, country: profile.country, timeZone: $profile.timeZone)
            } header: {
                Text("Where you are")
            } footer: {
                Text("For small talk: \"where are you based?\", the time there, today's weather. The time zone follows the place unless you pick one. Weather is looked up for this city when a session starts (Settings → Privacy & Data).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                TextField("Salary expectation", text: $profile.screening.salary, prompt: Text("e.g. 70–80k base, flexible on equity"))
                TextField("Currency", text: $profile.screening.salaryCurrency, prompt: Text("e.g. EUR"))
                Picker("Gross or net", selection: $profile.screening.salaryBasis) {
                    ForEach(PayBasis.allCases) { Text($0.label).tag($0) }
                }
                Picker("Salary period", selection: $profile.screening.salaryPeriod) {
                    ForEach(PayPeriod.allCases) { Text($0.label).tag($0) }
                }
                ForEach(ScreeningFacts.fields, id: \.key) { f in
                    TextField(f.label, text: $profile.screening[dynamicMember: f.path], prompt: Text("e.g. \(f.example)"))
                }
                TextField("Other logistics", text: $profile.logistics, prompt: Text("Location, remote or relocation, visa"))
                TextField("Why you're looking", text: $profile.whyLeaving, prompt: Text("What you're after next, and why now"), axis: .vertical)
            } header: {
                Text("Screening answers")
            } footer: {
                Text("The copilot states these exactly as written and never makes them up: with one left empty, it answers without naming a figure or date.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Instructions for this profile") {
                TextEditor(text: $profile.customInstructions).frame(minHeight: 70)
            }
        }
        .formStyle(.grouped)
    }
}

/// The profile's time zone: automatic (from the place) or one picked from the list.
private struct TimeZonePicker: View {
    let city: String
    let region: String
    let country: String
    @Binding var timeZone: String
    private static let zones = TimeZone.knownTimeZoneIdentifiers.sorted()

    var body: some View {
        var auto = Profile()
        auto.city = city
        auto.region = region
        auto.country = country
        let resolved = LocalFacts(profile: auto)
        let autoLabel = resolved.isEmpty ? "Automatic: this Mac's (\(TimeZone.current.identifier))"
            : resolved.zone.map { "Automatic: \($0.identifier)\(resolved.timeZoneIsGuess ? " (main zone; set yours)" : "")" }
            ?? "Automatic: unknown (add a country or pick one)"
        return Picker("Time zone", selection: $timeZone) {
            Text(autoLabel).tag("")
            Divider()
            ForEach(Self.zones, id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ")).tag($0) }
        }
    }
}

private struct ProfileImportButton: View {
    let title: String
    @Binding var error: String?
    let apply: @MainActor (String, String) -> Void
    @Local private var importing = false
    @Local private var importTask: Task<Void, Never>?

    var body: some View {
        Button(importing ? "Importing…" : title) { importFile() }
            .disabled(importing)
            .onDisappear { importTask?.cancel() }
    }

    private func importFile() {
        guard let url = DocumentImporter.pickURL() else { return }
        importing = true
        error = nil
        importTask?.cancel()
        importTask = Task {
            defer { importing = false }
            do {
                let text = try await DocumentImporter.textAsync(from: url)
                guard !Task.isCancelled else { return }
                apply(url.lastPathComponent, text)
            } catch is CancellationError {
                return
            } catch let err {
                error = err.localizedDescription
            }
        }
    }
}

private struct ResumeTab: View {
    @Binding var profile: Profile
    @Local private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ProfileImportButton(title: "Import resume…", error: $error) { name, text in
                    profile.resumeText = text
                    profile.resumeFileName = name
                    ResumeFacts.parse(text).apply(to: &profile) // fills empty basics only
                }
                if let f = profile.resumeFileName { Text(f).foregroundStyle(.secondary) }
                Spacer()
                Text("\(profile.resumeText.split(whereSeparator: \.isWhitespace).count) words").foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            TextArea(text: $profile.resumeText, placeholder: "Import a PDF, DOCX or text file, or paste your resume here.",
                     minHeight: 200, maxHeight: .infinity)
        }
        .padding(.top, 8)
    }
}

private struct JobTab: View {
    @Binding var profile: Profile
    @Local private var fetching = false
    @Local private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Job posting URL", text: $profile.jdSourceURL).textFieldStyle(.roundedBorder)
                Button(fetching ? "Fetching…" : "Fetch") { fetch() }.disabled(fetching || profile.jdSourceURL.isEmpty)
                ProfileImportButton(title: "Import file…", error: $error) { _, text in
                    profile.jobDescription = text
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            Text("Job description").font(.headline).padding(.top, 4)
            TextArea(text: $profile.jobDescription,
                     placeholder: "Paste the job description, or fetch it from the posting's link above.",
                     minHeight: 160, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text("About the company").font(.headline)
                Text("Mission, products, values, recent news, your interviewers' names.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            TextArea(text: $profile.companyNotes, placeholder: "What you know about the company and the people you'll meet.",
                     minHeight: 90, maxHeight: 160)
        }
        .padding(.top, 8)
    }

    private func fetch() {
        fetching = true
        error = nil
        let url = profile.jdSourceURL
        Task {
            do { profile.jobDescription = try await DocumentImporter.text(fromWeb: url) } catch {
                self.error = error.localizedDescription
            }
            fetching = false
        }
    }
}

private struct StoriesTab: View {
    @Binding var profile: Profile
    @Local private var pendingDelete: Story?

    var body: some View {
        if profile.stories.isEmpty {
            EmptySection(symbol: "book.pages", title: "No stories yet",
                         message: "STAR stories the copilot draws on for behavioral answers. Add your own, or generate them with the prep pack (Prep).") {
                Button("Add Story") { profile.stories.insert(Story(), at: 0) }
            }
        } else {
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("STAR stories the copilot draws on for behavioral answers. Prep can generate these from your resume.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Add story") { profile.stories.insert(Story(), at: 0) }
            }
            List {
                ForEach($profile.stories) { $story in
                    StoryRow(story: $story) { pendingDelete = story }
                }
            }
        }
        .padding(.top, 8)
        .confirmationDialog("Delete story “\(pendingDelete?.title ?? "")”?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let s = pendingDelete { profile.stories.removeAll { $0.id == s.id } }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        }
    }
}

private struct StoryRow: View {
    @Binding var story: Story
    var onDelete: () -> Void
    @Local private var tagsText = ""
    @FocusState private var editingTags: Bool

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                field("Situation", $story.situation)
                field("Task", $story.task)
                field("Action", $story.action)
                field("Result", $story.result)
                TextField("Tags (comma separated)", text: $tagsText)
                    .focused($editingTags)
                    .onChange(of: editingTags) { _, editing in
                        if !editing { commitTags() }
                    }
                    .onSubmit { commitTags() }
                    .onChange(of: tagsText) {
                        story.tags = Self.parseTags(tagsText)
                    }
                HStack {
                    Toggle("Invented", isOn: $story.invented)
                    Spacer()
                    Button("Delete", role: .destructive) { onDelete() }
                }
            }
            .padding(.vertical, 4)
        } label: {
            HStack {
                TextField("Title", text: $story.title).font(.headline)
                if story.invented { Text("invented").font(.caption).foregroundStyle(.orange) }
            }
        }
        .onAppear { tagsText = story.tags.joined(separator: ", ") }
        .onChange(of: story.tags) { _, tags in
            if !editingTags && Self.parseTags(tagsText) != tags {
                tagsText = tags.joined(separator: ", ")
            }
        }
    }

    private func commitTags() {
        let parsed = Self.parseTags(tagsText)
        story.tags = parsed
        tagsText = parsed.joined(separator: ", ")
    }

    private static func parseTags(_ s: String) -> [String] {
        s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: text, axis: .vertical).textFieldStyle(.roundedBorder)
        }
    }
}

private struct DocsTab: View {
    @Binding var profile: Profile
    @Local private var error: String?
    @Local private var pendingRemove: ContextDoc?

    var body: some View {
        if profile.extraDocs.isEmpty {
            VStack {
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
                EmptySection(symbol: "doc.on.doc", title: "No documents yet",
                             message: "Extra context the copilot can use: prepared answers, project write-ups, performance reviews, portfolio notes.") {
                    HStack {
                        importButton
                        Button("New Note") { newNote() }
                    }
                }
            }
        } else {
            list
        }
    }

    private var importButton: some View {
        ProfileImportButton(title: "Import File…", error: $error) { name, text in
            profile.extraDocs.append(ContextDoc(name: name, text: text))
        }
    }

    private func newNote() { profile.extraDocs.append(ContextDoc(name: "Note", text: "")) }

    private var list: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Extra context: prepared answers, project write-ups, performance reviews, portfolio notes.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                importButton
                Button("New Note") { newNote() }
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            List {
                ForEach($profile.extraDocs) { $doc in
                    DisclosureGroup {
                        TextArea(text: $doc.text, placeholder: "Write or paste the note here.", minHeight: 140)
                        Button("Remove", role: .destructive) { pendingRemove = doc }
                    } label: {
                        TextField("Name", text: $doc.name)
                    }
                }
            }
        }
        .padding(.top, 8)
        .confirmationDialog("Remove “\(pendingRemove?.name ?? "")”?", isPresented: Binding(
            get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let d = pendingRemove { profile.extraDocs.removeAll { $0.id == d.id } }
                pendingRemove = nil
            }
            Button("Cancel", role: .cancel) { pendingRemove = nil }
        }
    }
}

private struct PrepTab: View {
    @Environment(AppState.self) private var state
    @Binding var profile: Profile
    var flush: () -> Void = {}
    @Local private var generating = false
    @Local private var received = 0
    @Local private var error: String?

    var body: some View {
        if profile.prep == nil && !generating {
            VStack {
                if let error { Text(error).foregroundStyle(.red).font(.caption).textSelection(.enabled) }
                EmptySection(symbol: "sparkles.rectangle.stack", title: "No prep pack yet",
                             message: profile.isEmpty
                                ? "Add a resume or job description first. The prep pack then gives you a pitch, a gap analysis against the job, likely questions with answers, questions to ask and salary talking points."
                                : "A pitch, a gap analysis against the job, likely questions with answers, questions to ask and salary talking points. It also adds STAR stories from your resume.") {
                    Button("Generate Prep Pack") { generate() }
                        .buttonStyle(.borderedProminent)
                        .disabled(profile.isEmpty)
                }
            }
        } else {
            pack
        }
    }

    private var pack: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(generating ? "Generating… \(received / 1000)k chars" : (profile.prep == nil ? "Generate prep pack" : "Refresh Prep Pack")) {
                    generate()
                }
                .disabled(generating || profile.isEmpty)
                if profile.isEmpty { Text("Add a resume or job description first.").foregroundStyle(.secondary) }
                Spacer()
                if let p = profile.prep {
                    Text("Generated \(p.generatedAt.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption).textSelection(.enabled) }
            if profile.prepNeedsRefresh { Text("Profile inputs changed since this prep pack was prepared.").foregroundStyle(.orange) }
            HStack(spacing: 12) {
                Label("from your documents", systemImage: "circle.fill").foregroundStyle(Color(red: 0.1, green: 0.42, blue: 0.85))
                Label("invented", systemImage: "circle.fill").foregroundStyle(Color(red: 0.85, green: 0.45, blue: 0.0))
            }
            .font(.caption)
            if let prep = profile.prep {
                PrepContent(prep: Binding(get: { profile.prep ?? prep }, set: { profile.prep = $0 }))
            }
        }
        .padding(.top, 8)
    }

    private func generate() {
        flush()
        generating = true
        error = nil
        received = 0
        let gen = PrepGenerator(llm: state.llm, answer: state.settings.answer, language: state.settings.language)
        let snapshot = profile
        Task {
            do {
                let (pack, stories) = try await gen.generate(for: snapshot) { received = $0 }
                guard var p = state.profiles.profile(snapshot.id) else { generating = false; return }
                guard PrepGenerator.source(p) == PrepGenerator.source(snapshot), p.prep == snapshot.prep else {
                    error = "The profile changed during generation. Generate again to use your edits."
                    generating = false
                    return
                }
                p.prep = pack
                // Keep the user's own stories; add generated ones that don't duplicate titles.
                let titles = Set(p.stories.map { $0.title.lowercased() })
                p.stories += stories.filter { !titles.contains($0.title.lowercased()) }
                p.prepSourceHash = PrepGenerator.fingerprint(p)
                state.profiles.update(p)
            } catch {
                self.error = error.localizedDescription
            }
            generating = false
        }
    }
}

private struct PrepContent: View {
    @Binding var prep: PrepPack

    var body: some View {
        List {
            Section("Tell me about yourself") {
                MarkedTextView.window(prep.pitch)
            }
            Section("Gap analysis") {
                ForEach(prep.gapAnalysis) { g in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(g.requirement).font(.headline)
                            Spacer()
                            Text(g.status.uppercased()).font(.caption.bold()).foregroundStyle(color(g.status))
                        }
                        Text("Evidence: \(g.evidence)").font(.caption).foregroundStyle(.secondary)
                        MarkedTextView.window(g.bridge, size: 12)
                    }
                    .padding(.vertical, 2)
                }
            }
            let stages = Array(Set(prep.questions.map(\.stage))).sorted()
            ForEach(stages, id: \.self) { stage in
                Section("Likely questions · \(stage.capitalized)") {
                    ForEach($prep.questions.filter { $0.wrappedValue.stage == stage }) { $qa in
                        DisclosureGroup {
                            TextArea(text: $qa.answer, minHeight: 90)
                            MarkedTextView.window(qa.answer, size: 12)
                        } label: {
                            Text(qa.question).font(.system(size: 13, weight: .medium))
                        }
                    }
                }
            }
            Section("Questions to ask them") {
                ForEach(Array(prep.questionsToAsk.enumerated()), id: \.offset) { _, q in Text("• \(q)") }
            }
            Section("Compensation") {
                ForEach(Array(prep.salaryTalkingPoints.enumerated()), id: \.offset) { _, s in MarkedTextView.window("• \(s)", size: 12) }
            }
            Section("Story Ledger seed (\(prep.ledger.count))") {
                ForEach(prep.ledger) { f in
                    HStack(alignment: .top) {
                        Text(f.invented ? "invented" : "real").font(.caption)
                            .foregroundStyle(f.invented ? .orange : .blue).frame(width: 54, alignment: .leading)
                        Text("**\(f.topic):** \(f.detail)")
                    }
                    .font(.system(size: 12))
                }
            }
        }
    }

    private func color(_ status: String) -> Color {
        switch status.lowercased() {
        case "strong": .green
        case "gap": .red
        default: .orange
        }
    }
}

/// Prepared answers by interview phase, shown in the overlay's Ready panel and used instantly
/// when a question matches.
private struct ReadyTab: View {
    @Environment(AppState.self) private var state
    let id: UUID
    @Binding var profile: Profile
    var flush: () -> Void = {}

    var body: some View {
        if profile.readyAnswers.isEmpty && !state.readyInProgress.contains(id) {
            EmptySection(symbol: "text.bubble", title: "No ready answers yet",
                         message: (profile.isEmpty ? "Add a resume first. " : "")
                            + "Short answers for questions that come up in almost every interview, and the ones that catch people off guard. They show instantly when a question matches.") {
                HStack {
                    Button("Generate Ready Answers") { flush(); state.generateReadyAnswers(for: id) }
                        .buttonStyle(.borderedProminent)
                        .disabled(profile.isEmpty)
                    Button("Add One") { profile.readyAnswers.append(ReadyAnswer(phase: .curveballs, prompt: "", answer: "")) }
                }
            }
        } else {
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(state.readyInProgress.contains(id) ? "Generating…" : (profile.readyAnswers.isEmpty ? "Generate ready answers" : "Refresh Ready Answers")) {
                    flush()
                    state.generateReadyAnswers(for: id)
                }
                .disabled(state.readyInProgress.contains(id) || profile.isEmpty)
                if profile.isEmpty { Text("Add a resume first.").foregroundStyle(.secondary) }
                Spacer()
                Button("Add") { profile.readyAnswers.append(ReadyAnswer(phase: .curveballs, prompt: "", answer: "")) }
            }
            if profile.readyNeedsRefresh { Text("Profile inputs changed since these answers were prepared.").foregroundStyle(.orange) }
            Text("Short answers for questions that come up in almost every interview, and the ones that catch people off guard. Your location, local time and today's weather are added live during a session. Edit anything; a question that matches one of these shows its answer instantly.")
                .font(.caption).foregroundStyle(.secondary)
            List {
                ForEach(InterviewPhase.allCases) { phase in
                    let items = profile.readyAnswers.filter { $0.phase == phase }
                    if !items.isEmpty {
                        Section(phase.label) {
                            ForEach(items) { item in
                                ReadyAnswerRow(
                                    prompt: readyBinding(item.id, \.prompt, default: ""),
                                    phase: readyBinding(item.id, \.phase, default: .curveballs),
                                    answer: readyBinding(item.id, \.answer, default: ""),
                                    onDelete: { profile.readyAnswers.removeAll { $0.id == item.id } }
                                )
                            }
                        }
                    }
                }
            }
        }
        .padding(.top, 8)
    }

    private func readyBinding<T>(_ itemID: UUID, _ keyPath: WritableKeyPath<ReadyAnswer, T>, default fallback: T) -> Binding<T> {
        Binding(
            get: { profile.readyAnswers.first(where: { $0.id == itemID })?[keyPath: keyPath] ?? fallback },
            set: { value in
                guard let idx = profile.readyAnswers.firstIndex(where: { $0.id == itemID }) else { return }
                profile.readyAnswers[idx][keyPath: keyPath] = value
            }
        )
    }
}

private struct ReadyAnswerRow: View {
    @Binding var prompt: String
    @Binding var phase: InterviewPhase
    @Binding var answer: String
    var onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("Question", text: $prompt).font(.system(size: 12, weight: .semibold))
                Picker("", selection: $phase) {
                    ForEach(InterviewPhase.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize()
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
            }
            TextField("Answer", text: $answer, axis: .vertical).lineLimit(1...14)
        }
        .padding(.vertical, 2)
    }
}
