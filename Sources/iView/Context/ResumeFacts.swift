import Foundation

/// The basics a resume's header states: name, headline and where the candidate is. Read without a
/// model, so a new profile has them even when no AI provider works, and the place comes from the
/// header (never a past job's location). `ProfileAutofill` fills whatever is still empty.
struct ResumeFacts: Equatable {
    var name = ""
    var headline = ""
    var city = ""
    var region = ""
    var country = ""

    var place: String { [city, region, country].filter { !$0.isEmpty }.joined(separator: ", ") }

    static func parse(_ text: String) -> ResumeFacts {
        var facts = ResumeFacts()
        let lines = header(of: text)
        let nameIndex = lines.prefix(6).firstIndex(where: isName)
        if let i = nameIndex {
            facts.name = displayName(lines[i])
            if i + 1 < lines.count, !isContact(lines[i + 1]), let h = headline(lines[i + 1]) { facts.headline = h }
        }
        // Contact lines first (that's where the place is written), then the rest of the header.
        let ordered = lines.filter(isContact) + lines.filter { !isContact($0) }
        for line in ordered {
            if let place = location(in: line) {
                facts.city = place.city; facts.region = place.region; facts.country = place.country
                break
            }
        }
        return facts
    }

    /// Copies into the profile's empty fields only.
    func apply(to p: inout Profile) {
        func fill(_ field: inout String, _ value: String) {
            if field.trimmingCharacters(in: .whitespaces).isEmpty, !value.isEmpty { field = value }
        }
        fill(&p.candidateName, name)
        fill(&p.targetRole, headline)
        // A place is one unit: don't mix a typed city with a parsed country.
        if p.city.isEmpty && p.region.isEmpty && p.country.isEmpty {
            p.city = city; p.region = region; p.country = country
        }
    }

    // MARK: Header

    /// The lines before the first experience or education section (at most 30).
    static func header(of text: String) -> [String] {
        var out: [String] = []
        for raw in text.split(separator: "\n").prefix(40) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if isSectionStop(line) { break }
            out.append(line)
            if out.count == 30 { break }
        }
        return out
    }

    /// A heading that opens the body: short, and starting with a section word ("Experience",
    /// "Experience & Projects", "WORK HISTORY:", "Education and Training").
    static func isSectionStop(_ line: String) -> Bool {
        let key = Places.normalize(line)
        guard !key.isEmpty, key.split(separator: " ").count <= 5, !line.contains("@") else { return false }
        return ["experience", "work experience", "professional experience", "relevant experience", "employment",
                "work history", "career history", "professional history", "education", "projects",
                "experience summary", "technical experience"]
            .contains { key == $0 || key.hasPrefix($0 + " ") }
    }

    private static let email = try! NSRegularExpression(pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
    private static let phone = try! NSRegularExpression(pattern: "\\+?\\(?\\d[\\d\\s().-]{6,}\\d")
    private static let url = try! NSRegularExpression(
        pattern: "(?i)(https?://\\S+|www\\.\\S+|\\b[\\w-]+(\\.[\\w-]+)*\\.(com|net|org|io|dev|me|ai|app|co|info|tech)(/\\S*)?|\\b(linkedin|github|gitlab)\\S*)")
    private static let zip = try! NSRegularExpression(pattern: "\\b\\d{4,6}(-\\d{4})?\\b")

    static func isContact(_ line: String) -> Bool {
        let r = NSRange(location: 0, length: (line as NSString).length)
        return email.firstMatch(in: line, range: r) != nil || phone.firstMatch(in: line, range: r) != nil
            || line.lowercased().contains("linkedin")
    }

    private static func isName(_ line: String) -> Bool {
        let words = line.split(separator: " ")
        guard (2...5).contains(words.count), line.count <= 40, !isContact(line) else { return false }
        guard line.allSatisfy({ $0.isLetter || $0 == " " || $0 == "." || $0 == "-" || $0 == "'" || $0 == "’" }) else { return false }
        guard words.allSatisfy({ $0.first?.isUppercase == true }) else { return false }
        let lower = line.lowercased()
        return !["resume", "curriculum vitae", "cv", "summary", "profile"].contains(where: { lower == $0 || lower.hasPrefix($0 + " ") })
    }

    /// "ALIAKSEI KRENTS" → "Aliaksei Krents"; mixed case stays as written.
    private static func displayName(_ line: String) -> String {
        line == line.uppercased() ? line.lowercased().capitalized : line
    }

    /// "Senior C#/.NET Engineer | ASP.NET Core | React" → "Senior C#/.NET Engineer".
    private static func headline(_ line: String) -> String? {
        let first = line.components(separatedBy: CharacterSet(charactersIn: "|·•")).first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard first.count >= 3, first.count <= 80, first.split(separator: " ").count <= 10,
              !first.hasSuffix(".") else { return nil }
        return first
    }

    // MARK: Location

    struct Place: Equatable { var city: String; var region: String; var country: String }

    /// A place written on a line: "Bucharest, Romania", "Tarpon Springs, FL",
    /// "Chattahoochee, FL 32324", "Brooklyn, New York, USA", amid emails, phones and links.
    static func location(in line: String) -> Place? {
        var s = line
        for re in [email, url, phone, zip] {
            s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "  ")
        }
        let segments = s.components(separatedBy: CharacterSet(charactersIn: "|•·▪◦●\t"))
            .flatMap { $0.components(separatedBy: "  ") }
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters).subtracting(CharacterSet(charactersIn: ".")) ) }
            .filter { !$0.isEmpty }
        for segment in segments {
            if let place = parse(segment) { return place }
        }
        return nil
    }

    private static func parse(_ segment: String) -> Place? {
        var text = segment
        for label in ["location:", "address:", "based in", "located in", "lives in"] {
            if let r = text.range(of: label, options: [.caseInsensitive, .anchored]) { text = String(text[r.upperBound...]) }
        }
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.count >= 2, parts.count <= 4, parts.allSatisfy({ $0.count <= 40 && !$0.contains(where: \.isNumber) }) else {
            return nil
        }
        let last = parts[parts.count - 1]
        let before = Array(parts.dropLast())
        let region = before.count >= 2 ? before[1] : ""
        if let iso = Places.country(last, city: before[0], region: region) {
            // An ambiguous two-letter code is spelled out ("Toronto, CA" → Canada); names stay as written.
            let isCode = last.count == 2 && !["us", "uk", "gb"].contains(last.lowercased())
            return Place(city: city(before[0]), region: region, country: isCode ? Places.countryName(iso) : last)
        }
        if let sub = Places.subdivision(last) {
            return Place(city: city(before[0]), region: last, country: sub.country == "US" ? "USA" : Places.countryName(sub.country))
        }
        return nil
    }

    /// The last few capitalized words before the comma: "Remote from Austin" → "Austin".
    private static func city(_ text: String) -> String {
        let words = text.split(separator: " ")
        var kept: [Substring] = []
        for w in words.reversed() {
            guard w.first?.isUppercase == true || ["de", "da", "do", "upon", "on", "am", "la", "el"].contains(w.lowercased()),
                  kept.count < 4 else { break }
            kept.insert(w, at: 0)
        }
        while let first = kept.first, first.first?.isUppercase != true { kept.removeFirst() }
        return kept.joined(separator: " ")
    }
}
