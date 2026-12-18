# Tracing and logging

The code is in `Sources/iView/Trace/` and `Sources/iView/App/Log.swift`.

There are two separate channels:

| | Trace | Log |
|---|---|---|
| Purpose | Exactly what happened in one interview, so it can be reviewed and replayed | Operational problems with the app (launch, permissions, storage, failures) |
| Contains content? | Yes: transcript, prompts, responses (local only) | Never; events only |
| Where | `traces/<session>/trace.jsonl` + `blobs/` | Unified log (subsystem `app.iview`) + `logs/iview-YYYY-MM-DD.log` |

## Trace format

Each session gets an append-only JSON Lines file. Every line is one `TraceEvent`:

```json
{"t":"2026-12-01T14:03:41.512Z","ms":65512,"type":"detect.result","answerID":null,
 "data":{"action":"answered","question":"How would you shard the users table?","mode":"systemDesign","ms":812,"utterance":"…"}}
```

| Field | Meaning |
|---|---|
| `t` | ISO-8601 time with milliseconds |
| `ms` | Milliseconds since the session started |
| `type` | Event type (see the reference below) |
| `answerID` | The answer the event belongs to, if any |
| `data` | Event fields (`TraceValue`: string, number, bool, null, array, object) |

Large text is stored once in `blobs/<hash>.txt`, where the hash is the first 12 bytes of SHA-256 as hex. Events reference the hash. This covers system prompts, message transcripts, responses, answer texts and the profile snapshot, so the big system prompt is written once per session rather than once per call.

**Durability.** `Tracer` writes each event on a serial queue and flushes immediately. On reopen it starts on a fresh line, and readers skip a line cut short by a crash. Reading is `Tracer.read(id)` / `Tracer.parse(data)`; blobs come from `Tracer.blob(id, hash)`.

**Writing from code.** Anything without access to `AppState` uses the global:

```swift
Trace.log(TraceType.answerRefine, answerID: id, ["instruction": .string(text), "previous": Trace.blob(previous)])
```

`Trace.current` is set at Start and cleared at Stop. Between sessions, calls do nothing.

Work done for a past session (its coaching report, Copilot QA) runs inside `Trace.into(session:start:)`, which reopens that session's trace and makes it `Trace.current` for that task only (a `@TaskLocal`). Its model calls land in the right session, so they count toward its cost, even while another session is running. A call made with no trace at all (profile prep, autofill, replays) is appended to `usage.jsonl` instead (`UsageLog`: purpose, model and token counts only), so every call is counted exactly once.

**Live cost.** `Tracer` also keeps the cost-relevant events (`session.*`, `stt.engine`, `llm.*`, without prompt and response hashes) in memory; `InterviewSession.costEvents` feeds them to `SessionCost` for the overlay's running estimate.

## Event reference

