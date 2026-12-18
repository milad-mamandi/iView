# Copilot engine

The copilot turns what the interviewer just said into a script you can say. The code is in `Sources/iView/Copilot/`, and `Copilot.swift` is the orchestrator.

## Question detection

The trigger is `Transcript.onTurnEnd` for an interviewer utterance, which happens when the speech engine reports a pause. It goes to `Copilot.onInterviewerTurn`. If auto-answer is off, the turn stops there (`detect.skip` with `autoAnswerOff`); auto-answer is the copilot's on/off switch, not part of detection.

Everything else is one call, `QuestionDetector.decide(input, answerNow:)`, which returns a `Detection`. Live, replay and evals all use it, so a replay makes exactly the decision live made. Its input (`QuestionDetector.input(turn:conversation:answers:)`) is the turn's text, the conversation up to the turn (the last 3,500 characters of finished lines, **without** "(still speaking)" interim text, so a past moment can be rebuilt exactly), and the question of the most recent answer (recaps and other responses in between don't count).

1. **Free pre-check, no model call** (`QuestionDetector.prefilter`, using `heuristicScore` and `isTrivial`). The turn is skipped when:
   - the turn is trivial ("okay", "great", "mm-hmm", or a single word); or
   - its heuristic score is under 0.3 **and** it has fewer than 8 words.

   Neither applies to a short question (`QuestionDetector.isShortQuestion`): a one-word question ("Why?", "How?", "When?", "Where?", "Which?", "Who?"; "What?" and "Sorry?" ask to hear it again and stay trivial) or a request for more on what was just answered ("What else?", "Anything else", "Any other examples?", "One more example?": `asksForMore`, which needs a "?" or a turn of four words or fewer, so "I don't have anything else" is still skipped).

   The score adds:
   - 0.6 for a "?";
   - 0.5 for a question starter at the beginning of any sentence (what, how, tell me, walk me, design, implement…, after stripping fillers like "so" or "okay");
   - 0.3 for strong phrases ("tell me about", "walk me through", "a time when"…);
   - 0.15 for 12 or more words.

   The total is capped at 1. Skips are traced as `detect.skip` with the reason and score.
   `Copilot` runs this pre-check itself before cancelling a classification in flight, so an "okay" can't cancel a real question.
2. **Classifier** (fast model, `QuestionDetector.classify`, minimal latency). It gets the conversation, explicitly labeled latest interviewer turn, previous copilot question and whether the candidate has since spoken substantively. It returns JSON with `needsAnswer`, `question`, `mode`, `isFollowUp`, `continuesPreviousQuestion` and `isReask`. A generated script does not prove a spoken answer was given. A classifier-confirmed re-ask after a short reply or misunderstanding bypasses repeat suppression. The classifier answers substantive prompts even within a long explanation, including factual confirmations, short technical hints, invitations to ask questions, and a complete question followed by an unfinished second part. It resolves genuine split-turn references without inventing missing information. Routine call mechanics, permission checks, rhetorical tags, quoted questions, monologues without a candidate-directed request, and unknowable fragments are skipped. The automatic stub check still rejects bracketed guesses, ellipses and stranded clauses. The prompt is registered as `detector.system`.
3. **Repeat check.** For automatic triggers, a question too close to the most recent answer's question is not answered again: overlap of 0.7 or more on content tokens (`QuestionDetector.isRepeat`). A recap or other response in between doesn't reset this. Repeat suppression is bypassed for requests for more (`asksForMore`), a re-ask after the candidate spoke at least six words since that script (`candidateRespondedSinceLastAnswer`), a classifier-confirmed re-ask after a short reply/misunderstanding (`isReask`), and a continuation that adds content.
4. **Fallback.** If the classifier fails and the turn itself looks like a question (heuristic score of 0.6 or more, `QuestionDetector.fallbackScore`), or the candidate pressed Answer now, iView answers that same turn as said, in General mode.

When the classifier decides an automatic turn needs no answer (or repeats the last question), the action bar shows "No question detected" for a few seconds. A new interviewer turn cancels a detection still in progress. **Answer now** (⌃⌥A) forces detection: the classifier is told the candidate pressed answer-now and must extract the most recent question. A typed question skips the gate but is still classified for its mode, unless the mode is locked.

In addition to conversational questions, `QuestionDetector.heuristicScore` and `starters` recognize live-coding and whiteboard-design prompts (`draw`, `sketch`, `diagram`, `architect`, `trace`, `fix`, `estimate`, `calculate`, `run through`, `walk through`, and phrases like `what if`, `big o`, `time complexity`, `edge case`).

