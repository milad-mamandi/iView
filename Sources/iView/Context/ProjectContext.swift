import AppKit
import Foundation

/// One readable text or source file indexed from a local project folder.
struct ProjectFile: Codable, Hashable, Sendable {
    var path: String
    var text: String
    var truncated: Bool = false

    private enum CodingKeys: String, CodingKey { case path, text, truncated }

    init(path: String, text: String, truncated: Bool = false) {
        self.path = path
        self.text = text
        self.truncated = truncated
    }
}

extension ProjectFile {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = (try? c.decode(String.self, forKey: .path)) ?? ""
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        truncated = (try? c.decode(Bool.self, forKey: .truncated)) ?? false
    }
}

/// A local codebase snapshot attached as live interview context for project walkthroughs.
struct ProjectContext: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var rootPath: String
    var tree: String
    var overview: String
    var files: [ProjectFile]
    var totalFilesScanned: Int
    var skippedFiles: Int
    var loadedAt = Date()

    private enum CodingKeys: String, CodingKey {
        case id, name, rootPath, tree, overview, files, totalFilesScanned, skippedFiles, loadedAt
    }

    init(
        id: UUID = UUID(),
        name: String,
        rootPath: String,
        tree: String,
        overview: String,
        files: [ProjectFile],
        totalFilesScanned: Int,
        skippedFiles: Int,
        loadedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.rootPath = rootPath
        self.tree = tree
        self.overview = overview
        self.files = files
        self.totalFilesScanned = totalFilesScanned
        self.skippedFiles = skippedFiles
        self.loadedAt = loadedAt
    }

    var totalChars: Int { files.reduce(0) { $0 + $1.text.count } }

    var formattedSize: String {
        let n = totalChars
        return n >= 1_000 ? "\(max(1, (n + 500) / 1_000))k chars" : "\(n) chars"
    }

    var fileSummary: String {
        let noun = files.count == 1 ? "file" : "files"
        return totalFilesScanned > files.count
            ? "\(files.count) of \(totalFilesScanned) \(noun)"
            : "\(files.count) \(noun)"
    }

    /// Inserts `scanned` or replaces the matching `rootPath` entry in place (preserving its id).
    /// Returns `true` when an existing project was refreshed.
    @discardableResult
    static func upsert(_ scanned: inout ProjectContext, into projects: inout [ProjectContext]) -> Bool {
        if let idx = projects.firstIndex(where: { $0.rootPath == scanned.rootPath }) {
            scanned.id = projects[idx].id
            projects[idx] = scanned
            return true
        }
        projects.append(scanned)
        return false
    }

    static func json(_ projects: [ProjectContext]) -> String? {
        (try? Store.encoder.encode(projects)).map { String(decoding: $0, as: UTF8.self) }
    }

    static var fileURL: URL { Store.root.appendingPathComponent("projects.json") }

    static func loadSaved() -> [ProjectContext] {
        guard let loaded = Store.load([Lossy<ProjectContext>].self, from: fileURL) else { return [] }
        return loaded.compactMap(\.value).filter { !$0.name.isEmpty || !$0.files.isEmpty }
    }

    static func save(_ projects: [ProjectContext]) {
        if projects.isEmpty {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                Store.delete(fileURL)
            }
            return
        }
        Store.save(projects, to: fileURL)
    }
}

extension ProjectContext {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Project"
        rootPath = (try? c.decode(String.self, forKey: .rootPath)) ?? ""
        tree = (try? c.decode(String.self, forKey: .tree)) ?? ""
        overview = (try? c.decode(String.self, forKey: .overview)) ?? ""
        files = (try? c.decode([Lossy<ProjectFile>].self, forKey: .files))?.compactMap(\.value) ?? []
        totalFilesScanned = (try? c.decode(Int.self, forKey: .totalFilesScanned)) ?? files.count
        skippedFiles = (try? c.decode(Int.self, forKey: .skippedFiles)) ?? 0
        loadedAt = (try? c.decode(Date.self, forKey: .loadedAt)) ?? Date()
    }
}

enum ProjectImportError: LocalizedError, Equatable {
    case notDirectory(String)
    case unreadable(String)
    case empty(String)

