# iView

A native macOS interview copilot. iView listens to both sides of a live interview:
- **You**: your microphone.
- **Interviewer**: the call's audio from Zoom, Meet, Teams or anything else that plays sound.

It detects each question and shows a first-person script in a floating overlay. Screen sharing can't see the overlay. Scripts are tailored to your resume and the job description. Where your resume doesn't cover something, iView invents a plausible, consistent story and marks it in orange so you know.

Local only:
- You use your own API keys: Anthropic, OpenAI, Gemini or Deepgram. Ollama and Apple's on-device speech also work.
- Keys live in the Keychain.
- Audio and screenshots are never written to disk.

## Quick start

Requires macOS 26 or later and the Xcode Command Line Tools. Full Xcode isn't needed.

```bash
./scripts/make-signing-cert.sh   # optional, once: keeps permissions across rebuilds
./scripts/run.sh                 # builds build/iView.app and launches it
```

1. **Settings → Providers**: add an Anthropic key (or OpenAI or Gemini) and, optionally, a Deepgram key.
2. **Profiles & Prep** (menu bar icon): create a profile, then import your resume and the job description (file or URL).
3. **Prep → Generate prep pack**: builds your pitch, gap analysis, STAR stories, question bank and Story Ledger.
4. **Start the session**: press ⇧⌘↩ when the interview starts. On first use macOS asks for three permissions:
   - Microphone;
   - System Audio Recording;
   - Screen Recording (only for screen analysis and the stealth check).

## Hotkeys (rebindable in Settings)

| Keys | Action |
|---|---|
| ⇧⌘↩ | Start / stop session |
| ⇧⌘A | Answer now |
| ⇧⌘S | Analyze screen (coding problem, quiz, diagram) |
| ⇧⌘D | Add screenshot to queue (up to 10) |
| ⇧⌘H | Hide / show overlay |
| ⇧⌘X | Click-through |
| ⇧⌘↑ / ⇧⌘↓ | Scroll answer |
| ⇧⌘← / ⇧⌘→ | Previous / next answer or system-design stage |
| ⇧⌘R | Recap so far |
| ⇧⌘F | Predict follow-ups |

## What's in it

- **Live copilot**:
  - Auto-detects questions and sorts them into 15 interview modes: screening, behavioral, technical, coding, system design, SQL, product case, salary, reverse questions and more.
  - Each mode has its own answer playbook.
  - Shows a fast "say first" line, then the full script.
  - Points dim as you say them.
  - System design answers are staged in 7 steps.
- **Tailoring**:
  - Resume, JD, company notes, Story Bank and extra documents, plus BM25 retrieval over them.
  - Sourced facts are shown in blue, invented ones in orange.
  - A Story Ledger keeps invented details consistent for the whole interview.
  - An optional verifier pass checks answers for contradictions.
- **Control**: refine any answer ("shorter", "add metrics"), type questions, lock the mode, pick a model per role (fast, main, vision), and choose format, length, tone, STAR and creativity.
- **Screen analysis**: Solve, Explain, Debug, Optimize and Hint for LeetCode, HackerRank and CoderPad-style problems.
- **Stealth**:
  - Windows are excluded from screen capture, with no Dock icon and no bot in the call.
  - A self-test confirms invisibility with a real capture and turns the badge red if the overlay is visible.
- **Phone Mode**: answers stream to your phone over Wi-Fi via a QR code, with remote buttons.
- **Mock Interview**: an AI interviewer asks questions aloud and follows up, then scores you.
- **MCP connector**: see below.
- **Session History**:
  - Transcripts and per-question reports with stronger answers.
  - A thank-you email draft.
  - Markdown export and "ask about past sessions".

## MCP connector (Claude Desktop, Claude Code, Cursor, VS Code)

Running `iView.app/Contents/MacOS/iView --mcp` starts a Model Context Protocol server over stdio. It works on the same local data as the app, and the running app picks up changes immediately.

Setup is in **Settings → Connectors**:
- **Add to Claude Desktop** edits `claude_desktop_config.json`. Your other entries are kept and a `.bak` copy is saved.
- For Claude Code and other clients, it shows a copyable command and a JSON config.

Move iView.app to `/Applications` first, so the path the client launches doesn't change when you rebuild.

| Kind | What's exposed |
|---|---|
| Tools | `list_profiles`, `get_profile`, `create_profile`, `update_profile`, `set_active_profile`, `add_company_notes`, `add_document`, `import_file`, `add_story`, `add_prepared_answer`, `list_sessions`, `get_session` |
| Resources | `iview://profiles/<id>`, `iview://sessions/<id>` (Markdown) |
| Prompts | `prepare_interview` (research the company and load notes, stories and answers), `review_last_interview` |

ChatGPT connectors need a public HTTPS server, so they can't reach this local server.

## Development

```bash
swift build
./scripts/test.sh        # unit tests (see note below)
./scripts/bundle.sh      # release .app in build/
IVIEW_DEBUG_VISIBLE=1 open build/iView.app   # make windows capturable for screenshots
IVIEW_DATA_DIR=/tmp/iview-test build/iView.app/Contents/MacOS/iView --mcp   # MCP server on a scratch data folder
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
| `p7-extras` | Stealth self-test, Phone Mode, Mock Interview |
| `p8-mcp-connector` | MCP server, live reload of external changes, Connectors settings |
