# Workdeck — Control Room, Part 1: The Window and the Feed

**Status:** Draft, 2026-12-15. `TODO.md` item 22. Branch `feature/control-room`.

## 1. Intent

The user often runs several agents at once, in several repositories, two or three chats per repository. Today each one lives in its own terminal tab; the notch shows that they work or wait, not what they did. Control Room is one window that shows every agent on this Mac and a short account of what each one has done and what it needs, "shorter than the CLI" (the user, 2026-12-14).

Control Room is built in five parts, each with its own spec and plan (the user, 2026-12-15):

1. **The window and the feed (this spec):** the window, the list of live chats on the left, the feed of agents' events as messages on the right. Read-only.
2. **The terminal grid:** live terminals of the chats in Workdeck's tmux in the middle of the window.
3. **Writing to agents:** the message field and quick answers (`1 · Yes`, `A`/`B`) typed into a chat's terminal through Workdeck's tmux.
4. **Limits and the rest:** a reached limit → continue the chat with another account; the other dialogs drawn on the design canvas (new chat, pane picker, …).
5. **Other Macs:** pairing a Mac (a code allowed in the other Mac's notch), its sessions in this window, runs on another Mac by hand and automatically on the fastest one; how Macs reach each other across networks is decided there.

Layout reference: the user's private design canvas "Workdeck Control Room — window concepts", artboard 0 (kept out of the repository). It is a reference for the arrangement only, not for the styling (§8).

**Goals**
- A window that opens like an application and lists every live chat on this Mac, grouped by repository, with its state.
- A feed per chat and for everyone at once that reads like a chat: what the agent said when it finished a turn or needs you, and what it did in between, in a line.
- The notch and the window never disagree: both come from the same session store.

**Non-goals (later parts)**
- The terminal grid (part 2), writing to agents (part 3), switching accounts and the other dialogs (part 4), other Macs and runs (part 5).
- A keyboard shortcut or a notch button for the window (the user chose the application and the menu, §3).
- Demo mode, screenshots, the README and the landing page.

**Anti-goals**
- Storing what agents say anywhere: words are read for the screen only (§6).
- A feed as long as a terminal: steps stay one line per turn.
- A second idea of which sessions are live: the window shows what the notch shows.

## 2. Approaches

1. **Build on what exists (picked by the user, 2026-12-15: "try 1, curious how detailed the chat gets").** The list and states come from the session store the notch uses (`ClaudeSessionStore`, Claude Code and Codex); steps and states for the feed come from the hook event files (`sessions/`, `sessions-codex/`, trimmed at 1 MB, plenty for a day); one new piece reads the agent's last words from the end of its transcript when a turn ends or it needs you, and holds them in memory.
2. Read every chat's transcript whole for messages and steps. Richer (any answer, not only turn ends), but transcripts are megabytes, steps would differ from the notch's, and a short summary does not need it.
3. Rejected: have the hook save the agent's answer into its event file. It breaks the rule that the hook never stores prompts or answers.

## 3. Opening the Window

- **As an application (the user):** opening Workdeck while it already runs — Spotlight, Launchpad, Finder, or a click on its Dock icon — opens Control Room (the app's reopen handler). A launch by hand when it does not run opens it too; a launch at login does not (the user). If macOS cannot reliably tell a login launch apart (for `SMAppService.mainApp`, check the launch event's login-item flag with a probe), a first launch does not open the window, as today.
- **From the menu (the user):** a row "Control Room…" in the menu bar popover, beside Chats… and Statistics… *(my call: in the Claude Code row's menu, where Chats… and Instances… are, plus wherever Statistics… sits, whichever reads as the app's main window; builder's call after looking.)*
- While the window is open, Workdeck shows in the Dock and in ⌘Tab; when it closes, the app goes back to the menu bar only. *(My call: the window is what makes it feel like an application.)*
- One window; it remembers its size and position.

## 4. The List (left)

- A row **Everyone** at the top, then the live chats grouped by repository (the same project key the Chats window uses), repositories ordered by their latest activity, chats likewise.
- **Which chats (the user):** every live session on this Mac, of every account (main, extra Claude Code instances, Codex), wherever it runs: Terminal, iTerm2, VS Code, Workdeck's tmux. Chats in Workdeck's tmux carry a small mark (matched by pane process, as the notch and the CLI match them); parts 2 and 3 work only with those.
- **A row:** an avatar with a status ring in the notch's colors (working, waiting for you, idle after finishing, compacting), the agent's mark (Claude Code, Codex), the chat's full title (read for display as the Chats window reads it; the project's name when there is none), the account, and a one-line preview of the agent's last words (§6).
- A chat leaves the live list when its session ends, as in the notch, and moves to a collapsed section **Ended** below the live chats, which lists the chats that ended in the kept days (§5) by their end, newest first; picking one shows its feed. *(My call: the user wants yesterday's work to stay, §5, and a chat's own feed should stay reachable, not only in Everyone.)*
- The column collapses to a narrow rail of avatars.
- No sections for Macs or runs (part 5).
- Empty: "No agents are running."

## 5. The Feed (right)

In part 1 the feed also takes the middle of the window, where part 2 puts the terminals.

- **Everyone** shows every chat's messages, each with its avatar and title; a chat picked on the left shows only its own.
- **Messages, oldest at the top, newest at the bottom; the view follows the bottom unless scrolled up:**
  - **The agent's words** when a turn ends (`Stop`): the last text the agent wrote in that turn (§6).
  - **What it needs from you** (a permission prompt or `PermissionRequest`; not the idle prompt Claude Code sends a minute after a finished turn, which the notch treats as idle too — amended 2026-12-15): the request the hook already summarizes (the tool and its description, e.g. "Bash · Run the tests") and, when the agent asked a question in text, its last words.
  - **The steps in between, one line per turn:** "N steps · <the latest step> · +A −R in F files", expandable to the turn's steps (the hook's action summaries, edited files with their counts, subagents started).
  - **You** when a new prompt starts a turn (`UserPromptSubmit`): a marker only, never the prompt's text.
  - **System lines:** finished (with the turn's duration; drawn as the footer of the turn's words when they follow them), interrupted, failed (`StopFailure`), compacting; in Everyone also the limit alerts (80 %, 95 %, reset). *(My call: limits concern every chat of an account, so only Everyone shows them.)*
