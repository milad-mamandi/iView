import Foundation
import Observation

/// Persisted snapshot of the Mac's time zone before iView switched it for a session,
/// so it can be restored on stop or after an unexpected exit.
struct SavedTimeZone: Codable, Equatable, Sendable {
    var originalTimeZone: String
    var autoTimeZoneWasActive: Bool
    var appliedTimeZone: String
    var savedAt: Date

    private enum CodingKeys: String, CodingKey {
        case originalTimeZone, autoTimeZoneWasActive, appliedTimeZone, savedAt
    }
}

extension SavedTimeZone {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        originalTimeZone = (try? c.decode(String.self, forKey: .originalTimeZone)) ?? ""
        autoTimeZoneWasActive = (try? c.decode(Bool.self, forKey: .autoTimeZoneWasActive)) ?? false
        appliedTimeZone = (try? c.decode(String.self, forKey: .appliedTimeZone)) ?? ""
        savedAt = (try? c.decode(Date.self, forKey: .savedAt)) ?? .distantPast
    }
}

enum SystemTimeZoneError: LocalizedError, Equatable {
    case invalidTimeZone(String)
    case invalidUsername
    case cancelled
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidTimeZone(let tz): "Invalid time zone: \(tz)"
        case .invalidUsername: "Couldn't determine a valid macOS username for silent helper setup."
        case .cancelled: "Administrator prompt was cancelled."
        case .commandFailed(let detail): detail
        }
    }
}

protocol SystemTimeZoneBackend: Sendable {
    var isLiveHostAllowed: Bool { get }
    func currentTimeZone() -> String
    func isAutoTimeZoneActive() -> Bool
    func isSilentHelperInstalled() async -> Bool
    func apply(timeZone: String) async throws
    func restore(timeZone: String, enableAuto: Bool) async throws
    func installSilentHelper() async throws
    func removeSilentHelper() async throws
}

/// Real macOS implementation using `/usr/local/libexec/iview-timezone` (when configured via sudoers)
/// or an administrator Touch ID / password prompt via `osascript`.
struct MacOSSystemTimeZoneBackend: SystemTimeZoneBackend {
    static let helperPath = "/usr/local/libexec/iview-timezone"
    static let sudoersPath = "/etc/sudoers.d/iview-timezone"
    static let autoPlistPath = "/Library/Preferences/com.apple.timezone.auto.plist"
    static let zoneInfoRoot = "/var/db/timezone/zoneinfo/"

    var isLiveHostAllowed: Bool {
        Store.isStandardRoot && (ProcessInfo.processInfo.environment["IVIEW_SNAPSHOT_DIR"]?.isEmpty ?? true)
    }

    func currentTimeZone() -> String {
        if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime"),
           let range = dest.range(of: "zoneinfo/") {
            let id = String(dest[range.upperBound...])
            if let valid = SystemTimeZoneSync.validateTimeZone(id) { return valid }
        }
        return TimeZone.autoupdatingCurrent.identifier
    }