| Type | Fields | Written by |
|---|---|---|
| `session.start` | `version`, `commit`, `settings` (JSON string), `language`, `mock`, `promptVersion`, `prompts` (name → hash), `profileID`, `profileName`, `role`, `company`, `profile` (blob), optional `projectNames` and `projects` (blob) | `InterviewSession.init` |
| `session.stop` | `reason` (`completed`, `startFailed`, `interrupted`), `utterances`, `answers`, `flags`, `error`, `recovered` | Stop, start failure, recovery |
| `stt.final` | `utterance`, `speaker` (`me` or `interviewer`), `text` (the new chunk) | `Transcript.apply` |
| `stt.turnEnd` | `utterance`, `speaker`, `text` (full), `start`, `end`, `manual` | `Transcript.apply`, `addManual` |
| `stt.turnHeld` | `utterance`, `speaker`, `waitMs` | `Transcript.apply`: the engine ended an interviewer turn mid-sentence, so it waits `waitMs` for more speech. More `stt.final` events on the same utterance mean the interviewer went on. |
| `stt.engine` | `defaultInputTransport` at capture start and route restart (Bluetooth, built-in, USB or other), `state` (`started`, `stopped`, `fallback`, `lost`, `reconnected`, `error`, `systemAudioFailed`, `languageChanged`, `captureRestarted`, `audioProblem`), `engine`, `mic`, `systemAudio`, `stt`, `from`, `language`, `keyterms` (count passed at start), `error`, `speaker` and `reason` (restarts), `problem` (`systemAudioDenied`, `systemAudioSilent`, `tapRestarted`, `tapDead`, `micVoiceProcessing`, `micSilent`, `micRestart`, `interviewerQuiet`, `interviewerPermission`, `restartLoop.*`) | `LiveTranscriber` |
| `audio.silent` | `speaker`, `state` (`silent` with `since` and `neverHeard`, `resumed` with `seconds`) | Silence watch (after the silent-channel setting, default 45 s) |
| `audio.start` | `speaker`, `file`, `start` | `SessionAudioRecorder` |
| `detect.skip` | `utterance`, `reason` (`autoAnswerOff`, `userStreamActive`, `trivial`, `lowScore`), `score`, `force` | `Copilot.onInterviewerTurn` |
| `detect.call` | `force`, `utterance`, `early` (a check while the turn is still going), optional `candidateInterim` | `Copilot.detect` |
| `detect.result` | `action` (`answered`, `noQuestion`, `similarToLast`, `emptyTranscript`, `superseded`), `force`, `utterance`, `ms`, `needsAnswer`, `question`, `mode`, `isFollowUp`, optional `continuesPreviousQuestion`, `answer`, `early`, optional `splitTurnUpdate`; at the end of a turn answered early, `earlyAnswer` and `earlyOutcome` (`kept`, `updated`, `replaced`) | `Copilot.detect` |
| `detect.error` | `error`, `force`, `utterance`, `ms`, `answer` and `question` (the fallback answer, if any) | `Copilot.detect` |
| `llm.call` | `call`, `purpose`, `role`, `provider`, `model`, `system` (blob), `messages` (blob), `images`, `maxTokens`, `effort`, `minimalLatency` | `LLMClient.stream` |
| `llm.first` | `call`, `ttftMs` | `LLMClient.stream` |
| `llm.done` | `call`, `purpose`, `model`, `ttftMs`, `totalMs`, `chars`, `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheWriteTokens`, `stopReason`, `servedModel`, optional `cost` (provider-reported USD) and `generationID`, `response` (blob) | `LLMClient.stream` |
| `llm.error` / `llm.cancelled` | As `llm.done`, plus `error`; no `response` | `LLMClient.stream` |
| `llm.cost` | `call`, `generationID`, `cost`, optional `inputTokens`, `outputTokens`, `cacheReadTokens` (post-cancel OpenRouter generation cost lookup) | `LLMClient.stream` |
| `answer.start` | `kind`, `mode`, `question`, `isFollowUp`, `trigger` (`auto`, `early`, `answerNow`, `typed`, `detectFallback`, `screen`, `manual`), `screenshots`, `modeLocked`, `tier`, `model`, optional `walkthroughProject` and `candidateInterim` | `Copilot.startAnswer` |
| `answer.ready` | `prompt`, `live` | `Copilot.startAnswer`, when a prepared Ready Answer matches the question |
| `answer.done` | `chars`, `full` (blob), `instant` (blob), `refinements` | `Copilot.didFinish` |
| `answer.failed` | `error` | Full-answer stream |
| `answer.cancelled` | `supersededBy` or `reason` (`user`, `sessionStop`), `chars`, `instantChars`, `full` (blob) | `Copilot.cancelActiveAnswers`, `Copilot.stopStreaming` |
| `answer.verify` | `ok`, `text` | `Copilot.verify` |
| `answer.refine` | `instruction`, `previous` (blob) | `Copilot.refine` |
| `answer.update` | `question` (as finished), `previous` (blob: the early draft or instant opening, or `null` when a drifted `splitTurn` restarts fresh), `partial` (the draft was still streaming), optional `fromInstant` (`true` when the rewrite continued from `instant`), `splitTurn` (consecutive turn-end update), `mode`, `tier`, `model`, `isFollowUp`, optional `candidateInterim`, `planRebuilt` and `previousTier` | `Copilot.rewriteFromDraft`, when a question answered early grew; `TraceTimeline.answerUpdate(of:)` reads it so replay sends the same draft/opening and rewrite |
| `ui.action` | `action` (`answerNow`, `ask` or `coach` + `text`, `recap`, `followUps`, `askThem`, `projectWalkthrough` + `project`, `addProject` + `name` + `files` + `chars`, `removeProject` + `name`, `clearProjects`, `previous`, `next`, `previousAnswer`, `nextAnswer`, `profileChanged` + `profile`, `modelPreset` + `preset` including `"custom"`, `queueScreenshot` + `region` + `bytes`, `analyzeScreen` + `task` + `captureMode` + `images` + `bytes`, or a hotkey action name), `source` | Copilot entry points, `AppState` (`handle`, `applyModelPreset`, `applyCustomModels`, `queueScreenshot`, `analyzeScreen`, project context actions, profile change) |
| `context.local` | `facts` (place, time zone, weather) | `AppState.refreshLocalFacts` |
| `context.profile` | `profileID`, `profileName`, `profile` (blob) | `Copilot`, when the profile it answers with changes mid-session (a switch or an edit); `TraceTimeline.profile(at:)` reads it so replay uses the same profile |
| `context.directive` | `text` (empty when cleared) | `Copilot.setSessionDirective`, session-only steering; replay reads the active directive at the answer moment |
| `context.project` | `count`, `names`, `projects` (blob) | `Copilot`, when attached `ProjectContext` folders change mid-session; `TraceTimeline.projects(at:)` reads it so replay uses the same project context |
| `teleprompter` | `covered`, `referenced`, `total` | When leaving an answer and at Stop. Total counts text points. Referenced counts covered points plus any others with a confirmed four-word match. Older events use covered for both measures. |
| `notice` | `kind`, `text` | `AppState.show` |
| `flag` | `flag`, `at`, `source`, `category`, `signal`, `note`, `answer`, `utterance` | `AppState.flag` |
| `flag.update` | `flag`, `category`, `note` | `AppState.updateFlag` |

