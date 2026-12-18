import Foundation

/// Registers iView's MCP server with local MCP clients.
enum ConnectorInstaller {
    static let serverName = "iview"

    enum Status: Equatable, Sendable { case notInstalled, current, outdated(String) }

    fileprivate enum ConfigFormat { case json, toml }

    enum Client: String, CaseIterable, Identifiable, Sendable {
        case claudeDesktop
        case chatGPT
        case antigravity

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .claudeDesktop: "Claude Desktop"
            case .chatGPT: "ChatGPT / Codex"
            case .antigravity: "Antigravity"
            }
        }

        var addButtonTitle: String {
            switch self {
            case .claudeDesktop: "Add to Claude Desktop"
            case .chatGPT: "Add to ChatGPT"
            case .antigravity: "Add to Antigravity"
            }
        }

        var configURL: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .claudeDesktop:
                return home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
            case .chatGPT:
                return home.appendingPathComponent(".codex/config.toml")
            case .antigravity:
                return home.appendingPathComponent(".gemini/config/mcp_config.json")
            }
        }

        var isInstalled: Bool {
            let fm = FileManager.default
            let home = fm.homeDirectoryForCurrentUser
            let candidates: [URL] = switch self {
            case .claudeDesktop:
                [
                    home.appendingPathComponent("Library/Application Support/Claude"),
                    URL(fileURLWithPath: "/Applications/Claude.app"),
                ]
            case .chatGPT:
                [
                    home.appendingPathComponent(".codex"),
                    URL(fileURLWithPath: "/Applications/ChatGPT.app"),
                    URL(fileURLWithPath: "/Applications/Codex.app"),
                    home.appendingPathComponent("Library/Application Support/Codex"),
                    home.appendingPathComponent("Library/Application Support/com.openai.chat"),
                ]
            case .antigravity:
                [
                    home.appendingPathComponent(".gemini/config"),
                    home.appendingPathComponent(".gemini/antigravity"),
                    URL(fileURLWithPath: "/Applications/Antigravity.app"),
                    home.appendingPathComponent("Library/Application Support/Antigravity"),
                ]
            }
            return candidates.contains { fm.fileExists(atPath: $0.path) }
        }

        var restartNotice: String {
            "Done. Restart \(displayName) to load the change."
        }

        fileprivate var format: ConfigFormat {
            switch self {
            case .claudeDesktop, .antigravity: .json
            case .chatGPT: .toml
            }
        }
    }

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

    // MARK: - Unified client API

    static func status(for client: Client, configURL: URL? = nil, executable: String = executablePath) -> Status {
        let url = configURL ?? client.configURL
        switch client.format {
        case .json: return jsonStatus(configURL: url, executable: executable)
        case .toml: return tomlStatus(configURL: url, executable: executable)
        }
    }

    static func install(in client: Client, configURL: URL? = nil, executable: String = executablePath) throws {
        let url = configURL ?? client.configURL
        switch client.format {
        case .json: try installInJSONConfig(configURL: url, executable: executable, clientName: client.displayName)
        case .toml: try installInTOMLConfig(configURL: url, executable: executable, clientName: client.displayName)
        }
    }

    static func uninstall(from client: Client, configURL: URL? = nil) throws {
        let url = configURL ?? client.configURL
        switch client.format {
        case .json: try uninstallFromJSONConfig(configURL: url, clientName: client.displayName)
        case .toml: try uninstallFromTOMLConfig(configURL: url, clientName: client.displayName)
        }
    }

    // MARK: - Legacy Claude Desktop conveniences

    static var claudeDesktopConfigURL: URL { Client.claudeDesktop.configURL }
    static var claudeDesktopInstalled: Bool { Client.claudeDesktop.isInstalled }

    static func claudeDesktopStatus(configURL: URL = claudeDesktopConfigURL, executable: String = executablePath) -> Status {
        status(for: .claudeDesktop, configURL: configURL, executable: executable)
    }

    static func installInClaudeDesktop(configURL: URL = claudeDesktopConfigURL, executable: String = executablePath) throws {
        try install(in: .claudeDesktop, configURL: configURL, executable: executable)
    }

    static func uninstallFromClaudeDesktop(configURL: URL = claudeDesktopConfigURL) throws {
        try uninstall(from: .claudeDesktop, configURL: configURL)
    }

    // MARK: - Shared file helpers

    private static func writeBackup(data: Data, alongside target: URL) throws {
        let backup = target.appendingPathExtension("bak")
        try Store.writePrivateAtomic(data, to: backup)
    }

    private static func isBlank(_ data: Data) -> Bool {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func prepareTargetAndLoadExisting(at configURL: URL) throws -> (target: URL, existingData: Data?) {
        let fm = FileManager.default
        let target = configURL.resolvingSymlinksInPath()
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.fileExists(atPath: target.path) else {
            return (target, nil)
        }
        let data = try Data(contentsOf: target)
        return (target, isBlank(data) ? nil : data)
    }

    private static func evaluateStatus(command: String, args: [String], executable: String) -> Status {
        guard command == executable else { return .outdated(command) }
        guard args == ["--mcp"] else { return .outdated(([command] + args).joined(separator: " ")) }
        return .current
    }

    // MARK: - JSON config (Claude Desktop & Antigravity)

    private static func jsonStatus(configURL: URL, executable: String) -> Status {
        let resolved = configURL.resolvingSymlinksInPath()
        guard let data = try? Data(contentsOf: resolved),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = obj["mcpServers"] as? [String: Any],
              let entry = servers[serverName] as? [String: Any] else { return .notInstalled }
        let command = entry["command"] as? String ?? ""
        let args = entry["args"] as? [String] ?? []
        return evaluateStatus(command: command, args: args, executable: executable)
    }

    /// Adds or updates the iView entry in a `mcpServers` JSON config, preserving all other keys and writing `.bak` first.
    private static func installInJSONConfig(configURL: URL, executable: String, clientName: String) throws {
        let (target, existingData) = try prepareTargetAndLoadExisting(at: configURL)
        var root: [String: Any] = [:]
        if let existingData {
            guard let obj = try JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
                throw MCPToolError("\(clientName)'s config file isn't a JSON object; leaving it untouched.")
            }
            root = obj
        }
        var servers: [String: Any] = [:]
        if let rawServers = root["mcpServers"] {
            guard let existing = rawServers as? [String: Any] else {
                throw MCPToolError("\(clientName)'s mcpServers entry isn't a JSON object; leaving it untouched.")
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
        try Store.writePrivateAtomic(out, to: target)
    }

    private static func uninstallFromJSONConfig(configURL: URL, clientName: String) throws {
        let fm = FileManager.default
        let target = configURL.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: target.path) else { return }
        let data = try Data(contentsOf: target)
        guard !isBlank(data) else { return }
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPToolError("\(clientName)'s config file isn't a JSON object; leaving it untouched.")
        }
        guard let rawServers = root["mcpServers"] else { return }
        guard var servers = rawServers as? [String: Any] else {
            throw MCPToolError("\(clientName)'s mcpServers entry isn't a JSON object; leaving it untouched.")
        }
        guard servers[serverName] != nil else { return }
        try writeBackup(data: data, alongside: target)
        servers[serverName] = nil
        root["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try Store.writePrivateAtomic(out, to: target)
    }

    // MARK: - TOML config (ChatGPT / Codex)

    private struct TOMLSection {
        let path: [String]
        let isArrayOfTables: Bool
        let headerLine: Int
        let endLine: Int // exclusive
    }

    private struct TOMLStatement {
        let key: String
        let rawValue: String
        let startLine: Int
        let endLine: Int // exclusive
    }

    private struct TOMLDocument {
        let lines: [String]
        let sections: [TOMLSection]
    }

    private static func tomlStatus(configURL: URL, executable: String) -> Status {
        let resolved = configURL.resolvingSymlinksInPath()
        guard let data = try? Data(contentsOf: resolved),
              let text = String(data: data, encoding: .utf8),
              let doc = try? parseTOML(text, clientName: Client.chatGPT.displayName) else {
            return .notInstalled
        }
        guard let section = doc.sections.first(where: { !$0.isArrayOfTables && $0.path == ["mcp_servers", serverName] }) else {
            return .notInstalled
        }
        let statements = parseTOMLStatements(in: doc.lines, range: (section.headerLine + 1)..<section.endLine)
        let command = statements.last(where: { $0.key == "command" }).flatMap { parseTOMLString($0.rawValue) } ?? ""
        let args = statements.last(where: { $0.key == "args" }).flatMap { parseTOMLStringArray($0.rawValue) } ?? []
        return evaluateStatus(command: command, args: args, executable: executable)
    }

    private static func installInTOMLConfig(configURL: URL, executable: String, clientName: String) throws {
        let (target, existingData) = try prepareTargetAndLoadExisting(at: configURL)
        var doc = TOMLDocument(lines: [], sections: [])
        if let existingData {
            guard let text = String(data: existingData, encoding: .utf8) else {
                throw MCPToolError("\(clientName)'s config file isn't valid UTF-8 TOML; leaving it untouched.")
            }
            doc = try parseTOML(text, clientName: clientName)
        }

        let commandLine = "command = \(tomlBasicString(executable))"
        let argsLine = "args = [\"--mcp\"]"
        var lines = doc.lines

        if let section = doc.sections.first(where: { !$0.isArrayOfTables && $0.path == ["mcp_servers", serverName] }) {
            if let existingData {
                try writeBackup(data: existingData, alongside: target)
            }
            let statements = parseTOMLStatements(in: lines, range: (section.headerLine + 1)..<section.endLine)
            let cmdStmt = statements.last(where: { $0.key == "command" })
            let argsStmt = statements.last(where: { $0.key == "args" })

            // Apply edits bottom-up so earlier line indices remain valid.
            struct LineEdit {
                let range: Range<Int>
                let replacement: [String]
            }
            var edits: [LineEdit] = []
            if let cmdStmt {
                edits.append(LineEdit(range: cmdStmt.startLine..<cmdStmt.endLine, replacement: [commandLine]))
            }
            if let argsStmt {
                edits.append(LineEdit(range: argsStmt.startLine..<argsStmt.endLine, replacement: [argsLine]))
            }
            edits.sort { $0.range.lowerBound > $1.range.lowerBound }
            for edit in edits {
                lines.replaceSubrange(edit.range, with: edit.replacement)
            }

            var missing: [String] = []
            if cmdStmt == nil { missing.append(commandLine) }
            if argsStmt == nil { missing.append(argsLine) }
            if !missing.isEmpty {
                lines.insert(contentsOf: missing, at: section.headerLine + 1)
            }
        } else {
            if hasInlineOrDottedServerEntry(in: doc, serverName: serverName) {
                throw MCPToolError("\(clientName)'s config defines mcp_servers.\(serverName) as an inline table or dotted key; convert or remove it before using one-click install.")
            }
            if let existingData {
                try writeBackup(data: existingData, alongside: target)
            }
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeLast()
            }
            if !lines.isEmpty {
                lines.append("")
            }
            lines.append("[mcp_servers.\(serverName)]")
            lines.append(commandLine)
            lines.append(argsLine)
        }

        let rendered = lines.joined(separator: "\n") + "\n"
        try Store.writePrivateAtomic(Data(rendered.utf8), to: target)
    }

    private static func uninstallFromTOMLConfig(configURL: URL, clientName: String) throws {
        let fm = FileManager.default
        let target = configURL.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: target.path) else { return }
        let data = try Data(contentsOf: target)
        guard !isBlank(data) else { return }
        guard let text = String(data: data, encoding: .utf8) else {
            throw MCPToolError("\(clientName)'s config file isn't valid UTF-8 TOML; leaving it untouched.")
        }
        let doc = try parseTOML(text, clientName: clientName)
        let matching = doc.sections.filter { $0.path.starts(with: ["mcp_servers", serverName]) }
        guard !matching.isEmpty else { return }

        try writeBackup(data: data, alongside: target)

        var lines = doc.lines
        for section in matching.sorted(by: { $0.headerLine > $1.headerLine }) {
            lines.removeSubrange(section.headerLine..<section.endLine)
            // Collapse redundant blank lines only at the splice boundary so multiline strings elsewhere stay untouched.
            let splice = section.headerLine
            while splice < lines.count,
                  lines[splice].trimmingCharacters(in: .whitespaces).isEmpty,
                  (splice == 0 || lines[splice - 1].trimmingCharacters(in: .whitespaces).isEmpty) {
                lines.remove(at: splice)
            }
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }

        let rendered = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        try Store.writePrivateAtomic(Data(rendered.utf8), to: target)
    }

    // MARK: - TOML scanner & parser helpers

    private enum TOMLScanState {
        case normal
        case multilineBasic
        case multilineLiteral
    }

    private static func splitLines(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if normalized.hasSuffix("\n"), lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    private static func hasInlineOrDottedServerEntry(in doc: TOMLDocument, serverName: String) -> Bool {
        let rootEnd = doc.sections.first?.headerLine ?? doc.lines.count
        if rangeContainsDottedKey(lines: doc.lines, range: 0..<rootEnd, prefix: ["mcp_servers", serverName]) {
            return true
        }
        for section in doc.sections where !section.isArrayOfTables && section.path == ["mcp_servers"] {
            if rangeContainsDottedKey(lines: doc.lines, range: (section.headerLine + 1)..<section.endLine, prefix: [serverName]) {
                return true
            }
        }
        return false
    }

    private static func rangeContainsDottedKey(lines: [String], range: Range<Int>, prefix: [String]) -> Bool {
        var state: TOMLScanState = .normal
        var bracketDepth = 0
        var braceDepth = 0
        for index in range {
            let line = lines[index]
            if state == .normal && bracketDepth == 0 && braceDepth == 0 {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                guard let eqIdx = findAssignmentEquals(in: line) else { continue }
                let rawKey = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                if let keyParts = parseTOMLDottedKey(rawKey), keyParts.starts(with: prefix) {
                    return true
                }
                let rhs = String(line[line.index(after: eqIdx)...])
                _ = scanTOMLValueFragment(rhs, state: &state, bracketDepth: &bracketDepth, braceDepth: &braceDepth)
            } else {
                _ = scanTOMLValueFragment(line, state: &state, bracketDepth: &bracketDepth, braceDepth: &braceDepth)
            }
        }
        return false
    }

    private static func parseTOML(_ text: String, clientName: String) throws -> TOMLDocument {
        let lines = splitLines(text)
        var state: TOMLScanState = .normal
        var bracketDepth = 0
        var braceDepth = 0

        var sectionStarts: [(path: [String], isArray: Bool, line: Int)] = []

        for (index, line) in lines.enumerated() {
            let atTopLevel = state == .normal && bracketDepth == 0 && braceDepth == 0
            if atTopLevel {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    continue
                }
                if trimmed.hasPrefix("[") {
                    guard let header = parseTOMLTableHeader(trimmed) else {
                        throw MCPToolError("\(clientName)'s config file isn't valid TOML (bad header at line \(index + 1)); leaving it untouched.")
                    }
                    sectionStarts.append((header.path, header.isArrayOfTables, index))
                    continue
                }
                guard let eqIdx = findAssignmentEquals(in: line) else {
                    throw MCPToolError("\(clientName)'s config file isn't valid TOML (expected key = value at line \(index + 1)); leaving it untouched.")
                }
                let rawKey = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                guard parseTOMLDottedKey(rawKey) != nil else {
                    throw MCPToolError("\(clientName)'s config file isn't valid TOML (invalid key at line \(index + 1)); leaving it untouched.")
                }
                let rhs = String(line[line.index(after: eqIdx)...])
                guard scanTOMLValueFragment(rhs, state: &state, bracketDepth: &bracketDepth, braceDepth: &braceDepth, isAssignmentRHS: true) else {
                    throw MCPToolError("\(clientName)'s config file isn't valid TOML (invalid value at line \(index + 1)); leaving it untouched.")
                }
            } else {
                guard scanTOMLValueFragment(line, state: &state, bracketDepth: &bracketDepth, braceDepth: &braceDepth, isAssignmentRHS: false) else {
                    throw MCPToolError("\(clientName)'s config file isn't valid TOML (unclosed string or delimiter at line \(index + 1)); leaving it untouched.")
                }
            }
        }

        if state != .normal || bracketDepth != 0 || braceDepth != 0 {
            throw MCPToolError("\(clientName)'s config file isn't valid TOML (unclosed multi-line value); leaving it untouched.")
        }

        var sections: [TOMLSection] = []
        sections.reserveCapacity(sectionStarts.count)
        for i in sectionStarts.indices {
            let end = i + 1 < sectionStarts.count ? sectionStarts[i + 1].line : lines.count
            sections.append(TOMLSection(
                path: sectionStarts[i].path,
                isArrayOfTables: sectionStarts[i].isArray,
                headerLine: sectionStarts[i].line,
                endLine: end
            ))
        }
        return TOMLDocument(lines: lines, sections: sections)
    }

    private static func parseTOMLStatements(in lines: [String], range: Range<Int>) -> [TOMLStatement] {
        var result: [TOMLStatement] = []
        var state: TOMLScanState = .normal
        var bracketDepth = 0
        var braceDepth = 0
        var activeKey: String?
        var activeStart = 0
        var activeFragments: [String] = []

        for index in range {
            let line = lines[index]
            if state == .normal && bracketDepth == 0 && braceDepth == 0 {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    continue
                }
                guard let eqIdx = findAssignmentEquals(in: line) else { continue }
                let rawKey = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                let rhs = String(line[line.index(after: eqIdx)...])
                let commentFree = stripTOMLComment(rhs, initialState: .normal)
                _ = scanTOMLValueFragment(rhs, state: &state, bracketDepth: &bracketDepth, braceDepth: &braceDepth)

                guard let keyParts = parseTOMLDottedKey(rawKey), keyParts.count == 1 else {
                    continue
                }
                if state == .normal && bracketDepth == 0 && braceDepth == 0 {
                    let cleanValue = commentFree.trimmingCharacters(in: .whitespaces)
                    result.append(TOMLStatement(key: keyParts[0], rawValue: cleanValue, startLine: index, endLine: index + 1))
                } else {
                    activeKey = keyParts[0]
                    activeStart = index
                    activeFragments = [commentFree]
                }
            } else {
                let commentFree = stripTOMLComment(line, initialState: state)
                _ = scanTOMLValueFragment(line, state: &state, bracketDepth: &bracketDepth, braceDepth: &braceDepth)
                if activeKey != nil {
                    activeFragments.append(commentFree)
                }
                if state == .normal && bracketDepth == 0 && braceDepth == 0, let key = activeKey {
                    let joined = activeFragments.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    result.append(TOMLStatement(key: key, rawValue: joined, startLine: activeStart, endLine: index + 1))
                    activeKey = nil
                    activeFragments = []
                }
            }
        }
        return result
    }

    private static func findAssignmentEquals(in line: String) -> String.Index? {
        scanSingleLineOutsideStrings(line) { $0 == "=" }
    }

    private static func stripTOMLComment(_ text: String, initialState: TOMLScanState) -> String {
        if initialState == .normal {
            guard let hash = scanSingleLineOutsideStrings(text, stopAt: { $0 == "#" }) else { return text }
            return String(text[..<hash])
        }
        // Inside a multiline string: `#` is literal content until the closing delimiter appears.
        var state = initialState
        var i = text.startIndex
        while i < text.endIndex {
            switch state {
            case .multilineBasic:
                if text[i...].hasPrefix("\"\"\"") {
                    i = advancePastMultilineQuotes(text, from: i, quote: "\"")
                    state = .normal
                } else if text[i] == "\\" {
                    i = text.index(after: i)
                    if i < text.endIndex { i = text.index(after: i) }
                } else {
                    i = text.index(after: i)
                }
            case .multilineLiteral:
                if text[i...].hasPrefix("'''") {
                    i = advancePastMultilineQuotes(text, from: i, quote: "'")
                    state = .normal
                } else {
                    i = text.index(after: i)
                }
            case .normal:
                let tail = String(text[i...])
                if let hash = scanSingleLineOutsideStrings(tail, stopAt: { $0 == "#" }) {
                    let offset = tail.distance(from: tail.startIndex, to: hash)
                    return String(text[..<text.index(i, offsetBy: offset)])
                }
                return text
            }
        }
        return text
    }

    /// Scans a single-line TOML fragment outside `"..."`/`'...'` strings and `#` comments until `stopAt` matches.
    private static func scanSingleLineOutsideStrings(_ text: String, stopAt: (Character) -> Bool) -> String.Index? {
        var inBasic = false
        var inLiteral = false
        var escaped = false
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if inBasic {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inBasic = false }
            } else if inLiteral {
                if ch == "'" { inLiteral = false }
            } else {
                if stopAt(ch) { return i }
                if ch == "#" { return nil }
                if ch == "\"" { inBasic = true }
                else if ch == "'" { inLiteral = true }
            }
            i = text.index(after: i)
        }
        return nil
    }

    /// Consumes a closing `"""` or `'''` delimiter plus up to two extra trailing quotes allowed by TOML.
    private static func advancePastMultilineQuotes(_ text: String, from start: String.Index, quote: Character) -> String.Index {
        var i = text.index(start, offsetBy: 3)
        var extra = 0
        while i < text.endIndex, text[i] == quote, extra < 2 {
            i = text.index(after: i)
            extra += 1
        }
        return i
    }

    /// Scans one line (or RHS fragment) updating multiline string and bracket/brace state.
    /// When `isAssignmentRHS` is true, rejects empty values and trailing tokens after a completed top-level value.
    private static func scanTOMLValueFragment(
        _ text: String,
        state: inout TOMLScanState,
        bracketDepth: inout Int,
        braceDepth: inout Int,
        isAssignmentRHS: Bool = false
    ) -> Bool {
        var i = text.startIndex
        var sawValue = false
        var requireEndOfTopLevelValue = false

        while i < text.endIndex {
            switch state {
            case .multilineBasic:
                sawValue = true
                if text[i...].hasPrefix("\"\"\"") {
                    i = advancePastMultilineQuotes(text, from: i, quote: "\"")
                    state = .normal
                    if bracketDepth == 0 && braceDepth == 0 { requireEndOfTopLevelValue = true }
                } else if text[i] == "\\" {
                    i = text.index(after: i)
                    if i < text.endIndex { i = text.index(after: i) }
                } else {
                    i = text.index(after: i)
                }
            case .multilineLiteral:
                sawValue = true
                if text[i...].hasPrefix("'''") {
                    i = advancePastMultilineQuotes(text, from: i, quote: "'")
                    state = .normal
                    if bracketDepth == 0 && braceDepth == 0 { requireEndOfTopLevelValue = true }
                } else {
                    i = text.index(after: i)
                }
            case .normal:
                let ch = text[i]
                if ch == "#" {
                    return !isAssignmentRHS || sawValue
                }
                if ch == " " || ch == "\t" {
                    i = text.index(after: i)
                    continue
                }
                if isAssignmentRHS && requireEndOfTopLevelValue && bracketDepth == 0 && braceDepth == 0 {
                    return false
                }
                sawValue = true
                if text[i...].hasPrefix("\"\"\"") {
                    state = .multilineBasic
                    i = text.index(i, offsetBy: 3)
                } else if text[i...].hasPrefix("'''") {
                    state = .multilineLiteral
                    i = text.index(i, offsetBy: 3)
                } else if ch == "\"" {
                    i = text.index(after: i)
                    var closed = false
                    var escaped = false
                    while i < text.endIndex {
                        let c = text[i]
                        i = text.index(after: i)
                        if escaped {
                            escaped = false
                        } else if c == "\\" {
                            escaped = true
                        } else if c == "\"" {
                            closed = true
                            break
                        }
                    }
                    if !closed { return false }
                    if bracketDepth == 0 && braceDepth == 0 { requireEndOfTopLevelValue = true }
                } else if ch == "'" {
                    i = text.index(after: i)
                    var closed = false
                    while i < text.endIndex {
                        let c = text[i]
                        i = text.index(after: i)
                        if c == "'" {
                            closed = true
                            break
                        }
                    }
                    if !closed { return false }
                    if bracketDepth == 0 && braceDepth == 0 { requireEndOfTopLevelValue = true }
                } else {
                    if ch == "[" {
                        bracketDepth += 1
                    } else if ch == "]" {
                        bracketDepth -= 1
                        if bracketDepth < 0 { return false }
                        if bracketDepth == 0 && braceDepth == 0 { requireEndOfTopLevelValue = true }
                    } else if ch == "{" {
                        braceDepth += 1
                    } else if ch == "}" {
                        braceDepth -= 1
                        if braceDepth < 0 { return false }
                        if bracketDepth == 0 && braceDepth == 0 { requireEndOfTopLevelValue = true }
                    }
                    i = text.index(after: i)
                }
            }
        }
        return !isAssignmentRHS || sawValue
    }

    private static func parseTOMLTableHeader(_ trimmedLine: String) -> (path: [String], isArrayOfTables: Bool)? {
        let isArray = trimmedLine.hasPrefix("[[")
        let openCount = isArray ? 2 : 1
        var i = trimmedLine.index(trimmedLine.startIndex, offsetBy: openCount)

        var inBasic = false
        var inLiteral = false
        var escaped = false
        var closingStart: String.Index?

        while i < trimmedLine.endIndex {
            let ch = trimmedLine[i]
            if inBasic {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inBasic = false }
                i = trimmedLine.index(after: i)
            } else if inLiteral {
                if ch == "'" { inLiteral = false }
                i = trimmedLine.index(after: i)
            } else {
                if ch == "\"" {
                    inBasic = true
                    i = trimmedLine.index(after: i)
                } else if ch == "'" {
                    inLiteral = true
                    i = trimmedLine.index(after: i)
                } else if ch == "]" {
                    if isArray {
                        let next = trimmedLine.index(after: i)
                        if next < trimmedLine.endIndex, trimmedLine[next] == "]" {
                            closingStart = i
                            i = trimmedLine.index(after: next)
                            break
                        }
                        return nil
                    } else {
                        closingStart = i
                        i = trimmedLine.index(after: i)
                        break
                    }
                } else {
                    i = trimmedLine.index(after: i)
                }
            }
        }

        guard let closingStart else { return nil }
        let trailing = trimmedLine[i...].trimmingCharacters(in: .whitespaces)
        guard trailing.isEmpty || trailing.hasPrefix("#") else { return nil }

        let inner = String(trimmedLine[trimmedLine.index(trimmedLine.startIndex, offsetBy: openCount)..<closingStart])
        guard let path = parseTOMLDottedKey(inner), !path.isEmpty else { return nil }
        return (path, isArray)
    }

    private static func parseTOMLDottedKey(_ raw: String) -> [String]? {
        var parts: [String] = []
        var i = raw.startIndex
        func skipWS() {
            while i < raw.endIndex, raw[i] == " " || raw[i] == "\t" {
                i = raw.index(after: i)
            }
        }

        skipWS()
        while i < raw.endIndex {
            let ch = raw[i]
            if ch == "\"" {
                guard let (s, next) = readTOMLBasicString(raw, from: i) else { return nil }
                parts.append(s)
                i = next
            } else if ch == "'" {
                guard let (s, next) = readTOMLLiteralString(raw, from: i) else { return nil }
                parts.append(s)
                i = next
            } else {
                let start = i
                while i < raw.endIndex, isTOMLBareKeyChar(raw[i]) {
                    i = raw.index(after: i)
                }
                guard i > start else { return nil }
                parts.append(String(raw[start..<i]))
            }
            skipWS()
            if i == raw.endIndex { break }
            guard raw[i] == "." else { return nil }
            i = raw.index(after: i)
            skipWS()
            guard i < raw.endIndex else { return nil }
        }
        return parts.isEmpty ? nil : parts
    }

    private static func isTOMLBareKeyChar(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 0x41 && v <= 0x5A) // A-Z
            || (v >= 0x61 && v <= 0x7A) // a-z
            || (v >= 0x30 && v <= 0x39) // 0-9
            || v == 0x5F || v == 0x2D // _ or -
    }

    private static func parseTOMLString(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("\"\"\"") {
            guard let (val, end) = readTOMLMultilineBasicString(s, from: s.startIndex), end == s.endIndex else { return nil }
            return val
        }
        if s.hasPrefix("'''") {
            guard let (val, end) = readTOMLMultilineLiteralString(s, from: s.startIndex), end == s.endIndex else { return nil }
            return val
        }
        guard let (val, end) = readTOMLAnyString(s, from: s.startIndex), end == s.endIndex else { return nil }
        return val
    }

    private static func parseTOMLStringArray(_ raw: String) -> [String]? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("["), s.hasSuffix("]") else { return nil }
        var i = s.index(after: s.startIndex)
        let limit = s.index(before: s.endIndex)
        var items: [String] = []

        func skipWS() {
            while i < limit, s[i].isWhitespace {
                i = s.index(after: i)
            }
        }

        skipWS()
        while i < limit {
            guard let (val, next) = readTOMLAnyString(s, from: i) else { return nil }
            items.append(val)
            i = next
            skipWS()
            if i < limit {
                guard s[i] == "," else { return nil }
                i = s.index(after: i)
                skipWS()
            }
        }
        return items
    }

    private static func readTOMLAnyString(_ text: String, from start: String.Index) -> (String, String.Index)? {
        guard start < text.endIndex else { return nil }
        if text[start...].hasPrefix("\"\"\"") { return readTOMLMultilineBasicString(text, from: start) }
        if text[start...].hasPrefix("'''") { return readTOMLMultilineLiteralString(text, from: start) }
        if text[start] == "\"" { return readTOMLBasicString(text, from: start) }
        if text[start] == "'" { return readTOMLLiteralString(text, from: start) }
        return nil
    }

    private static func readTOMLBasicString(_ text: String, from start: String.Index) -> (String, String.Index)? {
        guard start < text.endIndex, text[start] == "\"" else { return nil }
        var i = text.index(after: start)
        var out = ""
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\"" {
                return (out, text.index(after: i))
            }
            if ch == "\\" {
                i = text.index(after: i)
                guard let next = appendTOMLEscape(from: text, at: i, into: &out) else { return nil }
                i = next
            } else {
                out.append(ch)
                i = text.index(after: i)
            }
        }
        return nil
    }

    private static func readTOMLMultilineBasicString(_ text: String, from start: String.Index) -> (String, String.Index)? {
        guard text[start...].hasPrefix("\"\"\"") else { return nil }
        var i = text.index(start, offsetBy: 3)
        if i < text.endIndex, text[i] == "\n" {
            i = text.index(after: i)
        }
        var out = ""
        while i < text.endIndex {
            if text[i...].hasPrefix("\"\"\"") {
                let end = advancePastMultilineQuotes(text, from: i, quote: "\"")
                let extraCount = text.distance(from: text.index(i, offsetBy: 3), to: end)
                if extraCount > 0 { out.append(String(repeating: "\"", count: extraCount)) }
                return (out, end)
            }
            let ch = text[i]
            if ch == "\\" {
                let afterSlash = text.index(after: i)
                // Line-ending backslash trims newline and leading whitespace on the next line.
                var scan = afterSlash
                while scan < text.endIndex, text[scan] == " " || text[scan] == "\t" {
                    scan = text.index(after: scan)
                }
                if scan < text.endIndex, text[scan] == "\n" {
                    i = text.index(after: scan)
                    while i < text.endIndex, text[i] == " " || text[i] == "\t" || text[i] == "\n" {
                        i = text.index(after: i)
                    }
                    continue
                }
                guard let next = appendTOMLEscape(from: text, at: afterSlash, into: &out) else { return nil }
                i = next
            } else {
                out.append(ch)
                i = text.index(after: i)
            }
        }
        return nil
    }

    private static func appendTOMLEscape(from text: String, at index: String.Index, into out: inout String) -> String.Index? {
        guard index < text.endIndex else { return nil }
        let esc = text[index]
        var i = text.index(after: index)
        switch esc {
        case "b": out.append("\u{08}")
        case "t": out.append("\t")
        case "n": out.append("\n")
        case "f": out.append("\u{0C}")
        case "r": out.append("\r")
        case "\"": out.append("\"")
        case "\\": out.append("\\")
        case "u", "U":
            let count = esc == "u" ? 4 : 8
            guard let endHex = text.index(i, offsetBy: count, limitedBy: text.endIndex),
                  let code = UInt32(text[i..<endHex], radix: 16),
                  let scalar = UnicodeScalar(code) else { return nil }
            out.append(Character(scalar))
            i = endHex
        default:
            return nil
        }
        return i
    }

    private static func readTOMLLiteralString(_ text: String, from start: String.Index) -> (String, String.Index)? {
        guard start < text.endIndex, text[start] == "'" else { return nil }
        var i = text.index(after: start)
        let contentStart = i
        while i < text.endIndex {
            if text[i] == "'" {
                return (String(text[contentStart..<i]), text.index(after: i))
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func readTOMLMultilineLiteralString(_ text: String, from start: String.Index) -> (String, String.Index)? {
        guard text[start...].hasPrefix("'''") else { return nil }
        var i = text.index(start, offsetBy: 3)
        if i < text.endIndex, text[i] == "\n" {
            i = text.index(after: i)
        }
        let contentStart = i
        while i < text.endIndex {
            if text[i...].hasPrefix("'''") {
                let end = advancePastMultilineQuotes(text, from: i, quote: "'")
                let extraCount = text.distance(from: text.index(i, offsetBy: 3), to: end)
                let body = String(text[contentStart..<i]) + (extraCount > 0 ? String(repeating: "'", count: extraCount) : "")
                return (body, end)
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func tomlBasicString(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x08: out += "\\b"
            case 0x09: out += "\\t"
            case 0x0A: out += "\\n"
            case 0x0C: out += "\\f"
            case 0x0D: out += "\\r"
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x00..<0x20, 0x7F:
                out += String(format: "\\u%04X", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }
}
