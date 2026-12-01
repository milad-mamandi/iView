# iView

A native macOS interview copilot overlay. It listens to both sides of a live interview (your mic plus the call's system audio), detects the interviewer's questions and shows a first-person script tailored to your resume and the job description.

Local only: your own API keys (Anthropic, OpenAI, Gemini, Deepgram, or local Ollama and on-device speech), stored in the Keychain. Audio and screenshots are never written to disk.

## Build

Requires macOS 26+ and the Xcode Command Line Tools (full Xcode is not needed).

```bash
./scripts/bundle.sh        # builds build/iView.app
open build/iView.app
```

## Milestones

Each milestone is developed on its own branch and merged into `main` with `--no-ff`:

| Branch | Scope |
|---|---|
| `p1-skeleton` | Package, app bundle, stealth overlay, hotkeys, settings, Keychain, LLM providers |
| `p2-audio-stt` | Mic + system audio capture, Deepgram and on-device transcription |
| `p3-context-prep` | Resume/JD import, profiles, Story Bank, prep generation |
| `p4-live-copilot` | Question detection, mode routing, streaming answers, Story Ledger |
| `p5-screen-analysis` | Screenshot analysis for coding, quizzes and diagrams |
| `p6-history-reports` | Session history, post-interview reports, ask-past-sessions |
| `p7-extras` | Stealth self-test, Phone Mode, Mock Interview |
