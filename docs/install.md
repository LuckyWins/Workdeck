# Install and Get Started

[Install](#install) · [Updates](#updates) · [Setup](#setup) · [A Quick Tour](#a-quick-tour) · [Things to Try](#things-to-try) · [Try It Without Claude Code](#try-it-without-claude-code) · [Privacy](#privacy) · [Troubleshooting](#troubleshooting) · [Uninstalling](#uninstalling) · [Building from Source](#building-from-source)

## Install

Paste in Terminal:

```bash
curl -fsSL https://luckywins.github.io/Workdeck/install.sh | bash
```

It downloads the latest version into Applications, checks it is signed by Workdeck's team and opens it, with no "could not verify" prompt. macOS 26 or later. More on [the Workdeck page](https://luckywins.github.io/Workdeck/).

The first time you turn on Closed-Lid Mode, macOS asks you to approve Workdeck's helper: click **Open System Settings…** in the popover and allow Workdeck in **General → Login Items & Extensions**. See [Closed-Lid Mode](closed-lid-mode.md#first-run).

The installer also links the `workdeck` command into `~/.local/bin` (see [The workdeck Command](cli.md)). If `~/.local/bin` is not on your `PATH`, it prints the line to add to `~/.zshrc`; tmux keeps chats running when SSH drops, and it says so when it is missing.

## Updates

With automatic checks on (Workdeck asks once, on its second launch), it looks for a new version on GitHub once a day: the notch says so once, the popover shows a row above Quit, and **Install** opens the standard update window, which installs it in place and relaunches. Settings → About → **Release notes** lists every version and what changed (from `CHANGELOG.md`).

### From the terminal

`workdeck update` (or `/update` in the `workdeck` view) installs the newest version from the terminal, also over SSH: it runs the same installer as the command above, bundled in the app, and says `Workdeck x is up to date.` when there is nothing newer. Chats in Workdeck's tmux keep running, and Closed-Lid Mode stays as it is. Only the copy in `/Applications` updates. The installer's `--check` option (`bash install.sh --check`) only reads the update feed and prints the newest version and build. See [The workdeck Command](cli.md#settings-accounts-and-updates).

## Setup

1. **Connect Claude Code.** Turn on Claude Code in the popover, or click **Connect…** in Settings. Workdeck shows the change to `~/.claude/settings.json` as a diff; after you confirm, it adds its status line command (limits) and saves a backup. A status line you already had keeps running after Workdeck's.
2. **Connect the session hooks** in Settings → Claude Code · Sessions to see sessions and agents. Again a diff first, then a backup; **Disconnect…** removes only Workdeck's entries. For [Control Room](control-room.md#set-up-control-room), **Set up Control Room** shows what else is missing, tmux for its terminals included, and does it with you: it comes up the first time Control Room opens, and later from Settings → General → Control Room → **Set Up…**.
3. **Optional:** only working in the Claude Code VS Code extension, whose panel does not run the status line? Turn on **Fetch usage from Anthropic (unofficial)**: it calls an undocumented endpoint with Claude Code's login token. Read the [risks](claude-code.md#limits) first.
4. **Optional:** add a second account in Settings → Claude Code · Instances.
5. **Optional:** turn on **Codex** in the popover to see its limits (it needs Codex signed in with ChatGPT), and connect its session hooks in Settings → Codex.
6. **Quick notes** need nothing set up: tap the right Option key and save a note; the first save asks for access to Reminders. See [Quick Notes](quick-notes.md).
7. **Optional:** link your other Macs, to see their live chats in Control Room and the notch and to open them in a terminal here. On the Mac to add, install Workdeck too (1.5.1 or later) and turn on Remote Login (System Settings → General → Sharing) with your user among those it allows; **Set Up…** in Settings → General there shows what is missing. Then use **Add a Mac…** in Settings → Macs here. Ask your company before you link a work Mac. See [Other Macs](control-room.md#other-macs).

Claude Code reports plan usage only for Pro and Max subscriptions. Details: [Claude Code](claude-code.md).

## A Quick Tour

<table>
  <tr>
    <td align="center" width="45%"><picture><source media="(prefers-color-scheme: dark)" srcset="media/screenshots/popover-dark.png"><img src="media/screenshots/popover-light.png" width="238" alt="The menu bar popover"></picture></td>
    <td><b>1. Turn on what you need</b><br>Click the Workdeck icon in the menu bar. Each tool is one row: Closed-Lid Mode keeps the Mac awake with the lid closed, Claude Code and Codex show your limits and sessions. Connect them once in Settings.</td>
  </tr>
  <tr>
    <td align="center" width="45%"><img src="media/screenshots/notch-compact.png" width="360" alt="The compact notch: the limit ring and session counters"></td>
    <td><b>2. While you work</b><br>While a session is open the notch shows the limit closest to running out and how many sessions are working. It stays out of the way until something changes, and by default is empty when no session is open (Settings → Notch → Show).</td>
  </tr>
  <tr>
    <td align="center" width="45%"><img src="media/screenshots/notch-hover-animated.png" width="184" alt="The notch opening under the pointer: limits and live sessions"></td>
    <td><b>3. Hover to see everything</b><br>Rest the pointer on the notch: every account's 5-hour and weekly limits with reset times and a forecast, and every session with its agents, last steps and changed lines.</td>
  </tr>
  <tr>
    <td align="center" width="45%"><img src="media/screenshots/notch-alert-animated.png" width="360" alt="The notch opening by itself with a limit alert"></td>
    <td><b>4. When something needs you</b><br>A limit at 80 % or 95 %, a session waiting for a permission, a long session that finished: the notch opens with the alert. Click it to jump to the right window.</td>
  </tr>
  <tr>
    <td align="center" width="45%"><picture><source media="(prefers-color-scheme: dark)" srcset="media/screenshots/chats-dark.png"><img src="media/screenshots/chats-light.png" width="232" alt="The Chats window with two accounts"></picture></td>
    <td><b>5. Out of limit? Carry on with another account</b><br>Run a second Claude Code account side by side. In Chats, open any chat on the other account and continue where you stopped.</td>
  </tr>
  <tr>
    <td align="center" width="45%"><img src="media/screenshots/notch-recap.png" width="224" alt="Last week's recap in the notch"></td>
    <td><b>6. Your week, on Monday</b><br>On the first unlock of a week the notch shows last week: coding time by project, sessions, files, lines and limit hits.</td>
  </tr>
  <tr>
    <td align="center" width="45%"><picture><source media="(prefers-color-scheme: dark)" srcset="media/screenshots/statistics-dark.png"><img src="media/screenshots/statistics-light.png" width="141" alt="The Statistics window with the activity grid"></picture></td>
    <td><b>7. And everything before</b><br>Statistics keeps half a year: any week in detail, an activity grid of days and your streak, for Claude Code and Codex.</td>
  </tr>
  <tr>
    <td align="center" width="45%"><img src="media/screenshots/notes-capture-animated.png" width="314" alt="The right Option key tapped under the notch, the quick notes panel growing out of it, a note typed with a date and a project, then saved"></td>
    <td><b>8. Jot it down</b><br>Tap the right Option key, type, press Return: the note is a reminder in Apple Reminders, on your iPhone too. <code>#</code> and Tab pick the project, "tomorrow at 4pm" sets the reminder, ⌘↩ gives the note to Claude Code or Codex in the project's folder.</td>
  </tr>
</table>

## Things to Try

| Do this | Workdeck does that |
|---|---|
| Hover the notch | opens with both limit windows and every session, on the tab you last clicked |
| Click a session in the notch | brings forward its editor window or terminal tab |
| Click a limit alert | opens Chats on that account, to go on with another one |
| Turn on **Notify when a session finishes** in Settings → Notch and start a long task | tells you when it is done, with how long it worked |
| Click the chart button in the popover's header | shows this week's coding time by day and project |
| Tap the right Option key, type a note and press Return | saves it to Apple Reminders; `#wo` and Tab put it in a project |
| Press ⌘D on a note in the panel, then ⌘Z | ticks it, then takes the tick back before it is written |
| Turn on Closed-Lid Mode and close the lid | keeps the build running |
| Settings → General → **Try Demo** | plays the one-minute tour |

## Try It Without Claude Code

Open Settings from the gear in the popover and click **Try Demo** under General. For one minute the notch plays a scripted session: two accounts' limits, a session with a step ticker and an agent, a second session that needs you, a limit alert, a finished session, a Codex session working in parallel, a quick note typed into the panel and a weekly recap whose **Details…** open the Statistics window with 26 made-up weeks. Nothing is written to disk, and your real sessions are still tracked while it plays.

## Privacy

- No account, no analytics, no telemetry. The only network calls are the opt-in usage endpoint, to Anthropic, the daily update check, to GitHub, and, once you add a Mac, SSH connections to the Macs you added.
- **Other Macs:** nothing connects to another Mac before you add one, and Workdeck looks around your network only while you add one. A link goes straight between the two Macs, over SSH only. Over it go each Mac's name, user name, model, chip, addresses and Workdeck version, and the seen Mac's SSH host keys. While a Mac is linked, its live chats' titles, project and account names, states, the short lines that say what an agent does, and tmux session names go to the Mac that sees it all the time, for its list and notch; a chat's screen, and what you type into it, only while a pane there shows it. Never sent: transcripts, files, folders' paths, plan limits or login tokens; prompts, replies and questions only as part of a screen you opened. The Mac that sees them keeps titles and screens in memory only, never stored or logged; of a pane it saves the Mac's ID and the session's name. The password you sign in with goes to `ssh` and nowhere else: never into an argument, an environment variable, a file or the log. An invitation is good for one use and 10 minutes, and Copy marks it as a secret for clipboard managers. This Mac's key (without a passphrase, for your user only, left out of backups) and the names, users, addresses and host keys of the Macs you added are in `~/Library/Application Support/Workdeck/Macs`. On a Mac that others see, Workdeck changes only its own marked lines in `~/.ssh/authorized_keys`; while Settings, Set up Control Room or an invitation needs it, it asks that Mac's own SSH server for its keys, without leaving the Mac. Workdeck only reads `~/.ssh/config` and `~/.ssh/known_hosts`. The log and Copy Diagnostics have states, versions and counts, no Mac's name, user or address. [What a key gives](control-room.md#what-a-key-gives).
- Prompts, answers, file contents and chat titles are never stored or logged; tool calls keep only the tool name, a short description or target with secret-looking values masked, and line counts.
- Control Room reads what an agent said, what you asked and the input of a call a chat waits on (a question or a command) and your answers to its questions from its transcript (Claude Code) or session file (Codex) to draw its window, for display only, in memory while the window is open; the hooks still never store prompts. Event files of ended sessions are kept for 7 days. Its terminal panes show a chat's screen and scrollback in memory only, never stored or logged; a pane's tmux client carries only the session name, the layout, the panes' sizes and your own grids, the session names of the panes' chats and whether the chat panel is hidden and its width are saved, never titles, and a pane never answers a program's request to read your clipboard. While the window is open, Control Room also looks at the last lines on the screen of a Claude Code chat in Workdeck's tmux that works but has been silent for 30 seconds while its account has used 90 % or more of a plan limit, at most every 30 seconds and only for Claude Code's message that the usage limit is reached or the row "Wait here, then continue automatically…" of its limit menu; nothing of those lines is kept, stored or logged. Continuing a chat with another account from there links its transcript into that account and copies nothing. A new chat's first message is the agent's own prompt, so it is in the `claude` or `codex` process's arguments, which programs on this Mac can read while it runs; Workdeck never stores or logs it.
- While Control Room can be seen, Workdeck reads the names of your running programs and how much processor time and memory they use, to show [what loads the Mac](control-room.md#the-macs-load); never their arguments or environment. Nothing of it is stored, logged or sent.
- While Control Room can be seen, Workdeck looks once a minute for `claude` processes of yours in a terminal that started before the session hooks, to count them; their arguments only tell a chat from something else, and nothing but each one's process ID and start is kept, in memory. The date you connected the hooks is kept in Workdeck's settings.
- Before Control Room continues a past chat, Workdeck looks at your own `claude` processes that it does not know: the folder each works in, and whether its arguments name the chat. Nothing of it is kept or logged.
- The login token is read from your Keychain only for the opt-in usage call; it is never refreshed, stored or logged.
- The notch names chats by their titles: Claude Code's from the `ai-title` and `custom-title` lines of the session's transcript, Codex's from the `id` and `thread_name` of `~/.codex/session_index.jsonl`, read for display only and never stored, logged or sent anywhere.
- Codex limits come from Codex's own session files and `codex app-server`; Workdeck never reads Codex's login.
- Quick notes live in Reminders and, once cleaned up, in a local archive; their text is never logged or kept anywhere else.
- Every `settings.json` change is shown as a diff before it is written; `settings.json` and `~/.zshrc` are backed up before Workdeck changes them.
- The weekly recap keeps counts, project and file names only, in a local file.
- Closed-Lid Mode's helper runs as root and does one thing: it turns the `SleepDisabled` power setting on or off for Workdeck signed by the same team. See [How It Works](closed-lid-mode.md#how-it-works).

## Troubleshooting

- **Is sleep disabled right now?** `pmset -g | grep SleepDisabled` — no output means sleep works normally. If it ever stays disabled: `sudo pmset -a disablesleep 0`.
- **Helper logs:** `/usr/bin/log stream --predicate 'subsystem == "com.appcreators.workdeck.helper"'`.
- **"Couldn't change the sleep setting" after rebuilding in Xcode:** launchd may still run an older helper build; turn Workdeck off and on again in Login Items & Extensions.
- **Claude Code:** Settings → About → **Copy Diagnostics** copies Workdeck's recent log and current state, without prompts, answers or tool details. It also says whether Workdeck's tmux server runs as its own background job (`yes`), so its chats outlive Workdeck, or not (`no`: they end if Workdeck quits or crashes while in front).
- **Tell the developer:** Settings → About → **Send Feedback…** opens an email in your mail app with the diagnostics attached; nothing is sent until you press Send.

### Other Macs

What each state in the list means: [Other Macs](control-room.md#what-the-states-mean).

- **The Mac is not under "On this network":** turn on Remote Login there (System Settings → General → Sharing). On networks that keep devices apart, as in many offices and hotels, type `user@host` or use an invitation; if that fails too, you need a [VPN or a jump host](control-room.md#macs-on-different-networks).
- **"macOS keeps Workdeck from this network."**, or every Mac at home reads offline: allow Workdeck in System Settings → Privacy & Security → Local Network, on the Mac that looks.
- **"… doesn't answer."** Wake it, and check that both Macs are on the same network or VPN. `ssh user@host` in Terminal shows whether the way there works at all.
- **"Workdeck isn't on …"** Install it there, in `/Applications`.
- **"… did not let “sam” in."** The user name is the short one of your account there, not the one of this Mac: `whoami` in Terminal there prints it. Remote Login must allow that user: System Settings → General → Sharing → Remote Login → ⓘ. Else the password is wrong.
- **"… does not take keys for this user."** Workdeck's key was put in place there and `sshd` did not take it. Its configuration may turn keys off, or look for them in another file than `~/.ssh/authorized_keys`.
- **"This is not the Mac you added: its key is different."** Another Mac has that address now, or `~/.ssh/known_hosts` has an older key of it. If you know why it changed, as after macOS was erased, take the old one out with `ssh-keygen -R <host>` and add the Mac again.
- **A Mac is connected but its chats are missing:** the list says so when the session hooks are off there; connect them on that Mac (Settings → Claude Code · Sessions, Settings → Codex, or **Set Up…** in Settings → General). A chat that started before the hooks shows once it is quit and continued.
- **"1 chat started before the session hooks."** in this Mac's list: quit that `claude` and continue the chat, in [a pane's picker](control-room.md#past-chats) or in Chats.
- **Remote Login says "Not known yet" in Set up Control Room:** Workdeck could not find out; come back to the window to have it look again. It stays so when something other than macOS's Remote Login answers on port 22.
- **A chat of another Mac does not open:** it needs tmux on both Macs, and the chat has to run in Workdeck's tmux there (Settings → Run Terminal chats in tmux).
- **"This invitation has ended."** It was used, its 10 minutes are over, a newer one took its place, or Workdeck was quit there. Make a new one.
- **"removed there" though nobody removed it:** Workdeck here was set up from a backup, which leaves the key out, or its line in `authorized_keys` there was deleted. Remove the Mac here and add it again.

More in [Closed-Lid Mode](closed-lid-mode.md#troubleshooting) and [Claude Code](claude-code.md#troubleshooting).

## Uninstalling

1. Turn off Closed-Lid Mode, disconnect Claude Code in Settings (restores your status line and removes the hooks), remove the Macs under Settings → Macs, in both lists, and quit Workdeck. Turn Remote Login off if you had turned it on for them. If Workdeck is gone already, delete the lines with `workdeck-mac:` from `~/.ssh/authorized_keys`.
2. In **System Settings → General → Login Items & Extensions**, turn off Workdeck.
3. Delete `Workdeck.app`.
4. Delete the `workdeck` command's link, which now points nowhere: `rm ~/.local/bin/workdeck`.
5. Workdeck's tmux, with any chats still in it, runs until you log out. To end it now: `launchctl bootout gui/$UID/com.appcreators.workdeck.tmux`. A server started by an older Workdeck, or as a part of Workdeck when it could not start the job, is not that job: `tmux -L workdeck kill-server` ends it, and with it every chat in it.

## Building from Source

Requires macOS 26 or later and Xcode 27.

```bash
git clone https://github.com/LuckyWins/Workdeck.git
cd Workdeck
make install   # build, quit the installed Workdeck, copy it to /Applications, and launch it
```

Both the `Workdeck` and `WorkdeckHelper` targets are signed with team `J55BY69CVU`; with a different team, also update `teamIdentifier` in `Shared/HelperConstants.swift`. The build is signed with your Apple Development certificate and runs on your own Mac; it is not sandboxed, not notarized and not on the Mac App Store. Releases are cut as described in [Releasing](releasing.md).

```bash
make build     # Release build into ./build
make test      # run the unit tests
make install   # build, quit the installed Workdeck, copy it to /Applications, and launch it
               # with a clean environment, so nothing of your shell reaches the chats in its tmux
               # (stops with an error if Workdeck is running from Xcode — stop it there first)
make clean     # remove ./build
```

Or open `Workdeck.xcodeproj` and run the `Workdeck` scheme. macOS ties the helper approval to the app's location: after the first `make install`, approve Workdeck again in Login Items & Extensions; the copy Xcode runs from DerivedData stays listed there as a separate entry and can be turned off.

```
Workdeck/          Menu bar app (SwiftUI)
  App/             Scenes and top-level views
  Core/            Helper client and installer, settings, demo mode
  Features/        One folder per tool
WorkdeckHelper/    Privileged launchd helper
Shared/            Code compiled into both the app and the helper
LaunchDaemons/     launchd job definition embedded in the app bundle
ClaudeUsage/       Code shared by the app and the status line command
WorkdeckStatusLine/ Claude Code status line command (workdeck-statusline)
ClaudeHooks/       Code shared by the app and the hook command
WorkdeckHook/      Claude Code hook command (workdeck-hook)
AgentCore/         Chats, instances, sessions, limits: shared by the app and the command
CLIKit/            The command's logic, compiled into the app and the command
WorkdeckCLI/       The workdeck command (main.swift only)
WorkdeckTests/     Unit tests (Swift Testing)
specs/             Design specs
plans/             Implementation plans
site/              The landing page and the install script
docs/              Feature details, media and the manual testing checklist
```
