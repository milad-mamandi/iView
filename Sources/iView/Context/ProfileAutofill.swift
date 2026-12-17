import Foundation

/// Fills a new profile's basics from its resume and job description, so creating one only takes a
/// resume file. Only empty fields are filled; anything you typed stays.
enum ProfileAutofill {
    struct Fields: Decodable, Equatable {
        var profileName: String?
        var candidateName: String?
        var targetRole: String?
        var company: String?
        var city: String?
        var region: String?
        var country: String?
        var stage: String?

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case profileName, candidateName, targetRole, company, city, region, country, stage
        }

        init(profileName: String? = nil, candidateName: String? = nil, targetRole: String? = nil, company: String? = nil,
             city: String? = nil, region: String? = nil, country: String? = nil, stage: String? = nil) {
            self.profileName = profileName
            self.candidateName = candidateName
            self.targetRole = targetRole
            self.company = company
            self.city = city
            self.region = region
            self.country = country
            self.stage = stage
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard CodingKeys.allCases.contains(where: { c.contains($0) }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "No profile autofill keys found"))
            }
            profileName = try? c.decode(String.self, forKey: .profileName)
            candidateName = try? c.decode(String.self, forKey: .candidateName)
            targetRole = try? c.decode(String.self, forKey: .targetRole)
            company = try? c.decode(String.self, forKey: .company)
            city = try? c.decode(String.self, forKey: .city)
            region = try? c.decode(String.self, forKey: .region)
            country = try? c.decode(String.self, forKey: .country)
            stage = try? c.decode(String.self, forKey: .stage)
        }
    }

    static let system = """
    You extract facts from a job candidate's resume and (if given) a job description. Copy facts exactly as written; \
    never guess. Use an empty string for anything not stated.
    """

    static let outputSpec = """
    Return ONLY one JSON object:
    {"profileName": "short label like 'Stripe – Senior Backend Engineer' (company and role from the job description if given, else the candidate's current title)",
     "candidateName": "the candidate's full name",
     "targetRole": "the role in the job description, else the candidate's current or most recent title",
     "company": "the hiring company in the job description, else empty",
     "city": "the candidate's city from the resume header", "region": "state or region", "country": "country",
     "stage": "screening | hiringManager | behavioral | technical | coding | systemDesign | onsite | general, only if the extra notes say which interview it is, else general"}
    """

    static func request(for p: Profile) -> LLMRequest {
        var user = "## RESUME\n\(p.resumeText.prefix(12_000))\n"
        if !p.jobDescription.isEmpty { user += "\n## JOB DESCRIPTION\n\(p.jobDescription.prefix(8_000))\n" }
        let notes = ([p.companyNotes] + p.extraDocs.map(\.text)).filter { !$0.isEmpty }.joined(separator: "\n")
        if !notes.isEmpty { user += "\n## EXTRA NOTES\n\(notes.prefix(4_000))\n" }
        return LLMRequest(system: system, messages: [.user(user + "\n" + outputSpec)], maxTokens: 600, effort: .low, minimalLatency: true)
    }

    static func extract(from p: Profile, llm: any LLMClient) async throws -> Fields {
        try await llm.completeJSON(.fast, request(for: p), as: Fields.self, purpose: .prep)
    }

    /// Copies extracted values into empty fields only.
    static func apply(_ f: Fields, to p: inout Profile) {
        func fill(_ field: inout String, _ value: String?) {
            let v = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if field.trimmingCharacters(in: .whitespaces).isEmpty, !v.isEmpty { field = v }
        }
        if p.name == Profile().name || p.name.isEmpty, let n = f.profileName?.trimmingCharacters(in: .whitespaces), !n.isEmpty {
            p.name = n
        }
        fill(&p.candidateName, f.candidateName)
        fill(&p.targetRole, f.targetRole)
        fill(&p.company, f.company)
        if p.city.trimmingCharacters(in: .whitespaces).isEmpty
            && p.region.trimmingCharacters(in: .whitespaces).isEmpty
            && p.country.trimmingCharacters(in: .whitespaces).isEmpty {
            fill(&p.city, f.city)
            fill(&p.region, f.region)
            fill(&p.country, f.country)
        }
        if p.stage == .general, let s = f.stage, let stage = InterviewStage(rawValue: s) { p.stage = stage }
    }

    /// A profile from a resume plus optional job description and extra material, ready to save.
    /// The first file is the resume; text that looks like a web address is fetched as the job posting by the caller.
    static func draft(resume: (name: String, text: String), job: String, extras: [(name: String, text: String)], notes: String) -> Profile {
        var p = Profile()
        p.resumeText = resume.text
        p.resumeFileName = resume.name
        p.jobDescription = job.trimmingCharacters(in: .whitespacesAndNewlines)
        p.extraDocs = extras.map { ContextDoc(name: $0.name, text: $0.text) }
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { p.extraDocs.append(ContextDoc(name: "Notes", text: n)) }
        return p // named by autofill (or after the resume file if that fails)
    }
}
