import Foundation

/// Command-line tuning tools, run from the app binary like `--mcp`:
///   iView --replay …   re-run recorded moments with the current code and compare
///   iView --eval …     run the saved test cases (regression suite)
/// Both read the same data folder as the app (`IVIEW_DATA_DIR` to point elsewhere).
enum CLI {
    static let usage = """
    Usage:
      iView --replay <session-id|last|all> [--stage detect|answer|all] [--flagged] [--limit N]
                     [--model role=provider:model]... [--out DIR] [--yes]
      iView --eval [--kind detection|answer] [--from-flags] [--model role=provider:model]... [--out DIR] [--yes]

      --stage    detect (default): re-run question detection on every interviewer turn (cheap: small fast-model calls)
                 answer: regenerate answers and have the main model judge old vs new (2 calls per answer)
      --flagged  only moments you labeled (flags, 👎 ratings)
      --model    e.g. --model main=anthropic:claude-opus-5-5 (roles: fast, main, vision; providers: anthropic, openai, gemini, ollama)
      --from-flags  (eval) first turn every labeled flag and 👎 rating into a test case
      --yes      allow more than 10 answer replays (each costs two model calls)

    Environment: IVIEW_DATA_DIR=<folder> (default ~/Library/Application Support/iView), IVIEW_FAKE_LLM=1 (scripted model, no API calls)
    Reports are written to <data folder>/evals/runs/<timestamp>-replay|eval/ (report.md, results.json).
    """

    struct Options {
        var target: String?
        var stage = "detect"
        var kind: String?
        var flagged = false
        var fromFlags = false
        var limit: Int?
        var models: [ModelRole: ModelRef] = [:]
        var out: URL?
        var yes = false
    }

    struct UsageError: LocalizedError, CustomStringConvertible {
        var description: String
        var errorDescription: String? { description }
    }

