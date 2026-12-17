import Foundation
import Security

/// API keys, kept apart from the JSON settings file.
enum SecretKey: String, CaseIterable, Identifiable {
    case anthropic, openai, gemini, xai, mistral, deepseek, openrouter, deepgram
    var id: String { rawValue }
    var label: String {
        switch self {
        case .anthropic: "Anthropic API key"
        case .openai: "OpenAI API key"
        case .gemini: "Google Gemini API key"
        case .xai: "xAI API key"
        case .mistral: "Mistral API key"
        case .deepseek: "DeepSeek API key"
        case .openrouter: "OpenRouter API key"
        case .deepgram: "Deepgram API key"
        }
    }

    /// The model provider this key belongs to (nil for Deepgram).
    var provider: ProviderID? { ProviderID.allCases.first { $0.secretKey == self } }
}

/// What `secrets.json` holds.
struct SecretsFile: Codable, Equatable {
    /// `SecretKey.rawValue` → key. Plain strings, not `SecretKey`, so keys written by a newer
    /// version (a provider this build doesn't know) survive being read and saved again.
    var keys: [String: String] = [:]
    /// The one-time copy from the Keychain (earlier versions) is done; never touch the Keychain again.
    var keychainImported = false
    var needsBackup = false

    enum CodingKeys: String, CodingKey { case keys, keychainImported }
}

extension SecretsFile {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.keys) {
            let entries = try c.decode([String: Lossy<String>].self, forKey: .keys)
            keys = entries.compactMapValues(\.value)
            needsBackup = keys.count != entries.count
        }
        keychainImported = (try? c.decode(Bool.self, forKey: .keychainImported)) ?? false
    }
}

/// API keys live in `secrets.json` in the data folder, readable only by the user (mode 0600).
/// Not the Keychain: with a self-signed, rebuilt app every read asked for the login password.
/// Every mode of the binary (app, CLI, MCP server) reads the same file. Reads are cached until
/// the file's modification date changes, so a key saved by another process is still seen at once.
enum Secrets {
    static var fileURL: URL { Store.root.appendingPathComponent("secrets.json") }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: (path: String, modified: Date, inode: UInt64, size: UInt64, file: SecretsFile)?
    nonisolated(unsafe) private static var reportedUnreadable: Date?

    static func get(_ key: SecretKey) -> String? {
        let file = lock.withLock { load() ?? SecretsFile() }
        return file.keys[key.rawValue].flatMap { $0.isEmpty ? nil : $0 }
    }

    @discardableResult
    static func set(_ key: SecretKey, _ value: String?) -> Bool {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return update { $0.keys[key.rawValue] = trimmed.isEmpty ? nil : trimmed }
    }

    /// Removes every key (Delete All Data), here and any an earlier version left in the Keychain.
    static func removeAll() {
        update { $0 = SecretsFile(keys: [:], keychainImported: true) }
        if Store.isStandardRoot { SecretKey.allCases.forEach(LegacyKeychain.delete) }
    }

    /// The saved file; an empty one when there is none yet.
    static func read() -> SecretsFile {
        lock.withLock { load() ?? SecretsFile() }
    }

    /// Copies keys saved by earlier versions out of the login Keychain, then deletes them there.
    /// Runs at the start of every mode (app, CLI, MCP) until it has completed once. A lookup the user
    /// denied (or a locked Keychain) leaves the import pending, so that key is tried again next launch.
    /// Only for the real data folder: a scratch `IVIEW_DATA_DIR` or a test must not take (and remove)
    /// the real keys.
    static func importFromKeychainOnce() {
        guard Store.isStandardRoot else { return }
        let existing = lock.withLock { load() }
        guard let existing else {
            Log.warning(.storage, "Skipping Keychain import because secrets.json could not be read")
            return
        }
        guard !existing.keychainImported else { return }
        var found: [SecretKey: String] = [:]
        var failed = false
        for key in SecretKey.allCases {
            switch LegacyKeychain.get(key) {
            case .found(let value): found[key] = value
            case .missing: break
            case .failed: failed = true
            }
        }
        let saved = update { file in
            for (key, value) in found where (file.keys[key.rawValue] ?? "").isEmpty { file.keys[key.rawValue] = value }
            file.keychainImported = !failed
        }
        guard saved else { return } // keep them in the Keychain until the file holds them
        for key in found.keys { LegacyKeychain.delete(key) }
        if !found.isEmpty { Log.info(.storage, "Moved \(found.count) API key(s) from the Keychain to secrets.json") }
        if failed { Log.warning(.storage, "Some API keys couldn't be read from the Keychain; will try again next launch") }
    }

