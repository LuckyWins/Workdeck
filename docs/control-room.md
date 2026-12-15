# Control Room

One window for every Claude Code and Codex chat on this Mac. The list on the left holds the live chats, grouped by repository, repositories and chats by their latest activity (a ring around each avatar shows whether it works, waits for you or is idle) and, under Ended, the chats of the last 7 days. The feed on the right shows the chat you pick as a conversation: what the agent did (a line of steps per turn, which you can expand), what it said at the end of the turn, a permission request while it waits for you, and a "You" marker where you sent a prompt. Earlier days load at the top as you scroll up, a day each time you reach it.

## Opening it

- Click **Control Room…** in the Claude Code row of the popover.
- Open Workdeck again while it runs (Spotlight, Launchpad, Finder or the Dock).
- Start Workdeck by hand: it opens the window when macOS marks the launch as the user's. A launch at login opens nothing; if macOS gives no mark, nothing opens either. The decision is logged as `launch kind: …` (category `app`).

While the window is open Workdeck shows in the Dock and in ⌘Tab; closing it returns Workdeck to the menu bar. **Open** on a live chat (on hover, in the feed's header, or by double-clicking the row) brings its terminal or VS Code window forward, as a click in the notch does.

Chats come from the session hooks, so connect them first (Settings → Claude Code or Codex → Session hooks). "Needs you" means a permission prompt (Claude Code's `permission_prompt` notification or a Codex `PermissionRequest`), not an idle prompt.

## The last 7 days

Hooks write one event file per session. When a session ends, Workdeck keeps its file for 7 days (counted from its last event) in `~/Library/Application Support/Workdeck/sessions-ended` (`sessions-codex-ended` for Codex) instead of deleting it; the live list and the notch ignore these files. The `workdeck` command never archives.

## Privacy

- What an agent said is read from its own files only to draw the window: a Claude Code chat's transcript in its account's folder, a Codex chat's session file under `~/.codex/sessions`. It lives in memory while the window is open and is dropped when it closes; it is never stored, logged, copied into diagnostics or sent anywhere.
- Your prompts are never read: lines that are not the agent's are skipped before any decoding. "You" markers carry no text.
- Chat titles are read from a transcript's title lines only and are display-only, as in the Chats window. `~/.codex/auth.json` is never read.
- The archive holds the same event data as the live files (event names, IDs, tool names and short descriptions), never prompts or answers.
