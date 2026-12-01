# User guide

## The menu bar

iView has no Dock icon. Its menu-bar menu has:

- Show / Hide Overlay
- Start / Stop Session
- Profiles & Prep…
- Mock Interview…
- Phone Mode…
- Session History…
- Settings…
- Quit iView

## Profiles and prep

A **profile** is one target interview: your resume plus one job. Create one per application in **Profiles & Prep**, and mark the one you're interviewing for with **Use for interviews**. That is the *active profile*, and every live answer is tailored to it.

| Tab | Contents |
|---|---|
| Basics | Profile name, your name, target role, company, interview stage, screening answers (salary expectation, logistics such as notice period and visa, why you're leaving), and custom instructions for this profile |
| Resume | Import a file (PDF, DOCX, DOC, RTF, RTFD, ODT, HTML, TXT, Markdown) or paste text. Only the extracted text is stored. |
| Job & Company | The job description (paste, import, or fetch from a URL) and company notes |
| Story Bank | STAR stories (situation, task, action, result, tags). Mark made-up ones as Invented. |
| Documents | Extra context: project write-ups, prepared answers, notes |
| Prep | Generate a prep pack (see below) |

**Prep pack** (one call to the main model, using your creativity setting):

- **Tell me about yourself:** a 60–90 second pitch aimed at this job.
- **Gap analysis:** the job's 6–10 key requirements, your evidence for each (strong, partial or gap), and how to talk about the gaps.
- **STAR stories:** 8–12 stories, added to the Story Bank. Some may be invented where your resume lacks one; invented details are marked.
- **Likely questions:** 20–28 questions across interview stages, each with a ready answer.
- **Questions to ask them** and **compensation talking points**.
- **Story Ledger seed:** every specific claim (real or invented) the live copilot must stay consistent with.

Profiles can also be filled in from Claude through the [MCP connector](mcp.md), for example "research this company and prepare me".

## The overlay

The overlay floats above every window and every Space, including full-screen apps. Screen sharing, screenshots and recordings can't see it (see [stealth](data-and-privacy.md#stealth)). It never takes keyboard focus away from your call app.

From top to bottom:

- **Toolbar:**
  - Start/Stop with a timer;
  - the interview language. Changing it mid-call restarts transcription in the new language;
  - the **mode lock** (Auto mode, or force one interview type);
  - the **model** in use, with a quick switch for the main model and a link to Model settings;
  - the stealth badge (click it to re-test);
  - ⚑ flag (while a session is running);
  - Profiles, Settings, Hide.
- **Notices:** short messages, plus the flag toast after ⇧⌘B.
- **Transcript strip:** the last two lines of the conversation (You in green, Them), one line each with the newest words visible, plus live level meters for both channels.
- **Answer card:**
  - the question and its mode;
  - the **instant line** (what to say right now) and three key points;
  - the **full script**.

  In the script:
  - <span style="color:#1a6bd9">⟪sourced⟫</span> facts come from your resume or documents;
  - <span style="color:#d97300">⟦invented⟧</span> details were made up to fill a gap;
  - as you speak, points you've covered dim and the next one is highlighted (the teleprompter);
  - if you pause mid-answer without covering anything new, a **SAY NEXT** line shows the next point above the script.

  System design answers come in stages you step through with ⇧⌘← / ⇧⌘→. The teleprompter follows the visible stage.
- **Refine chips:** Shorter, More detail, Add an example, Simpler, More technical, Add metrics, Copy. Coding answers also get Solve, Explain, Debug, Optimize and Hint.
- **Action bar:**
  - Answer now, Recap, Follow-ups (likely next questions), Ask them (questions for the interviewer);
  - Analyze screen;
  - a brief "No question detected" when auto-detect decides the interviewer's turn needs no answer;
  - an **Auto** toggle for auto-answer.
- **Input bar:** type a question to answer, or an instruction to refine the current answer.

## Hotkeys

They work everywhere, even while your call app is focused. You can rebind them in Settings → Hotkeys.

| Keys | Action |
|---|---|
| ⇧⌘↩ | Start / stop session |
| ⇧⌘A | Answer now (answer the last question even if auto-detect missed it) |
| ⇧⌘S | Analyze screen (screenshot plus vision model) |
| ⇧⌘D | Add a screenshot to the queue (analyzed together with the current screen, at most 10 in all) |
| ⇧⌘H | Hide / show the overlay |
| ⇧⌘X | Click-through (the overlay ignores the mouse) |
| ⇧⌘↑ / ⇧⌘↓ | Scroll the answer |
| ⇧⌘← / ⇧⌘→ | Previous / next answer, or system-design stage |
| ⇧⌘R | Recap so far |
| ⇧⌘F | Predict follow-ups |
| ⇧⌘B | Flag this moment (something went wrong) |

## Interview types

Each question is classified into one of 15 modes. Each mode has its own answer playbook (details in [copilot.md](copilot.md#interview-modes)):

- small talk;
- screening;
- motivation;
- behavioral (STAR);
- resume deep-dive;
- technical concept;
- coding;
- system design;
- SQL / data;
- product / case;
- quiz / assessment;
- compensation;
- culture fit;
- your questions for them;
- general.

To force one mode, use the mode lock in the toolbar, for example during a whole coding round.

## Screen analysis (coding, quizzes, diagrams)

Press ⇧⌘S. iView hides itself from the capture, takes a screenshot of the chosen display (Settings → Overlay & Privacy), and sends it to the vision model together with the transcript.

- For a problem that doesn't fit one screen, press ⇧⌘D on each part first, then ⇧⌘S.
- The arrow next to Analyze offers Solve, Explain, Debug my code, Optimize and Next hint (one nudge toward the solution without solving it).
- Coding answers follow a fixed layout: Clarify, Approach, Code, Complexity, Edge cases & tests, and a Talk track to say while typing.
- The language is set in Settings → Answers → Coding (default: auto-detect).

Screenshots stay in memory and are never saved.

## Mock interview

**Mock Interview…** opens a practice session:

1. Pick the interview type and the number of questions.
2. The AI interviewer reads each question aloud with text-to-speech (optional), waits for you to finish, then moves on.
3. You can show copilot hints while answering, or practice without them.
4. When it ends you get a report.

Mock sessions are saved and tagged "Mock".

## Phone Mode

**Phone Mode…** starts a small web server on your Mac (port 8765) and shows a QR code once the server is listening. If the port is taken (by another app or a second copy of iView), Phone Mode turns itself off and says so. Open it on your phone, on the same network, to read answers there instead of on your screen. This is useful when you share your whole screen and don't want to rely on the overlay being hidden.

- The page has buttons for previous, answer, screen, recap, flag (⚑) and next.
- The URL contains a random token, and only devices with the link can connect.

## Session History

Every session is saved automatically while it runs, even one that captured nothing (that's usually the evidence of an audio problem; delete it if you don't need it). Sessions interrupted by a crash are recovered on the next launch and marked "recovered".

Each session has these tabs:

| Tab | Contents |
|---|---|
| Debrief | A moment-by-moment timeline of what was said, what the copilot did and how fast, and every flag. Rate answers, edit flags, play recorded audio, save test cases, run Copilot QA. See [improving.md](improving.md). |
| Report | The coaching report: overall score, strengths, things to improve, interviewer signals, and per-question feedback with a stronger answer, next steps and a thank-you email draft. It's generated automatically for longer sessions, or on demand. |
| Transcript | Who said what |
| Suggested answers | Everything the copilot suggested |
| Notes & claims | Your notes, and the claims you made (the Story Ledger) |

The toolbar has:

- **Insights:** copilot quality by build and prompt version.
- **Ask about past sessions:** for example "what did I say about Kafka at Stripe?"
- **Export…:** saves a session as Markdown.

## Flagging problems

Press **⇧⌘B** (or ⚑ in the overlay or on your phone) the moment the copilot lets you down. A toast offers categories for 8 seconds; picking one is optional:

- missed question;
- wrong question;
- too slow;
- weak answer;
- wrong facts;
- transcript error;
- other.

When the session stops, iView also adds automatic flags for patterns it can detect, such as pressing Answer now right after it skipped a question, or a slow first line. Review everything in the Debrief tab. See [improving.md](improving.md).

## Settings reference

| Tab | Setting | Default | Notes |
|---|---|---|---|
| Providers | API keys (Anthropic, OpenAI, Gemini, Deepgram), Ollama URL | — | Stored in the Keychain. Test checks the key. |
| Models | Provider and model for the fast, main and vision roles | Haiku 5.5 / Sonnet 5.5 / Sonnet 5.5 | Refresh list fetches the provider's models |
| Speech | Engine: Auto, Deepgram only, or On-device only | Auto | Auto uses Deepgram when a key is set and falls back to on-device |
| Speech | Interview language | en-US | 29 languages; answers are written in this language too |
| Speech | Echo cancellation on my microphone | On | Stops the interviewer's voice leaking into your mic when you aren't using headphones |
| Answers | Auto-answer | On | Answers when the interviewer asks something |
| Answers | Instant line first, then the full script | On | A first line in about a second from the fast model |
| Answers | Double-check answers | Off | The fast model checks each script against your resume and earlier claims |
| Answers | Format: key points, bullets or full script | Bullets | |
| Answers | Length: short, medium or long | Medium | About 20–40 s, 45–75 s or 90–120 s spoken |
| Answers | Tone | Confident | Confident, friendly, formal, casual, humble |
| Answers | Use STAR for behavioral questions | On | |
| Answers | Creativity: strict, balanced or bold | Balanced | How far answers may invent beyond your resume |
| Answers | Custom instructions | — | Applied to every answer |
| Answers | Coding language | Auto | |
| Answers | Automatic flags: slow first line, slow answer, slow coding / system design answer | 2 s, 4 s, 4 s | When a slow response is flagged after the session. Raise the coding / system design one if those answers are flagged too often; they think longer by design. |
| Answers | Automatic flags: silent channel, other side's turns | 45 s, 2 turns | Flags a channel that went quiet while the other side kept talking; 0 turns flags any silence that long. A channel that never picks up sound is always flagged. |
| Hotkeys | Every action | See the table above | Reset to defaults |
| Overlay & Privacy | Overlay opacity | 0.92 | 0.35–1.0. Click-through is ⇧⌘X. |
| Overlay & Privacy | Display to capture | The overlay's display | For screen analysis |
| Overlay & Privacy | Record interview audio | Off | Saves both sides as audio files next to each session |
| Overlay & Privacy | Open data folder, Delete all data… | | Delete removes profiles, sessions, traces, settings and API keys |
| Connectors | Claude Desktop install, Claude Code command, JSON config | | See [mcp.md](mcp.md) |
