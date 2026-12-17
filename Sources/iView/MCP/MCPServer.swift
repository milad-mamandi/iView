import Foundation

/// A Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0).
///
/// Launched by an MCP client (Claude Desktop, Claude Code, Cursor, VS Code…) as
/// `iView.app/Contents/MacOS/iView --mcp`. It reads and writes the same local store as the
/// app, so an assistant can research a company and drop notes, stories and prepared answers
/// into a profile, or review past interview reports. The running app picks changes up live.
@MainActor
final class MCPServer {
    static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let serverVersion = "0.3.0"

    let tools: MCPTools

    init(tools: MCPTools? = nil) { self.tools = tools ?? MCPTools() }

    /// Reads requests from stdin until EOF. Only protocol messages go to stdout; logs go to stderr.
    static func runStdio() {
        signal(SIGPIPE, SIG_IGN)
        let server = MCPServer()
        let out = FileHandle.standardOutput
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let response = server.handle(line) {
                do {
                    try out.write(contentsOf: Data((response + "\n").utf8))
                } catch {
                    break
                }
            }
        }
    }

    /// Handles one JSON-RPC message; returns the response line, or nil for notifications.
    func handle(_ line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        // Batches were allowed by older protocol versions.
        if let batch = obj as? [Any] {
            guard !batch.isEmpty else {
                return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid Request"]])
            }
            let responses: [[String: Any]] = batch.compactMap { item in
                guard let message = item as? [String: Any] else {
                    return ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid Request"]]
                }
                return respond(to: message)
            }
            return responses.isEmpty ? nil : encode(responses)
        }
        guard let message = obj as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid Request"]])
        }
        return respond(to: message).map { encode($0) }
    }

    private func respond(to message: [String: Any]) -> [String: Any]? {
        // Ignore responses sent by the client (have result/error, no method).
        if message["method"] == nil && (message["result"] != nil || message["error"] != nil) { return nil }
        let hasID = message.keys.contains("id")
        let id: Any?
        if hasID {
            let rawID = message["id"]
            if let s = rawID as? String {
                id = s
            } else if let n = rawID as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      n.doubleValue.isFinite, n.doubleValue.rounded() == n.doubleValue,
                      n.doubleValue >= Double(Int.min), n.doubleValue < Double(Int.max) {
                id = n
            } else {
                return ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid Request"]]
            }
        } else {
            id = nil
        }
        func error(_ code: Int, _ msg: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": msg]]
        }
        guard (message["jsonrpc"] as? String) == "2.0",
              let method = message["method"] as? String, !method.isEmpty else {
            return error(-32600, "Invalid Request")
        }
        var params: [String: Any] = [:]
        if let rawParams = message["params"], !(rawParams is NSNull) {
            guard let dict = rawParams as? [String: Any] else {
                return id != nil ? error(-32602, "Invalid params") : nil
            }
            params = dict
        }
        guard let id else { return nil } // notification (e.g. notifications/initialized)

        func ok(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
        func fail(_ code: Int, _ msg: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": msg]]
        }

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            let version = Self.supportedVersions.contains(requested) ? requested : Self.supportedVersions[0]
            return ok([
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false], "resources": ["listChanged": false], "prompts": ["listChanged": false]],
                "serverInfo": ["name": "iview", "title": "iView interview copilot", "version": Self.serverVersion],
                "instructions": Self.instructions,
            ])
        case "ping":
            return ok([:])
        case "tools/list":
            return ok(["tools": MCPTools.definitions])
        case "tools/call":
            guard let name = params["name"] as? String else { return fail(-32602, "Missing tool name") }
            let args: [String: Any]
            if let rawArgs = params["arguments"], !(rawArgs is NSNull) {
                guard let dict = rawArgs as? [String: Any] else { return fail(-32602, "Invalid params") }
                args = dict
            } else {
                args = [:]
            }
            guard MCPTools.definitions.contains(where: { $0["name"] as? String == name }) else {
                return fail(-32602, "Unknown tool: \(name)")
            }
            do {
                let text = try tools.call(name, args)
                return ok(["content": [["type": "text", "text": text]], "isError": false])
            } catch {
                return ok(["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        case "resources/list":
            return ok(["resources": tools.resourceList()])
        case "resources/templates/list":
            return ok(["resourceTemplates": [] as [Any]])
        case "resources/read":
            guard let uri = params["uri"] as? String, !uri.isEmpty else {
                return fail(-32602, "Missing resource URI")
            }
            guard let text = tools.readResource(uri) else {
                return fail(-32002, "Resource not found")
            }
            return ok(["contents": [["uri": uri, "mimeType": "text/markdown", "text": text]]])
        case "prompts/list":
            return ok(["prompts": MCPPrompts.definitions])
        case "prompts/get":
            guard let name = params["name"] as? String,
                  let messages = MCPPrompts.messages(name, params["arguments"] as? [String: String] ?? [:]) else {
                return fail(-32602, "Unknown prompt")
            }
            return ok(["messages": messages])
        default:
            return fail(-32601, "Method not found: \(method)")
        }
    }

    private func encode(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Encoding failed"}}"#
        }
        return String(decoding: data, as: UTF8.self)
    }

    static let instructions = """
    iView is the user's local interview copilot. It holds interview profiles (resume, job description, company notes, \
    STAR stories, prepared answers), attached local project folders (list_projects, add_project, remove_project), and \
    saved interview sessions with coaching reports. Use these tools to prepare the user for an interview: research the \
    company or read a local codebase with your own tools, then save what matters with add_company_notes, \
    add_document (use replace: true to update an existing brief), add_story, and add_prepared_answer (see the \
    prepare_interview and prepare_project prompts), so the live overlay can use it during the interview. Most tools \
    default to the active profile when profile_id is omitted. Mark any detail you invent (not from the user's resume) \
    by wrapping it in ⟦ ⟧.

    If you are working on iView's own source code, list_flags, get_session_trace, get_copilot_qa, get_prompt, get_insights and \
    run_detection_replay show where the copilot failed in real interviews and let you check a fix; see the improve_copilot prompt.
    """
}
