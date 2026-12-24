# The workdeck Command

`workdeck` shows your Claude Code chats, live sessions and plan limits in a terminal, also over SSH, and changes Workdeck's settings, accounts and version. It reads the files Workdeck and your agents already write, so it needs the app installed, with Claude Code connected in Settings (status line and session hooks).

[Install](#install-and-path) · [The interactive view](#the-interactive-view) · [Running in tmux](#running-in-tmux) · [Settings, accounts and updates](#settings-accounts-and-updates) · [Commands](#commands) · [Where the data comes from](#where-the-data-comes-from) · [Troubleshooting](#troubleshooting)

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

Type `/` for the commands: `/chats` (every chat by project, with a filter you type, `⇧Tab` to cycle accounts, `Ctrl-A` for the last 30 days or all, `→` for a chat's actions: Continue with…, Link into…, Unlink from…, End chat… for one in Workdeck's tmux, or a project's: Default account…), `/limits` (every account's windows and resets), `/new` (start a chat in one of your projects, asking for the account when the project has no Default Account), `/lid` (Closed-Lid Mode: the state, ⏎ turns it on, or off after a question; Esc leaves), `/settings` and `/update` ([below](#settings-accounts-and-updates)), `/macs` ([other Macs](#workdeck-macs)), `/help` (the keys) and `/exit` (`/quit` works too).

| Key | Does |
|---|---|
| ↑ ↓ | move |
| PgUp PgDn | move a page in Chats, New chat and a diff, scroll Limits and Help |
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

Over SSH a `claude` started in the SSH login is not logged in: macOS keeps the Keychain and some protected folders closed to SSH logins. That is why chats over SSH always run in Workdeck's tmux, which the app starts in your Mac's login session. It starts it as a background job of its own (`com.appcreators.workdeck.tmux`), not as a part of Workdeck, and has a separate, momentary instance of Workdeck register that job, so macOS does not count the job as Workdeck's either: the chats keep running when Workdeck quits, restarts or crashes, also while its window is in front; nothing starts it at login, and it ends when you log out. The server, and every chat in it, gets only what a login shell needs of the app's environment (your home folder, user, shell, `PATH`, temporary folder, language and the SSH agent's socket): the chat's login shell sets the rest from your startup files, as in a new terminal, so nothing of a terminal or an agent that opened Workdeck reaches the chats. The same holds for a chat you start or continue over SSH: with agent forwarding (`ssh -A`) it still uses the SSH agent of the Mac it runs on, not the forwarded one, which would be gone once you disconnect. If that instance cannot register the job (it cannot start, for example while an update waits for Workdeck's restart), Workdeck registers it itself, and if launchd cannot run the job at all, it starts the server as before, as a part of itself: in both cases the chats work, but end if Workdeck quits or crashes while its window is in front (Copy Diagnostics says whether the server runs as the job; Workdeck's log says who registered it). If the app is not running, the command starts it with `open -g` (no window comes to the front), with a clean environment, so nothing of your SSH session or terminal reaches the chats. If nobody is logged in at the Mac's screen, it says `Workdeck's chats need someone logged in at this Mac's screen (or automatic login).` `workdeck lid` and `/lid` never start the app: they say `Workdeck isn't running on this Mac. Start it, then try again (open -a Workdeck).`

`--here` runs `claude` in this terminal instead of tmux. Over SSH it warns that `claude` may not find its login: run `security unlock-keychain` first, and turn on **Allow full disk access for remote users** in System Settings → General → Sharing → Remote Login if a folder is protected. A `claude` run here ends when the connection drops; its chat is saved, and `workdeck resume ID` continues it.

Without tmux, `resume` and `new` at the Mac run `claude` in this terminal. Over SSH, without `--here`, they exit 1 and say that a chat there needs Workdeck's tmux: `brew install tmux`, or `--here` after `security unlock-keychain`.

When tmux is missing, the view says so. Press `i` (with the filter empty) and it asks `Install tmux with Homebrew?` (`Runs: brew install tmux`, Install or Cancel), then runs `brew install tmux` in this terminal; without Homebrew it says `Install Homebrew from https://brew.sh, then run: brew install tmux`. Continuing or starting a chat while tmux is missing asks Run here, Install tmux first or Cancel; over SSH the question adds the two `security unlock-keychain` lines, with Install tmux first selected.

### The app's side

With **Run Terminal chats in tmux** on (Settings → Claude Code · Sessions), the app uses the same tmux: continuing a chat or starting one from the Chats window, and a quick-note hand-off, run in Workdeck's tmux inside a Terminal window; a click on such a session in the notch, or **Attach** in the Chats window, brings forward the Terminal or iTerm2 tab attached to it, else opens a Terminal window running `workdeck attach --session`. Over SSH you can attach to the same chat while it is open at the Mac. See [Chats in tmux](claude-code.md#chats-in-tmux).

### The app link

To start chats in the login session and to control Closed-Lid Mode, the command talks to the app over a socket at `~/Library/Application Support/Workdeck/cli.sock`. Only Workdeck's signed command may connect, and the app answers only a fixed list of requests: the state of Closed-Lid Mode, turning it on, turning it off, starting Workdeck's tmux server, and for [settings and accounts](#settings-accounts-and-updates) the settings state, changing one setting, reviewing and applying a connection, adding an account, turning an account on or off, removing an account and setting a project's Default Account; for [other Macs](#workdeck-macs) their list, making and cancelling an invitation, looking for Macs to add, adding one, trying one again and removing one; and for a Mac that links to this one who this Mac is, letting its key in, and its link. Nothing else: no files, no chat content, no shell commands, and no path from the command, only account and project names, fixed setting names, a digest of a change you were shown, and, to add a Mac, what you typed for it. A password typed for another Mac goes over this socket once and is not kept. The files a request names are checked first: a symbolic link into `~/Desktop`, `~/Documents`, `~/Downloads`, `~/Pictures`, `~/Movies`, `~/Music` or `~/Library`, or out of your home folder, is refused (the app may hold privacy permissions the command's user does not), and the answer says which link and to change that in Settings on the Mac. A diff is answered only from bytes read again without following links. If a file changes while the app reads it for you, a diff asks you to try again and that account's email is left out; an account whose email file is refused is shown without its email. Workdeck's own connects of other accounts, at launch and when an account is added, still follow links, so do not point an account's `settings.json` at anything you keep elsewhere. Workdeck's tmux runs as its own process for macOS's privacy permissions: chats in it never use Workdeck's permissions (such as Reminders or controlling Terminal), and when one needs a protected folder, macOS asks at the Mac's screen for tmux, not Workdeck.

## Settings, accounts and updates

`/settings` shows Workdeck's settings and changes them, also over SSH. It asks the app (started with `open -g` when it is not running, like the tmux path) and shows `Asking Workdeck…` until it answers.

```
 Settings

 General
 › Launch at login                              ● on
   Closed-Lid Mode: turn off below               20%
   Helper                                  ✓ approved

 Claude Code
   Status line                             connected
   Session hooks                           connected
   Fetch usage from Anthropic (unofficial)     ○ off
   Run Terminal chats in tmux                   ● on

 Accounts
   main   me@example.com
   dev    dev@example.com     Limits ✓ · Sessions ✓
   + Add account…

 Codex
   Session hooks                       not connected

 Workdeck 1.8.0 · 1.9.0 is available · /update
```

- **Switches** (Launch at login, Run Terminal chats in tmux): ⏎ flips them at once. When macOS refuses Launch at login, the reason shows under the row (`Approve Workdeck in System Settings › General › Login Items on this Mac.`). Without tmux the tmux switch is dimmed with `Needs tmux: brew install tmux`.
- **Fetch usage from Anthropic (unofficial):** turning it on first shows the same terms as the Settings window (an undocumented endpoint, Claude Code's login token) and asks `Turn on` or `Cancel`; turning it off is at once.
- **Closed-Lid Mode: turn off below:** ⏎ lists the battery levels, 10 % to 50 %.
- **Helper** only shows the state (`✓ approved`, `needs approval`, `installed on first use`), with where to approve it.
- **Codex** is always shown, as in Settings, with `not found` when Codex is missing.

### Connecting and disconnecting

⏎ on **Status line** or **Session hooks** (Claude Code or Codex) shows the diff Settings shows before it connects or disconnects: one part per `settings.json` (or `~/.codex/hooks.json`), `+` and `-` lines, unchanged runs folded, secrets masked. ⏎ then asks `Connect the status line?` (or `Disconnect…`, `Connect session hooks?`), and confirming writes exactly what you saw, with the same backup. When a file changed after the diff was shown, nothing is written: the screen shows the new diff with `<file> changed since this preview…` on top. A `settings.json` that is not valid JSON shows its error under the row. The Settings window and the command each have their own review; one never opens or closes the other's.

### Accounts

Each account shows `● on` or `○ off`. ⏎ on an account opens its actions; main has only **Turn off** or **Turn on**.

- **+ Add account…** asks for a name and checks it as Settings does (lowercase letters, digits and hyphens; not an existing name) while you type. ⏎ creates `~/.claude-<name>`, adds the `claude-<name>` alias to `~/.zshrc` (backed up first; an existing alias is kept) and the account's connections, then signs in. A folder that is already signed in skips the sign-in. An existing `~/.claude-<name>` that is a symbolic link is refused.
- **Sign In** (an account that is not signed in) runs `claude` for that account in a new session of Workdeck's tmux, or in this terminal without tmux at the Mac; Claude Code asks to log in on its first start, otherwise type `/login`. When `claude` exits or you detach, `/settings` asks the app again and shows the email.
- **Turn off** / **Turn on** (main too) does what the switch in Settings does, at once: an account that is off leaves the limits, `chats`, the account pickers and `/limits`, and keeps its alias, files and login. The last account that is on cannot be turned off (`At least one account stays on.`). `chats --account NAME`, `resume --as NAME` and `new --as NAME` for an account that is off, and `resume ID` of a chat that lives only in accounts that are off, print `NAME is turned off. Turn it on in Workdeck's Settings or workdeck /settings.` and exit 1; `resume ID --as NAME` with an account that is on still continues such a chat. A project whose Default Account is off counts as having none: `new` uses the first account that is on, `resume` the chat's own account (or the account it opens in when its own is off), and a new chat in the interactive view asks which account to use. **Default account…** offers only accounts that are on.
- **Remove…** asks `Remove <name>?` with Settings' text: the alias and the account in Workdeck go, the folder `~/.claude-<name>` and its login stay. When `~/.zshrc` cannot be edited, the screen shows the line to delete.

Over SSH without tmux the sign-in is refused: `Signing in over SSH needs tmux on this Mac: brew install tmux`, since a login made in an SSH session cannot be saved to the Keychain. An Add there still adds the account, then refuses the sign-in; **Sign In** works once tmux is installed.

### Default Account

In `/chats`, **→** on a project's header (when there is more than one account) offers **Default account…**: `None`, then every account, the current one marked. The header's `default:` follows, and the Chats window shows it at once. Only a project that Chats lists can be set.

### Updates

`/update` and `workdeck update` install the newest Workdeck from the terminal.

```bash
workdeck update
```

It runs the install script bundled in the app (the same bytes as the install command on the landing page): it reads the update feed, checks the release fits this Mac, downloads it, checks the team signature, quits Workdeck with SIGTERM (Closed-Lid Mode carries over), swaps the app in `/Applications` and opens it. Chats in Workdeck's tmux keep running. It asks nothing: typing the command is the decision. It prints `Checking for updates…` first, then `Workdeck 1.8.0 is up to date.` (exit 0) or `Updating Workdeck 1.8.0 → 1.9.0…` followed by the script's lines. Exit 0 when it installed or is up to date, 1 when it failed or the release does not fit this Mac (the script's message stays on screen). `/update` asks `Update Workdeck 1.8.0 → 1.9.0?` and, on Update, leaves the view and runs the same; with nothing newer it says so and stays.

The script's `--check` (`install.sh --check`) only reads the feed and changes nothing; it prints the newest version and build, and exits 0 when that release fits this Mac, 1 when it does not, 2 when the feed cannot be read. Only the copy in `/Applications` updates. From another copy it says `This workdeck belongs to <path>. Update the copy in /Applications, or build this one again.` and does nothing. When a newer version is remembered by the app (automatic checks), Home shows `Workdeck 1.9.0 is available · /update`.

When the running app is older than the command (an update in progress, say), every request to it (`/settings`, `/lid`, `workdeck lid`, a chat in tmux) answers `This Workdeck is older than the workdeck command. Restart Workdeck, then try again.`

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

`resume` continues a chat in Workdeck's tmux and attaches this terminal to it, with the project's Default Account, or with `--as NAME` (the chat is linked into that account first, as in the Chats window). When the chat already runs in Workdeck's tmux, it attaches to that session instead of starting the chat again; when Control Room is starting it at that moment, `resume` waits for it, up to 20 seconds, and attaches then. A chat that a session has open anywhere else, also one resumed and not written to since, is refused unless you pass `--force`, which starts it in a tmux session of its own (named `ID-2` when `ID` is taken, see [Running in tmux](#running-in-tmux)). `new` starts a chat in FOLDER, with the Default Account of the project that last ran there, else `main`. `--here` runs `claude` in this terminal instead of tmux, as both do without tmux at the Mac. While Workdeck starts on the Mac, the command says `Starting Workdeck on this Mac…` on stderr, and on a terminal `Starting the chat in Workdeck's tmux…` before the chat starts. In tmux the command returns when you detach or the chat ends; otherwise the exit code is `claude`'s; 1 when a command is refused, 2 for wrong usage.

A window that is not running says `starts with your next message`. Names from your accounts and projects are printed without control characters, so a strange name cannot move the cursor or recolor your terminal.

### workdeck attach

```bash
workdeck attach [--session] ID
```

Attaches this terminal to a chat running in Workdeck's tmux. ID is the chat's ID, which finds the tmux session it runs in whatever that session's name, or the name of a session in Workdeck's tmux. While the chat is live only outside Workdeck's tmux (in Terminal, say), the name is not used: the command says where the chat runs, as Live does, and exits 1. With `--session`, ID is only the exact name of a session in Workdeck's tmux and no chat is looked for; the app's Terminal windows attach this way. Ctrl-\ detaches. Exit 1 when no such chat or session runs there.

### workdeck end

```bash
workdeck end ID [--yes]
```

Ends a chat that runs in Workdeck's tmux, by its ID (`workdeck chats | cat` lists them). Detaching leaves a chat running; this closes its tmux session, with everything in it. The chat stays in the list and `workdeck resume ID` continues it. Without `--yes` it ends nothing: it prints what would be lost and exits 1.

```
End this chat?
It is working. What it is doing stops. Text typed in it and not sent is lost. The chat stays in Chats, and you can continue it.
Run workdeck end ID --yes to end it.
```

On a terminal the chat's title is the second line. In the view the same is **End chat…** in a chat's actions (`→` in `/chats`), with Cancel picked first; if the chat has started to work or to wait since the question, or something else runs in its terminal now, the view asks again.

A chat that has ended already gives exit code 0 and no words. Otherwise it exits 1 and ends nothing:

- `This chat is open in Terminal on this Mac. End it there.`: it runs outside Workdeck's tmux (`another tmux` is one of your own; when Workdeck's tmux does not answer, it says that it cannot tell which one).
- `It is just starting. Try again in a moment.`: Workdeck or another command is opening it, or it started in the last half minute and has not told of itself.
- `Something still runs in the chat's terminal, and Workdeck cannot tell whether it is the chat.`: a pane you split beside it outlived it, or its account has no session hooks. Look there with the `workdeck attach --session` line it prints.
- `The chat is no longer in that terminal.`: it went on elsewhere, or another chat took its place.
- `tmux could not end the chat.` or `tmux did not answer, so it is not known whether the chat runs.`

The command ends the chat itself, without the app.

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

### workdeck macs

```bash
workdeck macs [invite|add|remove NAME]
```

The Macs linked to this one, also over SSH: those that see it, and those seen from here. Their chats show in Control Room and the notch, not in `workdeck`. What a link shows and gives, the states and Macs on different networks are in [Other Macs](control-room.md#other-macs). Each command asks the app, and starts it when it is not running; with no one logged in at the Mac's screen it says so and exits 1.

- `workdeck macs` lists both, under `See this one` and `Seen from here`, by the computer's name, with the [short name](control-room.md#short-names) after it where it differs: `Mac mini · mini`. Piped, one Mac a line: list, name, state, time and, where it differs, the short name, tab-separated.
- `workdeck macs invite` prints an invitation, alone when piped. It works once, for 10 minutes, and whoever has it can connect until then. A new one ends the one before, and the command says so. It needs Remote Login on this Mac.
- `workdeck macs add` asks for an invitation or `user@host`, and for a user name and password only when your SSH keys do not open that Mac. The user name is asked for unless you typed it before the `@`; it is the short one that `whoami` prints there, never suggested, and one that cannot be a user name (with a space, for example) is told before anything is sent. When that Mac refuses, the command says whom it did not let in and the two usual reasons. The invitation or address and the password are not shown as you type, and the password is used once and not saved. The first time, sign in by password only on a network you trust: nothing tells this Mac yet that it is the right one that answers. An invitation has the other Mac's key, so it is safe on any network as long as nobody else gets the line. A Mac behind a jump host is added by its name in `~/.ssh/config`. When it could not be added, the reason is printed and it exits 1. Ctrl-C ends it. It needs a terminal, else it exits 2.
- `workdeck macs remove NAME` takes the computer's name or the short one, says what removing means and asks first, with the Mac's name in the question; a Mac in both lists is asked about twice. A name that fits more than one Mac is refused: remove that one in Settings or `/macs`. When a Mac seen from here is offline, this Mac's key stays there, and the command says so: take it out there too.

`/macs` in the interactive view does the same, short names included, and follows the states while it is open. ⏎ on **+ Invite another Mac…** shows the invitation with the time it has left (`x` cancels it, ⏎ puts it away and leaves it good), ⏎ on **+ Add a Mac…** lists the Macs on this network and the hosts of your SSH configuration, with a row for an invitation or `user@host`, and ⏎ on a Mac offers **Try Now** (one seen from here that is not connected) and **Remove…**. A Mac is renamed in the Settings window or in Control Room's list.

`workdeck remote` is not for typing: `sshd` runs it on a Mac that others see. It takes a link, a new Mac's key or the terminal of a chat in Workdeck's tmux, and nothing else.

### workdeck update

```bash
workdeck update
```

Installs the newest Workdeck with the installer bundled in the app, also over SSH: `Checking for updates…`, then `Workdeck 1.8.0 is up to date.` or `Updating Workdeck 1.8.0 → 1.9.0…` and the installer's lines. Workdeck restarts on the new version; chats in Workdeck's tmux keep running, and Closed-Lid Mode stays as it is. It asks nothing. Only the copy in `/Applications` updates. Exit 0 when it installed or is up to date, 1 when it failed or the release does not fit this Mac. See [Updates](#updates).

## Where the data comes from

| Data | Where | The command |
|---|---|---|
| Accounts | the app's settings (its defaults domain `com.appcreators.workdeck`) and `~/.claude-<name>` | reads |
| Chats | each account's `projects/` transcripts | reads; never changes or deletes a transcript, also when it ends a chat |
| Live sessions | `~/Library/Application Support/Workdeck/sessions` and `sessions-codex` (written by the session hooks) | reads; never deletes or trims files, that stays the app's job |
| Claude Code limits | `claude-usage.json` and `claude-usage-<name>.json` (written by the status line) | reads |
| Codex limits | the tails of `~/.codex/sessions` files | reads; never `~/.codex/auth.json` |

The command sends nothing anywhere itself (links to other Macs are the app's), and chat titles are never written to a file or a log.

## Troubleshooting

- **`workdeck: command not found`:** the link is missing or `~/.local/bin` is not on your `PATH`. See [Install and PATH](#install-and-path).
- **`workdeck limits` says `no data yet`:** the status line has not reported for that account. Connect Claude Code in Workdeck's Settings and send a message in it; Codex needs one turn.
- **`workdeck sessions` shows nothing while Claude Code runs:** connect **Session hooks** in Settings → Claude Code · Sessions, then start the session again.
- **`Couldn't start the chat in Workdeck's tmux.`:** Workdeck's tmux needs tmux 3.2 or later (it uses `-N` and `extended-keys`). `tmux -V` shows the version; `brew upgrade tmux` updates it.
- **`workdeck update` says `This workdeck belongs to …`:** you ran a copy outside `/Applications`; use the one there, or build this copy again.
- **`workdeck macs` shows a Mac as offline, or adding one fails:** see [Other Macs](install.md#other-macs) under Troubleshooting.
- **No titles in `workdeck chats`:** the output is not a terminal. Over SSH, open a shell with `ssh host` and run the command in it; a command passed to `ssh` directly gets no terminal.
