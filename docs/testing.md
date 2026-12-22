# Manual Testing

Root-level behavior cannot be covered by unit tests. Run this checklist after changing the helper, `HelperClient`, or `LidSleepController`.

Check the system setting at any point with:

```bash
pmset -g | grep SleepDisabled
```

`SleepDisabled 1` means sleep is disabled; no output (or `0`) means normal sleep.

## Setup

1. Build and run the `Workdeck` scheme from Xcode.
2. Make sure `pmset -g | grep SleepDisabled` prints nothing.

## Checklist

| # | Scenario | Steps | Expected |
|---|---|---|---|
| 1 | First-run approval | Open the popover, turn on Closed-Lid Mode. | Subtitle reads "Requires a one-time approval"; toggle is disabled; "Open System Settings…" opens Login Items & Extensions. |
| 2 | Approval picked up | Allow Workdeck in System Settings, reopen the popover. | Toggle is enabled; turning it on succeeds; menu bar icon becomes filled; `SleepDisabled 1`. |
| 3 | Lid closed on adapter | With the mode on, run `while true; do date +%T >> ~/lid-test.log; sleep 1; done` in Terminal, close the lid for 2 minutes, open it, check `tail -200 ~/lid-test.log` and `pmset -g log \| grep -E " Sleep \| Wake " \| tail -5`. | Timestamps continue through the closed-lid period (isolated one-second skips are loop drift, not sleep); no `Sleep` entry in that window. |
| 4 | Lid closed on battery | Unplug, repeat scenario 3. | Same as 3; subtitle mentions "Turns off below 20% battery". |
| 5 | Turn off | Turn the toggle off. | Icon becomes outline; `SleepDisabled` gone. |
| 6 | Quit restores sleep, the mode comes back | Turn on, choose Quit Workdeck; launch Workdeck again. | `SleepDisabled` gone after the quit; after the launch the mode is on again and `SleepDisabled 1`. |
| 7 | Crash: a minute to come back | Turn on, then `pkill -9 -x Workdeck`; check `pmset -g \| grep SleepDisabled` at once and after 70 s. | `SleepDisabled 1` for about a minute, then gone; the helper log shows "waiting for a new client" and then "no client after". |
| 8 | Reboot: the mode comes back after login | With Launch at login on, turn the mode on and restart the Mac. | Before login sleep works; after login Workdeck turns the mode on again (`SleepDisabled 1`). |
| 9 | Battery cutoff | On battery, set "Turn off below" just above the current charge in Settings while the mode is on. | Mode turns off; subtitle "Turned off: battery below N%". |
| 10 | Battery refusal | With charge below the threshold on battery, try to turn the mode on. | Toggle stays off; subtitle "Battery is below N%". |
| 11 | Helper restart | Turn on, then `sudo launchctl kickstart -k system/com.appcreators.workdeck.helper`, reopen the popover. | The mode is on again (the helper reset sleep at its start, Workdeck turned it back on); no "Turned off" notice. |
| 12 | Launch at login | Enable "Launch at login" in Settings, log out and back in. | Workdeck icon appears in the menu bar. |
| 13 | Helper stopped | Turn on, then turn Workdeck off in **System Settings → General → Login Items & Extensions**. | `SleepDisabled` gone at once (no restart was announced); the popover shows "Requires a one-time approval" with the switch still on; turning the switch off forgets the mode, and allowing Workdeck again then leaves it off. |
| 13a | Reinstall keeps the Mac awake | With the mode on, the lid closed on battery and a session over SSH, run `make install` (a new build, so the helper is replaced). | The SSH session survives; the helper log shows "announced a restart", "Handed sleep over to the next helper" and "Kept sleep disabled from the previous helper"; after the launch the mode is on. The first install of this version does not keep it yet. |
| 13c | Update without unregister | Install a build with this change and turn the mode on. Quit Workdeck, move it to the Trash and move a newer build of the same team into `/Applications` (as Sparkle does), open it, open the popover. | The helper log shows "Executable replaced on disk; exiting so launchd starts the new one" and then "Restored sleep (helper start)"; no "Restarting the helper…"; the mode is on again within seconds (`SleepDisabled 1`). |
| 13b | Killed and not back | With the mode on, `pkill -x Workdeck` and do not relaunch for 70 s. | `SleepDisabled 1` for about a minute, then gone. |
| 14 | Settings tiles | Open Settings. | Each section header has a colored icon tile: General gray gear, Closed-Lid Mode indigo laptop, Limits orange gauge, Sessions green terminal, Instances blue people, About gray info. |

Thermal cutoff is covered by unit tests only; it cannot be triggered reliably by hand.

## Claude Code Limits Checklist

Watch the snapshot with `cat ~/Library/Application\ Support/Workdeck/claude-usage.json` and the status line config with `grep -A3 statusLine ~/.claude/settings.json`.

| # | Scenario | Steps | Expected |
|---|---|---|---|
| L1 | Connect from popover | Turn on Claude Code in the popover. | Settings opens with "Changes to settings.json" under Status line: the diff adds `statusLine` (with the reformat note if the file was not written by Workdeck before); Connect adds `statusLine` pointing at `…/Contents/Helpers/workdeck-statusline`; backup file exists. |
| L2 | Connect from Settings | Click Disconnect… in Settings, then Disconnect; then click Connect…. | Disconnect… shows the diff removing `statusLine`; after Disconnect, Connect… shows the same block as L1. |
| L3 | Data arrives | Run a Claude Code session (Pro/Max) and send a message. | Claude Code's status line shows `5h N%`; the notch's ring shows the same (the percent only from the first threshold); popover row shows both windows and "updated just now". |
| L4 | Hover | Hover the compact notch, then move away. | Expands with both windows, reset times and age; collapses on exit. |
| L5 | Threshold alert | In Settings, set "First alert at" below the current usage. | The notch expands with "! 5-hour limit at 80%" ("… at 95%" for the second) for about 6 s, its mark a glowing badge that pulses three times (orange, red for the second threshold); when it closes, the compact ring flashes orange once (red for the second threshold); the indicator turns orange. Hovering still expands and collapses correctly. A wash in the alert's color rises from the bottom edge, and a thin bar at the bottom shrinks to nothing as the alert closes (it hides while the pointer is on the notch, and shows the time left when the pointer leaves; a second alert within 6 s starts it again from full). |
| L6 | With sessions | Set Show to "With sessions" with no session open (any usage, even past the first threshold) and the pointer away from the notch; wait a minute after the last session closed. | Notch disappears completely (no empty pill); an alert from L5 shows it: the alert expands with its text, then the compact notch flashes its ring, and it hides again a minute later. |
| L7 | Lid closed | Connect an external display, close the lid, with a session open (or Show set to "Always"). | Usage text appears next to the Workdeck icon; at or above the first threshold the icon becomes a warning triangle, and stays one after the last session closes and the text goes. Opening the lid brings the notch back. |
| L8 | Existing status line | With your own `statusLine` set, connect. | Claude Code shows `5h N% · <your output>`; Disconnect restores your original `statusLine` exactly. |
| L9 | Reset alert | Wait for (or simulate by editing `resets_at` in the snapshot to the past) a window that was above the first threshold. | When "Notify when a limit resets" is on, the notch expands with "5-hour limit reset · back to 0%" for about 6 s (a green glowing badge), then the compact ring flashes green once; nothing when it is off. A wash in the alert's color rises from the bottom edge, and a thin bar at the bottom shrinks to nothing as the alert closes (it hides while the pointer is on the notch). |
| L10 | Moved app | Connect from the Xcode build, then run `make install` and launch from `/Applications`. | `statusLine` command is updated to the `/Applications` path on launch. |
| L11 | Quick pass over the notch | Brush the pointer quickly across the compact notch on the way to the menu bar, several times. | The notch never stays expanded after the pointer has left. |
| L12 | External display as main | With the lid open, make an external display the main display (Displays settings), then change its resolution or sleep/wake. | The compact notch stays on the built-in screen; no black pill appears on the external display. |
| L13 | Sleep/wake with lid closed | Lid closed on an external display (menu bar fallback active), sleep and wake the Mac. | No black pill at the top of the external display; the menu bar text remains. |
| L14 | Keychain access | In Settings, turn on "Fetch usage from Anthropic (unofficial)". | No Keychain prompt appears; Settings shows "Last fetched just now". |
| L15 | VS Code panel only | Disconnect the status line, keep the API toggle on, enable the indicator, work only in the VS Code extension panel. | The notch shows usage within one poll (≤ 5 min, or immediately on opening the popover); values match `/usage` in the panel. |
| L16 | Expired login | Wait for (or force, by signing out of Claude Code) an expired token. | Popover row and Settings show "Login expired — open Claude Code to refresh"; after Claude Code refreshes its login, the next poll shows data again without restarting Workdeck. |
| L17 | Token refresh | Keep the API on through a day of normal use (Claude Code refreshes its login about every 8 hours), including a night with the lid closed in Closed-Lid Mode. | No Keychain prompt at any point; `/usr/bin/log show --last 1d --predicate 'eventMessage CONTAINS "displaying keychain prompt"'` shows nothing for Workdeck. |
| L18 | Paused while locked | API on; lock the screen (Control-Command-Q) for 10+ minutes, then unlock and open Settings. | While locked, "Last fetched" ages past 5 minutes; within seconds of unlocking it shows "just now". |
| L19 | Refresh button | API on; hover the notch and click the refresh icon at the end of the "Updated …" line. Turn the API off and hover again. | A spinner replaces the icon briefly and the line shows "Updated just now"; the notch stays expanded while the pointer is over it; with the API off the icon is gone. |
| L20 | Settings layout | Disconnect the status line and turn the API off. Then turn either on. | Only "Status line" and the API toggle are shown; turning either on reveals Show, the alert pickers, the reset toggle and the forecast toggle. |
| L21 | Forecast | Use Claude Code heavily in a running 5-hour window, then hover the notch. Turn off "Forecast when limits run out". | When the limit would run out before the reset, the row shows "runs out ~HH:mm · resets HH:mm" with the first part orange; with the setting off, the usual "resets in …" text returns. |
| L22 | Waiting for Claude Code | With "Fetch usage from Anthropic" on, quit every Claude Code window and wait until the token expires (`expiresAt`, about eight hours), or check the next morning. Then start Claude Code. | Each account shows `13h ago · waiting for Claude Code` in grey, no orange error and no second line; Settings shows "Waiting for Claude Code to renew its login". Within five minutes of Claude Code starting, the line returns to `updated … ago`. |
| L23 | Reset on claude.ai | With the API on and the weekly window above the first threshold, reset the limits on claude.ai, then click refresh in the notch. Repeat with the API off and a running session. | With the API on, the weekly percent drops within seconds and, with "Notify when a limit resets" on, the reset alert shows. With the API off, the percent drops after a few messages. |

## Claude Code Sessions Checklist

Watch the event files with `ls -la ~/Library/Application\ Support/Workdeck/sessions` and the hooks with `python3 -c "import json,os; print(list(json.load(open(os.path.expanduser('~/.claude/settings.json'))).get('hooks', {})))"`.

