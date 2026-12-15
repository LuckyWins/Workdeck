# Workdeck — Command Line Tool Design

**Date:** 2026-12-09
**Status:** Approved

## 1. Intent

The user has a Mac mini where agents work and connects to it over SSH from a MacBook. Today everything Workdeck does lives in the menu bar app, which an SSH session cannot see. The user wants a terminal version, `workdeck`: see the chats of every Claude Code account, continue a chat under another account, see what runs on that Mac right now and how much of each plan is left, and keep a Mac awake with its lid closed. The same command serves any Mac with Workdeck, a MacBook reached over SSH included.

It should look and behave like Claude Code's own CLI: drawn inline in the terminal, a rounded box at the top, lists picked with the arrow keys, a hint line at the bottom, commands behind `/`.

A chat started from `workdeck` must keep running on the Mac after the SSH connection drops (the MacBook's lid closes, the network goes), and the user must be able to come back to it from the list. Sitting at that Mac, the user must be able to open the same chat in a window, and a chat Workdeck started there in Terminal must be reachable over SSH later.

Decided with the user (2026-12-09):

- **First version:** the home screen, `/chats` with search, continuing a chat or starting a new one under a chosen account, live sessions, limits, Closed-Lid Mode (`/lid`).
- **Not wanted:** the notch and quick notes.
- **Later:** statistics, the Instances window (compare, copy), adding an instance, connecting hooks and the status line.
- **Sessions survive SSH** in tmux (§3.1). The CLI itself says when tmux is missing and offers to install it; `install.sh` says so too.
- **The app owns Workdeck's tmux server** (§3.3), so every chat in it runs in the Mac's own login session, as if started at its screen. It is started only when needed, never at the app's launch (decided 2026-12-10), so a Mac that never uses it runs no tmux. When the app is not running, the CLI starts the app, never the server itself. A Mac with nobody logged in at its screen (after a reboot, without automatic login) is not supported.
- **The app and tmux meet both ways** (§6): a click on such a session in the notch, or Attach in the Chats window, opens it in Terminal; a new setting, **Run Terminal chats in tmux** (off by default), makes the chats Workdeck opens in Terminal start in its tmux, so they can be picked up over SSH. A `claude` typed by hand stays outside tmux.
- **Rendering:** a small terminal layer of Workdeck's own in Swift (§3.2). If it causes too much trouble, the fallback to discuss is TypeScript with Ink, as Claude Code is built.
- **Install:** `workdeck` ships inside `Workdeck.app` and updates with it; `install.sh` always links it into `~/.local/bin`; Settings → General shows the link and installs it for `make install` users (§4).
- **Codex** appears as in the notch: its live sessions and its limits; chats are Claude Code's only (the app has no Codex chat list either).
- Every section of this spec carries a mockup of how it looks.
- **Look, chosen from mockups (2026-12-10):** Home as in §5.1 (variant A), Chats grouped by project as in §5.3 (A), every question (account picker, warnings, confirmations) as a numbered box like Claude Code's permission prompts (§5.4, B), Limits one block per account (§5.7, A); and more color than the first mockups: limits colored by level, one color per account everywhere it appears, colored statuses and tags, keys bright in the hint lines (§8). The mockups: https://claude.ai/artifact/Cis8Sg8TFckJJQ9gCR1K3K (row "Выбранные варианты: больше цвета").

## 2. Goals, Non-Goals, Anti-Goals

**Goals**

- Over SSH, within seconds: which sessions run on this Mac, which wait for the user, which account has room left, and the last chats of every account.
- Continue any chat under any account in two keys, with the same linking and the same warnings as the Chats window.
- A chat started from `workdeck` keeps running after the connection drops, and one key attaches to it again.
- Closed-Lid Mode on and off from the terminal, through the running app and its safeguards.
- A chat in Workdeck's tmux opens in a Terminal window on that Mac from the notch or the Chats window, and, with the setting on, a chat Workdeck opens in Terminal can be attached over SSH.
- Feels like Claude Code: same layout habits, keys and tone.

**Non-goals**

- In the CLI: the notch, alerts with sound or haptics, quick notes, VS Code.
- Reaching a chat started by typing `claude` in a terminal: it has no shared terminal, so it can be seen in Live and continued once it is closed, never attached.
- A Mac with nobody logged in at its screen: no app, no tmux server in a login session, a locked Keychain. The CLI says so (§3.3).
- Statistics, the Instances window, adding or removing instances, connecting hooks or the status line (later, §13).
- Setting a project's Default Account from the terminal (read only in this version; §7.1).
- A Codex chat list.
- Machine-readable output (`--json`).
- Working without Workdeck installed on the Mac: the CLI reads what the app's hooks and status line write.

**Anti-goals**

- Changing or deleting a transcript. The CLI, like the app, only creates and removes links.
- Deleting or trimming session event files: that is the app's job, and two cleaners would race.
- Keeping a Mac awake without the app running to apply the safeguards. `/lid` asks the app; it never talks to the helper.
- Taking Claude Code keys away from Claude Code inside tmux (Ctrl-B backgrounds a command in Claude Code, so tmux's default prefix must not be used).
- Chat titles written anywhere: no file, log, tmux session name or terminal window title.
- A slow or broken `workdeck` getting in the way of the app: they share files, not a process.

## 3. Approaches

### 3.1 Keeping sessions alive after SSH drops

1. **tmux (chosen).** Workdeck starts `claude` in a tmux session on its own server socket (`tmux -L workdeck`) with its own configuration, so the user's own tmux is untouched. Reattaching shows the screen as it was, history included. Cost: tmux must be installed on each Mac (`brew install tmux`; free, ISC license, no paid tiers). Without it, the CLI offers to install it; at the Mac's own screen it can still run a chat in the current terminal (§5.5).
2. **A terminal host of Workdeck's own** (like `dtach`): a background process holds a pseudo-terminal with `claude` and the CLI attaches to it. Nothing to install, but on reattach the screen is not restored unless Workdeck emulates and keeps it — in effect writing tmux again. Rejected: large and risky for what tmux already does well.
3. **The system's `/usr/bin/screen`.** Rejected: it is GNU screen 4.00.03 from 2006 (checked on macOS 27.0.1), without true color and with weak UTF-8, so Claude Code's interface would draw badly.

### 3.2 Drawing the interface

1. **A small layer of Workdeck's own in Swift (chosen).** Claude Code draws inline, not full screen, and needs few pieces: a box, a list with a selection, a hint line, a `/` menu. That is raw keyboard input, ANSI colors and redrawing the lines that changed. No dependency, and a frame is a pure function of the state, so it can be tested.
2. **ncurses from the system.** Rejected: full screen, it looks like `htop`, not like Claude Code.
3. **TypeScript with Ink, as Claude Code is built.** Closest look, but needs Node on every Mac and shares no code with the app. The fallback if option 1 causes too much trouble; to be discussed then, not assumed.

### 3.3 Where Workdeck's tmux server runs

Every chat in tmux inherits the context of the process that started the tmux server. An SSH login has no access to the login Keychain, where Claude Code keeps its login, nor, unless Remote Login's "Allow full disk access for remote users" is on, to the protected folders (Documents, Desktop, iCloud Drive). Checked on 2026-12-10 (§11.1): `claude` started in an SSH login, in tmux or not, says `Not logged in · Please run /login` from the start, while a server started from the Mac's own login session reads and updates the login. A server started from SSH would also take those limits to chats opened later from Terminal at the Mac, since they join the same server.

1. **The app starts it (chosen).** Only when needed (decided with the user, 2026-12-10): when the CLI asks over the socket (§7.3) before it starts or attaches a chat, and when the app itself opens a chat in tmux (§6.2). Never at the app's launch, so colleagues who never use the command or the switch run no tmux server. The app starts `tmux -L workdeck` with Workdeck's configuration if it is not running. The app runs in the Mac's login session, so every chat gets the same access as one started at the screen. When the app is not running, the CLI starts it (`open -g` on the app the command belongs to; over SSH the app starts in the Mac's login session, checked 2026-12-10) and waits for its socket (decided with the user, 2026-12-10). The CLI never starts the tmux server itself. When no one is logged in at the Mac's screen, the CLI says that Workdeck's chats need a login there (or automatic login) and starts nothing.
2. **A launch agent that keeps the server** (`SMAppService.agent`, tmux in the foreground under launchd). Works without the app, but adds a background item to Login Items, a launchd job to the bundle and more code. Rejected for now; the way to go if depending on the app proves a problem.
3. **Always start it from wherever `workdeck` runs.** Rejected: the problem above.

## 4. Install and Updates

`workdeck` is one more command in `Workdeck.app/Contents/Helpers/`, next to `workdeck-hook` and `workdeck-statusline`: a new target embedded like them, signed with the app, updated by Sparkle with the app. The Release workflow archives the app, so it builds and signs the new target without changes, and `check-signatures.sh` already checks every executable in the bundle.

**`install.sh`** always creates (or fixes) the link `~/.local/bin/workdeck` → `<the installed app>/Contents/Helpers/workdeck`, without `sudo`. When `~/.local/bin` is not on `PATH`, and when tmux is missing, it says so after installing:

```
==> Workdeck 1.5.0 installed in /Applications
==> Linked the workdeck command: ~/.local/bin/workdeck
    ~/.local/bin is not on your PATH. Add this line to ~/.zshrc:
      export PATH="$HOME/.local/bin:$PATH"
==> Chats you start from workdeck keep running after SSH disconnects
    only with tmux. Install it with: brew install tmux
```

**Settings → General** gets a row for the command:

```
 Command Line Tool
 workdeck   ~/.local/bin/workdeck                       ✓ Installed
```

```
 Command Line Tool
 workdeck   Run Workdeck from a terminal, also over SSH.   [Install]
```

**Install** creates the same link (shown with the PATH line when needed). A link that points into another copy of Workdeck shows **Fix** instead and points it here. Removing the app leaves a dangling link; `docs/install.md`'s uninstall steps remove it.

## 5. Screens

General rules for every screen: drawn inline below the prompt, never taller than the terminal (lists scroll inside the frame); ↑↓ move, ⏎ acts, Esc goes back or clears a filter, Ctrl-C quits from anywhere. The frame redraws by itself: live sessions and limits change while it is open, as in the notch.

### 5.1 Home

`workdeck` with no arguments.

```
╭─ Workdeck · mac-mini ──────────────────────────────────────╮
│ main    5h ████████░░░░ 62%  ↺ 1h 20m   week 41%           │
│ work    5h █░░░░░░░░░░░ 12%  ↺ 3h 05m   week  8%           │
│ codex                                week 15%  ↺ Mon 08:00 │
╰────────────────────────────────────────────────────────────╯

 Live
 ✻ Workdeck      main   working · Edit NotesPanel.swift  ✦2
 ◐ api-server    work   waiting for you                  tmux
 · landing       codex  idle · 12m

 Recent chats
 › Fix due date colors        Workdeck     main        2m
   Release 1.4 checklist      Workdeck     work        1h
   Migrate auth tokens        api-server   main+work   1d  open
   Landing hero copy          site         main        3d

 ↑↓ select · ⏎ open · tab account · / commands · type to filter
```

- **Box:** the Mac's name, then one line per Claude Code instance and one for Codex: the 5-hour bar with percent and reset, then the week; Codex shows only the windows its plan reports. Colors follow the notch's thresholds. Data older than the window it describes is dimmed with its age (`5h 62% · 3h ago`); an instance with no data shows `no data yet`.
- **Live:** every live session on this Mac, Claude Code and Codex, in the notch's order. The status mark (a Claude Code-style spinner while working, `◐` waiting, `·` idle), project, account (`codex` for Codex), the status with the current step, `✦N` running agents. `tmux` marks a session Workdeck started in its tmux, which ⏎ attaches to. Hidden when there is none.
- **Recent chats:** the eight newest chats of all instances, as in the Chats window: title, project, owner (`main+work` when linked), age. Tags: `open` (live now), `split`, `no folder` (dimmed, cannot be continued).
- **Typing** filters Recent chats by title and project, like the Chats window's search; Esc clears it.
- **⏎** on a Live row: attach when it is in Workdeck's tmux, otherwise a note of where it runs (§5.6). On a chat: continue it (§5.4).
- **Tab** on a chat: pick the account (§5.4).

### 5.2 Commands

`/` opens the command menu at the bottom, as in Claude Code; typing narrows it.

```
 /li
 › /limits    Plan limits of every account
   /lid       Closed-Lid Mode
```

Commands in this version: `/chats`, `/limits`, `/lid`, `/new` (a new chat in a project, §5.4), `/help`, `/exit`. As in Claude Code, `/quit` is another name for `/exit`: typing it shows `/exit`'s row.

### 5.3 Chats

`/chats`: every chat of every instance, grouped by project, newest project first, like the Chats window.

```
 Chats · all accounts · last 30 days          filter: auth▏

 api-server                               default: work
 › Migrate auth tokens          main+work    1d   open
   Rotate auth secrets          work         6d

 Workdeck
   Auth for usage API           main        12d   split

 ↑↓ select · ⏎ open · tab account · → actions · ⇥ accounts · esc back
```

- Typing filters by title and project. `⇥` (Shift-Tab) cycles the account filter (all, then each instance: its own chats and those linked into it, as the window's account filter). Ctrl-A switches the period between the last 30 days and all.
- A project header shows its Default Account when the app has one set for it.
- ⏎ and Tab as on Home. ⏎ on a project header starts a new chat there (§5.4).
- **→** opens the chat's actions, the Chats window's `…` menu:

```
 Migrate auth tokens
 › Continue with…
   Link into…              work
   Unlink from…            work
 esc back
```

**Link into…** links without opening, **Unlink from…** removes only the link, both as in the window.

### 5.4 Continuing a Chat and Choosing the Account

**⏎** continues with the project's Default Account when the app has one set, otherwise with the chat's owner. **Tab** always asks:

```
╭──────────────────────────────────────────────────╮
│ Continue "Fix due date colors" with which        │
│ account?                                         │
│                                                  │
│ ❯ 1. main   5h 92% · wk 61%   owner              │
│   2. work   5h 12% · wk  8%   links it in        │
│                                                  │
│ 1–2 or ↑↓ ⏎ choose · esc cancel                  │
╰──────────────────────────────────────────────────╯
```

**Every question is a box like this one** (the picker, the warnings and confirmations of §5.4, §5.5 and §5.8): a rounded border (accent for a choice, orange for a warning), the question, numbered choices with `❯` on the selected one, and a hint line. A digit picks its choice at once; ↑↓ and ⏎ work too; Esc is the last choice (Cancel) or closes the box.

The limits are there so the account with room left is easy to pick. Picking an account that is not the owner links the chat in first, exactly as the Chats window does (`ChatLinker`, recorded in the app's link list). A conflict or a failed link shows the window's messages (`work already has its own chat with this ID.`).

**A chat that is open somewhere** (a live session with its ID) asks first. When the live one is in Workdeck's tmux, attaching is offered first, because that is almost always what the user wants:

```
╭──────────────────────────────────────────────────╮
│ ! "Migrate auth tokens" is open in Workdeck's    │
│ tmux on this Mac. Writing to it from two places  │
│ corrupts it.                                     │
│                                                  │
│ ❯ 1. Attach to it                                │
│   2. Continue anyway                             │
│   3. Cancel                                      │
╰──────────────────────────────────────────────────╯
```

Otherwise (open in Terminal, VS Code, Cursor… on that Mac) the choices are **1. Continue anyway** and **2. Cancel**, and the text names the host as the window does (`is open in Terminal on this Mac`). The border and the "corrupts it" sentence are orange.

**A new chat:** ⏎ on a project header in `/chats`, or `/new`, which lists the projects of the known chats (folders that still exist) with a filter. It opens on the project's Default Account, otherwise asks with the same picker.

### 5.5 Running in tmux

With tmux installed, continuing or starting a chat creates a session on Workdeck's tmux server and attaches to it. Over SSH this is the only way a chat reaches Claude Code's login (§3.3), so over SSH chats always run there (decided with the user, 2026-12-10); running in this terminal (**Run here**, `--here`) is for a terminal at the Mac's screen. One line comes first, then the chat takes the terminal:

```
 Detach with Ctrl-\ : the chat keeps running and stays in Live.
```

Detaching (or `claude` exiting, which ends its tmux session) brings the Workdeck home screen back.

Workdeck's tmux configuration (my calls, see §12): no prefix key, Ctrl-\ detaches, no status bar, mouse on and a long history for scrolling, true color passed to the terminal (`terminal-features ',*:RGB'`) and `claude` started with `CLAUDE_CODE_TMUX_TRUECOLOR=1` and `COLORTERM=truecolor`, because Claude Code clamps to 256 colors under tmux since 2.1.77 (a terminal without 24-bit color shows approximations), extended keys so Shift-Enter reaches Claude Code, `window-size latest` (§6.1). `claude` runs as the Chats window runs it: in the project folder, with `CLAUDE_CONFIG_DIR` for an extra instance, Claude Code's own variables cleared first, through an interactive login zsh so `PATH` matches the user's terminal.

**Without tmux** the home screen says so once per run, under the box:

```
 ! tmux is not installed: chats over SSH need it.
   Press i to install it with Homebrew.
```

Continuing a chat then asks, in the box of §5.4:

```
╭──────────────────────────────────────────────────╮
│ Run "Fix due date colors" in this terminal?      │
│ It ends when this connection closes.             │
│                                                  │
│ ❯ 1. Run here                                    │
│   2. Install tmux first                          │
│   3. Cancel                                      │
╰──────────────────────────────────────────────────╯
```

Over SSH (`SSH_CONNECTION` is set) the box adds a line, and **Install tmux first** is the selected choice:

```
│ Over SSH, Claude Code can't reach its login      │
│ unless you run security unlock-keychain first.   │
```

`--here` over SSH prints the same line on stderr before it runs `claude`.

**Run here** replaces the Workdeck screen with `claude` until it exits, then comes back. **Install tmux** (`i` on Home, or this item) confirms, then runs `brew install tmux` in the terminal with its output visible and returns:

```
╭──────────────────────────────────────────────────╮
│ Install tmux with Homebrew?                      │
│ Runs: brew install tmux                          │
│                                                  │
│ ❯ 1. Install                                     │
│   2. Cancel                                      │
╰──────────────────────────────────────────────────╯
```

Without Homebrew it shows `Install Homebrew from https://brew.sh, then run: brew install tmux` and runs nothing.

### 5.6 Live Sessions

⏎ on a Live row:

- **In Workdeck's tmux:** attaches (§5.5).
- **Anywhere else** (Terminal, iTerm2, VS Code… on that Mac): it cannot be attached over SSH. A note says where it runs and what can be done:

```
 api-server runs in Terminal on this Mac and can't be attached from here.
 Its chat can be continued, but not while it is open there.
 esc back
```

Codex sessions show and behave the same way. The CLI starts only Claude Code chats; a Codex session the app started in Workdeck's tmux (a quick note's hand-off, §6.2) attaches like any other.

### 5.7 Limits

`/limits`: the box's figures in full, per account.

```
 Limits

 main                                       updated 2m ago
   5h    ████████░░░░░░░░  62%   resets in 1h 20m
   week  ██████░░░░░░░░░░  41%   resets Thu 09:00

 work                                       updated 3h ago
   5h    starts with your next message
   week  █░░░░░░░░░░░░░░░   8%   resets Sat 13:00

 codex                                      updated 5m ago
   week  ██░░░░░░░░░░░░░░  15%   resets Mon 08:00

 ■ under 80%   ■ 80–95%   ■ 95% and over      esc back
```

Codex shows only the windows its plan reports (Pro Lite: the week). The legend's numbers are the thresholds set in Settings → Notch, its squares drawn in the three level colors (§8).

Texts come from `LimitsText`, as in the notch.

### 5.8 Closed-Lid Mode

`/lid` asks the running app (§7.3).

```
 Closed-Lid Mode
 › ● On · stays on after restarts until you turn it off
   Power   battery 64% · turns off below 20%
   Heat    normal
 ⏎ turn off · esc back
```

```
 Closed-Lid Mode
 › ○ Off
   Power   power adapter
 ⏎ turn on · esc back
```

Other states, each with its own line instead of the switch:

- Workdeck is not running: `Workdeck isn't running on this Mac. Start it, then try again.` (with the command to start it: `open -a Workdeck`).
- The helper needs approval: `Approve Workdeck's helper in System Settings › General › Login Items on this Mac.`
- A safeguard refused: the app's own notice text (low battery, heat).

Turning it on or off goes through the same path as the app's switch, so the choice is remembered and the safeguards apply exactly as there.

Turning it off from the CLI always asks first (**my call**): with the lid closed, the Mac sleeps at once and the SSH connection is lost with no way to wake it remotely.

```
╭──────────────────────────────────────────────────╮
│ ! Turn off Closed-Lid Mode?                      │
│ If the lid is closed, this Mac sleeps right away │
│ and this connection drops.                       │
│                                                  │
│ ❯ 1. Turn off                                    │
│   2. Cancel                                      │
╰──────────────────────────────────────────────────╯
```

`workdeck lid off` prints the same warning and needs `--yes` to go ahead.

### 5.9 Commands Without the Interface

For scripts and one-off use. Output is plain text. Chat titles are printed only when `stdout` is a terminal; piped or redirected, `workdeck chats` prints the session ID, project, owner and age without the title, so a title never lands in a file (**my call**, following the app's rule that titles are display-only).

```
$ workdeck --help
Workdeck in the terminal: chats, sessions and limits of your agents.

Usage:
  workdeck                       Open the interactive view
  workdeck chats [--all] [--account NAME]
  workdeck sessions
  workdeck limits
  workdeck resume ID [--as NAME] [--here] [--force]
  workdeck new FOLDER [--as NAME] [--here]
  workdeck attach [--session] ID
  workdeck lid [on|off|status] [--yes]

  --here     run in this terminal instead of tmux
  --session  ID is the name of a session in Workdeck's tmux, not a chat's ID
```

`resume` and `new` follow §5.4 and §5.5 (they refuse a chat that is open elsewhere unless `--force`; they attach instead when it is in Workdeck's tmux). Without a terminal (`stdout` not a TTY), `workdeck` alone prints the help and exits 2. Exit codes: 0 done, 1 failed, 2 wrong usage.

## 6. The App and Workdeck's tmux

### 6.1 Opening a tmux Chat at the Mac

A session in Workdeck's tmux is a session like any other in the notch and the Chats window; only opening it changes.

- **Notch:** a click on it focuses the Terminal tab already attached to it (tmux knows the TTY of each attached client, and `TerminalTab` already finds a tab by TTY). With none attached, a new Terminal window opens running `workdeck attach --session <name>` (through `TerminalAppLauncher`, like the Chats window's Terminal): the session's exact name, since a chat continued anyway is still live outside tmux until its new `claude` reports, and `attach <id>` would refuse it.
- **Chats window:** a chat open in Workdeck's tmux offers **Attach** on hover in place of **Terminal**:

```
 Migrate auth tokens     api-server · main+work · 1d   ● tmux    Attach   VS Code
```

  Continuing it with another account asks as the CLI does (§5.4): **Attach to it**, **Continue anyway**, **Cancel**.
- **Two places at once:** the Mac's Terminal and an SSH session can be attached together and see the same screen; its size follows the one that typed last (`window-size latest`).

### 6.2 Run Terminal Chats in tmux

A switch in Settings → Claude Code, **off by default** (decided with the user; §13 has the follow-up):

```
 Run Terminal chats in tmux                                          ○
 Chats Workdeck opens in Terminal keep running when the window closes,
 and you can attach to them over SSH with workdeck.
```

Without tmux the switch is disabled and the line under it reads `Needs tmux: brew install tmux`.

With it on, everything Workdeck opens in Terminal to run an agent starts in its tmux inside a Terminal window: continuing a chat and a new chat from the Chats window, and a quick note handed to Claude Code or Codex (⌘↩). Sign-in scripts for instances stay plain Terminal. Closing the window detaches: the chat keeps running, stays in the notch and in Live, and ends when the agent exits. The command line that starts a chat in tmux is built in one shared place (§7.2) for the app and the CLI.

A `claude` typed by hand in any terminal stays outside tmux (§2).

## 7. Data and Sharing With the App

### 7.1 What the CLI Reads and Writes

| Data | Where | CLI |
|---|---|---|
| Instances | app's `UserDefaults` (`claudeInstances.list`), `~/.claude-<name>` | reads |
| Transcripts | each instance's `projects/` | reads (`TranscriptPeek`), never changes |
| Chat links | hard and symbolic links, app's `claudeChats.links` | creates and removes links, updates the list (`ChatLinker`, `ChatLinkStore`) |
| Default Account | app's `claudeChats.defaultAccounts` | reads |
| Live sessions | `Application Support/Workdeck/sessions`, `sessions-codex` | reads; never trims or deletes |
| Claude Code limits | `claude-usage[-<name>].json` | reads |
| Codex limits | tails of `~/.codex/sessions` files (`token_count` lines) | reads as `CodexLimitsSource` does; never `~/.codex/auth.json` |
| Closed-Lid Mode | the running app (§7.3) | asks |
| tmux | server `-L workdeck` | asks the app to start the server (§3.3), starting the app when it is not running, never the server itself; starts sessions, lists them (name and pane process), attaches |

The app's `UserDefaults` are read through its domain (`com.appcreators.workdeck`), injected so tests use `makeTestDefaults()`.

### 7.2 Shared Code

The Foundation-only parts the CLI needs move out of the app target into folders compiled into both, the way `ClaudeHooks/` and `ClaudeUsage/` are: chat index, linker and peek, instances and their store, the session reducer and model, process liveness, the Codex limits parser, `LimitsText`, `ShellCommand`. Everything moved is explicitly `nonisolated` or an actor. The app's controllers stay in the app and use the shared code, so the CLI and the Chats window cannot drift apart.

### 7.3 The CLI Talking to the App

`/lid` and the tmux server need the app. The app listens on a Unix socket in `~/Library/Application Support/Workdeck/` (folder `0700`). It accepts a client only when the peer's code signature (from the socket's audit token) is Workdeck's `workdeck` command signed by the team in `Shared/HelperConstants.swift`. The boundary is the peer's uid: the code check is defense in depth, since the kernel computes the audit token from the peer's PID when asked and a process of the same user can hand its connection to a signed `workdeck` it starts, which is why the requests take no arguments and do only what the switch does. Four requests, none with arguments: Closed-Lid status, on, off, and "start the tmux server" (with Workdeck's own configuration; it never runs anything the client names). On and off call the same controller method as the switch. Nothing reaches the privileged helper from the CLI, and the helper is not changed. A new way into the app, so the plan includes a security review of it. The tmux server never runs with the app's privacy permissions (TCC: Automation of Terminal or iTerm, Reminders, folder access), which any process of the same user could otherwise use by having the app start it: the app starts the `start-server` client with `posix_spawn` and `responsibility_spawnattrs_setdisclaim` (libSystem, no public header, looked up at run time; without it the start goes on and logs once). tmux is then responsible for itself, so chats in it get their own permission prompts, naming tmux, and never Workdeck's grants (decided with the user, 2026-12-10).

### 7.4 Privacy

The app's rules hold in the CLI: chat titles are shown in the terminal and nowhere else (not in tmux session names, which use the chat's session ID, or `<id>-2`, `<id>-3`… when a session already has that name; not in the terminal's window title; not in logs). Logs name actions, projects and short session IDs, like `WorkdeckLog.chats`. Nothing is sent anywhere.

## 8. Terminal Rendering

- Inline below the prompt, like Claude Code; on quit the frame is erased and the shell prompt follows.
- Colors: true color when `COLORTERM` says so, otherwise 256 colors; `NO_COLOR` or `TERM=dumb` turns them off. Chosen from mockups (2026-12-10), true color / 256:
  - **Accent** `#D97757` / 173 (Claude Code's): boxes, the selection marker and the selected row's marker, working sessions, the filter text, project headers' bar `▍`.
  - **Limit levels**, as the notch's thresholds (Settings → Notch, 80 % and 95 % by default): normal `#4FD08B` / 78, warning `#FF9F0A` / 214, critical `#FF6B5E` / 203, bold; a bar's filled cells and its percent take the level's color, its empty cells `#3E3E44` / 238.
  - **One color per account**, wherever its name appears (limits, Live, chat rows, `main+work`, pickers): by the instances' order, main first, from blue `#7AA2F7` / 111, purple `#BB9AF7` / 141, cyan `#7DCFFF` / 117, pink `#F5A3D0` / 218, sand `#D7C49E` / 187, repeating; Codex always mint `#4FC3A1` / 79 (its mark's color in the notch). Red and green are kept for levels.
  - **Statuses and tags:** waiting and `open` orange `#FF9F0A`; `split` red; running agents `✦N` cyan; idle, ages, resets and `updated …` dim `#8B8B90` / 245; project names light gray `#B4B4BA` / 250; titles default, the selected one bold.
  - **Hint lines:** keys bold in the default color, their words dim (`↑↓ select · ⏎ open`).
- Width: at least 60 columns; narrower drops the age, then the project column. Text width is measured per character (`wcwidth`), so emoji and CJK titles line up. A resize redraws.
- Raw mode is restored on every exit path, a crash signal included.

## 9. Tests

- Frames as pure functions: state → lines, compared with expected text (Home, Chats, pickers, Limits, Lid states, narrow widths).
- Key decoding (arrows, Shift-Tab, Esc versus escape sequences, Ctrl keys).
- Choosing the account (Default Account, owner, picker) and the open-elsewhere cases.
- tmux command lines (quoting, environment, configuration) built without running tmux; finding a live session's tmux session.
- The app socket: request and reply encoding; refusal of an unsigned peer where it can be tested.
- `install.sh`: link created, fixed, PATH hint, tmux hint (`test_install.py`).
- App side: the Chats window's and the notch's choice between attach, focus and a new window; the switch's command lines with and without tmux.
- Root-level and SSH behavior (tmux surviving a dropped connection, the server started by the app versus from SSH, attaching from the Mac and over SSH at once, `/lid` on a closed MacBook) go into `docs/testing.md` as manual steps.

## 10. Docs and Changelog

- New `docs/cli.md`: every screen, keys, tmux, troubleshooting (§11).
- `docs/install.md`: the link, `PATH`, tmux, uninstall removing the link.
- `docs/claude-code.md`: Attach in the Chats window and the notch, the **Run Terminal chats in tmux** switch.
- `make screenshots` if the Chats window looks different in the demo (an Attach row).
- README Features gets a line, and `site/index.html` its matching text.
- `CHANGELOG.md` `### New` under Unreleased.
- `CLAUDE.md`: the new target and the shared folders in Architecture.

## 11. Risks and Probes

Where to test (decided with the user, 2026-12-09): everything runs on the development MacBook first, over `ssh localhost` (Remote Login on, limited to the user, turned off again afterwards), which gives a real SSH login on the same Mac: the probes below, a dropped connection (closing the SSH client), attaching from SSH and from Terminal at once. Only the finished build goes to the Mac mini for a test over SSH from the MacBook. What `ssh localhost` cannot show is left for that step: a Mac with nobody logged in at its screen, and `/lid` on a MacBook whose lid is closed (reached from the Mac mini).

To check early in the build:

1. **Claude Code's login and folder access in tmux** (§3.3). Done on 2026-12-10 over `ssh localhost` with the user present. An SSH login, with a terminal or without, and a tmux server started from it: the login Keychain refuses (`security` exit 36, "User interaction is not allowed"), `~/Documents` is refused, and `claude -p` says `Not logged in · Please run /login`. A tmux server started from the Mac's login session: the Keychain item reads and Claude Code updates it, `~/Documents` reads. `open -g -a` over SSH starts an app in the login session. Hence §3.3 and §5.5: the app starts the server, the CLI starts the app, chats over SSH always run in the app's tmux. `docs/cli.md` covers `security unlock-keychain` and Remote Login's full disk access option.
2. **Folder access of the app's tmux chats.** A chat in the server the app started reaches protected folders as Workdeck, so macOS may ask on the Mac's screen ("Workdeck would like to access files in your Documents folder") the first time one does, where nobody may be over SSH. Check first in part 3, once the app starts the server, with the user at the Mac; the answer decides whether Settings or the CLI says to allow it ahead.
3. **Claude Code keys inside tmux:** Ctrl-\ unused by Claude Code, Shift-Enter and other extended keys arriving, true color, the spinner.
4. **Reading the app's `UserDefaults` from another process** (`UserDefaults(suiteName:)` with the app's domain, or `CFPreferences`), and writing `claudeChats.links` while the app runs.
5. **Matching a live session to its tmux session:** by process, never by name: the hook's `CLAUDE_PID` against tmux's pane process (`#{pane_pid}`), equal when the login zsh hands over to `claude`, else one of its first four ancestors (read with `sysctl`) is the pane's process: `claude`'s parent, or for a Codex installed through npm the native binary's grandparent (`node` between). A name cannot be trusted: `/clear` gives the conversation a new session ID while its tmux session keeps the old name. So a new tmux session is named by the chat's ID, or `<id>-2`, `<id>-3`… while a session has that name, and opening a chat never joins a session that runs (Continue anyway starts a separate one); `resume` attaches only when the chat's live session is in Workdeck's tmux by this match, and `workdeck attach` takes a chat ID or a session name (`--session`: only that exact name, no chat looked for).
6. **Focusing the Terminal tab of a tmux client** (§6.1): `TerminalTab` finds tabs by the TTY of the session's process; for a tmux session that TTY is the pane's, so the lookup has to go through tmux's client TTYs instead. Check with Terminal and iTerm2.
7. **The app finding tmux:** the app does not get the shell's `PATH`; it looks in `/opt/homebrew/bin` and `/usr/local/bin`, or asks a login shell once.

## 12. Left to the Builder

- Target and folder names (`WorkdeckCLI/` with a thin `main.swift`; its logic compiled into the tests like `WorkdeckHelper/`'s sources is expected), the bundle identifier (`com.appcreators.workdeck.cli`, like the other commands).
- How the shared code is split into folders.
- The terminal layer's internals (line diffing, input loop, timers) within §8.
- The socket's wire format.
- **My calls, open to change:** Ctrl-\ as the detach key with no tmux prefix (Ctrl-B belongs to Claude Code; kept by the user for now, 2026-12-10); tmux always used when installed, also outside SSH; ⏎ on a chat uses the Default Account or the owner without asking (the window asks); eight chats on Home; Ctrl-A for the period; titles only on a terminal (§5.9); confirming Closed-Lid off (§5.8); Codex hand-offs from quick notes also in tmux (§6.2); the exact texts.

## 13. Later

- `/stats`: this week and the activity grid in text.
- The Instances window's compare and copy; adding and removing instances; connecting hooks and the status line. Every setting and adding instances from the terminal are planned right after part 4 (`TODO.md`, item 21).
- Setting a project's Default Account from the terminal (needs the app to follow changes made by another process).
- `--json` output (decide what to do about titles first).
- Codex chats, once the app lists them.
- **Run Terminal chats in tmux on by default**, if testing on the Mac mini finds no problems (the user, 2026-12-09); recorded in `TODO.md` once tested.
