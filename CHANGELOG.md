# Changelog

What changed in each version of Workdeck, for the people using it. New lines go under Unreleased; a release moves them under its version.

## Unreleased

### New
- Set up Control Room: a card that shows what is still missing on this Mac, each with a button that does it: session hooks for every account and Codex, tmux (installed through Homebrew in Terminal, where you see it run), Remote Login and Launch at login. The first time Control Room opens it comes with the introduction; later, a line under the list names what is missing and opens it, and so does Settings → General.
- Other Macs have short names, such as "mini", and icons in Control Room and the notch. Workdeck suggests both as you add a Mac; change them with Rename in the Mac's menu in the list (the name in Settings → Macs too).

### Improved
- With another Mac added, Control Room's list has a part for each Mac, with the number of its chats, how many wait, or its state in the heading. The Macs section at the bottom is gone.
- The list says why another Mac shows no chats or opens no terminals, with the steps to do on that Mac.
- A chat without a message yet stands in the list as "new chat", and a line tells of chats on this Mac that started before the session hooks and cannot be shown until you continue them.
- The notch lists each other Mac's chats under its name. Alerts, panes and the pane picker show the Mac's name first and never cut it.
- `@` in Control Room's message field lists other Macs' chats too, in gray: you write to those in their terminal, and Open takes you there. `@all` says that it is this Mac's chats.
- Add a Mac says what to do on the other Mac first, asks for the short user name there, says whom that Mac did not let in and the usual reasons, and ends with the Mac's short name and what is missing there.
- `workdeck macs` shows the short names too, and `workdeck macs remove` takes either name.
- A click on a Mac's heading in Control Room's list folds its chats away; its menu is behind the ⋯ under the pointer, or a right-click.
- With a pane zoomed, one click on a running chat in the list shows it there at once. In the grid one click goes to the chat's pane when it has one, and a double-click places the others, another Mac's too.
- Menu items and buttons no longer end with "…", in the app and in `workdeck`.

### Fixed
- Adding a Mac no longer fills in this Mac's user name for the other one, which often got the sign-in refused.
- Another Mac's menu in Control Room no longer offers Settings, which opened this Mac's.
- Return pressed just as Add a Mac opened from the New chat card could start the chat; it no longer does.
- Remote Login no longer reads as off when Workdeck could not find out.

## 1.5.1 — 2026-12-24

### New
- Control Room: one window that lists every live chat with what you asked and what its agent did and said, including the question it waits on and how you answered it, and keeps the last 7 days. Replies are drawn with their headings, lists, links, tables and colored code. It also shows your chats' live terminals in a grid you can type into, 2×1, 1 + 2, 2×2 or 3×2. The grid fills itself with your live chats, chats that need you take a pane that is idle, and the panes you pin or set yourself stay as they are; the chat panel on the right can be hidden (toolbar button or ⌥⌘0) to give the terminals its width, or widened by dragging its border. You can also write to your chats from the chat panel (one chat, or `@all`) and answer their questions and permission prompts from the feed, for chats that run in Workdeck's tmux (Settings → Run Terminal chats in tmux). End a chat from its pane's ×; a chat that is busy, has unsent text or shares its terminal with another program asks first. The first time it opens, a card shows what it does and what is left to turn on.
- Control Room's panes can be any size: drag the border between two of them, or the spot where borders meet to change both ways at once; double-click makes both sides equal. Each layout keeps its sizes.
- Control Room shows grids of your own: click the + beside the layouts and put one together from two to six panes, in columns or rows. You can keep three; right-click one to edit or delete it.
- Control Room starts chats: ⌘N, the + on a repository in the list, or "New chat here…" in an empty pane. Choose the project, the agent, the account (with how much of its limits is used), where it works and a first message. A chat works in the project folder as it is, or in a git worktree, on a new branch or one you have, so it does not change the files another chat is working on; worktree chats are listed under their repository.
- Control Room continues Claude Code chats that ended: pick one under "Past chats" when you choose a chat for a pane, or double-click it under Ended in the list, or drag it from there onto a pane. It goes on in a pane with its history, on the account it last ran on.
- Control Room's collapsed list shows a chat's full row while the pointer rests on its avatar, to read, click or drag.
- Control Room shows the Mac's load at its bottom: processor, memory and swap of the whole Mac. The bar turns orange or red when the Mac is overloaded and names the chat or program behind it; click the chat to go to it, or "What runs" for the list.
- Control Room marks chats that reached their plan limit in orange, with the time it resets, and can continue one with another of your accounts in the same pane: click "limit" in the pane's header, or "Continue with another account…" in the chat's feed. The history stays; text you typed and did not send is lost, and the card says so first.
- The workdeck command shows your Claude Code chats, live sessions and plan limits in a terminal, also over SSH; chats it starts keep running in tmux after the connection drops, and it turns Closed-Lid Mode on and off, changes Workdeck's settings, adds and removes accounts, sets a project's default account and installs updates. The installer links it into ~/.local/bin; Settings → General installs it for other setups.
- Link your Macs: the live chats of your other Macs stand in Control Room's list and in the notch, with alerts that name the Mac. Click one and its terminal opens in a pane, to read and answer it there; × closes the pane, and the chat goes on on its Mac. A Mac that sleeps or leaves the network shows as offline, and its panes come back by themselves. Add a Mac with your SSH key, its password or an invitation that works once; remove it from either side at any time. It needs this version of Workdeck on both Macs, Remote Login on the other one, and tmux on both for the terminals. `workdeck macs`, or `/macs` in the command's view, does the same in a terminal, also over SSH.
- With Run Terminal chats in tmux on (Settings), chats and quick-note hand-offs Workdeck opens in Terminal keep running when the window closes; the notch and the Chats window attach to them. Without tmux they open a plain Terminal window as before.
- End a chat that runs in Workdeck's tmux: End Chat… in its … menu in the Chats window, End chat… in its actions in `workdeck`, or `workdeck end`. It asks first and says what would be lost; the chat stays in the list and you can continue it.
- Turn a Claude Code account off for a while: it leaves limits, alerts, Statistics, Chats and the account choices until you turn it on again.

