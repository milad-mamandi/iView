import AppKit
import Foundation

/// Local project folders attached as live interview context for codebase walkthroughs.
extension AppState {
    func pickProjectFolder() {
        guard !projectLoading else { return }
        Task {
            guard let url = await ProjectImporter.pickFolder() else { return }
            await addProject(from: url)
        }
    }

    func addProject(from url: URL) async {
        guard !projectLoading else { return }
        projectLoading = true
        defer { projectLoading = false }
        do {
            var scanned = try await ProjectImporter.scanAsync(url: url)
            let existingIndex = projects.firstIndex { $0.rootPath == scanned.rootPath }
            let refreshed: Bool
            if let existingIndex {
                scanned.id = projects[existingIndex].id
                projects[existingIndex] = scanned
                refreshed = true
            } else {
                projects.append(scanned)
                refreshed = false
            }
            ProjectContext.save(projects)
            Trace.log(TraceType.uiAction, [
                "action": "addProject",
                "name": .string(scanned.name),
                "files": .n(scanned.files.count),
                "chars": .n(scanned.totalChars),
            ])
            copilot.projectsDidChange()
            let verb = refreshed ? "Refreshed" : "Added"
            let fileWord = scanned.files.count == 1 ? "file" : "files"
            let fileSummary = scanned.totalFilesScanned > scanned.files.count
                ? "\(scanned.files.count) of \(scanned.totalFilesScanned) \(fileWord)"
                : "\(scanned.files.count) \(fileWord)"
            show(.info, "\(verb) project “\(scanned.name)” (\(fileSummary) · \(scanned.formattedSize))")
        } catch {
            Log.warning(.app, "Project import failed")
            show(.warning, error.localizedDescription)
        }
    }

    func reloadProject(_ id: UUID) {
        guard let p = projects.first(where: { $0.id == id }) else { return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p.rootPath, isDirectory: &isDir), isDir.boolValue else {
            show(.error, "Folder “\(p.name)” is no longer at its saved path.")
            return
        }
        Task { await addProject(from: URL(fileURLWithPath: p.rootPath, isDirectory: true)) }
    }

    func removeProject(_ id: UUID) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        let removed = projects.remove(at: idx)
        ProjectContext.save(projects)
        Trace.log(TraceType.uiAction, ["action": "removeProject", "name": .string(removed.name)])
        copilot.projectsDidChange()
        show(.info, "Removed project “\(removed.name)”")
    }

    func clearProjects() {
        guard !projects.isEmpty else { return }
        projects = []
        ProjectContext.save(projects)
        Trace.log(TraceType.uiAction, ["action": "clearProjects"])
        copilot.projectsDidChange()
        show(.info, "Cleared all project context")
    }

    func walkThroughProject(_ project: ProjectContext) {
        copilot.walkThroughProject(project)
    }

    func copyProjectPrepPrompt(_ project: ProjectContext) {
        let prompt = ConnectorInstaller.projectPrepPrompt(path: project.rootPath, name: project.name)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        show(.info, "Copied MCP prep prompt for “\(project.name)” — paste in Claude Code, Claude Desktop, or Antigravity.")
    }
}