- **Long words:** up to six lines, the rest behind a click. Markdown shows as plain text. *(My call.)* *(Changed 2026-12-21: agents' Markdown is drawn, cut at six lines' height, `specs/2026-12-21-control-room-feed-markdown-design.md`.)*
- **A filter "Needs you":** only chats waiting for you and their requests.
- **History: the last 7 days (the user, 2026-12-15: "at least a couple of days; until midnight is odd — in the morning yesterday's work is gone"; 7 days is my call, the files are small).** Day headers (Today, Yesterday, the weekday and date) separate the days; the window opens on the bottom and loads earlier days as the user scrolls up.
  - **Steps and states** come from the hook event files. Today the session store deletes a session's file when the session ends; instead it moves the file into an archive folder beside the live ones (`sessions-ended/`, `sessions-codex-ended/`, *names: builder's call*) and a cleanup removes archived files older than 7 days. The notch and the live list never read the archive. The files hold what they hold today (action summaries, tool and file names, line counts, IDs, times): only how long they are kept changes.
  - **The agent's words** are not kept anywhere: when a day is shown they are read again from the transcripts (§6), which Claude Code and Codex keep themselves. A transcript gone by then leaves that turn with its steps only.

## 6. The Agent's Words (privacy rule change)

- **Decided by the user (2026-12-15):** the agent's last words are read from its transcript for the screen only, like chat titles today.
- **Claude Code:** the last assistant text of the turn, from the end of the chat's transcript (`~/.claude*/projects/<project>/<session>.jsonl`), read in a bounded window from the end, as `TranscriptPeek` reads titles. A subagent's own transcript is not read.
- **Codex:** the last assistant message from its session file in `~/.codex/sessions`. This widens Codex's rule, where today only `token_count` lines are decoded. `~/.codex/auth.json` is still never read.
- **Held in memory only while the window is open**, dropped when it closes. Showing an earlier day reads them again; the 7 days of history (§5) never store them. Never written to `UserDefaults`, a file, a log, Copy Diagnostics, the feedback attachment, `recap.json`, the CLI's output or any process argument. Types holding them keep the text out of `description` and `customMirror`, as MCP secrets are kept out today.
- The words can contain anything the agent wrote, secrets included; they are shown as the terminal shows them and go nowhere else.
- A transcript that is missing, unreadable or has no text in the turn: the feed shows the turn's steps and system lines only.
- `CLAUDE.md`'s privacy rules change accordingly: titles and agents' last words are display-only; ended sessions' event files are kept 7 days in the archive (§5) instead of being deleted at once.

