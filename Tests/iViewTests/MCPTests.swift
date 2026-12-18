import Testing
import Foundation
@testable import iView

/// Every suite that changes global state (`Store.root`, `Trace.current`) lives inside this one,
/// so they run one test at a time.
@Suite(.serialized) struct DataFolderTests {}

extension DataFolderTests {
@MainActor
@Suite struct MCPServerTests {

    func call(_ server: MCPServer, _ json: String) throws -> [String: Any] {
        let out = try #require(server.handle(json))
        return try #require(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
    }

    func toolText(_ r: [String: Any]) -> (String, Bool) {
        let result = r["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (text, result["isError"] as? Bool ?? false)
    }

    @Test func initializeNegotiatesVersion() throws {
        useFreshDataDir()
        let s = MCPServer()
        let r = try call(s, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        let result = try #require(r["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        let r2 = try call(s, #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        #expect((r2["result"] as? [String: Any])?["protocolVersion"] as? String == MCPServer.supportedVersions[0])
        #expect(r2["id"] as? String == "a")
    }

    @Test func notificationsGetNoResponse() {
        useFreshDataDir()
        #expect(MCPServer().handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func errorsForBadInput() throws {
        useFreshDataDir()
        let s = MCPServer()
        #expect((try call(s, "not json")["error"] as? [String: Any])?["code"] as? Int == -32700)
        #expect((try call(s, #"{"jsonrpc":"2.0","id":2,"method":"nope"}"#)["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect((try call(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"nope"}}"#)["error"] as? [String: Any])?["code"] as? Int == -32602)
    }

    @Test func toolsListHasValidSchemas() throws {
        useFreshDataDir()
        let r = try call(MCPServer(), #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let tools = try #require((r["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.count == MCPTools.definitions.count)
        for t in tools {
            let schema = t["inputSchema"] as? [String: Any]
            #expect(schema?["type"] as? String == "object")
            for req in schema?["required"] as? [String] ?? [] {
                #expect((schema?["properties"] as? [String: Any])?[req] != nil, "\(t["name"]!) requires undefined \(req)")
            }
        }
    }

    @Test func profileLifecycle() throws {
        useFreshDataDir()
        let s = MCPServer()
        var (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_story","arguments":{"title":"x","situation":"s","action":"a","result":"r"}}}"#))
        #expect(isError)
        #expect(text.contains("create_profile"))

        (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"create_profile","arguments":{"name":"Initech","company":"Initech","stage":"behavioral"}}}"#))
        #expect(!isError)
        let p = try #require(s.tools.profiles.profiles.first)
        #expect(AppSettings.load().activeProfileID == p.id)
        #expect(p.stage == .behavioral)

        _ = try call(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"add_story","arguments":{"title":"Outage","situation":"s","action":"a","result":"r","tags":["ownership"],"invented":true}}}"#)
        _ = try call(s, #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"add_company_notes","arguments":{"notes":"Makes TPS reports"}}}"#)
        _ = try call(s, #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"add_prepared_answer","arguments":{"question":"Why Initech?","answer":"Reports."}}}"#)
        _ = try call(s, #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"update_profile","arguments":{"target_role":"PM","salary_expectation":"70–80k","salary_currency":"EUR","salary_period":"year","salary_basis":"gross","notice_period":"One month"}}}"#)
        (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"update_profile","arguments":{"salary_period":"fortnight"}}}"#))
        #expect(isError && text.contains("salary_period") && text.contains("month"))

        let fresh = ProfileStore()
        let saved = try #require(fresh.profile(p.id))
        #expect(saved.stories.first?.invented == true)
        #expect(saved.companyNotes.contains("TPS reports"))
        #expect(saved.prep?.questions.first?.question == "Why Initech?")
        #expect(saved.targetRole == "PM")
        #expect(saved.screening.salaryPeriod == .year && saved.screening.salaryBasis == .gross && saved.screening.noticePeriod == "One month")
        #expect(saved.screening.salary == "70–80k")

        (text, _) = toolText(try call(s, #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"get_profile","arguments":{}}}"#))
        #expect(text.contains("Outage"))
        #expect(text.contains("Why Initech?"))

        let res = try call(s, #"{"jsonrpc":"2.0","id":8,"method":"resources/read","params":{"uri":"iview://profiles/\#(p.id.uuidString)"}}"#)
        let contents = (res["result"] as? [String: Any])?["contents"] as? [[String: Any]]
        #expect((contents?.first?["text"] as? String)?.contains("Initech") == true)
    }

    @Test func importFileAsResume() throws {
        useFreshDataDir()
        let s = MCPServer()
        _ = try call(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"create_profile","arguments":{"name":"P"}}}"#)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cv.txt")
        try "Jane Doe, Kafka expert".write(to: file, atomically: true, encoding: .utf8)
        let (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"import_file","arguments":{"path":"\#(file.path)","as":"resume"}}}"#))
        #expect(!isError, "\(text)")
        #expect(ProfileStore().profiles.first?.resumeText == "Jane Doe, Kafka expert")
    }

    @Test func importFileBlocksSecretsAndUnsupportedExtensions() throws {
        useFreshDataDir()
        let s = MCPServer()
        _ = try call(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"create_profile","arguments":{"name":"P"}}}"#)
        Secrets.set(.openai, "sk-secret")
        let (secretMsg, secretErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"import_file","arguments":{"path":"\#(Secrets.fileURL.path)","as":"job_description"}}}"#))
        #expect(secretErr, "\(secretMsg)")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-import-bad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let envFile = dir.appendingPathComponent(".env")
        try "TOKEN=abc".write(to: envFile, atomically: true, encoding: .utf8)
        let (_, envErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"import_file","arguments":{"path":"\#(envFile.path)","as":"document"}}}"#))
        #expect(envErr)

        let insideStore = Store.root.appendingPathComponent("note.txt")
        try "private".write(to: insideStore, atomically: true, encoding: .utf8)
        let (_, storeErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"import_file","arguments":{"path":"\#(insideStore.path)","as":"document"}}}"#))
        #expect(storeErr)

        let txtFile = dir.appendingPathComponent("jd.txt")
        try "Backend Engineer".write(to: txtFile, atomically: true, encoding: .utf8)
        let (_, badRoleErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"import_file","arguments":{"path":"\#(txtFile.path)","as":"secrets"}}}"#))
        #expect(badRoleErr)
    }

