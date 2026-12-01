import Foundation

/// Profile work that runs in the background: ready answers (and quick profile creation).
extension AppState {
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
                p.readyAnswers = answers
                profiles.update(p)
            } catch {
                show(.error, "Ready answers failed: \(error.localizedDescription)")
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
        let p = profiles.add(draft)
        if !isRunning { settings.activeProfileID = p.id }
        setupInProgress.insert(p.id)
        let llm = self.llm
        Task {
            defer { setupInProgress.remove(p.id) }
            if !p.jdSourceURL.isEmpty, p.jobDescription.isEmpty, let text = try? await DocumentImporter.text(fromWeb: p.jdSourceURL) {
                if var current = profiles.profile(p.id) { current.jobDescription = text; profiles.update(current) }
            }
            if let current = profiles.profile(p.id) {
                var updated = current
                do {
                    ProfileAutofill.apply(try await ProfileAutofill.extract(from: current, llm: llm), to: &updated)
                } catch {
                    Log.warning(.app, "Profile autofill failed: \(error.localizedDescription)")
                }
                if updated.name == Profile().name {
                    let base = (resume.name as NSString).deletingPathExtension
                    if !base.isEmpty { updated.name = base }
                }
                profiles.update(updated)
            }
            generateReadyAnswers(for: p.id)
        }
        return p.id
    }
}
