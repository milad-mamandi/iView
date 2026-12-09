import Foundation

/// Runs async work from synchronous code (the CLI entry point, a synchronous MCP tool call) and
/// waits for the result. The work runs off the calling thread, so it must not need that thread.
func runBlocking<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
    let box = BlockingResult<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await work()
        done.signal()
    }
    done.wait()
    return box.value!
}

/// Holds `runBlocking`'s result; written once by the task, read after the semaphore.
private final class BlockingResult<T>: @unchecked Sendable { var value: T? }

/// A replay or eval run's output folder: `evals/runs/<yyyyMMdd-HHmmss>-<kind>/` with
/// `report.md` and `results.json`.
enum RunReport {
    static func folder(kind: String, override: URL? = nil) -> URL {
        if let override { return override }
        let runs = Store.dir("evals").appendingPathComponent("runs", isDirectory: true)
        let base = "\(stamp())-\(kind)"
        var url = runs.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = runs.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        return url
    }

    @discardableResult
    static func write(markdown: String, json: Data, kind: String, to override: URL? = nil) throws -> URL {
        let dir = folder(kind: kind, override: override)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try markdown.write(to: dir.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
        try json.write(to: dir.appendingPathComponent("results.json"), options: .atomic)
        return dir
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}
