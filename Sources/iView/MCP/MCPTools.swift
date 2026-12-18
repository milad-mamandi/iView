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
    private let llmOverride: (any LLMClient)?

    init(llmOverride: (any LLMClient)? = nil) {
        self.llmOverride = llmOverride
    }

    // MARK: Definitions

    private static func schema(_ props: [String: [String: Any]], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": props, "required": required, "additionalProperties": false]
    }
    private static let profileID: [String: Any] = ["type": "string", "description": "Profile id from list_profiles. Defaults to the active profile."]
    private static let str: [String: Any] = ["type": "string"]
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    /// The screening facts a profile tool can set (`ScreeningFacts`).
    private static let screeningFields: [String: [String: Any]] = {
        var out: [String: [String: Any]] = [
            "salary_expectation": str("The expected salary as the candidate would say it, e.g. '70–80k base'"),
            "salary_currency": str("Currency of the salary expectation, e.g. 'EUR'"),
            "salary_period": ["type": "string", "enum": PayPeriod.allCases.map(\.rawValue)],
            "salary_basis": ["type": "string", "enum": PayBasis.allCases.map(\.rawValue)],
        ]
        for f in ScreeningFacts.fields { out[f.key] = str(f.help) }
        return out
    }()

    /// `fields` with `extra` added.
    private static func with(_ fields: [String: [String: Any]], _ extra: [String: [String: Any]]) -> [String: [String: Any]] {
        fields.merging(extra) { a, _ in a }
    }

    private static let logisticsHelp = "Logistics without a field of their own: location, remote or relocation, visa"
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
         "inputSchema": schema(with([
             "name": str("Short profile name, e.g. 'Stripe – Senior Backend'"),
             "target_role": str, "company": str, "stage": stageEnum, "candidate_name": str,
             "resume_text": str("Full resume as plain text"),
             "job_description": str("Full job description text"),
             "company_notes": str("Mission, products, values, recent news, interviewers"),
             "logistics": str(logisticsHelp),
             "set_active": ["type": "boolean", "description": "Make it the profile used for live interviews (default true)"],
         ], screeningFields), required: ["name"]), "annotations": additive],
        ["name": "update_profile", "title": "Update a profile",
         "description": "Replace fields of a profile. Only the fields you pass are changed.",
         "inputSchema": schema(with([
             "profile_id": profileID, "name": str, "target_role": str, "company": str, "stage": stageEnum,
             "candidate_name": str, "resume_text": str, "job_description": str, "jd_source_url": str,
             "company_notes": str, "logistics": str(logisticsHelp), "why_leaving": str,
             "custom_instructions": str("Standing instructions for how answers should sound"),
             "city": str, "region": str("State or region"), "country": str,
             "time_zone": str("IANA time zone, e.g. 'Europe/Bucharest'; empty to work it out from the place"),
         ], screeningFields)), "annotations": editing],
        ["name": "set_active_profile", "title": "Set the active profile",
         "description": "Choose which profile the live overlay uses.",
         "inputSchema": schema(["profile_id": str], required: ["profile_id"]), "annotations": editing],
        ["name": "add_company_notes", "title": "Add company research",
         "description": "Append research about the company or interviewers to the profile's company notes (used to tailor live answers).",
         "inputSchema": schema(["profile_id": profileID, "notes": str("Concise, factual notes; include sources")],
                               required: ["notes"]), "annotations": additive],
        ["name": "add_document", "title": "Add a context document",
         "description": "Attach a text document to a profile (project write-up, prepared answers, performance review…).",
         "inputSchema": schema([
             "profile_id": profileID, "name": str, "text": str,
             "replace": ["type": "boolean", "description": "If true, replace an existing document with the same name instead of appending a duplicate"],
         ], required: ["name", "text"]),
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
        ["name": "list_projects", "title": "List attached project folders",
         "description": "List local codebase folders currently attached as live interview walkthrough context.",
         "inputSchema": schema([:]), "annotations": readOnly],
        ["name": "add_project", "title": "Attach a local project folder",
         "description": "Scan a local codebase folder (skipping .env, keys, lockfiles, binaries and build folders) and attach it as live interview walkthrough context.",
         "inputSchema": schema(["path": str("Absolute path to a local project folder; ~ is allowed")], required: ["path"]),
         "annotations": editing],
        ["name": "remove_project", "title": "Remove an attached project folder",
         "description": "Detach one local project folder (by id, prefix, or exact name) or all attached projects.",
         "inputSchema": schema([
             "project_id": str("Project id (or prefix) or exact project name from list_projects"),
             "all": ["type": "boolean", "description": "Set true to remove all attached projects"],
         ]), "annotations": editing],
        ["name": "list_sessions", "title": "List interview sessions",
         "description": "List saved interview and mock-interview sessions, newest first, with scores.",
         "inputSchema": schema(["limit": ["type": "integer", "minimum": 1, "maximum": 100]]), "annotations": readOnly],
        ["name": "get_session", "title": "Get a session",
         "description": "Get a saved session: coaching report, claims made, and optionally the full transcript.",
         "inputSchema": schema(["session_id": str, "include_transcript": ["type": "boolean"]], required: ["session_id"]),
         "annotations": readOnly],

        // Improving the copilot itself (for an assistant working on iView's source, e.g. Claude Code).
        ["name": "list_flags", "title": "List flagged moments",
         "description": "Moments where the copilot went wrong in past interviews: flags raised by the user (hotkey, overlay, review) and automatic ones detected from the trace (signal names like answerNowAfterSkip, slowAnswer, unansweredQuestion). Newest sessions first.",
         "inputSchema": schema(["session_id": str("Only this session (default: all)"),
                                "category": ["type": "string", "enum": SessionFlag.Category.allCases.map(\.rawValue)],
                                "source": ["type": "string", "enum": ["manual", "auto"]],
                                "limit": ["type": "integer", "description": "Maximum flags (default 50)"]]),
         "annotations": readOnly],
        ["name": "get_session_trace", "title": "Get a session's copilot trace",
         "description": "Chronological digest of what the copilot did in a session: interviewer turns with auto-detect decisions, answers with timings, tokens and scripts, what the candidate said next, flags, ratings and STT problems. With around (mm:ss) it zooms into a window and include_prompts adds the exact prompts and responses of the model calls there.",
         "inputSchema": schema(["session_id": str, "around": str("Timestamp mm:ss from the session start"),
                                "window_seconds": ["type": "integer", "description": "Half-width of the window (default 60)"],
                                "include_prompts": ["type": "boolean", "description": "Include full prompts and responses (needs around)"]],
                               required: ["session_id"]),
         "annotations": readOnly],
        ["name": "get_copilot_qa", "title": "Get the Copilot QA review",
         "description": "The QA findings for a session (where the copilot failed, likely causes, concrete fixes targeting prompts, settings, heuristics or code), if generated in the app, plus the trace digest.",
         "inputSchema": schema(["session_id": str], required: ["session_id"]), "annotations": readOnly],
        ["name": "get_prompt", "title": "Get a copilot prompt",
         "description": "Without name: every named prompt piece with its hash and the current prompt version. With name: its full text and the source file that defines it.",
         "inputSchema": schema(["name": str("e.g. detector.system, copilot.instant, mode.systemDesign")]), "annotations": readOnly],
        ["name": "get_insights", "title": "Get copilot insights",
         "description": "Copilot quality across sessions grouped by build and prompt version: missed and wrong questions, slow and weak answers per 10 answers, answer-now and refine rates, first-token percentiles per model, automatic signals.",
         "inputSchema": schema([:]), "annotations": readOnly],
        ["name": "run_detection_replay", "title": "Replay question detection",
         "description": "Re-runs question detection with the current build's prompts and the user's fast model on every interviewer turn of a session (or only labeled ones), and reports fixed, regressed, still-wrong and changed decisions. Makes up to ~60 small model calls. Answer replays are CLI-only: scripts/replay.sh.",
         "inputSchema": schema(["session_id": str("Session id, or \"last\""), "labeled_only": ["type": "boolean"]], required: ["session_id"]),
         "annotations": ["readOnlyHint": false, "openWorldHint": true]],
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
            let replace = try strictBool(a, "replace")
            var p = try profile(a)
            let doc = ContextDoc(name: try string(a, "name"), text: try string(a, "text"))
            var replaced = false
            if replace {
                if let idx = p.extraDocs.firstIndex(where: { $0.name.caseInsensitiveCompare(doc.name) == .orderedSame }) {
                    p.extraDocs[idx] = doc
                    p.extraDocs.removeAll { $0.id != doc.id && $0.name.caseInsensitiveCompare(doc.name) == .orderedSame }
                    replaced = true
                } else {
                    p.extraDocs.append(doc)
                }
            } else {
                p.extraDocs.append(doc)
            }
            profiles.update(p)
            return replaced ? "Updated “\(doc.name)” on “\(p.name)”." : "Attached “\(doc.name)” to “\(p.name)”."
        case "import_file": return try importFile(a)
        case "add_story":
            var p = try profile(a)
            var story = Story()
            story.title = try string(a, "title")
            story.situation = try string(a, "situation")
            story.task = a["task"] as? String ?? ""
            story.action = try string(a, "action")
            story.result = try string(a, "result")
            story.tags = a["tags"] as? [String] ?? []
            story.invented = try strictBool(a, "invented")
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
        case "list_projects": return listProjects()
        case "add_project": return try addProject(a)
        case "remove_project": return try removeProject(a)
        case "list_sessions": return listSessions(limit: try strictInt(a, "limit", default: 20))
        case "get_session": return try sessionText(a)
        case "list_flags": return try listFlags(a)
        case "get_session_trace": return try traceText(a)
        case "get_copilot_qa":
            let s = try session(a)
            let model = DebriefModel(.load(s))
            return (s.qa == nil ? "No QA review yet (Session History → Debrief → Copilot QA generates one). Trace digest only.\n\n" : "")
                + CopilotQA.markdown(s.qa, model: model)
        case "get_prompt": return try promptText(a)
        case "get_insights": return Insights.markdown(Insights.compute(sessions: sessions.sessions))
        case "run_detection_replay": return try detectionReplay(a)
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

    private func strictBool(_ a: [String: Any], _ key: String, default fallback: Bool = false) throws -> Bool {
        guard let raw = a[key], !(raw is NSNull) else { return fallback }
        guard let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
            throw MCPToolError("“\(key)” must be a boolean.")
        }
        return n.boolValue
    }

    private func strictInt(_ a: [String: Any], _ key: String, default fallback: Int) throws -> Int {
        guard let raw = a[key], !(raw is NSNull) else { return fallback }
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else {
            throw MCPToolError("“\(key)” must be an integer.")
        }
        let d = n.doubleValue
        guard d.isFinite, d.rounded() == d, d >= Double(Int.min), d < Double(Int.max) else {
            throw MCPToolError("“\(key)” must be an integer.")
        }
        return Int(d)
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

    private static let stringFields: [String: WritableKeyPath<Profile, String>] = [
        "name": \.name,
        "target_role": \.targetRole,
        "company": \.company,
        "candidate_name": \.candidateName,
        "resume_text": \.resumeText,
        "job_description": \.jobDescription,
        "jd_source_url": \.jdSourceURL,
        "company_notes": \.companyNotes,
        "logistics": \.logistics,
        "why_leaving": \.whyLeaving,
        "custom_instructions": \.customInstructions,
        "city": \.city,
        "region": \.region,
        "country": \.country,
    ]

    @discardableResult
    private func applyFields(_ a: [String: Any], to p: inout Profile, allowing ignored: Set<String>) throws -> [String] {
        var applied: [String] = []
        let screeningMap = Dictionary(uniqueKeysWithValues: ScreeningFacts.fields.map { ($0.key, $0.path) })
        func reqString(_ key: String, value: Any) throws -> String {
            guard let s = value as? String else { throw MCPToolError("“\(key)” must be a string.") }
            return s
        }
        for key in a.keys.sorted() {
            if ignored.contains(key) { continue }
            let raw = a[key]!
            if let path = Self.stringFields[key] {
                p[keyPath: path] = try reqString(key, value: raw)
            } else if let path = screeningMap[key] {
                p.screening[keyPath: path] = try reqString(key, value: raw)
            } else {
                switch key {
                case "salary_expectation": p.screening.salary = try reqString(key, value: raw)
                case "salary_currency": p.screening.salaryCurrency = try reqString(key, value: raw)
                case "salary_period": p.screening.salaryPeriod = try Self.choice(PayPeriod.self, try reqString(key, value: raw), key)
                case "salary_basis": p.screening.salaryBasis = try Self.choice(PayBasis.self, try reqString(key, value: raw), key)
                case "time_zone":
                    let v = try reqString(key, value: raw)
                    let id = v.trimmingCharacters(in: .whitespaces)
                    guard id.isEmpty || TimeZone(identifier: id) != nil else {
                        throw MCPToolError("Unknown time zone “\(v)”. Use an IANA name like Europe/Bucharest or America/New_York.")
                    }
                    p.timeZone = id
                case "stage": p.stage = try Self.choice(InterviewStage.self, try reqString(key, value: raw), key)
                default: throw MCPToolError("Unknown profile field “\(key)”.")
                }
            }
            applied.append(key)
        }
        return applied
    }

    /// One of a fixed set of values, by its raw name.
    private static func choice<T: RawRepresentable & CaseIterable>(_ type: T.Type, _ value: String, _ field: String) throws -> T
    where T.RawValue == String {
        guard let v = T(rawValue: value) else {
            throw MCPToolError("Unknown \(field) “\(value)”. Use one of: \(T.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return v
    }

    private func createProfile(_ a: [String: Any]) throws -> String {
        let setActive = try strictBool(a, "set_active", default: true)
        var p = Profile()
        try applyFields(a, to: &p, allowing: ["set_active"])
        p.name = try string(a, "name")
        profiles.add(p)
        if setActive {
            var s = AppSettings.load()
            s.activeProfileID = p.id
            s.save()
        }
        return "Created profile “\(p.name)” (id \(p.id.uuidString)). Open iView → Profiles & Prep → Prep to generate the prep pack."
    }

    private func updateProfile(_ a: [String: Any]) throws -> String {
        var p = try profile(a)
        let applied = try applyFields(a, to: &p, allowing: ["profile_id"])
        guard !applied.isEmpty else { throw MCPToolError("Pass at least one field to change.") }
        profiles.update(p)
        return "Updated \(applied.joined(separator: ", ")) on “\(p.name)”."
    }

    private static func resolveSafePath(_ rawPath: String, rejectBroadRoots: Bool = false) throws -> URL {
        let expanded = (rawPath as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw MCPToolError("Path must be absolute (or start with ~).")
        }
        let resolved = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL
        let storeRoot = Store.root.resolvingSymlinksInPath().standardizedFileURL.path
        let standardRoot = Store.standardRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path
        let blockedDirs = [
            storeRoot,
            standardRoot,
            "\(home)/Library",
            "\(home)/.ssh",
            "\(home)/.aws",
            "\(home)/.gnupg",
            "\(home)/.config",
            "\(home)/.kube",
            "\(home)/.docker",
            "\(home)/.claude",
            "\(home)/.gcloud",
            "\(home)/.azure",
            "/etc",
            "/private/etc",
            "/System",
            "/Library",
        ].map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }
        for dir in blockedDirs where resolved.path == dir || resolved.path.hasPrefix(dir + "/") {
            throw MCPToolError("Cannot access protected directory \(dir).")
        }
        if rejectBroadRoots, ["/", home, "/Users", "/Volumes"].contains(resolved.path) {
            throw MCPToolError("Choose a specific project subfolder rather than \(resolved.path).")
        }
        return resolved
    }

    private func importFile(_ a: [String: Any]) throws -> String {
        var p = try profile(a)
        let role = a["as"] as? String
        guard role == "resume" || role == "job_description" || role == "document" else {
            throw MCPToolError("“as” must be resume, job_description or document.")
        }
        let path = try string(a, "path")
        let resolved = try Self.resolveSafePath(path)
        let allowedExts: Set<String> = ["pdf", "docx", "doc", "rtf", "rtfd", "odt", "txt", "md", "markdown", "text", "html", "htm"]
        let ext = resolved.pathExtension.lowercased()
        guard allowedExts.contains(ext) else {
            throw MCPToolError("Unsupported file type “.\(ext.isEmpty ? "none" : ext)” for import_file.")
        }
        guard FileManager.default.fileExists(atPath: resolved.path) else { throw MCPToolError("No file at \(path).") }
        let vals = try resolved.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
        if ext == "rtfd" {
            guard vals.isDirectory == true else { throw MCPToolError("Not a valid .rtfd package.") }
            var totalSize = 0
            if let children = FileManager.default.enumerator(
                at: resolved,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey],
                options: [],
                errorHandler: { _, _ in true }
            ) {
                for case let child as URL in children {
                    let cvals = try child.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
                    if cvals.isSymbolicLink == true {
                        throw MCPToolError("Cannot import .rtfd containing symbolic links.")
                    }
                    if cvals.isRegularFile == true {
                        totalSize += cvals.fileSize ?? 0
                        guard totalSize <= 25_000_000 else { throw MCPToolError("File exceeds 25 MB limit.") }
                    }
                }
            }
        } else {
            guard vals.isRegularFile == true else { throw MCPToolError("Path is not a regular file.") }
            guard (vals.fileSize ?? 0) <= 25_000_000 else { throw MCPToolError("File exceeds 25 MB limit.") }
        }
        let text = try DocumentImporter.text(from: resolved)
        switch role {
        case "resume":
            p.resumeText = text
            p.resumeFileName = resolved.lastPathComponent
            ResumeFacts.parse(text).apply(to: &p)
        case "job_description":
            p.jobDescription = text
        case "document":
            p.extraDocs.append(ContextDoc(name: resolved.lastPathComponent, text: text))
        default:
            break
        }
        profiles.update(p)
        return "Imported \(resolved.lastPathComponent) (\(text.count) characters) as \(role ?? "") into “\(p.name)”."
    }

    private func listProjects() -> String {
        let projects = ProjectContext.loadSaved()
        guard !projects.isEmpty else {
            return "No project folders attached. Use add_project to attach a local codebase, or add_document to attach a concise project brief to a profile."
        }
        return projects.map { p in
            "- \(p.name) — id: \(p.id.uuidString)\n  path: \(p.rootPath) · files: \(p.files.count) (\(p.formattedSize)) · overview: \(p.overview.count) chars"
        }.joined(separator: "\n")
    }

    private func addProject(_ a: [String: Any]) throws -> String {
        let path = try string(a, "path")
        let resolved = try Self.resolveSafePath(path, rejectBroadRoots: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
            throw MCPToolError("No folder at \(path).")
        }
        guard isDir.boolValue else {
            throw MCPToolError(ProjectImportError.notDirectory(resolved.lastPathComponent).localizedDescription)
        }
        var scanned = try ProjectImporter.scan(url: resolved)
        var projects = ProjectContext.loadSaved()
        let refreshed = ProjectContext.upsert(&scanned, into: &projects)
        ProjectContext.save(projects)
        let verb = refreshed ? "Refreshed" : "Added"
        return "\(verb) project “\(scanned.name)” (id \(scanned.id.uuidString) · \(scanned.fileSummary) · \(scanned.formattedSize) · overview \(scanned.overview.count) chars)."
    }

    private func removeProject(_ a: [String: Any]) throws -> String {
        let removeAll = try strictBool(a, "all")
        var projects = ProjectContext.loadSaved()
        if removeAll {
            guard !projects.isEmpty else { return "No projects were attached." }
            let count = projects.count
            ProjectContext.save([])
            return "Removed all \(count) attached project\(count == 1 ? "" : "s")."
        }
        let raw = try string(a, "project_id")
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches = projects.indices.filter {
            projects[$0].id.uuidString.lowercased().hasPrefix(q) || projects[$0].name.lowercased() == q
        }
        guard !matches.isEmpty else {
            throw MCPToolError("No attached project matching “\(raw)”. Call list_projects to see attached projects.")
        }
        guard matches.count == 1 else {
            throw MCPToolError("“\(raw)” matches \(matches.count) projects; use a longer id.")
        }
        let removed = projects.remove(at: matches[0])
        ProjectContext.save(projects)
        return "Removed project “\(removed.name)”."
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
        let s = try session(a)
        let includeTranscript = try strictBool(a, "include_transcript")
        var copy = s
        if !includeTranscript { copy.utterances = [] }
        var md = copy.markdown()
        if !s.ledger.isEmpty {
            md += "## Claims made\n" + s.ledger.map { "- \($0.topic): \($0.detail)\($0.invented ? " [invented]" : "")" }.joined(separator: "\n")
        }
        return md
    }

    // MARK: Copilot improvement

    private func session(_ a: [String: Any]) throws -> SessionRecord {
        let raw = try string(a, "session_id")
        if raw.lowercased() == "last" {
            guard let s = sessions.sessions.first(where: { !$0.inProgress }) else {
                throw MCPToolError("No finished session found. Call list_sessions to see ids.")
            }
            return s
        }
        let matches = sessions.sessions.filter { $0.id.uuidString.lowercased().hasPrefix(raw.lowercased()) }
        guard !matches.isEmpty else {
            throw MCPToolError("No session with id \(raw). Call list_sessions to see ids.")
        }
        guard matches.count == 1 else {
            throw MCPToolError("Session id prefix “\(raw)” matches \(matches.count) sessions; use more characters.")
        }
        return matches[0]
    }

    private func listFlags(_ a: [String: Any]) throws -> String {
        let only = try (a["session_id"] as? String).map { _ in try session(a) }
        var category: SessionFlag.Category?
        if let rawCat = a["category"] as? String {
            guard let parsed = SessionFlag.Category(rawValue: rawCat) else {
                let valid = SessionFlag.Category.allCases.map(\.rawValue).joined(separator: ", ")
                throw MCPToolError("Unknown category “\(rawCat)”. Use one of: \(valid).")
            }
            category = parsed
        }
        let source = a["source"] as? String
        if let source, source != "auto" && source != "manual" && source != "user" {
            throw MCPToolError("Unknown source “\(source)”. Use manual or auto.")
        }
        let limit = max(1, min(try strictInt(a, "limit", default: 50), 500))
        var lines: [String] = []
        var shown = 0
        for s in only.map({ [$0] }) ?? sessions.sessions {
            let flags = s.flags.filter { f in
                (category == nil || f.category == category) && (source == nil || (source == "auto") == f.isAuto)
            }.sorted { $0.at < $1.at }
            guard !flags.isEmpty else { continue }
            lines.append("## \(s.title) · \(s.startedAt.formatted(date: .abbreviated, time: .shortened)) · id \(s.id.uuidString) · build \(s.gitCommit.isEmpty ? "?" : s.gitCommit) · prompts \(s.promptVersion.isEmpty ? "?" : s.promptVersion)")
            let utterances = s.utterances
            for f in flags {
                let t = max(0, Int(f.at.timeIntervalSince(s.startedAt)))
                var line = "- \(String(format: "%02d:%02d", t / 60, t % 60)) \(f.isAuto ? "auto \(f.signal ?? "")" : "by user (\(f.source.rawValue))"): \(f.category?.rawValue ?? "uncategorized")"
                if !f.note.isEmpty { line += " — \(f.note)" }
                if let id = f.answerID, let q = s.answers.first(where: { $0.id == id })?.question { line += " · answer: “\(q)”" }
                if let id = f.utteranceID, let u = utterances.first(where: { $0.id == id }) { line += " · last words: “\(u.text.prefix(120))”" }
                lines.append(line)
                shown += 1
                if shown >= limit { break }
            }
            if shown >= limit { break }
        }
        return lines.isEmpty ? "No matching flags." : lines.joined(separator: "\n")
    }

    private func traceText(_ a: [String: Any]) throws -> String {
        let s = try session(a)
        let model = DebriefModel(.load(s))
        guard let around = a["around"] as? String else {
            return "Trace: \(Tracer.traceURL(for: s.id).path)\n\n" + CopilotQA.digest(model)
        }
        let rawParts = around.split(separator: ":", omittingEmptySubsequences: false)
        guard rawParts.count == 2, let m = Int(rawParts[0]), let sec = Int(rawParts[1]),
              m >= 0, (0..<60).contains(sec) else {
            throw MCPToolError("around must be mm:ss")
        }
        let center = model.start.addingTimeInterval(Double(m * 60 + sec))
        let half = Double(max(5, min(try strictInt(a, "window_seconds", default: 60), 900)))
        let inWindow = model.items.filter { abs($0.at.timeIntervalSince(center)) <= half }
        var out = "Window \(around) ± \(Int(half)) s of “\(s.title)”\n\n"
        out += CopilotQA.digestItems(model, items: inWindow)
        if try strictBool(a, "include_prompts") {
            for c in model.timeline.calls where abs(c.started.timeIntervalSince(center)) <= half {
                out += "\n### Model call \(c.purpose) · \(c.provider):\(c.model) · first token \(ms(c.ttftMs)) · total \(ms(c.totalMs))\n"
                for (label, hash) in [("SYSTEM", c.systemHash), ("MESSAGES", c.messagesHash), ("RESPONSE", c.responseHash)] {
                    if let h = hash, let text = model.timeline.blob(h) { out += "\n#### \(label)\n```\n\(text.prefix(12_000))\n```\n" }
                }
            }
        }
        return out
    }

    private func promptText(_ a: [String: Any]) throws -> String {
        guard let name = a["name"] as? String, !name.isEmpty else {
            let fp = PromptRegistry.fingerprints()
            return "Prompt version \(PromptRegistry.version)\n\n" + PromptRegistry.entries.map { "- \($0.name) (\(fp[$0.name] ?? ""))" }.joined(separator: "\n")
        }
        guard let text = PromptRegistry.text(name) else { throw MCPToolError("No prompt named \(name). Call get_prompt without a name to list them.") }
        return "# \(name)\nhash \(Tracer.hash(text)) · defined in \(PromptRegistry.sourceFile(name))\n\n```\n\(text)\n```"
    }

    private func detectionReplay(_ a: [String: Any]) throws -> String {
        let s = try session(a)
        let labeledOnly = try strictBool(a, "labeled_only")
        let recorded = RecordedSession.load(s)
        guard recorded.hasTrace else { throw MCPToolError("This session has no trace (recorded before tracing).") }
        var cases = Replayer.detectionCases(recorded, reviews: EvalStore.reviewedTurns())
        if labeledOnly { cases = cases.filter { $0.expected != nil } }
        cases = Array(cases.prefix(60))
        guard !cases.isEmpty else { return "Nothing to replay." }
        let replayer = Replayer(llm: llmOverride ?? LLMService.client(settings: AppSettings.load()))
        let batch = cases
        let results = runBlocking { await replayer.replayDetection(batch, jobs: CLI.detectionJobs) }
        let report = Replayer.Report(sessions: [s], detection: results)
        let dir = try? report.write()
        return report.markdown + (dir.map { "\nSaved to \($0.path)" } ?? "")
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
        let proj = ProjectContext.loadSaved().map { p -> [String: Any] in
            ["uri": "iview://projects/\(p.id.uuidString)", "name": "project-\(p.id.uuidString.prefix(8))",
             "title": "Project: \(p.name)", "mimeType": "text/markdown",
             "description": "\(p.files.count) files · \(p.formattedSize) · \(p.rootPath)"]
        }
        let s = sessions.sessions.prefix(50).map { s -> [String: Any] in
            ["uri": "iview://sessions/\(s.id.uuidString)", "name": "session-\(s.id.uuidString.prefix(8))",
             "title": "Session: \(s.title) (\(s.startedAt.formatted(date: .abbreviated, time: .omitted)))",
             "mimeType": "text/markdown"]
        }
        return p + proj + s
    }

    func readResource(_ uri: String) -> String? {
        guard uri.hasPrefix("iview://") else { return nil }
        profiles.reload()
        sessions.reload()
        let parts = uri.dropFirst("iview://".count).split(separator: "/")
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return nil }
        switch parts[0] {
        case "profiles": return profiles.profile(id).map(profileText)
        case "projects": return ProjectContext.loadSaved().first { $0.id == id }.map(projectText)
        case "sessions": return sessions.session(id)?.markdown()
        default: return nil
        }
    }

    private func projectText(_ p: ProjectContext) -> String {
        "# \(p.name)\nid: \(p.id.uuidString)\npath: \(p.rootPath)\nfiles: \(p.files.count) (\(p.formattedSize))\n\n\(p.overview)"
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
        ["name": "prepare_project", "title": "Prepare a project for interviews",
         "description": "Read a local codebase on your subscription and save a concise interview brief, STAR stories, and walkthrough Q&As into iView.",
         "arguments": [
            ["name": "project_path", "description": "Path to the local project folder (optional if already open in your workspace)", "required": false],
            ["name": "focus", "description": "Optional angle, e.g. system design, scaling, reliability, or a target role", "required": false],
         ]],
        ["name": "improve_copilot", "title": "Improve the copilot from my interviews",
         "description": "For an assistant working on iView's source: find where the copilot failed in real sessions, fix the cause, and prove it with replays and evals.",
         "arguments": [["name": "focus", "description": "Optional area, e.g. detection, latency, system design answers", "required": false]]],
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
        case "prepare_project":
            let target = args["project_path"].flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                ?? "the current workspace"
            let focus = args["focus"].flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : " Focus angle: \($0)." } ?? ""
            text = """
            Prepare my project (\(target)) for upcoming interviews using your own codebase-reading tools so this prep spends zero live iView API tokens.\(focus)
            1. Read the local project directly using your own file-reading and search tools (architecture, entry points, data flow, tests, manifests, key trade-offs).
            2. Call list_profiles and get_profile so you tailor everything to my active profile, role, and company.
            3. Write a concise, high-signal, first-person interview brief (1,500–2,500 characters) covering: Problem & goal, Architecture & data flow (concrete modules/APIs), Key engineering decisions & trade-offs, Reliability/metrics/edge cases, and What I'd improve next. Save it with add_document using name: "Project: <project name>" and replace: true.
            4. Save 1–2 concrete STAR stories drawn from real challenges in the codebase with add_story (wrap any placeholder metrics not found in the code in ⟦ ⟧ and set invented: true if needed).
            5. Save 5 likely walkthrough / deep-dive questions with crisp first-person spoken answers via add_prepared_answer (stage: "technical").
            6. Note: add_project is optional and only needed if I also want live BM25 file-level retrieval during a screen-shared codebase walkthrough — leaving raw folders unattached keeps live system prompts lean.
            Finish with a short summary of what you saved into my profile.
            """
        case "improve_copilot":
            let focus = args["focus"].map { " Focus on: \($0)." } ?? ""
            text = """
            You're improving iView, a real-time interview copilot, using evidence from my real interviews.\(focus) Work in the iView source repository.
            1. Call get_insights to see the trend by build, then list_flags (newest first) to find where the copilot let me down. Prefer moments I flagged myself; automatic flags are hints.
            2. For the worst sessions, call get_copilot_qa (or get_session_trace) and zoom into flagged moments with get_session_trace around=<mm:ss> include_prompts=true to see the exact prompts and outputs.
            3. Find the root cause: detection gate or heuristic, detector prompt, mode routing, answer prompt, model choice, latency, or speech-to-text. Use get_prompt to read the prompt and its source file.
            4. Make the smallest change in the source that fixes it. Add or update unit tests, and run scripts/test.sh.
            5. Prove it on the real moments: run_detection_replay labeled_only=true for detection changes, and for answer changes run scripts/replay.sh <session> --flagged --stage answer (it costs model calls; tell me how many first). Also run scripts/eval.sh.
            6. Report before and after: what was wrong, what you changed, fixed and regressed counts, and anything still failing.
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