| # | Scenario | Steps | Expected |
|---|---|---|---|
| S1 | Connect | Settings → Claude Code · Sessions → Connect…, confirm. | Eight hook events appear in `settings.json`, each with an async `workdeck-hook` entry; `settings.json.workdeck-backup` holds the previous file; other hooks are unchanged. |
| S2 | VS Code panel | Open a Claude Code panel in VS Code and send a message. | The compact notch shows `● 1` (green while working); the expanded notch lists the project as "working", then "idle" with a duration after the answer. |
| S3 | Terminal | Run `claude` in Terminal in another folder and send a message. | A second row appears; the counter shows 2. |
| S4 | Waiting for you | In a session without auto-approval, ask for a command that needs permission. | The row turns orange "waiting for you" and moves to the top; the dot is orange. After approving, it returns to "working". |
| S5 | Agents | Ask a session to use the Explore agent. | An indented row "Explore · <task>" appears under the session while it runs and disappears when it finishes. With three or more agents, at most two rows plus "+N agents". |
| S6 | Click to focus | Click the VS Code session row, then a Terminal session row while another Terminal window is in front. | The VS Code window with that project comes to the front; Terminal shows the session's own tab. |
| S7 | Closing | Close the VS Code panel tab; separately, `kill` a terminal `claude` process. | The closed session disappears at once; the killed one within 10 seconds. Their files are deleted. |
| S9 | Interrupt | Send a long task, press Esc while it works; separately, answer "No" to a permission prompt. Wait about a minute. | The session returns to "idle" within about 10 seconds, in VS Code and in a terminal, with no "finished" alert. |
| S10 | Actions and compacting | Ask a session to read a file and run a command; then run `/compact`. | The row shows `Read <file>` and `Bash <command…>` while each runs; an agent's row shows its own step; during `/compact` the dot turns cyan and the row says "compacting", and afterwards an idle session returns to idle. A command like `mysql -pSECRET` shows `-p…`. |
| S11 | Finished alert | Turn on "Notify when a session finishes", set 1 min; switch to another app; give a session a task longer than a minute. | When it finishes, the notch expands with "✓ <project> finished · worked 1m" for about 6 s (a green glowing badge; a click opens the project), then the session dot flashes green once (it shows for the flash even with no active session). A turn shorter than a minute shows nothing; with the session's app in front, nothing either. A wash in the alert's color rises from the bottom edge, and a thin bar at the bottom shrinks to nothing as the alert closes (it hides while the pointer is on the notch, and shows the time left when the pointer leaves; a second alert within 6 s starts it again from full). |
| S12 | Needs-you alert | Turn on "Notify when a session needs you"; switch to another app; trigger a permission prompt. | The notch expands with "! <project> needs you · permission prompt" for about 6 s, the `!` an orange glowing badge that pulses three times; when it closes, the session dot blinks orange three times. A wash in the alert's color rises from the bottom edge, and a thin bar at the bottom shrinks to nothing as the alert closes (it hides while the pointer is on the notch). |
| S13 | Keep awake | Turn on "Keep Mac awake while Claude works"; while a session works run `pmset -g assertions \| grep Workdeck`. | "Workdeck: Claude Code is working" is listed while it works and gone a moment after it finishes. |
| S14 | Agent cards | Start a background agent and a foreground agent in a session, then hover the notch. | Each agent shows two lines: type · model ("Opus" at once, "Opus 5.5" after its first answer), `bg` on the background one, duration; then its current action and `N steps`. |
| S15 | Stopped background agent | Start two background agents, then ask Claude to stop one of them. | At the end of that turn the stopped agent disappears from the notch; the other stays. |
| S16 | Copy Diagnostics | Use Claude Code for a while, then Settings → About → Copy Diagnostics and paste into a text editor. | Version, connection states, settings, `Workdeck's tmux server runs as its launchd job: yes` (or `no`, `no server`), each session with status and agents (type, model, bg, steps), and log lines such as `vitastir (bd7757df): working → idle` and `Workdeck: finished after 3m, below 10m`. No prompts, actions or descriptions. Live: `/usr/bin/log stream --predicate 'subsystem == "com.appcreators.workdeck"'`. |
| S17 | Agent names and alert clicks | Start a general-purpose agent with a task, and a custom agent; switch away until a session needs you, then click the alert line. | Agents are named by their task; only the custom one shows its type. Clicking the needs-you alert opens that project's window; in a batch each line opens its own. |
| S18 | Blank sessions | In VS Code, with a session already open in a project, open a new Claude Code tab in the same project and do not type anything; then send a prompt in it. | The empty tab does not add a second row with the same project name; it appears once the prompt is sent. After `/clear` in a terminal session, its row disappears until the next prompt. Reopening a VS Code window that revives an old Claude chat tab adds no row until that chat gets a prompt; `claude --resume` in a terminal likewise shows its row with the first prompt. |
| S19 | Event file size | Keep a session busy until its file in `~/Library/Application Support/Workdeck/sessions` passes 1 MB (or relaunch Workdeck with a larger file from an older build). | The file drops to about 500 KB and Diagnostics shows "trimmed its event file from … KB to … KB"; the session keeps its status and agents, and after quitting and reopening Workdeck it shows the same status, agents and actions. |
| S20 | List transitions | Start a session and an agent, then let the agent finish and the session end. | Rows slide and fade in when they appear and fade out when they leave; nothing animates while nothing changes. |
| S21 | Edit counts | Ask a session to edit a file (a few lines), overwrite another with Write, and create a new one; hover the notch while it works and after it stops. | Each edit shows `+N −M` matching Claude Code's "Added N lines, removed M lines" (a new file only `+N`); the session ends with `this turn · 3 files +… −…`, which becomes `last turn` after the Stop and disappears on the next prompt without edits. An agent's edit shows its counts on the agent's second line. |
| S22 | Step ticker | Give a session a task with several tool calls and hover the notch. | Under the session, up to three steps: finished ones faint with `✓`, the current one bright with `▸`; each new step slides in at the bottom while the oldest fades out; the row's right side says `working`; launching an agent adds no ticker line and leaves no step marked `▸` while the agent runs. |
| S23 | Focus | Give two sessions tasks a few seconds apart and hover the notch while both work. | Only the session started last has the ticker; it does not move to the other session on each action, and moves only when that session stops. The other session shows its action and counts in its row. |
| S24 | Diff tabs and secrets | With `personal` added, put `"env": {"ANTHROPIC_API_KEY": "sk-test"}` in `~/.claude/settings.json`, disconnect the hooks, then Connect…. | Tabs `main` and `personal`; each shows its own file; the key's value shows as `"…"`; after Connect the file still holds `sk-test`. |
| S25 | File changed while reviewing | Open Connect… for the hooks, then edit `~/.claude/settings.json` in a text editor and save; click Connect. | Nothing is written; the block shows "settings.json changed since this preview. Review the new changes." with the new diff; Connect then works. |
| S26 | One block at a time | Open Connect… for the status line, then Connect… for the hooks; close Settings with a block open and reopen it. | Opening the second closes the first; reopened Settings shows no block and nothing was written. |
| S27 | Terminal tab | Run `claude` in two Terminal windows (minimize one of them, the one to click) and in a second tab of one window; click each session row. | Each click restores and shows exactly that session's tab. The first click asks once whether Workdeck may control Terminal. |
| S28 | iTerm2 panes | In iTerm2, split a tab into two panes and run `claude` in the right one; click its row; then minimize that window and click again. | iTerm2 comes forward with that tab and the right pane selected; the minimized window is restored. |
| S29 | Automation denied | Deny the Automation prompt (or turn Workdeck off for Terminal in System Settings → Privacy & Security → Automation), then click a Terminal session. | Terminal is activated as before; Diagnostics shows "Terminal tab: AppleScript error -1743". Turning it back on makes the next click show the tab. |
| S30 | Ticker motion | Let a session run several tools in a row with the notch expanded. | A finished step moves up and shrinks a little, its ▸ turns into ✓; the new step slides in from below; the current step's text shimmers, and so does each running agent's current action; the list fades at its top and bottom edges. With Reduce Motion only ▸ → ✓ changes. |
| S31 | Turn cut short by a limit | Let a Claude Code session hit its 5-hour limit in the middle of a turn (or any API error). | The session turns idle at once, without a "finished" alert, instead of staying "working" with its last step. |
| S32 | Chat names in the notch | With Session hooks connected, rename a chat with `/rename`, open two chats in one project and one in another, and hover the notch. Turn on "Notify when a session finishes" and "needs you", let a chat finish and another ask for permission. | Chats sit under a line per project with a count (`— orbit-app ——— 2 —`); each shows its title, `new chat` (dim) when it has none yet, and the renamed chat shows the new title after the agent's next step. The alerts name the chat under their headline (`<title> · 13m`, `<title> · <account>`), and clicking one opens that chat. |
| S8 | Disconnect | Disconnect… in Settings, check the diff, then Disconnect. | The diff removes only Workdeck's hook entries; your own hooks stay; the sessions disappear from the notch. |
| R1 | Recap on Monday | Work with Claude Code for at least 15 minutes during a week; on the following Monday unlock the Mac (or set the clock forward and relaunch Workdeck). | The notch expands, with an indigo wash from below and a bar that shrinks over the minute, showing "last week · <dates>", the coding time in large type with a Monday–Sunday chart by project beside it, files, lines, commands, agents, longest work, top projects with a colored square each, limits, and Details… and Got it; after about a minute it collapses and the right wing shows ◆; hovering shows the recap; Got it removes it until next week. |
| R2 | Quiet week | A week with less than 15 minutes of work. | No recap on Monday. |
| R3 | Alerts during the recap | With "Notify when a session needs you" on and the first threshold set below the current usage, while the recap is expanded trigger a permission prompt (session's app in the background), then let a limit cross the threshold. | "Needs you" shows at once and the recap steps back to ◆; the limit alert waits for the recap's minute to end. |
| R4 | With sessions | Set Show to "With sessions" with no session open, then unlock on Monday. | The recap shows; afterwards the compact notch stays visible with ◆ until Got it. |
| R5 | Statistics from the popover | Click the chart button in the popover's header. | The window opens on this week with "· so far"; days after today are faint, today's label is bold; › and This Week are disabled; the numbers grow while a session works. |
| R6 | Week navigation | In the Statistics window click ‹ several times, then ›, then This Week. | ‹ steps back to the oldest week with data and then disables; › comes back; This Week jumps to the current week. |
| R7 | Day details | Hover a day's bar in the chart, then move the pointer away. | The header shows that day: "Coding time · Tue, Oct 13", its total in large type and "3 projects · 22m above the daily average"; the other bars dim; a tooltip beside the bar lists the day's projects. Away from the chart, the header shows the week again. |
| R8 | Details… | With a recap pending, hover the notch and click Details…. | The recap and ◆ go away; the Statistics window opens on last week. |
| R9 | Hooks off | Disconnect the session hooks and open the Statistics window. | It says "Coding time is counted while session hooks are connected."; Settings… opens Settings. |
| R11 | Two agents | Work with Claude Code and Codex in one week (both hooks connected), then see the recap on Monday (or Try Demo). | Under the sessions: "Claude … · Codex …" after their icons, each agent's own time; longest work has its agent's icon; limits end with "codex" after its icon and its 7d peak, without "5h hit" on a weekly-only plan. |
| R12 | Agent filter | Open Statistics on a week with both agents' work, pick Codex, then All; close and reopen. | Header, chart, projects, Work and Limits show Codex's own work only, an empty week says "No Codex work this week."; a project filter clears on the switch; the window reopens on All. With only one agent ever recorded there is no control. |
| R13 | Activity grid | Open Statistics. | 27 columns above the week, Mon/Wed/Fri/Sun on the left, month names on top; this week's column outlined; days after today faint; `N day streak · N active days` and the legend under it. |
| R14 | Activity hover | Hover a past square, an empty one, a future one, then the legend. | A tooltip with the day, its time and up to three projects; `No coding` for an empty day; nothing for a future day; the legend shows `Under 1h · 1–3h · 3–6h · 6h or more`. |
| R15 | Activity click and outline | Click a column months back, then ‹ and ›, then This Week, then a square of this week. | The week below switches to the clicked column; the outline follows every change; a square of this week returns to This Week. |
| R16 | Activity filter, width, demo | Pick Codex, then All; shrink the window to its minimum; run Try Demo and open Details…. | The grid and the line follow the filter; at the minimum width every column fits without scrolling; the demo grid shows all five shades and a few empty weekdays. |
| R10 | Filter by project | In the Statistics window click a project in Most worked on, then click it again; then click another and use the chip's ×. | The row is highlighted and the others dim; Work shows that project's sessions, files, lines, commands and agents with a chip after its title and no Longest row; a second click or × shows all projects again. |

## Claude Code Instances and Chats Checklist

| # | Scenario | Steps | Expected |
|---|---|---|---|
| C1 | Add an instance | Settings → Claude Code · Instances → Add Instance… → `work` → Add. | `~/.claude-work` exists (`drwx------`), `~/.zshrc` ends with the `claude-work` alias marked `# Workdeck`, `~/.zshrc.workdeck-backup` holds the old file, and Terminal opens `claude` for the new folder. After `/login` and returning to Workdeck, the row says "Signed in as …". |
| C2 | Alias | Open a new Terminal window and run `claude-work`. | Claude Code starts signed in to the second account (`/status`). |
| C3 | Continue a chat | Popover → Chats… → hover a chat of `main` → Terminal → work. | Terminal opens in the project folder with `claude --resume <id>` on the second account and shows the chat's history; the row gets `→ work`. Messages sent there appear in the chat when it is resumed with `claude`. |
| C4 | Live warning | Continue a chat that is open in VS Code. | An alert names VS Code; Cancel does nothing; Continue Anyway continues. |
| C5 | Unlink and remove | Unlink the chat from work (confirm the alert); then Settings → Remove… work. | The link is gone from `~/.claude-work/projects/…` and the original transcript is untouched; the alias line is gone from `~/.zshrc`; `~/.claude-work` stays. |
| C6 | Unusual paths | Continue a chat whose project folder name has spaces or quotes; add an instance while `~/.zshrc` is a symbolic link (dotfiles). | Terminal opens in the right folder; the alias is written into the linked file and the link stays. |
| C7 | Open in VS Code | Follow Settings → Instances → personal → VS Code…; then in Chats use VS Code → personal on a main chat. | The project opens in a window of the `Claude personal` profile; the Claude panel's history lists the chat and `/status` shows the second account; other VS Code windows stay on the main account. |
| C8 | Default account | Chats → hover a project header → `…` → Default Account → personal; click Terminal, then VS Code on one of its chats; then set Ask Each Time. | With personal set, both buttons open on personal at once and their help names it; a chat row's `…` holds only link actions; another project still asks; after Ask Each Time the chooser returns. |
| C9 | New chat in a project | Hover a project header (also with its chip selected) → Terminal → work; then VS Code → work. | Terminal opens in the project folder running `claude` on work without `--resume`; VS Code opens the project in the `Claude work` window; no chat gets linked. With the project folder deleted, both buttons are disabled. |
| C10 | Copy a skill | Settings → Claude Code · Instances → Compare… → Skills. Pick a skill that `main` has and `personal` lacks, click its `+ Add` in the personal column, read the sheet, Confirm. Then run `claude-personal` and ask it to use the skill. | The sheet names the skill, main as the source and personal as the target, and says sessions pick it up the next time they start; nothing is written before Confirm. `~/.claude-personal/skills/<name>/` has the same files, no `.workdeck-…` leftover; the window refreshes with `●` in both columns, and the skill works in a new session of personal. Copying a skill that differs shows the diff and moves personal's old copy to `~/Library/Application Support/Workdeck/Replaced/personal/<date>/skills/<name>/`. |
| C11 | Install a plugin through Browse Plugins | Instances window → Plugins → Browse Plugins…, search a plugin that only `main` has, tick personal, Install, Confirm. | One review for personal; Terminal opens, runs `CLAUDE_CONFIG_DIR=… claude plugin install <plugin>@<marketplace> --scope user` (after `claude plugin marketplace add` if personal did not know it), and prints Claude Code's own output. Back in the window the plugin shows `●` with its version in the personal column, and `claude plugin list` run with `CLAUDE_CONFIG_DIR=$HOME/.claude-personal` lists it. |
| C12 | Copy an MCP server | Instances window → MCP, click `+ Add` for a server that `main` has with an `env` value, Confirm. Then run `CLAUDE_CONFIG_DIR=$HOME/.claude-personal claude mcp list`. | Rows and the review show the server's `env` values as `•••`, never the secret. Terminal runs `claude mcp add-json` for personal and the server is in `claude mcp list` there; `~/.claude-personal/.claude.json` is changed by Claude Code, and the temporary script is gone. The window shows `●` for it in the personal column. |
| C13 | Turn a skill off and on | Instances window → Skills, click personal's `●` of a test skill → Turn Off in personal, read the sheet, Confirm; then Turn On in personal. | The sheet shows the `settings.json` diff adding `"<skill>": "off"` under `skillOverrides`; after Confirm the cell says `off`, `~/.claude-personal/settings.json.workdeck-backup` holds the previous file, and `/skills` in a new `claude-personal` session no longer lists it. Turn On removes the entry (and `skillOverrides` when it is empty) and the skill is back. |
| C14 | Remove a skill | Click the test skill's cell in personal → Remove from personal…, Confirm. | The sheet says the skill moves to Workdeck's Replaced folder; Confirm is red. `~/.claude-personal/skills/<skill>` is gone and is under `~/Library/Application Support/Workdeck/Replaced/personal/<date>/skills/<skill>`. |
| C15 | Disable, enable and uninstall a plugin | Plugins tab: Disable in personal, then Enable in personal, then Uninstall from personal…, Confirm each. | Terminal runs `CLAUDE_CONFIG_DIR=… claude plugin disable|enable <plugin> --scope user` and `… uninstall <plugin> --scope user --keep-data`; the cell follows (`off`, `●`, `+ Install`) and `~/.claude-personal/plugins/data/<id>/` is still there. |
| C16 | Remove an MCP server | MCP tab: a server personal has → Remove from personal…, Confirm; then `CLAUDE_CONFIG_DIR=$HOME/.claude-personal claude mcp list`. | Terminal runs `claude mcp remove <name> --scope user` for personal; the list no longer has it and the cell says `+ Add`. |

## Claude Code Accounts Checklist

| # | Scenario | Steps | Expected |
|---|---|---|---|
| A1 | Existing instance connects | With Limits and Sessions connected and `personal` added before this build, `make install` and launch. | `~/.claude-personal/settings.json` gets `workdeck-statusline --instance personal` and `workdeck-hook --instance personal` entries and a `.workdeck-backup`; the Instances row says `Limits ✓ · Sessions ✓`. |
| A2 | Two limits blocks | Use `claude-personal` until its status line has run, or turn on Fetch usage from Anthropic. | The expanded notch shows `— limits · main —` and `— limits · personal —`; the compact notch shows a purple `P` badge after the ring for the personal account and none for main, following the latest session. |
| A3 | Session tag | Start a session with `claude-personal`. | Its row in the notch has a purple `personal` tag; main sessions have none. |
| A4 | Limit alert | Lower the first threshold below an account's usage. | The notch expands with the alert and the account (`· personal`) for about 6 s, a click opens Chats on that account's latest session; then the compact ring flashes orange once. |
| A5 | Remove | Settings → Remove… personal. | Its entries leave `~/.claude-personal/settings.json` (previous status line restored), `claude-usage-personal.json` is deleted, and its block and tag disappear. |
| A6 | Account without sessions | With two accounts, work in one of them only and hover the notch. | The working account has its full block; the other is one dim line after it (`personal  7d 34% · 5h 12%` and its age, e.g. `13h ago`), without a waiting or refresh line. With no session at all, the compact notch's account has the full block. |
| A7 | Account switch | Sign an extra instance in to another claude.ai account. | Its limits block disappears until that instance runs (or the next poll), then shows the new account's figures; no reset alert; the email in Settings → Instances and the plan in the notch header follow. |
| A8 | Turn an account off | With `main` and `personal`, Settings → Claude Code, switch `personal` off. | Its row stays, dimmed, with `Off`; its limits block leaves the notch and the popover; no alert fires for it; Chats lists no chat that lives only in `personal` and offers only `main` in its filter, Open in and New chat; the Instances window has no `personal` column; Statistics lists it only if the period had a 5-hour hit or a weekly peak above 0 %; a quick note whose list used `personal` hands off to `main`. Switch it on: everything returns at once, with no sign-in or review. |
| A9 | Turn off from the command | `workdeck /settings`, ⏎ on `personal`, Turn off, then Turn on. | The row shows `○ off` then `● on`; the Settings window follows at once; `workdeck chats` and `/limits` leave `personal` out while it is off. |
| A10 | Last account | Turn off every account but one, then try the last one in Settings and in `/settings`. | The switch refuses: `At least one account stays on.` |
| A11 | Chat linked into an account that is on | Link a `personal` chat into `main`, switch `personal` off. | The chat stays in Chats with its `→ main` tag and opens in `main`; a chat only in `personal` is gone. |
| A12 | Command with an account off | With `personal` off, run `workdeck chats --account personal`, `resume ID --as personal` and `new FOLDER --as personal`. | Each prints `personal is turned off. Turn it on in Workdeck's Settings or workdeck /settings.` and exits 1; `resume ID --as main` of a `personal`-only chat still continues it. |

## Demo Mode Checklist

| # | Case | Steps | Expected |
|---|------|-------|----------|
| D1 | Start | Settings → General → Try Demo. | The notch expands for 6 s without a countdown bar, then the script of `specs/2026-10-14-demo-mode-design.md` §2.2 runs; Settings shows the seconds left beside Stop Demo, and the popover header shows `Demo · 54 s` with Stop. |
| D2 | Without a notch | With "Without a notch → Menu bar text" on a Mac without a notch (lid closed), Try Demo, then Stop Demo. | The virtual notch shows during the demo; the menu bar text returns at stop. |
| D3 | A full run | Watch one minute without touching the notch. | needs you (orange, 20 s), the threshold alert (30 s), finished (green, 42 s), the recap (indigo, 50–60 s, its bar runs out at 60 s); then the demo stops, the real notch returns and Settings shows Try Demo again. |
| D4 | Stop | Stop from Settings, then start and stop from the popover; quit during the demo and relaunch. | The real notch comes back at once, no real alert bursts out; after a relaunch the demo is off. |
| D5 | Real work during the demo | Run a Claude Code session while the demo plays, then stop. | The demo shows only its own sessions; after stop the real session is listed, and the Statistics window counts its time. |

## Notch Settings Checklist

| # | Case | Steps | Expected |
|---|------|-------|----------|
| N1 | Settings moved | Open Settings; check the Notch section; change Show, the alert thresholds, the forecast and Keep Mac awake; relaunch Workdeck. | The Notch section sits after Closed-Lid Mode with Show, Without a notch (lid closed only), both alert thresholds, reset alert, forecast, finished and needs-you alerts, haptic feedback and keep-awake; the Claude Code sections no longer have them. Every change shows at once in the notch (and `pmset -g assertions` for keep-awake) and survives the relaunch, as do the values chosen before this version. |
| N2 | Haptics | On a Force Touch trackpad: hover the compact notch until it opens; with a finger resting on the trackpad, let a needs-you alert come up (or run the demo); hover the open alert; turn off Settings → Notch → Haptic feedback and repeat. | A light tap when hover opens the notch, a stronger one when the alert comes up, nothing when hovering the open alert or on collapse; with the switch off, nothing taps. |

## Codex Checklist

| # | Case | Steps | Expected |
|---|------|-------|----------|
| X1 | Limits without a session | Turn on Codex in the popover with no Codex session running. | A `codex` block (plan Pro Lite or yours, weekly bar, `↺×N` after the plan in the header with the words in its tooltip); Settings → Codex shows Installed and the version. |
| X2 | Limits after a turn | Run one Codex turn (CLI or VS Code). | The block's age resets to `updated just now` within a second or two of the turn ending. |
| X3 | Both agents | Work in Claude Code with Codex on. | Blocks start with the Claude and Codex icons; session dots become the agents' icons; the compact notch shows the icon before the ring; a Codex alert starts with the Codex icon and opens nothing on click. |
| X4 | Codex off | Turn Codex off. | The notch looks exactly as before Codex: no marks, no Codex block. |
| X5 | Not installed | On a Mac without Codex (or rename `~/.codex` while Workdeck is quit), turn Codex on. | Row says `Codex not found`, no block, no crash. |
| X6 | Connect hooks | Settings → Codex → Session hooks → Connect…; confirm the diff; start a new Codex session in the CLI and one in VS Code. | `~/.codex/hooks.json` has ten Workdeck entries and a backup exists; both sessions appear with the Codex icon and their steps; clicking one brings its window or tab forward. |
| X7 | Permission, agent, patch | In a Codex session ask for a network command (approve it), an agent that counts files, and an edit of a project file. | "needs you" (with the Codex icon) while the prompt is open, then working; the agent appears under the session with its own step; the edit shows `Edit <file> +N −M` and the turn total. |
| X8 | Full Codex rows | In a new Codex chat ask for an edit of one file, then one patch of two files, then two agents spawned in parallel. | `Edit <file> +N −M`, then `Edit 2 files +N −M`, the turn's total with both files; the agents named after their tasks (`Count swift files`), with their model, no `default`. |
| X9 | Running sessions | Connect the hooks while a Codex session runs. | That session does not appear until it restarts; nothing else changes. |
| X10 | Disconnect | Settings → Codex → Disconnect…; confirm. | Only Workdeck's entries leave `hooks.json`; other hooks stay; Codex sessions disappear from the notch. |
| X11 | Agent icons | Turn on both agents; work in one session of each; let a limit cross the first threshold (or set it lower); open Statistics with both agents' weeks. | Blocks, session rows, alerts, the recap and Statistics show the Claude rays (terracotta) and the Codex circle (mint); a working session's icon pulses, a waiting one stays full, an idle one is dim; the compact notch shows the icon, the ring and a `P` badge for an extra account, and the percent only from the orange ring on (`7d` alone below it for the weekly window); the menu bar text (no notch screen) keeps `✳`/`◎`. |
| X12 | Agent icons outside the notch | Open the popover and Settings in light and dark appearance. | The Claude Code and Codex rows start with the terracotta rays and the mint circle; the Claude Code · Limits, Sessions and Instances headers show the white rays on terracotta, Codex the white circle with its `>_` cut out on mint (darker mint in light appearance); other rows and sections unchanged. |

## Virtual Notch Checklist

| # | Case | Steps | Expected |
|---|------|-------|----------|
| V1 | Monitor only | Close the lid with an external monitor connected and Closed-Lid Mode on. | A black notch sits over the menu bar at the top center of the monitor with the ring (and the percent from the first threshold) and session counters; hovering expands it; alerts expand it with their text, then flash its ring or dot. |
| V2 | Full screen | Put an app into full screen on the monitor, then two apps in Split View; trigger a "needs you" alert (a permission prompt with the session's app in the background), then a limit alert. | The notch disappears in the full-screen and Split View Spaces; each alert still expands it with its text, then it hides again with no flash; leaving full screen brings the compact notch back. |
| V3 | Monitor unplugged and back | Unplug the monitor (lid closed), plug it back. | No notch while there is no display; it returns on the monitor. |
| V4 | Lid opened | Open the lid with the monitor connected. | The notch moves to the MacBook's camera housing; the monitor shows none. |
| V5 | Menu bar text | With a session open (or Show set to "Always"): Settings → Without a notch → Menu bar text; then back to Virtual notch. | The notch disappears and `5h 42%` shows next to the Workdeck icon; switching back restores the virtual notch at once. The picker is hidden while the lid is open. |
| V6 | Auto-hidden menu bar | System Settings → Control Center → Automatically hide and show the menu bar → Always; look at the top center of the monitor; then set it back. | Note whether the compact virtual notch is visible. A known limitation: it may be invisible; Menu bar text is the workaround. |
| V7 | Hover delays | Move the pointer quickly across the notch (on the virtual notch, along the menu bar); rest on its edge and wiggle. | Passing by does not expand it; resting expands it after a moment; a brief slip off the edge does not collapse it. |
| V8 | With sessions | Settings → Show → With sessions. Let a session finish and stay open; then close it, wait a minute, and point at the notch's place. | The notch stays while the idle session is open and about a minute after it closes, then hides; pointing at its place shows it, leaving hides it again. |

## Updates Checklist

| # | Case | Steps | Expected |
|---|------|-------|----------|
| U1 | About before any release | Settings → About, Check for Updates. | Sparkle's window opens (an error until the first release exists, later "up to date"); the row shows `checking…` meanwhile. |
| U2 | Release Notes | About → Release notes → Show…. | The window lists the bundled versions, the installed one tagged `installed`; selecting one shows its groups. |
| U3 | Update found | With a newer release published, wait for the daily check (or Check for Updates). | Scheduled: one notch alert `Workdeck x.y.z available`, blue, no flash, a click opens Release Notes; the popover row above Quit; About shows `· x.y.z available` with Install. |
| U4 | Install | Click Install (popover, About or the window banner). | Sparkle's window with the notes; Install Update downloads, Install and Relaunch restarts the new version. |
| U5 | Skip and Remind Me Later | In Sparkle's window choose Skip This Version; on another version choose Remind Me Later; relaunch. | Skip removes the row; Remind Me Later keeps it, also after the relaunch, without a second alert. |
| U6 | Survives an update | After U4: Closed-Lid Mode, a Claude Code session in every instance, Codex, Statistics. | The helper works without re-approval, sessions and limits update, recap days are there, no Gatekeeper prompt on relaunch. |
| U7 | Send Feedback with Mail | With Apple Mail as the default mail app and an account in it: Settings → About → Send Feedback…. | Mail opens a new email to andreu.puzikov.21@gmail.com, "Workdeck feedback", the version lines, `Workdeck-diagnostics.txt` attached; nothing is sent until Send. |
| U7a | Send Feedback, Mail without an account | Mail is the default but has no account; Send Feedback…. | Mail asks for an account; the line under the button says the address and the diagnostics are on the clipboard, and they are. |
| U8 | Send Feedback with another mail app | Set Outlook (or a browser) as the default mail app; Send Feedback…. | The email opens there without an attachment; Finder shows `Workdeck-diagnostics.txt`; the clipboard holds the report; the line under the button says so. |
| U9 | No mail app, GitHub | With no app for mail links, Send Feedback…; then Open on GitHub ↗. | The address and the report are on the clipboard and the line says so; the repository opens in the browser. |

## Landing Page Checklist

| # | Case | Steps | Expected |
|---|------|-------|----------|
| P1 | Install command | With Workdeck installed and Closed-Lid Mode on, paste the command from the page into Terminal. | The `==>` steps print with the version; Workdeck quits and reopens on its own; no Gatekeeper or Automation prompt; Closed-Lid Mode stays on through the switch; the last lines say the version and what next. |
| P2 | The page | Open luckywins.github.io/Workdeck in light and dark mode, click Copy, follow every link, paste the link in a chat. | The icon and texts show in both modes; Copy puts the exact command on the clipboard and says Copied; Read the script, Release notes and GitHub open the right pages; the chat shows a card with the icon. |

## Command Line Checklist

Needs `make install` and Settings → General → Command Line Tool → **Install**. Turn on Remote Login (System Settings → General → Sharing, only this user) and turn it off afterwards if it was off. Run the commands inside a shell opened with `ssh localhost`: a command passed to `ssh` directly gets no terminal, so titles would not show.

| # | Case | Steps | Expected |
|---|------|-------|----------|
| C1 | Install | Settings → General → Command Line Tool → Install; then `ls -l ~/.local/bin/workdeck` in a new shell. | The row shows the link and Installed; the link points into `/Applications/Workdeck.app/Contents/Helpers/workdeck`; a file of that name that is not Workdeck's is left alone. |
| C2 | Chats | `ssh localhost`, then `workdeck chats`. | The same chats as the Chats window (last 30 days), with titles; `workdeck chats --all` adds older ones; `--account NAME` keeps one account's. |
| C3 | Piped | `workdeck chats \| cat`. | No titles: ID, project, account, age and tags separated by tabs. |
| C4 | Sessions | With a Claude Code session working and one waiting, `workdeck sessions`. | The notch's order and statuses; the session files are untouched afterwards. |
| C5 | Limits | `workdeck limits`. | The same percents and resets as the popover for every account and Codex; an account without a snapshot says `no data yet`. |
| C6 | Nothing created | Before the commands, note the contents of `~/Library/Application Support/Workdeck`; compare after. | No new folder or file from the commands. |
| C7 | Settings over SSH | `workdeck chats --account NAME` with a second account set up in the app. | The account is found, so the app's settings are read in the SSH session. |
| C8 | Odd names and errors | `workdeck chats --account nobody`, `workdeck nonsense`, `workdeck --help`. | Exit codes 1, 2 and 0; a message on stderr for the first two. |
| C9 | Quit | `workdeck`, press Ctrl-C; again, type `/exit` and ⏎; again with `/quit`. | The view is erased each time and the prompt is clean: `stty -a` shows `icanon` and `echo`, the cursor is visible. |
| C10 | Killed or hung up | With the view open, `kill -TERM` its process; again with `kill -HUP` (a dropped SSH connection) and `kill -INT`. | The shell prompt is back, `stty -a` on that terminal shows `icanon` and `echo`, typing works. |
| C11 | Small and resized window | `stty rows 12 cols 50`, then `workdeck`; with it open, change the window to 20 rows, then 10 rows by 40 columns, then back to 24×80. | The frame never wraps a line or leaves stale rows, lists scroll inside it, and it redraws at each new size. |
| C12 | Continue with another account | Home → select a chat → Tab → choose another account. | The chat is linked into that account, `claude --resume <id>` runs there (`CLAUDE_CONFIG_DIR` set), and Home comes back with the list reloaded when `claude` exits. |
| C13 | New chat | `/new` → ⏎ on a project → choose an account. | `claude` starts without arguments in the project folder on that account; when it exits, Home comes back with the list reloaded. |
| C14 | Resume and new commands | `workdeck resume ID --as NAME`; `workdeck resume ID` for a chat a live session has open; `--force`; `--as nobody`; `workdeck new FOLDER --as NAME`; a missing folder; no ID. | Exit codes are `claude`'s, 1 for a refusal (the open-chat message names the chat and says `--force`; the unknown account lists the accounts; a missing folder is named), 2 for no ID. |
| C15 | Logged in over SSH | Remote Login on; from `ssh -t localhost` (or the Mac mini), `workdeck new <a project under ~/Documents> --as main`, then ask Claude Code to read a file of the project. | The detach line shows, then Claude Code is logged in (no `Not logged in`) and reads the file. Note whether macOS asks at the Mac's screen for folder access, and for which app. |
| C16 | Keys inside tmux | In that chat: Shift-Enter, colors and the spinner, then Ctrl-\. | Shift-Enter makes a new line; colors look as in the same terminal outside tmux; Ctrl-\ detaches and the shell or the view comes back. |
| C17 | Attach, also from two places | `workdeck` → Live → ⏎ on the chat; at the same time from Terminal at the Mac. | The chat comes back with its history; both clients show the same screen. |
| C18 | Dropped connection | Close the SSH client while attached; log in again, `workdeck` → Live. | The chat is still running and attaches. |
| C19 | The app started by the command | Quit Workdeck at the Mac; over SSH `workdeck new …`. | Workdeck starts at the Mac and the chat opens; a Closed-Lid Mode that was on is on again after this restart. |
| C20 | Inside the user's own tmux | Run `workdeck` inside a tmux of the user's; continue a chat; Ctrl-\. | Attaching and detaching work; the user's tmux is untouched. |
| C21 | Chat in tmux | Manual, by the user with a real `claude` login (a stub cannot run there: the tmux server has the app's environment). Continue a real chat from the view; Ctrl-\; look at Live; ⏎ on the session. In the chat type `/clear` and send a message, Ctrl-\, then ⏎ on its Live row again; `workdeck attach <the new ID>`. | The chat runs inside Workdeck's tmux session; Ctrl-\ brings Home back with the chat still running; the session shows in Live and ⏎ attaches. After `/clear` (a new session ID, the tmux session keeps the old name) ⏎ on Live and `workdeck attach` with the new ID attach to the same tmux session, and continuing the old chat from Chats starts `<old ID>-2` instead of joining it. Kill the sessions afterwards (`tmux -L workdeck kill-session -t =<name>`), never the server. |
| C22 | tmux missing | On the Mac mini before tmux is installed: `workdeck`, continue a chat, press `i`. | The warning, `i` installing with Homebrew, the Run here question with its SSH lines (`security unlock-keychain`). |
| C23 | `/lid` | `/lid` in the view, then Esc. | The real state, power and heat show; Esc leaves without changing anything (never press ⏎ on it). |
| C24 | `lid` command | `workdeck lid status`; `workdeck lid off` without `--yes`. While Closed-Lid Mode is off and the Mac cannot turn it on (on battery below the threshold set in Settings), `workdeck lid on`. | The state prints; `off` prints the question and `Run workdeck lid off --yes`, exit 1, nothing changed. The refused `lid on` prints the state, exits 1 and says why on stderr (the app's notice, or `Closed-Lid Mode is still off.`); `lid status` afterwards still Off. |
| C25 | tmux on its own for privacy permissions | Manual, by the user. Install this build; end any Workdeck tmux server started before it (`tmux -L workdeck kill-server`, only with the user's consent: it ends their chats in it). Over SSH, start a chat in a project under `~/Documents` and ask Claude Code to read a file of the project. | Claude Code is logged in; reading the file either works or macOS asks at the Mac's screen for tmux (not Workdeck) to access Documents. |

C15–C21 and C25 are the user's manual checks over `ssh localhost` (they need a real `claude` login), C22 needs a Mac without tmux; C23 and C24 are read-only (C24's `lid on` only while the Mac refuses it) and can run in a pseudo-terminal. C9–C14 can run without SSH and without touching real chats: set `HOME` and `WORKDECK_CLI_HOME` to a temporary folder holding fixture transcripts (`.claude/projects/<project>/<id>.jsonl` with a `cwd` and an `ai-title` line, the same for one extra account such as `.claude-personal`) and a `.zshrc` that puts a stub `claude` first on `PATH` (it prints its arguments and `CLAUDE_CONFIG_DIR`). `WORKDECK_CLI_HOME` is a testing aid read only by the command's environment: Foundation ignores `HOME`, so without it the command still reads the real home folder. Drive the view with `/usr/bin/expect` (change the window with `stty rows N columns M < <the pty's slave device>`). Linking writes the app's real `claudeChats.links`: note `defaults read com.appcreators.workdeck claudeChats.links` first and write the same value back afterwards. Session files and snapshots still come from the real `~/Library/Application Support/Workdeck`, read only. Over real SSH the checks run again on the Mac mini with the finished build.

## Settings, Accounts and Updates From the Terminal Checklist

Needs `make install` and the command linked. Remote Login on for the SSH cases (turn it off afterwards if it was off); a temporary `authorized_keys` entry only with the user's consent, removed afterwards. Run the commands in a shell opened with `ssh localhost`.

| # | Case | Steps | Expected |
|---|------|-------|----------|
| G1 | Switches | With Settings open at the Mac, `workdeck`, `/settings`: flip Launch at login, Run Terminal chats in tmux, Fetch usage (after its terms) and the battery floor. | Each change shows in the open Settings window; a refused Launch at login says why under the row; the tmux switch is dimmed without tmux. |
| G2 | Connect with the diff | `/settings` → Status line (and Session hooks) → ⏎. Then again, editing that `settings.json` between the diff and the confirmation. | The diff equals the window's; confirming writes it with a backup. After the edit nothing is written and the new diff shows with `changed since this preview…`. Disconnect shows the removal diff. |
| G3 | Add an account over SSH | `/settings` → Add account… → a new name; sign in through tmux. | The name box checks as the window does; `~/.claude-<name>` and the `claude-<name>` alias exist; `claude` runs in Workdeck's tmux, logs in and saves the Keychain item; back in `/settings` the email shows. |
| G4 | SSH without tmux | On a Mac without tmux, or with Homebrew's tmux moved aside in both places it can be (`mv /opt/homebrew/bin/tmux /opt/homebrew/bin/tmux.off` and, if it exists, `mv /usr/local/bin/tmux /usr/local/bin/tmux.off`), both moved back afterwards: a `PATH` without tmux hides nothing, since Workdeck looks in Homebrew's folders first. Over SSH: Add an account, and Sign In for a signed-out one. | Add adds the account, then says `Signing in over SSH needs tmux on this Mac: brew install tmux`; `claude` is not started. |
| G5 | Remove | `/settings` → an extra account → Remove…. | The question has the window's text; the alias is gone from `~/.zshrc`, the account from Workdeck, the folder stays. |
| G6 | Default Account | `/chats` → → on a project header → Default account… → another account. | The header shows `default:`; the Chats window shows it at once; None clears it. |
| G7 | `workdeck update` over SSH | Install an older build in `/Applications`, then over SSH with a chat running in Workdeck's tmux and Closed-Lid Mode on: `workdeck update`. | `Checking for updates…`, `Updating Workdeck x → y…`, the script's lines; Workdeck restarts on the new build; the chat and Closed-Lid Mode survive; run again says up to date. |
| G8 | App older than the command | Run an older Workdeck app with this command (`/settings`, `/lid`, `workdeck lid status`). | `This Workdeck is older than the workdeck command. Restart Workdeck, then try again.` |

### App and Workdeck's tmux

By the user at the Mac after `make install`, with a real `claude` login and tmux installed.

That Workdeck's tmux server runs as a launchd job of its own is also checked in `make test` by `TmuxServerJobTests` (skipped without tmux): a real job with its own label and socket (`com.appcreators.workdeck.tmux-test-<random>`, `workdeck-test-<random>`, its file in a temporary folder), whose server's PID is the one `launchctl print` gives, whose parent is launchd and whose coalition is not the test host's, as is a chat's process in a session made there; whose job file is gone once launchd has it; and whose server's environment has none of the variables an agent's shell passed the starter. It boots out only that job, whatever the outcome. The test bootstraps its job itself: the separate instance of Workdeck that bootstraps the app's job (`TmuxJobInstance`, so launchd does not count the job as Workdeck's, whose jobs loginwindow removes when Workdeck quits or crashes in front) reads only Workdeck's own job file and label, which no test touches; `TmuxJobInstanceTests` checks what it accepts, and T8 checks the app itself.

| # | Check | Steps | Expected |
|---|---|---|---|
| T1 | Setting on, continue a chat | Turn on Run Terminal chats in tmux (Settings → Claude Code · Sessions); continue a chat from the Chats window; close the Terminal window. | Terminal opens attached to a tmux chat; after closing, the chat keeps running and the notch and Live show it. |
| T2 | Attach from the notch | Click that session in the notch; with that window open, click again (Terminal and, if installed, iTerm2). | A new Terminal window attaches; the second click brings that tab forward. |
| T3 | Chats window | Open Chats… while the chat runs in tmux. | The chat shows `● tmux` and Attach instead of Terminal. |
| T4 | Another account | Continue that chat with another account (Continue with Another Account… in its `…` menu). | The chooser lists every account but the chat's owner; choosing one shows the alert with Attach to It, Continue Anyway and Cancel. |
| T5 | Quick note hand-off | A quick note to Claude Code with ⌘↩. | The agent runs in Workdeck's tmux inside a Terminal window. |
| T6 | Two places | Attach to the same chat over `ssh localhost` and in Terminal at once. | Both attach to the one chat. |
| T7 | Continue a chat open elsewhere | With the setting on, a chat open outside tmux (in Terminal or VS Code): Terminal, then Continue Anyway in the Chats window. | A Terminal window attaches to the new tmux session; it does not refuse with the chat's Live note. |
| T8 | Chats outlive Workdeck | A Workdeck tmux started by an older build is ended first (`tmux -L workdeck kill-server`, only with the user's consent: it ends its chats). Start two chats in Workdeck's tmux, one in a Control Room pane; with Control Room in front (type in the pane), quit Workdeck with ⌘Q and start it again. Then, with Control Room in front again, end it from a terminal that is not in Workdeck's tmux with `pkill -x Workdeck`, start it, and once more with `pkill -9 -x Workdeck` (a crash). After each: `launchctl print gui/$UID/com.appcreators.workdeck.tmux` and `tmux -L workdeck ls`. | Both chats keep running every time, and Control Room shows them again when Workdeck starts. `launchctl print` shows the job `state = running` with the server's `pid` (the same as `tmux -L workdeck display -p '#{pid}'`), whose parent is launchd (`ps -o ppid= -p <pid>` is 1). `~/Library/LaunchAgents` has no Workdeck file. Workdeck's log (`log show --last 1h --predicate 'subsystem == "com.appcreators.workdeck"'`) says `tmux server: started as the launchd job com.appcreators.workdeck.tmux`, never `bootstrapped by Workdeck itself`; at each quit, launchd's log (`log show --last 5m --predicate 'process == "launchd" AND eventMessage CONTAINS "attributed services"'`) lists no `com.appcreators.workdeck.tmux` under Workdeck's coalition, and loginwindow never logs `removing job` for it. |
| T9 | A chat's environment | Run `make install` from a terminal where a coding agent runs (so its shell has `CLAUDECODE`, `GIT_EDITOR` and the like), with Workdeck's tmux ended first (`tmux -L workdeck kill-server` or the job's bootout, only with the user's consent: it ends its chats). Start a chat in Workdeck's tmux and in it run `env | grep -E '^(CLAUDE|AI_AGENT|GIT_EDITOR|MAKE|MFLAGS|TERM_SESSION_ID|COREPACK)'`, then `command -v claude`; Settings → About → Copy Diagnostics. | Nothing of the agent's shell is listed; `claude` is found; `PATH` is your login shell's; the diagnostics say `Workdeck's tmux server runs as its launchd job: yes`. |

## Control Room Checklist

| # | Case | Steps | Expected |
|---|------|-------|----------|
| CR1 | Open from the popover | Click the Control Room icon in the popover's header. | The window opens in front of other apps on the first open; Workdeck shows in the Dock and ⌘Tab. |
| CR2 | Reopen while running | With Workdeck running and the window closed, open Workdeck from Spotlight (then Launchpad, Finder, the Dock). | The window opens each time. |
| CR3 | Dock presence | Close the window. | Workdeck leaves the Dock and ⌘Tab; the menu bar item stays. |
| CR4 | Launch from Spotlight | Quit Workdeck, start it from Spotlight, then run `/usr/bin/log show --predicate 'subsystem == "com.appcreators.workdeck" && category == "app"' --last 10m`. | `launch kind: unknown` is logged and the window opens (record the logged kind if it differs). |
| CR5 | Launch kind at login | Turn on Launch at login, log out and in, run the same `log show`. | `launch kind: login` and no window opens (if it logs `unknown`, record that and whether the window opened). |
| CR6 | Three chats, two repositories | Start a Claude Code chat in Workdeck's tmux, one in VS Code and one Codex chat, the Codex one in the second repository. | Each shows as a row with a stripe, avatar and ring, its project and the time since its last activity, grouped under repository headers with a colored tile and a count; Everyone has a `#` tile and a red badge when a chat waits; a waiting chat's line is orange, others show a gray preview; repositories and chats in order of their latest activity. |
| CR7 | A turn's words | Let a chat finish a turn. | Its words appear under the turn's steps row in the feed, tagged `finished in …`, and as the row's last words. |
| CR8 | Permission prompt | Ask a chat for a command that needs approval. | The row's ring shows needs you (the row keeps its place by latest activity); the feed shows a message tagged `needs you` (later `answered`) with the question in a compact bubble and its options as numbered capsules, a description in a bubble above the capsule as soon as you point at it and `Choose any` while it waits when several can be picked (AskUserQuestion); answered, the chosen options turn orange with a check and typed text follows in orange, or the command (Bash), with no step row repeating it, and it stays at the bottom when its words arrive after. |
| CR9 | Expanded steps | Expand a steps row while the agent works. | It stays open as new steps arrive. |
| CR10 | Scrolling | Scroll up in a long feed while the agent works, then come back to the bottom. | Scrolling up stops following; returning to the bottom resumes it. |
| CR11 | Open | Open each of the three chats by hovering its row, from the feed's header and by double-clicking the row. | The right terminal tab or VS Code window comes forward each time. |
| CR12 | Earlier days | Scroll to the top of a feed with earlier days. | One earlier day loads each time you reach the top (scroll down a little and back up for the next), without the view jumping. |
| CR13 | Window frame | Move and resize the window, close it, open it again. | It returns to the same frame (the frame comes from the window scene's restoration: record what happens). |
| CR14 | Codex session-ID and call-ID probe | In a Codex chat, compare the hook's `session_id` in `sessions-codex/` with the UUID in its `~/.codex/sessions/…/rollout-*.jsonl` name. Then ask it for a command that needs approval and, while it waits, compare the `toolUseID` of its last `PreToolUse` in `sessions-codex/` (the hook's `tool_use_id`) with the `call_id` of the newest `function_call` or `custom_tool_call` in the rollout (spec §12.4). | The session IDs match, and the Codex chats show their words; the call IDs match, and the Codex "needs you" card shows the command under its request (record both IDs if either pair differs, and whether the card shows only the summary). |
| CR15 | Next day | After a restart the next day, open Control Room. | Yesterday's chats are in Ended with their words; chats older than 7 days are gone. |
| CR16 | Prompt in You | Send a prompt, a slash command and a pasted image to a chat, then another prompt while the agent works. | The "You" bubble shows the text, `/name args` and `[image]`; a long prompt is cut after six lines with Show more; the prompt sent while the agent works shows its text too. |
| CR17 | Selection with a non-blue accent | Set a non-blue accent in System Settings, pick a waiting chat. Then click another row, double-click a live chat, press Return and turn on VoiceOver. | A gray highlight, while the ring and marks keep their colors; ↑↓ move the pick, a click picks a row, a double-click on a live chat and Return open its terminal, and VoiceOver announces the picked row as selected. |
| CR18 | Motion | With Reduce Motion off, send a prompt, let the chat work, ask for a command that needs approval and answer it; scroll up while new messages arrive and click `↓ N new`. Then turn Reduce Motion on and repeat. | Off: new messages rise in, the working line and dots bubble show, a live step pulses and its counts roll, the ring's arc turns while the chat works and the orange ring breathes while it waits (an idle ring stays still), the needs-you message glows, the chat's row moves to its new place in the list, and the tag cross-fades to `answered` when answered; the blue capsule counts the messages that came (words, needs you, You; not event rows), keeps its count when an earlier day loads at the top, and on click shows the first new message (the bottom when they fit) at once; opening a chat with history animates nothing. On: nothing moves. |
| CR19 | Pane picker | In an empty pane click "Show a chat…"; search, move with ↑↓, press Return, then Esc on another open picker; try a chat placed in another pane and "Leave pane N empty". | The picker opens under the pane's header with the window dimmed, the search field has the keyboard, ↑↓ move, Return places, Esc closes; sections show; a chat in another pane swaps; "Leave pane N empty" empties the pane. |
| CR20 | Drag from the list | Drag a chat from the list onto an empty pane, then onto an occupied one; drag a chat that is not in Workdeck's tmux. | The empty pane shows it; the occupied pane swaps; a chat outside Workdeck's tmux cannot go in. |
| CR21 | Typing in a pane | Click a pane and type letters, Return, Esc, arrows, Tab and Control keys; run something with colors; resize the window; ⌘C and ⌘V, and a right click for Copy and Paste. | The click gives the pane the keyboard (blue border); every key works; colors show; resizing refits the terminal; copy and paste work. |
| CR22 | Keys on a Russian layout too | On a Russian layout press ⌥1–4 (⌥1–6 in 3×2), ⌥Z, ⌥N and ⌘0; then ⌥X in a pane. | ⌥1–4 give a pane the keyboard, ⌥Z zooms, ⌥N goes to the next pane that needs you (and opens the picker when only an off-screen chat does), ⌘0 toggles the list; ⌥X still reaches the agent. |
| CR23 | List and the keyboard | Click a list row, then use ↑↓; then press Return on a chat in Workdeck's tmux. | A click and ↑↓ change only the feed and never give a pane the keyboard; Return opens the chat like Open: it goes into the grid and its pane takes the keyboard. |
| CR24 | History and selection | Scroll the wheel over a pane with history; ⌥-drag across text and press ⌘C. | The wheel scrolls the chat's history; the ⌥-drag selects in the pane and ⌘C copies it. |
| CR25 | `/clear` and a killed session | Run `/clear` in a pane; then kill its tmux session. | `/clear`: no dimming, no "ended"; the killed session leaves the last screen, not a blank pane. |
| CR26 | Layouts and rail | Switch 2×2, 1 + 2 and 3×2; narrow the window below about 1130 pt, then widen it. | Each layout shows; the list goes to its rail below about 1130 pt and comes back when widened. |
| CR27 | Restart | Arrange chats in panes, quit and start Workdeck. | The layout and the pinned panes' chats are kept; automatic panes fill again. |
| CR28 | Same chat in a Terminal tab | Open a chat that is in a pane also in a Terminal tab. | tmux's `window-size latest`: the other shows cut until typed in. |
| CR29 | Open, notch and new chats | With the window open use Open, click the chat in the notch and start a new chat in Workdeck's tmux (Chats window, a quick note's ⌘↩); then with the window closed. | Open: each goes into the grid; closed: they open in Terminal as before. |
| CR30 | Closing the window | Arrange chats in panes, close the window and run `tmux -L workdeck list-clients`; then `tmux -L workdeck list-sessions`; open the window again. | No pane's client is listed and the chats' sessions still run; on reopening, the panes attach again. |
| CR31 | The grid fills on opening | Run several chats in Workdeck's tmux, one of them waiting for you; open the window with nothing pinned; then close and reopen it. | The panes fill on their own, the waiting chat first, in the list's order; extra chats wait in the list; after reopening the automatic panes start empty and fill again. |
| CR32 | A chat that needs you | With every pane busy, make another chat come to wait for you while you type in one pane and another pane is idle. | The idle pane active longest ago gives way to it; the pane you type in and the zoomed pane never change; with no idle pane the header says "+K waiting off screen". |
| CR33 | Pin and unpin | Hover an automatic pane's header and click its pin; click it again; place a chat from the picker; choose "Leave pane N empty". | The outline pin shows only on hover and takes no room otherwise; a pinned pane shows a filled pin and is never touched by the fill; unpinning keeps the chat; the pane left empty says "Kept empty" and nothing fills it. |
| CR34 | Open takes an automatic pane | With the window open use Open on a chat that is not on screen. | It takes an empty automatic pane, else one whose chat ended, else a pinned pane kept empty or ended, else the idle then the working one active longest ago, never one that needs you; the pane is pinned and takes the keyboard; with none it opens in Terminal and no picker opens. |
| CR35 | The 2×1 layout | Switch to 2×1 and press ⌥1, ⌥2, ⌥3. | Two panes side by side use the full height; the switch lists 2×1 · 1 + 2 · 2×2 · 3×2; ⌥1–2 give a pane the keyboard and ⌥3 does nothing. |
| CR36 | Hiding the chat panel | Click the toolbar's panel button, press ⌥⌘0 on a Russian layout, press ⌘0, then quit and start Workdeck. | The panel disappears entirely and the grid takes its width; ⌥⌘0 toggles it on any layout; the list goes to its rail only by ⌘0; the choice is kept after the restart. |
| CR37 | The working line | With two chats working, one with a title and one without, read the line at the foot of the Everyone feed, then with VoiceOver. | The line names chats by title alone and the project for an untitled chat ("A and B are working"); VoiceOver still says "in <project>". |
| CR38 | Clicking an agent's question | In a pane whose Claude Code chat asks a question (AskUserQuestion) or a permission, click an option; then, in another pane, ⌥-drag over its text. | The click picks the option as in Terminal, once; the ⌥-drag selects text in the pane (⌘C copies it) and picks nothing. |
| CR39 | Copying a long answer | In a Claude Code pane, drag a selection upward past the pane's top edge and hold it there, then release; paste in another app. Then ⌥-drag over the pane's text and press ⌘C; paste again. | The chat scrolls up while the drag is past the edge and copies its selection on release (the paste has the whole selection, more than one screen); the ⌥-drag selects in the pane, nothing reaches the chat, and ⌘C copies the pane's selection. |
| CR40 | `@all` | In Everyone type `@all hello` with Claude Code chats in Workdeck's tmux: one idle, one waiting for you, and a Codex chat idle. Then send the Codex chat a two-line message (⇧Return between the lines). | The idle Claude Code chat and the Codex chat get it; the waiting chat is on the `Not sent:` line with `waiting for you`; the bubble reads `you → @all · N chats`. Codex gets both lines as one message (the line break does not send the first line alone). |
| CR41 | Permission with `Always` | Ask a chat for a command that needs approval and offers `Always`. Click `2 · Always: <rule>`, then Submit. Repeat with the chat in a narrow pane (2×2) and a command on a file in a folder with a long path. | The capsule shows the rule as the terminal does, a path the narrow pane cut over two lines joined back; the call runs, the item shows `answered` and the rule is saved by Claude Code. |
| CR42 | Question with choices and Other | Make a chat ask a multi-choice question. Mark two options, then also `Other…` and type a line, Submit. | The terminal shows the marked options and the typed line; the item shows `answered` with the chosen capsules and the text. |
| CR43 | `No…` with words | On a permission click `3 · No…`, type a reason in the field, press Return. | The field says `Tell Claude what to do instead…`; the call is denied and the chat gets the reason. |
| CR44 | A draft in the terminal | Type some text in a chat's terminal (do not press Return), then send it a message from the field. | `Not sent: something is typed in its terminal`; the draft is untouched. |
| CR45 | A `/` command | Send `/status` to one chat; then try it with `@all`. | One chat gets the command; `@all` is refused with `Commands go to one chat at a time`. |
| CR46 | Input method | In the field type ⌥E then E (é), and a Japanese or Chinese composition, pressing Return to pick a candidate. | The composition is not sent; only a Return after it sends. |
| CR47 | Known limit | Have two waiting calls with identical menus (or edits of files with the same base name in different folders) within the hook's lag; click `1`. | Not guaranteed: the other call can be answered. This is accepted (rulings C6 and C21 of part 3). |
| CR48 | A `/` command's completion | In a Claude Code chat's own feed send `/sta` (a command cut short), then `/status`. | `/status` runs. For `/sta`, Claude Code's command list may take the Return (completing or running `/status`); if the text stays in the box instead, the bubble still shows no `Not sent:` line: a Return taken by completion reads as sent (known, ruling C47). Note what happens. |
| CR49 | An `@file` message | In a Claude Code chat's own feed send `look at @READ` (a file mention cut short), then `look at @README.md please`. | The second is sent. For the first, as CR48: if the file list takes the Return, the text stays in the box though it reads as sent. Note what happens. |
| CR50 | A menu opens as a message goes | Send a message to a working Claude Code chat in manual mode just as it asks for a permission (a command it runs in a loop helps). | Either the message is sent before the menu shows, or the chat is listed `could not be reached`; no choice of the menu is confirmed (answer it in the terminal). |
| CR51 | Every pane pinned | In 2×1 pin both panes on live chats, then start a chat from Chats and Open another chat in Workdeck's tmux; end one pinned pane's chat and start a chat again; then "Leave pane N empty" in both panes and start a chat. | With both pinned panes live, each opens in a Terminal window; the ended pinned pane takes the next chat and stays pinned; a pane kept empty takes a chat when no automatic pane can and stays pinned. Nothing is ever only listed. |
| CR52 | Permission with auto mode | On Claude Code 2.1.352 in manual mode, ask a chat for a command that needs approval. Click `3 · Yes + auto mode`, then Submit. | The call runs, the item shows `answered`, and the chat's mode line shows `auto mode on`. |
| CR53 | Chat panel width | Drag the border between the grid and the chat panel left, then right; hide and show the panel (⌥⌘0); quit and start Workdeck; narrow the window below 1300 pt, then below 1130 pt, and widen it again. | The pointer is ↔ over the border; the panel follows it between 368 and 640 pt and the panes resize; the width comes back after hiding and after the restart; a narrowing window narrows the panel first, then the list goes to its rail; widened again, the panel is as wide as it was. The list's border on the left grabs as widely (about 7 pt right of its line, ↔) and widens the list between 220 and 420 pt; beside the rail it does not move. |
| CR54 | Window frames kept | With an external display: move Control Room onto it and make it fill the display, resize the Chats window, quit Workdeck (⌘Q) and start it, then install a new build; then disconnect the display and start Workdeck. | Each window opens where and as large as it was left, also after the install; with the display gone, Control Room opens on the Mac's display, inside it. |
| CR55 | Ending a chat from its pane | In 2×1 with two chats in Workdeck's tmux: click × on an idle chat whose box is empty; then click × on a chat that is working; Cancel; click × again and choose End Chat; type some text without sending it in a third chat and click ×; pin a pane on a chat and click its ×; attach a Terminal tab to an idle chat's session (`workdeck attach --session <name>`), split its window there from tmux's mouse menu (right click) and at once click × on the chat's pane in Control Room; after a chat's session ended on its own (`/exit`), click × on its dimmed pane. | The idle chat ends at once, no question, and its pane is empty. The working chat asks in Control Room's own card (dimmed window, a red × tile, the chat's project and title, its state in color) "End this chat?" ("The agent is working. Ending it stops the agent and closes its terminal. You can continue the chat later from Chats."); Return ends it, Esc or a click on the dim cancels; with the card up, typing and ⌥1-6 do nothing and reach no pane, while ⌘, opens Settings as usual; Cancel changes nothing, End Chat ends it. The chat with unsent text asks ("Text you typed in it has not been sent.") before ending, and the split one ("Another program runs in its terminal too."), End Chat ending both of its panes. The pinned pane stays pinned and empty; an automatic pane is refilled by the fill, never with the chat just ended; the keyboard leaves the pane (after a Cancel it is back in the pane that had it). The ended pane's × empties it with no question. An empty pane has no ×. Each ended chat can be continued from Chats. |
| CR56 | Pane header hover | In a pane with a chat, move the pointer over the pin (hover the header first), ⤢, × and the title's ⌄, then press and hold each without releasing, and move away. | Each gets a soft rounded fill under the pointer and its symbol turns primary; × turns red; pressed, the fill is deeper; away from it nothing is left behind. Nothing in the header moves or changes size, and clicking the pin, ⤢ or × leaves the keyboard in the pane. |
| CR57 | Markdown in the feed | Send a chat "Run the **full** suite", then ask it to answer with a heading, bold text, inline code, a web link, a link to a file, a nested list, a code block and a small table; then with a table of 30 rows; then with a table of 8 wide columns. In the last, scroll sideways over the table and then up and down over it, with a trackpad and with a mouse (Shift for sideways). Click both links, select text in a paragraph and in a cell, click Show more, select there too, click Show less, scroll quickly past many long replies, and read a cut reply, a prompt and an answered question with VoiceOver. Look at it in light and dark. | The prompt keeps its asterisks. The reply is drawn, with no Markdown marks left; the code and the table are as wide as a bubble may be. The web link opens in the browser, the file link does nothing, and a link's target shows on hover. The long table is cut at about six lines' height with Show more, which opens all of it smoothly; Show less closes it at once, with Show more where Show less was. The wide table moves sideways inside its bubble, and up and down over it the feed scrolls. The table's columns stay where they are as it opens. What is selected is copied as drawn; a cut reply's text is selected only once it is open. The feed scrolls without stutter. VoiceOver reads the header line, then the message part by part, headings as headings, and of a cut reply what shows, then Show more. |
| CR58 | New chat card | In 2×2 with two accounts and chats in two repositories, one of them in pane 1 with the keyboard: press ⌘N, type part of a project's name, press ↑↓, clear the search, press Tab through every choice and Space on some, then Esc. Move the pointer over a repository's header in the list and click its `+`; Cancel. Click "New chat here…" in an empty pane, press Esc, then in a pinned pane kept empty, and Esc again; then open a pane's picker, press ↓ to "New chat here…" and Return. There choose another account, type a two-line first message (Return between the lines), click the dimmed area, and press ⌘↩. Start one more with Codex picked. Click "Choose a folder…", cancel the panel, then choose a folder no agent ran in. With another chat at work, type with a Japanese or Chinese input method in the search, the branch and the first message. Rest the pointer on an account whose name is cut. Open the card in a window made as small as it goes, and in light and dark; read it with VoiceOver. | The card opens each time with the cursor in "Find a project"; from pane 1 its chat's project is picked, from the `+` that repository. Typing picks the first match, ↑↓ move the pick, and nothing typed reaches a pane. A blue line shows where Tab is. After Esc and Cancel pane 1 has the keyboard back. From a pane the footer names that pane. The click on the dimmed area does nothing once a message is typed. While it starts the button shows a spinner; then the card closes, the pane shows the chat with the message sent, under the account picked, and typing goes to it. With Codex the Account row says "Codex uses its own sign-in". The folder panel is a sheet of Control Room's window; cancelled it changes nothing, and a chosen folder is first in the list and picked. What the input method composes stays as it is and is there once when confirmed, however often the other chat works. The account's whole name shows. In the small window the fields scroll and the buttons stay in sight. The card looks like the design in dark, and VoiceOver reads each choice as picked or not. |
| CR59 | New chat in a worktree | In a test repository with a commit, an uncommitted change and a live chat: click its header's `+`. Type "Fix the login page" as the first message and press ⌘↩. In the repository run `git status`, `git worktree list` and `cat .git/info/exclude`. Open the card again on the repository, type the name of a branch that exists and is checked out nowhere, and start. Once more with the name of the branch that is checked out in the repository; in the red message select the path, press ⌘C, then Esc. Open the card and pick a folder outside git. At the end the chats' ×, `git worktree remove .claude/worktrees/fix-the-login-page`, `git branch -d fix-the-login-page`, and `git worktree remove .claude/worktrees/<branch>` for the existing branch (its `/` as `-`). | The worktree is picked at first, its branch follows the message (`fix-the-login-page`) and the line under it says it starts from the current branch's last commit. The chat starts in `.claude/worktrees/fix-the-login-page` without the uncommitted change and is listed under the repository, not under a header of its own. `git status` shows the change and nothing of the worktree; `info/exclude` has `.claude/worktrees/` once, also after the second worktree. For the existing branch the card says it exists and the chat works on it. For the one checked out git's own message shows in the card in red, no chat starts, no folder is left, and everything typed stays; the path is copied, and Esc closes the card. Outside git there is no Branch row. Both worktrees and the new branch are removed; `git worktree list` shows only the repository, and the existing branch is still there. |

### Screens after a Claude Code update

Control Room writes to a chat only when its screen is one it knows (`ChatScreen`), and Claude Code changes those screens between versions. After Claude Code updates (`claude --version`), run:

```bash
make verify-screens
```

It starts one real chat, `claude --model haiku` in a new temporary folder on a tmux server of its own (`workdeck-test-<random>`, never Workdeck's `workdeck` server), accepts the folder's trust, names it with `/rename`, and at 53 and then 120 columns brings up each screen Control Room reads: the empty box in manual and auto mode, a draft, the box while the agent works (empty and with a draft), a Bash and a Write permission, a single-choice, a several-choice (its marks, a digit at a time) and a two-question `AskUserQuestion` with its review, the Other row after a paste, and the box while a background agent runs. Each line `LiveScreen: … recognized` is a screen Control Room still knows; `NOT RECOGNIZED` fails the run and prints that screen's line shapes (letters as `a`, digits as `9`; never its text), which is the place to start (`ChatScreen.swift`, then the fixtures in `ChatScreenTests`); `not reached` is a warning (the model did something else twice, or a setting skipped the screen: auto mode not offered, a command already allowed). At the end the chat gets `/exit`, the server is killed and the folder removed, whatever the outcome.

It is the one test that runs a real `claude`, and only with `make verify-screens` (`TEST_RUNNER_WORKDECK_VERIFY_SCREENS=1`; `make test` skips it). It uses the account a login shell's `claude` uses, about fifteen short haiku turns and two background agents, and takes about five minutes; while it runs the chat shows in Workdeck's notch and Control Room like any other. The full log is in `build/verify-screens.log`.

## Results

Mark each run with the date, build commit, and macOS version. Record only scenarios that were actually executed.

### 2026-12-16 — build of `2be1a4d`, macOS 27.0.1, MacBook Pro — the user at the Mac, Control Room

| # | Result | Notes |
|---|---|---|
| CR18 (Show more) | ❌ Fail, fixed | Show more on long words resting on the feed's bottom ended the app (`NSGenericException`: more Update Constraints in Window passes than views): the following scrolled to the bottom from inside the layout pass while the words' height animated, and the lazy stack answered each scroll with another height. Reproduced offscreen with words of 3,500 characters at Everyone's bottom; fixed in `c2e2106` (the feed holds still while a row the user opens or closes moves). |
| CR18 (steps) | ✅ Pass | A turn's steps open and close smoothly. |
| CR18 (`↓ N new`) | ✅ Pass | The scroll down is smooth and nothing rises in over it; slowed from 0.3 s to 0.45 s at the user's wish in `c2e2106`. |
| CR16 (again) | ✅ Pass | `ed1a681`: the prompt sent mid-turn showed about a second after the running call ended. |
| CR18 (Show less) | ⚠️ Changed | `c2e2106`: Show more opened well; Show less at the feed's bottom showed blank for a few frames, then rows over one another (filmed offscreen): the rows coming into view above were made only as the height went. Since `5958aa9` the words close at once, Show more where Show less was clicked: ✅ the user, on `5958aa9`. |
| CR18 (`↓ N new`, again) | ❌ Fail, fixed | `c2e2106` and again on `20e1b93`: the scroll down showed the newest messages alone, then the rest. Filmed offscreen: the animated scroll aimed at the lazy feed's estimated height (5,202 pt for 4,922), jumped past the end in one frame and came back over 0.3 s; scrolling to a row by its ID showed a blank frame instead. The click now jumps to the first new message (the bottom when they fit), no scroll: ✅ the user, on `7dcdafd`. |
| CR18 (Show more, again) | ✅ Pass | `7dcdafd`: long words open smoothly and close at once with Show more where Show less was; the repository's name over them in its list color in Everyone. |

### 2026-12-16 — builds of `320643a` and `3e1818d`, macOS 27.0.1, MacBook Pro — the user at the Mac, Control Room

| # | Result | Notes |
|---|---|---|
| CR4 | ✅ Pass | `320643a`: started from Spotlight, the window opened (`launch kind: unknown`). |
| CR8 | ✅ Pass (questions) | `3e1818d`: an `AskUserQuestion` with two questions: options as capsules, a description in a bubble above its capsule on hover; answered, the chosen options orange with a check and `Choose any` gone. A command waiting was not checked again. |
| CR9 | ✅ Pass | `3e1818d`: an expanded turn's steps line up under its row with their kind's symbol, without time or counts. |
| CR16 | ❌ Fail, fixed | `320643a`: a prompt sent while the agent worked stayed a bare "You": Claude Code writes it only when it reaches the agent, after the running call ends, and the reader had given up by then. Fixed in `1eddec6`. |
| CR6 | ✅ Pass | `3e1818d`: the list as in artboard 0. |
| CR8 (capsules) | ✅ Pass | `3e1818d`: option capsules with round ends, no tabs of the fill showing past the border. |
| CR18 (part) | ⚠️ Changed | `3e1818d`: the blue `↓ N new` showed and counted; its click jumped, with old and new messages in one place, and Show more, Show less and a steps row opened at once: smooth since `d138394`, to check again. |
| CR16 (again) | ✅ Pass | `3e1818d`: the prompt sent mid-turn showed its text 5–7 seconds after it was sent: once the running call ended and the chat's next event came. |

### 2026-12-15 and 2026-12-16 — builds of `11c09ae` and `d57102d`, macOS 27.0.1, MacBook Pro — the user at the Mac, Control Room

| # | Result | Notes |
|---|---|---|
| CR1–CR3 | ✅ Pass | `11c09ae`. |
| CR4 | ❌ Fail, fixed | `11c09ae`: a Spotlight launch logs `launch kind: unknown` and opened no window; every launch but a login one opens it since `1ad483d`. |
| CR6 | ⚠️ Changed | `11c09ae`: orange marks on a red accent's selection read badly and the popover's Control Room button did not fit: a gray selection and a header icon since `c3b3ab0` and `da6ef30`. |
| CR7, CR9, CR10, CR13 | ✅ Pass | `11c09ae`. |
| CR8 | ⚠️ Changed | `11c09ae`: the question itself was not shown (`ce64be0` shows it); `d57102d`: shown, but the card was too big (drawn as a message since). |

### 2026-12-15 — build of `0ae0532`, macOS 27.0.1, MacBook Pro — the user at the Mac

| # | Result | Notes |
|---|---|---|
| G1 | ✅ Pass | Every switch flipped from `/settings` showed in the open Settings window. |
| G2–G8 | ⏳ Not run | Deferred to a later session. |

### 2026-12-14 — build of `6db013a`, macOS 27.0.1, MacBook Pro — the user at the Mac, Terminal.app, Run Terminal chats in tmux on

| # | Result | Notes |
|---|---|---|
| T1 | ✅ Pass | The chat continued from the Chats window opened in Workdeck's tmux; after closing the window it kept running. |
| T2 | ✅ Pass | A click in the notch attached a new Terminal window; the second click brought it forward. |
| T3 | ✅ Pass | `● tmux` and Attach instead of Terminal. |
| T4 | ✅ Pass | The chooser left out the chat's owner; the alert showed Attach to It, Continue Anyway and Cancel. |
| T5 | ✅ Pass | A quick note handed to Claude Code ran in Workdeck's tmux. |
| T6 | ✅ Pass | |
| T7 | ✅ Pass | Continue Anyway on a chat open outside tmux attached to the new session (`<id>` and `<id>-2` both listed afterwards). |

### 2026-12-10 — builds of `5351630` and `ae92e91`, macOS 27.0.1, MacBook Pro — the user over `ssh localhost` from Terminal.app, after the fixes (tmux started as its own process, matching by pane process, true colour)

| # | Result | Notes |
|---|---|---|
| C16 | ✅ Pass | On `ae92e91`: the mascot and the blue of commands look as in Terminal.app outside tmux. Cause of the earlier difference: Claude Code clamps to 256 colours under tmux unless `CLAUDE_CODE_TMUX_TRUECOLOR` is set (its env-vars docs); Workdeck's tmux now passes true colour and sets it for the chat. |
| C21 | ✅ Pass | On `5351630`: `/clear` in the chat, a message, Ctrl-\, then Live ⏎ attached to the same tmux session. |
| C25 | ✅ Pass | On `5351630`, a fresh Workdeck tmux server: logged in over SSH; the project was in `~/Development` (not a protected folder), so no folder prompt appeared. A project under `~/Documents` is still to try. |
| Closed-Lid Mode | ✅ Pass | On, Workdeck quit and started again, turned off right away: it stayed off (the takeover-retry fix). |

### 2026-12-10 — build of `9fc1a14`, macOS 27.0.1, MacBook Pro — the user over `ssh localhost` from Terminal.app (temporary `authorized_keys` entry, removed afterwards)

| # | Result | Notes |
|---|---|---|
| C15 | ✅ Pass | Logged in over SSH; the project's files were read; no folder prompt reported (the tmux server was still started as Workdeck's then). |
| C16 | ✅ Pass with a note | Shift-Enter and Ctrl-\ worked. The Claude mascot looked more orange than in Terminal.app outside tmux: the configuration forced RGB for every outer terminal; since `897ec61` tmux detects it (to check again). |
| C17 | ✅ Pass | Live ⏎ returned to the chat with its history, also from Terminal at the Mac. |
| C18 | ✅ Pass | After closing the SSH client the chat kept running and attached again. |
| C19 | ✅ Pass | `workdeck new` over SSH started Workdeck at the Mac; Closed-Lid Mode was on again after the restart. |
| C20 | — Not run | The user does not use tmux. |

### 2026-12-10 — build of `9fc1a14`, macOS 27.0.1, MacBook Pro — Closed-Lid Mode from the terminal, local pseudo-terminal (Python `pty`, `NO_COLOR`, the installed command), read-only

C21 is left to the manual checks (the tmux server runs with the app's environment, so a fixture chat there would start the real `claude`); C22 is checked on the Mac mini.

| # | Result | Notes |
|---|---|---|
| C23 | ✅ Pass | `/lid` + ⏎ on the command menu showed `Asking Workdeck…`, then `● On · stays on after restarts until you turn it off`, `Power power adapter`, `Heat normal` and `⏎ turn off · esc back`; Esc returned to Home, and the process ended on Ctrl-C. ⏎ was never pressed on the lid screen. |
| C24 | ✅ Pass | `workdeck lid status` printed the same state, exit 0. `workdeck lid off` without `--yes` printed `Turn off Closed-Lid Mode?`, the sleep warning and `Run workdeck lid off --yes to turn it off.`, exit 1; `lid status` afterwards still On. |

### 2026-12-10 — build of `bf31636`, macOS 27.0.1, MacBook Pro — job control in a local pseudo-terminal (`/usr/bin/expect`; a scratch driver around `HereLauncher` and `SystemTerminal` with a stub instead of `claude`), the view through `/Applications`

| # | Result | Notes |
|---|---|---|
| C9 | ✅ Pass | `/q` and `/ex` each showed ` › /exit      Leave Workdeck`, and ⏎ left the view with exit code 0; `/` lists `/exit` last, no `/quit` row. |
| C12 | ✅ Pass | Ctrl-Z in the stub, then `fg`: the stub read the next line, the view came back in the foreground. Ctrl-Z, `bg`, then a command that left the terminal with an ended foreground group for 4 s while the stub ended in the background: the view did not take the terminal (it stopped on `SIGTTOU`) and came back on `fg`; the build before `98da6bf` took the terminal from the shell here. With no job-control shell (the driver leading the session, as with `ssh -t host workdeck`): Ctrl-Z was discarded, the stub went on, the view came back. |
| C14 | ✅ Pass | `workdeck chats --account DEV` listed dev's chats (account names ignore case). |

On `6f576ca`: a fixture home and a stub `claude` that ends without a new line. Answering the view's cursor question (`ESC[6n`) with column 13: the view wrote `\r\n` and a cleared line, the stub's last line stayed whole above the frame. Not answering: after 300 ms the row of spaces as before. `claudeChats.links` unchanged.

### 2026-12-10 — build of `f4c0716`, macOS 27.0.1, MacBook Pro — interactive view in a local pseudo-terminal (`/usr/bin/expect`, no SSH), after the final fixes

Real data for navigation only (no ⏎ on a chat, no account picked); a fixture home with one chat and a stub `claude` for ⏎. `claudeChats.links` was the same before and after.

| # | Result | Notes |
|---|---|---|
| C9 | ✅ Pass | The first frame showed the box and `Reading chats…`, the chats followed; `/li` drew ` /li▏` with ` › /limits    Plan limits of every account` under it; `/limits`, `/help` (lists `pgup pgdn`) and `/chats` opened, PgDn/PgUp and Esc worked. Ctrl-C left `icanon echo`. |
| C10 | ✅ Pass | `kill -INT` from outside left `icanon echo`. Stopped with `kill -TSTP`, then `bg`, then `kill -TERM`: the process ended (not stopped on `SIGTTOU` in its handler) and the shell kept `icanon echo`. |
| C12 | ✅ Pass | Fixture: `/chats` → ⏎ on the fixture chat ran the stub with `--resume <id>` in its folder (owner, nothing linked); Home came back. Ctrl-Z in the stub, `bg` then `fg` at once: the single `fg` gave the stub the terminal (it read the next line); with the old stop handling it stopped again. |

### 2026-12-10 — build of `a071341` plus the `WORKDECK_CLI_HOME` override, macOS 27.0.1, MacBook Pro — interactive view in a local pseudo-terminal (`/usr/bin/expect`, no SSH)

Fixture home with `main` and `personal` transcripts and a stub `claude`; `claudeChats.links` was restored to its exact earlier value (15 entries, `dev/…`, `main/…`, `personal/…` IDs) after C12 and C14. The `ssh` variants are still to run on the Mac mini.

| # | Result | Notes |
|---|---|---|
| C9 | ✅ Pass | Ctrl-C and `/quit` each erased the view; `stty -a` showed `icanon echo`, the cursor-show sequence was written. |
| C10 | ✅ Pass | `kill -TERM` (`zsh: terminated`) and `kill -HUP` (`zsh: hangup`) left a working shell with `icanon echo`. |
| C11 | ✅ Pass | At 12x50 the frame was 11 rows with every line cut (`wee…`, `tab account · / commands ·…`); live resize to 20x50 grew it with the Live and Recent sections, to 10x40 shrank it to the box plus two chats, back to 24x80 restored it. Replayed through a small terminal emulator (autowrap on): no wrapped characters in any frame. Checked with a crude emulator, not by eye in a real terminal. |
| C12 | ✅ Pass | ⏎ continued with `main` (stub: `--resume <id>`); Tab then `2` linked into `personal` (`CLAUDE_CONFIG_DIR` set, hard link in the fixture, row shows `main+pers…`); Home came back after the stub exited. |
| C13 | ✅ Pass | `/new` → project → account `2`: stub ran without arguments in the project folder with `personal`. The view returned on the project list, not Home; since fixed (spec §5.5: Home comes back), checked again below from `/chats`. |
| C14 | ✅ Pass | `resume … --as dev` exit 0; the open chat refused with exit 1; `--force --as personal` exit 0; `--as nobody` exit 1 listing the accounts; `new … --as dev` exit 0; a missing folder exit 1; `resume` without an ID exit 2. |

### 2026-12-10 — commit `96af989`, macOS 27.0.1, MacBook Pro — command line over `ssh localhost`

| # | Result | Notes |
|---|---|---|
| C1 | ✅ Pass | Install in Settings created `~/.local/bin/workdeck` → `/Applications/Workdeck.app/Contents/Helpers/workdeck`; `~/.local/bin` was already on the login `PATH`, so `command -v workdeck` found it in the SSH shell. |
| C2 | ✅ Pass | With a terminal (`ssh -tt`): titles shown, Cyrillic titles keep the columns, `open` on the chats with a live session; `--account dev` lists dev's own and linked chats. `--all` not run. |
| C3 | ✅ Pass | Piped: ID, project, account, age, tags, tab-separated, no titles. |
| C4 | ✅ Pass | A working and an idle session in the notch's order; no waiting session at the time. A long step description is not cut to the terminal width (left for the interactive view). |
| C5 | ✅ Pass | Three accounts and Codex; `personal` (20 days old) and Codex (51 days old) show `updated 20d ago` / `51d ago`; Codex shows only its weekly window. |
| C6 | ✅ Pass | `~/Library/Application Support/Workdeck` listing identical before and after. |
| C7 | ✅ Pass | The unknown-account error listed `main, personal, dev` in the SSH session: the app's settings are read over SSH (spec §11 probe 3). |
| C8 | ✅ Pass | `--account nope` exits 1 with the message on stderr over SSH; `--help` exits 0 and an unknown command exits 2 (checked locally). |

### 2026-11-05 — commit `9dafb4e`, macOS 27.0.1, MacBook Pro

| # | Result | Notes |
|---|---|---|
| 13c | ✅ Pass | Two `make install` runs with the mode on. The first replaced a helper without the self-replace exit: about 12 s of reconnects, then the re-register (accepted after 4 s). The second: "Executable replaced on disk" at 19:30:54.026, "Handed sleep over to the next helper", the new helper "Kept sleep disabled from the previous helper", Workdeck set sleep disabled 0.09 s later; no unregister, no "Restarting the helper…", `SleepDisabled 1` throughout. |

### 2026-10-05 — commit `99dd67f`, macOS 27.0.1, MacBook Pro

| # | Result | Notes |
|---|---|---|
| 1 | ✅ Pass | Approval state shown after the team-ID and `.notFound` fixes. |
| 2 | ✅ Pass | Toggle became usable after approving in System Settings and reopening the popover. |
| 3 | ⏳ Not run | |
| 4 | ✅ Pass | On battery at 51 %, lid closed ~1.5 min: timestamp log continuous 16:18:27–16:20:15, no `Sleep` entry in `pmset -g log`. |
| 5–13 | ⏳ Not run | |

### 2026-10-05 — commit `0af2b9c`, installed with `make install` to `/Applications`

| # | Result | Notes |
|---|---|---|
| 1 | ✅ Pass | Re-approval requested for the `/Applications` copy; stale DerivedData helper was replaced automatically. |
| 2 | ✅ Pass | Mode toggles on and off; each change is logged by the helper with the client PID. |

