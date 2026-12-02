import Foundation

/// Countries, states and provinces as resumes write them ("Bucharest, Romania", "Austin, TX",
/// "Brooklyn, New York, USA", "Toronto, ON"), resolved offline.
enum Places {
    struct Subdivision {
        var code: String      // "FL"
        var name: String      // "Florida"
        var country: String   // ISO code, "US"
        var zone: String      // its main IANA zone
        /// Part of it keeps another zone (the Florida panhandle, El Paso): `zone` is then a guess.
        var spansZones: Bool { Places.multiZone.contains("\(country):\(code)") }
    }

    static let multiZone: Set<String> = [
        "US:AK", "US:FL", "US:ID", "US:IN", "US:KS", "US:KY", "US:MI", "US:NE", "US:ND", "US:OR", "US:SD", "US:TN", "US:TX",
        "CA:ON", "CA:BC", "CA:NL", "CA:NU", "AU:NSW",
    ]

    /// The ISO code for a country written any common way, or nil. Two-letter codes other than
    /// US/UK/GB are not countries here: after a city they are almost always a state (CA, IN, GA…).
    static func countryCode(_ text: String) -> String? {
        let key = normalize(text)
        guard !key.isEmpty else { return nil }
        if key.count == 2, !["us", "uk", "gb"].contains(key) { return nil }
        return countries[key]
    }

    /// The ISO code of the country a place names, settling the ambiguous ones from the rest of the
    /// place: two-letter codes that are also states ("CA" Canada or California, "IN", "DE"…) and
    /// "Georgia". They're the country only when the region is one of its provinces or the city one
    /// of its zones ("Toronto, CA", "Toronto, ON, CA", "Berlin, DE", "Tbilisi, Georgia");
    /// otherwise the state ("Los Angeles, CA", "Atlanta, Georgia"), and this returns nil.
    static func country(_ text: String, city: String, region: String) -> String? {
        let key = normalize(text)
        let ambiguous = key == "georgia" || (key.count == 2 && !["us", "uk", "gb"].contains(key))
        guard ambiguous else { return countryCode(text) }
        guard let iso = countries[key] else { return nil }
        if subdivision(region, country: iso) != nil { return iso }
        if TimeZoneResolver.cityZone(city, among: TimeZoneResolver.zones[iso] ?? []) != nil { return iso }
        return subdivision(text) == nil ? iso : nil // "FR" is only France
    }

    /// The country's English name ("RO" → "Romania").
    static func countryName(_ code: String) -> String {
        Locale(identifier: "en_US").localizedString(forRegionCode: code) ?? code
    }

    /// A US state, Canadian province or Australian state, by code or name. Australian codes only
    /// count when the country is Australia (WA and SA are also US-looking codes).
    static func subdivision(_ text: String, country: String? = nil) -> Subdivision? {
        let key = normalize(text)
        guard !key.isEmpty else { return nil }
        let pool = country.map { c in subdivisions.filter { $0.country == c } } ?? subdivisions.filter { $0.country != "AU" }
        return pool.first { $0.code.lowercased() == key || normalize($0.name) == key }
    }

