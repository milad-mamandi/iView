# Tuning tools

This page is the developer reference for the tools that improve the copilot from recorded sessions. For the workflow, see [improving.md](improving.md). The code is in `Sources/iView/Tuning/`, `History/CopilotQA.swift` and `Copilot/AnswerPrompt.swift`.

## Prompt registry and versions

`PromptRegistry.entries` names every prompt piece:

| Name | Defined in |
|---|---|
| `copilot.preamble`, `copilot.questionRules`, `copilot.followUp`, `copilot.instant`, `copilot.refine`, `copilot.questionUpdate`, `copilot.recap`, `copilot.followUps`, `copilot.verify` | `Copilot/AnswerPrompt.swift` |
| `copilot.markers`, `copilot.voice` | `Copilot/PromptLibrary.swift` (`markerRules`, `spokenVoiceRules`) |
| `detector.system`, `detector.answerNow` | `Copilot/QuestionDetector.swift` (`systemPrompt`, `answerNowInstruction`) |
| `prep.system`, `prep.output` | `Context/PrepGenerator.swift` (`coachIntro`, `outputSpec`) |
| `mock.interviewer`, `mock.opening` | `Extras/MockInterviewer.swift` (`interviewerInstructions`, `openingRequest`) |
| `report.system`, `report.output`, `report.ask` | `History/ReportGenerator.swift` (`systemIntro`, `outputSpec`, `askSystem`) |
| `qa.system`, `qa.output` | `History/CopilotQA.swift` (`system`, `outputSpec`) |
| `judge.system`, `judge.compare`, `judge.grade` | `Tuning/AnswerJudge.swift` (`system`, `compareInstruction`, `gradeInstruction`) |
| `creativity.strict` / `.balanced` / `.bold` | `App/Settings.swift` (`Creativity.guidance`) + `PromptLibrary.creativityRules` |
| `mode.<mode>` (18) and `mode.<mode>.followUp` (`technical`, `coding`, `aiCoding`, `debugging`, `systemDesign`) | `Copilot/InterviewMode.swift` (`playbook`, rendered with default answer settings) |

- `PromptRegistry.fingerprints()` maps each name to a hash.
- `PromptRegistry.version` is an 8-character hash over all of them. It changes whenever any prompt changes.
- Each session records both (`session.start`) and stores `promptVersion` in the `SessionRecord`.
- Each `PromptRegistry.Entry` carries its name, text and source file; `PromptRegistry.sourceFile(name)` says where to edit a prompt.

When you add a prompt that affects live answers, register it here. That way its changes show up in Insights and replays.

## Copilot QA

`CopilotQA.generate(model:llm:)` is one call to the main model, with `purpose: qa`.

**Input** is `CopilotQA.digest`: a chronological text view of the session. It includes:

- interviewer turns with their auto-detect decisions;
- each answer with its trigger, mode, timings, tokens, first line and script (truncated);
- what you said next;
- flags, ratings with "needed instead", and system events;
- the targets a fix may name (prompt names, settings, heuristics, code).

**Output** is a `CopilotQAReport`: a summary, scores (detection, latency, answerQuality, transcription), and findings `{category, severity, title, evidence, likelyCause, fixTarget, fixChange}`. It is stored in `SessionRecord.qa`.

`CopilotQA.markdown` renders the findings plus the digest, for "Copy for Claude Code" and the MCP tool `get_copilot_qa`.

## Insights

`Insights.compute(sessions:timeline:)` groups finished sessions by `gitCommit · promptVersion`, newest first. It makes no model calls. Each `InsightsGroup` has:

- session and answer counts;
- flags by category and by signal;
- answer-now, refine and failure counts;
- ratings;
- detection, instant and full time-to-first-token samples, overall and per model;
- token totals.

`per10(n)` normalizes per 10 answers, and `Insights.percentile` gives p50/p90. `Insights.markdown` is the text form, used by MCP `get_insights` and "Copy as Markdown".

## Replay

`Replayer` re-runs recorded moments with the **current** code, prompts and models.

**Detection**