### Improved
- A chat started or continued over SSH with `workdeck` uses the SSH agent of the Mac it runs on, not the one forwarded with `ssh -A`.
- Control Room's layouts are small drawings of their panes instead of names; point at one for its name.
- The notch names each chat and groups chats by project; session alerts say which chat finished or needs you.
- The notch shows what a Claude Code command is for, as the terminal does ("Run the tests"), instead of the command itself.
- The notch stays empty while no Claude Code or Codex session is open, whatever your limits. The new default "With sessions" replaces "When active"; choose "Always" in Settings → Notch to keep the limit ring on screen.
- The expanded notch opens on the tab you last clicked. On Notes, hovering shows your open notes without taking the keyboard from your app; click in the panel to type.
- Saving a note from the notch or the popover brings the panel back to an empty line instead of closing it, so you can add the next one. The shortcut still closes it after a new note; saving an edited note always brings you back to the list.
- Quick notes: due dates have their own colors. Overdue notes, including ones whose time has passed today, show red, today's green, tomorrow's and the day after's yellow; the date you type takes the same color.

### Fixed
- Workdeck's windows (Control Room, Chats, Instances, Statistics, Release Notes) open where and as large as you left them, also on another display and after an update, instead of at their first size.
- A chat in a git worktree shows under its repository in the notch, alerts, Statistics and `workdeck`, not under the worktree's folder.
- Limits that were last updated days ago show their age in days instead of hundreds of hours.
- Quick notes: the panel grows and shrinks evenly from the middle when it switches tabs or comes back from a confirmation, instead of jumping from the left edge.
- The Chats window and `workdeck resume` notice a chat that was resumed and has no new prompt yet: they ask or attach, instead of opening it a second time. The Chats window does not open a chat again either while it is still starting.
- Closed-Lid Mode no longer turns itself back on when you turn it off just after Workdeck restarts.
- Chats in Workdeck's tmux no longer end when Workdeck quits, restarts or crashes while its window is in front. A Workdeck tmux that is already running keeps the old behavior until it is restarted.
- Chats in Workdeck's tmux no longer inherit the variables of the terminal or tool that opened Workdeck (such as `GIT_EDITOR` from a coding agent, which changed what `git commit` did in those chats); they get your login shell's environment, as a new terminal does. The installer, `workdeck update` and the workdeck command also open Workdeck with a clean environment. A Workdeck tmux that is already running keeps its environment until it is restarted.
- Workdeck finds its tmux again in more cases instead of starting a second one, and never stops it while chats may still run in it. Copy Diagnostics says whether chats in Workdeck's tmux keep running when Workdeck quits.
- Control Room: a chat you open or start while every pane is pinned now takes a pinned pane that is empty or whose chat ended, or opens in Terminal when no pane is free, instead of not showing anywhere. A chat continued in a pane that shows it ended now appears there.
- Control Room's feed shows a Codex chat as needing you until you answer it, as the notch does.
- Control Room's feed follows new messages again after a scroll that stopped just above its end.