    var errorDescription: String? {
        switch self {
        case .notDirectory(let name): "“\(name)” is not a folder."
        case .unreadable(let name): "Couldn't read folder “\(name)”."
        case .empty(let name): "No readable source or documentation files were found in “\(name)”."
        }
    }
}

/// Scans a local project directory into a bounded `ProjectContext`, skipping build artifacts,
/// binaries, lockfiles, and secrets.
enum ProjectImporter {
    struct Limits: Sendable {
        var maxDirectoryEntries = 5_000
        var maxTreeLines = 180
        var maxTreeChars = 3_500
        var maxFileBytes = 256_000
        var maxCharsPerFile = 16_000
        var maxStoredFiles = 200
        var maxTotalChars = 500_000
        var maxOverviewChars = 6_000

        static let defaultLimits = Limits()
    }

    private static let ignoredDirectories: Set<String> = [
        ".git", ".hg", ".svn", ".idea", ".vscode", ".vs",
        "node_modules", "bower_components", ".pnpm-store", ".yarn",
        ".next", ".nuxt", ".svelte-kit", ".astro", ".turbo", ".parcel-cache", ".cache",
        ".build", "build", "dist", "out", "target", "deriveddata", "pods", "carthage",
        ".swiftpm", "xcuserdata", "__pycache__", ".venv", "venv", "env", ".tox",
        ".mypy_cache", ".pytest_cache", ".ruff_cache", "site-packages", "eggs", ".eggs",
        "vendor", "coverage", ".nyc_output", ".gradle", ".terraform", ".serverless",
        "bin", "obj", "tmp", "logs",
    ]

    private static let ignoredDirectorySuffixes: [String] = [
        ".xcodeproj", ".xcworkspace", ".framework", ".xcframework", ".app", ".bundle", ".dsym",
    ]

    private static let sensitiveExactNames: Set<String> = [
        "secrets.json", "credentials.json",
        "googleservice-info.plist", "google-services.json",
        "local.settings.json", "appsettings.production.json", "appsettings.development.json",
        "id_rsa", "id_ed25519", "id_dsa", "id_ecdsa",
        ".npmrc", ".pypirc", ".netrc", ".htpasswd", ".ds_store",
    ]

    private static let sensitiveExtensions: Set<String> = [
        "pem", "key", "p12", "pfx", "jks", "keystore", "crt", "cer", "der",
        "mobileprovision", "provisionprofile", "secrets", "secret",
    ]

    private static let lockfileNames: Set<String> = [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "cargo.lock",
        "podfile.lock", "package.resolved", "composer.lock", "gemfile.lock",
        "poetry.lock", "uv.lock", "go.sum", "flake.lock",
    ]

    private static let minifiedSuffixes: [String] = [
        ".min.js", ".min.css", ".bundle.js", ".map",
    ]

    private static let allowedExtensions: Set<String> = [
        "md", "markdown", "txt", "rst", "adoc",
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs",
        "py", "pyi", "go", "rs", "java", "kt", "kts", "scala",
        "c", "h", "cc", "cpp", "cxx", "hpp", "cs", "rb", "php",
        "ex", "exs", "erl", "hs", "ml", "mli", "clj", "cljs",
        "dart", "lua", "r", "m", "mm", "zig", "nim", "v", "sol",
        "sh", "bash", "zsh", "fish", "ps1", "sql", "graphql", "gql",
        "proto", "thrift", "prisma", "vue", "svelte", "astro",
        "html", "htm", "css", "scss", "sass", "less",
        "json", "yaml", "yml", "toml", "xml", "plist", "ini", "cfg", "conf",
        "tf", "hcl", "cmake", "gradle", "sbt", "nix",
        "dockerfile", "mk", "podspec", "xcconfig", "entitlements",
    ]

    private static let allowedExtensionlessNames: Set<String> = [
        "readme", "makefile", "dockerfile", "procfile", "justfile",
        "gemfile", "rakefile", "brewfile", "caddyfile", "vagrantfile",
        "changelog", "architecture", "design", "contributing",
    ]

    private static let allowedEnvTemplates: Set<String> = [
        ".env.example", ".env.sample", ".env.template",
    ]

