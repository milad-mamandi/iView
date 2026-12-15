import Testing
import Foundation
import AppKit
import CoreML
import PDFKit
import Vision
@testable import iView

/// Importing resumes: DOCX parts the system importer drops, PDF ligatures, and the basics read
/// from the header without a model. All resumes here are made up.
struct DocxImportTests {
    /// A .docx whose name and contact line sit in the page header, with a text box (drawn twice,
    /// as Word does: the shape and its fallback), a table, a list item and deleted text.
    static func sampleDocx() -> Data {
        let w = #"xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006""#
        let header = #"<w:hdr \#(w)><w:p><w:r><w:t>Jane Q. Example</w:t></w:r></w:p><w:p><w:r><w:t>jane@example.com</w:t></w:r><w:r><w:tab/><w:t>Lisbon, Portugal</w:t></w:r></w:p></w:hdr>"#
        let body = #"""
        <w:document \#(w)><w:body>
        <w:p><w:r><w:t xml:space="preserve">Senior Data Engineer </w:t></w:r><w:r><w:t>| Spark | AWS</w:t></w:r></w:p>
        <w:p><w:r><mc:AlternateContent><mc:Choice Requires="wps"><w:drawing><w:txbxContent><w:p><w:r><w:t>Skills box</w:t></w:r></w:p></w:txbxContent></w:drawing></mc:Choice><mc:Fallback><w:pict><w:txbxContent><w:p><w:r><w:t>Skills box</w:t></w:r></w:p></w:txbxContent></w:pict></mc:Fallback></mc:AlternateContent></w:r></w:p>
        <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Acme Corp</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2019–2024</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/></w:numPr></w:pPr><w:r><w:t>Cut costs 30%</w:t></w:r><w:del><w:r><w:delText>old words</w:delText></w:r></w:del></w:p>
        </w:body></w:document>
        """#
        return storedZip(["word/document.xml": body, "word/header1.xml": header, "word/header2.xml": header,
                          "[Content_Types].xml": "<Types/>"])
    }

    @Test func readsHeadersTextBoxesTablesAndLists() throws {
        let text = try #require(DocxReader.text(from: Self.sampleDocx()))
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.first == "Jane Q. Example")
        #expect(text.components(separatedBy: "Jane Q. Example").count == 2) // repeated header read once
        #expect(text.contains("Lisbon, Portugal") && text.contains("Senior Data Engineer | Spark | AWS"))
        #expect(text.components(separatedBy: "Skills box").count == 2) // the fallback copy is skipped
        #expect(lines.contains("Acme Corp | 2019–2024") && lines.contains("• Cut costs 30%"))
        #expect(!text.contains("old words"))
    }

    @Test func readsADeflatedDocxMadeByTheSystem() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.txt"), out = dir.appendingPathComponent("resume.docx")
        try "Sam Sample\nBackend Engineer\nAustin, TX\n".write(to: src, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        p.arguments = ["-convert", "docx", "-output", out.path, src.path]
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        let text = try DocumentImporter.text(from: out)
        #expect(text.hasPrefix("Sam Sample\nBackend Engineer\nAustin, TX"))
        #expect(ResumeFacts.parse(text).place == "Austin, TX, USA")
    }

    @Test func rejectsWhatIsNotAZip() {
        #expect(DocxReader.text(from: Data("not a zip".utf8)) == nil)
        #expect(ZipArchive(Data()) == nil)
    }

    @Test func emptyDeflateStreamDoesNotCrash() {
        // Entry with compression method 8, compressed size 0, uncompressed size 100 must return nil cleanly.
        var out = Data(), central = Data()
        func fields(_ list: [(Int, Int)]) -> Data {
            var d = Data()
            for (value, width) in list { for i in 0..<width { d.append(UInt8((value >> (8 * i)) & 0xFF)) } }
            return d
        }
        let nameData = Data("word/document.xml".utf8)
        out.append(fields([(0x0403_4b50, 4), (20, 2), (0, 2), (8, 2), (0, 2), (0, 2), (0, 4),
                           (0, 4), (100, 4), (nameData.count, 2), (0, 2)]))
        out.append(nameData)
        central.append(fields([(0x0201_4b50, 4), (20, 2), (20, 2), (0, 2), (8, 2), (0, 2), (0, 2), (0, 4),
                               (0, 4), (100, 4), (nameData.count, 2), (0, 2), (0, 2), (0, 2), (0, 2), (0, 4), (0, 4)]))
        central.append(nameData)
        let start = out.count
        out.append(central)
        out.append(fields([(0x0605_4b50, 4), (0, 2), (0, 2), (1, 2), (1, 2), (central.count, 4), (start, 4), (0, 2)]))
        #expect(DocxReader.text(from: out) == nil)
    }

    /// A ZIP with stored (uncompressed) entries.
    static func storedZip(_ files: [String: String]) -> Data {
        var out = Data(), central = Data()
        /// Little-endian fields: (value, byte width).
        func fields(_ list: [(Int, Int)]) -> Data {
            var d = Data()
            for (value, width) in list {
                for i in 0..<width { d.append(UInt8((value >> (8 * i)) & 0xFF)) }
            }
            return d
        }
        for (name, text) in files.sorted(by: { $0.key < $1.key }) {
            let data = Data(text.utf8), nameData = Data(name.utf8), offset = out.count
            out.append(fields([(0x0403_4b50, 4), (20, 2), (0, 2), (0, 2), (0, 2), (0, 2), (0, 4),
                               (data.count, 4), (data.count, 4), (nameData.count, 2), (0, 2)]))
            out.append(nameData)
            out.append(data)
            central.append(fields([(0x0201_4b50, 4), (20, 2), (20, 2), (0, 2), (0, 2), (0, 2), (0, 2), (0, 4),
                                   (data.count, 4), (data.count, 4), (nameData.count, 2), (0, 2), (0, 2), (0, 2), (0, 2),
                                   (0, 4), (offset, 4)]))
            central.append(nameData)
        }
        let start = out.count
        out.append(central)
        out.append(fields([(0x0605_4b50, 4), (0, 2), (0, 2), (files.count, 2), (files.count, 2),
                           (central.count, 4), (start, 4), (0, 2)]))
        return out
    }
}

struct PDFTextTests {
    @Test func ligaturesComeBackFromTheOCRText() {
        let broken = "data pla\u{0}orms and integra\u{0}on, \u{FFFD}nancial con\u{0}g"
        let ocr = "data platforms and integration, financial config"
        #expect(PDFText.repairLigatures(broken, ocrText: ocr) == "data platforms and integration, financial config")
    }

    @Test func withoutOCRTheLikeliestLigatureIsUsed() {
        #expect(PDFText.repairLigatures("pla\u{0}orms, integra\u{0}on, consul\u{0}ng, \u{0}rst", ocrText: "")
                == "platforms, integration, consulting, first")
    }

    @Test func cleaningDropsIconLinesAndExpandsLigatures() {
        let text = DocumentImporter.clean("Jane Doe\n• •\n\u{FB01}ve \u{FB02}ows\u{0}\nnext")
        #expect(text == "Jane Doe\n\nfive flows\nnext")
        let bullet = DocumentImporter.clean(PDFText.repairLigatures("\u{F0B7} Led migration", ocrText: ""))
        #expect(bullet == "Led migration")
    }

    @Test func htmlToTextDecodesEntitiesSafelyAndImportsOffline() throws {
        let html = "<p>C&amp;lt;script&amp;gt; &apos;hello&#39; &#x2014; &#8217;world</p>"
        let parsed = DocumentImporter.clean(DocumentImporter.htmlToText(html))
        #expect(parsed == "C&lt;script&gt; 'hello' — ’world")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("html-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("job.html")
        try "<html><body><h1>Staff Engineer</h1><p>Build reliable systems &amp; APIs.</p></body></html>"
            .write(to: file, atomically: true, encoding: .utf8)
        let imported = try DocumentImporter.text(from: file)
        #expect(imported.contains("Staff Engineer") && imported.contains("Build reliable systems & APIs."))
    }

    @Test func brokenPunctuationIsRepairedFromOCR() {
        #expect(PDFText.repairLigatures("automating end\u{FFFD}to-end ML workflows", ocrText: "automating end-to-end ML workflows")
                == "automating end-to-end ML workflows")
        #expect(PDFText.repairLigatures("don\u{FFFD}t skip", ocrText: "don't skip") == "don't skip")
        #expect(PDFText.repairLigatures("foo\u{FFFD}bar", ocrText: "foo9bar") == "foofibar")
    }

    @Test func standaloneBrokenGlyphsDoNotTriggerOCR() {
        #expect(!PDFText.needsOCRForRepair("\u{F0B7} Led migration\n\u{E001} test@example.com"))
        #expect(PDFText.needsOCRForRepair("automating end\u{FFFD}to-end ML workflows"))
        #expect(PDFText.needsOCRForRepair("data pla\u{0}orms"))
    }

    @MainActor
    @Test func scannedPDFExtractsViaCPUOCR() async throws {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        PDFText.configureComputeDevice(for: request)
        for (stage, devices) in try request.supportedComputeStageDevices where devices.contains(where: {
            if case .cpu = $0 { return true }
            return false
        }) {
            let selected = try #require(request.computeDevice(for: stage))
            let isCPU: Bool = if case .cpu = selected { true } else { false }
            #expect(isCPU)
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ocr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let size = NSSize(width: 612, height: 220)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22),
            .foregroundColor: NSColor.black,
        ]
        NSString(string: "Marek Kowalski\nSenior Data Engineer").draw(
            in: NSRect(x: 36, y: 40, width: 540, height: 140),
            withAttributes: attrs
        )
        image.unlockFocus()

        let page = try #require(PDFPage(image: image))
        let doc = PDFDocument()
        doc.insert(page, at: 0)
        let pdfURL = dir.appendingPathComponent("scanned.pdf")
        try #require(doc.write(to: pdfURL))

        let extracted = try await DocumentImporter.textAsync(from: pdfURL)
        #expect(extracted.contains("Marek Kowalski"))
        #expect(extracted.contains("Senior Data Engineer"))
    }

    @MainActor
    @Test func pdfWithReplacementCharacterExtractsCleanly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fffd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let text = "Marek Kowalski\nExperienced in automating end\u{FFFD}to-end ML workflows"
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
        view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        let pdfURL = dir.appendingPathComponent("broken-glyph.pdf")
        try view.dataWithPDF(inside: view.bounds).write(to: pdfURL)

        let extracted = try await DocumentImporter.textAsync(from: pdfURL)
        #expect(extracted.contains("Marek Kowalski"))
        #expect(extracted.contains("ML workflows"))
        #expect(!extracted.contains("\u{FFFD}"))
    }
}

struct ResumeFactsTests {
    @Test func readsNameHeadlineAndPlaceFromAGluedContactLine() {
        let f = ResumeFacts.parse("""
        JANE DOE
        Senior Golang Software Engineer | Go, AWS, Kubernetes
        • • •
        jane.doe@example.com+48 700000000 Krakow, Poland https://www.linkedin.com/in/jane-doe
        SUMMARY
        Engineer with 9 years of experience.
        """)
        #expect(f == ResumeFacts(name: "Jane Doe", headline: "Senior Golang Software Engineer", city: "Krakow", region: "", country: "Poland"))
    }

    @Test func findsAContactLineBelowTheSummary() {
        let f = ResumeFacts.parse("""
        Sam Sample
        Senior AI/ML Engineer · MLOps · Data Engineering
        Senior AI/ML Engineer with 11 years of experience building systems in healthcare and cloud.
        (323) 555-0100 sam@example.com linkedin.com/in/sam-sample Tarpon Springs, FL
        SKILLS
        Python, SQL
        """)
        #expect(f.headline == "Senior AI/ML Engineer" && f.place == "Tarpon Springs, FL, USA")
    }

    @Test func handlesZipCodesStatesAndThreePartPlaces() {
        #expect(ResumeFacts.location(in: "Chattahoochee, FL 32324 | +1 458-000-0000 | a@example.com")
                == .init(city: "Chattahoochee", region: "FL", country: "USA"))
        #expect(ResumeFacts.location(in: "a@example.com | Brooklyn, New York, USA | (303) 555-0100")
                == .init(city: "Brooklyn", region: "New York", country: "USA"))
        #expect(ResumeFacts.location(in: "Location: Toronto, ON") == .init(city: "Toronto", region: "ON", country: "Canada"))
        #expect(ResumeFacts.location(in: "Atlanta, Georgia")?.country == "USA")
        #expect(ResumeFacts.location(in: "Tbilisi, Georgia")?.country == "Georgia")
        #expect(ResumeFacts.location(in: "Batumi, Georgia")?.country == "Georgia")
        #expect(ResumeFacts.location(in: "C#, .NET, React") == nil)
    }

    @Test func twoLetterCodesThatAreAlsoStatesFollowTheEvidence() {
        #expect(ResumeFacts.location(in: "Toronto, CA") == .init(city: "Toronto", region: "", country: "Canada"))
        #expect(ResumeFacts.location(in: "Toronto, ON, CA") == .init(city: "Toronto", region: "ON", country: "Canada"))
        #expect(ResumeFacts.location(in: "Berlin, DE")?.country == "Germany")
        #expect(ResumeFacts.location(in: "Bangalore, IN")?.country == "India")
        #expect(ResumeFacts.location(in: "Los Angeles, CA") == .init(city: "Los Angeles", region: "CA", country: "USA"))
        #expect(ResumeFacts.location(in: "Indianapolis, IN")?.country == "USA")
        #expect(ResumeFacts.location(in: "Paris, FR")?.country == "France")
        // Typed into the profile the same way, the time zone follows.
        #expect(TimeZoneResolver.resolve(city: "Toronto", region: "", country: "CA")?.identifier == "America/Toronto")
        #expect(TimeZoneResolver.resolve(city: "Bangalore", region: "", country: "IN")?.identifier == "Asia/Kolkata")
        #expect(TimeZoneResolver.resolve(city: "Fresno", region: "", country: "CA")?.identifier == "America/Los_Angeles")
    }

    @Test func headingsThatStartLikeASectionEndTheHeader() {
        let f = ResumeFacts.parse("""
        Alex Example
        Backend Engineer
        alex@example.com
        Experience & Projects
        Acme — San Francisco, CA
        """)
        #expect(f.place.isEmpty)
        #expect(ResumeFacts.isSectionStop("WORK HISTORY:") && ResumeFacts.isSectionStop("Education and Training"))
        #expect(!ResumeFacts.isSectionStop("Experienced engineer with ten years in payments and data"))
        #expect(!ResumeFacts.isSectionStop("Career Summary"))
    }

    @Test func neverTakesAPastJobsLocation() {
        let f = ResumeFacts.parse("""
        Alex Example
        Backend Engineer
        alex@example.com
        EXPERIENCE
        Senior Engineer, Acme
        London Area, United Kingdom
        """)
        #expect(f.name == "Alex Example" && f.place.isEmpty)
    }

    @Test func fillsOnlyEmptyFieldsAndKeepsAPlaceWhole() {
        let f = ResumeFacts(name: "Jane Doe", headline: "Engineer", city: "Lisbon", region: "", country: "Portugal")
        var p = Profile()
        p.candidateName = "Jane"
        p.country = "Spain"
        f.apply(to: &p)
        #expect(p.candidateName == "Jane" && p.targetRole == "Engineer" && p.city.isEmpty && p.country == "Spain")
    }

    @Test func syntheticHeaderWithInlinePipeAndPolishCityParses() {
        let f = ResumeFacts.parse("""
        Marek Kowalski
        Senior Data Engineer | Senior MLOps Engineer | AWS SageMaker
        marek.example@example.com | Stalowa Wola, Poland | linkedin.com/in/marek-kowalski-123456
        SUMMARY
        Senior Data Engineer and MLOps Engineer with 9+ years of experience.
        """)
        #expect(f == ResumeFacts(name: "Marek Kowalski", headline: "Senior Data Engineer", city: "Stalowa Wola", region: "", country: "Poland"))
        var p = Profile()
        f.apply(to: &p)
        #expect(LocalFacts(profile: p).timeZone == "Europe/Warsaw")
    }
}

struct TimeZoneResolverTests {
    func zone(_ city: String, _ region: String, _ country: String) -> TimeZoneResolver.Resolution? {
        TimeZoneResolver.resolve(city: city, region: region, country: country)
    }

    @Test func statesProvincesAndSingleZoneCountries() {
        #expect(zone("Bucharest", "", "Romania") == .init(identifier: "Europe/Bucharest", exact: true))
        #expect(zone("Krakow", "", "Poland")?.identifier == "Europe/Warsaw")
        #expect(zone("Austin", "TX", "")?.identifier == "America/Chicago")
        #expect(zone("Seattle", "WA", "USA")?.identifier == "America/Los_Angeles")
        #expect(zone("Perth", "WA", "Australia")?.identifier == "Australia/Perth")
        #expect(zone("Vancouver", "British Columbia", "Canada")?.identifier == "America/Vancouver")
        #expect(zone("London", "", "UK")?.identifier == "Europe/London")
    }

    @Test func citiesInMultiZoneCountriesAndMainZoneGuesses() {
        #expect(zone("Sao Paulo", "", "Brazil") == .init(identifier: "America/Sao_Paulo", exact: true))
        #expect(zone("Brooklyn", "", "USA") == .init(identifier: "America/New_York", exact: true))
        #expect(zone("", "", "Canada") == .init(identifier: "America/Toronto", exact: false))
        #expect(zone("Bucharest", "", "")?.identifier == "Europe/Bucharest") // city alone
        #expect(zone("Atlantis", "", "") == nil)
    }

    @Test func statesWithTwoZonesAreAGuessUnlessTheCityDecides() {
        #expect(zone("El Paso", "TX", "") == .init(identifier: "America/Denver", exact: true))
        #expect(zone("Pensacola", "FL", "USA") == .init(identifier: "America/Chicago", exact: true))
        #expect(zone("Lubbock", "TX", "") == .init(identifier: "America/Chicago", exact: false)) // the geocoder may correct it
        #expect(zone("Austin", "TX", "")?.exact == true)
        #expect(zone("Denver", "CO", "") == .init(identifier: "America/Denver", exact: true))
    }

    @Test func profileTimeZoneDrivesTheLocalFacts() {
        var p = Profile()
        p.city = "Bucharest"; p.country = "Romania"
        let here = TimeZone(identifier: "Asia/Tehran")!
        #expect(LocalFacts(profile: p, here: here).timeZone == "Europe/Bucharest")
        p.timeZone = "Europe/London" // picked by hand: wins
        #expect(LocalFacts(profile: p, here: here).timeZone == "Europe/London")
        // A place we can't place: no time stated, rather than this Mac's.
        var unknown = Profile()
        unknown.city = "Atlantis"; unknown.country = "Nowhere"
        let facts = LocalFacts(profile: unknown, here: here)
        #expect(facts.zone == nil && !facts.promptBlock().contains("Local time") && facts.promptBlock().contains("Based in"))
        #expect(!ReadyAnswers.live(facts).contains { $0.prompt.contains("What time") })
        // No place at all: this Mac's zone is the best guess.
        #expect(LocalFacts(profile: Profile(), here: here).timeZone == "Asia/Tehran")
    }

    @Test func oldFilesStillDecode() throws {
        let p = try Store.decoder.decode(Profile.self, from: Data(#"{"name":"Old","city":"Paris","country":"France"}"#.utf8))
        #expect(p.timeZone.isEmpty && p.city == "Paris")
        let f = try Store.decoder.decode(LocalFacts.self, from: Data(#"{"city":"Paris","region":"","country":"France","timeZone":"Europe/Paris"}"#.utf8))
        #expect(f.timeZone == "Europe/Paris" && !f.timeZoneIsGuess)
    }
}

struct ModelFallbackTests {
    let haiku = ModelRef(provider: .anthropic, model: "claude-haiku-5-5")

    @Test func aMissingKeyUsesTheSameModelThroughOpenRouter() {
        let has: (ProviderID) -> Bool = { $0 == .openrouter }
        #expect(ModelFallback.effective(haiku, role: .fast, hasKey: has) == ModelRef(provider: .openrouter, model: "anthropic/claude-haiku-5.5"))
        let dated = ModelRef(provider: .anthropic, model: "claude-sonnet-4-5-20250929")
        #expect(ModelFallback.effective(dated, role: .main, hasKey: has).model == "anthropic/claude-sonnet-4.5")
        #expect(ModelFallback.openRouterID(ModelRef(provider: .mistral, model: "mistral-large-latest")) == "mistralai/mistral-large")
    }

    @Test func elseAnotherProvidersModelForTheRole() {
        let openAIOnly: (ProviderID) -> Bool = { $0 == .openai }
        #expect(ModelFallback.effective(haiku, role: .fast, hasKey: openAIOnly) == ModelRef(provider: .openai, model: "gpt-5-mini"))
        let deepseekOnly: (ProviderID) -> Bool = { $0 == .deepseek }
        #expect(ModelFallback.effective(haiku, role: .vision, hasKey: deepseekOnly) == haiku) // can't see images
    }

    @Test func aProviderWithAKeyOrNoAlternativeIsLeftAlone() {
        #expect(ModelFallback.effective(haiku, role: .fast, hasKey: { _ in true }) == haiku)
        #expect(ModelFallback.effective(haiku, role: .fast, hasKey: { _ in false }) == haiku)
        let ollama = ModelRef(provider: .ollama, model: "llama3")
        #expect(ModelFallback.effective(ollama, role: .main, hasKey: { $0 == .openrouter }) == ollama)
    }

    @Test func substitutionsListEachRoleThatMovesOrCantRun() {
        var s = AppSettings()
        for role in ModelRole.allCases { s.models[role] = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5") }
        s.models[.main] = ModelRef(provider: .openrouter, model: "openai/gpt-5")
        let subs = ModelFallback.substitutions(s, hasKey: { $0 == .openrouter })
        #expect(subs.map(\.role) == [.fast, .vision])
        #expect(subs.allSatisfy { $0.to == ModelRef(provider: .openrouter, model: "anthropic/claude-sonnet-5.5") })
        // Turned off: nothing moves, and the roles without a key are listed as unable to run.
        s.useOtherProviders = false
        let off = ModelFallback.substitutions(s, hasKey: { $0 == .openrouter })
        #expect(off.map(\.role) == [.fast, .vision] && off.allSatisfy { $0.to == $0.from })
        #expect(LLMService(settings: s).model(.fast).provider == .anthropic)
        #expect(ModelFallback.substitutions(s, hasKey: { _ in true }).isEmpty)
    }

    @Test func theSettingDefaultsOnForOlderFiles() throws {
        #expect(try Store.decoder.decode(AppSettings.self, from: Data("{}".utf8)).useOtherProviders)
        #expect(!(try Store.decoder.decode(AppSettings.self, from: Data(#"{"useOtherProviders":false}"#.utf8)).useOtherProviders))
    }
}
