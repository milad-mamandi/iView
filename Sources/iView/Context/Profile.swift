import Foundation
import Observation

enum InterviewStage: String, Codable, CaseIterable, Identifiable {
    case screening, hiringManager, behavioral, technical, coding, systemDesign, onsite, general
    var id: String { rawValue }
    var label: String {
        switch self {
        case .screening: "Recruiter screening"
        case .hiringManager: "Hiring manager"
        case .behavioral: "Behavioral"
        case .technical: "Technical Q&A"
        case .coding: "Live coding"
        case .systemDesign: "System design"
        case .onsite: "Onsite / final loop"
        case .general: "General / mixed"
        }
    }
}

/// A fact the candidate has "said" or will say: real (from documents) or invented for consistency.
struct LedgerFact: Codable, Hashable, Identifiable {
    var id = UUID()
    var topic: String
    var detail: String
    var invented: Bool

    private enum CodingKeys: String, CodingKey { case topic, detail, invented }
    init(topic: String, detail: String, invented: Bool) {
        self.topic = topic; self.detail = detail; self.invented = invented
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        topic = (try? c.decode(String.self, forKey: .topic)) ?? ""
        detail = (try? c.decode(String.self, forKey: .detail)) ?? ""
        invented = (try? c.decode(Bool.self, forKey: .invented)) ?? false
    }
}

struct Story: Codable, Hashable, Identifiable {
    var id = UUID()
    var title: String = ""
    var situation: String = ""
    var task: String = ""
    var action: String = ""
    var result: String = ""
    var tags: [String] = []
    var invented: Bool = false

    private enum CodingKeys: String, CodingKey { case id, title, situation, task, action, result, tags, invented }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        situation = (try? c.decode(String.self, forKey: .situation)) ?? ""
        task = (try? c.decode(String.self, forKey: .task)) ?? ""
        action = (try? c.decode(String.self, forKey: .action)) ?? ""
        result = (try? c.decode(String.self, forKey: .result)) ?? ""
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        invented = (try? c.decode(Bool.self, forKey: .invented)) ?? false
    }

    var asText: String {
        "\(title)\(invented ? " [invented]" : "") — Situation: \(situation) Task: \(task) Action: \(action) Result: \(result) Tags: \(tags.joined(separator: ", "))"
    }
}

struct ContextDoc: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var text: String

    private enum CodingKeys: String, CodingKey { case id, name, text }
}

extension ContextDoc {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Document"
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
    }
}

struct GapItem: Codable, Hashable, Identifiable {
    var id = UUID()
    var requirement: String
    var evidence: String
    var status: String  // strong | partial | gap
    var bridge: String

    private enum CodingKeys: String, CodingKey { case requirement, evidence, status, bridge }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requirement = (try? c.decode(String.self, forKey: .requirement)) ?? ""
        evidence = (try? c.decode(String.self, forKey: .evidence)) ?? ""
        status = (try? c.decode(String.self, forKey: .status)) ?? "partial"
        bridge = (try? c.decode(String.self, forKey: .bridge)) ?? ""
    }
}

struct PrepQA: Codable, Hashable, Identifiable {
    var id = UUID()
    var stage: String
    var question: String
    var answer: String

    private enum CodingKeys: String, CodingKey { case stage, question, answer }
    init(stage: String, question: String, answer: String) {
        self.stage = stage; self.question = question; self.answer = answer
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stage = (try? c.decode(String.self, forKey: .stage)) ?? "general"
        question = (try? c.decode(String.self, forKey: .question)) ?? ""
        answer = (try? c.decode(String.self, forKey: .answer)) ?? ""
    }
}

struct PrepPack: Codable, Hashable {
    var generatedAt = Date()
    var pitch: String = ""
    var gapAnalysis: [GapItem] = []
    var questions: [PrepQA] = []
    var questionsToAsk: [String] = []
    var salaryTalkingPoints: [String] = []
    var ledger: [LedgerFact] = []

    private enum CodingKeys: String, CodingKey {
        case generatedAt, pitch, gapAnalysis, questions, questionsToAsk, salaryTalkingPoints, ledger
    }
}

extension PrepPack {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = (try? c.decode(Date.self, forKey: .generatedAt)) ?? Date()
        pitch = (try? c.decode(String.self, forKey: .pitch)) ?? ""
        gapAnalysis = (try? c.decode([Lossy<GapItem>].self, forKey: .gapAnalysis))?.compactMap(\.value) ?? []
        questions = (try? c.decode([Lossy<PrepQA>].self, forKey: .questions))?.compactMap(\.value) ?? []
        questionsToAsk = (try? c.decode([Lossy<String>].self, forKey: .questionsToAsk))?.compactMap(\.value) ?? []
        salaryTalkingPoints = (try? c.decode([Lossy<String>].self, forKey: .salaryTalkingPoints))?.compactMap(\.value) ?? []
        ledger = (try? c.decode([Lossy<LedgerFact>].self, forKey: .ledger))?.compactMap(\.value) ?? []
    }
}

struct Profile: Codable, Hashable, Identifiable {
    /// The profile as JSON, for snapshots in the session trace.
    var json: String? { (try? Store.encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } }

    var id = UUID()
    var name: String = "New profile"
    var candidateName: String = ""
    var targetRole: String = ""
    var company: String = ""
    var stage: InterviewStage = .general
    var companyNotes: String = ""
    var resumeText: String = ""
    var resumeFileName: String?
    var jobDescription: String = ""
    var jdSourceURL: String = ""
    /// Logistics with no field of their own: location, remote or relocation, visa.
    var logistics: String = ""
    var whyLeaving: String = ""
    /// The salary expectation and the rest of what a recruiter screen asks.
    var screening = ScreeningFacts()
    var customInstructions: String = ""
    /// Added to the session snapshot for prompting and replay. The saved profile stays editable independently.
    var priorRounds: [ContextDoc]?
    var extraDocs: [ContextDoc] = []
    var stories: [Story] = []
    var prep: PrepPack?
    /// Where you are (for small talk: place, local time, weather).
    var city: String = ""
    var region: String = ""
    var country: String = ""
    /// IANA time zone you're in ("Europe/Bucharest"). Empty: worked out from the place above.
    var timeZone: String = ""
    /// Short answers prepared for common and curveball questions, by interview phase.
    var readyAnswers: [ReadyAnswer] = []
    var prepSourceHash: String?
    var readySourceHash: String?
    var prepNeedsRefresh: Bool { prep != nil && prepSourceHash.map { $0 != PrepGenerator.fingerprint(self) } == true }
    var readyNeedsRefresh: Bool { !readyAnswers.isEmpty && readySourceHash.map { $0 != ReadyAnswers.fingerprint(self) } == true }

    /// Returns `self` with only the fields edited in `draft` relative to `base` applied,
    /// preserving concurrent background updates (autofill, JD fetch, ready answers, prep pack).
    func mergingEdits(from draft: Profile, since base: Profile) -> Profile {
        var out = self
        func apply<T: Equatable>(_ kp: WritableKeyPath<Profile, T>) {
            if draft[keyPath: kp] != base[keyPath: kp] { out[keyPath: kp] = draft[keyPath: kp] }
        }
        apply(\.name)
        apply(\.candidateName)
        apply(\.targetRole)
        apply(\.company)
        apply(\.stage)
        apply(\.companyNotes)
        apply(\.resumeText)
        apply(\.resumeFileName)
        apply(\.jobDescription)
        apply(\.jdSourceURL)
        apply(\.logistics)
        apply(\.whyLeaving)
        apply(\.screening)
        apply(\.customInstructions)
        apply(\.extraDocs)
        apply(\.stories)
        apply(\.prep)
        apply(\.city)
        apply(\.region)
        apply(\.country)
        apply(\.timeZone)
        apply(\.readyAnswers)
        apply(\.prepSourceHash)
        apply(\.readySourceHash)
        return out
    }

