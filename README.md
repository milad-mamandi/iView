# iView

A native macOS interview copilot. iView listens to both sides of a live interview:
- **You**: your microphone.
- **Interviewer**: the call's audio from Zoom, Meet, Teams or anything else that plays sound.

It detects each question and shows a first-person script in a floating overlay. Screen sharing can't see the overlay. Scripts are tailored to your resume and the job description. Where your resume doesn't cover something, iView invents a plausible, consistent story and marks it in orange so you know.

Local only:
- You use your own API keys: Anthropic, OpenAI, Gemini or Deepgram. Ollama and Apple's on-device speech also work.
- Keys live in `secrets.json` in the data folder, readable only by you.
- Screenshots are never written to disk. Audio is saved only if you turn on Record interview audio.

## Documentation

Full documentation is in [docs/](docs/README.md): getting started, a user guide, architecture, the copilot engine, audio, the LLM layer, tracing, tuning tools, MCP and development. Coding agents: see [AGENTS.md](AGENTS.md).

## Quick start

Requires macOS 26 or later and the Xcode Command Line Tools. Full Xcode isn't needed.

```bash
./scripts/make-signing-cert.sh   # optional, once: keeps permissions across rebuilds
./scripts/run.sh                 # builds build/iView.app and launches it
```

1. **Settings → AI Providers**: add an Anthropic key (or OpenAI or Gemini) and, optionally, a Deepgram key.
2. **Profiles & Prep** (menu bar icon): create a profile, then import your resume and the job description (file or URL).
3. **Prep → Generate prep pack**: builds your pitch, gap analysis, STAR stories, question bank and Story Ledger.
4. **Start the session**: press ⌃⌥↩ when the interview starts. On first use macOS asks for three permissions:
   - Microphone;
   - System Audio Recording;
   - Screen Recording (only for screen analysis and the stealth check).

## Hotkeys (rebindable in Settings, with mouse buttons supported)

| Keys | Action |
|---|---|
| ⌃⌥↩ | Start / stop session |
| ⌃⌥A | Answer now |
| ⌃⌥S | Analyze screen (coding problem, quiz, diagram) |
| ⌃⌥⇧S | Analyze selected area (stealth partial screenshot) |
| ⌃⌥W | Architecture / Draw screen |
| ⌃⌥E | Re-capture last selected area |
| ⌃⌥D | Add screenshot to queue (at most 10 per analysis) |
| ⌃⌥⇧D | Add selected area to queue |
| ⌃⌥Q | Analyze queued screenshots |
| ⌃⌥H | Hide / show overlay |
| ⌃⌥X | Click-through |
| ⌃⌥↑ / ⌃⌥↓ | Scroll answer |
| ⌃⌥← / ⌃⌥→ | Previous / next answer or staged section |
| ⌃⌥R | Recap so far |
| ⌃⌥F | Predict follow-ups |
| ⌃⌥B | Flag this moment (something went wrong) |
| ⌃⌥G | Show / hide ready answers |

## What's in it

- **Live copilot**:
  - Auto-detects questions and sorts them into 18 interview modes: screening, behavioral, technical, coding, AI coding, debugging/review, system design, SQL, product case, salary, AI tools, reverse questions and more.
  - Each mode has its own answer playbook.
  - Shows a fast "say first" line, then the full script.
  - Points dim as you say them.
  - System design answers are staged in 7 steps.
- **Tailoring**:
  - Resume, JD, company notes, Story Bank and extra documents, plus BM25 retrieval over them.
  - Sourced facts are shown in blue, invented ones in orange.
  - A Story Ledger keeps invented details consistent for the whole interview.
  - An optional verifier pass checks answers for contradictions.
- **Control**: refine any answer ("shorter", "add metrics"), type questions, lock the mode, pick the model per question type (speed-first, from Anthropic, OpenAI, Gemini, xAI, Mistral, DeepSeek, OpenRouter or Ollama), and choose format, length, tone, STAR and creativity.
- **Screen analysis**: Next prompt, Solve, Explain, Debug, Optimize, Architecture / Draw (renders color-coded whiteboard shapes with a Visual / ASCII toggle), and Hint for Codex/Claude Code/Cursor, LeetCode, HackerRank, CoderPad, and whiteboard sessions — with stealth partial-area capture and adaptive sRGB JPEG compression.
- **Stealth**:
  - Windows are excluded from screen capture, with no Dock icon and no bot in the call.
  - A self-test confirms invisibility with a real capture and turns the badge red if the overlay is visible.
- **Ready answers**: by interview phase, including where you are, your local time and today's weather for small talk; a matching question shows its ready answer instantly.
- **Quick profiles**: drop a resume (plus the job description or notes if you have them) and iView fills in the rest.
- **Mock Interview**: an AI interviewer asks questions aloud and follows up, then scores you.
- **MCP connector**: see below.
- **Session History**:
  - Transcripts and per-question reports with stronger answers.
  - A thank-you email draft.
  - Markdown export and "ask about past sessions".

