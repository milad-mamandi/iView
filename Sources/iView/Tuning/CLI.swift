import Foundation

/// Command-line tuning tools, run from the app binary like `--mcp`:
///   iView --replay …   re-run recorded moments with the current code and compare
///   iView --eval …     run the saved test cases (regression suite)
///   iView --costs      estimated cost of every saved session (no model calls)
///   iView --import-transcript …   interviews transcribed elsewhere, as detection test cases (no model calls)
/// Both read the same data folder as the app (`IVIEW_DATA_DIR` to point elsewhere).
enum CLI {
    static let usage = """
    Usage:
      iView --replay <session-id|last|all> [--stage detect|answer|all] [--flagged] [--limit N]
                     [--model role=provider:model]... [--out DIR] [--yes] [--dry-run]
      iView --eval [--kind detection|answer] [--suite NAME] [--limit N] [--from-flags] [--model role=provider:model]... [--out DIR] [--yes] [--dry-run]
      iView --import-transcript <file.json|folder>... [--candidate SPEAKER] [--dry-run]
      iView --costs  estimated cost of every saved session, from its trace and your prices (no model calls)

      --stage    detect (default): re-run question detection on every interviewer turn (cheap: small fast-model calls)
                 answer: regenerate answers and have the main model judge old vs new (2 calls per answer)
      --flagged  only moments you labeled (flags, 👎 ratings)
      --model    e.g. --model main=anthropic:claude-opus-5-5 (roles: fast, main, vision; providers: anthropic, openai, gemini, xai, mistral, deepseek, openrouter, ollama)
      --from-flags  (eval) first turn every labeled flag and 👎 rating into a test case
      --yes      allow more than 10 answer replays or answer cases, or more than 200 detection cases
      --suite    (eval) run imported cases instead of your own: a file name, "transcript" for every import, "reviewed" for reviewed detection labels, or "all"
      --limit    (eval) at most N cases; (replay) at most N answers
      --candidate  (import) the candidate's speaker label in the file (e.g. speaker_1); picked automatically otherwise
      --dry-run  count replay/eval model calls without making them; for imports, print without saving cases

    Environment: IVIEW_DATA_DIR=<folder> (default ~/Library/Application Support/iView), IVIEW_FAKE_LLM=1 (scripted model, no API calls)
    Reports are written to <data folder>/evals/runs/<timestamp>-replay|eval/ (report.md, results.json).
    """

    enum Mode: Equatable { case replay, eval, costs, importTranscript }

    struct Options {
        var mode: Mode = .replay
        var target: String?
        var stage = "detect"
        var kind: String?
        var flagged = false
        var fromFlags = false
        var dryRun = false
        var limit: Int?
        var models: [ModelRole: ModelRef] = [:]
        var out: URL?
        var yes = false
        var suite: String?
        var importing = ImportOptions()
    }

    /// What `--import-transcript` reads.
    struct ImportOptions: Equatable {
        var paths: [String] = []
        /// The candidate's speaker label in every file; picked per file when nil.
        var candidate: String?
        var dryRun = false
    }

    /// Detection cases an eval runs without `--yes` (each is a fast-model call).
    static let detectionCasesWithoutConfirm = 200
    /// Detection cases checked at once.
    static let detectionJobs = 6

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
                o.mode = .replay
                if i + 1 < args.count, !args[i + 1].hasPrefix("--") { o.target = try value(a) } else { o.target = "last" }
            case "--eval":
                o.mode = .eval
            case "--costs":
                o.mode = .costs
            case "--import-transcript":
                o.mode = .importTranscript
                while i + 1 < args.count, !args[i + 1].hasPrefix("--") { o.importing.paths.append(try value(a)) }
                guard !o.importing.paths.isEmpty else { throw UsageError(description: "--import-transcript needs a file or folder") }
            case "--candidate": o.importing.candidate = try value(a)
            case "--dry-run": o.dryRun = true; o.importing.dryRun = true
            case "--suite": o.suite = try value(a)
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
                      !ref[1].isEmpty, let provider = ProviderID(rawValue: ref[0]) else {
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
        runBlocking { await main(args) }
    }

