import SwiftUI
import UniformTypeIdentifiers

/// One-step profile: drop a resume, optionally a job description (text, link or file) and anything
/// else. iView fills in the rest (name, role, company, location) and writes the ready answers.
struct QuickProfileSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    /// Called with the new profile's id (nil = start a blank profile instead).
    let onCreate: (UUID?) -> Void

    @Local private var resume: ImportedFile?
    @Local private var resumePaste = ""
    @Local private var job = ""
    @Local private var jobFile: ImportedFile?
    @Local private var extras: [ImportedFile] = []
    @Local private var notes = ""
    @Local private var error: String?
    @Local private var importingCount = 0

    struct ImportedFile: Identifiable, Equatable, Sendable {
        var id = UUID()
        var name: String
        var text: String
    }

    private var hasResume: Bool {
        resume != nil || !resumePaste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New profile").font(.title2.weight(.semibold))
            Text("Drop or paste your resume. Add the job description and anything else if you have them; iView fills in the rest and prepares your ready answers.")
                .font(.callout).foregroundStyle(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("Resume", required: true) {
                        VStack(alignment: .leading, spacing: 6) {
                            DropZone(prompt: "Drop your resume here (PDF, Word, text…)", files: resume.map { [$0] } ?? [],
                                     onFiles: { resume = $0.first; if $0.count > 1 { extras += $0.dropFirst() } },
                                     onRemove: { _ in resume = nil }, allowsMultiple: true, importingCount: $importingCount, report: report)
                            if resume == nil {
                                TextArea(text: $resumePaste, placeholder: "…or paste your resume text here", minHeight: 70, maxHeight: 110)
                            }
                        }
                    }

                    section("Job description", required: false) {
                        VStack(alignment: .leading, spacing: 6) {
                            TextArea(text: $job, placeholder: "Paste the job description or a link to the posting", minHeight: 80, maxHeight: 80)
                            DropZone(prompt: "…or drop a file", files: jobFile.map { [$0] } ?? [], onFiles: { jobFile = $0.first },
                                     onRemove: { _ in jobFile = nil }, allowsMultiple: false, compact: true, importingCount: $importingCount, report: report)
                        }
                    }

                    section("Anything else", required: false) {
                        VStack(alignment: .leading, spacing: 6) {
                            DropZone(prompt: "Drop notes, project write-ups, the recruiter's email…", files: extras,
                                     onFiles: { extras += $0 }, onRemove: { f in extras.removeAll { $0.id == f.id } },
                                     allowsMultiple: true, compact: true, importingCount: $importingCount, report: report)
                            TextArea(text: $notes, placeholder: "Or type a note, e.g. \"second round, system design, with the team lead\"",
                                     minHeight: 44, maxHeight: 80)
                        }
                    }
                }
            }

            if let error { Text(error).font(.caption).foregroundStyle(.red) }

            HStack {
                Button("Start blank instead") { dismiss(); onCreate(nil) }.buttonStyle(.link)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create profile") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasResume || importingCount > 0)
            }
        }
        .padding(20)
        .frame(width: 560)
        .frame(minHeight: 440, maxHeight: 620)
    }

    private func section<Content: View>(_ title: String, required: Bool, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title).font(.headline)
                if !required { Text("optional").font(.caption).foregroundStyle(.secondary) }
            }
            content()
        }
    }

    private func report(_ message: String?) { error = message }

    private func create() {
        let trimmedPaste = resumePaste.trimmingCharacters(in: .whitespacesAndNewlines)
        guard resume != nil || !trimmedPaste.isEmpty else { return }
        let chosenResume = resume.map { ($0.name, $0.text) } ?? ("Resume.txt", trimmedPaste)
        let typed = job.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLink = !typed.contains("\n") && (typed.hasPrefix("http://") || typed.hasPrefix("https://"))
        let jobText = [isLink ? "" : typed, jobFile?.text ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let id = state.createQuickProfile(resume: chosenResume, job: jobText, jobURL: isLink ? typed : "",
                                          extras: extras.map { ($0.name, $0.text) }, notes: notes)
        dismiss()
        onCreate(id)
    }
}

/// A drop target that also opens a file picker on click; reads each file's text on import.
private struct DropZone: View {
    let prompt: String
    let files: [QuickProfileSheet.ImportedFile]
    let onFiles: ([QuickProfileSheet.ImportedFile]) -> Void
    let onRemove: (QuickProfileSheet.ImportedFile) -> Void
    var allowsMultiple: Bool
    var compact = false
    @Binding var importingCount: Int
    let report: (String?) -> Void
    @Local private var targeted = false
    @Local private var loadingCount = 0
    @Local private var activeTasks: [UUID: Task<Void, Never>] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { pick() } label: {
                HStack {
                    Image(systemName: "doc.badge.plus")
                    Text(prompt)
                    Spacer()
                    if loadingCount > 0 {
                        ProgressView().controlSize(.small)
                        Text("Reading…").foregroundStyle(.secondary)
                    } else {
                        Text("Choose…").foregroundStyle(.secondary)
                    }
                }
                .padding(compact ? 8 : 16)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 8).fill(targeted ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5]))
                    .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.4)))
            }
            .buttonStyle(.plain)
            .dropDestination(for: URL.self) { urls, _ in
                let targets = allowsMultiple ? urls : Array(urls.prefix(1))
                guard !targets.isEmpty else { return false }
                load(targets)
                return true
            } isTargeted: { targeted = $0 }
            .onDisappear {
                for task in activeTasks.values { task.cancel() }
            }
            ForEach(files) { f in
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(f.name).lineLimit(1)
                    Text("\(f.text.count) characters").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { onRemove(f) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless)
                }
                .font(.callout)
            }
        }
    }

    private func pick() {
        Task {
            let urls = await DocumentImporter.pickURLs(allowsMultiple: allowsMultiple)
            load(urls)
        }
    }

    private func load(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        loadingCount += 1
        importingCount += 1
        let taskID = UUID()
        activeTasks[taskID] = Task {
            defer {
                activeTasks[taskID] = nil
                loadingCount -= 1
                importingCount -= 1
            }
            var loaded: [QuickProfileSheet.ImportedFile] = []
            var failed: [String] = []
            for url in urls {
                if Task.isCancelled { break }
                do {
                    let text = try await DocumentImporter.textAsync(from: url)
                    loaded.append(.init(name: url.lastPathComponent, text: text))
                } catch is CancellationError {
                    break
                } catch {
                    failed.append(error.localizedDescription)
                }
            }
            guard !Task.isCancelled else { return }
            if !loaded.isEmpty { onFiles(loaded) }
            report(failed.isEmpty ? nil : failed.joined(separator: " "))
        }
    }
}