    /// Lowercased, accents and dots dropped, single spaces: "U.S.A." → "usa", "Kraków" → "krakow".
    static func normalize(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "^the ", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static let countries: [String: String] = {
        var map: [String: String] = [:]
        let en = Locale(identifier: "en_US")
        for code in Locale.Region.isoRegions.map(\.identifier) where code.count == 2 && code.allSatisfy(\.isLetter) {
            if let name = en.localizedString(forRegionCode: code) { map[normalize(name)] = code }
            map[code.lowercased()] = code
        }
        let aliases: [String: String] = [
            "usa": "US", "united states of america": "US", "america": "US", "us of a": "US",
            "uk": "GB", "united kingdom": "GB", "great britain": "GB", "britain": "GB", "england": "GB",
            "scotland": "GB", "wales": "GB", "northern ireland": "GB",
            "uae": "AE", "emirates": "AE", "korea": "KR", "republic of korea": "KR", "south korea": "KR",
            "czech republic": "CZ", "czechia": "CZ", "holland": "NL", "netherlands": "NL", "turkey": "TR", "turkiye": "TR",
            "russian federation": "RU", "russia": "RU", "viet nam": "VN", "vietnam": "VN", "ivory coast": "CI",
            "macedonia": "MK", "north macedonia": "MK", "burma": "MM", "myanmar": "MM", "swaziland": "SZ",
            "cape verde": "CV", "bosnia": "BA", "bosnia and herzegovina": "BA", "hong kong": "HK", "macau": "MO",
            "taiwan": "TW", "palestine": "PS", "deutschland": "DE", "espana": "ES", "polska": "PL", "romania": "RO",
            "ksa": "SA", "saudi": "SA", "saudi arabia": "SA",
        ]
        for (k, v) in aliases { map[k] = v }
        return map
    }()

    static let subdivisions: [Subdivision] = {
        let us: [(String, String, String)] = [
            ("AL", "Alabama", "America/Chicago"), ("AK", "Alaska", "America/Anchorage"), ("AZ", "Arizona", "America/Phoenix"),
            ("AR", "Arkansas", "America/Chicago"), ("CA", "California", "America/Los_Angeles"), ("CO", "Colorado", "America/Denver"),
            ("CT", "Connecticut", "America/New_York"), ("DE", "Delaware", "America/New_York"),
            ("DC", "District of Columbia", "America/New_York"), ("FL", "Florida", "America/New_York"),
            ("GA", "Georgia", "America/New_York"), ("HI", "Hawaii", "Pacific/Honolulu"), ("ID", "Idaho", "America/Boise"),
            ("IL", "Illinois", "America/Chicago"), ("IN", "Indiana", "America/Indiana/Indianapolis"), ("IA", "Iowa", "America/Chicago"),
            ("KS", "Kansas", "America/Chicago"), ("KY", "Kentucky", "America/New_York"), ("LA", "Louisiana", "America/Chicago"),
            ("ME", "Maine", "America/New_York"), ("MD", "Maryland", "America/New_York"), ("MA", "Massachusetts", "America/New_York"),
            ("MI", "Michigan", "America/Detroit"), ("MN", "Minnesota", "America/Chicago"), ("MS", "Mississippi", "America/Chicago"),
            ("MO", "Missouri", "America/Chicago"), ("MT", "Montana", "America/Denver"), ("NE", "Nebraska", "America/Chicago"),
            ("NV", "Nevada", "America/Los_Angeles"), ("NH", "New Hampshire", "America/New_York"), ("NJ", "New Jersey", "America/New_York"),
            ("NM", "New Mexico", "America/Denver"), ("NY", "New York", "America/New_York"), ("NC", "North Carolina", "America/New_York"),
            ("ND", "North Dakota", "America/Chicago"), ("OH", "Ohio", "America/New_York"), ("OK", "Oklahoma", "America/Chicago"),
            ("OR", "Oregon", "America/Los_Angeles"), ("PA", "Pennsylvania", "America/New_York"), ("RI", "Rhode Island", "America/New_York"),
            ("SC", "South Carolina", "America/New_York"), ("SD", "South Dakota", "America/Chicago"), ("TN", "Tennessee", "America/Chicago"),
            ("TX", "Texas", "America/Chicago"), ("UT", "Utah", "America/Denver"), ("VT", "Vermont", "America/New_York"),
            ("VA", "Virginia", "America/New_York"), ("WA", "Washington", "America/Los_Angeles"), ("WV", "West Virginia", "America/New_York"),
            ("WI", "Wisconsin", "America/Chicago"), ("WY", "Wyoming", "America/Denver"), ("PR", "Puerto Rico", "America/Puerto_Rico"),
        ]
        let ca: [(String, String, String)] = [
            ("ON", "Ontario", "America/Toronto"), ("QC", "Quebec", "America/Toronto"), ("BC", "British Columbia", "America/Vancouver"),
            ("AB", "Alberta", "America/Edmonton"), ("MB", "Manitoba", "America/Winnipeg"), ("SK", "Saskatchewan", "America/Regina"),
            ("NS", "Nova Scotia", "America/Halifax"), ("NB", "New Brunswick", "America/Moncton"),
            ("NL", "Newfoundland and Labrador", "America/St_Johns"), ("PE", "Prince Edward Island", "America/Halifax"),
            ("YT", "Yukon", "America/Whitehorse"), ("NT", "Northwest Territories", "America/Edmonton"), ("NU", "Nunavut", "America/Iqaluit"),
        ]
        let au: [(String, String, String)] = [
            ("NSW", "New South Wales", "Australia/Sydney"), ("VIC", "Victoria", "Australia/Melbourne"),
            ("QLD", "Queensland", "Australia/Brisbane"), ("WA", "Western Australia", "Australia/Perth"),
            ("SA", "South Australia", "Australia/Adelaide"), ("TAS", "Tasmania", "Australia/Hobart"),
            ("ACT", "Australian Capital Territory", "Australia/Sydney"), ("NT", "Northern Territory", "Australia/Darwin"),
        ]
        return us.map { Subdivision(code: $0.0, name: $0.1, country: "US", zone: $0.2) }
            + ca.map { Subdivision(code: $0.0, name: $0.1, country: "CA", zone: $0.2) }
            + au.map { Subdivision(code: $0.0, name: $0.1, country: "AU", zone: $0.2) }
    }()
}

/// The candidate's time zone from where they say they are, offline: a state or province's zone,
/// a country's only zone, or a city named in a zone ("Bucharest" → Europe/Bucharest). Countries
/// that span several zones fall back to their main one, marked as a guess (the weather lookup
/// can then correct it from the city).
enum TimeZoneResolver {
    struct Resolution: Equatable {
        var identifier: String
        /// False when it's a multi-zone country's main zone, picked without knowing the city.
        var exact: Bool
    }

