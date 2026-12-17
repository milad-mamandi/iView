import AppKit
import PDFKit
import UniformTypeIdentifiers

enum ImportError: LocalizedError {
    case unreadable(String)
    case empty(String)
    var errorDescription: String? {
        switch self {
        case .unreadable(let n): "Couldn't read \(n). Try PDF, DOCX, RTF, TXT or Markdown, or paste the text."
        case .empty(let n): "\(n) has no extractable text (it may be a scanned image). Paste the text instead."
        }
    }
}

/// Turns resumes, job descriptions and notes into plain text. Only the text is kept.
enum DocumentImporter {
    static let allowedTypes: [UTType] = [.pdf, .rtf, .rtfd, .plainText, .html]
        + [UTType(filenameExtension: "docx"), UTType(filenameExtension: "doc")].compactMap { $0 }
        + [UTType(filenameExtension: "md") ?? .plainText, UTType(filenameExtension: "odt") ?? .data]

    private static let webSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static func text(from url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent
        var text: String?
        switch ext {
        case "pdf":
            text = PDFText.text(from: url)
        case "txt", "md", "markdown", "text":
            text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
        case "html", "htm":
            if let raw = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) {
                text = htmlToText(raw)
            }
        case "docx":
            // Our own reader keeps headers, footers and text boxes; never fall back to system importer on size-cap errors.
            do {
                text = try DocxReader.extract(from: url)
            } catch {
                throw ImportError.unreadable(name)
            }
            if text == nil {
                text = try? NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                                documentAttributes: nil).string
            }
        default:
            text = try? NSAttributedString(url: url, options: attributedOptions(for: ext), documentAttributes: nil).string
        }
        guard let text else { throw ImportError.unreadable(name) }
        let cleaned = clean(text)
        guard !cleaned.isEmpty else { throw ImportError.empty(name) }
        return cleaned
    }

    private static func attributedOptions(for ext: String) -> [NSAttributedString.DocumentReadingOptionKey: Any] {
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]
        switch ext {
        case "doc": options[.documentType] = NSAttributedString.DocumentType.docFormat
        case "odt": options[.documentType] = NSAttributedString.DocumentType.openDocument
        case "rtf": options[.documentType] = NSAttributedString.DocumentType.rtf
        case "rtfd": options[.documentType] = NSAttributedString.DocumentType.rtfd
        case "docx": options[.documentType] = NSAttributedString.DocumentType.officeOpenXML
        default: break
        }
        return options
    }

    /// Fetches a job posting page and extracts its readable text.
    static func text(fromWeb urlString: String) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw ImportError.unreadable(urlString)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await webSession.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LLMError.http(http.statusCode, "The page refused the request. Copy and paste the job description instead.")
        }
        let maxBytes = 5_000_000
        if response.expectedContentLength > Int64(maxBytes) {
            throw ImportError.unreadable(host)
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(min(maxBytes, Int(response.expectedContentLength)))
        }
        for try await byte in bytes {
            if data.count >= maxBytes { throw ImportError.unreadable(host) }
            data.append(byte)
        }
        let html = String(decoding: data, as: UTF8.self)
        let text = clean(htmlToText(html))
        guard text.count > 200 else { throw ImportError.empty(url.host() ?? "That page") }
        return text
    }

    static func htmlToText(_ html: String) -> String {
        var s = html
        // Job boards often embed the posting as JSON-LD; prefer its description when present.
        if let ld = jsonLDDescription(html) { s = ld }
        let patterns: [(String, String)] = [
            ("(?is)<(script|style|noscript|svg|nav|footer|header)[^>]*>.*?</\\1>", " "),
            ("(?i)<br\\s*/?>", "\n"),
            ("(?i)</(p|div|li|h[1-6]|tr|section|ul|ol)>", "\n"),
            ("(?i)<li[^>]*>", "• "),
            ("(?s)<[^>]+>", " "),
        ]
        for (p, r) in patterns {
            s = s.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return decodeEntities(s)
    }

    private static func decodeEntities(_ input: String) -> String {
        var s = decodeNumericEntities(input)
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&ldquo;", "“"), ("&rdquo;", "”"), ("&mdash;", "—"), ("&ndash;", "–"),
            ("&bull;", "•"), ("&hellip;", "…"), ("&amp;", "&"),
        ]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s
    }

    private static func decodeNumericEntities(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "&#(x[0-9A-Fa-f]+|[0-9]+);") else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var out = input
        for m in matches.reversed() {
            let token = ns.substring(with: m.range(at: 1))
            let code: UInt32? = token.hasPrefix("x") || token.hasPrefix("X")
                ? UInt32(token.dropFirst(), radix: 16)
                : UInt32(token, radix: 10)
            if let code, let scalar = UnicodeScalar(code), let r = Range(m.range, in: out) {
                out.replaceSubrange(r, with: String(scalar))
            }
        }
        return out
    }

    private static func jsonLDDescription(_ html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<script[^>]*application/ld\\+json[^>]*>(.*?)</script>") else { return nil }
        let ns = html as NSString
        func extractPosting(from obj: Any) -> String? {
            if let list = obj as? [Any] {
                for item in list {
                    if let hit = extractPosting(from: item) { return hit }
                }
                return nil
            }
            guard let c = obj as? [String: Any] else { return nil }
            let isPosting: Bool = {
                if let type = c["@type"] as? String { return type == "JobPosting" }
                if let types = c["@type"] as? [String] { return types.contains("JobPosting") }
                return false
            }()
            if isPosting, let rawDesc = c["description"] as? String {
                let desc = rawDesc.contains("&lt;") ? decodeEntities(rawDesc) : rawDesc
                let title = c["title"] as? String ?? ""
                let org = (c["hiringOrganization"] as? [String: Any])?["name"] as? String ?? ""
                return "<h1>\(title)\(org.isEmpty ? "" : " — \(org)")</h1>\n" + desc
            }
            if let graph = c["@graph"] { return extractPosting(from: graph) }
            return nil
        }
        for m in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let json = ns.substring(with: m.range(at: 1))
            guard let data = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) else { continue }
            if let found = extractPosting(from: obj) { return found }
        }
        return nil
    }

    private static let ligatures: [String: String] = ["\u{FB00}": "ff", "\u{FB01}": "fi", "\u{FB02}": "fl", "\u{FB03}": "ffi",
                                                       "\u{FB04}": "ffl", "\u{FB05}": "st", "\u{FB06}": "st"]

    static func clean(_ text: String) -> String {
        var text = text
        for (lig, letters) in ligatures where text.contains(lig) { text = text.replacingOccurrences(of: lig, with: letters) }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            // Control characters (bar tab and newline) and unmapped glyphs left by PDF fonts.
            .replacingOccurrences(of: "[\\x{0000}-\\x{0008}\\x{000B}\\x{000C}\\x{000E}-\\x{001F}\\x{FFFD}\\x{E000}-\\x{F8FF}]", with: " ",
                                  options: .regularExpression)
            .replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
            // Lines that are only icons or bullets (contact-line icon fonts): "• •", "| |".
            .replacingOccurrences(of: "(?m)^[ \\t•·|▪◦●○■□➤►–—-]+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads a document off the main thread when safe, keeping AppKit's `NSAttributedString` importer on `@MainActor`.
    static func textAsync(from url: URL) async throws -> String {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent
        if ["doc", "odt", "rtf", "rtfd"].contains(ext) {
            return try await MainActor.run {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try text(from: url)
            }
        }
        if ext == "docx" {
            let task = Task.detached(priority: .userInitiated) { () -> String? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    return try DocxReader.extract(from: url)
                } catch {
                    throw ImportError.unreadable(name)
                }
            }
            let extracted = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            if let extracted {
                let cleaned = clean(extracted)
                guard !cleaned.isEmpty else { throw ImportError.empty(name) }
                return cleaned
            }
            return try await MainActor.run {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let raw = try? NSAttributedString(url: url, options: attributedOptions(for: ext),
                                                        documentAttributes: nil).string else {
                    throw ImportError.unreadable(name)
                }
                let cleaned = clean(raw)
                guard !cleaned.isEmpty else { throw ImportError.empty(name) }
                return cleaned
            }
        }
        let task = Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try text(from: url)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Opens a stealth file picker above the overlay without blocking the main thread.
    @MainActor
    static func pickURLs(allowsMultiple: Bool = false) async -> [URL] {
        let panel = NSOpenPanel()
        applyStealth(panel)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.allowedContentTypes = allowedTypes
        panel.allowsMultipleSelection = allowsMultiple
        NSApp.activate()
        let response = await panel.begin()
        return response == .OK ? panel.urls : []
    }

    /// Shows an open panel and returns the chosen URL, or nil if cancelled.
    @MainActor
    static func pickURL() -> URL? {
        let panel = NSOpenPanel()
        applyStealth(panel)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.allowedContentTypes = allowedTypes
        panel.allowsMultipleSelection = false
        NSApp.activate()
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}
