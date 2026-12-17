import Testing
import Foundation
@testable import iView

@Suite struct ContextTests {
    @Test func markedTextSegments() {
        let segs = MarkedText.segments("I ⟪led payments at Acme⟫ and ⟦cut latency 40%⟧ fast.")
        #expect(segs.map(\.kind) == [.plain, .sourced, .plain, .invented, .plain])
        #expect(segs[1].text == "led payments at Acme")
        #expect(MarkedText.plain("a ⟦b⟧ ⟪c⟫") == "a b c")
    }

    @Test func htmlToTextStripsScriptsAndTags() {
        let html = "<html><head><style>.x{}</style><script>var a=1</script></head><body><h1>Senior Engineer</h1><ul><li>Go</li><li>Kafka</li></ul><p>Remote &amp; hybrid</p></body></html>"
        let text = DocumentImporter.clean(DocumentImporter.htmlToText(html))
        #expect(text.contains("Senior Engineer"))
        #expect(text.contains("• Go"))
        #expect(text.contains("Remote & hybrid"))
        #expect(!text.contains("var a"))
    }

    @Test func htmlPrefersJSONLDJobPosting() {
        let html = #"<script type="application/ld+json">{"@type":"JobPosting","title":"Staff SRE","hiringOrganization":{"name":"Globex"},"description":"<p>Own reliability</p>"}</script><body>Cookie banner</body>"#
        let text = DocumentImporter.clean(DocumentImporter.htmlToText(html))
        #expect(text.contains("Staff SRE — Globex"))
        #expect(text.contains("Own reliability"))
        #expect(!text.contains("Cookie banner"))
    }

    @Test func importsPlainTextAndRTF() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let txt = dir.appendingPathComponent("resume.txt")
        try "Jane Doe\n\n\n\nEngineer".write(to: txt, atomically: true, encoding: .utf8)
        #expect(try DocumentImporter.text(from: txt) == "Jane Doe\n\nEngineer")
        let rtf = dir.appendingPathComponent("r.rtf")
        let data = try NSAttributedString(string: "Built Kafka pipelines").data(
            from: NSRange(location: 0, length: 21), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        try data.write(to: rtf)
        #expect(try DocumentImporter.text(from: rtf) == "Built Kafka pipelines")
    }

    @Test func profileDecodesWithMissingFields() throws {
        let json = #"{"name":"Stripe","resumeText":"x","stories":[{"title":"Outage","result":"fixed"}]}"#
        let p = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        #expect(p.name == "Stripe")
        #expect(p.stage == .general)
        #expect(p.stories.first?.title == "Outage")
        #expect(p.brief().contains("### RESUME\nx"))
    }

    @Test func prepOutputDecodesLoosely() throws {
        let json = #"{"pitch":"Hi","gapAnalysis":[{"requirement":"Go","status":"gap"}],"questions":[{"question":"Why us?","answer":"Because"}],"ledger":[{"topic":"team","detail":"6 engineers","invented":true}]}"#
        let out = try JSONDecoder().decode(PrepGenerator.Output.self, from: Data(json.utf8))
        #expect(out.gapAnalysis?.first?.evidence == "")
        #expect(out.questions?.first?.stage == "general")
        #expect(out.ledger?.first?.invented == true)
    }

    @Test func profileMergingEditsKeepsLocalChangesAndExternalUpdates() {
        var base = Profile()
        base.name = "Acme"
        base.targetRole = "SWE"
        base.resumeText = "Old resume"
        base.jobDescription = "Old JD"

        var draft = base
        draft.jobDescription = "Edited JD"
        draft.targetRole = "Staff SWE"

        var latest = base
        latest.resumeText = "Imported resume"
        latest.targetRole = "Senior SWE"

        let merged = latest.mergingEdits(from: draft, since: base)
        #expect(merged.jobDescription == "Edited JD")
        #expect(merged.resumeText == "Imported resume")
        #expect(merged.targetRole == "Staff SWE")
    }

    @Test func jsonExtractRejectsUnknownObjectPayloads() {
        #expect(throws: (any Error).self) {
            try JSONExtract.decode(PrepGenerator.Output.self, from: #"{"unrelated":"only"}"#)
        }
        #expect(throws: (any Error).self) {
            try JSONExtract.decode(ReadyAnswers.Output.self, from: #"{"unrelated":"only"}"#)
        }
        #expect(throws: (any Error).self) {
            try JSONExtract.decode(ProfileAutofill.Fields.self, from: #"{"unrelated":"only"}"#)
        }
    }

