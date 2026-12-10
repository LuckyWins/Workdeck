# The workdeck Command

`workdeck` shows your Claude Code chats, live sessions and plan limits in a terminal, also over SSH. It reads the files Workdeck and your agents already write, so it needs the app installed, with Claude Code connected in Settings (status line and session hooks).

[Install](#install-and-path) · [The interactive view](#the-interactive-view) · [Commands](#commands) · [Where the data comes from](#where-the-data-comes-from) · [Troubleshooting](#troubleshooting)

Coming later: chats that keep running in tmux after an SSH disconnect, `/lid` for Closed-Lid Mode, and attaching to a live session.

## Install and PATH

The command is part of the app (`Workdeck.app/Contents/Helpers/workdeck`) and updates with it. The install command links it into `~/.local/bin/workdeck`, without `sudo`, and says so when `~/.local/bin` is not on your `PATH` or tmux is missing. If you installed another way, or the link is missing or broken, open Settings → General → **Command Line Tool** and click **Install** (or **Fix**). A file of that name that is not Workdeck's is never replaced.

To put `~/.local/bin` on your `PATH`, add this line to `~/.zshrc`:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

## The interactive view

Plain `workdeck` opens a view below your prompt (no full-screen takeover) and erases it when you leave. Colors follow your terminal: `NO_COLOR` turns them off, `COLORTERM=truecolor` gives full color, `TERM=dumb` plain text.

**Home** shows your accounts' limits, the live sessions and your recent chats (the chats follow a moment later, once they are read):

```
╭─ Workdeck · mac-mini ────────────────────────────────────────╮
│ main     5h ██░░░░░░░░░░ 18%  ↺ 2h 10m  week 44%             │
│ work     5h ░░░░░░░░░░░░  –              week 16%             │
╰──────────────────────────────────────────────────────────────╯

 Live
   ✻ Workdeck      main   working · Edit NotesPanel.swift  ✦2
   · api-server    work   idle · 12m

 Recent chats
 › Fix due date colors      Workdeck      main        2m    open
   Migrate auth tokens      api-server    main+work   1d

 ↑↓ select · ⏎ open · tab account · / commands · type to filter
```

Press ⏎ on a chat to continue it in this terminal with the project's Default Account, or the chat's owner when the project has none; **Tab** asks for the account instead (the chat is linked into it first, as in the Chats window). A chat that a live session has open asks before it is continued. When `claude` exits you are back on Home, with the list reloaded and that chat at the top.

```
╭──────────────────────────────────────────────────╮
│ Continue "Fix due date colors" with which        │
│ account?                                         │
│                                                  │
│ ❯ 1. main       5h 18% · wk 44%   owner          │
│   2. work       5h  –  · wk 16%   links it in    │
│                                                  │
│ 1–2 or ↑↓ ⏎ choose · esc cancel                  │
╰──────────────────────────────────────────────────╯
```

Type `/` for the commands: `/chats` (every chat by project, with a filter you type, `⇧Tab` to cycle accounts, `Ctrl-A` for the last 30 days or all, `→` for a chat's actions: Continue with…, Link into…, Unlink from…), `/limits` (every account's windows and resets), `/new` (start a chat in one of your projects, asking for the account when the project has no Default Account), `/help` (the keys) and `/exit` (`/quit` works too).

| Key | Does |
|---|---|
| ↑ ↓ | move |
| PgUp PgDn | move a page in Chats and New chat, scroll Limits and Help |
| ⏎ | open or act |
| Esc | go back, or clear the filter |
| Tab | pick the account |
| `/` | commands |
| 1 2 3 | pick a choice in a question |
| Ctrl-C | quit from anywhere |
| type | filter the list |

The view fits any window: at 10 rows or 50 columns it drops the least important parts, and it redraws when you resize the window. Ctrl-C, `/exit`, a `kill`, and a dropped SSH connection all give the terminal back as it was.

Until tmux support arrives, `claude` runs in the terminal you opened the view in. If an SSH connection drops, that `claude` ends with it. Its chat is saved, and `workdeck resume ID` continues it after you reconnect.

## Commands

Exit codes: 0 done, 1 something went wrong, 2 the command line was not understood. `workdeck --help` prints the usage.

### workdeck chats

```bash
workdeck chats [--all] [--account NAME]
```

Your Claude Code chats of the last 30 days across every account: the title, the project, the account (`+name` marks an account the chat is linked into), the age, and tags (`open` for a live session, `split`, `no folder`). `--all` also lists older chats; `--account NAME` keeps the chats that account owns or has linked in (account names ignore case here and in `--as`). An unknown account exits with 1 and names the accounts there are.

In a terminal:

```
Fix due date colors                       Workdeck          main        2m    open
Migrate auth tokens                       api-server        main+work   1d
Untitled chat                             landing           work        12d   split · no folder
```

Piped (tab-separated, shown here with `→`):

```
3f1c9a52-7d0e-4b86-a1f4-52c8d9e0b711→Workdeck→main→2m→open
8a2e64d0-19bc-4f37-9c05-e7d1a3b6c482→api-server→main+work→1d→
c5d7f018-2a93-46be-8e71-0b4f6a9d3c25→landing→work→12d→split · no folder
```

Titles show only when the output is a terminal. Piped or redirected, each line holds the chat ID, project, account, age and tags, separated by tabs, so `workdeck chats | cut -f1` is safe to script and no title leaves your screen.

### workdeck sessions

```bash
workdeck sessions
```

The live Claude Code and Codex sessions in the order of the notch: status (working with its last step, waiting for you, idle since), project, account and the number of agents running inside. `No live sessions.` when none is open.

Sample output:

```
✻ Workdeck      main   working · Edit NotesPanel.swift  ✦2
◐ api-server    work   waiting for you
· landing       codex  idle · 12m
```

### workdeck limits

```bash
workdeck limits
```

One block per Claude Code account and one for Codex: the 5-hour and weekly windows as a bar with the percent used and when they reset, and how old the figures are.

```
main                                       updated 2m ago
  5h    ████░░░░░░░░░░░░  27%   resets in 3h 12m
  week  ███████░░░░░░░░░  41%   resets Fri 09:00

personal
  no data yet
```

### workdeck resume and workdeck new

```bash
workdeck resume ID [--as NAME] [--here] [--force]
workdeck new FOLDER [--as NAME] [--here]
```

`resume` continues a chat in this terminal with the project's Default Account, or with `--as NAME` (the chat is linked into that account first, as in the Chats window). A chat that a live session has open is refused unless you pass `--force`. `new` starts a chat in FOLDER, with the Default Account of the project that last ran there, else `main`. `--here` is accepted and changes nothing yet. The exit code is `claude`'s; 1 when a command is refused, 2 for wrong usage.

A window that is not running says `starts with your next message`. Names from your accounts and projects are printed without control characters, so a strange name cannot move the cursor or recolor your terminal.

## Where the data comes from

| Data | Where | The command |
|---|---|---|
| Accounts | the app's settings (its defaults domain `com.appcreators.workdeck`) and `~/.claude-<name>` | reads |
| Chats | each account's `projects/` transcripts | reads; never changes or deletes a transcript |
| Live sessions | `~/Library/Application Support/Workdeck/sessions` and `sessions-codex` (written by the session hooks) | reads; never deletes or trims files, that stays the app's job |
| Claude Code limits | `claude-usage.json` and `claude-usage-<name>.json` (written by the status line) | reads |
| Codex limits | the tails of `~/.codex/sessions` files | reads; never `~/.codex/auth.json` |

Nothing is sent anywhere, and chat titles are never written to a file or a log.

## Troubleshooting

- **`workdeck: command not found`:** the link is missing or `~/.local/bin` is not on your `PATH`. See [Install and PATH](#install-and-path).
- **`workdeck limits` says `no data yet`:** the status line has not reported for that account. Connect Claude Code in Workdeck's Settings and send a message in it; Codex needs one turn.
- **`workdeck sessions` shows nothing while Claude Code runs:** connect **Session hooks** in Settings → Claude Code · Sessions, then start the session again.
- **No titles in `workdeck chats`:** the output is not a terminal. Over SSH, open a shell with `ssh host` and run the command in it; a command passed to `ssh` directly gets no terminal.