    func isAutoTimeZoneActive() -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: Self.autoPlistPath)),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return false
        }
        if let active = dict["Active"] as? Bool { return active }
        return (dict["Active"] as? NSNumber)?.boolValue ?? false
    }

    func isSilentHelperInstalled() async -> Bool {
        await Task.detached(priority: .utility) {
            guard Self.isValidOwnedHelperFile() else { return false }
            let result = await Self.runProcess("/usr/bin/sudo", arguments: ["-n", "-l", Self.helperPath])
            return result.status == 0
        }.value
    }

    func apply(timeZone: String) async throws {
        guard let valid = SystemTimeZoneSync.validateTimeZone(timeZone) else {
            throw SystemTimeZoneError.invalidTimeZone(timeZone)
        }
        if await isSilentHelperInstalled() {
            let result = await Self.runProcess("/usr/bin/sudo", arguments: ["-n", Self.helperPath, "set", valid])
            if result.status == 0 {
                NSTimeZone.resetSystemTimeZone()
                return
            }
        }
        let cmd = "/usr/bin/defaults write /Library/Preferences/com.apple.timezone.auto Active -bool NO && /usr/sbin/systemsetup -settimezone '\(valid)'"
        try await Self.runPrivilegedShell(cmd)
        NSTimeZone.resetSystemTimeZone()
    }

    func restore(timeZone: String, enableAuto: Bool) async throws {
        guard let valid = SystemTimeZoneSync.validateTimeZone(timeZone) else {
            throw SystemTimeZoneError.invalidTimeZone(timeZone)
        }
        let autoFlag = enableAuto ? "1" : "0"
        if await isSilentHelperInstalled() {
            let result = await Self.runProcess("/usr/bin/sudo", arguments: ["-n", Self.helperPath, "restore", valid, autoFlag])
            if result.status == 0 {
                NSTimeZone.resetSystemTimeZone()
                return
            }
        }
        var cmd = "/usr/sbin/systemsetup -settimezone '\(valid)'"
        if enableAuto {
            cmd += " && /usr/bin/defaults write /Library/Preferences/com.apple.timezone.auto Active -bool YES"
        }
        try await Self.runPrivilegedShell(cmd)
        NSTimeZone.resetSystemTimeZone()
    }

    func installSilentHelper() async throws {
        let user = NSUserName()
        guard user.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
            throw SystemTimeZoneError.invalidUsername
        }
        let id = UUID().uuidString
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let tmpHelper = tmpDir.appendingPathComponent("iview-tz-\(id).sh")
        let tmpSudoers = tmpDir.appendingPathComponent("iview-tz-\(id).sudoers")
        try Self.helperScript.write(to: tmpHelper, atomically: true, encoding: .utf8)
        let sudoersContent = "\(user) ALL=(root) NOPASSWD: \(Self.helperPath)\n"
        try sudoersContent.write(to: tmpSudoers, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: tmpHelper)
            try? FileManager.default.removeItem(at: tmpSudoers)
        }
        let hPath = tmpHelper.path
        let sPath = tmpSudoers.path
        let cmd = [
            "/usr/sbin/visudo -cf '\(sPath)'",
            "/bin/mkdir -p /usr/local/libexec && /bin/chmod 0755 /usr/local/libexec",
            "/usr/bin/install -o root -g wheel -m 0755 '\(hPath)' '\(Self.helperPath)'",
            "/usr/bin/install -o root -g wheel -m 0440 '\(sPath)' '\(Self.sudoersPath)'",
        ].joined(separator: " && ")
        try await Self.runPrivilegedShell(cmd)
    }

    func removeSilentHelper() async throws {
        try await Self.runPrivilegedShell("/bin/rm -f '\(Self.sudoersPath)' '\(Self.helperPath)'")
    }

    private static let helperScript = """
    #!/bin/sh
    set -eu
    cmd="${1:-}"
    tz="${2:-}"
    case "$tz" in
      *..*) exit 2 ;;
    esac
    printf '%s' "$tz" | /usr/bin/grep -Eq '^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$' || exit 2
    [ -f "/var/db/timezone/zoneinfo/$tz" ] || exit 2
    case "$cmd" in
      set)
        /usr/bin/defaults write /Library/Preferences/com.apple.timezone.auto Active -bool NO
        /usr/sbin/systemsetup -settimezone "$tz" >/dev/null
        ;;
      restore)
        auto="${3:-0}"
        /usr/sbin/systemsetup -settimezone "$tz" >/dev/null
        if [ "$auto" = "1" ]; then
          /usr/bin/defaults write /Library/Preferences/com.apple.timezone.auto Active -bool YES
        fi
        ;;
      *)
        exit 2
        ;;
    esac
    """

    private static func isValidOwnedHelperFile() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: helperPath),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let owner = attrs[.ownerAccountID] as? NSNumber, owner.intValue == 0,
              let perms = attrs[.posixPermissions] as? NSNumber else {
            return false
        }
        let mode = perms.intValue
        // Must be executable by owner and not writable by group or others.
        return (mode & 0o100) != 0 && (mode & 0o022) == 0
    }

    private static func runPrivilegedShell(_ command: String) async throws {
        let script = "on run argv\n  do shell script (item 1 of argv) with administrator privileges\nend run"
        let result = await runProcess("/usr/bin/osascript", arguments: ["-e", script, command])
        guard result.status == 0 else {
            let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if err.contains("(-128)") || err.localizedCaseInsensitiveContains("User canceled") {
                throw SystemTimeZoneError.cancelled
            }
            throw SystemTimeZoneError.commandFailed(err.isEmpty ? "System time zone command failed (status \(result.status))." : err)
        }
    }

    private static func runProcess(_ launchPath: String, arguments: [String]) async -> (status: Int32, stdout: String, stderr: String) {
        await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: launchPath)
            proc.arguments = arguments
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            do {
                try proc.run()
            } catch {
                return (Int32(-1), "", error.localizedDescription)
            }
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (
                proc.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        }.value
    }
}