## Early answers to long questions

Speed matters most, so a long question doesn't wait for the interviewer to finish (Settings → General → "Start on long questions early", on by default).

1. **While the interviewer is still talking** (`Copilot.interviewerSpoke`, on each new stretch of finalized speech): the turn must have run at least 5 s from the first words heard, have at least 10 words and end at a sentence boundary. Speech since the last check (or the start of the turn for check #0) must sound like a question and pass the free pre-check. A bare setup, unpunctuated fragment or dangling conjunction waits. Checks run at least 3 s apart and at most 8 times per turn (`EarlyCheck`, shared with the importer). The classifier receives a dedicated latest-interviewer-turn section and an early-check instruction to answer only a complete, self-contained question already asked. Speech arriving while another classification is in flight or inside the recheck interval can be checked when that work finishes. A check that finds no question waits silently.
2. **When the turn ends**, detection decides the whole turn as if the early answer weren't there, exactly as replay does. Then (`Copilot.settle`):
   - the same question with no more parts (`QuestionDetector.isSameQuestion`: `isRepeat`, and no more "…and what/how/why…" or extra "?" than the question answered, `parts`), or no better decision: the early answer **stays** (`kept`). A long question with a short second part ("…, and what would you change?") overlaps the first part past 0.7 but still has something new to answer;
   - if the candidate hasn't started speaking the early answer yet and the mode changed or the finished question drifted away from the early guess (`QuestionDetector.earlyDrift`), a fresh answer **replaces** it (`replaced`) instead of preserving a mismatched opening;
   - otherwise when the question grew: the answer is **rewritten in place** (`updated`). If the full draft already started streaming, it stops and rewrites from that draft (`AnswerPlan.updateRequest`, prompt `copilot.questionUpdate`, purpose `update`), keeping the opening where it fits (or dropping it if mismatched) and updating mode/tier bidirectionally when the mode changed. If only the instant opening line is on screen (`full` hadn't started yet), it keeps the instant line and writes the full answer as a natural continuation (`AnswerPlan.continueFromInstantRequest`, prompt `copilot.instantContinuation`, traced with `fromInstant: true`);
   - a question that grew before either the instant line or full answer had any text: a new answer **replaces** it (`replaced`);
   - an early answer that's gone (cut off by something newer, or failed): the turn is decided as usual.
3. **Answer now** during a turn answered early takes the turn over: the early answer is left as it is, and the turn's end is decided as usual.

While a recent automatic answer still awaits a candidate reply, a newly opened turn waits for its end before detection to avoid a premature second card. Consecutive automatic turn ends within 15 s can update the same answer when detection identifies a continuation before the candidate has substantively replied. The classifier distinguishes an expanded question from a separate follow-up, and older classifier responses use textual overlap as a fallback. The turn-end decision is traced with `earlyAnswer` and `earlyOutcome` (`EarlyOutcome`). When a rewrite finishes, the Story Ledger is rebuilt from finished answers, so the draft's claims are replaced by the rewrite's, as replay rebuilds it.

## Interview modes

`InterviewMode` has 18 cases. Each has a one-line `definition` (for the classifier), a `playbook` (for the answer, with dedicated follow-up playbooks for `technical`, `coding`, `aiCoding`, `debugging` and `systemDesign` registered as `mode.<name>.followUp`), and its own `defaultTier` (`ModelRouting.defaults`), `getsInstantLine` (an instant line or matching ready answer while it streams; every mode but `assessment`) and `isDoubleChecked`. Playbooks are registered as `mode.<name>`.

The third column shows which interview type in the original request each mode serves. The request named screening, hiring manager, technical interview, coding challenges and system design "and…"; the plan's interview-type list added the rest.

| Mode | Playbook in brief | Interview type in the request or plan |
|---|---|---|
| `smallTalk` | One or two warm sentences; fast model; no instant line | Small talk (a short reply only) |
| `screening` | A 60–90 s conversational pitch mentioning years of experience at a high level (domains/scope → earlier roles → why this role); logistics straight from the profile, with its exact figures and terms; positive about leaving | Recruiter screening |
| `motivation` | Tie to company and team specifics and to real career moments; weaknesses: a real but non-critical one, with what I'm doing about it | Hiring manager ("why this company", goals, strengths and weaknesses) |
| `behavioral` | STAR, CARL (Context, Action, Result, Learning), or freeform: pick a Story Bank or ledger story first, quantified result, one-line lesson | Hiring manager / behavioral |
| `resumeDeepDive` | Context, approach, my decisions, trade-offs, results, hindsight; strictly consistent with the resume and ledger | Technical Q&A and resume deep-dives |
| `technical` | Lead with the decision rule / core term (varying openers naturally) → failure mode / invariant → my example, trade-off and ownership → stop for depth; follow-ups answer the exact probe first without restarting | Technical interview (concepts, tools/IDEs, build systems, best practices) |
| `coding` | **Clarify**, **Approach**, **Code** (one block matching any visible starter signature), **Complexity**, **Edge cases & tests** (with a compact dry run), **Talk track**; follow-ups jump straight to the changed code/diff or variable trace and complexity | Coding challenges (greenfield) |
| `aiCoding` | **Clarify**, **Plan** (tiny sequential slices), **Next prompt** (one tight, copyable prompt in a ```` ```prompt ```` block), **Parallel / pace** (second thread or faster model under clock pressure), **Diff checks**, **Talk track**; follow-ups answer the decision first, then give the next prompt and diff checks | Live building with AI coding tools (Codex, Claude Code, Cursor) |
| `debugging` | **Triage / Clarify**, **Hypotheses**, **Isolate & verify**, **Fix / Review**, **Prevent**, **Talk track**; follow-ups address the probe directly with only the changed diff | Live debugging of broken code, stack traces, incidents, PR and AI-code review |
| `systemDesign` | Seven `## ` stages: Clarify, Estimates, API & data model, High-level design (compact ```` ```diagram ```` block + **Draw order** checklist), Deep dives (incl. AI/LLM systems and optional sub-flow diagram), Bottlenecks & trade-offs (blast radius, cost, security/IAM), Wrap-up; follow-ups give a focused architectural pivot with an updated mini diagram when components/flows change | System design |
| `sqlData` | Query in a sql block, spoken logic, edge cases (NULLs, ties, time zones), performance | SQL and data |
| `productCase` | Goal → users → pains → solutions → prioritization → metrics → risks; show the math | Product and case |
| `assessment` | The answer alone in bold on line 1, then at most two short sentences of why; overrides the STYLE format and length (the style rules say "unless the MODE says otherwise"), not your standing instructions; no instant line and no ready answer before it | Online assessments, quizzes and rapid-fire questions with one right answer |
| `salary` | Warm, matter-of-fact tone → defer → anchor at the top of your stated range (its currency, gross or net and period) as total compensation; with no range, no number: ask the role's range (or acknowledge stated figures without re-asking) | Salary negotiation |
| `culture` | Company values plus one specific example | Culture fit |
| `aiTools` | Which tools I use for which tasks, scoping context, skeptical diff review (correctness, edge cases, security), keeping confidential data out of unapproved tools, knowing when to stop prompting and debug directly, owning every line, one example | "How do you use AI tools?" |
| `reverseQuestions` | Three or four sharp questions tailored to the interviewer and the conversation | Reverse questions |
| `general` | Direct and concise | The fallback when classification fails or a question fits no other mode |

The **mode lock** (Interview type in the overlay's context pill) overrides the classifier. Screen analysis defaults to `coding`.

## Building the prompts

`AnswerPrompt` builds both prompts from an explicit context. The live copilot and the [replayer](tuning.md) use the same code, so a replay reproduces exactly what the model saw.

**System prompt** (`AnswerPrompt.system()`). It is stable across a session, so Anthropic caches it. It contains:

1. `copilot.preamble`: speak in the first person, natural spoken language, no preambles, never reveal the copilot or internal context ("the profile", "the prompt", "the story ledger").
2. The profile brief: name, role, company, stage, resume, JD, company notes, screening answers (the salary expectation with its currency, gross or net and period, or "no figure set" when only the terms are; then each screening fact that's set, and other logistics) and custom instructions (`Profile.brief()`), then the Story Bank, extra documents (up to 8,000 characters), the prepared pitch, and—when one or more local project folders are attached—project-context rules (`copilot.projectContext`) and each project's structure/documentation/manifest overview (`PromptLibrary.projectsBlock`, up to 10,000 characters).
3. Creativity rules (`creativity.<level>`), marker rules (`copilot.markers`), spoken-voice rules (`copilot.voice`, `PromptLibrary.spokenVoiceRules`: conversational native transitions/dry wit, brief check-ins, varied non-canned openers, and admitting gaps plainly), question rules (`copilot.questionRules`: answer the exact thing asked first; answer every part of a question that asks several things, in order; give only new points when asked for more; acknowledge pushback, hints and constraint changes and pivot cleanly; avoid recycling the same anecdote across unrelated questions), style rules (format, length, tone, custom instructions), and the language rule for non-English interviews.

**User prompt** (`AnswerPrompt.user(...)`) contains:

1. **Story Ledger:** the last 80 facts already claimed.
2. **Retrieved excerpts:** the top 6 BM25 chunks (or top 8 when project context is attached) for the question plus the interviewer's last words.
3. **Conversation so far:** the last 5,000 characters (`AnswerPrompt.conversationChars`) of finished lines, without "(still speaking)" interim text, so `Replayer` rebuilds exactly this conversation from the trace (`RecordedSession.utterances(asOf:)`).
4. **Mode playbook** (`isFollowUp`-aware), a screenshots note when images are attached, and the **question** (or task, such as `copilot.projectWalkthrough` for **Walk through \<project\>**), with `copilot.followUp` when relevant (stay consistent on facts, pivot openly on pushback or constraint changes).

## Two-stage answers

Each new answer selects the latest script, including follow-ups and questions received while browsing older answers. Automatic small talk keeps the selected Local facts or Introduction tab visible.

Replay rebuilds the story ledger from the answer completions recorded before each new question, including when two scripts stream concurrently. Multi-part résumé probes keep the main model under default routing.

How an answer is produced is decided in one place, `AnswerPrompt.plan(question:mode:kind:isFollowUp:previousTier:extra:images:hasReadyAnswer:)`, which returns an `AnswerPlan`: the tier (`AnswerPrompt.tier`: by question type, automatic short factual résumé follow-ups use the fast role unless overridden, and other follow-ups inherit at least the previous tier), the model role, the prompts, the instant-line request if the answer gets one, and the full request. `Copilot.startAnswer` runs the plan; `Replayer` and `EvalRunner` send its `full` request, with the same previous tier, so they test exactly what runs live.

The plan has two streams for `kind == .answer` when "Instant line first" is on, except for follow-ups, fast-tier answers (they arrive about as quickly as the instant line would), assessments (`InterviewMode.getsInstantLine`: a quiz answer is its own first line, so it gets no ready answer either), and questions with a matching ready answer (which already is the first line):

| Stream | Model | Request |
|---|---|---|
| Instant line | Fast | System prompt plus `AnswerPrompt.instantUser` (omits the mode playbook) and `copilot.instant`: one short spoken sentence under 25 words without markers or multi-step commitments. 120 tokens, minimal latency. |
| Full script | Main (vision with screenshots; fast for small talk) | `AnswerPrompt.fullRequest`: 4,000 tokens at low effort, or 12,000 at medium effort for coding, AI coding, debugging, system design, SQL, product and screenshots unless overridden by `RequestBudget` (`ScreenTask.prompt`: `.low`, `2,000`; `ScreenTask.design`: `.low`, `4,000`; `ScreenTask.hint`: `.low`, `1,500`) |

Starting a new answer normally cancels any answer still streaming. Automatic detections wait out an active candidate-initiated typed, Coach, screen or refine stream. An explicit new request can still take over. A cut-off answer keeps its text but stays `cancelled`: it isn't added to the Story Ledger, replay skips it, and session Markdown marks it "cut off by the next question". Answers are kept in a history you step through with ⌃⌥← / ⌃⌥→. Screen answers (`kind == .screen`) also support refinements (`canRefine`), copying (`canCopy`), and `## ` stage navigation (`supportsStages`).

**Other kinds** use the same machinery with a task instead of a question:

- `recap`: covered topics, claims made, signals, what to bring up next;
- `followUps`: four likely next questions with two-line answers;
- `askThem`: reverse questions;
- `screen`: screen analysis.

**Refinement** ("shorter", "add metrics", or typed text) resends the original prompt, the previous answer, and "Revise the answer: …" (`copilot.refine`), built by `AnswerPlan.refineRequest`. An explicit format request such as a table, prompts or code only can change the structure. Ordinary tweaks retain its format and markers. It uses the answer's own model role and budget, so refining a fast-tier answer stays on the fast model and a deep one keeps its deep budget.

Every one of these requests (instant line, full answer, refinement, recap, follow-ups, verification) is built by `AnswerPrompt`, so the replayer and evals send exactly what the live copilot sends.

## Fact markers and creativity

Scripts mark facts so you know what is real:

- `⟪…⟫` (blue): taken from your resume, documents or Story Bank.
- `⟦…⟧` (orange): invented. `MarkedText` parses the markers, which are never spoken.

The creativity setting controls invention:

- **Strict:** never invent; use transferable experience instead.
- **Balanced:** add modest, marked illustrative details for requested examples or hypothetical problems.
- **Bold:** give vivid, marked illustrative examples for hypothetical problems and explicitly illustrative stories.

Illustrative details must be clearly marked, credible for your skill level and consistent with known facts and the ledger. Actual employment, production experience and personal facts are grounded in the profile and spoken context.

Answers about actual work use the candidate’s stated experience, profile and relevant excerpts at every creativity level. Hypothetical designs use conditional language, and direct clarifications stay concise.

At every level, including Bold, your personal, legal and logistics facts are never invented (`PromptLibrary.factRules`, part of each `creativity.<level>` prompt, so of live answers, instant lines, rewrites and the prep pack, and of the ready-answer prompt `ready.system`): salary or rate figures and their currency, period or gross/net; notice period, start date, working hours, time off; where you live or can work, work authorization; contract terms; other interview processes. Answers state them only as your profile gives them (the screening answers, `ScreeningFacts`). With one missing, the answer names no figure, date or term and offers to confirm and follow up. Ready answers made before this rule don't carry it: regenerate them (Profiles → Ready Answers) to have their logistics answers follow your screening answers.

## Story Ledger

The ledger is the list of claims you've made, kept so later answers stay consistent. It starts from the profile's prep ledger. After each answer (and screen analysis), `LedgerBuilder.facts` extracts the sentence around every `⟦invented⟧` segment and adds it with its topic. A successful refinement replaces the previous version’s claims and verification. An empty rewrite keeps the prior script visible with an error. The ledger goes into every user prompt and into the coaching report, and it is saved with the session. `LedgerBuilder.ledger(before:)` rebuilds it as of any moment, for replay.

## Retrieval

`Retriever` indexes:

- the resume, JD, company notes and extra documents, split into chunks of about 700 characters at paragraph boundaries;
- the stories;
- the prep question bank and gap analysis;
- any attached `ProjectContext` folder structures and indexed source/documentation files (split into ~900-character chunks tagged with `Project <name>: <path>`).

It uses BM25 (k1 = 1.4, b = 0.75) over `Retriever.indexTokens` (lowercase tokens longer than 2 characters—plus 2+ character tech terms and camelCase/PascalCase split sub-tokens so queries like `"question detector"` match `QuestionDetector.swift`—minus stop words), indexing both each chunk's source label/path and text. The index is rebuilt when the active profile or attached projects change.

## Verification (optional)

With **Double-check answers** on, each finished answer is checked by the fast model against the resume, the JD and the ledger (`copilot.verify`). Coding, AI coding, debugging/review, assessment, SQL, small-talk and reverse-question answers are skipped (`InterviewMode.isDoubleChecked`). The reply is either "OK" (shown as ✓) or up to three bullets naming contradictions.

## Teleprompter

`ScriptParser.points` splits the script into text, header and code points. `TeleprompterTracker` keeps the last 60 words you've said, from final mic transcripts. A point counts as covered when at least 45% of its content words (minimum 2) appear in that window, or a finished utterance repeats a phrase unique to that point containing three consecutive distinct content words of at least five letters. Covered points dim. When speech advances the highlight, the answer scrolls the next point into view. Coverage carries over while the script is still streaming. The latest unambiguous phrase of two to eight consecutive words lights up as mic transcripts arrive. A pause partway through the next point can cue its remaining words.

**Say next.** `Copilot.sayNext(at:)` returns the next point when you've stalled: you spoke during this answer, then paused for 1.5 s or more, and covered nothing new for 4 s or more. The overlay shows it as a SAY NEXT line in a reserved space below the script, so pauses do not shift the text. Strong interim speech matches can advance coverage before the final transcript arrives.

**Stages.** For staged system-design answers, tracking follows the visible stage (`Copilot.setStage`): switching stages logs the old stage's coverage and starts fresh on the new one.

When you move off an answer, its coverage is traced (`teleprompter`). The trace also counts points referenced by a final mic transcript matching four consecutive words. The `scriptUnused` signal uses referenced or covered points to recognize partial use of a script.

`ScriptParser.stages` splits system-design answers at `## ` headers into stages.

## Screen analysis and diagram shapes

`AppState.analyzeScreen(_:captureMode:)` supports four capture modes: `.full`, `.region` (stealth drag selection via `RegionSelector`), `.lastRegion` (re-captures the previous `ScreenRegion`), and `.queueOnly`:

1. It captures the chosen display or selected `ScreenRegion` with ScreenCaptureKit, excluding iView's own windows, and compresses it to sRGB JPEG using `ScreenshotQuality` (`fast`, `balanced`, `high`) with adaptive byte-budget steps.
2. It adds any screenshots queued with ⌃⌥D / ⌃⌥⇧D. At most 10 images go in one analysis: with a full queue of 10, no new capture is added.
3. It starts a `.screen` answer on the vision model with `mode: copilot.modeLock ?? task.defaultMode`, `task.instruction` (`ScreenTask`: `analyze`, `prompt`, `solve`, `explain`, `debug`, `optimize`, `design`, `hint`), `includeModePlaybook: task.usesModePlaybook` (only `.solve` includes the mode playbook; all tasks still receive `settings.codingLanguage` in `## SCREENSHOTS`), and `task.budgetOverride` (`RequestBudget` — `.prompt` uses `.low` effort and `2,000` max tokens, `.design` uses `.low` effort and `4,000` max tokens, and `.hint` uses `.low` effort and `1,500` max tokens for fast responses). `ScreenTask.analyze` includes a dedicated branch for AI coding agent/IDE screens (Codex, Claude Code, Cursor, Windsurf, Copilot) that emits copyable ```` ```prompt ```` blocks and parallel/pacing advice.

When any answer contains a fenced ```` ```diagram ```` (or `arch` / `architecture`) block, `ArchDiagram.parse` parses nodes (`(Client)`, `<LB/Gateway>`, `[Service]`, `((Cache))`, `{{Queue}}`, `[(DB)]`, plus keyword inference), cycles-safe topological layers, and edges (`->`, `-->`, `<->`), and `DiagramBlock` renders color-coded native SwiftUI shapes with a **Visual | ASCII** toggle and one-click ASCII copy.

## Post-interview report

`ReportGenerator` (main model, `report.system`) reads the transcript, judging what *you* said rather than the suggestions, together with the ledger and the profile. It returns:

- a summary and a score;
- strengths and improvements;
- interviewer signals;
- per-question feedback with a stronger answer;
- next steps;
- a thank-you email.

Starting a session with the same profile brings forward context from its three most recent finished, non-mock interviews with usable history. A round is eligible when its trace identifies the same profile throughout. Empty rounds and rounds with profile switches are skipped. Each round contributes saved coaching improvements, session notes and excerpts from the spoken conversation. The answer prompt includes a short opening excerpt from each round and searches the longer excerpts for details relevant to the current question. Each searchable fragment of a spoken reply includes its earlier interviewer question when available. Suggested scripts are excluded because they may never have been spoken. This also works with previously saved sessions and adds no separate model call. Replay uses the context captured when the interview ran.

"Ask about past sessions" answers questions over up to 30 saved sessions.

## Mock interviews

`MockInterviewer` takes a stage and a question count. For each question it:

1. generates a question with the main model, from the profile and the conversation so far. It follows up when your last answer was vague or missing a result, and otherwise moves to a new topic;
2. speaks it with `AVSpeechSynthesizer`;
3. waits until you've finished your turn and stayed quiet for about 3 seconds;
4. moves on. Repeat and Next question are on the overlay's mock bar.

Auto-answer is turned off during a mock and restored afterwards; "show hints" runs the copilot on each question anyway.

## Additions beyond the plan

Two features weren't in the approved plan. They were kept deliberately because they extend planned features without changing them:

| Addition | What it does | Extends |
|---|---|---|
| **Next hint** (screen analysis) | Gives one hint toward the solution, without solving it | The planned Explain / Debug / Optimize / Solve coding actions |
| **`review_last_interview`** (MCP prompt) | Has Claude review the latest session and save improved answers to the profile | The MCP connector (Claude supplying context) and the post-interview report |

Typed interview questions use recent conversation and the most recent answered question to classify the input. **Coach** responds directly to the candidate with recent conversation and previous answer/screen card text. **Steer** sets an in-memory session directive shown in a dismissible chip. Answer prompts (including Answer now, instant and screen analysis) include it, and new sessions clear it. Candidate interim text is included with conversation in detection and answer prompts and captured at request start for deterministic replay. Answer prompts prioritize choices and preferences the candidate actually stated when answering a clarification probe.
