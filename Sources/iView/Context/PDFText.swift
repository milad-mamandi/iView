import AppKit
import CoreML
import PDFKit
import Vision

/// Text from a PDF, repaired where PDFKit falls short:
/// - fonts without a Unicode map turn ligatures (fi, ti, tf, ff…) into NUL or U+FFFD, so
///   "platforms" reads "pla orms". Those words are fixed from an OCR pass of the same page.
/// - scanned pages have no text at all; they are read with on-device OCR (Vision).
enum PDFText {
    static func text(from url: URL) -> String? {
        guard let doc = PDFDocument(url: url) else { return nil }
        var pages: [String] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            pages.append(text(of: page))
        }
        let joined = pages.joined(separator: "\n")
        return joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : joined
    }

    static func text(of page: PDFPage) -> String {
        let raw = page.string ?? ""
        let visible = raw.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
        if visible < 20 { // scanned or image-only page
            return ocr(page).map { $0.joined(separator: "\n") } ?? raw
        }
        guard raw.unicodeScalars.contains(where: isBroken) else { return raw }
        let ocrText = needsOCRForRepair(raw) ? (ocr(page)?.joined(separator: "\n") ?? "") : ""
        return repairLigatures(raw, ocrText: ocrText)
    }

    private static let brokenWordRegex = try! NSRegularExpression(pattern: "([\\p{L}]*)[\\x{0000}\\x{FFFD}\\x{E000}-\\x{F8FF}]+([\\p{L}]*)")

    static func needsOCRForRepair(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return brokenWordRegex.matches(in: text, range: range).contains {
            $0.range(at: 1).length + $0.range(at: 2).length >= 2
        }
    }

    /// A character PDFKit emits for a glyph it couldn't map: NUL, U+FFFD or the private-use area.
    static func isBroken(_ s: Unicode.Scalar) -> Bool {
        s.value == 0 || s.value == 0xFFFD || (0xE000...0xF8FF).contains(s.value)
    }

    /// Replaces each unmapped glyph inside a word with the letters the OCR text has in that spot,
    /// else with the likeliest ligature.
    static func repairLigatures(_ text: String, ocrText: String) -> String {
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in brokenWordRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let prefix = ns.substring(with: m.range(at: 1)), suffix = ns.substring(with: m.range(at: 2))
            if prefix.count + suffix.count >= 2 || !prefix.isEmpty || !suffix.isEmpty {
                out += prefix + ligature(prefix: prefix, suffix: suffix, ocrText: ocrText) + suffix
            } else {
                // Leave standalone PUA icons/bullets intact so DocumentImporter.clean strips them instead of turning them into "fi".
                out += ns.substring(with: m.range)
            }
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static let ligatures = ["ti", "fi", "tf", "ff", "fl", "ft", "ffi", "ffl", "tt", "st", "ct"]
    private static let inlinePunctuation = ["-", "–", "—", "'", "’", "/"]

    static func ligature(prefix: String, suffix: String, ocrText: String) -> String {
        if !ocrText.isEmpty, prefix.count + suffix.count >= 2 {
            let p = NSRegularExpression.escapedPattern(for: prefix), s = NSRegularExpression.escapedPattern(for: suffix)
            if let re = try? NSRegularExpression(pattern: "(?i)(?<![\\p{L}])\(p)([a-z]{1,3}|[-–—/'’])\(s)(?![\\p{L}])"),
               let m = re.firstMatch(in: ocrText, range: NSRange(location: 0, length: (ocrText as NSString).length)) {
                let found = (ocrText as NSString).substring(with: m.range(at: 1)).lowercased()
                if ligatures.contains(found) || inlinePunctuation.contains(found) { return found }
            }
        }
        // No OCR evidence: English spelling decides between the common ones.
        let next = suffix.lowercased()
        if ["on", "ng", "ve", "c", "me", "al", "es", "ty", "ce", "a", "ze", "ca", "f"].contains(where: next.hasPrefix) { return "ti" }
        if next.hasPrefix("orm") || next.hasPrefix("ware") || next.hasPrefix("low") && prefix.lowercased().hasSuffix("work") { return "tf" }
        return "fi"
    }

    /// Avoids the Neural Engine (`ANECompilerService`), which can stall indefinitely on PDF pages.
    static func configureComputeDevice(for request: VNRecognizeTextRequest) {
        guard let supported = try? request.supportedComputeStageDevices else { return }
        for (stage, devices) in supported {
            let pick = devices.first {
                if case .cpu = $0 { return true }
                return false
            } ?? devices.first {
                if case .gpu = $0 { return true }
                return false
            }
            if let pick { request.setComputeDevice(pick, for: stage) }
        }
    }

    /// Renders a PDF page into a CGImage with CoreGraphics (thread-safe off the main thread).
    static func render(_ page: PDFPage) -> CGImage? {
        let size = page.bounds(for: .mediaBox).applying(page.transform(for: .mediaBox)).size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(3.0, 2400.0 / max(size.width, size.height))
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    /// The page's lines read with Vision, top to bottom. Nil if OCR isn't available or finds nothing.
    static func ocr(_ page: PDFPage) -> [String]? {
        guard let cg = render(page) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        configureComputeDevice(for: request)
        do { try VNImageRequestHandler(cgImage: cg).perform([request]) } catch {
            Log.warning(.app, "PDF OCR failed: \(error.localizedDescription)")
            return nil
        }
        // Top to bottom; boxes that overlap vertically form one row, read left to right.
        let boxes = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var rows: [[VNRecognizedTextObservation]] = []
        for box in boxes {
            if let first = rows.last?.first,
               abs(first.boundingBox.midY - box.boundingBox.midY) < min(first.boundingBox.height, box.boundingBox.height) / 2 {
                rows[rows.count - 1].append(box)
            } else {
                rows.append([box])
            }
        }
        let lines = rows.map { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .compactMap { $0.topCandidates(1).first?.string }.joined(separator: "  ")
        }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines
    }
}
