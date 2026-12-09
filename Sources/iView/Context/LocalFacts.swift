import Foundation

/// Where the candidate is, right now: for small talk ("where are you based?", "what time is it
/// there?", "how's the weather?"). Place comes from the profile; time from the city's time zone;
/// weather from Open-Meteo (free, no key) when a session starts. Only the city name is sent.
struct LocalFacts: Codable, Equatable, Sendable {
    struct Weather: Codable, Equatable, Sendable {
        var summary: String
        var temperature: Double
        var high: Double?
        var low: Double?
        /// "°C" or "°F".
        var unit: String
        var fetchedAt: Date

        private enum CodingKeys: String, CodingKey {
            case summary, temperature, high, low, unit, fetchedAt
        }
    }

    var city: String
    var region: String
    var country: String
    /// IANA identifier: the profile's own, else resolved from its place (`TimeZoneResolver`), else
    /// the geocoder's. This Mac's zone only when the profile has no place at all; empty when the
    /// place is known but its zone isn't (then no local time is stated, rather than a wrong one).
    var timeZone: String = TimeZone.current.identifier
    /// True when `timeZone` is the main zone of a country or state with several, picked without the city.
    var timeZoneIsGuess = false
    var weather: Weather?

    private enum CodingKeys: String, CodingKey { case city, region, country, timeZone, timeZoneIsGuess, weather }

    var place: String { [city, region, country].filter { !$0.isEmpty }.joined(separator: ", ") }
    var isEmpty: Bool { city.isEmpty && region.isEmpty && country.isEmpty }
    var zone: TimeZone? { timeZone.isEmpty ? nil : TimeZone(identifier: timeZone) }

    init(city: String, region: String, country: String, timeZone: String = TimeZone.current.identifier, weather: Weather? = nil) {
        self.city = city; self.region = region; self.country = country; self.timeZone = timeZone; self.weather = weather
    }

    init(profile: Profile, here: TimeZone = .current) {
        self.init(city: profile.city, region: profile.region, country: profile.country)
        if let explicit = TimeZone(identifier: profile.timeZone.trimmingCharacters(in: .whitespaces)) {
            timeZone = explicit.identifier
        } else if let r = TimeZoneResolver.resolve(city: city, region: region, country: country) {
            timeZone = r.identifier
            timeZoneIsGuess = !r.exact
        } else {
            timeZone = isEmpty ? here.identifier : ""
        }
    }

    /// Place and time zone configured on `profile`, or `nil` if the profile has neither.
    static func forProfile(_ profile: Profile) -> LocalFacts? {
        let derived = LocalFacts(profile: profile)
        let hasExplicitZone = TimeZone(identifier: profile.timeZone.trimmingCharacters(in: .whitespaces)) != nil
        return derived.isEmpty && !hasExplicitZone ? nil : derived
    }

    func localTime(_ now: Date = Date()) -> String {
        guard let zone else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.timeZone = zone
        f.dateFormat = "h:mm a 'on' EEEE, MMMM d"
        return f.string(from: now)
    }

    func timeZoneDescription(_ now: Date = Date()) -> String {
        guard let zone else { return "" }
        let name = zone.localizedName(for: zone.isDaylightSavingTime(for: now) ? .daylightSaving : .standard, locale: Locale(identifier: "en_US"))
            ?? zone.identifier
        let hours = Double(zone.secondsFromGMT(for: now)) / 3600
        let offset = hours == hours.rounded() ? String(format: "%+d", Int(hours)) : String(format: "%+.1f", hours)
        return "\(name) (UTC\(offset))"
    }

    func weatherSentence() -> String? {
        guard let w = weather else { return nil }
        var s = "\(w.summary), about \(Int(w.temperature.rounded()))\(w.unit)"
        if let hi = w.high, let lo = w.low { s += " (high \(Int(hi.rounded())), low \(Int(lo.rounded())))" }
        return s
    }

    /// The facts block for prompts.
    func promptBlock(_ now: Date = Date()) -> String {
        var lines: [String] = []
        if zone != nil { lines.append("Local time: \(localTime(now)) · \(timeZoneDescription(now))") }
        if !place.isEmpty { lines.insert("Based in: \(place)", at: 0) }
        if let w = weatherSentence() { lines.append("Weather today: \(w)") }
        return lines.joined(separator: "\n")
    }
}

extension LocalFacts.Weather {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = (try? c.decode(String.self, forKey: .summary)) ?? "mild"
        temperature = (try? c.decode(Double.self, forKey: .temperature)) ?? 0
        high = try? c.decode(Double.self, forKey: .high)
        low = try? c.decode(Double.self, forKey: .low)
        unit = (try? c.decode(String.self, forKey: .unit)) ?? "°C"
        fetchedAt = (try? c.decode(Date.self, forKey: .fetchedAt)) ?? .distantPast
    }
}

extension LocalFacts {

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(city: (try? c.decode(String.self, forKey: .city)) ?? "",
                  region: (try? c.decode(String.self, forKey: .region)) ?? "",
                  country: (try? c.decode(String.self, forKey: .country)) ?? "",
                  timeZone: (try? c.decode(String.self, forKey: .timeZone)) ?? "",
                  weather: try? c.decode(Weather.self, forKey: .weather))
        timeZoneIsGuess = (try? c.decode(Bool.self, forKey: .timeZoneIsGuess)) ?? false
    }
}