What prompted a decision (`force`, `early`) is written and read by `DetectionTrigger` (`turnEnd`, `earlyCheck`, `answerNow`), and `earlyAnswer` / `earlyOutcome` by `EarlyOutcome`, so no reader matches these fields by hand. The three `detect.*` decision events are written and read by `Detection` (`Detection.trace` and `Detection(event:)`). Readers (`Replayer`, `SignalDetector`, `Insights`, `CopilotQA`, the debrief) decode through it, never by matching `action` strings, and `Detection.describe` gives the human-readable sentence for a recorded decision. A fallback is recognised by its `question` (or, in older traces, its `answer`). `superseded` is not a decision and decodes to nil. A `detect.error` with an `answer` decodes as a fallback answer, including in traces written before the `question` field existed.

The type names are constants in `TraceType`. Use them instead of string literals.

## Reading a trace

`TraceTimeline` rebuilds a session from its events:

- `utterances`, `answers` (with their tier and model), `flags`, `calls` (model calls with timings and tokens);
- `settings` and `profile` (snapshots from `session.start`), and `profile(at:)` / `localFacts(at:)` for a moment;
- `detection(for: answerID)`.

`RecordedSession(record:timeline:)` (or `RecordedSession.load(record)`) joins a saved record with its trace by one rule, and every reader of a past session goes through it: the Debrief, Copilot QA, replay, evals, MCP, the CLI and crash recovery. The rule:

- utterances and answers come from the trace when it has them (complete, millisecond times, survives a crash); answers only the record has are kept, and an older trace's missing tier and model fill in from the record;
- a finished record is authoritative for everything else: profile, settings, flags (review adds and deletes them there), ratings, notes, report and QA;
- an unfinished record (running, or a crash) takes its metadata from `session.start` and adds the trace's manual flags to its own.

`RecordedSession(record:timeline:).record` holds the merged record.

```bash
# quick looks with jq
jq -c 'select(.type=="llm.done") | {purpose:.data.purpose, model:.data.model, ttft:.data.ttftMs, total:.data.totalMs}' trace.jsonl
jq -c 'select(.type|startswith("detect"))' trace.jsonl
```

## Saving and recovery