    // MARK: File access (call with `lock` held)

    /// nil when the file exists but can't be read or decoded (and logs that once per change of the file).
    private static func load() -> SecretsFile? {
        let path = fileURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            cache = nil
            return SecretsFile() // no file yet
        }
        let modified = attrs[.modificationDate] as? Date ?? .distantPast
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        if let cache, cache.path == path, cache.modified == modified, cache.inode == inode, cache.size == size {
            return cache.file
        }
        do {
            let file = try Store.decoder.decode(SecretsFile.self, from: Data(contentsOf: fileURL))
            cache = (path, modified, inode, size, file)
            return file
        } catch {
            cache = nil
            if reportedUnreadable != modified {
                reportedUnreadable = modified
                Log.error(.storage, "Can't read secrets.json: \(error.localizedDescription)")
            }
            return nil
        }
    }

    private static func withCrossProcessLock<T>(_ body: () -> T) -> T {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let lockPath = dir.appendingPathComponent(".secrets.lock").path
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return body() }
        flock(fd, LOCK_EX)
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        return body()
    }

    /// Applies `change` and saves. A file that can't be read is moved aside first
    /// (`secrets.json.unreadable-<uuid>`) so its keys can still be recovered by hand.
    @discardableResult
    private static func update(_ change: (inout SecretsFile) -> Void) -> Bool {
        lock.withLock {
            withCrossProcessLock {
                var file: SecretsFile
                if let loaded = load() {
                    if loaded.needsBackup {
                        let aside = fileURL.appendingPathExtension("unreadable-" + UUID().uuidString)
                        guard let original = try? Data(contentsOf: fileURL),
                              writePrivateFile(original, at: aside.path) == 0 else {
                            Log.error(.storage, "Unable to preserve damaged credentials")
                            return false
                        }
                    }
                    file = loaded
                } else {
                    let aside = fileURL.deletingLastPathComponent()
                        .appendingPathComponent("secrets.json.unreadable-\(UUID().uuidString)")
                    guard (try? FileManager.default.moveItem(at: fileURL, to: aside)) != nil else {
                        Log.error(.storage, "Not saving API keys: secrets.json can't be read or moved aside")
                        return false
                    }
                    _ = chmod(aside.path, 0o600)
                    Log.warning(.storage, "Moved an unreadable secrets.json aside as \(aside.lastPathComponent)")
                    file = SecretsFile()
                }
                change(&file)
                return write(file)
            }
        }
    }

    /// Writes through a 0600 temp file renamed into place, so the keys are never briefly readable by others.
    private static func write(_ file: SecretsFile) -> Bool {
        let tmp = fileURL.deletingLastPathComponent().appendingPathComponent(".secrets-\(UUID().uuidString).tmp")
        do {
            let data = try Store.encoder.encode(file)
            let err = writePrivateFile(data, at: tmp.path)
            guard err == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
            guard rename(tmp.path, fileURL.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            cache = nil
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            Log.error(.storage, "Failed to save secrets.json: \(error.localizedDescription)")
            return false
        }
    }

    /// Creates a new 0600 file exclusively and writes all bytes, avoiding any world-readable window.
    private static func writePrivateFile(_ data: Data, at path: String) -> Int32 {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return errno != 0 ? errno : EIO }
        let ok = Store.writeAllPOSIX(fd, data)
        let writeErr = ok ? 0 : (errno != 0 ? errno : EIO)
        let closeErr = close(fd) == 0 ? 0 : (errno != 0 ? errno : EIO)
        if !ok || closeErr != 0 {
            unlink(path)
            return writeErr != 0 ? writeErr : closeErr
        }
        return 0
    }
}

/// Where earlier versions kept the keys; used only to move them out (`Secrets.importFromKeychainOnce`)
/// and to clear leftovers (`Secrets.removeAll`).
private enum LegacyKeychain {
    static let service = "com.local.iview"

    enum Lookup { case found(String), missing, failed }

    static func get(_ key: SecretKey) -> Lookup {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        switch SecItemCopyMatching(query as CFDictionary, &out) {
        case errSecSuccess:
            guard let data = out as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else { return .missing }
            return .found(value)
        case errSecItemNotFound: return .missing
        default: return .failed // denied, cancelled, locked
        }
    }

    static func delete(_ key: SecretKey) {
        SecItemDelete(baseQuery(key) as CFDictionary)
    }

    private static func baseQuery(_ key: SecretKey) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key.rawValue]
    }
}