    static func isSensitiveFile(name: String) -> Bool {
        let lower = name.lowercased()
        if allowedEnvTemplates.contains(lower) {
            return false
        }
        if lower == ".env" || lower.hasPrefix(".env.") {
            return true
        }
        if sensitiveExactNames.contains(lower) {
            return true
        }
        if lower.hasPrefix("secrets.") || lower.hasPrefix("credentials.") || lower.hasPrefix("kubeconfig") {
            return !(lower.hasSuffix(".example") || lower.hasSuffix(".sample") || lower.hasSuffix(".template"))
        }
        if lower.hasSuffix(".tfvars")
            || (lower.hasPrefix("client_secret") && lower.hasSuffix(".json"))
            || (lower.hasPrefix("firebase-adminsdk") && lower.hasSuffix(".json")) {
            return true
        }
        if (lower.contains("service-account") || lower.contains("service_account")) && lower.hasSuffix(".json") {
            return true
        }
        let ext = (lower as NSString).pathExtension
        return sensitiveExtensions.contains(ext)
    }

    private static func isIgnoredDirectory(_ name: String) -> Bool {
        let lower = name.lowercased()
        if ignoredDirectories.contains(lower) { return true }
        return ignoredDirectorySuffixes.contains { lower.hasSuffix($0) }
    }

    private static func isLockOrMinified(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lockfileNames.contains(lower) { return true }
        return minifiedSuffixes.contains { lower.hasSuffix($0) }
    }