- **At Start:** a running `SessionRecord` (`endReason: null`) is written immediately.
- **While running:** it is autosaved every 30 s and 3 s after each interviewer turn or flag.
- **At Stop:** the final record (`endReason: "completed"`) gets the automatic flags (`SessionRecord.addSignals`, which recovery uses too). Every session is kept, even one that captured nothing. A session whose start failed is deleted, trace included.
- **On launch:** `SessionRecovery.run` looks only at sessions whose record is missing or still marked running (finished sessions' traces aren't parsed) and rebuilds them from their traces. A completed stop restores completed status and automatic flags. A failed start is discarded. Without a stop, recovery marks the record interrupted and appends `session.stop {reason: interrupted, recovered: true}`.

## Automatic signals

`SignalDetector.flags(in:)` turns trace patterns into `SessionFlag`s with `source: auto` and a stable `signal` name. Thresholds are in `SignalDetector.Thresholds`, and descriptions in `SignalDetector.descriptions`. Five of them come from the user's `AppSettings.autoFlags` (Settings → Automatic Flags), read from the session's own recorded settings: slow first line, slow answer, slow coding or system-design answer, silent-channel length, and the other side's turns. The defaults follow the plan; the rest are fixed.

| Signal | Category | Rule |
|---|---|---|
| `answerNowAfterSkip` | missedQuestion | Answer now within 20 s of an automatic decision that skipped the turn, found no question, or called it a repeat (only with auto-answer on) |
| `answerNowAfterAuto` | wrongQuestion | Answer now within 20 s of an automatic answer |
| `answerNowNoDetection` | missedQuestion | Answer now with no detection in the last 20 s |
| `unansweredQuestion` | missedQuestion | An interviewer turn with heuristic score ≥ 0.6 and a direct candidate-facing prompt and no answer started within 30 s |
| `supersededQuickly` | wrongQuestion | An automatic answer replaced within 5 s |
| `slowDetection` | tooSlow | Detection took more than 2.5 s |
| `slowInstant` | tooSlow | Instant line first token after more than 2 s (adjustable) |
| `slowAnswer` | tooSlow | Full answer first token after more than 4 s. Low-effort and heavier modes (coding, system design, SQL, product, screenshots) have separate settings, both 4 s by default. |
| `refined` | weakAnswer | You asked for a rewrite |
| `answerFailed` / `detectFailed` | other | Model errors |
| `verifierContradiction` | wrongFacts | The verifier didn't say OK |
| `scriptUnused` | weakAnswer | Coverage under 20% of 3 or more points on a spoken answer card while you spoke for 20 s or more |
| `sttLost` / `sttFallback` / `systemAudioFailed` | transcriptError | From `stt.engine` |
| `deadChannel` | transcriptError | A channel never carried sound while the other side spoke for the configured turn count (minimum one), with no later recovery |
| `silentChannel` | transcriptError | A working channel silent for 45 s or more while the other side took at least 2 turns (both adjustable). An established interviewer channel uses at least 120 s or twice the configured silence window, and at least 3 turns unless the configured count is zero. |

Flags of the same category within 15 s are deduplicated.

## Logging

```swift
Log.info(.session, "Session \(id) started")
Log.warning(.stt, "Deepgram unavailable, falling back to on-device")
Log.error(.llm, "\(purpose) call to \(provider):\(model) failed")
```

- **Categories:** `app`, `audio`, `stt`, `llm`, `copilot`, `hotkeys`, `mcp`, `storage`, `trace`, `session`.
- **Destinations:** everything goes to the unified log. Warnings and errors are also appended to `logs/iview-YYYY-MM-DD.log`. Files older than 14 days are pruned at launch.
- **File mirroring is off** under unit tests, and with `IVIEW_LOG_FILE=0`.
- **Never log** transcript text, prompts, responses or keys.

```bash
log stream --predicate 'subsystem == "app.iview"' --level info     # live
log show --last 1h --predicate 'subsystem == "app.iview"'          # recent
tail -f ~/Library/Application\ Support/iView/logs/iview-$(date +%F).log
```

`BuildInfo.gitCommit` is stamped into `Info.plist` (`IViewGitCommit`) by `bundle.sh`, with a `-dirty` suffix for uncommitted changes. It is recorded at launch and in every trace.

The `unansweredQuestion` signal uses a conservative direct-prompt check in addition to the score. It suppresses routine call checks and declarative/rhetorical turns to reduce noisy inferred labels. An Answer now press and explicit user flags still provide independent evidence.
