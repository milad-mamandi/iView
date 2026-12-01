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
}
