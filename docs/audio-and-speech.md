# Audio and speech

The code is in `Sources/iView/Audio/` and `Sources/iView/STT/`.

## Two streams, two speakers

iView never has to separate speakers, because each side has its own audio source:

| Speaker | Source | Implementation |
|---|---|---|
| You (`.me`) | Default microphone | `MicCapture`: `AVAudioEngine` input tap. With **Echo cancellation** on, Apple voice processing is enabled with other-audio ducking turned off, so the call volume doesn't drop. |
| Interviewer (`.interviewer`) | Everything your Mac plays, except iView itself | `SystemAudioTap`: a private Core Audio process tap (`CATapDescription(stereoGlobalTapButExcludeProcesses:)`) wrapped in a private aggregate device. It works with any call app (Zoom, Meet, Teams, Webex, Slack, browser calls…). |

iView's own process is excluded from the tap, so the mock interviewer's voice isn't transcribed twice.

The tap's aggregate device is clocked by the **default output device** (where your call plays), not the alert-sound device.

### Permission, and why "no interviewer" is usually a permission

There is no public API for the **System Audio Recording** permission, and without it a tap is created and started without any error, then delivers **digital silence** (every sample exactly zero). So:

- Before tapping, `SystemAudioPermission` asks TCC directly (`TCCAccessPreflight`/`TCCAccessRequest` for `kTCCServiceAudioCapture`, loaded with `dlopen`; `.unknown` if that isn't possible). Denied → an error notice that says where to allow it. Not asked yet → the system prompt.
- macOS grants it (and the microphone) **per build** when the app is signed ad hoc. Run `scripts/make-signing-cert.sh` once so rebuilds keep it, and install with `scripts/install.sh` so the copy in /Applications is the one you built.
- If the tap fails outright (no output device…), the session continues with the mic only and shows a warning, traced as `stt.engine state=systemAudioFailed`.

### Health checks during a session

`LiveTranscriber` counts, per channel, the buffers received and whether any carried sound. From 4 s after the start, until both channels have carried sound:

| Seen | Meaning | What happens |
|---|---|---|
| Mic delivers no buffers, or stays silent during an established conversation, with echo cancellation on | Voice processing yielding nothing (some Bluetooth headsets, another app holding the mic) | Mic restarted without voice processing, with a notice |
| Mic still delivers no buffers or stays silent during that conversation | Wrong input device, muted, or no permission | Error notice saying which |
| Tap delivers no buffers | Capture is stuck | Tap restarted once, then an error notice |
| Tap delivers only zeros **while another app plays audio** (`kAudioProcessPropertyIsRunningOutput`), after candidate speech is established, for 3 checks in a row, and the permission isn't known to be granted | Permission probably missing (call apps also play silence before anyone talks, so a granted permission never triggers this) | Warning notice with where to allow it |


Mock interviews insert the generated interviewer questions directly and capture only the candidate microphone. Quiet audio buffers are expected while waiting for a call. Silence-based notices require at least two finished turns on the opposite channel (more if configured) and the configured silence interval since its first turn. If candidate speech meets that threshold and the interviewer channel still carries only silence, iView gives one reminder to check the call’s output device or recording permission. Missing buffers and explicit device or permission failures are checked independently.

Capture also restarts when the **default output or input device changes** (`DefaultDeviceListener`; AirPods connecting as a call starts), and when `AVAudioEngine` reports a configuration change. Changes during session startup are queued. Every route restart clears the old channel’s buffer and sound history and rechecks capture health. A microphone that fails to open gets one retry after the new device has had a second to settle. Restarts are debounced and capped at five a minute per channel. Each is traced as `stt.engine state=captureRestarted`; each problem as `state=audioProblem`. Problems found while starting are shown together with the "Listening" notice instead of being replaced by it, and error notices stay until dismissed.

### Checking before an interview

**Settings → Speech → Check audio** plays a short sound and listens to both channels for 3 seconds (asking for any permission not yet answered), then says per channel whether it works and what to do if not. `iView --audio-check [--play] [seconds]` does the same from a terminal, but macOS then judges permission by the terminal app, not iView.

`AudioResampler` converts any input format to the format an engine needs, usually 16 kHz mono Int16.

## Speech-to-text engines

`STTEngine` is the protocol. Each engine instance handles one stream and emits `TranscriptEvent`s:

- `interim(text)`: words still being recognized;
- `final(text)`: stable text;
- `utteranceEnd`: the speaker paused long enough to end a turn.

| Engine | When | Details |
|---|---|---|
| `DeepgramEngine` | Speech = Auto (with a Deepgram key) or Deepgram only | WebSocket `wss://api.deepgram.com/v1/listen`. Model `nova-3` for en, es, fr, de, it, pt, nl, ja, ru and hi, otherwise `nova-2`. linear16 at 16 kHz with interim results, smart formatting, punctuation, VAD events, `endpointing=400` and `utterance_end_ms=1200`. On `nova-3` (skipped on `nova-2`), `STTKeyterms.extract` pulls up to 50 technical terms / 900 chars from the active profile and attached projects, including employer headers, company names and modern AI/backend vocabulary (zero LLM calls) and appends them as `keyterm` query parameters to reduce mishearing of stack terms. Interim results arrive in about 300 ms. A turn ends only on Deepgram's `UtteranceEnd` (1.2 s without words), not on `speech_final` after a 400 ms pause, so questions with a short pause aren't split. |
| `AppleSpeechEngine` | Speech = On-device, or Auto without a key, or as a fallback | `SpeechAnalyzer` + `SpeechTranscriber` (macOS 26), on device, with volatile results. The language is matched with `supportedLocale(equivalentTo:)`. The end of a turn is inferred from 1.1 s without new text. |

## Fallback

`LiveTranscriber` runs both engines and handles failure:

- **At start:** with Speech = Auto, if Deepgram can't connect, it shows a notice and switches both streams to on-device (`stt.engine state=fallback`).
- **Mid-session:** if the Deepgram connection drops with Speech = Auto, it stops both Deepgram engines and restarts on-device (`state=lost`, then `state=fallback`). During that handoff, each channel holds up to ten seconds of newly captured audio in memory and replays it in order when its local engine is ready. A longer handoff drops the oldest audio. This cannot recover words lost before the connection error was detected. With Deepgram only, it shows an error and transcription stops (`state=error`).

Both fallbacks go through one path (`fallBackToOnDevice`). Engines come from `LiveTranscriber.engines`, an `STTEngines` factory: `STTEngines.live` makes Deepgram or on-device engines with the saved key, and tests pass fakes (`FakeSTTEngine` in `TranscriberTests`) with `useAudioDevices = false` (engines run, no microphone or system tap) to exercise start failures, fallbacks and transcription.
- **Deepgram selected without a key:** `STTError.deepgramKeyMissing` is raised at start.

## The transcript

`Transcript` (`@MainActor`) turns events into `Utterance`s `{id, speaker, text, start, end}`:

- `final` text is appended to the speaker's open utterance, or opens a new one.
- `utteranceEnd` closes it (adding any pending interim text) and fires `onTurnEnd`, except for an interviewer turn that ends mid-sentence (below).

**Sentences cut by a pause.** Interviewers often pause for a moment mid-sentence ("So if you had to add a fourth processor to it, … what's the first thing you'd look at?"), and the engine ends the turn at the pause. When an interviewer turn's text, with any pending interim text, lacks terminal punctuation (except short complete acknowledgments), ends on a comma, dash, colon or trailing dots, or has a period after a stranded conjunction/article, `TurnJoin.looksUnfinished` holds it open for `TurnJoin.extraWait` (1.3 s, so 2.5 s of silence in all with Deepgram and 2.4 s with Apple's 1.1 s). If the interviewer goes on in that time, a final joins the same turn, which then ends at the engine's next end of turn (and may be held again); interim text alone starts the wait over, so speech that never becomes final can't keep the turn open for good. Otherwise the turn ends when the wait is up. Text ending in "?" or "!" never waits, nor does "." unless it follows a word a sentence never ends on ("…to the.", "…and."): streaming speech-to-text punctuates each piece without the words that follow, so a pause can put a period mid-sentence. Your own turns never wait. Ending the session ends any held turn at once (`Transcript.finishOpenTurns(notify: false)`), so it's decided and saved with the session. Holds are traced as `stt.turnHeld`. In 72 recorded interviews this rejoined 79% of the sentences cut by a pause and left 13% fewer interviewer turns to decide; the cost is 1.3 s more before a turn that ended mid-sentence is decided (an early answer may already be running by then). Live punctuation differs from the recorded transcripts' (Deepgram may put a period at a pause, and drops fillers), so check the share of interviewer turns with a `stt.turnHeld` event in the first real sessions.
- `onText(speaker, text, isInterim)` fires on every piece of text.