    static func main(_ args: [String]) async -> Int32 {
        let o: Options
        do { o = try parse(args) } catch {
            let msg = "\(error)"
            FileHandle.standardError.write(Data(((msg.isEmpty ? "" : "error: \(msg)\n\n") + usage + "\n").utf8))
            return msg.isEmpty ? 0 : 64
        }
        if o.mode == .importTranscript { return importTranscripts(o.importing) }
        var settings = AppSettings.load()
        if o.mode == .costs { return costs(prices: settings.priceBook) }
        for (role, ref) in o.models { settings.models[role] = ref }
        let llm = LLMService.client(settings: settings)
        let modelsLine = ModelRole.allCases.map { "\($0.rawValue)=\(llm.model($0).provider.rawValue):\(llm.model($0).model)" }.joined(separator: " ")
        print("Data: \(Store.root.path)\nModels: \(modelsLine)\(llm is FakeLLM ? " (FAKE: IVIEW_FAKE_LLM=1)" : "") · prompts \(PromptRegistry.version)")
        do {
            switch o.mode {
            case .eval: return try await eval(o, llm: llm)
            case .replay: return try await replay(o, llm: llm)
            case .costs, .importTranscript: return 0
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            return error is UsageError ? 64 : 1
        }
    }

    /// Prints each saved session's cost (exact where reported, else estimated), newest first, and the total.
    static func costs(prices: PriceBook) -> Int32 {
        let sessions = Store.loadAll(SessionRecord.self, in: "sessions").sorted { $0.startedAt > $1.startedAt }
        print("Data: \(Store.root.path) · built-in prices checked \(PriceBook.checked)\n")
        var total = SessionCost()
        for s in sessions {
            let c = SessionCost(events: Tracer.read(s.id), prices: prices)
            total.add(c)
            let date = s.startedAt.formatted(date: .abbreviated, time: .shortened)
            let line = "\(SessionCost.format(c.total).padding(toLength: 8, withPad: " ", startingAt: 0)) "
                + "\(date) · \(max(1, Int(s.duration / 60))) min · \(s.title)"
            print(line + (Tracer.exists(s.id) ? "" : " (no trace: not costed)"))
        }
        let outside = UsageLog.shared.map { UsageLog.cost($0.url, prices: prices) } ?? SessionCost()
        print("Outside sessions: \(SessionCost.format(outside.total)) for \(SessionCost.count(outside.calls, "call")) "
              + "(profile prep, ready answers, autofill, asking about past sessions, replays)")
        let sessionsTotal = total.total
        total.add(outside)
        print("\nTotal: \(SessionCost.format(total.total)) (sessions \(SessionCost.format(sessionsTotal)) across "
              + "\(SessionCost.count(sessions.count, "session")), outside sessions \(SessionCost.format(outside.total)))")
        print(total.breakdown.split(separator: "\n").dropFirst().map { "  \($0)" }.joined(separator: "\n"))
        print("  \(total.costSourceNote)")
        return 0
    }

    /// Imports transcribed interviews as detection cases (replacing each file's earlier import) and prints
    /// what each gives. Makes no model calls. A file's name is its suite, so a second file with a name already
    /// imported in this run is skipped rather than overwriting the first.
    static func importTranscripts(_ o: ImportOptions) -> Int32 {
        let files = TranscriptImport.files(o.paths)
        guard !files.isEmpty else {
            FileHandle.standardError.write(Data("error: no transcripts found in \(o.paths.joined(separator: ", "))\n".utf8))
            return 1
        }
        print("Data: \(Store.root.path)\(o.dryRun ? " (dry run: nothing saved)" : "")")
        var total = TranscriptImport.Stats()
        var names: Set<String> = []
        var failed = 0
        for url in files {
            let name = TranscriptImport.name(of: url)
            guard names.insert(name).inserted else {
                print("\(url.path): skipped, another file named “\(name)” was imported in this run")
                failed += 1
                continue
            }
            do {
                let imported = try TranscriptImport.load(url, candidate: o.candidate)
                if !o.dryRun { EvalStore.replace(suite: TranscriptImport.suite(name), with: imported.cases) }
                print("\(name) [candidate \(imported.candidate)]: \(imported.stats.line)")
                total.add(imported.stats)
            } catch {
                print("\(name): skipped, \(error.localizedDescription)")
                names.remove(name)
                failed += 1
            }
        }
        let imported = files.count - failed
        print("\nTotal for \(imported) interview\(imported == 1 ? "" : "s")\(failed > 0 ? " (\(failed) skipped)" : ""): \(total.line)")
        if !o.dryRun, imported > 0 {
            let n = total.answer + total.dontAnswer
            print("Saved \(n) detection cases. Run them with: scripts/eval.sh --suite transcript --kind detection --yes "
                  + "(at most \(n) fast-model calls; turns the pre-check skips cost nothing). Add --limit N to sample.")
        }
        return imported == 0 ? 1 : 0
    }

    /// Whether `count` model-backed items need `--yes` first (never for the fake model); says why when they do.
    static func needsConfirmation(_ count: Int, over limit: Int, _ o: Options, _ llm: any LLMClient, _ message: String) -> Bool {
        guard count > limit, !o.yes, !(llm is FakeLLM) else { return false }
        print(message)
        return true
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
        let reviews = EvalStore.reviewedTurns()
        for s in sessions {
            let recorded = RecordedSession.load(s)
            guard recorded.hasTrace else { print("Skipping “\(s.title)”: no trace (recorded before tracing)"); continue }
            used.append(s)
            if o.stage != "answer" {
                let cases = Replayer.detectionCases(recorded, reviews: reviews)
                detection += o.flagged ? cases.filter { $0.expected != nil } : cases
            }
            if o.stage != "detect" { answers += replayer.answerCases(recorded, flaggedOnly: o.flagged) }
        }
        if let limit = o.limit { answers = Array(answers.prefix(limit)) }
        guard !detection.isEmpty || !answers.isEmpty else {
            print(o.flagged ? "Nothing labeled to replay. Flag moments or rate answers 👎 in the debrief, or drop --flagged." : "Nothing to replay.")
            return 0
        }
        let calls = Replayer.detectionCalls(detection) + answers.count * 2
        print("Replaying \(detection.count) interviewer turns and \(answers.count) answers from \(used.count) session(s): about \(calls) model calls.")
        if o.dryRun { return 0 }
        if needsConfirmation(answers.count, over: 10, o, llm,
                             "That's \(answers.count * 2) calls for answers. Re-run with --yes to confirm, or narrow it with --flagged / --limit.")
            || needsConfirmation(Replayer.detectionCalls(detection), over: detectionCasesWithoutConfirm, o, llm,
                                 "That's \(Replayer.detectionCalls(detection)) fast-model calls for detection. Re-run with --yes, or narrow with --flagged.") {
            return 2
        }
        var report = Replayer.Report(sessions: used)
        report.detection = await replayer.replayDetection(detection, jobs: detectionJobs)
        report.answers = await replayer.replayAnswers(answers)
        let dir = try report.write(to: o.out)
        let v = report.detection.map(\.verdict)
        if !detection.isEmpty {
            print("Detection: \(v.filter { $0 == .fixed }.count) fixed, \(v.filter { $0 == .regressed }.count) regressed, \(v.filter { $0 == .stillWrong }.count) still wrong, \(v.filter { $0 == .stillRight }.count) still right, \(v.filter { $0 == .changed }.count) changed (unlabeled), \(v.filter { $0 == .unavailable }.count) unavailable")
        }
        if !answers.isEmpty {
            let w = report.answers.map(\.winner)
            print("Answers: new better \(w.filter { $0 == 2 }.count), original better \(w.filter { $0 == 1 }.count), tie \(w.filter { $0 == nil }.count - report.answers.filter { $0.error != nil }.count), errors \(report.answers.filter { $0.error != nil }.count)")
        }
        print("Report: \(dir.appendingPathComponent("report.md").path)")
        return 0
    }

    static func eval(_ o: Options, llm: any LLMClient) async throws -> Int32 {
        let runner = EvalRunner(llm: llm)
        if o.fromFlags && o.dryRun { print("Dry run counts saved cases; new flags have not been promoted.") }
        if o.fromFlags && !o.dryRun {
            print("Added \(EvalStore.promoteLabels(sessions: loadSessions())) test case(s) from your labels.")
        }
        var cases = EvalStore.all().filter { $0.inSuite(o.suite) }
        let excluded = cases.filter { !$0.isScorable }.count
        cases = cases.filter(\.isScorable)
        if excluded > 0 { print("Excluded \(excluded) cases without a definite label.") }
        if let k = o.kind {
            guard let kind = EvalCase.Kind(rawValue: k) else { throw UsageError(description: "--kind must be detection or answer") }
            cases = cases.filter { $0.kind == kind }
        }
        if let limit = o.limit { cases = Array(cases.prefix(limit)) }
        guard !cases.isEmpty else {
            if let suite = o.suite {
                print("No test cases in suite “\(suite)”. Import transcripts with --import-transcript, or drop --suite to run your own cases.")
            } else {
                print("No test cases yet. Flag moments and rate answers in the debrief, then run with --from-flags (or use Save as test case).")
            }
            return 0
        }
        let answerCount = cases.filter { $0.kind == .answer }.count
        let detectionCount = cases.count - answerCount
        let detectionCalls = cases.filter { $0.kind == .detection && QuestionDetector.automaticDecisionWithoutModel($0.detectionInput) == nil }.count
        print("Running \(cases.count) case(s): \(detectionCount) detection, \(answerCount) answer (approximately \(detectionCalls + answerCount * 2) model calls, \(detectionCount - detectionCalls) free detection skips).")
        if o.dryRun { return 0 }
        if needsConfirmation(answerCount, over: 10, o, llm, "That's \(answerCount * 2) calls for answer cases. Re-run with --yes, or use --kind detection.")
            || needsConfirmation(detectionCalls, over: detectionCasesWithoutConfirm, o, llm,
                                 "That's \(detectionCalls) fast-model calls for detection cases. Re-run with --yes, or sample with --limit N.") {
            return 2
        }
        let previous = EvalStore.lastRun(scoring: cases)
        let results = await runner.run(cases, jobs: detectionJobs)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let dir = try RunReport.write(markdown: EvalRunner.markdown(results, previous: previous), json: enc.encode(results),
                                      kind: "eval", to: o.out)
        for kind in EvalCase.Kind.allCases {
            let r = results.filter { $0.kind == kind }
            guard !r.isEmpty else { continue }
            print("\(kind.rawValue): \(r.filter(\.pass).count)/\(r.count) pass")
        }
        let newlyFailing = results.filter { !$0.pass && previous[$0.caseID] == true }
        let newlyPassing = results.filter { $0.pass && previous[$0.caseID] == false }
        if !previous.isEmpty { print("Since last run: \(newlyPassing.count) now pass, \(newlyFailing.count) now fail") }
        for r in newlyFailing { print("  REGRESSED: \(r.title) — \(r.detail)") }
        print("Report: \(dir.appendingPathComponent("report.md").path)")
        return results.allSatisfy(\.pass) ? 0 : 3
    }
}
