# AGENTS.md

Guidance for coding agents (Claude Code, Codex, Cursor…) working in this repository. Full documentation is in [docs/](docs/README.md).

## What this is

iView is a native macOS (26+) interview copilot. It is a menu-bar app with a stealth overlay. It:

- transcribes the mic ("me") and system audio ("interviewer");
- detects interviewer questions;
- streams first-person scripts tailored to a resume and job description.

It is a single-user, local app that uses the user's own API keys (Anthropic, OpenAI, Gemini, xAI, Mistral, DeepSeek, OpenRouter, Ollama; Deepgram or Apple on-device speech).

It also records every session as a trace, lets the user flag failures, and has tools to replay and evaluate fixes. **Improving the copilot from real interviews is a core workflow:** see [docs/improving.md](docs/improving.md).

## Build, run, test

```bash
swift build                    # debug build
./scripts/test.sh              # ALWAYS use this, not bare `swift test` (it retries a flaky macro-plugin load)
./scripts/bundle.sh            # build/iView.app (release, signed, git commit stamped)
./scripts/run.sh               # bundle and launch
```

- Run tests with the sandbox **disabled**. They use temp folders and localhost listeners.
- All tests must pass before a merge. There are over 300, and they take under 2 seconds once built.
- For key-free runs, use `IVIEW_FAKE_LLM=1` (scripted model), `IVIEW_NO_AUDIO=1` (typed input only) and `IVIEW_DATA_DIR=<tmp>` (scratch data). Launch the binary directly (`build/iView.app/Contents/MacOS/iView`), because `open` drops environment variables.
- The other modes of the same binary are `--mcp` (MCP server on stdio), `--replay …`, `--eval …`, `--import-transcript …` and `--costs` ([docs/tuning.md](docs/tuning.md)), plus `--extract <file>` (what a resume imports as) and `--audio-check [--play]` ([docs/development.md](docs/development.md#scripts)).
- You can't see the screen unless the user grants screen recording. To check UI changes, run with `IVIEW_SNAPSHOT_DIR=<tmp>` (plus the variables above) and read the PNGs it writes ([docs/development.md](docs/development.md#looking-at-the-ui-without-screen-recording)). Verify behavior through tests, the CLI, `--mcp` over stdio, and the data folder.

## Toolchain gotchas (Command Line Tools, no Xcode)

- **Never use `@State`.** Its macro plugin is missing without Xcode. Use `@Local` (`Sources/iView/App/Local.swift`), which is a drop-in replacement. `@Observable`, `@Bindable`, `@Environment` and `@FocusState` are fine.
- **The language mode is Swift 5** with concurrency checking. Fix warnings; don't silence them.
- **SwiftUI `Table` with more than 10 columns** needs `Group { }` around columns and explicit closure parameter types.

## Repository workflow

- After each change, use the existing code-review skill against main, address findings, run the test suite, merge into main, push main to the existing origin, and install the signed bundle in /Applications. Verify the installed build. Do not add remotes.
- Each milestone or feature gets its own branch (`p<N>-<topic>`) off `main`, with **several focused commits** (one logical unit each; the message says why). Then merge into `main` with `git merge --no-ff`.
- Commit only when asked or as part of an agreed milestone. Never commit user data (`~/Library/Application Support/iView`, `evals/`, traces) or keys.
- Update the matching page in `docs/` in the same branch as any behavior change.

## Code map

| Path | What |
|---|---|
| `Sources/iView/App/` | `main.swift` (mode switch), `Snapshot` (window PNGs for UI checks), `AppState` (root `@MainActor @Observable` state; `+Session` lifecycle and flags, `+Extras` stealth and screen, `+Profiles` quick profiles and ready answers, `+Projects` local project context), `AppSettings`, `SystemTimeZoneSync`, hotkeys, `Log`, `Local` |
| `Audio/`, `STT/` | Mic and system-audio capture (permission, device-change listener, `AudioCheck`), Deepgram and Apple engines, `STTKeyterms`, `LiveTranscriber` (with capture health checks), `Transcript`, `TurnJoin` |
| `LLM/` | Providers (raw HTTP + SSE), `LLMClient` (traced `stream` / `complete` / `completeJSON`), `LLMService`, `FakeLLM` |
| `Copilot/` | `Copilot` (detect → answer), `QuestionDetector`, `EarlyCheck`, `InterviewMode` (18 playbooks), `AnswerPrompt`, `PromptLibrary`, `PromptRegistry`, `Retriever` (BM25), `Diagram`, teleprompter |
| `Context/` | `Profile`, `ProfileStore`, `ProjectContext`, `ScreeningFacts`, document import (`DocumentImporter`, `DocxReader`, `PDFText`), `ResumeFacts` (header basics without a model), `TimeZoneResolver`, `PrepGenerator`, `ProfileAutofill`, `ReadyAnswers`, `LocalFacts`/`WeatherService` |
| `History/` | `SessionRecord`/`SessionStore`, `InterviewSession` (running), `RecordedSession` (past: record + trace, one merge rule), flags and ratings, reports, recovery, `DebriefModel`, `CopilotQA` |
| `Trace/` | `Tracer` (JSONL + blobs), `TraceType` constants, `TraceTimeline` (rebuild), `SignalDetector` (automatic flags) |
| `Tuning/` | `Replayer`, `AnswerJudge`, `EvalCase`/`EvalStore`/`EvalRunner`, `TranscriptImport` (outside transcripts → detection cases), `Insights`, `Diagnostics`, `RunSupport`, `CLI` |
| `Cost/` | `PriceBook` (built-in prices + overrides), `SessionCost` (cost of a trace's model calls and Deepgram time), `SessionCosts` (cached per session for History), `UsageLog` (`usage.jsonl`: calls made outside any session) |
| `MCP/` | `MCPServer` (JSON-RPC stdio), `MCPTools` (tools, resources, prompts), `ConnectorInstaller` |
| `Overlay/`, `Windows/` | SwiftUI views: overlay panel (`OverlayStyle` holds its tokens and button styles), `DiagramView`, settings (sidebar of `SettingsPane`s), profiles, history, debrief, insights; shared pieces in `Windows/Components` |
| `Extras/` | Mock interviewer |
| `Storage/` | `Store` (JSON files, `IVIEW_DATA_DIR`), `Secrets` (API keys in `secrets.json`, mode 0600), `DataWatcher` |
| `Tests/iViewTests/` | swift-testing tests |
| `scripts/` | `bundle`, `run`, `test`, `replay`, `eval`, `import-transcripts`, `make-signing-cert` |

Architecture and data flow: [docs/architecture.md](docs/architecture.md).

## Rules that keep things working

- **Model calls** always go through `LLMClient.stream` / `complete` / `completeJSON` with a `purpose:` (and `answerID:` when relevant), so they're traced. Never call a provider's `rawStream` or HTTP directly. Code asks for a role (`fast`, `main`, `vision`), never a model name; live answers choose it through `AnswerTier`/`ModelRouting`.
- **Prompts** live in source as `static` text. Register every prompt that affects output as an `Entry(name:text:file:)` in `PromptRegistry.entries`. Changing a prompt changes `PromptRegistry.version`, which Insights uses to compare builds.
- **Live and replay share prompt building.** Every copilot request (answer, instant line, refine, recap, follow-ups, verify) is built in `AnswerPrompt`, never inline in `Copilot`, so `Replayer` and `EvalRunner` test exactly what runs live.
- **Tracing.** Log copilot-relevant behavior with `Trace.log(TraceType.x, …)`, put large text through `Trace.blob`, and add new types to `TraceType` and [docs/tracing.md](docs/tracing.md).
- **Logging.** Use `Log.info` / `warning` / `error(.category, …)`. **Never** log transcript, prompt or response text or API keys; that content belongs only in the local trace. No `NSLog`; `print` only in the CLI.
- **Persistence.** Every persisted type, nested ones included (`AppSettings`, `AnswerSettings`, `Profile`, `SessionRecord`, `CopilotAnswer`, `Utterance`, `EvalCase`…), decodes tolerantly: `CodingKeys` in the type, `init(from:)` in an extension with `try?` and defaults, `Lossy<T>` for entry-by-entry collections. New fields must not break old files. Add a decoding test (see `CompatibilityTests`).
- **Concurrency.** UI, `AppState`, `Copilot`, `Transcript` and the stores are `@MainActor`. Code used by the CLI, the replayer, MCP replay or audio threads must stay nonisolated. Audio callbacks reach engines only through lock-protected slots.
- **Privacy.** API keys go only in `secrets.json` through `Secrets` (never in settings, logs or traces). Screenshots are never written to disk, and audio only when `recordAudio` is on. Nothing is sent anywhere except the user's chosen providers.
- **Stealth.** Every window keeps `sharingType = .none` (except under `IVIEW_DEBUG_VISIBLE=1`).

## Writing tests

- **Never touch the real data folder.** Tests that use `Store.root` or `Trace.current` go inside the serialized parent suite:
  ```swift
  extension DataFolderTests {
  @MainActor @Suite struct MyTests {
      @Test func x() async throws { useFreshDataDir(); … }
  }
  }
  ```
- **Fixtures and fakes:**
  - `tempTracer()` gives an isolated trace on disk.
  - `TraceBuilder` builds an in-memory trace (`utterance`, `answer`, `add`, `blob`, `timeline`).
  - `FakeLLM(delay: .zero, responder:)` and `scriptedLLM(judge:answer:)` give deterministic models.
  - For the copilot alone, use `TestHost` (see `CopilotHostTests`); for the full app, `AppState()` with `llmOverride` and `transcriber.audioEnabled = false` (see `AppFlowTests`).
- Prefer asserting on traces and saved records over UI.

## Common tasks

Step-by-step recipes are in [docs/development.md](docs/development.md#how-to). They cover adding a provider, an interview mode, a prompt, a setting, a hotkey, a trace event, an automatic signal and an MCP tool.

## Improving the copilot from real sessions

When asked to make the copilot better, start from evidence, not guesses:

1. **Find where it failed.** Use the MCP tools if connected: `get_insights`, `list_flags`, `get_copilot_qa`, `get_session_trace around=mm:ss include_prompts=true`. Otherwise read `~/Library/Application Support/iView/sessions/*.json` and `traces/<id>/trace.jsonl`; the [event reference](docs/tracing.md#event-reference) explains the format.
2. **Locate the cause:**
   - detection (`QuestionDetector.decide`: `prefilter`, `heuristicScore`, `isRepeat`, the fallback);
   - the detector prompt;
   - mode routing or a playbook;
   - `AnswerPrompt`;
   - model choice or latency;
   - speech-to-text.
3. **Make the smallest fix,** with a unit test, and run `scripts/test.sh`.
4. **Prove it on the real moments:**
   - `scripts/replay.sh all --flagged` (detection, cheap);
   - `scripts/replay.sh <id> --flagged --stage answer` (two model calls per answer, so tell the user the count first);
   - `scripts/eval.sh`;
   - for detection changes, the imported interviews: `scripts/import-transcripts.sh transcripts/` then `scripts/eval.sh --suite transcript --kind detection --yes` (one fast-model call per case not skipped free, about 2,000 for the current set, so tell the user the count first).
5. **Report** fixed, regressed and still-wrong counts.