/// Today's weather from Open-Meteo: a geocoding lookup by city name, then the forecast.
enum WeatherService {
    struct Place: Equatable {
        var latitude: Double
        var longitude: Double
        var timeZone: String?
        var countryCode: String?
    }

    static func fetch(for facts: LocalFacts, session: URLSession = .shared) async throws -> LocalFacts {
        guard !facts.city.isEmpty else { return facts }
        var geo = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        geo.queryItems = [.init(name: "name", value: facts.city), .init(name: "count", value: "10"),
                          .init(name: "language", value: "en"), .init(name: "format", value: "json")]
        var geoReq = URLRequest(url: geo.url!)
        geoReq.timeoutInterval = 10
        let (geoData, geoResp) = try await session.data(for: geoReq)
        if let http = geoResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LLMError.http(http.statusCode, "Weather geocoding failed")
        }
        guard let place = bestPlace(geoData, region: facts.region, country: facts.country) else { return facts }
        let fahrenheit = usesFahrenheit(country: facts.country, code: place.countryCode)
        var forecast = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        forecast.queryItems = [
            .init(name: "latitude", value: String(place.latitude)), .init(name: "longitude", value: String(place.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            .init(name: "forecast_days", value: "1"), .init(name: "timezone", value: "auto"),
        ]
        if fahrenheit { forecast.queryItems?.append(.init(name: "temperature_unit", value: "fahrenheit")) }
        var forecastReq = URLRequest(url: forecast.url!)
        forecastReq.timeoutInterval = 10
        let (data, forecastResp) = try await session.data(for: forecastReq)
        if let http = forecastResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LLMError.http(http.statusCode, "Weather forecast failed")
        }
        var out = facts
        // The geocoder knows the city's zone; it only replaces one we had to guess.
        if let tz = place.timeZone, out.zone == nil || out.timeZoneIsGuess {
            out.timeZone = tz
            out.timeZoneIsGuess = false
        }
        out.weather = parseForecast(data, unit: fahrenheit ? "°F" : "°C")
        return out
    }

    /// The geocoder's best match, preferring one in the profile's country and region.
    static func bestPlace(_ data: Data, region: String, country: String) -> Place? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]], !results.isEmpty else { return nil }
        let wantISO = Places.countryCode(country)
        let expandedRegion = Places.subdivision(region, country: wantISO)?.name ?? region
        func countryMatches(_ r: [String: Any]) -> Bool {
            if let wantISO, let code = r["country_code"] as? String {
                return code.caseInsensitiveCompare(wantISO) == .orderedSame
            }
            guard !country.isEmpty, let v = r["country"] as? String else { return false }
            return v.localizedCaseInsensitiveContains(country) || country.localizedCaseInsensitiveContains(v)
        }
        func regionMatches(_ r: [String: Any]) -> Bool {
            guard !expandedRegion.isEmpty, let admin = r["admin1"] as? String else { return false }
            return admin.localizedCaseInsensitiveContains(expandedRegion) || expandedRegion.localizedCaseInsensitiveContains(admin)
        }
        let ranked = results.sorted { a, b in
            func score(_ r: [String: Any]) -> Int {
                (countryMatches(r) ? 2 : 0) + (regionMatches(r) ? 1 : 0)
            }
            return score(a) > score(b)
        }
        let r = ranked[0]
        guard let lat = r["latitude"] as? Double, let lon = r["longitude"] as? Double else { return nil }
        return Place(latitude: lat, longitude: lon, timeZone: r["timezone"] as? String, countryCode: r["country_code"] as? String)
    }

    static func parseForecast(_ data: Data, unit: String, now: Date = Date()) -> LocalFacts.Weather? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = obj["current"] as? [String: Any],
              let temp = (current["temperature_2m"] as? NSNumber)?.doubleValue else { return nil }
        let code = (current["weather_code"] as? NSNumber)?.intValue ?? -1
        let daily = obj["daily"] as? [String: Any]
        let high = ((daily?["temperature_2m_max"] as? [Any])?.first as? NSNumber)?.doubleValue
        let low = ((daily?["temperature_2m_min"] as? [Any])?.first as? NSNumber)?.doubleValue
        return LocalFacts.Weather(summary: describe(code), temperature: temp, high: high, low: low, unit: unit, fetchedAt: now)
    }

    static func usesFahrenheit(country: String, code: String?) -> Bool {
        let c = country.lowercased().trimmingCharacters(in: .whitespaces)
        return code == "US" || ["us", "usa", "united states", "united states of america", "america"].contains(c)
    }

    /// WMO weather interpretation codes, in words you'd say.
    static func describe(_ code: Int) -> String {
        switch code {
        case 0: "clear skies"
        case 1: "mostly clear"
        case 2: "partly cloudy"
        case 3: "overcast"
        case 45, 48: "foggy"
        case 51, 53, 55: "drizzly"
        case 56, 57, 66, 67: "freezing rain"
        case 61: "light rain"
        case 63: "rainy"
        case 65: "heavy rain"
        case 71, 73, 75, 77: "snowing"
        case 80, 81, 82: "rain showers"
        case 85, 86: "snow showers"
        case 95: "thunderstorms"
        case 96, 99: "thunderstorms with hail"
        default: "mild"
        }
    }
}
