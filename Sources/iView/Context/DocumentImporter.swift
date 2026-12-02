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
    static let allowedTypes: [UTType] = [.pdf, .rtf, .rtfd, .plainText, .html,
                                         UTType(filenameExtension: "docx")!, UTType(filenameExtension: "doc")!,
                                         UTType(filenameExtension: "md") ?? .plainText, UTType(filenameExtension: "odt") ?? .data]

    static func text(from url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent
        var text: String?
        switch ext {
        case "pdf":
            text = PDFText.text(from: url)
        case "txt", "md", "markdown", "text":
            text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
        case "docx":
            // Our own reader keeps headers, footers and text boxes; the system importer is the fallback.
            text = DocxReader.text(from: url)
                ?? (try? NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                            documentAttributes: nil).string)
        default:
            var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]
            switch ext {
            case "docx": options[.documentType] = NSAttributedString.DocumentType.officeOpenXML
            case "doc": options[.documentType] = NSAttributedString.DocumentType.docFormat
            case "odt": options[.documentType] = NSAttributedString.DocumentType.openDocument
            case "rtf": options[.documentType] = NSAttributedString.DocumentType.rtf
            case "rtfd": options[.documentType] = NSAttributedString.DocumentType.rtfd
            case "html", "htm": options[.documentType] = NSAttributedString.DocumentType.html
            default: break
            }
            text = try? NSAttributedString(url: url, options: options, documentAttributes: nil).string
        }
        guard let text else { throw ImportError.unreadable(name) }
        let cleaned = clean(text)
        guard !cleaned.isEmpty else { throw ImportError.empty(name) }
        return cleaned
    }

    /// Fetches a job posting page and extracts its readable text.
    static func text(fromWeb urlString: String) async throws -> String {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true else {
            throw ImportError.unreadable(urlString)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LLMError.http(http.statusCode, "The page refused the request. Copy and paste the job description instead.")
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
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'",
                        "&rsquo;": "’", "&lsquo;": "‘", "&ldquo;": "“", "&rdquo;": "”", "&mdash;": "—", "&ndash;": "–",
                        "&bull;": "•", "&hellip;": "…"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s
    }

    private static func jsonLDDescription(_ html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<script[^>]*application/ld\\+json[^>]*>(.*?)</script>") else { return nil }
        let ns = html as NSString
        for m in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let json = ns.substring(with: m.range(at: 1))
            guard let data = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) else { continue }
            let candidates = (obj as? [[String: Any]]) ?? [(obj as? [String: Any]) ?? [:]]
            for c in candidates where (c["@type"] as? String) == "JobPosting" {
                if let desc = c["description"] as? String {
                    let title = c["title"] as? String ?? ""
                    let org = (c["hiringOrganization"] as? [String: Any])?["name"] as? String ?? ""
                    return "<h1>\(title)\(org.isEmpty ? "" : " — \(org)")</h1>\n" + desc
                }
            }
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

    /// Shows an open panel and returns the chosen file's text and name.
    @MainActor
    static func pickFile() throws -> (name: String, text: String)? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = allowedTypes
        panel.allowsMultipleSelection = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url.lastPathComponent, try text(from: url))
    }
}
