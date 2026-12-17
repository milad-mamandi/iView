import Foundation

/// Plain Codable JSON files under ~/Library/Application Support/iView.
/// Audio and screenshots are never written here.
enum Store {
    private static let rootLock = NSLock()
    nonisolated(unsafe) private static var _root: URL?

    /// Data folder. `IVIEW_DATA_DIR` overrides it (tests, or a separate sandbox of profiles).
    static var root: URL {
        get {
            rootLock.withLock {
                if let existing = _root { return existing }
                let url: URL
                if let custom = ProcessInfo.processInfo.environment["IVIEW_DATA_DIR"], !custom.isEmpty {
                    url = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
                } else {
                    url = standardRoot
                }
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
                _root = url
                return url
            }
        }
        set {
            rootLock.withLock {
                try? FileManager.default.createDirectory(at: newValue, withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: newValue.path)
                _root = newValue
            }
        }
    }

    /// ~/Library/Application Support/iView, the data folder when nothing overrides it.
    static let standardRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("iView", isDirectory: true)

    /// True when `root` is the user's real data folder (not `IVIEW_DATA_DIR` or a test's temp folder).
    static var isStandardRoot: Bool { root.standardizedFileURL.path == standardRoot.standardizedFileURL.path }

    static func dir(_ name: String) -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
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
            OwnWrites.shared.note(url)
        } catch {
            Log.error(.storage, "Failed to save \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do { return try decoder.decode(T.self, from: data) } catch {
            Log.error(.storage, "Failed to decode \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    static func loadAll<T: Decodable>(_ type: T.Type, in dirName: String) -> [T] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir(dirName), includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.compactMap { load(T.self, from: $0) }
    }

    @discardableResult
    static func delete(_ url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: url)
            OwnWrites.shared.note(url)
            return true
        } catch {
            Log.error(.storage, "Failed to delete \(url.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }

    /// Wipes every profile, session, setting and API key (`secrets.json` lives here too).
    @discardableResult
    static func deleteAll() -> Bool {
        do {
            if FileManager.default.fileExists(atPath: root.path) {
                try FileManager.default.removeItem(at: root)
            }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            return true
        } catch {
            Log.error(.storage, "Failed to delete all data: \(error.localizedDescription)")
            return false
        }
    }
}

/// Remembers this process's own writes to the data folder, so the folder watcher can tell them
/// apart from changes made by another process (the MCP server under Claude, the CLI).
final class OwnWrites: @unchecked Sendable {
    static let shared = OwnWrites()
    private let lock = NSLock()
    /// File path → modification date right after our write (`distantPast` after our delete).
    private var written: [String: Date] = [:]

    func note(_ url: URL) {
        let path = url.standardizedFileURL.path
        let date = Store.modificationDate(path) ?? .distantPast
        lock.withLock { written[path] = date }
    }

    func isOwn(_ path: String, _ date: Date?) -> Bool {
        lock.withLock { written[path] == (date ?? .distantPast) }
    }
}

extension Store {
    static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// Modification dates of the files the app reloads on outside changes (settings, usage, projects, profiles, sessions).
    static func watchedFiles() -> [String: Date] {
        var out: [String: Date] = [:]
        let settings = root.appendingPathComponent("settings.json").standardizedFileURL.path
        if let d = modificationDate(settings) { out[settings] = d }
        let usage = (UsageLog.shared?.url ?? root.appendingPathComponent("usage.jsonl")).standardizedFileURL.path
        if let d = modificationDate(usage) { out[usage] = d }
        let projects = ProjectContext.fileURL.standardizedFileURL.path
        if let d = modificationDate(projects) { out[projects] = d }
        for name in ["profiles", "sessions"] {
            let urls = (try? FileManager.default.contentsOfDirectory(at: dir(name), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for url in urls where url.pathExtension == "json" {
                let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                out[url.standardizedFileURL.path] = d
            }
        }
        return out
    }

    /// Paths that changed between two snapshots because of another process, not this one.
    static func externalChanges(from old: [String: Date], to new: [String: Date]) -> Set<String> {
        var changed = Set<String>()
        for path in Set(old.keys).union(new.keys) where old[path] != new[path] {
            if !OwnWrites.shared.isOwn(path, new[path]) { changed.insert(path) }
        }
        return changed
    }

    /// Writes every byte of `data` to an open file descriptor, retrying on `EINTR`.
    @discardableResult
    static func writeAllPOSIX(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, !raw.isEmpty else { return true }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                offset += n
            }
            return true
        }
    }

    /// Atomically writes `data` to `target` via a new `0o600` temp file (no world-readable window).
    static func writePrivateAtomic(_ data: Data, to target: URL, tempPrefix: String? = nil) throws {
        let dir = target.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(tempPrefix ?? target.lastPathComponent)-\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let ok = writeAllPOSIX(fd, data)
        let writeErr = ok ? 0 : (errno != 0 ? errno : EIO)
        let closeErr = close(fd) == 0 ? 0 : (errno != 0 ? errno : EIO)
        if !ok || closeErr != 0 {
            unlink(tmp.path)
            throw POSIXError(POSIXErrorCode(rawValue: writeErr != 0 ? writeErr : closeErr) ?? .EIO)
        }
        guard rename(tmp.path, target.path) == 0 else {
            let err = errno != 0 ? errno : EIO
            unlink(tmp.path)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }
}
