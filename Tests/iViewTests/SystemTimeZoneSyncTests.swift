import Foundation
import Testing
@testable import iView

private final class FakeTimeZoneBackend: SystemTimeZoneBackend, @unchecked Sendable {
    private let lock = NSLock()
    var isLiveHostAllowed: Bool
    var current: String
    var autoActive: Bool
    var helperInstalled = false
    var applied: [String] = []
    var restored: [(zone: String, auto: Bool)] = []
    var applyError: Error?
    var restoreError: Error?

    init(current: String = "America/New_York", autoActive: Bool = true, isLiveHostAllowed: Bool = true) {
        self.current = current
        self.autoActive = autoActive
        self.isLiveHostAllowed = isLiveHostAllowed
    }

    func currentTimeZone() -> String {
        lock.withLock { current }
    }

    func isAutoTimeZoneActive() -> Bool {
        lock.withLock { autoActive }
    }

    func isSilentHelperInstalled() async -> Bool {
        lock.withLock { helperInstalled }
    }

    func apply(timeZone: String) async throws {
        try lock.withLock {
            if let applyError { throw applyError }
            current = timeZone
            autoActive = false
            applied.append(timeZone)
        }
    }

    func restore(timeZone: String, enableAuto: Bool) async throws {
        try lock.withLock {
            if let restoreError { throw restoreError }
            current = timeZone
            autoActive = enableAuto
            restored.append((timeZone, enableAuto))
        }
    }

    func installSilentHelper() async throws {
        lock.withLock { helperInstalled = true }
    }

    func removeSilentHelper() async throws {
        lock.withLock { helperInstalled = false }
    }
}

@Suite struct SystemTimeZoneValidationTests {
    @Test func validatesIANAIdentifiersAndRejectsUnsafeInputs() {
        for valid in ["Europe/Bucharest", "America/Chicago", "Asia/Tehran", "America/Argentina/Buenos_Aires", "Etc/GMT+5", "UTC"] {
            #expect(SystemTimeZoneSync.validateTimeZone(valid) == valid, "\(valid)")
        }
        #expect(SystemTimeZoneSync.validateTimeZone("  America/New_York  ") == "America/New_York")
        for bad in ["", "America/New_York; rm -rf /", "../etc/passwd", "America/New York", "Fake/Zone", "Europe/../Bucharest"] {
            #expect(SystemTimeZoneSync.validateTimeZone(bad) == nil, "\(bad)")
        }
    }
}

extension DataFolderTests {
@MainActor
@Suite struct SystemTimeZoneSyncTests {
    @Test func macOSBackendNeverTouchesLiveHostUnderTestDataDir() {
        useFreshDataDir()
        #expect(!MacOSSystemTimeZoneBackend().isLiveHostAllowed)
    }

    @Test func applyPersistRefineRestoreAndCrashRecovery() async throws {
        useFreshDataDir()
        let backend = FakeTimeZoneBackend(current: "America/New_York", autoActive: true)
        let sync = SystemTimeZoneSync(backend: backend)

        // Switching to the same zone is a no-op.
        #expect(try await sync.applyForSession(targetTimeZone: "America/New_York") == nil)
        #expect(backend.applied.isEmpty && !sync.hasPendingRestore)

        // Switching to the resume's zone persists original state + applies target.
        let applied = try await sync.applyForSession(targetTimeZone: "Europe/Bucharest")
        #expect(applied == "Europe/Bucharest")
        #expect(backend.applied == ["Europe/Bucharest"])
        #expect(backend.currentTimeZone() == "Europe/Bucharest" && !backend.isAutoTimeZoneActive())
        #expect(sync.activeOverride?.originalTimeZone == "America/New_York")
        #expect(sync.activeOverride?.autoTimeZoneWasActive == true)
        #expect(sync.activeOverride?.appliedTimeZone == "Europe/Bucharest")
        #expect(FileManager.default.fileExists(atPath: SystemTimeZoneSync.restoreFileURL.path))

        // Mid-session refinement updates applied zone while preserving the original Mac zone & auto state.
        let refined = try await sync.applyForSession(targetTimeZone: "America/Chicago")
        #expect(refined == "America/Chicago")
        #expect(sync.activeOverride?.originalTimeZone == "America/New_York")
        #expect(sync.activeOverride?.autoTimeZoneWasActive == true)
        #expect(sync.activeOverride?.appliedTimeZone == "America/Chicago")

        // Simulate crash + relaunch: a fresh SystemTimeZoneSync loads the restore file and restores.
        let relaunched = SystemTimeZoneSync(backend: backend)
        #expect(relaunched.hasPendingRestore)
        let restored = try await relaunched.restoreIfNeeded()
        #expect(restored == "America/New_York")
        #expect(backend.currentTimeZone() == "America/New_York" && backend.isAutoTimeZoneActive())
        #expect(!relaunched.hasPendingRestore)
        #expect(!FileManager.default.fileExists(atPath: SystemTimeZoneSync.restoreFileURL.path))
    }

    @Test func failedApplyRollsBackRestoreFile() async {
        useFreshDataDir()
        let backend = FakeTimeZoneBackend(current: "America/New_York", autoActive: true)
        backend.applyError = SystemTimeZoneError.cancelled
        let sync = SystemTimeZoneSync(backend: backend)

        await #expect(throws: SystemTimeZoneError.cancelled) {
            try await sync.applyForSession(targetTimeZone: "Europe/Bucharest")
        }
        #expect(!sync.hasPendingRestore)
        #expect(sync.activeOverride == nil)
        #expect(!FileManager.default.fileExists(atPath: SystemTimeZoneSync.restoreFileURL.path))
    }

    @Test func corruptRestoreFileIsCleanedUpWithoutCallingBackend() async throws {
        useFreshDataDir()
        try Data("{}".utf8).write(to: SystemTimeZoneSync.restoreFileURL)
        let backend = FakeTimeZoneBackend(current: "America/New_York", autoActive: true)
        let sync = SystemTimeZoneSync(backend: backend)
        #expect(sync.hasPendingRestore)
        #expect(try await sync.restoreIfNeeded() == nil)
        #expect(backend.restored.isEmpty && !sync.hasPendingRestore && sync.activeOverride == nil)
        #expect(!FileManager.default.fileExists(atPath: SystemTimeZoneSync.restoreFileURL.path))
    }
}
}
