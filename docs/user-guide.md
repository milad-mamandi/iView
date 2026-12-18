# User guide

## The menu bar

Select a panel once from the iView menu to bring it forward, including a minimized panel. While Settings, Profiles & Prep, Session History or Mock Interview is open, it also shows in the Dock and in ⌘-Tab, so a window left behind another app (say, while you copy a job description from the browser) is one ⌘-Tab away; it leaves the Dock when you close them. During an interview it stays out of the Dock and ⌘-Tab, so a shared screen never shows it.

The usual editing shortcuts (⌘C, ⌘V, ⌘X, ⌘A, ⌘Z) work in every text field, and ⌘W closes a window.

Its menu-bar menu has:

- Show / Hide Overlay
- Start / Stop Session
- Profiles & Prep…
- Mock Interview…
- Session History…
- Settings…
- Quit iView

## Profiles and prep

A **profile** is one target interview: your resume plus one job. The profile you're interviewing for is the *active profile*, and every live answer is tailored to it.

Profile selectors show your name, company and role, followed by the stage and any custom profile label. If your name is empty, the profile label comes first. After you change a generation input, **Review Ready Answers** or **Review Prep** appears in Profiles & Prep. When opening an older profile, the editor checks session snapshots for the earliest matching saved material. Choose **Refresh Ready Answers** or **Refresh Prep Pack** in the affected section. Refresh runs one model call and replaces the saved material in that section. Edits to the profile label alone leave the preparation current.

