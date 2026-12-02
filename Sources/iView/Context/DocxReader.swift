import Compression
import Foundation

/// Reads the text of a Word (.docx) file straight from its XML: the body, plus the headers,
/// footers, text boxes and tables that `NSAttributedString`'s importer drops. Resume templates
/// often keep the name and contact line in a header or a text box.
enum DocxReader {
    static func text(from url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return text(from: data)
    }

    static func text(from data: Data) -> String? {
        guard let zip = ZipArchive(data), let body = zip.file("word/document.xml") else { return nil }
        func parts(_ prefix: String) -> [String] {
            var seen = Set<String>()
            return zip.names.filter { $0.hasPrefix("word/\(prefix)") && $0.hasSuffix(".xml") }.sorted()
                .compactMap { zip.file($0).map(WordXML.text) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted } // first-page and default headers often repeat
        }
        let text = (parts("header") + [WordXML.text(body)] + parts("footer")).joined(separator: "\n")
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
    private var cells: [[String]] = [] // one entry per open table: the current row's cells

    static func text(_ xml: Data) -> String {
        let reader = WordXML()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        parser.shouldProcessNamespaces = false
        parser.parse()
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
        case "w:p": listItem = false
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
            listItem = false
            endLine()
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
}

/// The minimum of the ZIP format a .docx needs: the central directory, stored and deflated entries.
struct ZipArchive {
    private struct Entry { var method: UInt16; var compressed: Int; var size: Int; var offset: Int }
    private let data: Data
    private let entries: [String: Entry]
    var names: [String] { Array(entries.keys) }

    init?(_ data: Data) {
        self.data = data
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { i + 2 <= bytes.count ? Int(bytes[i]) | Int(bytes[i + 1]) << 8 : 0 }
        func u32(_ i: Int) -> Int { i + 4 <= bytes.count ? u16(i) | u16(i + 2) << 16 : 0 }
        // End of central directory: the last 0x06054b50 within 64 KB of the end.
        guard bytes.count >= 22 else { return nil }
        var eocd = -1
        for i in stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1) where u32(i) == 0x0605_4b50 {
            eocd = i
            break
        }
        guard eocd >= 0 else { return nil }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        var entries: [String: Entry] = [:]
        for _ in 0..<count {
            guard u32(p) == 0x0201_4b50 else { break }
            let nameLength = u16(p + 28), extra = u16(p + 30), comment = u16(p + 32)
            guard p + 46 + nameLength <= bytes.count else { break }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            entries[name] = Entry(method: UInt16(u16(p + 10)), compressed: u32(p + 20), size: u32(p + 24), offset: u32(p + 42))
            p += 46 + nameLength + extra + comment
        }
        guard !entries.isEmpty else { return nil }
        self.entries = entries
    }

    func file(_ name: String) -> Data? {
        guard let e = entries[name] else { return nil }
        let header = e.offset
        guard header + 30 <= data.count else { return nil }
        let b = data.startIndex
        func u16(_ i: Int) -> Int { Int(data[b + i]) | Int(data[b + i + 1]) << 8 }
        let start = header + 30 + u16(header + 26) + u16(header + 28)
        guard start + e.compressed <= data.count else { return nil }
        let raw = data[(b + start)..<(b + start + e.compressed)]
        switch e.method {
        case 0: return Data(raw)
        case 8: return Self.inflate(Data(raw), size: e.size)
        default: return nil
        }
    }

    /// Raw DEFLATE (what ZIP stores) via the Compression framework's ZLIB codec, which has no header.
    private static func inflate(_ src: Data, size: Int) -> Data? {
        guard size > 0, size < 200_000_000 else { return size == 0 ? Data() : nil }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { dst in
            src.withUnsafeBytes { s in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          s.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == size ? out : nil
    }
}
