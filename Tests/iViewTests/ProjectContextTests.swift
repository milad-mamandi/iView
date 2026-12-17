import Testing
import Foundation
@testable import iView

@Suite struct ProjectContextTests {
    private func makeTempProject(_ name: String = "sample-project") throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("iview-proj-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ root: URL, _ relPath: String, _ content: String) throws {
        let url = root.appendingPathComponent(relPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private func writeBytes(_ root: URL, _ relPath: String, _ bytes: [UInt8]) throws {
        let url = root.appendingPathComponent(relPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: url)
    }

    @Test func scansPrioritizesAndExcludesSecretsBinariesAndIgnoredDirs() throws {
        let root = try makeTempProject("ledger-service")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        try write(root, "README.md", "# Ledger Service\nDouble-entry settlement API.")
        try write(root, "package.json", #"{"name":"ledger-service","version":"1.0.0"}"#)
        try write(root, "src/server.ts", "export function settleLedger() { return true; }")
        try write(root, "tests/server.test.ts", "test('settles', () => {});")
        try write(root, ".gitignore", "coverage-custom/\n*.log\nsrc/*.tmp\n**/generated\n")
        try write(root, ".env.example", "PORT=8080\n")

        // Must be skipped
        try write(root, ".env", "API_SECRET=super-secret-value")
        try write(root, ".env.local", "DB_PASSWORD=top-secret")
        try write(root, "secrets.json", #"{"token":"secret-token"}"#)
        try write(root, "keys/private.pem", "PRIVATE KEY")
        try write(root, "keys/cert.key", "KEY DATA")
        try write(root, "id_rsa", "SSH KEY")
        try write(root, "node_modules/pkg/index.js", "module.exports = {};")
        try write(root, ".git/config", "[core]")
        try write(root, ".build/debug/app.swift", "ignored")
        try write(root, "package-lock.json", "{}")
        try write(root, "coverage-custom/report.txt", "ignored by gitignore")
        try write(root, "debug.log", "ignored log")
        try write(root, "src/scratch.tmp", "ignored slash glob")
        try write(root, "src/generated/out.ts", "ignored double-star")
        try writeBytes(root, "assets/logo.png", [0x89, 0x50, 0x4E, 0x47, 0x00, 0x0D, 0x0A])
        try writeBytes(root, "bin/blob.txt", [0x41, 0x00, 0x42]) // NUL byte -> binary

        let target = root.appendingPathComponent("external.txt")
        try "symlinked".write(to: target, atomically: true, encoding: .utf8)
        let link = root.appendingPathComponent("src/link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let project = try ProjectImporter.scan(url: root)
        #expect(project.name == "ledger-service")
        #expect(project.rootPath == root.standardizedFileURL.path)

        let paths = project.files.map(\.path)
        #expect(paths.contains("README.md"))
        #expect(paths.contains("package.json"))
        #expect(paths.contains("src/server.ts"))
        #expect(paths.contains("tests/server.test.ts"))
        #expect(paths.contains(".env.example"))

        // Priority ordering: doc (tier 0) -> manifest (tier 1) -> source (tier 2) -> test (tier 3)
        let readmeIdx = try #require(paths.firstIndex(of: "README.md"))
        let pkgIdx = try #require(paths.firstIndex(of: "package.json"))
        let srcIdx = try #require(paths.firstIndex(of: "src/server.ts"))
        let testIdx = try #require(paths.firstIndex(of: "tests/server.test.ts"))
        #expect(readmeIdx < pkgIdx && pkgIdx < srcIdx && srcIdx < testIdx)

        // Exclusions
        let allText = project.files.map(\.text).joined(separator: "\n")
        #expect(!allText.contains("super-secret-value"))
        #expect(!allText.contains("top-secret"))
        #expect(!allText.contains("secret-token"))
        #expect(!paths.contains(".env"))
        #expect(!paths.contains(".env.local"))
        #expect(!paths.contains("secrets.json"))
        #expect(!paths.contains("keys/private.pem"))
        #expect(!paths.contains("keys/cert.key"))
        #expect(!paths.contains("id_rsa"))
        #expect(!paths.contains("package-lock.json"))
        #expect(!paths.contains("debug.log"))
        #expect(!paths.contains("src/scratch.tmp"))
        #expect(!paths.contains("src/generated/out.ts"))
        #expect(!paths.contains("coverage-custom/report.txt"))
        #expect(!paths.contains("bin/blob.txt"))
        #expect(!paths.contains("src/link.txt"))
        #expect(!paths.contains { $0.contains("node_modules") || $0.contains(".git") || $0.contains(".build") })

        #expect(project.tree.contains("src/server.ts"))
        #expect(project.overview.contains("### File structure"))
        #expect(project.overview.contains("### Documentation"))
        #expect(project.overview.contains("### Manifests & config"))
    }

    @Test func scannerRespectsFileAndSizeCapsAndRejectsInvalidFolders() throws {
        let root = try makeTempProject("capped")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        try write(root, "a.swift", String(repeating: "x", count: 500))
        try write(root, "b.swift", String(repeating: "y", count: 500))
        try write(root, "c.swift", String(repeating: "z", count: 500))

        var limits = ProjectImporter.Limits()
        limits.maxCharsPerFile = 120
        limits.maxStoredFiles = 2
        limits.maxTotalChars = 200

        let project = try ProjectImporter.scan(url: root, limits: limits)
        #expect(project.files.count == 2)
        #expect(project.files[0].truncated)
        #expect(project.files[0].text.count == 120)
        #expect(project.files[1].text.count <= 80)
        #expect(project.totalChars <= 200)
        #expect(project.tree.contains("c.swift"))

        let fileURL = root.appendingPathComponent("a.swift")
        #expect(throws: ProjectImportError.notDirectory("a.swift")) {
            try ProjectImporter.scan(url: fileURL)
        }

        let emptyDir = try makeTempProject("empty-bin")
        defer { try? FileManager.default.removeItem(at: emptyDir.deletingLastPathComponent()) }
        try writeBytes(emptyDir, "bin.dat", [0x00, 0x01, 0x02])
        #expect(throws: ProjectImportError.empty("empty-bin")) {
            try ProjectImporter.scan(url: emptyDir)
        }
    }

    @Test func retrieverMatchesCodeIdentifiersAndSpokenWords() {
        let project = ProjectContext(
            name: "iView",
            rootPath: "/tmp/iView",
            tree: "Sources/QuestionDetector.swift\nSources/AudioCheck.swift",
            overview: "### File structure\nSources/QuestionDetector.swift",
            files: [
                ProjectFile(path: "Sources/QuestionDetector.swift", text: "struct QuestionDetector { func prefilter(_ text: String) -> SkipReason? { nil } }"),
                ProjectFile(path: "Sources/AudioCheck.swift", text: "struct AudioCheck { func probeMic() {} }"),
            ],
            totalFilesScanned: 2,
            skippedFiles: 0
        )
        let retriever = Retriever(profile: nil, projects: [project])

        let identifierHits = retriever.search("How does QuestionDetector prefilter work?", k: 4)
        #expect(identifierHits.first?.source.contains("QuestionDetector.swift") == true)

        let spokenHits = retriever.search("Walk me through the question detector", k: 4)
        #expect(spokenHits.contains { $0.source.contains("QuestionDetector.swift") })

        // Existing token & overlap behavior stays intact.
        #expect(Retriever.tokens("Go and C#") == ["go", "c#"])
        #expect(Retriever.overlap("Where are you based?", "Where are you calling from?") > 0.3)
    }

    @Test func answerPromptIncludesProjectContextOnlyWhenAttached() {
        let base = AnswerPrompt(profile: nil, settings: AppSettings(), ledger: [], conversation: "", retriever: Retriever(profile: nil))
        #expect(!base.system().contains("ATTACHED PROJECT"))

        let project = ProjectContext(
            name: "payments-api",
            rootPath: "/tmp/payments-api",
            tree: "README.md\nsrc/ledger.go",
            overview: "### File structure\nREADME.md\nsrc/ledger.go",
            files: [ProjectFile(path: "src/ledger.go", text: "func PostEntry() {}")],
            totalFilesScanned: 2,
            skippedFiles: 0
        )
        let withProject = AnswerPrompt(
            profile: nil,
            settings: AppSettings(),
            ledger: [],
            conversation: "",
            retriever: Retriever(profile: nil, projects: [project]),
            projects: [project]
        )
        let sys = withProject.system()
        #expect(sys.contains("ATTACHED PROJECT CONTEXT"))
        #expect(sys.contains("## ATTACHED PROJECT: payments-api (1 files indexed)"))
        #expect(sys.contains("src/ledger.go"))

        let usr = withProject.user(question: "How does PostEntry work?", mode: .resumeDeepDive, isFollowUp: false)
        #expect(usr.contains("MOST RELEVANT EXCERPTS"))
        #expect(usr.contains("Project payments-api: src/ledger.go"))

        #expect(PromptRegistry.entry("copilot.projectContext") != nil)
        #expect(PromptRegistry.entry("copilot.projectWalkthrough") != nil)
    }

    @Test func blocksSensitiveSecretsAndResolvesSymlinkedRoot() throws {
        for sensitive in [
            "terraform.tfvars", "secrets.yaml", "credentials.yml", "kubeconfig.yaml",
            "client_secret_123.json", "firebase-adminsdk-abc.json",
            "GoogleService-Info.plist", "google-services.json",
            "local.settings.json", "appsettings.Production.json", "appsettings.Development.json",
        ] {
            #expect(ProjectImporter.isSensitiveFile(name: sensitive), "Expected \(sensitive) to be flagged sensitive")
        }
        #expect(!ProjectImporter.isSensitiveFile(name: "README.md"))
        #expect(!ProjectImporter.isSensitiveFile(name: "package.json"))

        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("iview-proj-sym-\(UUID().uuidString)")
        let realRoot = parent.appendingPathComponent("real")
        let linkRoot = parent.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: realRoot.appendingPathComponent("src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        try "Demo service".write(to: realRoot.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "Agent instructions".write(to: realRoot.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try #"{"name":"demo"}"#.write(to: realRoot.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "let ok = 1".write(to: realRoot.appendingPathComponent("src/app.swift"), atomically: true, encoding: .utf8)
        try "secret = 1".write(to: realRoot.appendingPathComponent("terraform.tfvars"), atomically: true, encoding: .utf8)
        try "api_key: xyz".write(to: realRoot.appendingPathComponent("secrets.yaml"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: linkRoot, withDestinationURL: realRoot)

        let project = try ProjectImporter.scan(url: linkRoot)
        #expect(project.rootPath == linkRoot.standardizedFileURL.path)
        let paths = project.files.map(\.path)
        #expect(paths.contains("README.md"))
        #expect(paths.contains("src/app.swift"))
        #expect(!paths.contains("terraform.tfvars"))
        #expect(!paths.contains("secrets.yaml"))
        if let readmeIdx = paths.firstIndex(of: "README.md"), let agentsIdx = paths.firstIndex(of: "AGENTS.md") {
            #expect(readmeIdx < agentsIdx)
        }
    }
}

extension DataFolderTests {
    @MainActor
    @Suite struct ProjectContextFlowTests {
        private func makeDir() throws -> URL {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("iview-flow-proj-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("demo-app", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try "# Demo App\nEvent-sourced checkout service.".write(
                to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8
            )
            try "struct CheckoutEngine { func authorize() {} }".write(
                to: root.appendingPathComponent("CheckoutEngine.swift"), atomically: true, encoding: .utf8
            )
            return root
        }

        @Test func addReloadRemovePersistAndResetProjects() async throws {
            useFreshDataDir()
            let folder = try makeDir()
            defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

            let app = AppState()
            app.llmOverride = FakeLLM(delay: .milliseconds(1))
            app.transcriber.audioEnabled = false

            await app.addProject(from: folder)
            #expect(app.projects.count == 1)
            let projectID = try #require(app.projects.first?.id)
            #expect(app.projects.first?.name == "demo-app")
            #expect(ProjectContext.loadSaved().count == 1)

            // Re-adding the same folder refreshes in place rather than duplicating.
            try "struct CheckoutEngine { func authorize() {} func capture() {} }".write(
                to: folder.appendingPathComponent("CheckoutEngine.swift"), atomically: true, encoding: .utf8
            )
            await app.addProject(from: folder)
            #expect(app.projects.count == 1)
            #expect(app.projects.first?.id == projectID)
            #expect(app.projects.first?.files.contains { $0.text.contains("capture()") } == true)

            // Persistence across a fresh AppState
            let reloadedApp = AppState()
            #expect(reloadedApp.projects.count == 1)
            #expect(reloadedApp.projects.first?.id == projectID)

            // Removal & reset
            app.removeProject(projectID)
            #expect(app.projects.isEmpty)
            #expect(ProjectContext.loadSaved().isEmpty)

            await app.addProject(from: folder)
            #expect(app.projects.count == 1)
            app.dataWasReset()
            #expect(app.projects.isEmpty)
        }

        @Test func walkthroughAndMidSessionProjectAdditionTraceAndReplayAccurately() async throws {
            useFreshDataDir()
            let folder = try makeDir()
            defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

            let capturedSystems = LockedBox<[String]>([])
            let app = AppState()
            app.llmOverride = FakeLLM(delay: .milliseconds(1), responder: { _, req in
                if req.maxTokens >= 4_000 {
                    capturedSystems.withLock { $0.append(req.system) }
                }
                return "Here is how ⟪CheckoutEngine⟫ works."
            })
            app.transcriber.audioEnabled = false

            app.startSession()
            try await waitUntil { app.transcriber.running }
            let sessionID = try #require(app.currentSessionID)

            // Answer 1: before attaching a project
            app.copilot.ask("Tell me about your background.")
            try await waitUntil { app.copilot.answers.first?.status == .done }

            // Attach project mid-session and trigger a walkthrough
            await app.addProject(from: folder)
            let project = try #require(app.projects.first)
            app.walkThroughProject(project)
            try await waitUntil { app.copilot.answers.count == 2 && app.copilot.answers[1].status == .done }

            app.stopSession()
            try await waitUntil { app.currentSessionID == nil }

            let systems = capturedSystems.withLock { $0 }
            #expect(systems.count >= 2)
            #expect(!systems[0].contains("ATTACHED PROJECT: demo-app"))
            #expect(systems[1].contains("ATTACHED PROJECT: demo-app"))

            let timeline = TraceTimeline.load(sessionID)
            #expect(timeline.events.contains { $0.type == TraceType.contextProject })
            #expect(timeline.events.contains { $0.type == TraceType.uiAction && $0["action"]?.string == "projectWalkthrough" })

            let record = try #require(app.sessions.session(sessionID))
            let recorded = RecordedSession.load(record)
            let cases = Replayer.answerCases(recorded, flaggedOnly: false)
            #expect(cases.count == 2)
            #expect(cases[0].prompt.projects.isEmpty)
            #expect(cases[1].prompt.projects.map(\.name) == ["demo-app"])
            #expect(!cases[0].system.contains("ATTACHED PROJECT: demo-app"))
            #expect(cases[1].system.contains("ATTACHED PROJECT: demo-app"))
            #expect(cases[1].plan.user.contains("**Problem & goal**"))
            #expect(cases[1].plan.instant == nil)
        }

        @Test func externalProjectFileChangesReloadIntoAppState() async throws {
            useFreshDataDir()
            let folder = try makeDir()
            defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

            let app = AppState()
            app.llmOverride = FakeLLM(delay: .zero)
            app.transcriber.audioEnabled = false
            app.startWatchingData()

            // Simulate another process (such as the MCP server) writing projects.json directly.
            let scanned = try ProjectImporter.scan(url: folder)
            let data = try Store.encoder.encode([scanned])
            try data.write(to: ProjectContext.fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: ProjectContext.fileURL.path)

            app.reloadExternalChanges()
            #expect(app.projects.count == 1)
            #expect(app.projects.first?.id == scanned.id)
            #expect(app.projects.first?.name == "demo-app")

            // Simulate external deletion of projects.json.
            try FileManager.default.removeItem(at: ProjectContext.fileURL)
            app.reloadExternalChanges()
            #expect(app.projects.isEmpty)
        }
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.withLock { body(&value) }
    }
}
