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
}