- `Replayer.detectionCases(recordedSession)` makes one case per non-manual interviewer turn (`turnEndCases`), plus one per early check made while a turn was still going (`earlyCheckCases`, `earlyCheck: true`, unlabeled), so the thresholds that start early answers can be judged on real moments. A turn answered early is decided as if that answer weren't there yet, as live does at the turn's end. Each case holds the detection `input` rebuilt exactly as live built it (`QuestionDetector.input` over `RecordedSession.utterances(asOf:)`: the lines finished by the turn's end, and only the words said so far of a line still being spoken), and the original decision (`Detection(event:)`). Turns that arrived with auto-answer off are left out. Early cases pass the early flag and captured candidate interim to the detector. Its label (`expected`) comes from flags:
  - a `missedQuestion` flag, matched by utterance or by being the nearest interviewer turn within 45 s before the flag, means *should answer*;
  - a `supersededQuickly` flag means *should not answer*.
- `decide(_:)` calls `QuestionDetector.decide`, the same call the live copilot makes. `DetectionParityTests` checks that a replay on the same model reproduces every live decision.
- `verdict(original:new:expected:)` returns:
  - `fixed` / `regressed`: the decision changed and now agrees, or no longer agrees, with the label;
  - `stillRight` / `stillWrong`: labeled, and the decision didn't change;
  - `changed` / `same`: unlabeled.

**Answers**

- `Replayer.answerCases(recordedSession, flaggedOnly:)` rebuilds each `.answer`'s prompts with `AnswerPrompt` from:
  - the profile snapshot;
  - the recorded settings, optionally adjusted (for example with `--model`);
  - the ledger as of that moment (`LedgerBuilder`);
  - the conversation up to the moment.

  With `flaggedOnly`, only answers that have a flag or a 👎 rating are included.
- An answer started early and rewritten when the question was finished is replayed as both steps live took: the prompt for the question as first heard, then `AnswerPlan.updateRequest` with the same draft from the trace (`AnswerCase.update`, `request`). Consecutive split-turn updates and early mode/tier upgrades rebuild their prompt at the recorded plan-rebuild moment. Answer context includes the session directive and captured candidate interim.
- `replayAnswers` generates a new answer, then `AnswerJudge.compare` judges old against new. The order is randomized and the swap undone afterwards. The judge uses "what I needed instead" when it was given.

`Replayer.Report` renders `markdown` and `json`, and `write(to:)` saves them to `evals/runs/<yyyyMMdd-HHmmss>-replay/` through `RunReport` (shared with evals; `Tuning/RunSupport.swift`, which also has `runBlocking` for calling async code from the CLI and synchronous MCP tools).

## Evals

An `EvalCase` stores **context, not prompts**, so every run tests the current prompt code. Cases are saved as `evals/cases/<id>.json`.

| Kind | Stored | Pass when |
|---|---|---|
| `detection` | Transcript, interviewer turn, last question, inferred `shouldAnswer`, optional `detectionReview`, `expectedMode` and `expectedQuestion` | The decision matches the effective reviewed or inferred label (and the mode and question match when set; question word overlap ≥ 0.4). Uncertain reviews are unscored. |
| `answer` | Question, mode, follow-up flag, interviewer words, conversation, profile, settings, ledger, `wanted`, `mustInclude`, `mustAvoid`, `baseline` | `AnswerJudge.grade` passes (score ≥ 7 and meets `wanted`), every `mustInclude` phrase is present, and no `mustAvoid` phrase is |

Cases are created three ways:

- the Debrief's "Save as test case" (detection: should or shouldn't answer; answer: needs a 👎 with "needed instead");
- `EvalStore.promoteLabels(sessions:)` / `--from-flags`, which turns every labeled moment into a case once;
- editing the JSON by hand. Adding `mustInclude` / `mustAvoid` is useful;
- importing interviews transcribed elsewhere (below).

Detection reports count missed turns by prefilter, model decision, repeat check and detection failure. They count unwanted answers separately.

### Imported transcripts

