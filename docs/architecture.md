# Architecture

iView is a single Swift package (`Package.swift`). It has one executable target, `iView`, and one test target, `iViewTests`. There are no third-party dependencies, only Apple frameworks and `URLSession`. `scripts/bundle.sh` wraps the binary in `build/iView.app`.

## One binary, eight modes

`Sources/iView/App/main.swift` picks the mode from the command line:

| Invocation | What runs |
|---|---|
| `iView` (or opening the app) | The menu-bar app: overlay, windows, live copilot |
| `iView --mcp` | An MCP server over stdio for Claude and other clients ([mcp.md](mcp.md)). No UI. |
| `iView --replay …` | The replay tool ([tuning.md](tuning.md)). No UI. |
| `iView --eval …` | The regression suite ([tuning.md](tuning.md)). No UI. |
| `iView --import-transcript …` | Imports third-party word-timed transcripts into detection eval cases ([tuning.md](tuning.md)). No UI. |
| `iView --costs` | Prints estimated model and Deepgram costs across saved sessions and `usage.jsonl` ([tuning.md](tuning.md)). No UI. |
| `iView --extract <file>…` | Prints extracted resume text, parsed header facts, and resolved time zone ([development.md](development.md#scripts)). No UI. |
| `iView --audio-check [--play]` | Tests microphone and system-audio capture from the CLI ([development.md](development.md#scripts)). No UI. |

All modes read and write the same data folder ([data-and-privacy.md](data-and-privacy.md)). The running app watches that folder (`DataWatcher`), so changes made by the MCP server show up live. It compares file modification dates against its own writes (`OwnWrites` in `Store.swift`) and reloads only what another process changed, so autosaves during an interview don't trigger reloads.

## Source map

| Folder | Responsibility | Key types |
|---|---|---|
| `App/` | Entry point, root state, settings, hotkeys, logging | `main.swift`, `AppDelegate` + `WindowManager`, `AppState` (core in `AppState.swift`, session lifecycle in `AppState+Session.swift`, stealth and screen analysis in `AppState+Extras.swift`, background profile work in `AppState+Profiles.swift`, attached project folders in `AppState+Projects.swift`), `AppSettings`, `SystemTimeZoneSync`, `HotkeyManager`, `Log`, `BuildInfo`, `Local` |
| `Audio/` | Mic and system-audio capture, resampling, optional recording | `MicCapture`, `SystemAudioTap`, `AudioResampler`, `SessionAudioRecorder` |
| `STT/` | Speech-to-text engines and the transcript | `STTEngine`, `DeepgramEngine`, `AppleSpeechEngine`, `LiveTranscriber`, `Transcript`, `Utterance` |
| `LLM/` | Model providers and the traced client | `LLMProvider`, `AnthropicProvider`, `OpenAIProvider` (+ `Flavor` for xAI, Mistral, DeepSeek, OpenRouter, Ollama), `GeminiProvider`, `LLMClient`, `LLMService`, `FakeLLM`, `LLMUsage` |
| `Context/` | Profiles, document import, project folders, prep, ready answers, location | `Profile`, `ProfileStore`, `Story`, `PrepPack`, `LedgerFact`, `DocumentImporter`, `ProjectContext`/`ProjectImporter`, `PrepGenerator`, `ProfileAutofill`, `ReadyAnswer`/`ReadyAnswers`, `LocalFacts`/`WeatherService` |
| `Copilot/` | The live answer engine | `Copilot`, `QuestionDetector`, `InterviewMode`, `AnswerPrompt`, `PromptLibrary`, `PromptRegistry`, `LedgerBuilder`, `Retriever`, `ScriptParser`, `TeleprompterTracker`, `ArchDiagram` |
| `Screen/` | Screenshots and partial region selection for the vision model | `ScreenCapture`, `ScreenRegion`, `ScreenTask`, `RegionSelector` |
| `Overlay/` | The floating panel and its views | `OverlayPanel`, `OverlayView`, `AnswerCard`, `DiagramBlock`, `TranscriptStrip`, `MarkedTextView`, `StealthCheck` |
| `Windows/` | Regular windows | Settings, Profiles (and the quick-profile sheet), History, Debrief, Insights, Mock setup |
| `History/` | Saved sessions, reports, flags, recovery, QA | `SessionRecord`, `SessionStore`, `SessionFlag`, `AnswerRating`, `ReportGenerator`, `SessionRecovery`, `InterviewSession` (a running session), `RecordedSession` (a past session: record + trace), `DebriefModel`, `CopilotQA` |
| `Trace/` | Per-session event journal | `Tracer`, `Trace`, `TraceEvent`, `TraceValue`, `TraceType`, `TraceTimeline`, `SignalDetector` |
| `Cost/` | Cost tracking and estimates | `PriceBook`, `OpenRouterBilling`, `SessionCost`, `SessionCosts`, `UsageLog` |
| `Tuning/` | Improving the copilot from recorded sessions | `Replayer`, `AnswerJudge`, `EvalCase`, `EvalStore`, `EvalRunner`, `Insights`, `CLI`, `RunReport` / `runBlocking` (`RunSupport.swift`) |
| `Extras/` | Mock interviews | `MockInterviewer` |
| `MCP/` | MCP server and client setup | `MCPServer`, `MCPTools`, `MCPPrompts`, `ConnectorInstaller` |
| `Storage/` | Files, API keys, file watching | `Store`, `Secrets`, `DataWatcher` |

## State

`AppState` (`@MainActor @Observable`) is the root object. It is created once by `AppDelegate`, injected into every SwiftUI view with `.environment(state)`, and owns:

- `settings: AppSettings`. Saved to `settings.json` on every change; hotkeys are re-registered when they change.
- `transcript: Transcript` and `transcriber: LiveTranscriber`.
- `copilot: Copilot`: answers, current answer, mode lock, Story Ledger, teleprompter state. Copilot sees the app only through `CopilotHost` (settings in effect, model client, transcript, `SessionContext`, notices); `AppState` is that host live, and tests use `TestHost`.
- `profiles: ProfileStore`, `sessions: SessionStore`, `mock: MockInterviewer`.
- `localFacts`: place, local time and weather for small talk (refreshed at session start); `overlayPage` selects local facts, introduction or the current answer from a persistent section bar.
- `session: InterviewSession?`: the interview being recorded. It owns the `Tracer`, flags, autosave timers, the audio recorder and settings overrides for that session only (`effectiveSettings` applies them; a mock interview turns auto-answer off this way, without touching saved settings).
- `llm`: a fresh `LLMClient` for the current settings (`LLMService`, or `FakeLLM` with `IVIEW_FAKE_LLM=1`). Tests can override it with `llmOverride`.

Hotkeys and overlay buttons funnel into `AppState.handle(_:)` or methods on `Copilot`.

## The live pipeline

```
 mic ──► MicCapture ──► (echo cancellation) ──► STT engine "me" ─────┐
                                                                     ├─► Transcript ──► onTurnEnd(interviewer) ──► Copilot.onInterviewerTurn
 call app ─► SystemAudioTap (Core Audio process tap) ─► STT engine "interviewer" ┘        │                               │
                                                                                         └─► onText(me) ──► teleprompter    ▼
                                                                         heuristic gate ─► QuestionDetector (fast model) ─► startAnswer
                                                                                                                             │
                                          ┌──────────────── instant line (fast model, ~1 s) ◄───────────────────────────────┤
                                          └──────────────── full script (main or vision model, streamed) ◄─────────────────┘
                                                                         │
                                         Story Ledger update · optional verification · teleprompter tracking · trace events
```

1. **Capture.** There are two independent audio streams, so speakers never need to be separated: the mic is "me", and system audio (everything except iView) is "interviewer". See [audio-and-speech.md](audio-and-speech.md).
2. **Transcribe.** Each stream has its own engine. Engines emit `interim`, `final` and `utteranceEnd` events. `Transcript` assembles utterances and fires `onTurnEnd` when a speaker pauses.
3. **Detect.** On an interviewer turn end, a free heuristic decides whether it's worth a model call. If so, the fast model returns `{needsAnswer, question, mode, isFollowUp}` as JSON. See [copilot.md](copilot.md).
4. **Answer.** `Copilot.startAnswer` cancels any answer still streaming and asks `AnswerPrompt.plan` for the tier (by question type through `ModelRouting`: Fast, Balanced or Deep), model role, prompts (including where you are and the local time) and requests. A matching ready answer is shown at once as the first line. It then streams the plan's instant line (fast model), if any, and the full script (the tier's model, or vision with screenshots) in parallel.
5. **After.** When the answer finishes:
   - invented facts go into the Story Ledger;
   - optional verification runs;
   - the teleprompter follows your speech against the script's points.
6. **Record.** Every step is written to the session trace (see [tracing.md](tracing.md)). The session record is autosaved.

## Session lifecycle

`AppState.startSession(mock:)` creates an `InterviewSession`, which:

1. Creates a `Tracer` and sets `Trace.current`.
2. Writes `session.start` with the build, the settings in effect, prompt version and a profile snapshot.
3. Saves a running `SessionRecord` (`endReason = nil`) and starts autosave (every 30 s, and 3 s after each interviewer turn or flag).

Then `AppState` resets the copilot and starts the transcriber.

Every ending goes through `AppState.endSession(_:)`: `stopSession` calls it with `.completed` once the transcriber has stopped, and a failed start calls it with `.startFailed`. It logs teleprompter coverage, cancels streams, stops the mock interviewer if one is running, then calls `InterviewSession.finish`, which:

1. Stops autosave, detaches and closes the audio recording.
2. Writes `session.stop`.
3. For a completed session: adds automatic flags (`SessionRecord.addSignals`, shared with crash recovery), saves the final record and closes the trace. For a failed start: closes the trace and deletes the record and trace.

`endSession` then generates the coaching report for sessions that deserve one (`SessionRecord.deservesReport`).

Until that's done, `stopping` is true and Start shows "Still saving the last session" instead of starting, so a quick Stop → Start can't mix up the two sessions.

Every session is kept, even an empty one. On launch, `SessionRecovery` finishes sessions whose record is missing or still running and whose trace has no `session.stop`.

## Concurrency

- UI state, `AppState`, `Copilot`, `Transcript`, `LiveTranscriber`, `ProfileStore` and `SessionStore` are `@MainActor`.
- Audio callbacks run on Core Audio threads. They hand buffers to engines through lock-protected slots (`EngineSlot`, `RecorderSlot`) and never touch main-actor state directly.
- `Tracer` writes on its own serial queue and is safe from any thread. `Trace.current` is a lock-protected global.
- Model calls are `AsyncThrowingStream`s consumed in `Task`s. Cancelling the task cancels the HTTP request.
- The language mode is Swift 5 (`swiftLanguageMode(.v5)`), with strict-concurrency warnings treated as things to fix.

## Windows

`WindowManager` (in `AppDelegate.swift`) owns the overlay `OverlayPanel` and lazily created `AppWindow`s for Settings, Profiles & Prep, Session History and Mock Interview.

Every window keeps `sharingType = .none` (enforced via `applyStealth` on panels, sheets, and open/save dialogs), so macOS excludes them from capture. During sessions or when only the overlay is open, the app runs as `.accessory` with no Dock icon or ⌘-Tab entry (switching to `.regular` only while a management window is open outside an interview).