    static func parse(_ args: [String]) throws -> Options {
        var o = Options()
        var i = 0
        func value(_ flag: String) throws -> String {
            i += 1
            guard i < args.count else { throw UsageError(description: "\(flag) needs a value") }
            return args[i]
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--replay":
                if i + 1 < args.count, !args[i + 1].hasPrefix("--") { o.target = try value(a) } else { o.target = "last" }
            case "--eval": break
            case "--stage":
                o.stage = try value(a)
                guard ["detect", "answer", "all"].contains(o.stage) else { throw UsageError(description: "--stage must be detect, answer or all") }
            case "--kind": o.kind = try value(a)
            case "--flagged": o.flagged = true
            case "--from-flags": o.fromFlags = true
            case "--yes", "-y": o.yes = true
            case "--limit":
                guard let n = Int(try value(a)), n > 0 else { throw UsageError(description: "--limit needs a positive number") }
                o.limit = n
            case "--out": o.out = URL(fileURLWithPath: (try value(a) as NSString).expandingTildeInPath, isDirectory: true)
            case "--model":
                let spec = try value(a)
                let parts = spec.split(separator: "=", maxSplits: 1).map(String.init)
                let ref = parts.count == 2 ? parts[1].split(separator: ":", maxSplits: 1).map(String.init) : []
                guard parts.count == 2, let role = ModelRole(rawValue: parts[0]), ref.count == 2,
                      let provider = ProviderID(rawValue: ref[0]) else {
                    throw UsageError(description: "--model expects role=provider:model, e.g. main=anthropic:claude-opus-5-5")
                }
                o.models[role] = ModelRef(provider: provider, model: ref[1])
            case "--help", "-h": throw UsageError(description: "")
            default: throw UsageError(description: "Unknown option \(a)")
            }
            i += 1
        }
        return o
    }

    /// Runs synchronously (the async work happens off the main thread) and returns the exit code.
    static func run(_ args: [String]) -> Int32 {
        final class Box: @unchecked Sendable { var code: Int32 = 0 }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.code = await main(args)
            done.signal()
        }
        done.wait()
        return box.code
    }

    static func main(_ args: [String]) async -> Int32 {
        let o: Options
        do { o = try parse(args) } catch {
            let msg = "\(error)"
            FileHandle.standardError.write(Data(((msg.isEmpty ? "" : "error: \(msg)\n\n") + usage + "\n").utf8))
            return msg.isEmpty ? 0 : 64
        }
        var settings = AppSettings.load()
        for (role, ref) in o.models { settings.models[role] = ref }
        let llm = LLMService.client(settings: settings)
        let modelsLine = ModelRole.allCases.map { "\($0.rawValue)=\(llm.model($0).provider.rawValue):\(llm.model($0).model)" }.joined(separator: " ")
        print("Data: \(Store.root.path)\nModels: \(modelsLine)\(llm is FakeLLM ? " (FAKE: IVIEW_FAKE_LLM=1)" : "") · prompts \(PromptRegistry.version)")
        do {
            if args.contains("--eval") { return try await EvalRunner(llm: llm).runCLI(o) }
            return try await replay(o, llm: llm)
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    static func loadSessions() -> [SessionRecord] {
        Store.loadAll(SessionRecord.self, in: "sessions").filter { !$0.inProgress }.sorted { $0.startedAt > $1.startedAt }
    }

    static func select(_ target: String, from all: [SessionRecord]) throws -> [SessionRecord] {
        switch target.lowercased() {
        case "last":
            guard let s = all.first(where: { Tracer.exists($0.id) }) ?? all.first else { throw UsageError(description: "No finished sessions in \(Store.root.path)") }
            return [s]
        case "all": return all
        default:
            let matches = all.filter { $0.id.uuidString.lowercased().hasPrefix(target.lowercased()) }
            guard !matches.isEmpty else { throw UsageError(description: "No session matches \(target)") }
            guard matches.count == 1 else { throw UsageError(description: "\(target) matches \(matches.count) sessions; use more of the id") }
            return matches
        }
    }

    static func replay(_ o: Options, llm: any LLMClient) async throws -> Int32 {
        let sessions = try select(o.target ?? "last", from: loadSessions())
        let replayer = Replayer(llm: llm, adjustSettings: { [models = o.models] s in for (r, m) in models { s.models[r] = m } })
        var detection: [Replayer.DetectionCase] = []
        var answers: [Replayer.AnswerCase] = []
        var used: [SessionRecord] = []
        for s in sessions {
            let tl = TraceTimeline.load(s.id)
            guard !tl.events.isEmpty else { print("Skipping “\(s.title)”: no trace (recorded before tracing)"); continue }
            used.append(s)
            if o.stage != "answer" {
                let cases = Replayer.detectionCases(tl, record: s)
                detection += o.flagged ? cases.filter { $0.expected != nil } : cases
            }
            if o.stage != "detect" { answers += replayer.answerCases(tl, record: s, flaggedOnly: o.flagged) }
        }
        if let limit = o.limit { answers = Array(answers.prefix(limit)) }
        guard !detection.isEmpty || !answers.isEmpty else {
            print(o.flagged ? "Nothing labeled to replay. Flag moments or rate answers 👎 in the debrief, or drop --flagged." : "Nothing to replay.")
            return 0
        }
        let calls = Replayer.detectionCalls(detection) + answers.count * 2
        print("Replaying \(detection.count) interviewer turns and \(answers.count) answers from \(used.count) session(s): about \(calls) model calls.")
        if answers.count > 10 && !o.yes && !(llm is FakeLLM) {
            print("That's \(answers.count * 2) calls for answers. Re-run with --yes to confirm, or narrow it with --flagged / --limit.")
            return 2
        }
        var report = Replayer.Report(sessions: used)
        report.detection = await replayer.replayDetection(detection)
        report.answers = await replayer.replayAnswers(answers)
        let dir = try report.write(to: o.out)
        let v = report.detection.map(\.verdict)
        if !detection.isEmpty {
            print("Detection: \(v.filter { $0 == .fixed }.count) fixed, \(v.filter { $0 == .regressed }.count) regressed, \(v.filter { $0 == .stillWrong }.count) still wrong, \(v.filter { $0 == .stillRight }.count) still right, \(v.filter { $0 == .changed }.count) changed (unlabeled)")
        }
        if !answers.isEmpty {
            let w = report.answers.map(\.winner)
            print("Answers: new better \(w.filter { $0 == 2 }.count), original better \(w.filter { $0 == 1 }.count), tie \(w.filter { $0 == nil }.count - report.answers.filter { $0.error != nil }.count), errors \(report.answers.filter { $0.error != nil }.count)")
        }
        print("Report: \(dir.appendingPathComponent("report.md").path)")
        return 0
    }
}