`iView --import-transcript <file.json|folder>…` (`scripts/import-transcripts.sh`) turns interviews recorded and transcribed outside iView into detection cases, so detection can be measured on real interviews iView never traced. The code is `Tuning/TranscriptImport.swift`; it makes no model calls.

- **Formats.** A JSON object with a word-timed `words` list and a speaker per word: ElevenLabs Scribe (`text`, `type`, `speaker_id`), a list with `word` and a numeric `speaker`, or Deepgram's prerecorded response (`results.channels[0].alternatives[0].words`, `punctuated_word`). A folder imports every `.json` in it. A file with one speaker is skipped, even with `--candidate`. A file's name is its suite, so a second file with a name already imported in the same run is skipped.
- **Who is the candidate.** The speaker who answers other people's questions: each turn ending in "?" that someone else answers counts for the one answering and against the one asking (ties: fewest questions per word). Speakers with under 5% of the words are left out. `--candidate speaker_1` overrides it; the chosen label is printed per file.
- **Turns.** Each side is split as live splits it: a turn ends after `DeepgramEngine.turnEndSeconds` (1.2 s) of that side's silence, an interviewer turn that ends mid-sentence waits `TurnJoin.extraWait` longer (`TurnJoin.continues`, the rule `Transcript` holds turns by), and the other side talking doesn't end a turn. Every speaker but the candidate is the interviewer. Each interviewer turn's input is `QuestionDetector.input` over the conversation as live holds it when it decides the turn (1.2 s after the turn's last word, 2.5 s for a turn that ended mid-sentence): lines cut to the words final by then, each word counted `DeepgramEngine.endpointingSeconds` (0.4 s) after it was said, so a reply the candidate has just started is there, as it is live. There were no answers, so the last question is the most recent earlier turn labeled "answer", standing in for the question of live's last answer.
- **Labels** come from what the candidate did next: what they said from the turn's end until the interviewer next said something the pre-check would classify (so an interviewer's "mm-hmm" mid-answer doesn't cut the reply short).

  | Reply | Label |
  |---|---|
  | 12 words or more | answer |
  | 3–11 words | answer if the turn has a "?" or a heuristic score of 0.6 or more, else unclear |
  | under 3 words | don't answer, or unclear when the turn has a "?" or opens with a question starter (score 0.5 or more: the candidate may be typing) |
  | a turn without "?" that the candidate talked through (their turn began before it and goes on after), or that the pre-check skips and came within 1 s of the candidate speaking | don't answer (a backchannel to the candidate) |

  A "mm-hmm" from the candidate in the middle of a long request doesn't count against it: the reply decides. A trivial interviewer turn without a question mark, followed by three or more candidate words, is also unclear unless the timing already identifies it as a backchannel. The candidate may simply be continuing an answer. Unclear turns are left out. The labels are a heuristic: read the failures before trusting a pass rate.
- **Suites.** Each file's cases have `suite` = `transcript:<file name>` and IDs derived from the file name and the turn's start, so re-importing replaces that file's cases (`EvalStore.replace`) and keeps the IDs of unchanged turns, and an eval run can say which cases now pass or fail after a change to turn splitting.
- **Summary.** Each file prints its minutes, interviewer turns, turns the pre-check skips for free, turns that end mid-sentence, about the early checks live would make (`TranscriptImport.earlyChecks`, by `EarlyCheck` as live, though live checks only when speech becomes final: once the turn has run 5 s with 10 words said, ends at a sentence boundary, and the speech since the last check sounds like a question and passes the pre-check, at least 3 s apart and up to 8 times, as if no check found one) and the label counts. `--dry-run` prints this without saving.

Cases in a suite run only when asked for: plain `--eval` runs your own cases (no suite); `--suite reviewed` runs reviewed detection snapshots across imported and recorded sessions; `--suite transcript` runs every import, `--suite "<file name>"` one file (case-insensitive), `--suite "Acme*"` the files whose name starts with "Acme", and `--suite all` everything. `--limit N` runs the first N. An eval of more than 200 model-backed detection cases asks for `--yes`. Detection cases run six at a time. Each case is compared with the newest earlier run that included it. Binary historical decisions are scored against the current expectation, so correcting an inferred label does not count as a model improvement or regression.

