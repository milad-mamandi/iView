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
    @Local private var job = ""
    @Local private var jobFile: ImportedFile?
    @Local private var extras: [ImportedFile] = []
    @Local private var notes = ""
    @Local private var error: String?

    struct ImportedFile: Identifiable, Equatable {
        var id = UUID()
        var name: String
        var text: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New profile").font(.title2.weight(.semibold))
            Text("Drop your resume. Add the job description and anything else if you have them; iView fills in the rest and prepares your ready answers.")
                .font(.callout).foregroundStyle(.secondary)

            section("Resume", required: true) {
                DropZone(prompt: "Drop your resume here (PDF, Word, text…)", files: resume.map { [$0] } ?? [],
                         onFiles: { resume = $0.first; if $0.count > 1 { extras += $0.dropFirst() } },
                         onRemove: { _ in resume = nil }, allowsMultiple: false, report: report)
            }

            section("Job description", required: false) {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $job)
                        .font(.system(size: 12))
                        .frame(height: 70)
                        .overlay(alignment: .topLeading) {
                            if job.isEmpty {
                                Text("Paste the job description or a link to the posting").foregroundStyle(.tertiary).padding(6).allowsHitTesting(false)
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                    DropZone(prompt: "…or drop a file", files: jobFile.map { [$0] } ?? [], onFiles: { jobFile = $0.first },
                             onRemove: { _ in jobFile = nil }, allowsMultiple: false, compact: true, report: report)
                }
            }

            section("Anything else", required: false) {
                VStack(alignment: .leading, spacing: 6) {
                    DropZone(prompt: "Drop notes, project write-ups, the recruiter's email…", files: extras,
                             onFiles: { extras += $0 }, onRemove: { f in extras.removeAll { $0.id == f.id } },
                             allowsMultiple: true, compact: true, report: report)
                    TextField("Or type a note (e.g. \"second round, system design, with the team lead\")", text: $notes, axis: .vertical)
                        .lineLimit(1...4)
                }
            }

            if let error { Text(error).font(.caption).foregroundStyle(.red) }

            HStack {
                Button("Start blank instead") { dismiss(); onCreate(nil) }.buttonStyle(.link)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create profile") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(resume == nil)
            }
        }
        .padding(20)
        .frame(width: 560)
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
        guard let resume else { return }
        let typed = job.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLink = !typed.contains("\n") && (typed.hasPrefix("http://") || typed.hasPrefix("https://"))
        let jobText = [isLink ? "" : typed, jobFile?.text ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let id = state.createQuickProfile(resume: (resume.name, resume.text), job: jobText, jobURL: isLink ? typed : "",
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
    let report: (String?) -> Void
    @Local private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { pick() } label: {
                HStack {
                    Image(systemName: "doc.badge.plus")
                    Text(prompt)
                    Spacer()
                    Text("Choose…").foregroundStyle(.secondary)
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
                load(allowsMultiple ? urls : Array(urls.prefix(1)))
                return true
            } isTargeted: { targeted = $0 }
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
        let panel = NSOpenPanel()
        panel.allowedContentTypes = DocumentImporter.allowedTypes
        panel.allowsMultipleSelection = allowsMultiple
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        load(panel.urls)
    }

    private func load(_ urls: [URL]) {
        var loaded: [QuickProfileSheet.ImportedFile] = []
        var failed: [String] = []
        for url in urls {
            do { loaded.append(.init(name: url.lastPathComponent, text: try DocumentImporter.text(from: url))) } catch {
                failed.append(error.localizedDescription)
            }
        }
        if !loaded.isEmpty { onFiles(loaded) }
        report(failed.isEmpty ? nil : failed.joined(separator: " "))
    }
}
