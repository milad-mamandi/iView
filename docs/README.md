# iView documentation

iView is a native macOS interview copilot. It runs as a floating overlay that screen sharing can't see. It listens to both sides of a call, detects each interviewer question, and writes a first-person script tailored to your resume and the job description. It runs locally with your own API keys.

## For users

| Doc | What's in it |
|---|---|
| [Getting started](getting-started.md) | Build, install, permissions, API keys, your first session |
| [User guide](user-guide.md) | Quick profiles and prep, ready answers, the overlay, hotkeys, model choice by question type, screen analysis, mock interviews, Session History, every setting |
| [Data and privacy](data-and-privacy.md) | What is stored where, what never leaves your Mac, stealth, deleting data |
| [Improving the copilot](improving.md) | Flag problems, review them in the Debrief, fix and prove changes with replays and evals |
| [MCP connector](mcp.md) | Using iView from Claude Desktop, Claude Code and other MCP clients; tool reference |

## For developers

| Doc | What's in it |
|---|---|
| [Architecture](architecture.md) | Modules, processes, the live pipeline, state and threading |
| [Copilot engine](copilot.md) | Question detection, interview modes, prompts, two-stage answers, retrieval, Story Ledger, teleprompter |
| [Audio and speech](audio-and-speech.md) | Mic and system audio capture, Deepgram and on-device transcription, fallback, recording |
| [LLM layer](llm.md) | Providers, model roles, request mapping, usage capture, `LLMClient` and `FakeLLM` |
| [Tracing and logging](tracing.md) | Trace format and event reference, recovery, automatic signals, logs |
| [Tuning tools](tuning.md) | Prompt registry, Copilot QA, Insights, replay, evals, CLI reference |
| [Development](development.md) | Toolchain quirks, scripts, tests, conventions, how to add a provider, mode, prompt, setting, trace event or MCP tool |

Coding agents should start with [AGENTS.md](../AGENTS.md) at the repository root.