`CLI.eval` runs the cases with `EvalRunner` and compares against the previous `*-eval` run, printing the case IDs that now pass or now fail. It writes `evals/runs/<stamp>-eval/` and exits with code 3 if any case fails.

## CLI reference

These run from the app binary; the scripts build the app first unless `SKIP_BUILD=1` is set.

```
iView --replay <session-id|prefix|last|all> [--stage detect|answer|all] [--flagged] [--limit N]
               [--model role=provider:model]... [--out DIR] [--yes] [--dry-run]
iView --eval [--kind detection|answer] [--suite NAME] [--limit N] [--from-flags] [--model role=provider:model]... [--out DIR] [--yes] [--dry-run]
iView --import-transcript <file.json|folder>... [--candidate SPEAKER] [--dry-run]
iView --costs
```

`--costs` prints every saved session's estimated cost, the cost of calls made outside sessions (from `usage.jsonl`), and the total, using your prices (Settings → Models → Prices). It makes no model calls. The calculation is `SessionCost` (`Sources/iView/Cost/`); see [user-guide.md](user-guide.md#what-a-session-costs) for what it counts.

| Option | Meaning |
|---|---|
| `--stage` | `detect` (default, cheap), `answer` (2 calls per answer), `all` |
| `--flagged` | Only labeled moments |
| `--dry-run` | (replay/eval) print the planned model-call count without model calls; for imports, print statistics without saving cases. |
| `--limit N` | (replay) At most N answers; (eval) at most N cases |
| `--suite` | (eval) Run imported cases: a file name, `transcript` for every import, `reviewed` for reviewed cases, or `all` |
| `--candidate` | (import) The candidate's speaker label in the file; picked automatically otherwise |
| `--dry-run` | (import) Print what each file gives without saving |
| `--model` | Override a role, e.g. `main=anthropic:claude-opus-5-5`, `fast=openai:gpt-5-mini` |
| `--from-flags` | (eval) Promote labels to cases first |
| `--yes` | Allow more than 10 answer replays or answer cases, or more than 200 detection cases |
| `--out` | Report folder instead of `evals/runs/…` |

| Exit code | Meaning |
|---|---|
| 0 | OK |
| 1 | Error |
| 2 | Confirmation needed (`--yes`) |
| 3 | Some eval cases fail |
| 64 | Bad usage |

| Environment | Effect |
|---|---|
| `IVIEW_DATA_DIR` | Data folder |
| `IVIEW_FAKE_LLM=1` | Scripted model, no API calls |

## Fake runs

```bash
D=$(mktemp -d)
IVIEW_DATA_DIR=$D IVIEW_FAKE_LLM=1 SKIP_BUILD=1 scripts/replay.sh last --stage all
```

Fake runs check plumbing only. The fake judge always says "tie", so judge quality needs a real model.

### Reviewed detection labels

Imported labels describe what the candidate did next, and automatic session flags identify suspected misses or premature answers. Both are useful leads. Review the actual turn and context to decide whether a candidate-facing response is useful at that moment. A detection case can contain a `detectionReview` with `decision` (`answer`, `noAnswer`, or `uncertain`) and `reason`. The original `shouldAnswer` label is retained. Explicit “should answer” or “should not answer” labels saved in the debrief update a promoted case in place. The review controls scoring and recorded-session replay when the session and turn match. Uncertain reviews are excluded from scored evals. Re-imports retain reviews for unchanged turns and keep reviewed snapshots whose turn is no longer imported in the reviewed suite. If the text changes at the same timestamp, the reviewed snapshot keeps its original evaluation ID and the revised turn receives a new stable ID.

The evaluation report includes the reviewed subset. Unavailable replay decisions have a separate count, so API failures or absent recorded decisions cannot receive credit. Use `scripts/eval.sh --suite reviewed --kind detection --dry-run` to count model calls, then run that suite for high-confidence cases before the full imported suite. Answer replay and grading include recent spoken conversation and relevant documentary excerpts alongside the profile and question so the judge can assess grounding in the candidate's actual statements.
