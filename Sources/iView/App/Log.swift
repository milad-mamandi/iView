import Foundation
import os

/// App logging. Everything goes to the unified log (subsystem `app.iview`, see Console.app or
/// `log stream --predicate 'subsystem == "app.iview"'`). Warnings and errors are also mirrored to
/// `logs/iview-YYYY-MM-DD.log` in the data folder, kept for 14 days.
///
/// Messages describe what happened, never content: transcripts and prompts only go to the
/// session's local trace, and keys never get logged.
enum Log {
    static let subsystem = "app.iview"

    enum Category: String, CaseIterable {
        case app, audio, stt, llm, copilot, hotkeys, mcp, storage, trace, session
        var logger: Logger { Log.loggers[self]! }
    }

    enum Level: String { case debug, info, warning, error }

    private static let loggers: [Category: Logger] = Dictionary(uniqueKeysWithValues: Category.allCases.map {
        ($0, Logger(subsystem: subsystem, category: $0.rawValue))
    })

    private static let fileQueue = DispatchQueue(label: "app.iview.logfile")
    /// Off under unit tests (so they never touch the real data folder) and with `IVIEW_LOG_FILE=0`.
    nonisolated(unsafe) static var mirrorFiles: Bool = {
        let p = ProcessInfo.processInfo
        let underTests = p.processName.contains("PackageTests") || p.processName == "xctest"
            || p.environment["XCTestConfigurationFilePath"] != nil
        return !underTests && p.environment["IVIEW_LOG_FILE"] != "0"
    }()

    static func debug(_ c: Category, _ message: String) { write(.debug, c, message) }
    static func info(_ c: Category, _ message: String) { write(.info, c, message) }
    static func warning(_ c: Category, _ message: String) { write(.warning, c, message) }
    static func error(_ c: Category, _ message: String) { write(.error, c, message) }

    static func write(_ level: Level, _ c: Category, _ message: String) {
        let logger = c.logger
        switch level {
        case .debug: logger.debug("\(message, privacy: .public)")
        case .info: logger.info("\(message, privacy: .public)")
        case .warning: logger.warning("\(message, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public)")
        }
        guard mirrorFiles, level == .warning || level == .error else { return }
        let line = "\(Tracer.timestamp.string(from: Date())) [\(level.rawValue)] [\(c.rawValue)] \(message)\n"
        fileQueue.async { append(line) }
    }

    static var logsDirectory: URL { Store.dir("logs") }

    static func fileURL(for date: Date = Date()) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return logsDirectory.appendingPathComponent("iview-\(f.string(from: date)).log")
    }

    private static func append(_ line: String) {
        let url = fileURL()
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(line.utf8))
    }

    /// Deletes log files older than `days`.
    static func prune(keepingDays days: Int = 14) {
        fileQueue.async {
            let fm = FileManager.default
            let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
            let urls = (try? fm.contentsOfDirectory(at: logsDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for url in urls where url.pathExtension == "log" {
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                if modified < cutoff { try? fm.removeItem(at: url) }
            }
        }
    }

    /// Waits for pending file writes (tests).
    static func flush() { fileQueue.sync {} }
}

/// Build identity, stamped into Info.plist by scripts/bundle.sh.
enum BuildInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    static var gitCommit: String { Bundle.main.object(forInfoDictionaryKey: "IViewGitCommit") as? String ?? "unknown" }
}