    @Test func promptsRender() throws {
        useFreshDataDir()
        let r = try call(MCPServer(), #"{"jsonrpc":"2.0","id":1,"method":"prompts/get","params":{"name":"prepare_interview","arguments":{"company":"Hooli"}}}"#)
        let msgs = (r["result"] as? [String: Any])?["messages"] as? [[String: Any]]
        #expect(((msgs?.first?["content"] as? [String: Any])?["text"] as? String)?.contains("Hooli") == true)
    }

    @Test func serverValidatesJsonRpcRequestsAndToolsRejectBadInput() throws {
        useFreshDataDir()
        let s = MCPServer()
        // Empty batch, wrong jsonrpc, missing method, non-object params -> error; client response -> nil.
        let emptyBatch = try call(s, "[]")
        #expect((emptyBatch["error"] as? [String: Any])?["code"] as? Int == -32600)
        let badVer = try call(s, #"{"jsonrpc":"1.0","id":1,"method":"tools/list"}"#)
        #expect((badVer["error"] as? [String: Any])?["code"] as? Int == -32600)
        let missingMethod = try call(s, #"{"jsonrpc":"2.0","id":2}"#)
        #expect((missingMethod["error"] as? [String: Any])?["code"] as? Int == -32600)
        let badParams = try call(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":[1,2]}"#)
        #expect((badParams["error"] as? [String: Any])?["code"] as? Int == -32602)
        #expect(s.handle(#"{"jsonrpc":"2.0","id":4,"result":{}}"#) == nil)

        // Tool validation: create profile then test unknown field, non-string, missing add_story fields, readResource scheme.
        _ = try call(s, #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"create_profile","arguments":{"name":"A"}}}"#)
        let (_, unknownFieldErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"update_profile","arguments":{"unknown_key":"x"}}}"#))
        #expect(unknownFieldErr)
        let (_, badTypeErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"update_profile","arguments":{"company":123}}}"#))
        #expect(badTypeErr)
        let (_, storyErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"add_story","arguments":{"title":"T","situation":"s","action":"a"}}}"#))
        #expect(storyErr)
        #expect(s.tools.readResource("https://profiles/\(UUID().uuidString)") == nil)

        // Session prefix ambiguity, bad category/source, invalid around mm:ss.
        let shared = "11111111"
        let s1 = SessionRecord(id: UUID(uuidString: "\(shared)-0000-0000-0000-000000000001")!, startedAt: Date(), endedAt: Date(), profileName: "P", role: "R", company: "C", language: "en", utterances: [], answers: [], ledger: [])
        let s2 = SessionRecord(id: UUID(uuidString: "\(shared)-0000-0000-0000-000000000002")!, startedAt: Date(), endedAt: Date(), profileName: "P", role: "R", company: "C", language: "en", utterances: [], answers: [], ledger: [])
        let store = SessionStore()
        store.save(s1); store.save(s2)
        let (ambigText, ambigErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"get_session","arguments":{"session_id":"11111111"}}}"#))
        #expect(ambigErr && ambigText.contains("matches 2 sessions"))
        let (_, catErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"list_flags","arguments":{"category":"bogus"}}}"#))
        #expect(catErr)
        let (_, srcErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"list_flags","arguments":{"source":"bot"}}}"#))
        #expect(srcErr)
        let (_, aroundErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"get_session_trace","arguments":{"session_id":"11111111-0000-0000-0000-000000000001","around":"1:99"}}}"#))
        #expect(aroundErr)
    }

    @Test func listFlagsAcceptsManualAndStrictProtocolChecks() throws {
        useFreshDataDir()
        let s = MCPServer()

        let (_, manualErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"list_flags","arguments":{"source":"manual"}}}"#))
        #expect(!manualErr)
        let (_, autoErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"list_flags","arguments":{"source":"auto"}}}"#))
        #expect(!autoErr)

        let (_, relErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"import_file","arguments":{"path":"relative/resume.txt"}}}"#))
        #expect(relErr)
        let (_, libErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":16,"method":"tools/call","params":{"name":"import_file","arguments":{"path":"~/Library/Preferences/com.apple.Finder.plist"}}}"#))
        #expect(libErr)
        let (_, projErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"name":"add_project","arguments":{"path":"~/Library"}}}"#))
        #expect(projErr)

        let nullIdRes = try call(s, #"{"jsonrpc":"2.0","id":null,"method":"tools/list"}"#)
        #expect((nullIdRes["error"] as? [String: Any])?["code"] as? Int == -32600)
        let boolIdRes = try call(s, #"{"jsonrpc":"2.0","id":true,"method":"tools/list"}"#)
        #expect((boolIdRes["error"] as? [String: Any])?["code"] as? Int == -32600)
        let badArgsRes = try call(s, #"{"jsonrpc":"2.0","id":18,"method":"tools/call","params":{"name":"list_flags","arguments":[1,2]}}"#)
        #expect((badArgsRes["error"] as? [String: Any])?["code"] as? Int == -32602)
    }

    @Test func addDocumentReplaceOption() throws {
        useFreshDataDir()
        let s = MCPServer()
        _ = try call(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"create_profile","arguments":{"name":"P"}}}"#)
        let p = try #require(s.tools.profiles.profiles.first)

        // Default appends without replacing.
        var (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"add_document","arguments":{"name":"Project: App","text":"v1"}}}"#))
        #expect(!isError && text.contains("Attached"))
        (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"add_document","arguments":{"name":"Project: App","text":"v2"}}}"#))
        #expect(!isError && text.contains("Attached"))
        #expect(ProfileStore().profile(p.id)?.extraDocs.count == 2)

        // replace: true replaces existing case-insensitive matches and drops duplicates.
        (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"add_document","arguments":{"name":"project: app","text":"v3","replace":true}}}"#))
        #expect(!isError && text.contains("Updated"))
        let docs = try #require(ProfileStore().profile(p.id)?.extraDocs)
        #expect(docs.count == 1 && docs[0].text == "v3")

        // Non-boolean replace returns an error.
        let (_, badErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"add_document","arguments":{"name":"Project: App","text":"v4","replace":"yes"}}}"#))
        #expect(badErr)
    }

    @Test func projectLifecycleViaMCP() throws {
        useFreshDataDir()
        let s = MCPServer()
        var (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}"#))
        #expect(!isError && text.contains("No project folders attached"))

        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-proj-\(UUID().uuidString)")
        let repo = parent.appendingPathComponent("sample-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        try "# Sample Repo\nArchitecture notes.".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "struct Engine { func run() {} }".write(to: repo.appendingPathComponent("Engine.swift"), atomically: true, encoding: .utf8)

        // Add project
        (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"add_project","arguments":{"path":"\#(repo.path)"}}}"#))
        #expect(!isError && text.contains("Added project") && text.contains("sample-repo"))
        let saved = ProjectContext.loadSaved()
        #expect(saved.count == 1)
        let projectID = try #require(saved.first?.id)

        // List + resources
        (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}"#))
        #expect(!isError && text.contains("sample-repo") && text.contains(projectID.uuidString))
        let resList = try call(s, #"{"jsonrpc":"2.0","id":4,"method":"resources/list"}"#)
        let resources = try #require((resList["result"] as? [String: Any])?["resources"] as? [[String: Any]])
        #expect(resources.contains { ($0["uri"] as? String) == "iview://projects/\(projectID.uuidString)" })
        let resRead = try call(s, #"{"jsonrpc":"2.0","id":5,"method":"resources/read","params":{"uri":"iview://projects/\#(projectID.uuidString)"}}"#)
        let contents = (resRead["result"] as? [String: Any])?["contents"] as? [[String: Any]]
        #expect((contents?.first?["text"] as? String)?.contains("sample-repo") == true)

        // Re-adding refreshes in place keeping the same id
        (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"add_project","arguments":{"path":"\#(repo.path)"}}}"#))
        #expect(!isError && text.contains("Refreshed project"))
        #expect(ProjectContext.loadSaved().map(\.id) == [projectID])

        // Protected / invalid paths fail
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for badPath in [Store.root.path, home, "/", repo.appendingPathComponent("README.md").path] {
            let (_, badErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"add_project","arguments":{"path":"\#(badPath)"}}}"#))
            #expect(badErr, "Expected failure for \(badPath)")
        }

        // Remove by name, unknown id error, and remove all
        let (_, missErr) = toolText(try call(s, #"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"remove_project","arguments":{"project_id":"missing"}}}"#))
        #expect(missErr)
        (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"remove_project","arguments":{"project_id":"sample-repo"}}}"#))
        #expect(!isError && text.contains("Removed project"))
        #expect(ProjectContext.loadSaved().isEmpty)

        _ = try call(s, #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"add_project","arguments":{"path":"\#(repo.path)"}}}"#)
        #expect(ProjectContext.loadSaved().count == 1)
        (text, isError) = toolText(try call(s, #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"remove_project","arguments":{"all":true}}}"#))
        #expect(!isError && text.contains("Removed all 1"))
        #expect(ProjectContext.loadSaved().isEmpty)
    }

    @Test func prepareProjectPromptRenders() throws {
        useFreshDataDir()
        let r1 = try call(MCPServer(), #"{"jsonrpc":"2.0","id":1,"method":"prompts/get","params":{"name":"prepare_project","arguments":{}}}"#)
        let text1 = (((r1["result"] as? [String: Any])?["messages"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["text"] as? String
        #expect(text1?.contains("add_document") == true && text1?.contains("replace: true") == true)

        let r2 = try call(MCPServer(), #"{"jsonrpc":"2.0","id":2,"method":"prompts/get","params":{"name":"prepare_project","arguments":{"project_path":"/tmp/acme","focus":"system design"}}}"#)
        let text2 = (((r2["result"] as? [String: Any])?["messages"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["text"] as? String
        #expect(text2?.contains("/tmp/acme") == true && text2?.contains("system design") == true)
    }
}

}

@Suite struct ConnectorInstallerTests {
    func tempConfig(_ contents: String?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("claude_desktop_config.json")
        if let contents { try contents.write(to: url, atomically: true, encoding: .utf8) }
        return url
    }

    @Test func installMergesAndBacksUp() throws {
        let url = try tempConfig(#"{"mcpServers":{"other":{"command":"/bin/x"}},"globalShortcut":"Cmd+K"}"#)
        #expect(ConnectorInstaller.claudeDesktopStatus(configURL: url, executable: "/A/iView") == .notInstalled)
        try ConnectorInstaller.installInClaudeDesktop(configURL: url, executable: "/A/iView")
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let servers = obj["mcpServers"] as! [String: Any]
        #expect(servers["other"] != nil)
        #expect((servers["iview"] as? [String: Any])?["args"] as? [String] == ["--mcp"])
        #expect(obj["globalShortcut"] as? String == "Cmd+K")
        #expect(FileManager.default.fileExists(atPath: url.path + ".bak"))
        #expect(ConnectorInstaller.claudeDesktopStatus(configURL: url, executable: "/A/iView") == .current)
        #expect(ConnectorInstaller.claudeDesktopStatus(configURL: url, executable: "/B/iView") == .outdated("/A/iView"))
        try ConnectorInstaller.uninstallFromClaudeDesktop(configURL: url)
        #expect(ConnectorInstaller.claudeDesktopStatus(configURL: url, executable: "/A/iView") == .notInstalled)
    }

    @Test func installCreatesMissingFileAndRefusesGarbage() throws {
        let missing = try tempConfig(nil)
        try ConnectorInstaller.installInClaudeDesktop(configURL: missing, executable: "/A/iView")
        #expect(ConnectorInstaller.claudeDesktopStatus(configURL: missing, executable: "/A/iView") == .current)
        let bad = try tempConfig("[1,2,3]")
        #expect(throws: (any Error).self) { try ConnectorInstaller.installInClaudeDesktop(configURL: bad, executable: "/A/iView") }
        #expect(try String(contentsOf: bad, encoding: .utf8) == "[1,2,3]")
    }

    @Test func shellQuoting() {
        #expect(ConnectorInstaller.shellQuote("/Applications/iView.app/Contents/MacOS/iView") == "/Applications/iView.app/Contents/MacOS/iView")
        #expect(ConnectorInstaller.shellQuote("/Users/a b/iView") == "'/Users/a b/iView'")
    }

    @Test func checksArgsRejectsBadMcpServersAndBacksUpOnUninstall() throws {
        let badArgs = try tempConfig(#"{"mcpServers":{"iview":{"command":"/A/iView","args":["--other"]}}}"#)
        #expect(ConnectorInstaller.claudeDesktopStatus(configURL: badArgs, executable: "/A/iView") == .outdated("/A/iView --other"))

        let badServers = try tempConfig(#"{"mcpServers":"oops"}"#)
        #expect(throws: (any Error).self) { try ConnectorInstaller.installInClaudeDesktop(configURL: badServers, executable: "/A/iView") }

        let valid = try tempConfig(#"{"mcpServers":{"iview":{"command":"/A/iView","args":["--mcp"]}}}"#)
        try ConnectorInstaller.uninstallFromClaudeDesktop(configURL: valid)
        #expect(FileManager.default.fileExists(atPath: valid.path + ".bak"))
        #expect(ConnectorInstaller.claudeDesktopStatus(configURL: valid, executable: "/A/iView") == .notInstalled)
    }

    @Test func projectPrepPromptIncludesPathNameAndTools() {
        let generic = ConnectorInstaller.projectPrepPrompt()
        #expect(generic.contains("the project in this workspace"))
        #expect(generic.contains("add_document (replace: true)"))
        #expect(generic.contains("add_story") && generic.contains("add_prepared_answer"))

        let specific = ConnectorInstaller.projectPrepPrompt(path: "/tmp/demo", name: "Demo")
        #expect(specific.contains("/tmp/demo"))
        #expect(specific.contains("“Demo”"))
        #expect(specific.contains("name: \"Project: Demo\", replace: true"))
    }

    @Test func installPreservesExistingKeysAndSetsPrivatePermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iview-mcp-cfg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("claude_desktop_config.json")
        let initial = #"{"mcpServers":{"iview":{"command":"/old/iView","args":["--mcp"],"env":{"CUSTOM":"1"}},"other":{"command":"x"}}}"#
        try initial.write(to: configURL, atomically: true, encoding: .utf8)

        try ConnectorInstaller.installInClaudeDesktop(configURL: configURL, executable: "/new/iView")

        let data = try Data(contentsOf: configURL)
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let servers = root?["mcpServers"] as? [String: Any]
        let iview = servers?["iview"] as? [String: Any]
        #expect(iview?["command"] as? String == "/new/iView")
        #expect((iview?["env"] as? [String: String])?["CUSTOM"] == "1")
        #expect((servers?["other"] as? [String: Any])?["command"] as? String == "x")

        let cfgAttrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        let bakAttrs = try FileManager.default.attributesOfItem(atPath: configURL.appendingPathExtension("bak").path)
        #expect((cfgAttrs[.posixPermissions] as? Int) == 0o600)
        #expect((bakAttrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func antigravityEmptyFileInstallsAndUninstalls() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("mcp_config.json")
        try Data().write(to: configURL) // 0-byte initial file
        #expect(ConnectorInstaller.status(for: .antigravity, configURL: configURL, executable: "/A/iView") == .notInstalled)

        try ConnectorInstaller.install(in: .antigravity, configURL: configURL, executable: "/A/iView")
        #expect(ConnectorInstaller.status(for: .antigravity, configURL: configURL, executable: "/A/iView") == .current)
        #expect(ConnectorInstaller.status(for: .antigravity, configURL: configURL, executable: "/B/iView") == .outdated("/A/iView"))

        let cfgAttrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        #expect((cfgAttrs[.posixPermissions] as? Int) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: configURL.appendingPathExtension("bak").path))

        // Add a sibling server and re-install; backup is written and sibling preserved.
        let withSibling = #"{"mcpServers":{"iview":{"command":"/A/iView","args":["--mcp"]},"sqlite":{"command":"sqlite-mcp"}}}"#
        try Data(withSibling.utf8).write(to: configURL)
        try ConnectorInstaller.install(in: .antigravity, configURL: configURL, executable: "/B/iView")
        #expect(FileManager.default.fileExists(atPath: configURL.appendingPathExtension("bak").path))
        #expect(ConnectorInstaller.status(for: .antigravity, configURL: configURL, executable: "/B/iView") == .current)

        try ConnectorInstaller.uninstall(from: .antigravity, configURL: configURL)
        #expect(ConnectorInstaller.status(for: .antigravity, configURL: configURL, executable: "/B/iView") == .notInstalled)
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as? [String: Any]
        let servers = root?["mcpServers"] as? [String: Any]
        #expect((servers?["sqlite"] as? [String: Any])?["command"] as? String == "sqlite-mcp")
    }

    @Test func chatGPTPreservesRealisticTOMLAndBacksUp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        let initial = """
        # User settings
        model = "gpt-5"

        [projects."/Users/test/My Project"]
        trust_level = "trusted"

        [plugins."docs@openai"]
        enabled = true

        [mcp_servers.node_repl]
        args = []
        command = "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl"

        [mcp_servers.node_repl.env]
        SKY_AUDIO_MODEL_ALLOWLIST = '["gpt-6.3-astra"]'
        NOTES = "contains # hash and [brackets]"
        """ + "\n"
        try Data(initial.utf8).write(to: configURL)

        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: configURL, executable: "/A/iView") == .notInstalled)
        try ConnectorInstaller.install(in: .chatGPT, configURL: configURL, executable: "/A/iView")

        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: configURL, executable: "/A/iView") == .current)
        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: configURL, executable: "/B/iView") == .outdated("/A/iView"))

        let updated = try String(contentsOf: configURL, encoding: .utf8)
        #expect(updated.hasPrefix(initial))
        #expect(updated.contains("[mcp_servers.iview]\ncommand = \"/A/iView\"\nargs = [\"--mcp\"]\n"))

        let bakPath = configURL.appendingPathExtension("bak").path
        #expect(try String(contentsOfFile: bakPath, encoding: .utf8) == initial)
        let cfgAttrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        let bakAttrs = try FileManager.default.attributesOfItem(atPath: bakPath)
        #expect((cfgAttrs[.posixPermissions] as? Int) == 0o600)
        #expect((bakAttrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func chatGPTMissingAndBlankFilesCreateCleanTOML() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-missing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let missing = dir.appendingPathComponent("sub/config.toml")
        try ConnectorInstaller.install(in: .chatGPT, configURL: missing, executable: "/A/iView")
        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: missing, executable: "/A/iView") == .current)
        #expect(!FileManager.default.fileExists(atPath: missing.appendingPathExtension("bak").path))
        #expect(try String(contentsOf: missing, encoding: .utf8) == "[mcp_servers.iview]\ncommand = \"/A/iView\"\nargs = [\"--mcp\"]\n")

        let blank = dir.appendingPathComponent("blank.toml")
        try Data("   \n\n".utf8).write(to: blank)
        try ConnectorInstaller.install(in: .chatGPT, configURL: blank, executable: "/A/iView")
        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: blank, executable: "/A/iView") == .current)
        #expect(!FileManager.default.fileExists(atPath: blank.appendingPathExtension("bak").path))
    }

    @Test func chatGPTUpdatesInPlacePreservesSiblingsAndUninstallsSubtables() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        let initial = """
        [mcp_servers."iview"]
        # keep comment
        startup_timeout_sec = 30
        command = "/old/iView"
        args = [
          "--old", # inline comment
        ]
        enabled = true

        [mcp_servers.iview.env]
        IVIEW_FLAG = "1"

        [mcp_servers.other]
        command = "/bin/other"
        args = []
        """ + "\n"
        try Data(initial.utf8).write(to: configURL)

        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: configURL, executable: "/old/iView") == .outdated("/old/iView --old"))
        try ConnectorInstaller.install(in: .chatGPT, configURL: configURL, executable: "/new/iView")
        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: configURL, executable: "/new/iView") == .current)

        let updated = try String(contentsOf: configURL, encoding: .utf8)
        #expect(updated.contains("startup_timeout_sec = 30"))
        #expect(updated.contains("# keep comment"))
        #expect(updated.contains("enabled = true"))
        #expect(updated.contains("IVIEW_FLAG = \"1\""))
        #expect(!updated.contains("--old"))

        try ConnectorInstaller.uninstall(from: .chatGPT, configURL: configURL)
        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: configURL, executable: "/new/iView") == .notInstalled)
        let afterUninstall = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!afterUninstall.contains("iview"))
        #expect(afterUninstall.contains("[mcp_servers.other]"))
        #expect(afterUninstall.contains("command = \"/bin/other\""))

        // Uninstalling when absent is a no-op and does not overwrite .bak.
        let bakURL = configURL.appendingPathExtension("bak")
        try? FileManager.default.removeItem(at: bakURL)
        try ConnectorInstaller.uninstall(from: .chatGPT, configURL: configURL)
        #expect(!FileManager.default.fileExists(atPath: bakURL.path))
    }

    @Test func chatGPTRefusesInvalidTOMLAndEscapesSpecialPaths() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-err-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for (index, badContent) in [
            "[1,2,3]",
            #"{"mcpServers":{}}"#,
            "a = \"\"\"unclosed",
            "a = [\n  \"x\"",
            "key =",
            #"command = "/A/iView" garbage"#,
        ].enumerated() {
            let bad = dir.appendingPathComponent("bad-\(index).toml")
            try Data(badContent.utf8).write(to: bad)
            #expect(throws: (any Error).self) {
                try ConnectorInstaller.install(in: .chatGPT, configURL: bad, executable: "/A/iView")
            }
            #expect(try String(contentsOf: bad, encoding: .utf8) == badContent)
        }

        let trickyPath = #"/tmp/My "App"\v1/iView"#
        let escapedURL = dir.appendingPathComponent("escaped.toml")
        try ConnectorInstaller.install(in: .chatGPT, configURL: escapedURL, executable: trickyPath)
        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: escapedURL, executable: trickyPath) == .current)
    }

    @Test func chatGPTHandlesMultilineStringsExtraCommasAndInlineConflicts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-edge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Multiline basic string with `#` and blank lines stays intact; multiline command is read accurately.
        let multilineURL = dir.appendingPathComponent("multiline.toml")
        let multilineTOML = """
        [other]
        note = \"\"\"
        line one # keep hash

        line after blank\"\"\"

        [mcp_servers.iview]
        command = \"\"\"
        /A/iView\"\"\"
        args = ["--mcp"]
        """ + "\n"
        try Data(multilineTOML.utf8).write(to: multilineURL)
        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: multilineURL, executable: "/A/iView") == .current)

        try ConnectorInstaller.uninstall(from: .chatGPT, configURL: multilineURL)
        let afterUninstall = try String(contentsOf: multilineURL, encoding: .utf8)
        #expect(afterUninstall.contains("line one # keep hash\n\nline after blank\"\"\""))

        // Malformed comma-only array is rejected as outdated (not parsed as empty).
        let commaURL = dir.appendingPathComponent("comma.toml")
        try Data("[mcp_servers.iview]\ncommand = \"/A/iView\"\nargs = [,]\n".utf8).write(to: commaURL)
        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: commaURL, executable: "/A/iView") == .outdated("/A/iView"))

        // 4-quote multiline closer parses cleanly without false syntax failure.
        let quadQuoteURL = dir.appendingPathComponent("quad.toml")
        try Data("desc = \"\"\"hi\"\"\"\"\n".utf8).write(to: quadQuoteURL)
        try ConnectorInstaller.install(in: .chatGPT, configURL: quadQuoteURL, executable: "/A/iView")
        #expect(ConnectorInstaller.status(for: .chatGPT, configURL: quadQuoteURL, executable: "/A/iView") == .current)

        // Existing inline table under [mcp_servers] is refused instead of writing a duplicate [mcp_servers.iview].
        let inlineURL = dir.appendingPathComponent("inline.toml")
        let inlineTOML = "[mcp_servers]\niview = { command = \"/A/iView\", args = [\"--mcp\"] }\n"
        try Data(inlineTOML.utf8).write(to: inlineURL)
        #expect(throws: (any Error).self) {
            try ConnectorInstaller.install(in: .chatGPT, configURL: inlineURL, executable: "/B/iView")
        }
        #expect(try String(contentsOf: inlineURL, encoding: .utf8) == inlineTOML)
    }
}

@Suite struct DataWatcherTests {
    @Test func firesOnExternalWrite() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fired = Flag()
        let watcher = DataWatcher(directories: [dir]) { fired.set() }
        try Data("x".utf8).write(to: dir.appendingPathComponent("a.json"), options: .atomic)
        for _ in 0..<30 where !fired.value { try await Task.sleep(for: .milliseconds(100)) }
        #expect(fired.value)
        withExtendedLifetime(watcher) {}
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool { lock.withLock { _value } }
    func set() { lock.withLock { _value = true } }
}

/// Points the app's data folder at an empty temp folder. Call it first thing in a synchronous
/// @MainActor test body: main-actor tests then can't interleave, so no other test swaps the
/// folder underneath it.
@MainActor
func useFreshDataDir() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iview-test-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    Store.root = dir
}