## Session traces, flags and the debrief

Every session is saved while it runs, so a crash loses at most a few seconds. On the next launch an interrupted session is rebuilt from its trace and marked "recovered".

- **Trace:** `traces/<session>/trace.jsonl` in the data folder holds one JSON event per line, plus `blobs/` with the full prompts and responses (deduplicated). Events include:
  - what was said;
  - why each interviewer turn was skipped or answered;
  - every model call (purpose, model, time to first token, total time, tokens, stop reason);
  - the answer lifecycle;
  - speech-to-text drops and silent channels;
  - notices, hotkeys and flags.

  Each trace also records the app version, git commit and settings, so results can be compared across builds.
- **Flags:**
  - ⌃⌥B or the ⚑ button in the overlay marks a moment. A few one-click categories show for 8 s (missed question, wrong question, too slow, weak answer, wrong facts, transcript error); picking one is optional.
  - When a session stops, iView also adds automatic flags from patterns in the trace:
    - Answer now pressed right after auto-detect skipped a turn;
    - unanswered questions;
    - answers replaced within seconds;
    - slow first words;
    - refinements;
    - verifier contradictions;
    - unused scripts;
    - STT drops;
    - silent channels.

    See `Sources/iView/Trace/SignalDetector.swift`.
- **Debrief:** the first tab in Session History. It's a timeline of the transcript, answers, flags and problems. Select a moment to see:
  - the detected question next to what was actually said;
  - the auto-detect decision;
  - each model call with timings, tokens, prompts and response.

  You can also rate the answer (and say what you needed instead), edit flags, and play the audio if it was recorded.
- **Improving the copilot:** Copilot QA (in the Debrief), Insights by build and prompt version, `scripts/replay.sh` and `scripts/eval.sh`, and the `improve_copilot` MCP prompt for Claude Code. See [docs/improving.md](docs/improving.md).
- **Audio:** off by default. With Settings → Privacy & Data → Record interview audio on, each side is saved as `me.m4a` / `interviewer.m4a` next to the trace.
- **Logs:**
  - The unified log, subsystem `app.iview`: `log stream --predicate 'subsystem == "app.iview"' --level info`.
  - Warnings and errors are also written to `logs/iview-YYYY-MM-DD.log` in the data folder and kept for 14 days.
  - Logs never contain transcript or prompt text; that stays in the local trace.

## MCP connector (Claude Desktop, ChatGPT / Codex, Antigravity, Claude Code, Cursor, VS Code)

Running `iView.app/Contents/MacOS/iView --mcp` starts a Model Context Protocol server over stdio. It works on the same local data as the app, and the running app picks up changes immediately.

Setup is in **Settings → Connectors**:
- **Add to Claude Desktop**, **Add to ChatGPT**, and **Add to Antigravity** update `claude_desktop_config.json`, `~/.codex/config.toml`, and `~/.gemini/config/mcp_config.json`. Your other entries are kept and a `.bak` copy is saved.
- For Claude Code and other clients, it shows a copyable command and a JSON config.

Move iView.app to `/Applications` first, so the path the client launches doesn't change when you rebuild.

| Kind | What's exposed |
|---|---|
| Tools | `list_profiles`, `get_profile`, `create_profile`, `update_profile`, `set_active_profile`, `add_company_notes`, `add_document`, `import_file`, `add_story`, `add_prepared_answer`, `list_sessions`, `get_session` |
| Copilot improvement tools | `list_flags`, `get_session_trace`, `get_copilot_qa`, `get_prompt`, `get_insights`, `run_detection_replay` |
| Resources | `iview://profiles/<id>`, `iview://sessions/<id>` (Markdown) |
| Prompts | `prepare_interview` (research the company and load notes, stories and answers), `review_last_interview`, `improve_copilot` (find failures in real sessions, fix the source, prove it) |

Web ChatGPT connectors need a public HTTPS server, so they can't reach this local server; use the macOS ChatGPT / Codex desktop integration (`~/.codex/config.toml`) instead.

## Development

```bash
swift build
./scripts/test.sh        # unit tests (see note below)
./scripts/bundle.sh      # release .app in build/
IVIEW_DEBUG_VISIBLE=1 build/iView.app/Contents/MacOS/iView   # make windows capturable for screenshots
IVIEW_DATA_DIR=/tmp/iview-test build/iView.app/Contents/MacOS/iView --mcp   # MCP server on a scratch data folder
IVIEW_DATA_DIR=/tmp/iview-test IVIEW_FAKE_LLM=1 IVIEW_NO_AUDIO=1 build/iView.app/Contents/MacOS/iView   # key-free run: scripted model, typed questions only
./scripts/replay.sh last                  # re-run detection on the last session with the current prompts
./scripts/eval.sh --from-flags            # regression suite built from your flags and ratings
```

