import Foundation

/// Plain Codable JSON files under ~/Library/Application Support/iView.
/// Audio and screenshots are never written here.
enum Store {
    /// Data folder. `IVIEW_DATA_DIR` overrides it (tests, or a separate sandbox of profiles).
    static var root: URL = {
        let url: URL
        if let custom = ProcessInfo.processInfo.environment["IVIEW_DATA_DIR"], !custom.isEmpty {
            url = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            url = base.appendingPathComponent("iView", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func dir(_ name: String) -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static func save<T: Encodable>(_ value: T, to url: URL) {
        do {
            let data = try encoder.encode(value)
            try data.write(to: url, options: .atomic)
        } catch {
            Log.error(.storage, "Failed to save \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do { return try decoder.decode(T.self, from: data) } catch {
            Log.error(.storage, "Failed to decode \(url.lastPathComponent): \(error)")
            return nil
        }
    }

    static func loadAll<T: Decodable>(_ type: T.Type, in dirName: String) -> [T] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir(dirName), includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.compactMap { load(T.self, from: $0) }
    }

    static func delete(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    /// Wipes every profile, session and setting (API keys are removed separately).
    static func deleteAll() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
}
