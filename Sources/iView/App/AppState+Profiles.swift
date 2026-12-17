import Foundation

/// Profile work that runs in the background: ready answers (and quick profile creation).
extension AppState {
    /// Earlier builds saved the material without its input hash. The earliest session
    /// with the same material gives us a known profile it was already being used with.
    func checkPreparationHistory(for id: UUID) async {
        guard let original = profiles.profile(id) else { return }
        let checkReady = original.readySourceHash == nil && !original.readyAnswers.isEmpty
        let checkPrep = original.prepSourceHash == nil && original.prep != nil
        guard checkReady || checkPrep else { return }
        let rounds = sessions.sessions.filter { $0.profileID == id }.sorted { $0.startedAt < $1.startedAt }.map(\.id)
        let lookup = Task.detached(priority: .utility) {
            var ready: String?
            var prep: String?
            for round in rounds {
                if Task.isCancelled { break }
                guard let past = TraceTimeline.load(round).profile, past.id == id else { continue }
                if checkReady, ready == nil, past.readyAnswers == original.readyAnswers {
                    ready = ReadyAnswers.fingerprint(past)
                }
                if checkPrep, prep == nil, past.prep == original.prep {
                    prep = PrepGenerator.fingerprint(past)
                }
                if (!checkReady || ready != nil) && (!checkPrep || prep != nil) { break }
            }
            return (ready, prep)
        }
        let (ready, prep) = await withTaskCancellationHandler {
            await lookup.value
        } onCancel: { lookup.cancel() }
        guard !Task.isCancelled, var current = profiles.profile(id), current == original else { return }
        if let ready { current.readySourceHash = ready }
        if let prep { current.prepSourceHash = prep }
        if ready != nil || prep != nil { profiles.update(current) }
    }

    /// Generates the profile's ready answers (one main-model call) and saves them.
    func generateReadyAnswers(for id: UUID) {
        guard let profile = profiles.profile(id), !profile.isEmpty, !readyInProgress.contains(id) else { return }
        readyInProgress.insert(id)
        let llm = self.llm
        let settings = self.settings
        Task {
            defer { readyInProgress.remove(id) }
            do {
                let answers = try await ReadyAnswers.generate(profile: profile, settings: settings, llm: llm)
                guard var p = profiles.profile(id) else { return }
                guard ReadyAnswers.source(p) == ReadyAnswers.source(profile), p.readyAnswers == profile.readyAnswers else {
                    show(.info, "The profile changed while ready answers were generating. Generate again to use your edits.")
                    return
                }
                p.readyAnswers = answers
                p.readySourceHash = ReadyAnswers.fingerprint(p)
                profiles.update(p)
            } catch {
                show(.error, "Ready answers failed: \(error.localizedDescription)")
            }
        }
    }

    /// Generates the profile's prep pack (one main-model call) and merges STAR stories.
    func generatePrepPack(for id: UUID) {
        guard let snapshot = profiles.profile(id), !snapshot.isEmpty, prepInProgress[id] == nil else { return }
        prepInProgress[id] = 0
        prepErrors[id] = nil
        let gen = PrepGenerator(llm: llm, answer: settings.answer, language: settings.language)
        Task {
            defer { prepInProgress[id] = nil }
            var lastReported = 0
            var lastReportTime = Date.distantPast
            do {
                let (pack, stories) = try await gen.generate(for: snapshot) { chars in
                    let now = Date()
                    if chars - lastReported >= 500 || now.timeIntervalSince(lastReportTime) >= 0.25 {
                        lastReported = chars
                        lastReportTime = now
                        self.prepInProgress[id] = chars
                    }
                }
                guard var p = profiles.profile(snapshot.id) else { return }
                guard PrepGenerator.source(p) == PrepGenerator.source(snapshot), p.prep == snapshot.prep else {
                    prepErrors[id] = "The profile changed during generation. Generate again to use your edits."
                    return
                }
                p.prep = pack
                let titles = Set(p.stories.map { $0.title.lowercased() })
                p.stories += stories.filter { !titles.contains($0.title.lowercased()) }
                p.prepSourceHash = PrepGenerator.fingerprint(p)
                profiles.update(p)
            } catch {
                prepErrors[id] = error.localizedDescription
            }
        }
    }

    /// Creates a profile from a resume (plus optional job text and extra material), makes it the
    /// active one (unless an interview is running), then fills its basics and ready answers in the background.
    @discardableResult
    func createQuickProfile(resume: (name: String, text: String), job: String, jobURL: String,
                            extras: [(name: String, text: String)], notes: String) -> UUID {
        var draft = ProfileAutofill.draft(resume: resume, job: job, extras: extras, notes: notes)
        draft.jdSourceURL = jobURL.trimmingCharacters(in: .whitespaces)
        // Name, headline and place straight from the resume header: there even if no model works.
        ResumeFacts.parse(resume.text).apply(to: &draft)
        let p = profiles.add(draft)
        if !isRunning { settings.activeProfileID = p.id }
        setupInProgress.insert(p.id)
        let llm = self.llm
        Task {
            defer { setupInProgress.remove(p.id) }
            if !p.jdSourceURL.isEmpty, p.jobDescription.isEmpty {
                do {
                    let text = try await DocumentImporter.text(fromWeb: p.jdSourceURL)
                    if var current = profiles.profile(p.id), current.jobDescription.isEmpty {
                        current.jobDescription = text
                        profiles.update(current)
                    }
                } catch {
                    Log.warning(.app, "Job page import failed: \(error.localizedDescription)")
                    show(.warning, "Couldn't fetch the job posting: \(error.localizedDescription)")
                }
            }
            if let current = profiles.profile(p.id) {
                var fields: ProfileAutofill.Fields?
                do {
                    fields = try await ProfileAutofill.extract(from: current, llm: llm)
                } catch {
                    Log.warning(.app, "Profile autofill failed")
                    show(.warning, "Read your name and location from the resume, but couldn't fill the rest: \(error.localizedDescription)")
                }
                guard var updated = profiles.profile(p.id) else { return }
                if let fields { ProfileAutofill.apply(fields, to: &updated) }
                if updated.name == Profile().name {
                    let base = (resume.name as NSString).deletingPathExtension
                    let named = [updated.candidateName, updated.targetRole].filter { !$0.isEmpty }.joined(separator: " – ")
                    updated.name = !named.isEmpty ? named : base.isEmpty ? updated.name : base
                }
                profiles.update(updated)
            }
            generateReadyAnswers(for: p.id)
        }
        return p.id
    }
}
