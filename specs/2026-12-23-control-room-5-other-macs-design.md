# Workdeck — Control Room: Other Macs

**Status:** Approved by the user 2026-12-23. §12's first plan, the link and adding, built 2026-12-23, not merged; seeing
and working are not built. Part 5 of Control Room, its first project: other Macs' chats, terminals,
messages and new chats. Runs on other Macs are a project of their own, later. Follows the past chats spec
(`2026-12-22-control-room-past-chats-design.md`). Branch `feature/control-room`. Drawn on the private design canvas:
artboards 0P (the window), 0Q (a Mac offline), 0R (the notch), 0S (the terminal), 0B and 0B′ (Add a Mac, the other Mac's
side), 0T (New chat with Macs), 0H (Remove). The canvas's link stays out of the repository. *My call* marks what neither
the user nor an artboard decided. **Here** is the Mac whose Control Room is open, **there** the other one.

## 1. Intent

The user works on several Macs: a MacBook, a Mac mini at home, another in the office, not always on one network. Agents
run on all of them, and today each Mac shows only its own. One window and one notch should tell of all of them, and a
chat there should work like one here: its terminal, messages, quick answers, a new chat.

**Goals**
1. Chats of all Macs in one list by repository, with their words, terminals and quick answers.
2. The notch here tells when a chat there needs you or has finished, with Control Room closed too.
3. A Mac is added without knowing its IP address, in the window or in a terminal.
4. A Mac that sleeps or leaves the network is said to be offline and comes back by itself; its agents work on meanwhile.

