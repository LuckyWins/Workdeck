# Workdeck — Control Room: Other Macs

**Status:** Approved by the user 2026-12-23. §12's first plan, the link and adding, is built. **Narrowed on 2026-12-24 at the
user's word:** another Mac's chats stand in the list and the notch and open in a terminal, where they are read and answered;
the chat panel (feed, field, `@`) stays this Mac's own. That dropped their feed, words, messages and quick answers. The
narrowed text was approved the same day. Part 5 of Control Room, its first project; runs on other Macs are a project of
their own, later. Follows the past chats spec (`2026-12-22-control-room-past-chats-design.md`). Branch
`feature/control-room`. Drawn on the private design canvas: artboards 0P (the window), 0Q (a Mac offline), 0R (the notch),
0S (the terminal), 0B and 0B′ (Add a Mac, the other Mac's side), 0T (New chat with Macs, for later), 0H (Remove); where they
show more than this text, the text holds. The canvas's link stays out of the repository. *My call* marks what neither the
user nor an artboard decided. **Here** is the Mac whose Control Room is open, **there** the other one.

## 1. Intent

The user works on several Macs: a MacBook, a Mac mini at home, another in the office, not always on one network. Agents
run on all of them, and today each Mac shows only its own. One list and one notch should tell of all of them, and a chat
there should open in a terminal here.

**Goals**
1. Chats of all Macs in one list by repository, each with its title, its Mac and its state.
2. A chat there that runs in Workdeck's tmux opens in a pane like one here, to be read and answered in it.
3. The notch here tells when a chat there needs you or has finished, with Control Room closed too.
4. A Mac is added without knowing its IP address, in the window or in a terminal.
5. A Mac that sleeps or leaves the network is said to be offline and comes back by itself; its agents work on meanwhile.

**Non-goals:** other Macs' chats in the chat panel: no feed, words, messages, quick answers or `@` of theirs. Later, if
wanted (§8): a new chat on another Mac, continuing an ended one or one at its limit, their accounts' limits here. Also not:
runs on other Macs; other Macs' chats inside `workdeck` (`TODO.md`); Statistics of all Macs; the other Mac's Settings,
accounts, Chats and Instances windows, quick notes or Closed-Lid Mode from here; waking a Mac; reaching one across networks
without a VPN; pictures and files pasted or dropped into a terminal there; opening a `localhost` link of a chat there (it
opens this Mac's `localhost`, as any link would); a Mac without Workdeck; iPhone.

**Anti-goals:** another Mac's titles or screens on this Mac's disk; typing that lands in another chat than the pane says; a
chat ended because a pane here was closed or the link broke; a door on either Mac that stays open after Remove.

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
between the connection and the app there. The app there already has the chats and tmux in the login session. Needs the app
running there, so someone logged in at that Mac.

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
the app open too, so Remove… there ends it: then the client ends, never its session.

**The messages.** One JSON object a line, at most 1 MB. The first line there begins with a fixed marker, and everything
before it is dropped. Then both say hello: the Mac's ID, its name, model and chip, Workdeck's version, the range of link
versions it speaks, its addresses and host keys, eight of each at most.
- **There → here, by itself:** the *state*, whole: live chats as that Mac's own notch has them (status and since when,
  title, project, account, tmux session, the running step with its line counts, subagents, what a "finished" alert goes
  by) and whether tmux and the session hooks are there. A changed status goes at once, steps at most once a second *(my
  call)*. Whole and small, so nothing missed leaves a stale chat.
- **On request:** forget me.

**Blank chats** go too (2026-12-24): one after a start, a resume or a `/clear`, before its first prompt, marked as blank, with
its project, account, tmux session and times only. A pane here keeps its place by it; the list, the notch and its alerts
leave it out, the picker and the counts unless a pane has it.

**What is read there.** Nothing more than that Mac's notch has anyway, whether Control Room is open here or not. No event,
transcript or screen is read for this Mac; a terminal carries its own screen.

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

**The list.** Other Macs' live chats stand in the same repository groups, grouped by the repository's name as today. A chat
there starts its second line with its Mac: "Mac mini · …", then what its step or state says; there is no preview of words.
Ended chats of other Macs are not listed *(my call)*. Below everything the **Macs** section: this Mac and each other one,
with how many chats, an orange "1 waits", or gray "offline · 18:04". A click on one opens a menu: Try Now, Settings…,
Remove… *(my call)*. Without other Macs the section is only "Add a Mac…" *(my call)*.

**Opening one.** A click on a chat there opens its terminal at once, as Return, a double-click and Open do, and a drag
places it: the chat panel has nothing to show of it *(my call)*. The row is highlighted, ↑↓ pass over it as over any other
without opening it, and meanwhile the chat panel shows Everyone. A chat outside Workdeck's tmux only gets the highlight and
says why on hover: "Not in Workdeck's tmux on Mac mini, so it can't be opened here." *(my call)*

**The chat panel** is this Mac's: Everyone, the field, the `@` picker and `@all` know no other Mac's chat.

**A chat's identity** is its Mac and its session ID: a copied home folder gives two Macs a chat with the same ID, and
they stay two chats.

**Offline** (0Q). The Mac's row turns gray with the time of the last contact. Its chats leave the list. A pane with one
keeps its last screen, dimmed, with "Mac mini is offline. This is its screen at 19:52." and Try Now; it keeps its place and
gives up the keyboard; the automatic filling takes it for neither empty nor ended, Open may take it *(my call)*. Back
online, the panes attach again by themselves and leave the keyboard where it is.

**At the window's opening** a pane kept for a chat there says "Connecting to Mac mini…" until that Mac's first state;
then it attaches, or empties if the chat is gone. Only the Mac's ID and the session's name are stored for it.

## 7. A terminal of another Mac

- A pane runs `ssh` on the open connection instead of the tmux client; everything else of the pane is as it is (keys,
  mouse, wheel, copying, zoom, ⌥1–6, sizes). The pane's header has the Mac's name in a frame.
- The automatic filling treats all Macs' chats alike: who needs you first, then the latest. The pane picker lists them with
  their Mac's name.
- **No pane free for it:** it stays in the list; nothing opens in Terminal, here or there *(my call)*.
- **×** takes the terminal away here at once and asks nothing; the chat works on there *(my call)*. Its tooltip says so:
  "Close here. The chat goes on on Mac mini."
- The chat is also open on that Mac: tmux gives it the size of the screen last typed in, as with a Terminal tab today.

## 8. Later, if wanted

Drawn or thought through, and dropped from this project on 2026-12-24: a new chat on another Mac (0T), continuing ended
chats there, moving one at its limit to another account of its Mac, ending one from here, and its accounts' limits in this
notch, where one account on two Macs would have to count once (0R). Each would be asked of the app there as one request that
runs there as a whole, sent once and asked about after a break. Git has the former text (`e95f0ad`).

## 9. The notch (0R)

**Sessions.** Other Macs' chats follow this Mac's, each project line with the Mac: "api-server · Mac mini". Today's
three rows stay this Mac's; up to three more are the other Macs', those that need you first, then the latest; the rest
are counted *(my call)*. Their rows show what local ones do. The working count and "With sessions" take them in. A click on
a chat there opens Control Room with it in a pane; one outside Workdeck's tmux is highlighted in the list *(my call)*.

**Alerts** for chats there go by this Mac's settings and carry the Mac's name. The first state after launch alerts
nothing. A Mac gives ten alerts at once at most, then one every 30 seconds, so the notch closes between them;
"needs you" goes first and has the last three of the ten to itself; what is over that is dropped. After a break
one alert tells of all that wait and did not before: "2 chats need you / Mac mini is back online"; what finished meanwhile is not told *(my call)*. The Mac there alerts on its own screen as always.

**Only this Mac's:** the limits, keeping it awake while chats work, Statistics and the weekly recap, the popover's rows.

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
- **What goes over the network.** Titles and states go to a Mac that sees this one all the time, for its notch; a chat's
  screen and what is typed only while a pane there shows it; all of it over SSH only. The rules hold on both sides: memory
  only, never logged, stored, in a `description`, Copy Diagnostics, the feedback attachment, `recap.json` or a process
  argument (of a chat, `ssh` is given its session's name and nothing else). Passwords and invitations likewise. The log and
  Copy Diagnostics name states, versions and counts, no Mac's name, user or address.

- **A work Mac:** its chats' titles and screens show on the Mac that sees it. The docs say to ask the company first.
- `docs/install.md`'s list of network calls gets this one; nothing connects before a Mac is added, and the network is
  looked at only while Add a Mac is open.

## 12. Order and verification

Two plans, each ending in something the user can install and try:
1. **Link and adding:** IDs, keys, `workdeck remote`, the messages, reconnecting, the card, Settings, the terminal,
   Remove. To see: Macs connect, drop and come back.
2. **List and terminals:** the state, the list, panes, offline, the notch and its alerts.

**Without a second Mac.** The tests use fakes for the link on both sides, and the two sides joined in memory. `make
verify-macs` (opt-in, like `make verify-screens`) runs the real thing on one Mac: an `sshd` of its own on a high port, a
temporary home, a private tmux server, scripted chats; adding, an invitation used twice and too late, a wrong host key,
an attached terminal whose link ends or whose key is removed, a host entry with a key of its own.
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
190 characters); how the window's controllers take chats of several Macs, as long as §6's identity holds; the texts' exact widths where a Mac's name is long.