    static func resolve(city: String, region: String, country: String) -> Resolution? {
        var code = Places.country(country, city: city, region: region)
        var sub = Places.subdivision(region, country: code)
        if code == nil, let s = Places.subdivision(region) ?? Places.subdivision(country) { code = s.country; sub = s }
        if let sub {
            guard sub.spansZones else { return Resolution(identifier: sub.zone, exact: true) }
            // A state with two zones: the city decides if it names one, else the main zone as a guess.
            if let zone = cityZone(city, among: zones[sub.country] ?? []) { return Resolution(identifier: zone, exact: true) }
            return Resolution(identifier: sub.zone, exact: false)
        }
        let candidates = code.map { zones[$0] ?? [] } ?? []
        if candidates.count == 1 { return Resolution(identifier: candidates[0], exact: true) }
        if let zone = cityZone(city, among: code == nil ? allZones : candidates) { return Resolution(identifier: zone, exact: true) }
        guard let code, let main = defaults[code] ?? candidates.first else { return nil }
        return Resolution(identifier: main, exact: false)
    }

    /// A zone named after the city ("Sao Paulo" → America/Sao_Paulo), or a well-known alias.
    static func cityZone(_ city: String, among zones: [String]) -> String? {
        let key = Places.normalize(city)
        guard !key.isEmpty else { return nil }
        if let alias = cityAliases[key], zones.contains(alias) { return alias }
        return zones.first { Places.normalize(String($0.split(separator: "/").last ?? "")) == key }
    }

    static let zones: [String: [String]] = {
        var map: [String: [String]] = [:]
        for line in zoneTable.split(separator: "\n") {
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count >= 2 else { continue }
            map[parts[0]] = Array(parts.dropFirst())
        }
        return map
    }()

    private static let allZones: [String] = zones.values.flatMap { $0 }

    /// The zone most people in a multi-zone country use, where zone.tab lists another first.
    private static let defaults: [String: String] = [
        "US": "America/New_York", "CA": "America/Toronto", "AU": "Australia/Sydney", "BR": "America/Sao_Paulo",
        "RU": "Europe/Moscow", "UA": "Europe/Kyiv", "UZ": "Asia/Tashkent", "MX": "America/Mexico_City",
        "AR": "America/Argentina/Buenos_Aires", "KZ": "Asia/Almaty", "ID": "Asia/Jakarta", "CN": "Asia/Shanghai",
        "ES": "Europe/Madrid", "PT": "Europe/Lisbon", "DE": "Europe/Berlin", "CL": "America/Santiago",
        "NZ": "Pacific/Auckland", "MY": "Asia/Kuala_Lumpur", "EC": "America/Guayaquil", "CD": "Africa/Kinshasa",
    ]

    private static let cityAliases: [String: String] = [
        "kiev": "Europe/Kyiv", "nyc": "America/New_York", "new york city": "America/New_York", "manhattan": "America/New_York",
        "brooklyn": "America/New_York", "san francisco": "America/Los_Angeles", "seattle": "America/Los_Angeles",
        "saint petersburg": "Europe/Moscow", "st petersburg": "Europe/Moscow", "montreal": "America/Toronto",
        "ottawa": "America/Toronto", "calgary": "America/Edmonton", "rio de janeiro": "America/Sao_Paulo",
        "brasilia": "America/Sao_Paulo", "novosibirsk": "Asia/Novosibirsk", "almaty": "Asia/Almaty", "astana": "Asia/Almaty",
        "guadalajara": "America/Mexico_City", "canberra": "Australia/Sydney", "boston": "America/New_York",
        "austin": "America/Chicago", "dallas": "America/Chicago", "houston": "America/Chicago", "atlanta": "America/New_York",
        "miami": "America/New_York", "washington dc": "America/New_York", "philadelphia": "America/New_York",
        "san diego": "America/Los_Angeles", "san jose": "America/Los_Angeles", "portland": "America/Los_Angeles",
        "bangalore": "Asia/Kolkata", "bengaluru": "Asia/Kolkata", "mumbai": "Asia/Kolkata", "bombay": "Asia/Kolkata",
        "delhi": "Asia/Kolkata", "new delhi": "Asia/Kolkata", "hyderabad": "Asia/Kolkata", "chennai": "Asia/Kolkata",
        "pune": "Asia/Kolkata", "noida": "Asia/Kolkata", "gurgaon": "Asia/Kolkata", "gurugram": "Asia/Kolkata",
        "ahmedabad": "Asia/Kolkata", "batumi": "Asia/Tbilisi", "kutaisi": "Asia/Tbilisi",
        "munich": "Europe/Berlin", "hamburg": "Europe/Berlin", "frankfurt": "Europe/Berlin", "cologne": "Europe/Berlin",
        "milan": "Europe/Rome", "barcelona": "Europe/Madrid", "lyon": "Europe/Paris", "manchester": "Europe/London",
        "pensacola": "America/Chicago", "el paso": "America/Denver",
    ]
}