**Creating one takes a resume.** Click **New profile** in Profiles & Prep and drop your resume (or click to choose it). Optionally:
- paste the job description, a link to the posting (it's fetched), or drop a file;
- drop anything else (notes, project write-ups, the recruiter's email) or type a note such as "second round, system design".

Your **name, headline and location** are read from the resume's header straight away, without a model (so they're right even if no AI provider works); the model then fills the rest. The location comes from the contact lines, never from a past job, and sets the **time zone** (Bucharest, Romania → Europe/Bucharest; Austin, TX → America/Chicago; "Toronto, CA" is Canada, "Los Angeles, CA" California). In states and countries with several zones, the city decides, else the main zone is used until the weather lookup finds the city. Check them in Basics. File imports run in the background without blocking the window; PDFs whose fonts drop ligatures ("pla orms") or inline punctuation are repaired and scanned PDFs are read with on-device CPU OCR, and for Word files, text in headers, footers, text boxes and tables is included.

**Editing and deleting.** Select a profile and change anything in its sections (Basics, Resume, Job & Company, Stories, Documents, Ready Answers, Prep: one click each in the bar under its name); edits save as you type. To delete one, use **Delete** next to its name or right-click it in the list → Delete…; both ask before deleting. Deleting removes the profile's resume, job description, stories, ready answers and prep, but your saved interview sessions stay.

**Picking the profile for this interview.** Before you start, pick it from the context pill in the overlay toolbar, in Settings → General, or with **Use for interviews** in Profiles & Prep. Once a session is running the choice is locked: the menu shows the profile in use, and switching or deleting it waits until you stop. A profile you create during a session doesn't become active until the next one.

Click **Create profile**. It becomes active immediately; in the background iView fills in the profile name, your name, the role, the company, your location and (if your note says) the interview stage, then writes your ready answers. A spinner next to the profile shows it's still working. Anything you type yourself is never overwritten. "Start blank instead" gives an empty profile.

| Tab | Contents |
|---|---|
| Basics | Profile name, your name, target role, company, interview stage, **where you are** (city, state or region, country, and time zone: automatic from the place, or pick one), screening answers (salary expectation with its currency, gross or net and period; B2B or contractor rate; contract types; notice period; earliest start; working hours; planned time off; other interview processes; other logistics such as location, remote or relocation, and visa; why you're leaving: the copilot states these exactly and never makes them up, and with one left empty it names no figure or date. Regenerate ready answers after filling them in, so their logistics answers use them), and custom instructions for this profile |
| Resume | Import a file (PDF, DOCX, DOC, RTF, RTFD, ODT, HTML, TXT, Markdown) or paste text. Only the extracted text is stored. |
| Job & Company | The job description (paste, import, or fetch from a URL) and company notes |
| Story Bank | STAR stories (situation, task, action, result, tags). Mark made-up ones as Invented. |
| Documents | Extra context: project write-ups, prepared answers, notes |
| Ready answers | Short answers for questions that come up in almost every interview and the ones that catch you off guard, grouped by phase. Generated automatically for quick profiles; Generate, edit, add or delete here. |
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
  - **Start** (green); while a session runs it shows a red recording dot and the timer, and clicking it stops;
  - the **context pill**: the profile for this interview, the interview type and language. Click it to switch:
    - the **profile** (pick it before you start; locked while a session runs);
    - the **language**. Changing it mid-call restarts transcription in the new language;
    - the **interview type** (Auto-detect, or force one type: the mode lock);
    - the **coding language** (Auto-detect, or pick Python, Go, TypeScript, etc. without leaving the overlay);
    - the **model**: pick by question type on or off (see below), a quick switch for the main model, and Model Settings…;
  - on the right: the stealth shield (click it to re-test), 📖 **Ready answers** (⌃⌥G), ⚑ flag (while a session is running), Settings, and Hide (—).
- **Notices:** short messages, plus the flag toast after ⌃⌥B.
- **Transcript:** the last two lines of the conversation (YOU in green, THEM in yellow), one line each with the newest words visible, under live level bars for both channels. If no microphone words arrive during a call, an inline **No mic speech · Retry** button appears beside **You** to restart mic capture without echo cancellation.
- **Section tabs & Project context.** **Local facts**, **Introduction**, and **Answer** stay visible in a segmented section bar below the action bar before, during, and after a session, with a **Project** button on the right. **Local facts** shows your profile's city, local time (with weather fetched at session start), and ready answers by phase. **Introduction** shows your full 60–90 second multi-paragraph self-introduction and walkthrough (with Copy and Edit shortcuts, or a **Generate introduction** button plus an offline fallback greeting when none are prepared yet). Greetings leave the selected **Local facts** or **Introduction** tab visible; a detected interview question selects **Answer** (and shows a live dot while streaming or the answer count when browsing other tabs). Use ⌃⌥G to toggle between ready answers and the script.
- **Project context (walkthroughs).** Click **Project** in the overlay to attach a local project folder when an interview walks through a codebase. iView indexes the folder structure, docs, manifests, and source files (automatically skipping `.env` files, keys/certificates, lockfiles, binaries, `.gitignore` matches, and build/dependency folders like `node_modules`, `.git`, `.build`). Once attached, the button turns blue with the project's name; click it to trigger **Walk through \<project\>**, **Copy MCP Prep Prompt** (to paste into Claude Code, Claude Desktop, or Antigravity so your subscription writes a concise brief, stories, and Q&As without spending live API tokens), **Reload from Disk**, **Remove**, or **Add Project Folder…**. Attached projects stay saved across launches and sync live when added or removed via MCP (`add_project` / `remove_project`).
- **Answer card:**
  - the question, its type, the model that answered, a **Stop** button while streaming, and ‹ 1 of 3 › to step through earlier answers;
  - the **instant line** (what to say right now) and three key points;
  - the **full script**.

  In the script:
  - <span style="color:#1a6bd9">⟪sourced⟫</span> facts come from your resume or documents;
  - <span style="color:#d97300">⟦invented⟧</span> details were made up to fill a gap;
  - as you speak, points you've covered dim and the next one is highlighted (the teleprompter) — across the Answer script (including the optional opener), Introduction paragraphs, and Ready answers;
  - if you pause mid-answer without covering anything new, a **SAY NEXT** line appears below the script with the next point.

  System design and staged screen answers come in stages you step through with ⌃⌥← / ⌃⌥→ (or click **Diagram** in the stage bar to jump straight to the shapes). The teleprompter follows the visible stage. Architecture diagrams render as color-coded whiteboard shapes (`Client`, `LB/Gateway`, `Service`, `Queue`, `Cache`, `Database`) with a **Visual | ASCII** toggle and one-click ASCII copy. Copyable AI tool prompts (```` ```prompt ```` blocks) render as wrapped **PROMPT** cards with a one-click Copy button.
- **Refine chips:** mode-aware quick rewrites (for example **Optimize / Dry run / Edge cases / Simpler** for coding, **Next prompt / Parallel move / Diff checks / Shorter** for AI coding, **Update diagram / Deeper dive / Failure modes / Shorter** for system design, or **Shorter / More detail / Add an example** for general questions) plus ⋯ and Copy on the right. Screen answers can also be refined and copied, and show quick screen actions (**Next prompt**, **Explain**, **Debug my code**, **Optimize**, **Architecture / Draw**, **Next hint**).
- **Action bar:**
  - **Answer now** (filled, the main action), Recap, Follow-ups (likely next questions), Ask them (questions for the interviewer). When the overlay is narrow, Recap, Follow-ups and Ask them fold into ⋯;
  - **Screen**: click **Screen** to analyze the full display (⌃⌥S), click the crop icon next to it to drag-select a partial area (⌃⌥⇧S), or open the arrow menu for Re-capture Last Area, Analyze Queue Only, task-specific captures (**Next prompt**, **Solve**, **Explain**, **Debug my code**, **Optimize**, **Architecture / Draw**, **Next hint**), **Select Area For…**, and queueing full or partial screenshots;
  - a brief "No question detected" when auto-detect decides the interviewer's turn needs no answer;
  - an **Auto** toggle for auto-answer.
- **Input bar:** choose **Ask** for a typed interview question, **Refine** to revise the current answer, **Coach** for direct guidance (such as “next step?” or “summarize what we agreed”), or **Steer** to set an instruction for the rest of the session. Press Return to submit. The steering chip shows the active instruction and its × clears it.

Before the first answer, the card shows what to do next (including a shortcut to add your resume if no profile is picked) and the main hotkeys.

## Hotkeys

They work everywhere, even while your call app is focused. Defaults use `⌃⌥` (`Ctrl+Opt`) so they never clash with macOS or Chrome shortcuts (existing installs on the old `⇧⌘` defaults migrate automatically unless customized; if you use macOS VoiceOver, rebind `⌃⌥` actions in Settings → Shortcuts). You can rebind, disable, or reset any shortcut in **Settings → Shortcuts** — including keyboard combos, F-keys, or **mouse buttons** (Middle Click, Mouse 4/5 side buttons, or modifier + click).

When you bind a mouse button, granting **Accessibility** lets iView swallow that click so Mouse 4/5 doesn't also trigger Chrome Back/Forward (without Accessibility, mouse shortcuts still fire iView via fallback monitors). Settings → Shortcuts also flags any binding that collides with another action or a common macOS/Chrome shortcut.

| Keys | Action |
|---|---|
| ⌃⌥↩ | Start / stop session |
| ⌃⌥A | Answer now (answer the last question even if auto-detect missed it) |
| ⌃⌥S | Analyze screen (full display + vision model) |
| ⌃⌥⇧S | Analyze selected area (stealth drag-to-select partial screenshot) |
| ⌃⌥W | Architecture / Draw screen (fast whiteboard shape diagram + draw-next cues) |
| ⌃⌥E | Re-capture last selected area |
| ⌃⌥D | Add a full screenshot to the queue (analyzed together with the next analysis, at most 10 in all) |
| ⌃⌥⇧D | Add a selected area to the queue |
| ⌃⌥Q | Analyze queued screenshots (without adding a new capture) |
| ⌃⌥H | Hide / show the overlay |
| ⌃⌥X | Click-through (the overlay ignores the mouse) |
| ⌃⌥Z | Toggle focus mode (hide chrome and maximize script) |
| ⌃⌥↑ / ⌃⌥↓ | Scroll the answer |
| ⌃⌥← / ⌃⌥→ | Previous / next answer, or staged section |
| ⌃⌥R | Recap so far |
| ⌃⌥F | Predict follow-ups |
| ⌃⌥B | Flag this moment (something went wrong) |
| ⌃⌥G | Show / hide ready answers |

## Interview types

Each question is classified into one of 18 modes. Each mode has its own answer playbook (details in [copilot.md](copilot.md#interview-modes)):

- small talk;
- screening;
- motivation;
- behavioral (STAR, CARL, or freeform);
- resume deep-dive;
- technical concept;
- coding;
- AI coding (live building with Codex, Claude Code, or Cursor — scoped copyable prompts, parallel/pacing moves, diff checks);
- debug / review (debugging, incident triage, PR and AI-code review);
- system design;
- SQL / data;
- product / case;
- quiz / assessment, including rapid-fire questions with one right answer (the answer comes first, alone on one line);
- compensation;
- culture fit;
- AI tools ("how do you use AI in your work?");
- your questions for them;
- general.

To force one mode, pick it under Interview type in the toolbar's context pill, for example during a whole coding round.

## Ready answers and small talk

Some questions come up in almost every interview, and a few catch people off guard. Each profile keeps short ready answers for them, by phase:

| Phase | Examples |
|---|---|
| Opening | How are you? Where are you based? What time is it there? How's the weather? |
| Introduction | Tell me about yourself (full 60–90 s multi-paragraph script); walk me through your resume (multi-paragraph narrative); your current role in one line |
| Experience | Highlights per role; biggest achievement; why you're leaving; why this company |
| Logistics | Notice period; remote or relocation; work authorization; salary; time-zone overlap |
| Curveballs | Weakness; failure; resume gaps; why hire you; five years; what you know about us; hobbies |
| Closing | Questions for them; a closing pitch; thanks and next steps |

- **Where you are** comes from the profile's city, state and country. **Local time** uses the profile's time zone (picked, or worked out from the place; never this Mac's when the profile has a place iView can't place, in which case no time is stated). **Today's weather** is looked up at session start from Open-Meteo; only the city name is sent, and you can turn it off in Settings → Privacy & Data.
- When the interviewer asks something that matches a ready answer ("so where are you calling from?"), it appears **instantly** as the first line, before any model answers.
- Every answer also knows where you are and the time there, so small talk is accurate even without a ready answer.

## Which model answers

You don't need to know the interview type in advance. Each question's type is detected as it's asked, and the answer goes to a model tier chosen for speed first:

| Tier | Model | Used for (default) |
|---|---|---|
| Fast | The fast model, no extra thinking | Small talk, screening, culture, salary, your questions for them, general |
| Balanced | The main model, light thinking | Behavioral, motivation, resume deep-dives, technical concepts, AI tools, quizzes, SQL, product |
| Deep | The main model, more thinking and room for code | Coding, debug / review, system design |

- The optional opener gives you a single sentence while a new Balanced or Deep answer starts. Follow-ups skip the opener call.
- Automatic short factual résumé follow-ups use Fast unless you set a résumé tier. Other follow-ups retain at least the previous tier. New questions and follow-ups select their answers immediately. Previous and Next still let you revisit earlier scripts.
- Screenshots always go to the vision model.
- Switch between the **Default** (Claude Haiku 5.5 / Sonnet 5.5) and **Intro / Budget** (DeepSeek V4.1 Flash via OpenRouter across all roles, tuned for fast, low-cost intros and recruiter screens) presets, change any tier, or turn routing off in Settings → Models or from **Model** in the toolbar's context pill.

## What a session costs

iView tracks what each session costs you using exact provider-reported charges where available (OpenRouter `usage.cost` and cancelled-stream generation lookups), and estimates all other calls from reported token counts and the providers' list prices:

- **During a session:** the overlay shows the running estimate next to the transcription engine (for example `$ 0.18`). Secondary-click it for the breakdown: model calls by purpose (answers, first lines, question detection…) and Deepgram transcription.
- **When it ends:** the "Session saved" notice says what it cost.
- **Afterwards:** Session History shows each session's cost in the list and in its header (hover ⓘ for the breakdown), and **Total so far** under the list. A session's cost includes its coaching report and Copilot QA, which are written after it ends.

What's counted:

- **Model calls**, including ones cut short (the provider still bills the prompt) and cached prompt tokens at the cache rate. Calls to Ollama are free.
- **Deepgram** per minute of audio per side: the mic and the call audio are two streams. On-device transcription is free.
- **Work outside sessions:** profile prep, ready answers, autofill, asking about past sessions, replays and evals. These count toward **Total so far** (hover it to see sessions and outside work apart), not toward any one session. They're logged from this version on; earlier ones weren't recorded.
- Not counted: anything a provider bills beyond tokens (taxes, fees, minimums).

The built-in prices cover the Claude, GPT-5, Gemini 2.5, Grok 4, Mistral and DeepSeek models iView suggests (including `deepseek/deepseek-v4.1-flash`). When using OpenRouter, live per-call charges come directly from OpenRouter's response (even for models not in the built-in price list), and Settings → AI Providers / the cost tooltips also show your OpenRouter key's daily, monthly, and remaining budget when available. For any other model, or if your price differs, enter it in Settings → Models → Prices. Calls to a model with no price or exact charge are left out of the figure: the breakdown counts them, and the overlay shows the estimate in orange with a "+" (it's at least that much). Estimated figures are a guide; your provider's bill is the final word. `iView --costs` prints the same figures in Terminal ([tuning.md](tuning.md#cli-reference)).

## Screen analysis (coding, quizzes, diagrams)

Press **⌃⌥S** for the full display or **⌃⌥⇧S** (or the crop icon in the overlay) to drag-select a partial area of the screen. The area selector uses stealth non-activating panels (`sharingType = .none`), so it stays invisible to screen sharing and never steals focus from Chrome or your editor; press **Esc** or **Right-click** to cancel.

- **Partial & multi-part capture:** press **⌃⌥D** (full screen) or **⌃⌥⇧D** (selected area) to queue up to 10 screenshots, then **⌃⌥Q** (**Analyze Queue Only**) when ready, or **⌃⌥S** to include a fresh full capture. Press **⌃⌥E** (**Screen → Re-capture Last Area**) to re-grab the same region in one step.
- **Fast compression:** **Settings → Overlay → Screenshot quality** defaults to **Balanced** (max 1568 px edge, sRGB JPEG, adaptive byte budget around 360 KB) for fast vision uploads without losing code or diagram readability. Switch to **Fast** (1280 px, ~220 KB) on slow connections or **High detail** (2000 px) for dense multi-pane screens.
- **Actions:** the Screen menu and post-answer chips offer **Solve**, **Explain**, **Debug my code**, **Optimize**, **Architecture / Draw** (reads the whiteboard/prompt, renders a visual shape diagram, and gives a **Draw next** checklist), and **Next hint** (low-effort fast nudge under 40 words).
- Coding answers follow a fixed layout: Clarify, Approach, Code, Complexity, Edge cases & tests (with a step-by-step dry run), and a Talk track to say while typing.
- The coding language is set in Settings → General → Coding language or directly from the overlay's context pill (default: auto-detect).

Screenshots stay in memory and are never saved.

## Mock interview

**Mock Interview…** opens a practice session:

1. Pick the interview type and the number of questions.
2. The AI interviewer reads each question aloud with text-to-speech (optional), waits for you to finish, then moves on.
3. You can show copilot hints while answering, or practice without them.
4. When it ends you get a report.

Mock sessions are saved and tagged "Mock".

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

Press **⌃⌥B** (or ⚑ in the overlay) the moment the copilot lets you down. A toast offers categories for 8 seconds; picking one is optional:

- missed question;
- wrong question;
- too slow;
- weak answer;
- wrong facts;
- transcript error;
- other.

When the session stops, iView also adds automatic flags for patterns it can detect, such as pressing Answer now right after it skipped a question, or a slow first line. Review everything in the Debrief tab. See [improving.md](improving.md).

## Settings reference

Settings has a sidebar like System Settings: click a section to open it, or type in the search field to find a setting by name (Return opens the first match).

| Section | Setting | Default | Notes |
|---|---|---|---|
| General | Profile | — | The profile for the next interview; locked while a session runs |
| General | Interview language | en-US | 29 languages; answers are written in this language too |
| General | Coding language | Auto | |
| General | Match Mac time zone to profile | On | Switches your Mac's time zone (UTC clock unchanged) to the active profile's location when a real session starts and restores it on stop or relaunch; use **Set up silent switching…** once to avoid admin prompts |
| General | Answer automatically | On | Answers when the interviewer asks something |
| General | Instant line first | On | A first line in about a second from the fast model |
| General | Start on long questions early | On | When the interviewer talks for a while, the answer starts before they finish; if the question then grows, the answer is rewritten in place, keeping its opening |
| General | Double-check answers | Off | The fast model checks each script against your resume and earlier claims |
| Answer Style | Format: key points, bullets or full script | Bullets | |
| Answer Style | Length: short, medium or long | Medium | About 20–40 s, 45–75 s or 90–120 s spoken |
| Answer Style | Tone | Confident | Confident, friendly, formal, casual, humble |
| Answer Style | Behavioral answer method | STAR | CARL emphasizes what you learned. Freeform omits the labeled structure. |
| Answer Style | Creativity: strict, balanced or bold | Balanced | How much illustrative detail to include while grounding actual experience in your resume and speech |
| Answer Style | Custom instructions | — | Applied to every answer |
| Models | Preset: Default, Intro / Budget, or Custom | Default | Applies a model set to Fast, Main and Vision at once; Intro / Budget uses `deepseek/deepseek-v4.1-flash` via OpenRouter. Custom choices stay saved under Custom when switching presets. |
| Models | Provider and model for the fast, main and vision roles | Haiku 5.5 / Sonnet 5.5 / Sonnet 5.5 | Any provider per role; the list button shows the provider's models and can refresh them |
| Models | Use another provider when a key is missing | On | The same model through OpenRouter, else another provider you saved a key for; your resume and the conversation then go to that provider. Off: calls to a provider without a key fail. |
| Models | By question type: on/off and a tier per type | On, speed-first (see above) | |
| Models | Prices: input and output $ per million tokens for each model in use, and Deepgram $ per minute | Built-in list prices | Blank uses the built-in price. Used only for cost estimates. |
| AI Providers | API keys (Anthropic, OpenAI, Gemini, xAI, Mistral, DeepSeek, OpenRouter, Deepgram), Ollama URL | — | Saved on this Mac (`secrets.json` in the data folder) as you type. Test checks the key. OpenRouter gives one key for models from every vendor. |
| Speech | Engine: Auto, Deepgram only, or On-device only | Auto | Auto uses Deepgram when a key is set and falls back to on-device |
| Speech | Interview language | en-US | Same setting as in General |
| Speech | Echo cancellation | On | Stops the interviewer's voice leaking into your mic when you aren't using headphones |
| Overlay | Background opacity | 92 % | 35–100 % background translucency (text stays at full contrast). Click-through is ⌃⌥X (also toggleable from the menu-bar icon, with a dashed border and `Click-through` badge). Focus mode is ⌃⌥Z. |
| Overlay | Script font size | 13.5 pt | 12–22 pt (or press `⌘+` / `⌘-` in the overlay) |
| Overlay | Hidden from screen sharing: Verify Now | | Runs the stealth self-test and shows the result |
| Overlay | Display to capture | The overlay's display | For screen analysis |
| Overlay | Screenshot quality | Balanced | Fast (smaller upload), Balanced (recommended), or High detail; converts to sRGB JPEG with adaptive byte-budget compression |
| Shortcuts | Every action, grouped by Session, Answers, Navigation and Screen | `⌃⌥` clash-free defaults (see table above) | Click a shortcut, press keys or a mouse button (Middle, Mouse 4/5, modifier + click); disable or reset per row; flags clashes and duplicates |
| Privacy & Data | Record interview audio | Off | Saves both sides as audio files next to each session |
| Privacy & Data | Look up today's weather | On | Sends only the profile's city name to Open-Meteo at session start |
| Privacy & Data | Data folder (Show in Finder), Delete All Data… | | Delete removes profiles, sessions, traces, settings and API keys |
| Automatic Flags | Slow first line, slow answer, slow coding or design answer | 2 s, 4 s, 4 s | When a slow response is flagged after the session. Raise the coding / design one if those answers are flagged too often; they think longer by design. |
| Automatic Flags | Silent channel, only while the other side talks | 45 s, 2 turns | Flags a channel that went quiet while the other side kept talking; 0 turns flags any silence that long. A channel that never picks up sound is always flagged. |
| Connectors | Claude Desktop, ChatGPT / Codex, and Antigravity one-click installers; Claude Code / JSON config; ready-to-paste MCP project prep prompt | | See [mcp.md](mcp.md) |

At short overlay heights or in Focus mode, the chrome collapses to keep the script readable, and the answer header’s ellipsis menu holds the refinement and copy actions. You can manage attached local project folders from **Profiles & Prep → Workspace → Project Context**. Background résumé autofill preserves profile edits made while the model is responding. History recalculates costs with the latest prices even when an earlier calculation is still running.

With Balanced or Bold creativity, hypothetical AI project examples follow the business problem and invented illustrative details are marked. Follow-up answers stay with the established project.