Notes for Command Line Tools-only builds:
- In the macOS 27 SDK, SwiftUI's `@State` is a macro whose plugin ships only with Xcode. Views use the drop-in `@Local` wrapper instead (`Sources/iView/App/Local.swift`).
- The swift-testing macro plugin sometimes fails to load when the test target recompiles. `scripts/test.sh` retries on that specific error.

## Milestones

Each milestone was developed on its own branch and merged into `main` with `--no-ff`:

| Branch | Scope |
|---|---|
| `p1-skeleton` | Package, app bundle, stealth overlay, hotkeys, settings, Keychain, LLM providers |
| `p2-audio-stt` | Mic and system audio capture, Deepgram and on-device transcription |
| `p3-context-prep` | Resume and JD import, profiles, Story Bank, prep generation |
| `p4-live-copilot` | Question detection, mode routing, streaming answers, Story Ledger, teleprompter |
| `p5-screen-analysis` | Screenshot analysis for coding, quizzes and diagrams |
| `p6-history-reports` | Session history, post-interview reports, ask-past-sessions |
| `p7-extras` | Stealth self-test, Phone Mode (removed in p15), Mock Interview |
| `p8-mcp-connector` | MCP server, live reload of external changes, Connectors settings |
| `p9-session-tracing` | Session traces, crash recovery, flags (manual and automatic), optional audio, Debrief tab, logging |
| `p10-tuning-loop` | Prompt registry and versions, Copilot QA, Insights, replay and eval CLI, test cases, MCP improvement tools |
| `p11-docs` | Full documentation in `docs/`, AGENTS.md |
| `p12-review-fixes` | Fixes from the two-axis code review: tolerant decoding, prompt registration, mid-call language switch, screenshot cap, dead-channel flag, say-next nudge, toolbar model and mode menus |
| `p13-auto-flag-settings` | Automatic-flag thresholds at the plan's values (4 s slow answer, 45 s silent channel) and adjustable in Settings; mode-to-request mapping documented |
| `p14-review-fixes` | Fixes from the whole-project code review: stop/start race, Deepgram leak and thread races, own-write reloads, faster recovery, Phone Mode port errors, turn ends on UtteranceEnd, cut-off answers, registered prompts |
| `p15-interview-readiness` | Phone Mode removed; xAI, Mistral, DeepSeek and OpenRouter; model tier by question type; ready answers by phase with place, time and weather; quick profiles from a resume |
| `p16-profile-controls` | Delete button with confirmation (right-click too); overlay profile picker (locked during sessions since p17) |
| `p17-profile-at-start` | The profile is picked before a session starts and locked while it runs |
| `p29-ui-redesign` | Settings as a searchable System Settings–style sidebar (one click per section); a calmer overlay with one context pill, consistent controls and a Spotlight-style input; one-click section bars in Profiles and History; `IVIEW_SNAPSHOT_DIR` window snapshots |
| `p32-session-cost` | Estimated cost per session: live in the overlay, in the end notice and in Session History with a running total; prices overridable in Settings; reports traced into their session; `iView --costs` |
| `p33-review-fixes` | Fixes from the two-axis review: test isolation, purpose labels, full CLI totals, unpriced calls marked in the live cost |
| `p34-usage-log` | Calls outside sessions (prep, autofill, replays) logged to `usage.jsonl` and counted in the total so far |
| `p37-window-polish` | ⌘V and the other edit shortcuts work (main menu); iView joins the Dock and ⌘-Tab while a window is open (not during sessions); framed text areas with aligned placeholders, padded profile sections and real empty states |
| `p38-transcript-evals` | `iView --import-transcript`: interviews transcribed elsewhere become labeled detection cases, split into turns as live splits them; eval suites, `--limit`, parallel detection cases |
| `p39-turn-joins` | An interviewer turn that ends mid-sentence waits 1.3 s more for the rest, live and in imports (79% of cut sentences rejoined); one-word questions like "Why?" are answered |
| `p40-early-check-budget` | A turn still in progress is re-checked only when the new speech sounds like a question, at most 8 times (75% fewer early checks on 72 interviews; the first check after a question comes as often and sooner) |
| `p41-multi-part-questions` | A question that asks several things keeps every part and is answered part by part, in order; "What else?" is never skipped as a repeat and gets only new points |
| `p42-screening-facts` | The profile holds screening facts (salary currency, gross or net and period; B2B rate; contract types; notice; start; working hours; time off; other processes), and no creativity level may invent personal, legal or logistics facts |
| `p43-modern-questions` | An AI-tools mode ("how do you use AI in your work?") with its own playbook, and quiz or rapid-fire questions answered first, alone on one line |
| `p44-openrouter-reasoning` | Fast requests through OpenRouter turn the model's reasoning off as the direct providers do: Haiku detections drop from a median of 271 to 58 output tokens, with no more empty replies |
| `p49-model-presets` | Model presets (**Default** and **Intro / Budget** using `deepseek/deepseek-v4.1-flash` via OpenRouter) in Settings → Models and the overlay Model menu, with built-in pricing and fast-request reasoning toggle |