/// Coordinates switching the Mac's system time zone to match the active profile during a session
/// and restoring the original setting when the session stops (or on next launch after a crash).
@MainActor
@Observable
final class SystemTimeZoneSync {
    @ObservationIgnored var backend: any SystemTimeZoneBackend
    private(set) var activeOverride: SavedTimeZone?

    static var restoreFileURL: URL { Store.root.appendingPathComponent("timezone-restore.json") }

    var savedState: SavedTimeZone? { Store.load(SavedTimeZone.self, from: Self.restoreFileURL) }
    var hasPendingRestore: Bool { savedState != nil }

    init(backend: any SystemTimeZoneBackend = MacOSSystemTimeZoneBackend()) {
        self.backend = backend
        self.activeOverride = Store.load(SavedTimeZone.self, from: Self.restoreFileURL)
    }

    func refreshActiveOverride() {
        activeOverride = savedState
    }

    /// Validates an IANA time zone identifier before passing it to system tools.
    nonisolated static func validateTimeZone(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(".."),
              trimmed.range(of: #"^[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+)*$"#, options: .regularExpression) != nil,
              TimeZone(identifier: trimmed) != nil else { return nil }
        let known = TimeZone.knownTimeZoneIdentifiers.contains(trimmed)
        let onDisk = FileManager.default.fileExists(atPath: MacOSSystemTimeZoneBackend.zoneInfoRoot + trimmed)
        return (known || onDisk) ? trimmed : nil
    }

    /// Switches the system time zone to `targetTimeZone`, persisting the original zone so it can
    /// always be restored. Returns the applied zone if changed, or nil when skipped / already active.
    @discardableResult
    func applyForSession(targetTimeZone: String) async throws -> String? {
        guard backend.isLiveHostAllowed,
              let validTarget = Self.validateTimeZone(targetTimeZone) else { return nil }

        if var existing = savedState,
           Self.validateTimeZone(existing.originalTimeZone) != nil {
            guard existing.appliedTimeZone != validTarget else {
                activeOverride = existing
                return nil
            }
            try await backend.apply(timeZone: validTarget)
            existing.appliedTimeZone = validTarget
            Store.save(existing, to: Self.restoreFileURL)
            activeOverride = existing
            return validTarget
        }

        let current = Self.validateTimeZone(backend.currentTimeZone()) ?? backend.currentTimeZone()
        let auto = backend.isAutoTimeZoneActive()
        guard current != validTarget else { return nil }

        let saved = SavedTimeZone(
            originalTimeZone: current,
            autoTimeZoneWasActive: auto,
            appliedTimeZone: validTarget,
            savedAt: Date()
        )
        Store.save(saved, to: Self.restoreFileURL)
        do {
            try await backend.apply(timeZone: validTarget)
            activeOverride = saved
            return validTarget
        } catch {
            Store.delete(Self.restoreFileURL)
            activeOverride = nil
            throw error
        }
    }

    /// Restores the saved original time zone and automatic-timezone setting if an override is pending.
    @discardableResult
    func restoreIfNeeded() async throws -> String? {
        guard backend.isLiveHostAllowed, let saved = savedState else { return nil }
        guard let target = Self.validateTimeZone(saved.originalTimeZone) else {
            Store.delete(Self.restoreFileURL)
            activeOverride = nil
            return nil
        }
        try await backend.restore(timeZone: target, enableAuto: saved.autoTimeZoneWasActive)
        Store.delete(Self.restoreFileURL)
        activeOverride = nil
        return target
    }

    func isSilentHelperInstalled() async -> Bool {
        await backend.isSilentHelperInstalled()
    }

    func installSilentHelper() async throws {
        try await backend.installSilentHelper()
    }

    func removeSilentHelper() async throws {
        try await backend.removeSilentHelper()
    }
}
