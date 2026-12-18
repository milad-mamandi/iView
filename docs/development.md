# Development

## Toolchain

- macOS 26+ on Apple silicon, Swift 6 from the **Command Line Tools**. There is no Xcode project and full Xcode isn't required.
- The package targets `.macOS("26.0")` with `swiftLanguageMode(.v5)`. Fix concurrency warnings rather than suppressing them.
- There are no third-party dependencies. Frameworks are linked in `Package.swift`: AppKit, Carbon, ScreenCaptureKit, Speech, CoreAudio, AVFAudio, PDFKit, Network.

### Command Line Tools quirks

1. **`@State` doesn't compile.** In the macOS 27 SDK it is a macro whose plugin ships only with Xcode. Use `@Local` (`App/Local.swift`) instead; it behaves the same. `@Observable`, `@Bindable`, `@Environment` and `@FocusState` work.
2. **The swift-testing macro plugin sometimes fails to load** ("plugin for module 'TestingMacros' not found") when the test target recompiles. `scripts/test.sh` loads the plugin explicitly when it is installed in the Command Line Tools testing subdirectory, and retries on that error. Always run tests through it.
3. **Tests need the sandbox off** when run by an agent. They write to temp folders and start local network listeners.

## Scripts

| Script | Does |
|---|---|
| `scripts/bundle.sh` | `swift build -c release`, assembles `build/iView.app` (Info.plist, git commit stamp), signs it with "iView Local Signing" if present, otherwise ad hoc. `CONFIG=debug` for a debug build. |
| `scripts/make-signing-cert.sh` | Creates the self-signed "iView Local Signing" identity in your login keychain, once, so privacy permissions survive rebuilds |
| `scripts/run.sh` | Quits the running app, bundles, opens it |
| `scripts/install.sh` | Quits the running app, bundles, replaces `/Applications/iView.app` with the new build, opens it |
| `scripts/test.sh` | `swift test` with the TestingMacros retry; passes arguments through (e.g. `--filter TraceTests`) |
| `scripts/replay.sh`, `scripts/eval.sh`, `scripts/import-transcripts.sh` | Bundle, then `iView --replay` / `--eval` / `--import-transcript` ([tuning.md](tuning.md)). `SKIP_BUILD=1` skips the build. |

Two diagnostic modes of the binary (`Tuning/Diagnostics.swift`) help with field reports:

- `iView --extract [--full] <file>…` prints what importing each file gives: the text, and the name, headline, place and time zone read from it. Nothing is saved. Use it on a resume that imports badly.
- `iView --audio-check [--play] [seconds]` reports what the microphone and the system audio tap deliver (the tap uses its own aggregate device with no physical input channels) (`AudioCheck`). Run from a terminal, permission is the terminal's; the in-app **Check audio** button runs it as iView.

## Environment variables

| Variable | Effect |
|---|---|
| `IVIEW_DATA_DIR=<folder>` | Use another data folder (scratch runs, demos) |
| `IVIEW_FAKE_LLM=1` | `FakeLLM` instead of real providers: no keys, no cost |
| `IVIEW_NO_AUDIO=1` | No mic or system audio; sessions run on typed input |
| `IVIEW_DEBUG_VISIBLE=1` | Windows become visible to screen capture (screenshots and demos) |
| `IVIEW_LOG_FILE=0` | Don't mirror warnings and errors to `logs/` |
| `IVIEW_SNAPSHOT_DIR=<folder>` | Render every window to PNGs in that folder, then quit (see below) |

Run the binary directly to pass them, because `open` doesn't forward environment variables:

```bash
IVIEW_DATA_DIR=/tmp/iview-demo IVIEW_FAKE_LLM=1 IVIEW_NO_AUDIO=1 build/iView.app/Contents/MacOS/iView
```

### Looking at the UI without screen recording

`IVIEW_SNAPSHOT_DIR` renders iView's own windows straight from their views, so it needs no Screen Recording permission. It writes the overlay (empty, with answers, at minimum size, with a tooltip at the top and the bottom), every Profiles section, the New Profile sheet, a text-area alignment check, every Settings section, Profiles & Prep and Session History, then quits. With a scratch `IVIEW_DATA_DIR` it first adds a sample profile and records a short typed session. Use it to check UI changes:

```bash
IVIEW_SNAPSHOT_DIR=/tmp/iview-shots IVIEW_DATA_DIR=/tmp/iview-snap IVIEW_FAKE_LLM=1 IVIEW_NO_AUDIO=1 \
  "$(swift build --show-bin-path)/iView"
```

Materials that the window server draws (the overlay's blur, sidebar vibrancy and Liquid Glass) don't appear: the overlay is drawn on a dark backdrop, and sidebar labels and translucent sidebars can come out blank. Judge those in the running app.

## Tests

There are over 300 swift-testing tests in `Tests/iViewTests/`:

| File | Covers |
|---|---|
| `LLMParsingTests` | SSE parsing, request bodies and usage capture for each provider; JSON extraction; traced streams |
| `TranscriptTests` | Deepgram message parsing and model choice, utterance assembly, prompt formatting |
| `ContextTests` | HTML and JSON-LD job-page import, plain text and RTF import, tolerant profile and prep decoding, fact markers |
| `ResumeImportTests` | DOCX headers, text boxes and tables (an in-memory ZIP, and one made by `textutil`), PDF ligature and broken punctuation repair, scanned-PDF CPU OCR, resume header facts, time zones from places, model fallback when a key is missing |
| `CopilotTests` | Trivial-turn filter and one-word questions, live-coding/drawing heuristics, when early checks are due (`EarlyCheck`, with sentences a check cut off), classifier decoding, script points and stages, teleprompter, BM25 retrieval, similarity, ledger sentence extraction |
| `DiagramTests` | `ArchDiagram` parsing (all 6 shapes, chained arrows, keyword inference), cycle-safe layout, adaptive widths, vertical deep-pipeline orientation, ASCII formatting |
| `HotkeyTests` | Clash-free `⌃⌥` defaults, macOS/Chrome clash detection, mouse button and F-key validation, `disabledHotkeys`, CGEvent modifier conversion and mouse matching |
| `ScreenTests`, `ExtrasTests`, `HistoryTests` | Screenshot encoding, sRGB adaptive compression (`fast`/`balanced`/`high`), multi-display `displayLocalRect`, and tasks; the stealth comparison; session Markdown and tolerant report decoding |
| `ProvidersRoutingTests`, `ReadyAnswerTests` | Provider flavors and endpoints (OpenRouter's reasoning setting for fast requests), model tiers by question type; weather parsing, live and matched ready answers, phases, autofill and the quick-profile flow |
| `MCPTests` | MCP protocol, profile tools (screening facts too), connector installer, data watcher |
| `TurnJoinTests` | Unfinished-sentence rule (with the period rule), held interviewer turns (joined, re-armed by interim text, ended, ended with the session, reset) |
| `TranscriptImportTests` | Transcript formats, candidate choice, live turn splitting and timing, labels, early-check counts, stable case IDs, suites, the import CLI, comparing with earlier eval runs |
| `TraceTests`, `SessionTraceTests` | Tracer durability, timeline rebuild, signal rules, recovery, record compatibility, debrief model, audio recorder |
| `AppFlowTests` | A whole session through the real `AppState` with `FakeLLM` and no audio |
| `SystemTimeZoneSyncTests` | Time zone identifier validation, apply/refine/restore persistence, rollback, and crash recovery |
| `DetectionTests` | Every `Detection` outcome of `QuestionDetector.decide` (asking for more is never a repeat; what counts as asking for more; question parts), its input rules, trace round-trips (old traces too), and live/replay parity |
| `ProvidersRoutingTests` (`AnswerPlanTests`) | `AnswerPrompt.plan`: tiers, the instant-line rule, refine on the answer's own model, replayed follow-up tiers |
| `InterviewSessionTests` | A session's single ending: saved once with its flags, or deleted after a failed start |
| `CopilotHostTests` | Copilot through its host port (`TestHost`), with no `AppState`: early answers kept, rewritten from a finished or still-streaming draft, a short second part still updating the early answer, Answer now mid-turn, delayed re-checks, no re-check without a question in the new speech, at most 8 checks a turn |
| `RecordedSessionTests` | The record + trace merge rule, and the conversation as live saw it at a moment |
| `TranscriberTests`, `SilenceWatchTests` | Engine fallback at start and mid-session, a missing Deepgram key, silence tracing, and a mock whose start fails |
| `TuningTests` | Prompt registry (question rules in every system prompt; the AI-tools and one-line quiz playbooks; no creativity level may invent personal facts; screening facts in the brief), QA digest and report, Insights, replay, judge, evals, CLI parsing, MCP improvement tools |

**Rules for tests that touch global state.**

- Never use the real data folder.
- Anything that reads or writes `Store.root` or sets `Trace.current` must live inside `DataFolderTests` (declared in `MCPTests.swift`), which is `.serialized`:
  ```swift
  extension DataFolderTests {
  @MainActor @Suite struct MyTests {
      @Test func something() async throws {
          useFreshDataDir()          // first line: a new empty temp data folder
          …
      }
  }
  }
  ```
- Tests that only need a trace on disk can use `tempTracer()` (`TraceTests.swift`), which writes to a temp folder and needs no global state.
- Build traces in memory with `TraceBuilder` (`SessionTraceTests.swift`). It provides `utterance`, `answer`, `add`, `blob` and `timeline`.
- Use `FakeLLM(delay: .zero, responder:)` or `scriptedLLM(judge:answer:)` (`TuningTests.swift`) for deterministic model output. In `AppState` tests, set `app.llmOverride` and `app.transcriber.audioEnabled = false`.
- Test transcription without audio through fake engines: `LiveTranscriber.engines` with `FakeEngines` and `useAudioDevices = false` (`TranscriberTests.swift`).
- Test copilot behaviour without the app through `TestHost` (`CopilotHostTests.swift`), the second `CopilotHost` adapter: set its settings, model, transcript and `SessionContext`, and call `host.copilot()`.
- Unit-test logging never writes files; `Log.mirrorFiles` is off under tests.

## Conventions

- **Branches and commits.** Each milestone gets its own branch (`p<N>-<topic>`) off `main`. Make several focused commits (one logical unit each, with a message explaining why), then merge into `main` with `--no-ff` and push `main` to the existing origin (do not add remotes). Make sure `scripts/test.sh` passes before merging. See the milestones table in the [README](../README.md#milestones).
- **Persistence.** Persisted types decode tolerantly, nested ones included: declare `CodingKeys` in the type and write `init(from:)` in an extension (which keeps the memberwise initializer), falling back to defaults with `try?`, so older files keep loading. Use `Lossy<T>` to decode collections entry by entry. Never rename a stored key without a fallback.
- **Main actor.** UI, `AppState` and the stores are `@MainActor`. Anything used by the CLI, the replayer or audio threads must stay nonisolated (`Replayer`, `QuestionDetector`, `AnswerPrompt`, `Transcript.format`, `Detection`).
- **Model calls** go through `LLMClient.stream` / `complete` / `completeJSON` with a `purpose` (and `answerID` when there is one). Never call providers directly.
- **Tracing.** New behavior that affects what the copilot does should be traced with a `TraceType` constant. Large text goes through `Trace.blob(...)`.
- **Logging.** Use `Log`, never `print` (except CLI output) or `NSLog`. Never log transcript, prompt or response text, or keys.
- **Prompts** live in source and are registered in `PromptRegistry` (see below).
- **Settings.** New `AppSettings` fields need a default, a line in the tolerant decoder, UI in the matching `SettingsPane` section of `SettingsView` (add search keywords for it), and a row in [user-guide.md](user-guide.md#settings-reference).
- **UI.** Regular windows use grouped `Form`s and native controls; switch sections with a sidebar (`NavigationSplitView`) or `SectionTabs`, never a `TabView` whose tabs can overflow into a menu. The overlay uses the tokens and button styles in `OverlayStyle.swift` (`OV`, `.chip`, `.iconButton`, `.chipMenu`, `.segmentTab(selected:)`), so its controls share consistent height, shape and hover state. Overlay controls use `.tip` for accessibility hints without drawing hover popups over the script. Hover there uses `.onHoverAlways`, which keeps working while another app is active. Sidebar rows use `.sidebarText()` (fixed label colors) because the vibrant sidebar styles drew dark-on-dark in iView's windows. Multi-line text uses `TextArea` (framed, focus ring, aligned placeholder), not a bare `TextEditor`, except inside grouped forms; an empty section shows an `EmptySection` with its actions. iView is an accessory app with its own main menu (`AppDelegate.setUpMainMenu`): without it, ⌘C/⌘V/⌘Z never reach text fields. `WindowManager.refreshDockPresence` puts it in the Dock while a regular window is open, never during a session.
- **Docs.** Update the matching page in `docs/` in the same branch as the change.

## How to…

**Add an LLM provider.**
- If it speaks the OpenAI chat API, add an `OpenAIProvider.Flavor` (base URL, max-tokens key, whether it accepts `stream_options` and `reasoning_effort`, and whether it takes OpenRouter's `reasoning` object) plus a `ProviderID` and `SecretKey` case, and map it in `LLMService.provider(for:)`.
- Otherwise:
1. Implement `LLMProvider` (`stream`, `listModels`) with a static `parse(_:usage:)` for its SSE payloads.
2. Add a `ProviderID` case and a `SecretKey` if it needs a key.
3. Wire it into `LLMService.provider(for:)` and the Providers and Models settings.
4. Add parsing tests with recorded payloads.

**Add an interview mode.**
1. Add an `InterviewMode` case with `label`, `definition` (for the classifier) and `playbook`.
2. It is registered automatically as `mode.<name>`.
3. Give it its `defaultTier` (the answer tier under automatic routing; `deep` gets more tokens and effort), and decide `getsInstantLine` (an instant line or matching ready answer while it streams) and `isDoubleChecked` (verification). All three are in `InterviewMode`; nothing else lists modes.
4. Update the mode count and lists in README.md, AGENTS.md, docs/user-guide.md, docs/copilot.md and docs/tuning.md.

**Add or change a prompt.**
1. Keep the text in a `static let` (or a static computed property) near where it's used.
2. Add an `Entry(name:text:file:)` to `PromptRegistry.entries`. Build its requests in `AnswerPrompt` if it's part of live answering, so replay and evals use the same code.
3. Check it with `scripts/replay.sh last --flagged` and `scripts/eval.sh`.

The prompt version changes automatically, so Insights can compare before and after.

**Add a trace event.**
1. Add a constant to `TraceType` and log it with `Trace.log`.
2. If it matters for review, teach `TraceTimeline`, `DebriefModel.isSystemEvent`, `CopilotQA.digestItems` or `SignalDetector` about it.
3. Document it in [tracing.md](tracing.md#event-reference).

**Add an automatic signal.**
1. Add a rule to `SignalDetector.flags(in:)` with a stable signal name, a category, and an entry in `descriptions`.
2. Add a threshold to `Thresholds` if needed.
3. Write a test with `TraceBuilder`, and add a row in [tracing.md](tracing.md#automatic-signals).

**Add a hotkey action.**
1. Add a `HotkeyAction` case with a `label` and a default in `AppSettings.defaultHotkeys`.
2. Handle it in `AppState.handle`.

Existing users get the default automatically, because the decoder fills in missing actions.

**Add an MCP tool.**
1. Add a definition to `MCPTools.definitions`, with a JSON schema whose `required` keys exist in `properties` (a test checks this) and annotations (`readOnly`, `additive` or `editing`).
2. Add a case in `MCPTools.call`.
3. Write a test in a `DataFolderTests` suite, and add a row in [mcp.md](mcp.md#tools).

## Releasing a build for daily use

```bash
./scripts/bundle.sh
./scripts/install.sh
```

Re-run **Add to Claude Desktop** if the path changed. With the local signing identity, macOS keeps your privacy permissions.