    @Test func htmlToTextDecodesJSONLDEntitiesAndGraph() {
        let html = #"<script type="application/ld+json">{"@graph":[{"@type":"WebPage","name":"Careers"},{"@type":"JobPosting","title":"Backend Engineer","hiringOrganization":{"name":"Initech"},"description":"&lt;p&gt;Build APIs &amp; queues&lt;/p&gt;"}]}</script><body>Cookie notice</body>"#
        let text = DocumentImporter.clean(DocumentImporter.htmlToText(html))
        #expect(text.contains("Backend Engineer — Initech"))
        #expect(text.contains("Build APIs & queues"))
        #expect(!text.contains("<p>"))
        #expect(!text.contains("Cookie notice"))
    }

    @Test func docxReaderRejectsEntityDeclarationsAndReadsValidStoredZip() {
        let validXML = #"<w:document><w:body><w:p><w:r><w:t>Hello Docx</w:t></w:r></w:p></w:body></w:document>"#
        let validZip = Self.storedZip(path: "word/document.xml", content: Data(validXML.utf8))
        #expect(DocxReader.text(from: validZip)?.trimmingCharacters(in: .whitespacesAndNewlines) == "Hello Docx")

        let entityXML = #"<!DOCTYPE w:document [<!ENTITY xxe "secret">]><w:document><w:body><w:p><w:r><w:t>&xxe;</w:t></w:r></w:p></w:body></w:document>"#
        let entityZip = Self.storedZip(path: "word/document.xml", content: Data(entityXML.utf8))
        #expect(DocxReader.text(from: entityZip) == nil)
    }

    private static func storedZip(path: String, content: Data) -> Data {
        func appendLE(_ value: UInt16, to data: inout Data) {
            var v = value.littleEndian
            data.append(Data(bytes: &v, count: 2))
        }
        func appendLE32(_ value: UInt32, to data: inout Data) {
            var v = value.littleEndian
            data.append(Data(bytes: &v, count: 4))
        }

        let nameData = Data(path.utf8)
        let size = UInt32(content.count)
        let nameLen = UInt16(nameData.count)

        var out = Data()
        appendLE32(0x04034b50, to: &out)
        appendLE(20, to: &out); appendLE(0, to: &out); appendLE(0, to: &out)
        appendLE32(0, to: &out); appendLE32(0, to: &out)
        appendLE32(size, to: &out); appendLE32(size, to: &out)
        appendLE(nameLen, to: &out); appendLE(0, to: &out)
        out.append(nameData)
        out.append(content)

        let cdOffset = UInt32(out.count)
        appendLE32(0x02014b50, to: &out)
        appendLE(20, to: &out); appendLE(20, to: &out); appendLE(0, to: &out); appendLE(0, to: &out)
        appendLE32(0, to: &out); appendLE32(0, to: &out)
        appendLE32(size, to: &out); appendLE32(size, to: &out)
        appendLE(nameLen, to: &out); appendLE(0, to: &out); appendLE(0, to: &out)
        appendLE(0, to: &out); appendLE(0, to: &out)
        appendLE32(0, to: &out); appendLE32(0, to: &out)
        out.append(nameData)

        let cdSize = UInt32(out.count) - cdOffset
        appendLE32(0x06054b50, to: &out)
        appendLE(0, to: &out); appendLE(0, to: &out)
        appendLE(1, to: &out); appendLE(1, to: &out)
        appendLE32(cdSize, to: &out); appendLE32(cdOffset, to: &out)
        appendLE(0, to: &out)
        return out
    }

    @Test func markedTextViewParsesMarkdownAcrossMarkersAndGuardsEmptySpokenRange() {
        let attr = MarkedTextView.buildAttributed(text: "Use **⟪Kafka⟫** and `⟦40%⟧`", spokenWords: 1..<1, readUpTo: nil)
        let rendered = String(attr.characters)
        #expect(rendered == "Use Kafka and 40%")
        #expect(!rendered.contains("**"))
        #expect(!rendered.contains("⟪"))
        #expect(!rendered.contains("⟦"))
    }
}
