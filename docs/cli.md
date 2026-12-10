# The workdeck Command

`workdeck` shows your Claude Code chats, live sessions and plan limits in a terminal, also over SSH. It reads the files Workdeck and your agents already write, so it needs the app installed, with Claude Code connected in Settings (status line and session hooks).

[Install](#install-and-path) · [The interactive view](#the-interactive-view) · [Running in tmux](#running-in-tmux) · [Commands](#commands) · [Where the data comes from](#where-the-data-comes-from) · [Troubleshooting](#troubleshooting)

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

Press ⏎ on a chat to continue it with the project's Default Account, or the chat's owner when the project has none; **Tab** asks for the account instead (the chat is linked into it first, as in the Chats window). With tmux installed the chat runs in Workdeck's tmux and the view attaches you to it ([Running in tmux](#running-in-tmux)); without tmux it asks Run here, Install tmux first or Cancel, and Run here continues it in this terminal. A chat that a live session has open asks before it is continued. When `claude` exits or you detach, you are back on Home, with the list reloaded and that chat at the top.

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

Type `/` for the commands: `/chats` (every chat by project, with a filter you type, `⇧Tab` to cycle accounts, `Ctrl-A` for the last 30 days or all, `→` for a chat's actions: Continue with…, Link into…, Unlink from…), `/limits` (every account's windows and resets), `/new` (start a chat in one of your projects, asking for the account when the project has no Default Account), `/lid` (Closed-Lid Mode: the state, ⏎ turns it on, or off after a question; Esc leaves), `/help` (the keys) and `/exit` (`/quit` works too).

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

## Running in tmux

A chat you start or continue from the view, or with `resume` and `new`, runs in Workdeck's own tmux server, so it keeps running when an SSH connection drops. The view attaches you to it; press **Ctrl-\** to detach and get Home back while the chat goes on. Home lists it under Live, and ⏎ on it attaches again, also after `/clear` in the chat (Workdeck finds its tmux session by the process running in it, not by its name). `workdeck attach ID` does the same from the command line. Ctrl-C while the view waits for the app or tmux still quits the view; a chat already started keeps running in tmux and stays in Live. Workdeck's tmux is separate from yours: it does not read your `~/.tmux.conf` and never touches your own sessions. Chats there use true color, as in a terminal at the Mac: Workdeck's tmux passes 24-bit color through and starts `claude` with `CLAUDE_CODE_TMUX_TRUECOLOR=1`, which Claude Code needs under tmux. A terminal without 24-bit color shows approximations.

Each tmux session is named by its chat's ID. Continuing a chat never joins a session that is already running: when a session of that name runs another conversation (after `/clear`, Claude Code gives the conversation a new ID while its tmux session keeps the old name), the new one is named `ID-2`, `ID-3` and so on.

Over SSH a `claude` started in the SSH login is not logged in: macOS keeps the Keychain and some protected folders closed to SSH logins. That is why chats over SSH always run in Workdeck's tmux, which the app starts in your Mac's login session. If the app is not running, the command starts it with `open -g` (no window comes to the front). If nobody is logged in at the Mac's screen, it says `Workdeck's chats need someone logged in at this Mac's screen (or automatic login).` `workdeck lid` and `/lid` never start the app: they say `Workdeck isn't running on this Mac. Start it, then try again (open -a Workdeck).`

`--here` runs `claude` in this terminal instead of tmux. Over SSH it warns that `claude` may not find its login: run `security unlock-keychain` first, and turn on **Allow full disk access for remote users** in System Settings → General → Sharing → Remote Login if a folder is protected. A `claude` run here ends when the connection drops; its chat is saved, and `workdeck resume ID` continues it.

Without tmux, `resume` and `new` at the Mac run `claude` in this terminal. Over SSH, without `--here`, they exit 1 and say that a chat there needs Workdeck's tmux: `brew install tmux`, or `--here` after `security unlock-keychain`.

When tmux is missing, the view says so. Press `i` (with the filter empty) and it asks `Install tmux with Homebrew?` (`Runs: brew install tmux`, Install or Cancel), then runs `brew install tmux` in this terminal; without Homebrew it says `Install Homebrew from https://brew.sh, then run: brew install tmux`. Continuing or starting a chat while tmux is missing asks Run here, Install tmux first or Cancel; over SSH the question adds the two `security unlock-keychain` lines, with Install tmux first selected.

### The app's side

With **Run Terminal chats in tmux** on (Settings → Claude Code · Sessions), the app uses the same tmux: continuing a chat or starting one from the Chats window, and a quick-note hand-off, run in Workdeck's tmux inside a Terminal window; a click on such a session in the notch, or **Attach** in the Chats window, brings forward the Terminal or iTerm2 tab attached to it, else opens a Terminal window running `workdeck attach --session`. Over SSH you can attach to the same chat while it is open at the Mac. See [Chats in tmux](claude-code.md#chats-in-tmux).

### The app link

To start chats in the login session and to control Closed-Lid Mode, the command talks to the app over a socket at `~/Library/Application Support/Workdeck/cli.sock`. Only Workdeck's signed command may connect, and the app answers exactly four requests: the state of Closed-Lid Mode, turning it on, turning it off, and starting Workdeck's tmux server. Nothing else, no files, no chat content, no shell commands. Workdeck's tmux runs as its own process for macOS's privacy permissions: chats in it never use Workdeck's permissions (such as Reminders or controlling Terminal), and when one needs a protected folder, macOS asks at the Mac's screen for tmux, not Workdeck.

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

`resume` continues a chat in Workdeck's tmux and attaches this terminal to it, with the project's Default Account, or with `--as NAME` (the chat is linked into that account first, as in the Chats window). When the chat already runs in Workdeck's tmux, it attaches to that session instead of starting the chat again. A chat that a live session has open anywhere else is refused unless you pass `--force`, which starts it in a tmux session of its own (named `ID-2` when `ID` is taken, see [Running in tmux](#running-in-tmux)). `new` starts a chat in FOLDER, with the Default Account of the project that last ran there, else `main`. `--here` runs `claude` in this terminal instead of tmux, as both do without tmux at the Mac. While Workdeck starts on the Mac, the command says `Starting Workdeck on this Mac…` on stderr, and on a terminal `Starting the chat in Workdeck's tmux…` before the chat starts. In tmux the command returns when you detach or the chat ends; otherwise the exit code is `claude`'s; 1 when a command is refused, 2 for wrong usage.

A window that is not running says `starts with your next message`. Names from your accounts and projects are printed without control characters, so a strange name cannot move the cursor or recolor your terminal.

### workdeck attach

```bash
workdeck attach [--session] ID
```

Attaches this terminal to a chat running in Workdeck's tmux. ID is the chat's ID, which finds the tmux session it runs in whatever that session's name, or the name of a session in Workdeck's tmux. While the chat is live only outside Workdeck's tmux (in Terminal, say), the name is not used: the command says where the chat runs, as Live does, and exits 1. With `--session`, ID is only the exact name of a session in Workdeck's tmux and no chat is looked for; the app's Terminal windows attach this way. Ctrl-\ detaches. Exit 1 when no such chat or session runs there.

### workdeck lid

```bash
workdeck lid [on|off|status] [--yes]
```

Closed-Lid Mode from the terminal, as in the popover. `status` (the default) prints whether it is on, the power source and the heat. `on` runs at once; `off` asks first, and without `--yes` it prints the question and exits 1 with nothing changed. When the state afterwards is not the one asked for (a safeguard such as the battery threshold refused it), it prints the state, says why on stderr (or `Closed-Lid Mode is still off.`) and exits 1; `/lid` shows the same line. Turning it off while the lid is closed makes the Mac sleep at once and drops an SSH connection.

```
Closed-Lid Mode
● On · stays on after restarts until you turn it off
Power   power adapter
Heat    normal
```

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
- **`Couldn't start the chat in Workdeck's tmux.`:** Workdeck's tmux needs tmux 3.2 or later (it uses `-N` and `extended-keys`). `tmux -V` shows the version; `brew upgrade tmux` updates it.
- **No titles in `workdeck chats`:** the output is not a terminal. Over SSH, open a shell with `ssh host` and run the command in it; a command passed to `ssh` directly gets no terminal.
