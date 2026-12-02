import Foundation

/// A choice that may be left unset, shown as "Not set" until it is.
protocol UnsetChoice: RawRepresentable, CaseIterable, Identifiable, Codable, Hashable where RawValue == String {
    static var unset: Self { get }
}

extension UnsetChoice {
    var id: String { rawValue }
    var isSet: Bool { self != .unset }
    var label: String { isSet ? rawValue.capitalized : "Not set" }
}

/// The period a salary figure is for.
enum PayPeriod: String, UnsetChoice {
    case unspecified, year, month, day, hour
    static var unset: PayPeriod { .unspecified }
}

/// Whether a salary figure is before or after tax.
enum PayBasis: String, UnsetChoice {
    case unspecified, gross, net
    static var unset: PayBasis { .unspecified }
}

/// What a recruiter screen asks that only the candidate can answer: the salary expectation and its terms,
/// contract terms, when they can start, the hours they can work, and where else they are interviewing.
/// The copilot states these only as given here and never makes them up (`PromptLibrary.factRules`).
struct ScreeningFacts: Codable, Hashable {
    /// The expected salary, as the candidate would say it ("70–80k base, flexible on equity").
    var salary: String = ""
    /// Its currency ("EUR", "€").
    var salaryCurrency: String = ""
    var salaryPeriod: PayPeriod = .unspecified
    var salaryBasis: PayBasis = .unspecified
    /// The rate as a contractor or on a B2B contract ("€55/hour").
    var contractRate: String = ""
    /// The kinds of contract the candidate is open to ("Employment or B2B").
    var contractTypes: String = ""
    var noticePeriod: String = ""
    var earliestStart: String = ""
    /// Hours the candidate can work, and the overlap with the team ("9–18 CET; until 20:00 for US calls").
    var workingHours: String = ""
    /// Time off already planned ("two weeks in August").
    var timeOff: String = ""
    /// Other interview processes and how far along they are ("two others, one at the final stage").
    var otherProcesses: String = ""

    private enum CodingKeys: String, CodingKey {
        case salary, salaryCurrency, salaryPeriod, salaryBasis, contractRate, contractTypes, noticePeriod, earliestStart
        case workingHours, timeOff, otherProcesses
    }

    /// One free-text fact: how the brief names it, its MCP argument, and the editor's title and example.
    struct Field {
        let label: String
        let key: String
        let help: String
        let example: String
        let path: WritableKeyPath<ScreeningFacts, String>
    }

    /// The free-text facts after the salary, in the order the brief and the editor show them.
    static let fields: [Field] = [
        Field(label: "B2B / contractor rate", key: "contract_rate", help: "Rate as a contractor or on B2B", example: "€55/hour", path: \.contractRate),
        Field(label: "Contract types", key: "contract_types", help: "Kinds of contract the candidate is open to",
              example: "Employment or B2B", path: \.contractTypes),
        Field(label: "Notice period", key: "notice_period", help: "Notice period at the current job", example: "One month", path: \.noticePeriod),
        Field(label: "Earliest start", key: "earliest_start", help: "Earliest start date", example: "Early March", path: \.earliestStart),
        Field(label: "Working hours", key: "working_hours", help: "Hours the candidate can work and the overlap with the team",
              example: "9–18 CET; can overlap until 20:00", path: \.workingHours),
        Field(label: "Planned time off", key: "time_off", help: "Time off already planned", example: "Two weeks in August", path: \.timeOff),
        Field(label: "Other interview processes", key: "other_processes", help: "Other interview processes and how far along they are",
              example: "Two others, one at the final stage", path: \.otherProcesses),
    ]

    /// The salary expectation's terms: "EUR, gross, per year", or "" with none set.
    var salaryTerms: String {
        [salaryCurrency.trimmingCharacters(in: .whitespaces), salaryBasis.isSet ? salaryBasis.rawValue : "",
         salaryPeriod.isSet ? "per \(salaryPeriod.rawValue)" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The profile brief's lines for the facts that are set. Terms without a figure still show, so the
    /// figure is never guessed in them.
    var briefLines: [String] {
        var lines: [String] = []
        let figure = salary.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (figure.isEmpty, salaryTerms.isEmpty) {
        case (false, false): lines.append("Salary expectation: \(figure) (\(salaryTerms))")
        case (false, true): lines.append("Salary expectation: \(figure)")
        case (true, false): lines.append("Salary expectation: no figure set (terms: \(salaryTerms))")
        case (true, true): break
        }
        for f in Self.fields {
            let value = self[keyPath: f.path].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { lines.append("\(f.label): \(value)") }
        }
        return lines
    }
}

extension ScreeningFacts {
    /// Tolerant: a missing or damaged field keeps its default, and the rest still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        salary = (try? c.decode(String.self, forKey: .salary)) ?? ""
        salaryCurrency = (try? c.decode(String.self, forKey: .salaryCurrency)) ?? ""
        salaryPeriod = (try? c.decode(PayPeriod.self, forKey: .salaryPeriod)) ?? .unspecified
        salaryBasis = (try? c.decode(PayBasis.self, forKey: .salaryBasis)) ?? .unspecified
        contractRate = (try? c.decode(String.self, forKey: .contractRate)) ?? ""
        contractTypes = (try? c.decode(String.self, forKey: .contractTypes)) ?? ""
        noticePeriod = (try? c.decode(String.self, forKey: .noticePeriod)) ?? ""
        earliestStart = (try? c.decode(String.self, forKey: .earliestStart)) ?? ""
        workingHours = (try? c.decode(String.self, forKey: .workingHours)) ?? ""
        timeOff = (try? c.decode(String.self, forKey: .timeOff)) ?? ""
        otherProcesses = (try? c.decode(String.self, forKey: .otherProcesses)) ?? ""
    }
}
