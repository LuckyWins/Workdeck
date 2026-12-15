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
- **Long words:** up to six lines, the rest behind a click. Markdown shows as plain text. *(My call.)*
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
