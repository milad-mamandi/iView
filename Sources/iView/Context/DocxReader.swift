import Compression
import Foundation

/// Reads the text of a Word (.docx) file straight from its XML: the body, plus the headers,
/// footers, text boxes and tables that `NSAttributedString`'s importer drops. Resume templates
/// often keep the name and contact line in a header or a text box.
enum DocxReader {
    enum DocxError: Error {
        case tooLarge
    }

    static let maxFileBytes = 50_000_000

    static func text(from url: URL) -> String? {
        (try? extract(from: url)) ?? nil
    }

    static func text(from data: Data) -> String? {
        (try? extract(from: data)) ?? nil
    }

    static func extract(from url: URL) throws -> String? {
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > maxFileBytes {
            throw DocxError.tooLarge
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard data.count <= maxFileBytes else { throw DocxError.tooLarge }
        return try extract(from: data)
    }

    static func extract(from data: Data) throws -> String? {
        guard data.count <= maxFileBytes else { throw DocxError.tooLarge }
        guard let zip = ZipArchive(data) else { return nil }
        let maxEntryBytes = 16_000_000
        let maxTotalBytes = 32_000_000
        var totalBytes = 0
        let body: Data
        switch zip.read("word/document.xml", maxBytes: maxEntryBytes) {
        case .ok(let d): body = d
        case .tooLarge: throw DocxError.tooLarge
        case .missing, .invalid: return nil
        }
        totalBytes += body.count
        func parts(_ prefix: String) throws -> [String] {
            var seen = Set<String>()
            var out: [String] = []
            for name in zip.names.filter({ $0.hasPrefix("word/\(prefix)") && $0.hasSuffix(".xml") }).sorted().prefix(20) {
                let remaining = maxTotalBytes - totalBytes
                guard remaining > 0 else { break }
                switch zip.read(name, maxBytes: min(maxEntryBytes, remaining)) {
                case .ok(let raw):
                    totalBytes += raw.count
                    let text = WordXML.text(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty && seen.insert(text).inserted { out.append(text) } // first-page and default headers often repeat
                case .tooLarge:
                    throw DocxError.tooLarge
                case .missing, .invalid:
                    continue
                }
            }
            return out
        }
        let text = (try parts("header") + [WordXML.text(body)] + parts("footer")).joined(separator: "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
}

/// WordprocessingML → plain text: paragraphs on their own lines, table cells joined with " | ",
/// list items with a bullet, tabs and breaks kept. Skips deleted text, field codes and the
/// fallback copy of each drawing (so text boxes aren't read twice).
private final class WordXML: NSObject, XMLParserDelegate {
    private var out = ""
    private var line = ""
    private var inText = false
    private var skipDepth = 0
    private var listItem = false
    private var paraStack: [(line: String, listItem: Bool)] = []
    private var cells: [[String]] = [] // one entry per open table: the current row's cells
    private var aborted = false

    static func text(_ xml: Data) -> String {
        if let raw = String(data: xml.prefix(8_192), encoding: .utf8),
           raw.range(of: "<!ENTITY", options: .caseInsensitive) != nil {
            return ""
        }
        let reader = WordXML()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.parse()
        guard !reader.aborted else { return "" }
        reader.endLine()
        return reader.out
    }

    private func endLine() {
        let l = line.trimmingCharacters(in: .whitespaces)
        line = ""
        guard !l.isEmpty else { return }
        if !cells.isEmpty { cells[cells.count - 1].append(l) } // inside a cell: kept until the row ends
        else { out += l + "\n" }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        if skipDepth > 0 || ["mc:Fallback", "w:delText", "w:instrText", "w:del"].contains(name) {
            skipDepth += 1
            return
        }
        switch name {
        case "w:t": inText = true
        case "w:tab", "w:ptab": line += "\t"
        case "w:br", "w:cr": endLine()
        case "w:noBreakHyphen", "w:softHyphen": line += "-"
        case "w:numPr": listItem = true
        case "w:p":
            paraStack.append((line, listItem))
            line = ""
            listItem = false
        case "w:tr": cells.append([])
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if skipDepth > 0 { skipDepth -= 1; return }
        switch name {
        case "w:t": inText = false
        case "w:p":
            if listItem, !line.trimmingCharacters(in: .whitespaces).isEmpty { line = "• " + line }
            endLine()
            if let outer = paraStack.popLast() {
                line = outer.line
                listItem = outer.listItem
            } else {
                listItem = false
            }
        case "w:tc":
            endLine()
            if !cells.isEmpty { cells[cells.count - 1].append("\u{1F}") } // cell boundary
        case "w:tr":
            guard let row = cells.popLast() else { break }
            let text = row.split(separator: "\u{1F}").map { $0.joined(separator: " ") }.filter { !$0.isEmpty }
                .joined(separator: " | ")
            if !text.isEmpty { line = text; endLine() }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText, skipDepth == 0 { line += string }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        aborted = true
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        aborted = true
        parser.abortParsing()
    }
}

/// The minimum of the ZIP format a .docx needs: the central directory, stored and deflated entries.
struct ZipArchive {
    private struct Entry { var method: UInt16; var compressed: Int; var size: Int; var offset: Int }
    private let data: Data
    private let entries: [String: Entry]
    var names: [String] { Array(entries.keys) }

    init?(_ data: Data) {
        self.data = data
        let base = data.startIndex
        let total = data.count
        func u8(_ i: Int) -> Int { Int(data[base + i]) }
        func u16(_ i: Int) -> Int { i + 2 <= total ? u8(i) | u8(i + 1) << 8 : 0 }
        func u32(_ i: Int) -> Int { i + 4 <= total ? u16(i) | u16(i + 2) << 16 : 0 }
        // End of central directory: the last 0x06054b50 within 64 KB of the end with matching comment length.
        guard total >= 22 else { return nil }
        var eocd = -1
        for i in stride(from: total - 22, through: max(0, total - 65_557), by: -1) where u32(i) == 0x0605_4b50 {
            if i + 22 + u16(i + 20) == total {
                eocd = i
                break
            }
        }
        guard eocd >= 0 else { return nil }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        var entries: [String: Entry] = [:]
        for _ in 0..<count {
            guard p >= 0, p + 46 <= total, u32(p) == 0x0201_4b50 else { break }
            let nameLength = u16(p + 28), extra = u16(p + 30), comment = u16(p + 32)
            guard p + 46 + nameLength <= total else { break }
            let nameSlice = data[(base + p + 46)..<(base + p + 46 + nameLength)]
            let name = String(decoding: nameSlice, as: UTF8.self)
            entries[name] = Entry(method: UInt16(u16(p + 10)), compressed: u32(p + 20), size: u32(p + 24), offset: u32(p + 42))
            p += 46 + nameLength + extra + comment
        }
        guard !entries.isEmpty else { return nil }
        self.entries = entries
    }

    enum ReadResult { case ok(Data), missing, tooLarge, invalid }

    func file(_ name: String, maxBytes: Int = 16_000_000) -> Data? {
        if case .ok(let data) = read(name, maxBytes: maxBytes) { return data }
        return nil
    }

    func read(_ name: String, maxBytes: Int = 16_000_000) -> ReadResult {
        guard let e = entries[name] else { return .missing }
        let header = e.offset
        guard header >= 0, header + 30 <= data.count else { return .invalid }
        let b = data.startIndex
        func u8(_ i: Int) -> Int { Int(data[b + i]) }
        func u16(_ i: Int) -> Int { u8(i) | u8(i + 1) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard u32(header) == 0x0403_4b50 else { return .invalid }
        let start = header + 30 + u16(header + 26) + u16(header + 28)
        guard start >= header + 30, e.compressed >= 0, start + e.compressed <= data.count else { return .invalid }
        let raw = data[(b + start)..<(b + start + e.compressed)]
        switch e.method {
        case 0:
            guard raw.count <= maxBytes else { return .tooLarge }
            return .ok(Data(raw))
        case 8:
            return Self.inflateResult(Data(raw), expectedSize: e.size, maxBytes: maxBytes)
        default:
            return .invalid
        }
    }

    /// Raw DEFLATE (what ZIP stores) via streaming Compression framework, bounded by `maxBytes`.
    private static func inflateResult(_ src: Data, expectedSize: Int, maxBytes: Int) -> ReadResult {
        guard expectedSize >= 0, expectedSize <= maxBytes else { return .tooLarge }
        if src.isEmpty { return expectedSize == 0 ? .ok(Data()) : .invalid }
        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummy.deallocate() }
        var stream = compression_stream(dst_ptr: dummy, dst_size: 0, src_ptr: dummy, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            return .invalid
        }
        defer { compression_stream_destroy(&stream) }
        var out = Data()
        let chunkSize = 65_536
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        return src.withUnsafeBytes { rawSrc -> ReadResult in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else { return .invalid }
            stream.src_ptr = srcBase
            stream.src_size = rawSrc.count
            while true {
                let beforeSrc = stream.src_size
                let status: compression_status = chunk.withUnsafeMutableBufferPointer { dstBuf in
                    stream.dst_ptr = dstBuf.baseAddress!
                    stream.dst_size = chunkSize
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    guard out.count + produced <= maxBytes else { return .tooLarge }
                    out.append(contentsOf: chunk[..<produced])
                }
                switch status {
                case COMPRESSION_STATUS_OK:
                    guard produced > 0 || stream.src_size < beforeSrc else { return .invalid }
                    continue
                case COMPRESSION_STATUS_END: return .ok(out)
                default: return .invalid
                }
            }
        }
    }
}