`AppState` wires these up:

- Interviewer turn ends go to `Copilot.onInterviewerTurn` and schedule an autosave.
- Your final text feeds the teleprompter and the mock interviewer's turn-taking.

`Transcript.format(_:interim:maxChars:)` renders the last N characters as `INTERVIEWER: …` / `CANDIDATE: …` lines for prompts. It is static, so replay can format a past moment the same way.

Typed questions and mock-interviewer questions are added with `addManual`; they are traced with `manual: true`.

## Level meters and silence watch

Every buffer's RMS level feeds the meters in the overlay's transcript strip, which update about every 120 ms.

The same loop watches for dead channels:

- `SilenceWatch` (a small value type fed one level sample per channel) decides when a channel went quiet or came back; `LiveTranscriber` traces what it reports.
- If a channel stays below the silence threshold for 45 s (the silent-channel setting below; never under 15 s), iView traces `audio.silent state=silent` (with `neverHeard: true` if the channel hasn't carried any sound yet this session) and logs a warning.
- When sound returns it traces `state=resumed` with the duration.
- After the session, `SignalDetector` flags:
  - `deadChannel` when a channel never carried sound, never recovered, and the other side produced the configured number of turns (at least one);
  - `silentChannel` when a working channel went silent for 45 s or more while the other side took at least 2 turns. For an interviewer channel already heard in the session, a minimum of 120 s (or twice the configured threshold, if longer) and three candidate turns (or the configured count, if greater) allows for extended answers. A configured count of zero still removes the turn requirement.

  One side is often quiet while the other gives a long answer, which is why mid-session silence also needs the other side to keep talking. Both values are adjustable in Settings → Automatic Flags (0 turns flags any silence that long). Either flag usually means a broken tap or the wrong input or output device.

## Changing language mid-call

Picking another language in the overlay's context pill during a session calls `LiveTranscriber.changeLanguage(to:)`. It stops both engines and starts them again in the new language, keeping Deepgram if it was in use. The change is traced as `stt.engine state=languageChanged`. Answers switch language straight away, because the language rule is part of every prompt.

## Recording (optional)

With Settings → Privacy & Data → **Record interview audio** on, `SessionAudioRecorder` saves `traces/<session>/me.m4a` and `interviewer.m4a`: AAC, 16 kHz mono, 32 kbps, about 0.25 MB per minute per side.

- Buffers are resampled on the audio thread and written on a serial queue.
- Each file's first-buffer time is traced as `audio.start`, so the Debrief can play from any moment.
- Recording failures are logged and don't stop the session.

## Running without audio

`IVIEW_NO_AUDIO=1` (or `LiveTranscriber.audioEnabled = false` in tests) skips permissions and capture entirely. The session runs on typed questions only. This is used for key-free demos and end-to-end tests.

Stopping during a permission request cancels capture startup. A later permission grant takes effect on a subsequent start. If Auto falls back to on-device speech during startup, the listening notice includes the reason.

If at least three interviewer turns span a minute and the active microphone has produced no candidate transcript, the overlay warns once, automatically retries microphone capture without echo cancellation if it was on, and shows an inline **No mic speech · Retry** button beside the **You** level meter (which clears once microphone words arrive). The “You” transcript is the input to teleprompter dimming and spoken-word highlighting.
