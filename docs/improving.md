# Improving the copilot from real interviews

iView records every session in enough detail to see where the copilot went wrong and why. A change to a prompt, heuristic or model can then be checked against those exact moments before you rely on it in the next interview. This page describes the loop.

## 1. Capture (automatic)

Each session writes `traces/<session-id>/trace.jsonl` in the data folder (`~/Library/Application Support/iView`). The trace records:

- every transcript turn;
- each auto-detect decision, with its reason;
- every model call: purpose, model, prompts, response, time to first token, total time, tokens and stop reason;
- the answer lifecycle;
- speech-to-text drops and silent channels;
- notices;
- hotkeys.

It also records the build (git commit), the settings, and the **prompt version**, a hash of every named prompt in `PromptRegistry`. Full prompts and responses are stored once each under `blobs/`. If the app crashes, the next launch rebuilds the session from its trace.

## 2. Label (during and after the interview)

During the interview:

- Press **⌃⌥B** (or ⚑ in the overlay) the moment something goes wrong. Picking a category from the toast is optional.

After the interview, in **Session History → Debrief**:

- Filter to **Problems**. These are your flags, automatic flags, failures and 👎 answers.
- For each answer, rate it 👍/👎. On a 👎, write **what you needed instead**. That text is what future versions are judged against, so it is the most valuable label you can give.
- Fix a flag's category, add a note, or flag a moment you missed.

Automatic flags come from `SignalDetector`. Treat heuristic flags and imported reply-length labels as suspected problems until the actual turn is reviewed. Each has a stable `signal` name. If one fires too often for how you interview, relax it in Settings → Automatic Flags:

| Signal | Meaning |
|---|---|
| `answerNowAfterSkip` | Answer now pressed right after auto-detect skipped a turn |
| `answerNowAfterAuto` | Answer now pressed although an auto answer had just started |
| `unansweredQuestion` | A question-like turn with no answer |
| `supersededQuickly` | An auto answer replaced within 5 s |
| `slowDetection`, `slowInstant`, `slowAnswer` | Over 2.5 s, 2 s and 4 s (the last two adjustable, with a separate value for coding and system design) |
| `refined`, `verifierContradiction`, `scriptUnused` | Answer quality |
| `sttLost`, `sttFallback`, `systemAudioFailed`, `deadChannel`, `silentChannel` | Audio or transcription |

## 3. Diagnose

- **Debrief → Copilot QA** asks the main model where the copilot failed in this session, using one model call. Each finding comes with evidence, a likely cause, and a fix aimed at a named prompt (`prompt:detector.system`), a setting, a heuristic or code.
- **Debrief → Copy for Claude Code** copies the findings, a trace digest and the replay command.
- **Session History → Insights** shows quality by build and prompt version: missed and wrong questions, slow and weak answers (each per 10 answers), and first-token percentiles per model. This is how you see whether a change helped over time.

## 4. Fix (in the source)

Prompts live in the source. `get_prompt` (MCP) or `PromptRegistry.sourceFile` tells you where each one is defined:

| Name | File |
|---|---|
| `copilot.preamble`, `copilot.questionRules`, `copilot.instant`, `copilot.refine`, `copilot.questionUpdate`, `copilot.recap`, `copilot.followUps`, `copilot.verify` | `Sources/iView/Copilot/AnswerPrompt.swift` |
| `detector.system` | `Sources/iView/Copilot/QuestionDetector.swift` |
| `mode.<name>` | `Sources/iView/Copilot/InterviewMode.swift` |
| `creativity.<level>` | `Sources/iView/App/Settings.swift` / `PromptLibrary.swift` |

The detection gate is `QuestionDetector.prefilter`, built on the heuristic score in `QuestionDetector.heuristicScore`: the model is called only when the score is 0.3 or more, or the turn has 8 or more words. All of detection (pre-check, classifier, repeat check, fallback) is `QuestionDetector.decide`, so a fix there is exactly what replay and evals test.

## 5. Prove it

```bash
scripts/test.sh                                   # unit tests
scripts/replay.sh last                            # detection on every interviewer turn of the last session (cheap)
scripts/replay.sh all --flagged                   # only the turns you labeled, across all sessions
scripts/replay.sh <id> --flagged --stage answer   # regenerate flagged / 👎 answers, judge old vs new (2 calls each)
scripts/replay.sh last --stage answer --model main=anthropic:claude-opus-5-5 --flagged   # try another model
scripts/eval.sh --from-flags                      # turn labels into test cases, run the regression suite
scripts/eval.sh --suite reviewed --kind detection --dry-run  # count calls before evaluating reviewed cases
scripts/import-transcripts.sh transcripts/        # interviews transcribed elsewhere → detection cases (no model calls)
scripts/eval.sh --suite transcript --kind detection --yes   # run them (one fast-model call per case not skipped free)
```

Interviews recorded before iView, or with another tool, still help: a word-timed transcript with speakers imports as labeled detection cases, split into turns exactly as live splits them ([tuning.md](tuning.md#imported-transcripts)). Re-import after changing how turns are split.

What the results mean:

- **Detection results:**
  - **fixed** or **regressed**: the decision changed and now agrees, or no longer agrees, with your label.
  - **still wrong** or **still right**: the decision didn't change.
  - **changed (unlabeled)**: the decision changed on a turn you didn't label. Review these.
- **Answer replay** rebuilds the exact context of each moment: the transcript so far, the Story Ledger at that time, and the profile as it was. It writes a new answer with the current prompts, then a judge compares old against new in random order, taking "what I needed instead" into account.
- **Eval** prints pass rates and anything that **REGRESSED** since the last run. It exits with code 3 when a case fails.

Reports go to `evals/runs/<timestamp>-replay|eval/` (`report.md`, `results.json`). Cases are in `evals/cases/`. Both live in the data folder because they contain your interviews, so keep them out of git.

Set `IVIEW_FAKE_LLM=1` to try the tools without API calls, and `IVIEW_DATA_DIR=<folder>` to use another data folder. An answer replay of more than 10 answers needs `--yes`.

## With Claude Code

Connect the MCP server (Settings → Connectors) and run the `improve_copilot` prompt, optionally with a focus such as `detection` or `latency`. Claude then:

1. reads `get_insights` and `list_flags`;
2. zooms into moments with `get_session_trace around=mm:ss include_prompts=true`;
3. reads the prompt with `get_prompt`;
4. edits the source and runs `scripts/test.sh`;
5. proves the fix with `run_detection_replay` and `scripts/replay.sh`;
6. reports before and after.

Developer reference for these tools (internals, case formats, CLI options and exit codes): [tuning.md](tuning.md).

Review labels independently of the model output. Use `detectionReview` on a saved detection case when evidence supports a different expectation or is inconclusive, and run `--suite reviewed` before the broader imported suite. The original inferred label remains available, and historical decision comparisons use the reviewed expectation.