## 7. Actions

- **Open** on a chat (a button on its row and in its feed's header; double-click on the row): brings its terminal forward exactly as a click on the session in the notch does today (its Terminal or iTerm2 tab by TTY, its VS Code window, or a Terminal window attached to its tmux session).
- Nothing else in part 1.

## 7a. Decided for the Builder (my calls after the builder check)

- **One reader of the event files.** The session store already reads every hook event; it hands the raw events it reads, in order, to the feed (a tap beside its reducer), so the list, the notch and the feed come from one read. No second reader with its own offsets. Trimming (`SessionFileTrimmer`) stays the store's business; the archive (§5) is written by the store when a session ends.
- **Finding the transcript.** Claude Code: derived from the session's account (`CLAUDE_CONFIG_DIR`), its project directory name and its session ID, as `ChatIndex` builds paths; the hook does not change. Codex: its session file under `~/.codex/sessions` whose name carries the session's ID (a probe confirms the hook's `session_id` is that ID; if not, Codex chats show steps only, and the spec is amended).
- **A turn** runs from `UserPromptSubmit` (or the first event after the previous turn ended) to `Stop`, `StopFailure` or an interrupt. A subagent's steps fold into its parent's steps line, named. A "needs you" message stays in history and is marked answered when the next event of that chat arrives. Compacting is a system line inside the turn.
- **Words at "needs you":** read when the event arrives; if the transcript has no agent text newer than the turn's start yet, read once more about a second later, then show the request without words.
- **Limit alerts** in Everyone are the ones fired since Workdeck started (they are not in the event files).
- **The Dock:** the activation policy is regular while the window is open and goes back to accessory when it closes.

## 8. Look

- **Native macOS (my call, the project's rule):** a split view with a sidebar, system fonts and colors, light and dark appearance, SF Symbols.
- Status rings use the notch's colors; agent marks as in the notch.
- Messages are drawn as bubbles in system materials: the agent's words on one side, "You" markers on the other, steps and system lines as small centered lines.

## 9. Edge Cases

| Condition | Behavior |
|---|---|
| No live session | The list's empty line above Ended; Everyone shows the kept days' messages, or "Nothing in the last 7 days." |
| The picked chat ends | Its feed stays picked, marked ended; the row moves from the live list to Ended. |
| Twenty or more chats | The list scrolls; the window opens without reading any transcript whole. |
| A very large transcript | Only a bounded window from its end is read. |
| Codex's app-server runs several chats in one process | One row per Codex chat, as the session store already tells them apart. |
| The window is closed | Nothing is read; the words held are dropped. |
| Workdeck restarts | Live sessions' files and the archive are read again; nothing is lost but the limit alerts. |
| An archived file older than 7 days | Removed by the cleanup; its chat leaves Ended. |
| A session in an account the user removed | Shown while live, as the notch shows it. |

## 10. Testing

- **Unit (Swift Testing, fixtures in temporary folders):** the feed builder (events and words → messages: turn grouping, the steps line, "You" markers without text, system lines, day headers, the filter); the store archiving an ended session's file instead of deleting it, the live list and the notch ignoring the archive, the 7-day cleanup; the words reader for Claude Code and Codex transcripts (the last assistant text of a turn, a bounded read, a missing or broken file); the list's grouping and order; the reopen handler opening the window (behind a protocol); the Dock presence switching with the window.
- **Privacy:** a test that the types holding words leave them out of `description` and `customMirror`; no logging call takes them.
- **Manual (`docs/testing.md`):** open from Spotlight and from the menu; three chats in two repositories (one in Workdeck's tmux, one in VS Code, one Codex); a turn ending shows the words; a permission prompt shows the request; Open brings the right terminal forward; the window closed, Workdeck leaves the Dock; the next day, after a restart, yesterday's chats are in Ended with their words; a launch at login opens no window.

## 11. Documentation

- `docs/control-room.md` (new): what the window shows, the privacy line for agents' words.
- `CLAUDE.md`: the architecture entry for `Workdeck/Features/ControlRoom/` and the privacy rule of §6.
- `CHANGELOG.md`: a line under Unreleased → New.
- README and landing page: later, when Control Room has more parts.

## 12. Amendments After the Manual Pass (2026-12-15)

The user's first pass over the installed build (`docs/testing.md`, CR1–CR13) changed these points. Where this section and an earlier one disagree, this section wins.

### 12.1 Opening the window (amends §3)

- **The probe:** a launch from Spotlight (macOS 27 launches through CoreServicesUIAgent) and `open` from Terminal both carry no launch event data: `launch kind: unknown`. macOS does not mark a launch by hand, so "only a launch by hand opens the window" never opens it.
- **The rule now:** every launch opens Control Room except one whose launch event carries the login-item flag. Whether a login launch through `SMAppService.mainApp` carries that flag is checked after the next restart (CR5). If it does not, a later change adds a fallback (a launch shortly after the login session started counts as a login launch); until then such a launch would open the window.
- **The menu (the user):** an icon button in the popover's header, beside Statistics and Settings, opens Control Room; the Claude Code row keeps Chats… and Instances… only. *(My call: the symbol and its help text "Control Room"; builder's call on the exact symbol.)*

### 12.2 The list's selection (amends §4, §8)

- **The user:** the picked row has a neutral gray highlight whatever the system accent; status rings, agent marks and the account's color look the same on the picked row as on the others. Picking by click, ↑↓, Return and double-click (Open) and VoiceOver's selected state keep working.

### 12.3 Steps (amends §5)

- **The call that needs you is not repeated as a step.** A step whose call is waiting for a permission prompt or `PermissionRequest` is left out of the steps line before the "needs you" message, which stands for it; a steps line left with no steps is not shown. If the call runs after the answer (its `PostToolUse`), it counts as a step after the message, with its line counts. `AskUserQuestion` is never a step.
- **On the agent's side:** the steps line sits on the agent's side, aligned with its messages, not centered; expanded, it lists one step per line with a symbol for its kind (a command, an edit, a read or search, the web, a subagent, other) and the counts as `+A` in green and `−R` in red, as wide as the messages. *(My call; the symbols are the builder's call.)*

### 12.4 What a chat needs from you (amends §5, §7a)

- **The user asked to see the question.** The "needs you" message shows the waiting call's input, read from the transcript by the call's ID (the session's latest `PreToolUse` without a `PostToolUse`): in a Claude Code transcript the assistant line's `tool_use` block with that `id`; in a Codex session file the `function_call` of a shell tool (`shell`, `exec_command`, `local_shell`, `shell_command`), the `local_shell_call` or the `custom_tool_call` named `exec` (the VS Code extension's, whose `input` is shown as the command) with that `call_id`, if the probe shows the hook's `tool_use_id` is that ID (else Codex keeps the hook's summary; CR14 records the probe). Calls of other tools (`send_message`, `spawn_agent`, `apply_patch`…) show nothing.
  - Claude Code's `permission_prompt` notification names no agent. While a subagent started in the turn has not stopped (`SubagentStart` without `SubagentStop`), such a prompt may be the subagent's: the card shows the hook's summary, takes no call and leaves the steps as they are.
  - `AskUserQuestion`: each question's header, question and options (each option's label and description), and "Choose any" when it allows several.
  - A shell command (Claude Code's `Bash`, Codex's shell call): the command in a monospaced font, up to six lines with the rest behind a click.
  - Other tools: the hook's summary, as before.
- Read once when the event arrives and once more about a second later if the transcript does not have the call yet (as words are); not found, the message shows the hook's summary.
- **Answering stays in part 3** (writing to agents). Part 1 only shows the question.
- **Look (the user, 2026-12-16, after CR8: the card is too big; the design canvas's 1F drew it differently):** as in 1F, a "needs you" is a message, not a card. The message's header line (in Everyone the chat's title, then the time) carries the state as a small colored tag: `needs you` in orange, `answered` in gray. The bubble is an ordinary agent bubble, orange-tinted while it waits, holding only the question (each question of an `AskUserQuestion` as its own short paragraph, its header left out) or, for a command, the hook's summary and the command in a monospaced font (six-line cut). The options sit under the bubble as a row of small capsules, "1 · Postgres", "2 · SQLite", wrapping to more rows when needed. An option's description shows as soon as the pointer rests on its capsule, in a small bubble above it, or below it when the top of the view leaves no room for it under the feed's header, and moved left as far as needed to stay inside the feed (at most 320 pt wide; above by default, since a waiting question is mostly the feed's last message and the feed's edge would cut one below) *(the user, 2026-12-16: the help tag came too late to be seen; descriptions always shown took too much room)*. "Choose any" is a caption after the capsules while the question waits. In part 1 the capsules are labels, not buttons (no press look; hover only brightens them and shows the description); part 3 makes them answers. *(My call on the details; the shape is 1F's.)*
- **The answer (the user, 2026-12-16: show what I chose, and what I typed):** once answered, the options the user chose are orange with a check, the others step back; what they typed instead of or besides the options, and a note they added, follow in orange capsules. Claude Code writes the answers on the question's `tool_result` line (`toolUseResult.answers`, the answer text by question text, several options joined by ", "; `annotations` holds notes); the call reader takes them from that line, which only a line holding `"answers"` is decoded for. A "needs you" item read before the answer is read again once it is answered, and once more a second later when the answers are not written yet. Display only, like the call's input.
- Same rules as the agent's words (§6): display only, in memory while the window is open, never stored, logged or in `description` or `customMirror`.

### 12.5 "You" shows the prompt (amends §5, §6, §10; privacy rule change, the user: "show what I wrote")

- The "You" bubble shows the prompt that started the turn, read from the transcript for display only; the hook still never stores prompts (`HookPayloadFilter` is unchanged).
  - **Claude Code:** the turn's first `user` line that is a prompt: not `isMeta`, not `isCompactSummary`, its content a string or text blocks (never a `tool_result`), the line nearest the turn's `UserPromptSubmit`, from 10 seconds before it to 2 seconds after (Claude Code stamps the prompt 15–30 ms before the hook runs). A slash command shows as `/name args` (from its `<command-name>` and `<command-args>`); a command's output lines, bash-mode lines (`<bash-input>`, `<bash-stdout>`, `<bash-stderr>`), `<local-command-caveat>` lines, interrupt lines (`[Request interrupted by user…`, as a string or a text block) and a finished background task's `<task-notification>` (Claude Code writes it as a user line and fires `UserPromptSubmit` for it) are not prompts, nor is a line whose `origin.kind` is present and not `human` (typed prompts carry `human`, task notifications `task-notification`, peers' messages `peer`; slash commands and SDK prompts carry no origin and are judged by their text; 2026-12-16 survey). Context blocks at the start of a prompt (VS Code's `<ide_opened_file>`, `<ide_selection>`, `<ide_diagnostics>`, and `<system-reminder>`) are left out and the typed text after them shown. Each pasted image shows as `[image]`, unless the text already names it as Claude Code does (`[Image #1]`).
  - **Codex:** the turn's `event_msg` of type `user_message` (its `message`; the CLI), or a `response_item` `message` with role `user` (its `input_text` blocks, each `input_image` as `[image]`; the VS Code extension writes prompts only this way, 2026-12-16 survey) whose text does not start with a tag such as `<environment_context>`: those are context, not prompts.
- **A prompt sent while the agent works** (Claude Code's `queued_command` attachment, stamped when it was sent) is written only when it reaches the agent, after the running call ends, perhaps minutes later. Not found on its retry, it is read again with each of its main agent's next events (a subagent's do not count: they come before the running call ends), at most 8 times *(the user, 2026-12-16: the bubble stayed "You")*.
- Drawn like the agent's words: Markdown as plain text, up to six lines with the rest behind a click; white on the blue bubble. Not found: "You", as before. *(Changed 2026-12-21: prompts show as typed, `specs/2026-12-21-control-room-feed-markdown-design.md`.)*
- **A turn the user did not start** (Claude Code starts one for a subagent's hand-back, `origin.kind` `peer`, and for a background task's notification, `task-notification`; the hook still reports `UserPromptSubmit`) shows no "You": the line matched to the start has an `origin.kind` other than `human`, the start is recorded as not the user's (a date, never text), and it is not read again.
- **Privacy (amends §6 and `CLAUDE.md`):** prompts join the agent's words under §6: read from transcripts for the screen only, held in memory while the window is open, dropped when it closes, never written to `UserDefaults`, a file, a log, Copy Diagnostics, the feedback attachment, `recap.json`, the CLI's output or a process argument, and kept out of `description` and `customMirror`.

### 12.6 Testing and documentation

- **Unit:** the steps rule of §12.3 in the feed builder; the call reader (a Claude Code `tool_use` by ID, `AskUserQuestion`'s questions and options, a `Bash` command, a Codex `function_call`, a missing call, a bounded read); the prompt reader (a string prompt, text blocks with images, a slash command, meta, compact-summary and tool-result lines skipped, Codex `user_message`); privacy tests for the new types; the launch rule (`unknown` and by hand open, login does not).
- **Manual:** CR4 and CR5 rewritten for the new rule; CR8 shows the question and its options; a new case for the prompt in "You"; a selection case with a non-blue accent.
- `docs/control-room.md`, `CLAUDE.md` (privacy and the architecture entry), `docs/install.md`'s privacy list, the popover screenshots (`make screenshots`).

### 12.7 The look of artboard 0 (amends §4, §5, §8; the user, 2026-12-16: "the blocks differ from variant 0 of the prototype, the chat and the left column too" → "both, as in 0")

The private design canvas's artboard 0 (with 1F for the one-chat panel) is the reference for the list and the feed. What belongs to later parts stays out: the terminal grid and pane slots (part 2), the message field and capsules that answer (part 3), Macs and runs (part 5). The pick stays gray (§12.2, the user's later decision), not 0's blue.

**The list**
- **Everyone:** a blue rounded tile with `#`, the name, and under it the newest waiting chat's request as `project: request` (else the newest words' preview, else nothing); the number of chats waiting as a red badge.
- **A repository:** a small rounded tile in the repository's color with its initial, the name in bold, the number of its chats. The color comes from the name (a fixed palette of system colors other than the status colors, the same name always the same color).
- **A chat:** indented under its repository, with a 2 pt stripe in the repository's color on its leading edge and rounded trailing corners; the avatar (24 pt) with its status ring; the title, in bold while it waits; under it what it asks while it waits, in orange, else the last words' preview in gray; the time since its last activity on the trailing side (`now`, `4m`, `2h`, `yest.`); the tmux mark stays. The account moves from the row into the feed's header and the row's help tag. *(My calls: time from 1F; the tmux mark kept for part 2.)*
- **Ended** stays a collapsed section below, rows in the same shape, dimmed; under the title the project's name (a worktree's chat: its repository's) in place of the last words, since these rows are not under their repositories (0M, 2026-12-22); one without a title reads "Untitled chat", as in the pane picker.

**The feed**
- **No avatars.** Each agent message has a line above its bubble: in Everyone `project › title · tag · time`, in a chat `tag · time`. Tags: `finished in 50m` green (the turn's words; the "Finished in" footer goes away), `needs you` orange, `answered` gray. The bubble: radius 14 with a 4 pt bottom-leading corner, 13 pt text, the system fill; orange-tinted with a thin orange border while it waits.
- **You:** a caption `you → project › title · time` in Everyone, `you · time` in a chat, over the blue bubble (radius 14, 4 pt bottom-trailing corner, at most 85 % wide).
- **The repository's color in Everyone (the user, 2026-12-16):** the project in a message's line and in the `you →` caption is drawn in semibold in its repository's color from the list, darkened on a light window so it reads at 4.5:1 or better; the title stays gray over an agent's message and blue in the caption.
- **Event rows** instead of centered lines and the "N steps" line (1F's one-chat panel): a monospaced time, a symbol, the text — a turn's steps as one row (its latest step, `· N steps`, `+A −R`) that expands into one row per step with each step's kind symbol in the group's column and its summary, no time and no counts *(the user, 2026-12-16: "no indent", only the kind's symbol)*; compacting, interrupted, failed, ended and the limit alerts as rows of the same shape. **Everyone** shows the messages (words, needs you, You) and the rows for limits, interrupted and failed; the steps, compacting and ended rows show only in a chat's own feed. *(My call: 0's Everyone shows messages only; interrupted and failed stay because a turn without words would otherwise vanish there.)*
- Day headers stay.
- **The header:** a tile (Everyone's `#`; a chat's repository tile with its initial) with the title and a subtitle — Everyone: `N chats · N waiting`; a chat: `project · agent · account · status`. In a chat an `All` capsule returns to Everyone, beside Open. The "Needs you" filter stays in the toolbar.

### 12.8 Motion (the user, 2026-12-16: "the chat does not look alive", picked all four)

Short and quiet, native SwiftUI animations *(since 2026-12-23 the rings, the dots and the step's pulse run in Core Animation, with the same look: SwiftUI laid the whole window out on each of their frames)*; with Reduce Motion on, none of them move (changes appear at once, the pulses stay still).
- **Arrival:** a new message or row rises into place from below with a fade (about 0.25 s, a soft spring) when it arrives live; items loaded from history do not animate.
- **Working:** at the bottom of the feed a line with three animated dots names the chats working now (`••• Workdeck › Review screen is working`; in a chat, a small bubble of dots on the agent's side while it works).
- **Live steps:** the running turn's latest step symbol pulses softly; the steps count and `+A −R` change with a numeric content transition.
- **Rings:** a working chat's ring has a short arc running around it (as the notch's spinner); a waiting chat's ring breathes in orange (opacity, slow).
- **Needs you:** a new needs-you message glows once (its orange border brightens and settles); the chat's row moves to its new place in the list with animation; when it is answered the tag cross-fades from `needs you` to `answered` and its capsules dim.
- **New below:** while the feed is scrolled up, a blue capsule with white text `↓ N new` sits above the bottom edge *(the user, 2026-12-16: the gray chip was easy to miss)*; it counts the messages (not event rows) that arrived since the user scrolled away and were not seen yet, and goes down as they are, as in any chat (the user, 2026-12-22: the number stayed while they read on). A message is seen, for good, once its header line and first line show above the message field, or a row below it does: a jump past messages leaves only those under the view. At 0 the capsule fades out, also off the bottom. A click shows the first message not seen at the feed's top at once, or the bottom when what came fits there; what still lies under the view stays counted. On the bottom nothing is new and following starts again; the bottom is the content's end above the message field.
- **Opening and closing (the user, 2026-12-16: they jumped):** Show more animates the words' height (0.25 s); Show less closes them at once, the feed scrolled so Show more comes where Show less was clicked (animated, the rows coming into view above were made only as the height went and showed blank or over one another: the user, 2026-12-16); a turn's steps fade in and out as its row opens and closes. A click on `↓ N new` jumps rather than scrolls, and what came meanwhile does not rise in: scrolled, the lazy feed aimed at a height estimated over the rows it had not made, overshot the end and came back, the newest message showing alone first (the user, 2026-12-16). While a row's height moves because the user opened or closed it (Show more, Show less, a steps row) the feed does not scroll; then it follows again if the view is still on the bottom, else it stays where it is, as after a scroll of the user's. A scroll to the bottom while long words opened there laid the window out again and again until the app was ended (the user, 2026-12-16).
