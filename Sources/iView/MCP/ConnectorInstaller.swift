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
        guard let data = try? Data(contentsOf: configURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = obj["mcpServers"] as? [String: Any],
              let entry = servers[serverName] as? [String: Any] else { return .notInstalled }
        let command = entry["command"] as? String ?? ""
        return command == executable ? .current : .outdated(command)
    }

    /// Adds or updates the iView entry, keeping every other setting. Backs up the old file first.
    static func installInClaudeDesktop(configURL: URL = claudeDesktopConfigURL, executable: String = executablePath) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: configURL), !data.isEmpty {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw MCPToolError("Claude Desktop's config file isn't a JSON object; leaving it untouched.")
            }
            root = obj
            let backup = configURL.appendingPathExtension("bak")
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: configURL, to: backup)
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        servers[serverName] = ["command": executable, "args": ["--mcp"]]
        root["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: configURL, options: .atomic)
    }

    static func uninstallFromClaudeDesktop(configURL: URL = claudeDesktopConfigURL) throws {
        guard let data = try? Data(contentsOf: configURL),
              var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var servers = root["mcpServers"] as? [String: Any] else { return }
        servers[serverName] = nil
        root["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: configURL, options: .atomic)
    }
}