## 1.4.1 — 2026-11-10

### Improved
- Quick notes: long notes show in full when you hover or select them, and the list shows how many more notes are below.
- Quick notes: notes without a project go to your default list in Reminders instead of a separate Inbox. A list picked in Settings → Notes stays as it is.
- Quick notes: lists created from the notes panel get different colors from Reminders' palette.
- Quick notes: after Return the panel turns smoothly into its confirmation, and it closes by drawing back into the notch.

### Fixed
- Quick notes: typing a list's name, without `#`, now filters the open notes by that list; before, only the notes' own text was searched.

## 1.4.0 — 2026-11-09

### New
- Quick notes: right-click a note to edit it, move it to another list, copy it or delete it.
- The expanded notch has tabs: Sessions, Notes and this week's Stats. Hovering opens it on Sessions; the right Option opens it on Notes.

### Fixed
- Quick notes: Return in the `#` list now picks the selected list, or the new one on the "Create list" row, and the next Return saves the note; before, it saved at once, and a new list's note went to Inbox with `#name` in its text.
- Quick notes: a `#` followed by more words, as in "#1 check staging", now reads as plain text once no list matches, instead of staying blue.
- A chat started in Terminal or VS Code for the main Claude Code instance could open in another instance when Workdeck itself had been started from a Claude Code session.

## 1.3.0 — 2026-11-06

### New
- Quick notes: tap the right Option key, type a note, press Return; it goes to Reminders. # picks a project, a date sets a reminder, ⌘↩ gives the note to Claude Code or Codex. A note marked done can be taken back with ⌘Z, and Done shows what was ticked lately.

## 1.2.0 — 2026-11-06

### New
- Send feedback to the developer from Settings → About, and open Workdeck on GitHub.
- An Instances window compares the skills, MCP servers, plugins and `CLAUDE.md` of your Claude Code instances and copies or installs what one lacks into another, turns skills and plugins on and off and removes them, always after showing what will change. Open it from the Claude Code row in the popover.

## 1.1.4 — 2026-11-05

### Improved
- From the next update on, Closed-Lid Mode is back within seconds instead of minutes: Workdeck's helper now restarts itself with the new version. The update that installs this version still takes the slower way.

## 1.1.3 — 2026-11-05

### New
- Install Workdeck with one Terminal command from its page, luckywins.github.io/Workdeck: no download to unzip and no "could not verify" prompt.

### Fixed
- Closed-Lid Mode comes back on its own after an update. macOS can take a few minutes to accept Workdeck's updated helper; meanwhile the menu shows "Restarting the helper…" instead of the mode staying off until you toggle it.

## 1.1.2 — 2026-11-04

### Fixed
- Closed-Lid Mode stays on when Workdeck is updated. Before, it could switch itself off after an update until you turned it off and on again.

## 1.1.1 — 2026-11-04

### Improved
- The install steps now show both ways to open Workdeck the first time: Open Anyway in System Settings, or one Terminal command.

## 1.1.0 — 2026-11-04

### New
- Workdeck updates itself: it tells you when a new version is out, shows what changed, and installs it in place.
- Release notes: Settings → About → Release notes lists every version and what it brought.
- An activity grid in Statistics: half a year of days at a glance, your current streak, and a click opens any week.

## 1.0.0 — 2026-10-05

### New
- Closed-Lid Mode keeps the Mac awake with the lid closed and turns itself off on low battery or heat.
- Claude Code in the notch: plan limits, live sessions, alerts, and a weekly recap with a Statistics window.
- Codex in the notch: its limits and sessions next to Claude Code's.
- Extra Claude Code accounts side by side, and a Chats window to move a chat to another account.
