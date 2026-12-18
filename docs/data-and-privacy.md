# Data and privacy

iView has no backend and no accounts. All data stays on your Mac in one folder, except what is sent to the model and speech providers you choose.

## What leaves your Mac

| Destination | What is sent | When |
|---|---|---|
| Your LLM provider (Anthropic, OpenAI, Gemini, xAI, Mistral, DeepSeek or OpenRouter) | Prompts: the profile brief (resume, job description, notes, stories), attached project overviews and retrieved source excerpts (when a project folder is attached), recent transcript, retrieved excerpts, screenshots for screen analysis | Each detection, answer, verification, prep, report, QA, replay and eval call. If a role's provider has no key, the call goes to OpenRouter or another provider **you've saved a key for**, never one you haven't (Settings → Models → *Use another provider when a key is missing*; turn it off to keep each role on its own provider). |
| Deepgram (only if selected) | Both audio streams, 16 kHz mono | While a session runs |
| Ollama / on-device speech | Nothing leaves the Mac | — |
| Open-Meteo (weather, can be turned off) | The profile's city name (to find it), then its coordinates (for the forecast) | At session start, if the profile has a city |
| The job posting's website | A normal page request | When you give a profile a link to the posting |

Nothing is sent anywhere else. iView has no telemetry.

## The data folder

The default is `~/Library/Application Support/iView` (mode `0700`). Set `IVIEW_DATA_DIR=<folder>` to use another one; tests and scratch runs do this. Settings → Privacy & Data → **Show in Finder** opens it.

```
iView/
├── settings.json                     AppSettings (no keys)
├── secrets.json                      API keys, readable only by you (mode 0600)
├── projects.json                     Indexed local project snapshots for walkthroughs (secrets & build dirs excluded)
├── timezone-restore.json             Temporary original Mac time zone saved while a session is active (deleted on restore)
├── profiles/<uuid>.json              Profile: resume text, JD, notes, stories, prep pack
├── sessions/<uuid>.json              SessionRecord: transcript, answers, ledger, report, flags, ratings, QA
├── traces/<uuid>/
│   ├── trace.jsonl                   one event per line (see tracing.md)
│   ├── blobs/<hash>.txt              full prompts, responses and the profile snapshot, stored once each
│   ├── me.m4a, interviewer.m4a       only with Record interview audio on
├── usage.jsonl                       model calls made outside sessions (prep, autofill, replays…): purpose, model and token counts only, for cost totals
├── logs/iview-YYYY-MM-DD.log         warnings and errors, kept 14 days
└── evals/
    ├── cases/<uuid>.json             regression test cases built from your labels
    └── runs/<timestamp>-replay|eval/ report.md, results.json
```

All JSON is plain and human-readable, and decoding is tolerant: files from older versions still load, with new fields defaulted.

**API keys** live in `secrets.json` in the data folder, readable only by your user account (mode 0600), never in `settings.json`, logs or traces. They are not in the Keychain, because a self-signed app that is rebuilt often makes the Keychain ask for your password on every read. Keys saved by earlier versions are moved out of the Keychain (service `com.local.iview`) once, by whichever mode runs first (app, CLI or MCP server), and deleted there. macOS may ask for your password for that one move; choose **Always Allow** so the delete doesn't ask again. If you deny a prompt, that key stays in the Keychain and the move is tried again next launch. Only the real data folder imports: a scratch `IVIEW_DATA_DIR` folder has its own `secrets.json` (copy the file over to share keys). If `secrets.json` can't be read, the next save moves it aside as `secrets.json.unreadable-<time>` instead of overwriting it. If an individual credential is malformed, valid entries remain available and the next edit saves an owner-only backup of the original. Treat the data folder like any file holding passwords: anything running as your user can read it, and Time Machine backs it up.

## What is never stored

- **Screenshots.** They stay in memory for one analysis.
- **Audio**, unless you turn on **Record interview audio** (off by default).
- **Keys** in settings, logs or traces (only in `secrets.json`).
- **Transcript and prompt text in logs.** Logs describe events ("Deepgram failed mid-session"), never content. Content lives only in the session's local trace.
- **Project secrets and build artifacts.** When you attach a project folder, `ProjectImporter` skips `.env` / `.env.*` (allowing only `.env.example`, `.env.sample`, `.env.template`), private keys and certificates (`.pem`, `.key`, `.p12`, `.pfx`, `.crt`, `id_rsa`, `secrets.*`, `credentials.*`, `*.tfvars`, `kubeconfig*`, `*service-account*.json`, `client_secret*.json`, `firebase-adminsdk*.json`, `GoogleService-Info.plist`, `google-services.json`, `local.settings.json`, `appsettings.*.json`), lockfiles, binaries, symlinks, `.gitignore` matches, and build/dependency folders (`node_modules`, `.git`, `.build`, `DerivedData`, `.venv`, etc.).

## Deleting data

- **One session:** Session History → trash icon. This removes the record, its trace, its blobs and any audio.
- **Everything:** Settings → Privacy & Data → **Delete All Data…** removes profiles, sessions, traces, logs, evals, settings and all API keys.
- **Test cases:** delete files in `evals/cases/`.

## Stealth

The overlay and every iView window set `NSWindow.sharingType = .none`. macOS then excludes them from screen sharing (Zoom, Meet, Teams…), screenshots and screen recordings.

Other properties:

- The overlay is a non-activating panel, so clicking it doesn't take focus from your call app.
- During a session or when only the overlay is open, iView stays out of the Dock and ⌘-Tab (it appears in the Dock only while management windows like Settings or Profiles are open outside a session).
- No bot joins the call, because audio is captured locally.

**Self-test.** The first time you start a session after launch, iView checks that the overlay really is hidden. You can re-run the check any time by clicking the shield badge in the toolbar.

1. It samples two captures of the overlay's screen area before hiding to measure normal background motion (such as live video).
2. It hides the overlay and captures again.
3. It compares the before/after captures against the background motion baseline. If they differ significantly, the toolbar shows a red **Visible in screen share** warning; in that case don't share that screen (share a single window instead).

`IVIEW_DEBUG_VISIBLE=1` makes windows capturable, for screenshots and demos only.

Recovery uses a recorded Stop to finish a missing or unfinished History entry. A damaged review or QA finding can be skipped individually when loading History. Notice text and malformed model replies stay out of ordinary logs.
