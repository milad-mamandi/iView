# MCP connector

`iView --mcp` runs a [Model Context Protocol](https://modelcontextprotocol.io) server over stdio. MCP clients such as Claude Desktop, ChatGPT / Codex, Antigravity, Claude Code, Cursor and VS Code can then:

- research a company or read a local project folder using your subscription, and load concise briefs, notes, stories and prepared answers into your profile;
- attach or remove local project folders (`projects.json`);
- review past interviews;
- if you're developing iView, find where the copilot failed and prove a fix.

The server reads and writes the same data folder as the app. The running app notices changes within about half a second (`DataWatcher`) and reloads profiles, projects, sessions and the active profile. The code is in `Sources/iView/MCP/`.

## Setup

Move `iView.app` to `/Applications` first. Clients launch the path you register, and `build/` is replaced on every rebuild. The Connectors section warns you when the app is running from a temporary location.

**Settings → Connectors** has:

- **One-click installers:**
  - **Claude Desktop:** **Add to Claude Desktop** merges an `iview` entry into `~/Library/Application Support/Claude/claude_desktop_config.json`.
  - **ChatGPT / Codex:** **Add to ChatGPT** merges an `[mcp_servers.iview]` entry into `~/.codex/config.toml`.
  - **Antigravity:** **Add to Antigravity** merges an `iview` entry into `~/.gemini/config/mcp_config.json`.

  Each installer keeps every other setting and writes a `.bak` backup first, shows whether the entry is current or points to an old path, and provides **Remove** to delete only the `iview` entry. Restart the target app afterwards.
- **Claude Code:** a command to copy:
  ```bash
  claude mcp add --scope user iview -- /Applications/iView.app/Contents/MacOS/iView --mcp
  ```
- **Cursor, VS Code and other clients:** a JSON block to copy:
  ```json
  {"mcpServers": {"iview": {"command": "/Applications/iView.app/Contents/MacOS/iView", "args": ["--mcp"]}}}
  ```
- **Ready-to-paste prompts:** Settings → Connectors also includes a one-click copy prompt for preparing a local project via MCP on your Claude, ChatGPT, or Antigravity subscription.

Web ChatGPT connectors need a public HTTPS server, so they can't use this local stdio server; use the macOS ChatGPT / Codex desktop integration (`~/.codex/config.toml`) instead.

## Protocol

The server speaks JSON-RPC 2.0, one message per line on stdin and stdout. Logs go to stderr and the unified log, never to stdout.

- **Protocol versions:** `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05`. The client's version is used if supported, otherwise the newest.
- **Methods:** `initialize`, `ping`, `tools/list`, `tools/call`, `resources/list`, `resources/templates/list`, `resources/read`, `prompts/list`, `prompts/get`. Batches are accepted.
- **Notifications** get no response.
- **Errors:**
  - `-32700` parse error;
  - `-32600` invalid request;
  - `-32601` unknown method;
  - `-32602` bad parameters or unknown tool;
  - `-32002` resource not found.

  A tool failure returns `isError: true` with a readable message.
- **Server info:** `iview` (version `0.3.0`), plus instructions that explain the tools to the model.

## Tools

Every call reloads profiles and sessions from disk first. Tools that take `profile_id` default to the active profile, or to the only profile if there is just one.

### Profiles and prep

| Tool | Arguments | Effect |
|---|---|---|
| `list_profiles` | — | Profiles with their IDs; the active one is marked |
| `get_profile` | `profile_id?` | Full context: resume, JD, notes, stories, documents, prep summary |
| `create_profile` | `name`, `target_role?`, `company?`, `stage?`, `candidate_name?`, `resume_text?`, `job_description?`, `company_notes?`, `logistics?` (location, remote or relocation, visa), the screening facts below, `set_active?` (default true) | Creates a profile |
| `update_profile` | `profile_id?` plus any of `name`, `target_role`, `company`, `stage`, `candidate_name`, `resume_text`, `job_description`, `jd_source_url`, `company_notes`, `logistics`, `why_leaving`, `custom_instructions`, `city`, `region`, `country`, `time_zone`, and the screening facts (`ScreeningFacts`): `salary_expectation`, `salary_currency`, `salary_period` (`year`, `month`, `day`, `hour`, `unspecified`), `salary_basis` (`gross`, `net`, `unspecified`), `contract_rate`, `contract_types`, `notice_period`, `earliest_start`, `working_hours`, `time_off`, `other_processes` | Replaces only the fields passed (`time_zone` must be an IANA name, or empty to follow the place; `stage`, `salary_period` and `salary_basis` must be one of their values) |
| `set_active_profile` | `profile_id` | Chooses the profile the overlay uses |
| `add_company_notes` | `notes`, `profile_id?` | Appends dated research to the company notes |
| `add_document` | `name`, `text`, `replace?`, `profile_id?` | Attaches a context document (set `replace: true` to update an existing document with the same name) |
| `import_file` | `path` (`~` allowed), `as` (`resume`, `job_description` or `document`), `profile_id?` | Reads PDF, DOCX, RTF, Markdown or text |
| `add_story` | `title`, `situation`, `action`, `result`, `task?`, `tags?`, `invented?`, `profile_id?` | Adds a STAR story |
| `add_prepared_answer` | `question`, `answer`, `stage?`, `profile_id?` | Adds to the prep question bank (creating the prep pack if needed) |

`stage` is one of `screening`, `hiringManager`, `behavioral`, `technical`, `coding`, `systemDesign`, `onsite` or `general`.

### Projects

| Tool | Arguments | Effect |
|---|---|---|
| `list_projects` | — | Lists attached local project folders (`projects.json`) with IDs, paths, file counts, and sizes |
| `add_project` | `path` (`~` allowed) | Scans a local codebase folder (skipping `.env`, keys, lockfiles, binaries, `.gitignore` matches, and build dirs) and attaches or refreshes it |
| `remove_project` | `project_id?` (id, prefix, or exact name) or `all?` | Detaches one attached project or all attached projects |

### Sessions

| Tool | Arguments | Returns |
|---|---|---|
| `list_sessions` | `limit?` (1–100, default 20) | Sessions, newest first, with scores and IDs |
| `get_session` | `session_id`, `include_transcript?` | Markdown: report, notes, flags, ratings, suggested answers, claims, and optionally the transcript |

### Improving the copilot

These are for an assistant working on iView's own source. See [improving.md](improving.md).

| Tool | Arguments | Returns |
|---|---|---|
| `list_flags` | `session_id?`, `category?`, `source?` (`manual` or `auto`), `limit?` (default 50) | Flagged moments with time, source, category or signal, note, linked answer and last words |
| `get_session_trace` | `session_id` (ID, prefix or `last`), `around?` (`mm:ss`), `window_seconds?` (default 60), `include_prompts?` | The QA digest of the whole session. With `around`, only that window; with `include_prompts`, also the exact system prompt, messages and response of each model call in it. |
| `get_copilot_qa` | `session_id` | QA findings, if generated in the app, plus the trace digest |
| `get_prompt` | `name?` | Without a name: every prompt with its hash and the prompt version. With a name: its text, hash and defining file. |
| `get_insights` | — | Quality by build and prompt version (Markdown table and signals) |
| `run_detection_replay` | `session_id`, `labeled_only?` | Re-runs detection on up to 60 turns with the current build and your fast model, and saves a replay report. It makes model calls. Answer replays are CLI-only. |

## Resources

- `iview://profiles/<id>`: the profile as Markdown.
- `iview://projects/<id>`: the attached project overview as Markdown.
- `iview://sessions/<id>`: the session as Markdown.

`resources/list` returns all profiles, attached projects, and the 50 newest sessions.

## Prompts

| Prompt | Arguments | What it asks the model to do |
|---|---|---|
| `prepare_interview` | `company`, `role?`, `job_url?` | Find or create the profile, research the company, save notes, likely questions with answers, and stories for gaps |
| `prepare_project` | `project_path?`, `focus?` | Read a local codebase using your subscription and save a concise brief (`add_document` with `replace: true`), STAR stories, and walkthrough Q&As |
| `review_last_interview` | — | Summarize the latest session, its weakest answers and the claims made, then save improved answers |
| `improve_copilot` | `focus?` | Read insights and flags, zoom into failures, fix the cause in the source, run tests, prove the fix with replays and evals, and report before and after |

## Testing the server by hand

```bash
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}' \
              '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  | IVIEW_DATA_DIR=/tmp/iview-test build/iView.app/Contents/MacOS/iView --mcp
```
