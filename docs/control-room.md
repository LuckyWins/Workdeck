# Control Room

One window for every Claude Code and Codex chat on this Mac. The list on the left holds the live chats, grouped by repository, repositories and chats by their latest activity (a ring around each avatar shows whether it works, waits for you or is idle) and, under Ended, the chats of the last 7 days. The feed on the right shows the chat you pick as a conversation: what you asked (a "You" bubble with your prompt, cut after six lines with Show more), what the agent did (a row per event: a turn's steps as one row with its latest step, the number of steps and green and red line counts for edits, which you can expand into a row per step with its own time and a symbol for its kind), what it said at the end of the turn, and, while it waits for you, a message tagged `needs you` (later `answered`) with the question in an orange bubble and its options as numbered capsules under it (an option's description shows when you point at it; "Choose any" when several can be picked), or with the command it asks to run. The feed has no avatars: a header line names the speaker with a tag (`finished in 50m` in green, `needs you`, `answered`), your prompts read `you → chat · time`, and what the agent did is a row per event (time, symbol, text), a turn's steps as one expandable row whose steps carry their own time. A prompt you send while the agent works shows in "You" with its text. Everyone shows messages (words, needs you, You) and limit, interrupted and failed rows; a chat's own feed also shows steps, compacting and ended rows. In the list, Everyone has a `#` tile, a line and a red badge for chats waiting on you; each repository has a colored tile and a count; a chat row has a stripe, an avatar with its ring, an orange line naming what it waits on (else a gray preview of its last words) and the time since its last activity; the account is in the row's help tag and the feed's header. Answering comes later, with writing to agents: for now the capsules only show what the chat waits on. The call a chat waits on is not repeated as a step; while a subagent runs, a Claude Code permission prompt names no agent, so the message shows only its summary (it may be the subagent's call). Slash commands show as `/name args`, and a pasted image as Claude Code names it in the text (`[Image #1]`), else as `[image]`. "You" shows only what you typed: the editor's context VS Code sends with a prompt (the open file, the selection) is left out, and a finished background task's notification, which Claude Code writes as a user line, is no prompt. Earlier days load at the top as you scroll up, a day each time you reach it.

## Motion

New messages rise into the feed and a working agent shows a line with a dots bubble. A live step pulses and its counts roll; a ring's arc turns while a chat works and the ring breathes while the chat waits for you (an idle ring stays still); a message that needs you glows, its chat's row moves to its new place in the list, and the tag cross-fades to `answered` when you answer. Scrolled up, a `↓ N new` capsule counts the messages that arrived (not the event rows; click to jump down), and an earlier day loading meanwhile keeps the count. Nothing moves with Reduce Motion on, and earlier days loaded from history never animate.

## Opening it

- Click the Control Room icon in the popover's header, beside Statistics and Settings.
- Open Workdeck again while it runs (Spotlight, Launchpad, Finder or the Dock).
- Start Workdeck: every launch opens the window except a launch at login, which opens nothing. The kind is logged as `launch kind: …` (category `app`).

While the window is open Workdeck shows in the Dock and in ⌘Tab; closing it returns Workdeck to the menu bar. In the list, ↑↓ move the pick, Return opens the picked chat's terminal, a click picks a row and a double-click opens a live chat. The pick is a neutral gray highlight whatever the accent color. **Open** on a live chat (on hover, in the feed's header, or by double-clicking the row) brings its terminal or VS Code window forward, as a click in the notch does.

Chats come from the session hooks, so connect them first (Settings → Claude Code or Codex → Session hooks). "Needs you" means a permission prompt (Claude Code's `permission_prompt` notification or a Codex `PermissionRequest`), not an idle prompt.

## The last 7 days

Hooks write one event file per session. When a session ends, Workdeck keeps its file for 7 days (counted from its last event) in `~/Library/Application Support/Workdeck/sessions-ended` (`sessions-codex-ended` for Codex) instead of deleting it; the live list and the notch ignore these files. The `workdeck` command never archives.

## Privacy

- What an agent said, what you asked and the input of a call a chat waits on (a question's text and options, a command) are read from the chat's own files only to draw the window: a Claude Code chat's transcript in its account's folder, a Codex chat's session file under `~/.codex/sessions`. They live in memory while the window is open and are dropped when it closes; they are never stored, logged, copied into diagnostics, the feedback attachment, `recap.json` or the command line tool's output, or sent anywhere.
- The session hooks still never store prompts or answers.
- Chat titles are read from a transcript's title lines only and are display-only, as in the Chats window. `~/.codex/auth.json` is never read.
- The archive holds the same event data as the live files (event names, IDs, tool names and short descriptions), never prompts or answers.