**Non-goals:** runs on other Macs; other Macs' chats inside `workdeck` (`TODO.md`); Statistics of all Macs; the other
Mac's Settings, accounts, Chats and Instances windows, quick notes or Closed-Lid Mode from here; waking a Mac; reaching
one across networks without a VPN; pictures and files pasted or dropped into a terminal there; opening a `localhost`
link of a chat there (it opens this Mac's `localhost`, as any link would); a Mac without Workdeck; iPhone.

**Anti-goals:** a message sent twice, or lost without a word; another Mac's words or titles on this Mac's disk; a chat
of one Mac answered as another's; one account's limit shown or warned of twice; a door on either Mac that stays open
after Remove.

## 2. Facts this rests on (checked 2026-12-23, macOS 27.0.1, OpenSSH 10.3)

- Remote Login announces itself on the network (Bonjour, `_ssh._tcp`), so Macs that can be added are found without a
  port of Workdeck's own.
- A key's line in `~/.ssh/authorized_keys` with `restrict,pty,command="…"` runs that command whatever the client asks
  for; what it asked for arrives as `SSH_ORIGINAL_COMMAND`. Forwarding is refused; without `pty` a terminal is refused
  too. `expiry-time="…Z"` is enforced by `sshd` itself.
- The command runs through the user's login shell: what `~/.zshenv` prints comes before its output.
- One connection carries the link and the terminals (`ControlMaster`). It outlives the link's command while a terminal
  is open, until it is told to exit; then the terminals end with it. A client that finds no shared connection makes one
  of its own unless that is barred. `sshd` allows 10 sessions on one (`MaxSessions`); the grid's six and the link are
  seven.
- `ssh` also tries the keys a host's entry in `~/.ssh/config` names, whatever key it is given: with Workdeck's line gone
  there, the user's own key logged in instead, and what Workdeck asks for would run in a shell.
- With `HostKeyAlias` and a known-hosts file of our own, a Mac with another key is refused before anything is sent.
- `/usr/sbin/sshd` runs as an ordinary user on a high port with a configuration in a temporary folder, so all of this is
  tested without the Mac's own Remote Login or `~/.ssh`. The six bullets above were tried on such a one, but for the
  number of sessions, which is the manual's.
- Claude Code's `~/.claude.json` names the account and its organization by ID (`oauthAccount`); Codex's app-server
  answers `account/read` with the email and the plan. `~/.codex/auth.json` stays unread.

## 3. Approaches

**(A, picked) Through the Workdeck app there.** One SSH connection runs `workdeck remote` there, which only passes lines
between the connection and the app there. The app there already has the chats, the words, tmux in the login session and
every guarded way to write to a chat, so the same code does the work for both Macs. Control Room's part of it runs today
only while its window is open; it is split from the window for this (§4). Needs the app running there, so someone logged
in at that Mac.

**(B) The command there reads everything itself.** Works with no app there. But an SSH login has the protected folders
and the Keychain closed, Workdeck's tmux needs the app anyway, and the app's logic would exist twice.

**(C) Copy the files here** (transcripts, event files) and show them as local ones. Other Macs' words would land on this
disk, the key would need access to files, and writing would still need another way.

A port and protocol of Workdeck's own instead of SSH was dropped: SSH is needed for the terminals anyway, and an extra
open port is one more thing to guard.

## 4. The link

```
here                                                     there
Workdeck ── ssh (one connection) ── sshd ── workdeck remote ── Workdeck (its socket)
   └ pane ── ssh, same connection ─ sshd ── workdeck remote ── tmux client
```

**The connection.** `/usr/bin/ssh`, started by the app here at launch for every added Mac and kept while Workdeck runs.
It gets a configuration of Workdeck's own and none of the user's: Workdeck's key and no other, a known-hosts file with
the Mac's ID as the key's name, no forwarding, no agent, no escape character (`~.` typed in a pane must reach the chat),
compression. For a Mac from `~/.ssh/config` the address, port, user and jump hosts are asked of `ssh -G` at each
connect; the way through the jump hosts is an `ssh` of its own with the user's configuration. A terminal's `ssh` may
only use the open connection, never make one. When the link ends for any reason, Workdeck tells the connection to exit.

**Signs of life** go both ways every 10 seconds; after 30 without one either side ends the link *(my call)*. There, the
end of a Mac's link ends its terminals too, and a new link of the same Mac replaces the old one, so a MacBook that went
to sleep leaves nothing behind. More than 1000 lines in a second end the link as well *(my call)*.

**What may be asked of `sshd`.** The key's line there runs `workdeck remote --mac <ID> --key <the key's SHA-256>` by its
full path in the app. The app compares that with the Mac's line as it is now: a connection outlives its key's line, so one
opened with an older key of the same Mac may still ask, and is refused.
Asked for `link`, it opens the app's socket and passes lines both ways. Asked for `attach <session>`, it checks the name
as `workdeck attach` does and becomes the tmux client. Anything else ends with an error. `attach` keeps a connection to
the app open too, so Remove… there ends it.

**The messages.** One JSON object a line, at most 1 MB. The first line there begins with a fixed marker, and everything
before it is dropped. Then both say hello: the Mac's ID, its name, model and chip, Workdeck's version, the range of link
versions it speaks, its addresses and host keys, eight of each at most.
- **There → here, by itself:** the *state*, whole: live chats as that Mac's own notch has them (status and since when,
  title, project, account, tmux session, the running step with its line counts, subagents, what a "finished" alert goes
  by), the accounts with their limits, whether tmux and the session hooks are there. A changed status goes at once,
  steps at most once a second *(my call)*. Whole and small, so nothing missed leaves a stale chat.
- **While Control Room is open here:** the events of the seven days Workdeck keeps, newest first, in pages of 256 KB
  asked for one after another (so a terminal is never held up), then each new one, and what a chat waits for and whether
  a limit has it stopped. After a break only the newer events are asked for.
- **On request:** words, prompts, waiting calls (as `AgentWordsSource` asks for them); message, answer, permission menu,
  prompt box, end a chat; projects, branches, a new chat, past chats, continue one, move one at a limit; forget me.

What a chat reads as, whether text can be written to it, and which chats can be continued is worked out **there**, by
the code that does so for that Mac's own window. An action is one request and runs there as a whole: a break in the
middle never leaves half of it to do.

**What is read there, and when.** While Control Room is open here, its data part runs there without a window: event
files, transcripts, the screens of chats that may be at a limit. With it closed on both Macs nothing of this is read, as
today; the state is what that Mac's notch has anyway. A chat started, continued or moved from here takes no pane of that
Mac's window and opens no Terminal there *(my call)*; its own automatic filling may show it, as any chat.

**Never twice, never late.** Each action has an ID, and it is sent once. When the connection breaks before the outcome,
this Mac asks, once it is back, what became of that ID; the app there keeps the outcomes for ten minutes. Done: it shows
as done. Never arrived: "Not sent: Mac mini went offline.", and sending it again is the user's to decide, as the chat
may have moved on. Not known any more (later, or the app there was restarted): "Workdeck does not know whether it was
sent. Look at the chat." An action whose window was closed meanwhile is not followed; the chat shows what came of it
*(my call)*.

**Versions.** The highest link version both speak is used; Workdeck versions need not match. With none in common the
Mac's row says "update Workdeck there" or "update Workdeck here", and it counts as offline.

**Addresses.** Each hello brings the other's current ones: its `.local` name and the addresses of its interfaces, VPN
included. The last that worked is tried first, then the others, 5 seconds each. An address that answers with another
Mac's key is passed over quietly (`192.168.1.5` is someone else in the office); only when nothing else answers does the
row say "Another Mac answers at its address. Nothing was sent." The address it was added at stays in the list, last,
also when that Mac does not name it (a dynamic DNS name with a forwarded port, a VPN's own address).

**When it breaks.** Tried again after 1, 2, 5, 10 and 30 seconds, then every minute; at once when this Mac wakes, its
network changes or Try Now is clicked *(my call)*. A refused key means it was removed there: "removed there", and it is
tried again only by Try Now, as `sshd` holds repeated refusals against an address. The line there tells which key came
in, so a login by any other key counts as "removed there" as well. Only `ssh`'s own line of a refusal counts: a server
that has not proved itself yet can hang up with any words, and that is no answer.

**Workdeck not running there.** An update or a restart of the app drops the link; it is back by itself once the app is.
The link never starts it: whoever quit Workdeck there meant it, and an install must not be raced. The row says "Workdeck
isn't running there"; Try Now starts it, without Control Room and without coming forward, or says that no one is logged
in at that Mac's screen *(my call)*. Settings there says, while another Mac sees it and Launch at login is off, that it
will be offline after a restart until Workdeck is opened *(my call)*.

**Who is who.** Each installation has an ID of its own, made once per user and Mac: two users of one Mac are two, and a
Mac set up from another's backup makes a new one (it is kept with the hardware's ID; when macOS does not tell that, the
ID stays) *(my call)*. When the right key answers with another ID, Workdeck was set up anew there: the row says "Workdeck
was set up anew there. Remove this Mac, then add it again.", and it is tried again only by Try Now. The name is the
computer's; it can be changed for this Mac in Settings, and two of one name get their chip: "Mac mini (M5 Pro)" *(my
call)*.

## 5. Adding a Mac (0B, 0B′, 0S)

One card, opened by **+** beside MACS, "Add a Mac…" in the New chat card, Settings → Macs or `/macs`:
1. **On this network:** Macs with Remote Login on, looked for only while the card is open. macOS asks once whether
   Workdeck may use the local network. This Mac and those added are left out.
2. **From your SSH config:** its hosts without wildcards, `Include` followed.
3. **Not in the list:** an invitation, or `user@host`, in one field.

**Signing in, once.** Workdeck first tries the user's own SSH keys; when one opens the Mac, no password is asked. Else
name and password; the password goes to `ssh` when it asks, never into an argument, an environment variable or a file,
and is dropped when the card closes. Over that login `workdeck remote pair` is run by its full path in `/Applications`,
or by `~/.local/bin/workdeck`; it gets this Mac's ID, name and public key on standard input, and the app there adds the
key's line to `~/.ssh/authorized_keys`. `remote pair` waits for them for ten minutes at most. Pairing starts the app there
when it does not run. The Mac is added only once a connection with the new key has worked; if that fails, or
Workdeck there quits meanwhile, the line is taken out again, and the card says "Mac mini does not take keys for this
user." *(my call)*

Workdeck there asks its own `sshd` for the host's keys over the loopback (`ssh-keyscan`). That also tells whether Remote
Login is on, and has macOS make the keys on a Mac that no one has connected to yet. Only a key that is in
`/etc/ssh` too counts, as any user of a Mac may listen on that port while Remote Login is off; with none it reads as off.

**The Mac's own key** is taken on trust at a first sign-in by password or `user@host`, unless `~/.ssh/known_hosts` knows
it, in which case it must match. The card says to do this only on a network you trust. What the user's SSH configuration
says of host keys holds, for the password too: their `UserKnownHostsFile`, `GlobalKnownHostsFile`, `KnownHostsCommand`,
`RevokedHostKeys` and `StrictHostKeyChecking yes`. With the last a new key is refused, and the card says how to make it
known. When Workdeck there cannot name its keys, the one this sign-in took counts, or those the user's files have for it
(`ssh-keygen -F`); with none it is not added.

**One that is in the list** is known by a key kept here, never by its ID alone: without one in common it is refused ("Mac
mini is already here with a different key. …"), and the link that adds it anew has to prove such a key. When it only was
not reached, it is tried at once where this sign-in found it: "Mac mini is already here. It is tried again at this address,
which is kept once it works." Until a link came over it nothing that is stored changes. Then it takes the place of the
address the Mac was added at only when the Mac does not name it itself, so a name for the way in from outside is not lost
to an address at home.

**An invitation** is made there (Settings → Macs → Invite Another Mac…, `/macs`, `workdeck macs invite`). It holds the
Mac's addresses, user name and host key, and a key of its own made for it, good for 10 minutes and for one use. There it
is a line in `authorized_keys` that can only run the pairing and that `sshd` itself refuses after its time. The app
removes it at its use, its end, Cancel Invitation, and at launch. Line breaks and spaces in a pasted one are ignored.
Copied, it is marked as a secret for clipboard managers *(my call)*.

**The errors** are 0B′'s lines, word for word, plus: no one logged in there (the command's text), "macOS keeps Workdeck
from this network. Allow it in System Settings → Privacy & Security → Local Network." with a button, "This is this
Mac.", and "Mac mini is already here." *(my call)*. What was typed stays, the password too. When a Mac that let the key in
could not be saved here and did not say that it took the key out again, the card and the command say that it stays there.

**There**, the notch says "MacBook Pro connected / it sees this Mac's chats · Settings" when a new Mac was added, not at
every reconnect *(my call)*.

**One way.** This Mac sees that one. For the other way round it is added there.

**In the terminal** (0S): `/macs` and `workdeck macs`, `macs invite` (piped: the invitation alone), `macs add` (asks for
the invitation or `user@host` without showing it, then for name and password), `macs remove NAME` (asks y/N). All of it
goes through the app here, as `/settings` does. With no one logged in at the Mac's screen the command says so.

**Removing** (0H). From here: the link ends, the Mac there is asked to drop this one's key, and its chats leave the
window. When it is offline the card says that the key stays there until it is removed in that Mac's Settings → Macs.
From there: Remove… takes the line out and ends the link and every terminal of that Mac within a second. The first
drawing's Pause is dropped *(my call)*: removing and inviting again takes a minute.

## 6. In Control Room (0P, 0Q)

**The list.** Other Macs' chats stand in the same repository groups, grouped by the repository's name as today. A chat
there starts its second line with its Mac: "Mac mini · …". Below everything the **Macs** section: this Mac and each
other one, with how many chats, an orange "1 waits", or gray "offline · 18:04". A click on one opens a menu: Try Now,
Settings…, Remove… *(my call)*. Without other Macs the section is only "Add a Mac…" *(my call)*.

**The feed.** Everyone's has all Macs' messages in the order of their times. Chats there have the Mac's name after the
project in the header ("api-server · Claude · work · Mac mini"). Clocks are not corrected *(my call)*: Macs keep theirs.
Words, prompts and titles are held in memory only, as this Mac's own; closing the window drops all but the state.

**A chat's identity** is its Mac and its session ID: a copied home folder gives two Macs a chat with the same ID, and
they stay two chats.

**Offline** (0Q). The Mac's row turns gray with the time of the last contact. Its chats leave the list, ended ones too.
A pane with one keeps its last screen, dimmed, with "Mac mini is offline. This is its screen at 19:52."; it keeps its
place and gives up the keyboard; the automatic filling takes it for neither empty nor ended, Open may take it *(my
call)*. The feed says "Mac mini went offline · 19:52", keeps what was read, and has the bar with Try Now in the field's
place. Back online, the panes attach again by themselves.

**At the window's opening** a pane kept for a chat there says "Connecting to Mac mini…" until that Mac's first state;
then it attaches, or empties if the chat is gone.

## 7. Working in a chat there

- **Terminals.** A pane runs `ssh` on the open connection instead of the tmux client; everything else of the pane is as
  it is (keys, mouse, wheel, copying, zoom, ⌥1–6). The pane's header has the Mac's name in a frame. The automatic
  filling treats all Macs' chats alike: who needs you first, then the latest.
- **No pane free for it:** it stays in the list with its feed; nothing opens in Terminal, here or there, and the cards
  say "No pane is free: it will be in the list." *(my call)*
- **A chat outside Workdeck's tmux** is read-only here, as today.
- **Messages.** The field, the `@` picker (with the Mac's name) and `@all`, which reaches the chats of every connected
  Mac *(my call)*. The app there writes, one message at a time, whoever asks: its own window or this one. "Not sent:"
  has today's reasons plus "Mac mini is offline".
- **Quick answers**, read from the screen there: the same menus and marks.
- **×** asks and ends as for a chat here.
- **A chat at its limit** can move to another account of *that* Mac, with 0F's card.
- **Ended and past chats** of a connected Mac can be continued there: from Ended, from the feed's bar, and in the pane
  picker, where they carry the Mac's name *(my call)*. All the checks run there.

## 8. New chat on another Mac (0T)

The card's MAC row now stands above PROJECT, as the projects are the Mac's *(my call)*. It has this Mac and every added
one: its name and "5 chats", or "offline", which cannot be picked. It scrolls sideways past three. "Add a Mac…" stands
at the row's title, and takes the place of today's "Coming soon" while there is none. ⌘N picks this Mac; **+** beside a
repository the one its latest chat ran on *(my call)*.

Picking a Mac reads its projects, agents, versions, accounts, branches and who works where from there; the picks made by
then are kept where that Mac has them. A folder without a chat yet is reached by typing its path in "Find a project",
starting with `/` or `~`: "Use this folder" appears if it exists there *(my call)*; the folder panel is for this Mac
only. The start runs there as one request: its checks, worktree, checkout and errors are that Mac's, in the same words.
The pane here is kept for it. If the connection breaks meanwhile, the card says that the chat may start there without
it.

## 9. The notch and the limits (0R)

**Sessions.** Other Macs' chats follow this Mac's, each project line with the Mac: "api-server · Mac mini". Today's
three rows stay this Mac's; up to three more are the other Macs', those that need you first, then the latest; the rest
are counted *(my call)*. Their rows show what local ones do. The working count and "With sessions" take them in. The
closed notch's percent goes by this Mac's chats, and by the others' only while none is open here *(my call)*. A click on
a chat there opens Control Room with it in a pane, or its feed when it is not in Workdeck's tmux *(my call)*.

**Alerts** for chats there go by this Mac's settings and carry the Mac's name. The first state after launch alerts
nothing. After a break one alert tells of all that wait and did not before: "2 chats need you / Mac mini is back
online"; what finished meanwhile is in the feed only *(my call)*. The Mac there alerts on its own screen as always.

**One account, once.** A limit belongs to the account. Two accounts are one when their IDs are: for Claude Code the
account's and the organization's (a missing organization on one side counts as the same one), for Codex the email and
the plan, compared as a hash. Then the newer figures count, window by window; the name is this Mac's, in the other Mac's
chat rows too; and a threshold warns once. An account only there shows as "team · Mac mini", on two others "team · Mac
mini +1". One whose owner is not known stands alone with its Mac's name. The merged figures are used wherever this Mac
shows limits, the cards included; the snapshot files stay this Mac's own. While a Mac is offline its last figures stay
until their window resets *(my call)*.

**Only this Mac's:** keeping it awake while chats work, Statistics and the weekly recap, the popover's rows, the refresh
button.

## 10. Settings → Macs

Below Notch *(my call)*: **Macs you see** (name, state, Workdeck's version, Rename, Remove…) and Add a Mac…; **Macs that
see this one** ("connected now" or since when not, Remove…) and Invite Another Mac…, with 0B′'s texts. While Remote
Login is off, its line and Open Sharing…. The list of Macs that see this one *is* the lines Workdeck wrote to
`authorized_keys`, so a line deleted by hand is gone here too *(my call)*. A Mac that says another
name as it links gets that one, once a minute at most.

## 11. Security and privacy

- **What adding a Mac gives.** Whoever has the key can read this user's chats and write to their agents, and an agent
  can run commands: it is as good as this user's login. `restrict` keeps the key from everything else (a shell, files,
  forwarding) and makes Remove complete; it does not make the key harmless. The docs and the Invite text say it plainly.
- **Keys and files here:** `~/Library/Application Support/Workdeck/Macs/` (0700): this Mac's private key without a
  passphrase (0600, as `ssh` needs it; left out of backups), and `macs.json` with names, IDs, users, addresses and host
  keys. Nothing of a chat.
- **There:** Workdeck writes only its own marked lines in `~/.ssh/authorized_keys`, refuses a key that is on any other
  line there (the user's own login would run Workdeck and nothing else), keeps every other byte, the file's
  and folder's permissions as `sshd` wants them, and corrects its lines at launch when the app has moved.
- **The app's socket** gets requests for pairing, the link, `attach` and `/macs`. The peer is still the signed command
  and nothing else. `link` and `attach` need an ID and a key that have a line in `authorized_keys`; messages are a closed list,
  a name or path in one is checked as if typed by a stranger, and nothing in one is ever a command to run. Any program of
  the same user could start the command itself; it gains nothing it could not do with tmux and the transcripts already.
  At most 8 Macs' links, one each, and 10 terminals on each. This gets a security review of its own before the first
  install.
- **Words over the network.** Titles go to a Mac that sees this one all the time, for its notch; words, prompts, waiting
  calls, messages and screens only while Control Room is open there; all of it over SSH only. The rules hold on both
  sides: memory only, never logged, stored, in a `description`, Copy Diagnostics, the feedback attachment, `recap.json`
  or a process argument (of a chat, `ssh` is given its session's name and nothing else). Passwords and invitations
  likewise. The log and Copy Diagnostics name states, versions and counts, no Mac's name, user or address.
- **A work Mac:** its chats' words show on the Mac that sees it. The docs say to ask the company first.
- `docs/install.md`'s list of network calls gets this one; nothing connects before a Mac is added, and the network is
  looked at only while Add a Mac is open.

## 12. Order and verification

Three plans, each ending in something the user can install and try:
1. **Link and adding:** IDs, keys, `workdeck remote`, the messages, reconnecting, the card, Settings, the terminal,
   Remove. To see: Macs connect, drop and come back.
2. **Seeing:** list, feed, words, offline, notch, alerts, limits.
3. **Working:** terminals, messages, answers, ×, new, past and limited chats.

**Without a second Mac.** The tests use fakes for the link on both sides, and the two sides joined in memory. `make
verify-macs` (opt-in, like `make verify-screens`) runs the real thing on one Mac: an `sshd` of its own on a high port, a
temporary home, a private tmux server, scripted chats; adding, an invitation used twice and too late, a wrong host key,
a cut connection in the middle of a message, an attached terminal whose link ends, a host entry with a key of its own.
It never touches Remote Login, `~/.ssh`, the user's tmux or a real account. For the user's own check a second macOS user
on this Mac plays the other one, logged in by fast user switching, with Workdeck opened there before switching back (it
cannot be started for a user who is not at the screen). A real Mac mini comes last, for what this cannot show: sleep,
leaving the network, VPN, the local network prompt. `docs/testing.md` gets the list.

**To check first, in plan 1:** that macOS counts `ssh` started by the app as Workdeck's for the local network
permission, and what `ssh` says when it is refused; that the app there is not slowed by App Nap while a Mac is
connected; that a second user's app answers while another user is at the screen; that a Mac fresh from the box has its
host keys after the loopback look.

**Docs:** `docs/control-room.md`, `docs/cli.md`, `docs/install.md` (setup, privacy), `README.md`, `CHANGELOG.md`,
`CLAUDE.md`.

## 13. Left to the builder

The message types and names; how the password reaches `ssh` within §5's rule; the invitation's encoding (0S shows about
190 characters); how the window's controllers take chats of several Macs, as long as §6's identity holds; how Control
Room's data part is split from its window; the texts' exact widths where a Mac's name is long.