    var updatedAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Profile()
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? d.name
        candidateName = (try? c.decode(String.self, forKey: .candidateName)) ?? ""
        targetRole = (try? c.decode(String.self, forKey: .targetRole)) ?? ""
        company = (try? c.decode(String.self, forKey: .company)) ?? ""
        stage = (try? c.decode(InterviewStage.self, forKey: .stage)) ?? .general
        companyNotes = (try? c.decode(String.self, forKey: .companyNotes)) ?? ""
        resumeText = (try? c.decode(String.self, forKey: .resumeText)) ?? ""
        resumeFileName = try? c.decode(String.self, forKey: .resumeFileName)
        jobDescription = (try? c.decode(String.self, forKey: .jobDescription)) ?? ""
        jdSourceURL = (try? c.decode(String.self, forKey: .jdSourceURL)) ?? ""
        logistics = (try? c.decode(String.self, forKey: .logistics)) ?? ""
        whyLeaving = (try? c.decode(String.self, forKey: .whyLeaving)) ?? ""
        screening = (try? c.decode(ScreeningFacts.self, forKey: .screening)) ?? ScreeningFacts()
        // Profiles from before screening facts kept the salary expectation at the top level.
        if screening.salary.isEmpty, let old = try? decoder.container(keyedBy: LegacyKeys.self).decode(String.self, forKey: .salaryExpectation) {
            screening.salary = old
        }
        customInstructions = (try? c.decode(String.self, forKey: .customInstructions)) ?? ""
        priorRounds = try? c.decode([Lossy<ContextDoc>].self, forKey: .priorRounds).compactMap(\.value)
        extraDocs = (try? c.decode([Lossy<ContextDoc>].self, forKey: .extraDocs))?.compactMap(\.value) ?? []
        stories = (try? c.decode([Lossy<Story>].self, forKey: .stories))?.compactMap(\.value) ?? []
        prep = try? c.decode(PrepPack.self, forKey: .prep)
        city = (try? c.decode(String.self, forKey: .city)) ?? ""
        region = (try? c.decode(String.self, forKey: .region)) ?? ""
        country = (try? c.decode(String.self, forKey: .country)) ?? ""
        timeZone = (try? c.decode(String.self, forKey: .timeZone)) ?? ""
        readyAnswers = (try? c.decode([Lossy<ReadyAnswer>].self, forKey: .readyAnswers))?.compactMap(\.value) ?? []
        prepSourceHash = try? c.decode(String.self, forKey: .prepSourceHash)
        readySourceHash = try? c.decode(String.self, forKey: .readySourceHash)
        updatedAt = (try? c.decode(Date.self, forKey: .updatedAt)) ?? Date()
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, candidateName, targetRole, company, stage, companyNotes, resumeText, resumeFileName
        case jobDescription, jdSourceURL, logistics, whyLeaving, screening, customInstructions
        case prepSourceHash, readySourceHash
        case priorRounds, extraDocs, stories, prep, updatedAt, city, region, country, timeZone, readyAnswers
    }

    private enum LegacyKeys: String, CodingKey { case salaryExpectation }

    var selectionName: String { candidateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? name : candidateName }

    var selectionDetails: [String] {
        var parts = [company, targetRole]
        if stage != .general { parts.append(stage.label) }
        let automaticName = [candidateName, targetRole].filter { !$0.isEmpty }.joined(separator: " – ")
        if name != selectionName && name != automaticName && name != "New profile" { parts.append(name) }
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var selectionLabel: String { ([selectionName] + selectionDetails).joined(separator: " · ") }

    var isEmpty: Bool { resumeText.isEmpty && jobDescription.isEmpty }

    static let maxResumeBriefChars = 24_000
    static let maxJDBriefChars = 12_000
    static let maxCompanyNotesBriefChars = 6_000

    /// The candidate/job brief placed (and cached) at the top of every system prompt.
    func brief(maxResumeChars: Int = maxResumeBriefChars, maxJDChars: Int = maxJDBriefChars) -> String {
        var s = "## CANDIDATE PROFILE\n"
        if !candidateName.isEmpty { s += "Name: \(candidateName)\n" }
        if !targetRole.isEmpty { s += "Target role: \(targetRole)\n" }
        if !company.isEmpty { s += "Company: \(company)\n" }
        let place = [city, region, country].filter { !$0.isEmpty }.joined(separator: ", ")
        if !place.isEmpty { s += "Based in: \(place)\n" }
        if let zone = LocalFacts(profile: self).zone, !place.isEmpty || !timeZone.isEmpty {
            s += "Time zone: \(zone.identifier)\n"
        }
        s += "Interview stage: \(stage.label)\n"
        for line in screening.briefLines { s += line + "\n" }
        if !logistics.isEmpty { s += "Other logistics (location, remote or relocation, visa): \(logistics)\n" }
        if !whyLeaving.isEmpty { s += "Why looking / leaving: \(whyLeaving)\n" }
        s += "\n### RESUME\n\(resumeText.isEmpty ? "(not provided)" : String(resumeText.prefix(maxResumeChars)))\n"
        s += "\n### JOB DESCRIPTION\n\(jobDescription.isEmpty ? "(not provided)" : String(jobDescription.prefix(maxJDChars)))\n"
        if !companyNotes.isEmpty { s += "\n### ABOUT THE COMPANY\n\(companyNotes.prefix(Self.maxCompanyNotesBriefChars))\n" }
        if !customInstructions.isEmpty { s += "\n### CANDIDATE'S OWN INSTRUCTIONS\n\(customInstructions)\n" }
        return s
    }
}

@MainActor
@Observable
final class ProfileStore {
    @ObservationIgnored var onChange: (([Profile]) -> Void)?
    private(set) var profiles: [Profile] = [] {
        didSet { onChange?(oldValue) }
    }

    init() { reload() }

    func reload() {
        let loaded = Store.loadAll(Profile.self, in: "profiles").sorted { $0.updatedAt > $1.updatedAt }
        if loaded != profiles { profiles = loaded }
    }

    func profile(_ id: UUID?) -> Profile? {
        guard let id else { return nil }
        return profiles.first { $0.id == id }
    }

    @discardableResult
    func add(_ profile: Profile = Profile()) -> Profile {
        profiles.insert(profile, at: 0)
        save(profile)
        return profile
    }

    func update(_ profile: Profile) {
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        guard profiles[i] != profile else { return }
        var p = profile
        // Older files have no generation baseline. The first edit gives us a known
        // before-state and can already be the edit that makes the material stale.
        if p.prep != nil, p.prepSourceHash == nil { p.prepSourceHash = PrepGenerator.fingerprint(profiles[i]) }
        if !p.readyAnswers.isEmpty, p.readySourceHash == nil { p.readySourceHash = ReadyAnswers.fingerprint(profiles[i]) }
        // Whole seconds, so the on-disk copy (ISO-8601) compares equal to memory after a save.
        p.updatedAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        profiles[i] = p
        save(p)
    }

    func delete(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        Store.delete(url(id))
    }

    func duplicate(_ id: UUID) -> Profile? {
        guard var p = profile(id) else { return nil }
        p.id = UUID()
        p.name += " (copy)"
        return add(p)
    }

    private func save(_ p: Profile) { Store.save(p, to: url(p.id)) }
    private func url(_ id: UUID) -> URL { Store.dir("profiles").appendingPathComponent("\(id.uuidString).json") }
}
