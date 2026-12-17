import Foundation

/// Registers iView's MCP server with local MCP clients.
enum ConnectorInstaller {
    static let serverName = "iview"

    /// The executable inside the running app bundle (what clients should launch).
    static var executablePath: String {
        Bundle.main.executablePath ?? CommandLine.arguments[0]
    }

    /// True when running from a temporary or build location that may move.
    static var pathLooksTemporary: Bool {
        let p = executablePath
        return p.contains("/build/") || p.contains("/.build/") || p.contains("/DerivedData/") || p.hasPrefix("/private/var/folders")
    }

    static var claudeCodeCommand: String {
        "claude mcp add --scope user \(serverName) -- \(shellQuote(executablePath)) --mcp"
    }

    static var jsonSnippet: String {
        let obj: [String: Any] = ["mcpServers": [serverName: ["command": executablePath, "args": ["--mcp"]]]]
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Ready-to-paste prompt for Claude Code, Claude Desktop, or Antigravity to synthesize a project brief via MCP.
    static func projectPrepPrompt(path: String? = nil, name: String? = nil) -> String {
        let target: String
        if let path, !path.isEmpty {
            let label = name.map { " “\($0)”" } ?? ""
            target = "my project\(label) at \(path)"
        } else {
            target = "the project in this workspace"
        }
        let docHint = name.map { "name: \"Project: \($0)\", " } ?? ""
        return "Read \(target) and prepare it for interviews in my active iView profile via MCP (using the prepare_project workflow): save a concise first-person brief (architecture, data flow, trade-offs, metrics) with add_document (\(docHint)replace: true), 1–2 STAR stories with add_story, and 5 likely walkthrough Q&As with add_prepared_answer."
    }

    static func shellQuote(_ s: String) -> String {
        s.range(of: "[^A-Za-z0-9_./-]", options: .regularExpression) == nil ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Claude Desktop

    static var claudeDesktopConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    static var claudeDesktopInstalled: Bool {
        FileManager.default.fileExists(atPath: claudeDesktopConfigURL.deletingLastPathComponent().path)
    }

    enum Status: Equatable { case notInstalled, current, outdated(String) }

    static func claudeDesktopStatus(configURL: URL = claudeDesktopConfigURL, executable: String = executablePath) -> Status {
        let resolved = configURL.resolvingSymlinksInPath()
        guard let data = try? Data(contentsOf: resolved),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = obj["mcpServers"] as? [String: Any],
              let entry = servers[serverName] as? [String: Any] else { return .notInstalled }
        let command = entry["command"] as? String ?? ""
        let args = entry["args"] as? [String] ?? []
        guard command == executable else { return .outdated(command) }
        guard args == ["--mcp"] else { return .outdated(([command] + args).joined(separator: " ")) }
        return .current
    }

    private static func writePrivateAtomic(_ data: Data, to target: URL) throws {
        let dir = target.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(target.lastPathComponent)-\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let ok = Store.writeAllPOSIX(fd, data)
        let writeErr = ok ? 0 : (errno != 0 ? errno : EIO)
        let closeErr = close(fd) == 0 ? 0 : (errno != 0 ? errno : EIO)
        if !ok || closeErr != 0 {
            unlink(tmp.path)
            throw POSIXError(POSIXErrorCode(rawValue: writeErr != 0 ? writeErr : closeErr) ?? .EIO)
        }
        guard rename(tmp.path, target.path) == 0 else {
            let err = errno != 0 ? errno : EIO
            unlink(tmp.path)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }

    private static func writeBackup(data: Data, alongside target: URL) throws {
        let backup = target.appendingPathExtension("bak")
        try writePrivateAtomic(data, to: backup)
    }

    private static func isBlank(_ data: Data) -> Bool {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Adds or updates the iView entry, keeping every other setting. Backs up the old file first.
    static func installInClaudeDesktop(configURL: URL = claudeDesktopConfigURL, executable: String = executablePath) throws {
        let fm = FileManager.default
        let target = configURL.resolvingSymlinksInPath()
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        var root: [String: Any] = [:]
        var existingData: Data?
        if fm.fileExists(atPath: target.path) {
            let data = try Data(contentsOf: target)
            if !isBlank(data) {
                guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw MCPToolError("Claude Desktop's config file isn't a JSON object; leaving it untouched.")
                }
                root = obj
                existingData = data
            }
        }
        var servers: [String: Any] = [:]
        if let rawServers = root["mcpServers"] {
            guard let existing = rawServers as? [String: Any] else {
                throw MCPToolError("Claude Desktop's mcpServers entry isn't a JSON object; leaving it untouched.")
            }
            servers = existing
        }
        if let existingData {
            try writeBackup(data: existingData, alongside: target)
        }
        var entry = servers[serverName] as? [String: Any] ?? [:]
        entry["command"] = executable
        entry["args"] = ["--mcp"]
        servers[serverName] = entry
        root["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try writePrivateAtomic(out, to: target)
    }

    static func uninstallFromClaudeDesktop(configURL: URL = claudeDesktopConfigURL) throws {
        let fm = FileManager.default
        let target = configURL.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: target.path) else { return }
        let data = try Data(contentsOf: target)
        guard !isBlank(data) else { return }
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPToolError("Claude Desktop's config file isn't a JSON object; leaving it untouched.")
        }
        guard let rawServers = root["mcpServers"] else { return }
        guard var servers = rawServers as? [String: Any] else {
            throw MCPToolError("Claude Desktop's mcpServers entry isn't a JSON object; leaving it untouched.")
        }
        guard servers[serverName] != nil else { return }
        try writeBackup(data: data, alongside: target)
        servers[serverName] = nil
        root["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try writePrivateAtomic(out, to: target)
    }
}