    private static func isAllowedFileName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if allowedEnvTemplates.contains(lower) { return true }
        if isSensitiveFile(name: lower) || isLockOrMinified(lower) { return false }
        let ext = (lower as NSString).pathExtension
        if ext.isEmpty {
            return allowedExtensionlessNames.contains(lower)
        }
        return allowedExtensions.contains(ext)
    }

    private struct GitIgnoreRule {
        let raw: String
        let directoryOnly: Bool
        let anchored: Bool
        let hasSlash: Bool
    }

    private static func loadGitIgnore(root: URL) -> [GitIgnoreRule] {
        let url = root.appendingPathComponent(".gitignore")
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return content.components(separatedBy: .newlines).compactMap { line in
            var s = line.trimmingCharacters(in: .whitespaces)
            if s.isEmpty || s.hasPrefix("#") || s.hasPrefix("!") { return nil }
            let directoryOnly = s.hasSuffix("/")
            if directoryOnly { s.removeLast() }
            let anchored = s.hasPrefix("/")
            if anchored { s.removeFirst() }
            s = s.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty else { return nil }
            return GitIgnoreRule(raw: s, directoryOnly: directoryOnly, anchored: anchored, hasSlash: s.contains("/"))
        }
    }

    private static func matchesGitIgnore(relativePath: String, name: String, isDirectory: Bool, rules: [GitIgnoreRule]) -> Bool {
        for rule in rules {
            if rule.directoryOnly && !isDirectory { continue }
            if rule.anchored || rule.hasSlash {
                if matchPattern(rule.raw, against: relativePath) { return true }
            } else {
                if matchPattern(rule.raw, against: name) { return true }
                // Also match any path segment for unanchored patterns like `build` or `*.log`.
                if relativePath.split(separator: "/").contains(where: { matchPattern(rule.raw, against: String($0)) }) {
                    return true
                }
            }
        }
        return false
    }

    private static func matchPattern(_ pattern: String, against value: String) -> Bool {
        if pattern == value { return true }
        var normalized = pattern
        var regex = "^"
        if normalized.hasPrefix("**/") {
            regex += "(?:.*/)?"
            normalized = String(normalized.dropFirst(3))
        }
        var i = normalized.startIndex
        while i < normalized.endIndex {
            let ch = normalized[i]
            let next = normalized.index(after: i)
            if ch == "*" {
                if next < normalized.endIndex && normalized[next] == "*" {
                    regex += ".*"
                    i = normalized.index(after: next)
                    continue
                }
                regex += "[^/]*"
            } else if ch == "?" {
                regex += "[^/]"
            } else {
                regex += NSRegularExpression.escapedPattern(for: String(ch))
            }
            i = next
        }
        regex += "$"
        return value.range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private struct Candidate {
        let relativePath: String
        let url: URL
        let tier: Int
        let depth: Int
    }

    private static func priorityTier(relativePath: String) -> Int {
        let lower = relativePath.lowercased()
        let name = (lower as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension

        // Tier 0: README / architecture / design / docs markdown
        let isTopDoc = name.hasPrefix("readme")
            || name.hasPrefix("architecture")
            || name.hasPrefix("design")
            || name.hasPrefix("contributing")
            || ((ext == "md" || ext == "markdown" || ext == "txt") && lower.hasPrefix("docs/"))
        if isTopDoc { return 0 }

        // Tier 1: manifests & infra
        let manifestExact: Set<String> = [
            "package.json", "package.swift", "cargo.toml", "pyproject.toml", "requirements.txt",
            "go.mod", "pom.xml", "gemfile", "composer.json", "makefile", "tsconfig.json",
            "schema.prisma", "justfile",
        ]
        if manifestExact.contains(name)
            || name.hasPrefix("build.gradle")
            || name.hasPrefix("dockerfile")
            || name.hasPrefix("docker-compose")
            || name.hasPrefix("openapi.")
            || name.hasPrefix("swagger.") {
            return 1
        }

        // Tier 3: tests and non-source extras
        let isTest = lower.hasPrefix("test/") || lower.hasPrefix("tests/")
            || lower.contains("/test/") || lower.contains("/tests/") || lower.contains("/__tests__/")
            || name.contains("test.") || name.contains("tests.") || name.contains(".spec.") || name.contains("_test.")
        if isTest { return 3 }

        // Tier 2: primary source & config files
        return 2
    }

    static func scan(url: URL, limits: Limits = .defaultLimits) throws -> ProjectContext {
        let standardized = url.standardizedFileURL
        let resolvedRoot = url.resolvingSymlinksInPath().standardizedFileURL
        let folderName = standardized.lastPathComponent.isEmpty ? standardized.path : standardized.lastPathComponent
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedRoot.path, isDirectory: &isDir) else {
            throw ProjectImportError.unreadable(folderName)
        }
        guard isDir.boolValue else {
            throw ProjectImportError.notDirectory(folderName)
        }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            throw ProjectImportError.unreadable(folderName)
        }

        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        let gitIgnoreRules = loadGitIgnore(root: resolvedRoot)

        var entriesSeen = 0
        var totalFilesScanned = 0
        var skippedFiles = 0
        var candidates: [Candidate] = []

        for case let itemURL as URL in enumerator {
            entriesSeen += 1
            if entriesSeen > limits.maxDirectoryEntries { break }

            let vals = try? itemURL.resourceValues(forKeys: Set(keys))
            if vals?.isSymbolicLink == true {
                if vals?.isDirectory == true { enumerator.skipDescendants() }
                skippedFiles += 1
                continue
            }

            let rawPath = itemURL.standardizedFileURL.path
            let itemPath = rawPath.hasPrefix(rootPrefix) ? rawPath : itemURL.resolvingSymlinksInPath().standardizedFileURL.path
            let relativePath = itemPath.hasPrefix(rootPrefix)
                ? String(itemPath.dropFirst(rootPrefix.count))
                : itemURL.lastPathComponent
            let name = itemURL.lastPathComponent

            if vals?.isDirectory == true {
                if isIgnoredDirectory(name)
                    || matchesGitIgnore(relativePath: relativePath, name: name, isDirectory: true, rules: gitIgnoreRules) {
                    enumerator.skipDescendants()
                }
                continue
            }

            guard vals?.isRegularFile == true else { continue }
            totalFilesScanned += 1

            if matchesGitIgnore(relativePath: relativePath, name: name, isDirectory: false, rules: gitIgnoreRules)
                || !isAllowedFileName(name) {
                skippedFiles += 1
                continue
            }

            if let fileSize = vals?.fileSize, fileSize > limits.maxFileBytes {
                skippedFiles += 1
                continue
            }

            let depth = relativePath.split(separator: "/").count
            candidates.append(Candidate(
                relativePath: relativePath,
                url: itemURL,
                tier: priorityTier(relativePath: relativePath),
                depth: depth
            ))
        }

        // Order candidates deterministically by priority tier, shallowest depth first, then path.
        let ordered = candidates.sorted {
            if $0.tier != $1.tier { return $0.tier < $1.tier }
            if $0.depth != $1.depth { return $0.depth < $1.depth }
            return $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }

        var readablePaths: [String] = []
        var indexedFiles: [ProjectFile] = []
        var usedChars = 0

        for candidate in ordered {
            guard let data = try? Data(contentsOf: candidate.url, options: [.mappedIfSafe]) else {
                skippedFiles += 1
                continue
            }
            if data.count > limits.maxFileBytes || data.prefix(4_096).contains(0) {
                skippedFiles += 1
                continue
            }
            guard let rawText = String(data: data, encoding: .utf8) else {
                skippedFiles += 1
                continue
            }
            let normalized = rawText
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else {
                skippedFiles += 1
                continue
            }

            readablePaths.append(candidate.relativePath)

            if indexedFiles.count < limits.maxStoredFiles && usedChars < limits.maxTotalChars {
                let remainingTotal = limits.maxTotalChars - usedChars
                let cap = min(limits.maxCharsPerFile, remainingTotal)
                let wasTruncated = normalized.count > cap
                let slice = wasTruncated ? String(normalized.prefix(cap)) : normalized
                indexedFiles.append(ProjectFile(path: candidate.relativePath, text: slice, truncated: wasTruncated))
                usedChars += slice.count
            }
        }

        guard !indexedFiles.isEmpty else {
            throw ProjectImportError.empty(folderName)
        }

        let tree = buildTree(from: readablePaths, maxLines: limits.maxTreeLines, maxChars: limits.maxTreeChars)
        let overview = buildOverview(tree: tree, files: indexedFiles, maxChars: limits.maxOverviewChars)

        return ProjectContext(
            name: folderName,
            rootPath: standardized.path,
            tree: tree,
            overview: overview,
            files: indexedFiles,
            totalFilesScanned: totalFilesScanned,
            skippedFiles: skippedFiles
        )
    }

    static func scanAsync(url: URL, limits: Limits = .defaultLimits) async throws -> ProjectContext {
        let task = Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try scan(url: url, limits: limits)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    @MainActor
    static func pickFolder() async -> URL? {
        let panel = NSOpenPanel()
        applyStealth(panel)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Project"
        panel.message = "Choose a local project folder for interview context. Secrets (.env, keys) and build folders are skipped."
        NSApp.activate()
        let response = await panel.begin()
        return response == .OK ? panel.url : nil
    }

    private static func buildTree(from paths: [String], maxLines: Int, maxChars: Int) -> String {
        let sorted = paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var lines: [String] = []
        var chars = 0
        for (idx, path) in sorted.enumerated() {
            if lines.count >= maxLines || chars + path.count + 1 > maxChars {
                let remaining = sorted.count - idx
                lines.append("... (+\(remaining) more files)")
                break
            }
            lines.append(path)
            chars += path.count + 1
        }
        return lines.joined(separator: "\n")
    }

    private static func buildOverview(tree: String, files: [ProjectFile], maxChars: Int) -> String {
        var sections: [String] = []
        if !tree.isEmpty {
            sections.append("### File structure\n" + String(tree.prefix(2_500)))
        }
        appendOverviewSection("Documentation", files: files.filter { priorityTier(relativePath: $0.path) == 0 }, cap: 2_500, into: &sections)
        appendOverviewSection("Manifests & config", files: Array(files.filter { priorityTier(relativePath: $0.path) == 1 }.prefix(2)), cap: 1_000, into: &sections)
        let joined = sections.joined(separator: "\n\n")
        return String(joined.prefix(maxChars))
    }

    private static func appendOverviewSection(_ title: String, files: [ProjectFile], cap: Int, into sections: inout [String]) {
        guard !files.isEmpty else { return }
        var body = ""
        for f in files {
            guard body.count < cap else { break }
            let entry = "[\(f.path)]\n\(f.text)\n"
            body += String(entry.prefix(cap - body.count))
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            sections.append("### \(title)\n" + trimmed)
        }
    }
}
