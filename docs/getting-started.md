# Getting started

## Requirements

- An Apple silicon Mac running macOS 26 or later.
- Swift 6 from the Xcode Command Line Tools (`xcode-select --install`). Full Xcode is not needed.
- At least one LLM provider: an Anthropic, OpenAI, Gemini, xAI, Mistral, DeepSeek or OpenRouter API key, or a local [Ollama](https://ollama.com) server.
- Optional: a Deepgram API key for fast cloud transcription. Without it, iView uses Apple's on-device speech recognition.

## Build and run

```bash
./scripts/make-signing-cert.sh   # once: a local signing identity so macOS remembers permissions across rebuilds
./scripts/run.sh                 # builds build/iView.app, quits any running copy, opens it
./scripts/install.sh             # or: build and install as /Applications/iView.app, then open it
```

iView is a menu-bar app (no Dock icon). Look for its icon in the menu bar. The overlay opens on launch.

Without the signing certificate, `bundle.sh` signs the app ad hoc and warns loudly. macOS then ties microphone, system audio and screen recording permission to that exact build: after every rebuild they must be granted again, and **until system audio recording is granted the interviewer is recorded as silence**, with no error.

To keep a stable copy, especially if you use the [MCP connector](mcp.md), install it with `scripts/install.sh` rather than copying by hand, so /Applications never holds an old build. Before an interview, run **Settings → Speech → Check audio** in that copy.

## Permissions

macOS asks the first time each one is needed:

| Permission | When | Why |
|---|---|---|
| Microphone | Start session | Transcribes your side ("You") |
| System audio recording | Start session | Transcribes the call app's audio ("Interviewer") |
| Screen recording | Analyze screen, stealth self-test | Reads coding problems and diagrams; checks that the overlay is hidden |
| Speech recognition | On-device transcription | Apple's local speech engine |

If you denied one, re-enable it in System Settings → Privacy & Security.

## API keys

Open **Settings → AI Providers** (menu-bar icon → Settings…, or the gear in the overlay):

1. Paste a key for each provider you use and click **Save**. Keys are stored on this Mac in `secrets.json` in the data folder, readable only by your user account.
2. Click **Test** to check it.
3. For Ollama, set the base URL (default `http://localhost:11434`).

In **Settings → Models**, choose a provider and model for each role:

| Role | Used for | Default |
|---|---|---|
| Fast | Question detection, the instant first line, answer verification | Claude Haiku 5.5 |
| Main | Full scripts, prep packs, reports, Copilot QA, judging | Claude Sonnet 5.5 |
| Vision | Screen analysis | Claude Sonnet 5.5 |

## Your first session

1. **Create a profile.** Open Profiles & Prep, click **New profile** and drop your resume (PDF, Word, text…). Add the job description (text, link or file) and any notes if you have them, then **Create profile**. It becomes active, and iView fills in the details and your ready answers in a minute. Add your city on the Basics tab if it wasn't on your resume.
2. **Generate prep** (optional, recommended). In the Prep tab you get:
   - a "tell me about yourself" pitch;
   - a gap analysis;
   - STAR stories;
   - a bank of likely questions with answers;
   - questions to ask;
   - salary talking points.
3. **Join your call**, then press **⇧⌘↩** or click Start in the overlay. Speak and play some audio: your words appear as "You", the call's as "Interviewer".
4. When the interviewer asks something, a first line appears within about a second, then the full script. Press **⇧⌘A** to answer manually, or type a question in the overlay.
5. If something goes wrong, press **⇧⌘B** to flag the moment.
6. Press **⇧⌘↩** again to stop. The session is saved to Session History. Interviews of 5 minutes or more with at least 3 interviewer turns get an automatic coaching report (mock interviews need 2 turns).

## Try it without keys or a microphone

```bash
IVIEW_DATA_DIR=/tmp/iview-demo IVIEW_FAKE_LLM=1 IVIEW_NO_AUDIO=1 build/iView.app/Contents/MacOS/iView
```

This runs with a scripted model and no audio capture, so you can type questions into the overlay. Your real data is untouched.
