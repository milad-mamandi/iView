import Foundation

struct MCPToolError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Tool implementations over the local store. Every call reloads from disk, because the
/// app may have changed things since the last call.
@MainActor
final class MCPTools {
    let profiles = ProfileStore()
    let sessions = SessionStore()

    // MARK: Definitions

    private static func schema(_ props: [String: [String: Any]], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": props, "required": required, "additionalProperties": false]
    }
    private static let profileID: [String: Any] = ["type": "string", "description": "Profile id from list_profiles. Defaults to the active profile."]
    private static let str: [String: Any] = ["type": "string"]
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    private static let stageEnum: [String: Any] = ["type": "string", "enum": InterviewStage.allCases.map(\.rawValue),
                                                   "description": "Interview stage"]
    private static let readOnly: [String: Any] = ["readOnlyHint": true, "openWorldHint": false]
    private static let additive: [String: Any] = ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false]
    private static let editing: [String: Any] = ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false]

    static let definitions: [[String: Any]] = [
        ["name": "list_profiles", "title": "List interview profiles",
         "description": "List the user's interview profiles (one per role/company) and which one is active for live interviews.",
         "inputSchema": schema([:]), "annotations": readOnly],
        ["name": "get_profile", "title": "Get a profile",
         "description": "Get a profile's full context: resume, job description, company notes, stories, documents and prep summary.",
         "inputSchema": schema(["profile_id": profileID]), "annotations": readOnly],
        ["name": "create_profile", "title": "Create a profile",
         "description": "Create a new interview profile. Provide as much as is known; everything can be updated later.",
         "inputSchema": schema([
             "name": str("Short profile name, e.g. 'Stripe – Senior Backend'"),
             "target_role": str, "company": str, "stage": stageEnum, "candidate_name": str,
             "resume_text": str("Full resume as plain text"),
             "job_description": str("Full job description text"),
             "company_notes": str("Mission, products, values, recent news, interviewers"),
             "salary_expectation": str, "logistics": str("Availability, location, visa, notice period"),
             "set_active": ["type": "boolean", "description": "Make it the profile used for live interviews (default true)"],
         ], required: ["name"]), "annotations": additive],
        ["name": "update_profile", "title": "Update a profile",
         "description": "Replace fields of a profile. Only the fields you pass are changed.",
         "inputSchema": schema([
             "profile_id": profileID, "name": str, "target_role": str, "company": str, "stage": stageEnum,
             "candidate_name": str, "resume_text": str, "job_description": str, "jd_source_url": str,
             "company_notes": str, "salary_expectation": str, "logistics": str, "why_leaving": str,
             "custom_instructions": str("Standing instructions for how answers should sound"),
         ]), "annotations": editing],
        ["name": "set_active_profile", "title": "Set the active profile",
         "description": "Choose which profile the live overlay uses.",
         "inputSchema": schema(["profile_id": str], required: ["profile_id"]), "annotations": editing],
        ["name": "add_company_notes", "title": "Add company research",
         "description": "Append research about the company or interviewers to the profile's company notes (used to tailor live answers).",
         "inputSchema": schema(["profile_id": profileID, "notes": str("Concise, factual notes; include sources")],
                               required: ["notes"]), "annotations": additive],
        ["name": "add_document", "title": "Add a context document",
         "description": "Attach a text document to a profile (project write-up, prepared answers, performance review…).",
         "inputSchema": schema(["profile_id": profileID, "name": str, "text": str], required: ["name", "text"]),
         "annotations": additive],
        ["name": "import_file", "title": "Import a local file",
         "description": "Read a local PDF, DOCX, RTF, Markdown or text file and store it as the resume, the job description, or an extra document.",
         "inputSchema": schema([
             "profile_id": profileID, "path": str("Absolute path; ~ is allowed"),
             "as": ["type": "string", "enum": ["resume", "job_description", "document"]],
         ], required: ["path", "as"]), "annotations": editing],
        ["name": "add_story", "title": "Add a STAR story",
         "description": "Add a STAR story to the profile's Story Bank for behavioral answers.",
         "inputSchema": schema([
             "profile_id": profileID, "title": str, "situation": str, "task": str, "action": str, "result": str,
             "tags": ["type": "array", "items": ["type": "string"]],
             "invented": ["type": "boolean", "description": "True if not from the user's real experience"],
         ], required: ["title", "situation", "action", "result"]), "annotations": additive],
        ["name": "add_prepared_answer", "title": "Add a prepared answer",
         "description": "Add a likely interview question with a first-person answer to the profile's prep question bank.",
         "inputSchema": schema([
             "profile_id": profileID, "question": str, "answer": str("First-person answer to say"),
             "stage": str("screening | hiring manager | behavioral | technical | system design | coding | culture"),
         ], required: ["question", "answer"]), "annotations": additive],
        ["name": "list_sessions", "title": "List interview sessions",
         "description": "List saved interview and mock-interview sessions, newest first, with scores.",
         "inputSchema": schema(["limit": ["type": "integer", "minimum": 1, "maximum": 100]]), "annotations": readOnly],
        ["name": "get_session", "title": "Get a session",
         "description": "Get a saved session: coaching report, claims made, and optionally the full transcript.",
         "inputSchema": schema(["session_id": str, "include_transcript": ["type": "boolean"]], required: ["session_id"]),
         "annotations": readOnly],
    ]

    // MARK: Dispatch

    func call(_ name: String, _ a: [String: Any]) throws -> String {
        profiles.reload()
        sessions.reload()
        switch name {
        case "list_profiles": return listProfiles()
        case "get_profile": return profileText(try profile(a))
        case "create_profile": return try createProfile(a)
        case "update_profile": return try updateProfile(a)
        case "set_active_profile":
            let p = try profile(a, required: true)
            var s = AppSettings.load()
            s.activeProfileID = p.id
            s.save()
            return "Active profile is now “\(p.name)”."
        case "add_company_notes":
            var p = try profile(a)
            let notes = try string(a, "notes")
            let stamp = Date().formatted(date: .abbreviated, time: .omitted)
            p.companyNotes += (p.companyNotes.isEmpty ? "" : "\n\n") + "[Added \(stamp)]\n" + notes
            profiles.update(p)
            return "Added \(notes.count) characters of notes to “\(p.name)”."
        case "add_document":
            var p = try profile(a)
            let doc = ContextDoc(name: try string(a, "name"), text: try string(a, "text"))
            p.extraDocs.append(doc)
            profiles.update(p)
            return "Attached “\(doc.name)” to “\(p.name)”."
        case "import_file": return try importFile(a)
        case "add_story":
            var p = try profile(a)
            var story = Story()
            story.title = try string(a, "title")
            story.situation = a["situation"] as? String ?? ""
            story.task = a["task"] as? String ?? ""
            story.action = a["action"] as? String ?? ""
            story.result = a["result"] as? String ?? ""
            story.tags = a["tags"] as? [String] ?? []
            story.invented = a["invented"] as? Bool ?? false
            p.stories.append(story)
            profiles.update(p)
            return "Added story “\(story.title)” to “\(p.name)” (\(p.stories.count) stories)."
        case "add_prepared_answer":
            var p = try profile(a)
            var prep = p.prep ?? PrepPack()
            prep.questions.append(PrepQA(stage: a["stage"] as? String ?? "general",
                                         question: try string(a, "question"), answer: try string(a, "answer")))
            p.prep = prep
            profiles.update(p)
            return "Added prepared answer to “\(p.name)” (\(prep.questions.count) in the question bank)."
        case "list_sessions": return listSessions(limit: a["limit"] as? Int ?? 20)
        case "get_session": return try sessionText(a)
        default: throw MCPToolError("Unknown tool \(name)")
        }
    }

    // MARK: Helpers

    private func string(_ a: [String: Any], _ key: String) throws -> String {
        guard let v = a[key] as? String, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPToolError("Missing required argument “\(key)”.")
        }
        return v
    }

    private func profile(_ a: [String: Any], required: Bool = false) throws -> Profile {
        if let raw = a["profile_id"] as? String, !raw.isEmpty {
            guard let id = UUID(uuidString: raw), let p = profiles.profile(id) else {
                throw MCPToolError("No profile with id \(raw). Call list_profiles to see ids.")
            }
            return p
        }
        if required { throw MCPToolError("Missing required argument “profile_id”.") }
        if let p = profiles.profile(AppSettings.load().activeProfileID) ?? (profiles.profiles.count == 1 ? profiles.profiles.first : nil) {
            return p
        }
        throw MCPToolError(profiles.profiles.isEmpty
            ? "There are no profiles yet. Create one with create_profile."
            : "No active profile. Pass profile_id (see list_profiles) or call set_active_profile.")
    }

    private func listProfiles() -> String {
        let active = AppSettings.load().activeProfileID
        guard !profiles.profiles.isEmpty else { return "No profiles yet. Create one with create_profile." }
        return profiles.profiles.map { p in
            var line = "- \(p.name)\(p.id == active ? " (ACTIVE)" : "") — id: \(p.id.uuidString)\n"
            line += "  role: \(p.targetRole.isEmpty ? "—" : p.targetRole) · company: \(p.company.isEmpty ? "—" : p.company) · stage: \(p.stage.rawValue)\n"
            line += "  resume: \(p.resumeText.isEmpty ? "missing" : "\(p.resumeText.count) chars") · JD: \(p.jobDescription.isEmpty ? "missing" : "\(p.jobDescription.count) chars")"
            line += " · stories: \(p.stories.count) · docs: \(p.extraDocs.count) · prepared answers: \(p.prep?.questions.count ?? 0)"
            return line
        }.joined(separator: "\n")
    }

    func profileText(_ p: Profile) -> String {
        var s = "# \(p.name)\nid: \(p.id.uuidString)\n\n" + p.brief()
        if !p.stories.isEmpty { s += "\n" + PromptLibrary.storiesBlock(p.stories) + "\n" }
        if !p.extraDocs.isEmpty {
            s += "\n## DOCUMENTS\n" + p.extraDocs.map { "- \($0.name) (\($0.text.count) chars)" }.joined(separator: "\n") + "\n"
        }
        if let prep = p.prep {
            s += "\n## PREP\nPitch: \(prep.pitch)\n"
            if !prep.gapAnalysis.isEmpty {
                s += "Gaps: " + prep.gapAnalysis.map { "\($0.requirement) [\($0.status)]" }.joined(separator: "; ") + "\n"
            }
            s += "Prepared questions:\n" + prep.questions.map { "- (\($0.stage)) \($0.question)" }.joined(separator: "\n") + "\n"
        }
        return s
    }

    private func applyFields(_ a: [String: Any], to p: inout Profile) throws {
        if let v = a["name"] as? String { p.name = v }
        if let v = a["target_role"] as? String { p.targetRole = v }
        if let v = a["company"] as? String { p.company = v }
        if let v = a["candidate_name"] as? String { p.candidateName = v }
        if let v = a["resume_text"] as? String { p.resumeText = v }
        if let v = a["job_description"] as? String { p.jobDescription = v }
        if let v = a["jd_source_url"] as? String { p.jdSourceURL = v }
        if let v = a["company_notes"] as? String { p.companyNotes = v }
        if let v = a["salary_expectation"] as? String { p.salaryExpectation = v }
        if let v = a["logistics"] as? String { p.logistics = v }
        if let v = a["why_leaving"] as? String { p.whyLeaving = v }
        if let v = a["custom_instructions"] as? String { p.customInstructions = v }
        if let v = a["stage"] as? String {
            guard let stage = InterviewStage(rawValue: v) else {
                throw MCPToolError("Unknown stage “\(v)”. Use one of: \(InterviewStage.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            p.stage = stage
        }
    }

    private func createProfile(_ a: [String: Any]) throws -> String {
        var p = Profile()
        try applyFields(a, to: &p)
        p.name = try string(a, "name")
        profiles.add(p)
        if a["set_active"] as? Bool ?? true {
            var s = AppSettings.load()
            s.activeProfileID = p.id
            s.save()
        }
        return "Created profile “\(p.name)” (id \(p.id.uuidString)). Open iView → Profiles & Prep → Prep to generate the prep pack."
    }

    private func updateProfile(_ a: [String: Any]) throws -> String {
        var p = try profile(a)
        let keys = a.keys.filter { $0 != "profile_id" }
        guard !keys.isEmpty else { throw MCPToolError("Pass at least one field to change.") }
        try applyFields(a, to: &p)
        profiles.update(p)
        return "Updated \(keys.sorted().joined(separator: ", ")) on “\(p.name)”."
    }

    private func importFile(_ a: [String: Any]) throws -> String {
        var p = try profile(a)
        let path = (try string(a, "path") as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { throw MCPToolError("No file at \(path).") }
        let text = try DocumentImporter.text(from: url)
        switch a["as"] as? String {
        case "resume":
            p.resumeText = text
            p.resumeFileName = url.lastPathComponent
        case "job_description":
            p.jobDescription = text
        case "document":
            p.extraDocs.append(ContextDoc(name: url.lastPathComponent, text: text))
        default:
            throw MCPToolError("“as” must be resume, job_description or document.")
        }
        profiles.update(p)
        return "Imported \(url.lastPathComponent) (\(text.count) characters) as \(a["as"] as? String ?? "") into “\(p.name)”."
    }

    private func listSessions(limit: Int) -> String {
        guard !sessions.sessions.isEmpty else { return "No saved sessions yet." }
        return sessions.sessions.prefix(max(1, min(limit, 100))).map { s in
            "- \(s.title) — \(s.startedAt.formatted(date: .abbreviated, time: .shortened)), \(max(1, Int(s.duration / 60))) min"
                + (s.report.map { ", score \($0.overallScore)/10" } ?? ", no report")
                + " — id: \(s.id.uuidString)"
        }.joined(separator: "\n")
    }

    private func sessionText(_ a: [String: Any]) throws -> String {
        let raw = try string(a, "session_id")
        guard let id = UUID(uuidString: raw), let s = sessions.session(id) else {
            throw MCPToolError("No session with id \(raw). Call list_sessions to see ids.")
        }
        var copy = s
        if !(a["include_transcript"] as? Bool ?? false) { copy.utterances = [] }
        var md = copy.markdown()
        if !s.ledger.isEmpty {
            md += "## Claims made\n" + s.ledger.map { "- \($0.topic): \($0.detail)\($0.invented ? " [invented]" : "")" }.joined(separator: "\n")
        }
        return md
    }

    // MARK: Resources

    func resourceList() -> [[String: Any]] {
        profiles.reload()
        sessions.reload()
        let p = profiles.profiles.map { p -> [String: Any] in
            ["uri": "iview://profiles/\(p.id.uuidString)", "name": "profile-\(p.id.uuidString.prefix(8))",
             "title": "Profile: \(p.name)", "mimeType": "text/markdown",
             "description": [p.targetRole, p.company].filter { !$0.isEmpty }.joined(separator: " at ")]
        }
        let s = sessions.sessions.prefix(50).map { s -> [String: Any] in
            ["uri": "iview://sessions/\(s.id.uuidString)", "name": "session-\(s.id.uuidString.prefix(8))",
             "title": "Session: \(s.title) (\(s.startedAt.formatted(date: .abbreviated, time: .omitted)))",
             "mimeType": "text/markdown"]
        }
        return p + s
    }

    func readResource(_ uri: String) -> String? {
        profiles.reload()
        sessions.reload()
        let parts = uri.replacingOccurrences(of: "iview://", with: "").split(separator: "/")
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return nil }
        switch parts[0] {
        case "profiles": return profiles.profile(id).map(profileText)
        case "sessions": return sessions.session(id)?.markdown()
        default: return nil
        }
    }
}

/// Reusable prompts that appear as slash commands in MCP clients.
enum MCPPrompts {
    static let definitions: [[String: Any]] = [
        ["name": "prepare_interview", "title": "Prepare for an interview",
         "description": "Research the company and role, then load notes, stories and prepared answers into iView.",
         "arguments": [
            ["name": "company", "description": "Company name", "required": true],
            ["name": "role", "description": "Role title", "required": false],
            ["name": "job_url", "description": "Link to the job posting", "required": false],
         ]],
        ["name": "review_last_interview", "title": "Review my last interview",
         "description": "Read the most recent session report and build a practice plan for the next round.",
         "arguments": [] as [Any]],
    ]

    static func messages(_ name: String, _ args: [String: String]) -> [[String: Any]]? {
        let text: String
        switch name {
        case "prepare_interview":
            let company = args["company"] ?? "the company"
            text = """
            Help me prepare for my \(args["role"].map { "\($0) " } ?? "")interview at \(company)\(args["job_url"].map { " (posting: \($0))" } ?? "").
            1. Call list_profiles. Use the matching profile, or create_profile (with the job description, if you can read the posting) and make it active.
            2. Research \(company): products, business model, recent news and launches, engineering blog and tech stack, values, interview process and commonly reported questions. Save a concise, sourced summary with add_company_notes.
            3. Read my profile with get_profile and compare my resume to the job. For the 6–10 questions I'm most likely to get, call add_prepared_answer with a first-person answer in my voice.
            4. Where the job needs a story my resume lacks, add_story with a plausible example, marking invented details with ⟦ ⟧ and setting invented: true.
            Finish with a short summary of what you saved and what I should still practice.
            """
        case "review_last_interview":
            text = """
            Call list_sessions, then get_session for the most recent one with include_transcript true. Summarize how it went, \
            the three weakest answers and why, and the claims I made that I must stay consistent with. Then build a short practice plan \
            for the next round, and save improved answers to the matching profile with add_prepared_answer.
            """
        default:
            return nil
        }
        return [["role": "user", "content": ["type": "text", "text": text]]]
    }
}
