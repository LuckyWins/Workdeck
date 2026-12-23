# Workdeck — Control Room, Part 2: The Terminal Grid

**Status:** Implemented, 2026-12-16 (plan values: the list goes to its rail below a window width of 1130 pt; line spacing 1.5 through SwiftTerm's `lineSpacing`; `-skipPackagePluginValidation` on every `xcodebuild` for SwiftTerm's build tool plugin). `TODO.md` item 22. Branch `feature/control-room` (every Control Room part lands there; the
merge into `develop` is the user's call).

## 1. Intent

Part 1 (`specs/2026-12-15-control-room-1-window-design.md`) gave Control Room its window, the list of live chats and the
read-only feed. Part 2 puts the chats' live terminals in the middle of the window, as the design drew it: a grid of
panes, each a real terminal of one chat in Workdeck's tmux, which the user watches and types into.

The user (2026-12-16): a pane "is a live terminal; I can answer there too if need be". In theory they work with a chat
in one place only, the grid, but now and then the same chat is also open in a Terminal tab.

**Reference: the design canvas, not a reinvention (the user, 2026-12-16: in part 1 the look was invented anew and did
not match what we had drawn).** The user's private canvas "Workdeck Control Room — window concepts" (kept out of the
repository) is the reference for both the arrangement and the look:
- artboard **0** "Control Room — one screen (chats, terminals, chat panel)": the window as a whole;
- artboard **2A** "Terminals grid": the grid and its panes;
- artboard **0G** "Show another chat in a pane": the pane picker.

Where 0 and 2A differ, 0 wins (it is the combined screen; 2A was the grid on its own), except for the pane's header,
which takes 2A's fuller form (§5). Every detail the artboards leave open is marked *(my call)*.

**Goals**
- The window of artboard 0: the list on the left, the grid in the middle, the feed on the right.
- Panes that behave as Terminal does for the chat in them: its screen live, colors, typing, Esc, scrolling back, copy
  and paste, resizing.
- Placing chats in panes by dragging them from the list or with the pane picker; the grid keeps them across launches.
- Never losing sight of a chat that needs you: the grid's header counts the ones off screen, ⌥N goes to them.
- While the window is open, a chat in Workdeck's tmux opens in the grid rather than in Terminal (§7a).

**Non-goals (later parts)**
- The feed's message field and its answering capsules (part 3).
- "New chat here…" in the pane picker (it opens 0C, part 4); the other dialogs (part 4).
- Panes of chats on other Macs, and the Mac's name in a pane's header (part 5).
- The canvas's other terminal views (2B focus and a live rail, 2C a board by state): not picked.
- Demo mode, screenshots, the README and the landing page (as in part 1).

**Anti-goals**
- Storing what a terminal shows anywhere: a pane's screen and scrollback live in memory while it shows (§9).
- Disturbing the user's own terminals: Workdeck never kills a chat's tmux session, never detaches another client, never
  changes the tmux server's settings for the grid.
- Typing into a chat the user did not pick: keys go only to the focused pane.

## 2. Approaches

The core of part 2 is a terminal inside Workdeck's window. Three ways were weighed (the user picked A, 2026-12-16):

- **A. SwiftTerm (picked).** An MIT-licensed VT100/xterm emulator for Swift with an AppKit view that runs a process in a
  pseudo-terminal (`LocalProcessTerminalView`). Each pane runs a tmux client attached to its chat's session. A real
  terminal (colors, box drawing, wide characters, mouse, selection) for a moderate amount of work. Costs a third-party
  dependency, agreed by the user (CLAUDE.md's exceptions gain it). Its last tagged release found was 1.2.1 (2023) while
  `main` builds with Swift 6.3 (July 2026): the plan pins the newest release that builds, or a `main` revision if none
  does, and says which.
- **B. An emulator of Workdeck's own.** No dependency, but weeks of work and a long tail of mistakes with Claude Code's
  and Codex's screens (true color, box drawing, wide characters, cursor movement). Rejected.
- **C. A mirror through tmux.** Snapshots of the pane (`tmux capture-pane`) about ten times a second, keys sent with
  `tmux send-keys`. No dependency, but not a terminal: ~0.1 s lag, no real cursor, selection or composed input, and
  dozens of tmux runs a second for a full grid. Rejected: the user wants a live terminal.

## 3. The Window (artboard 0)

- **Three columns:** the list (as part 1, 256 pt in 0; its rail stays), the grid (takes the rest), the feed (368 pt in 0).
  The feed is part 1's feed, moved from the middle to the right column, with its header and `All` unchanged; its bubbles
  keep "at most 85 % of the feed's width", now of 368 pt.
- **Size:** the window opens at artboard 0's size, about 1400 × 900 *(my call: the part 1 default of 1000 × 680 leaves the
  grid no room)*. Narrower, the list goes to its rail first *(my call)*; the minimum width is the rail, one pane of 480 pt
  and the feed.
- The toolbar keeps part 1's buttons (the list's collapse, Needs you).

## 4. The Grid (artboards 0 and 2A)

- **Header (0):** "Terminals", then "N of M on screen" (M: the chats that can be shown, §6), then, when some need you
  off screen, "· +K waiting off screen" in orange; on the trailing side the layout switch, a segmented capsule
  `2×2 · 1 + 2 · 3×2`.
- **Layouts:** `2×2` four panes; `1 + 2` one tall pane on the left and two on the right; `3×2` six panes, three across
  and two down. Slots are numbered 1–6 in reading order (in `1 + 2`: the tall one 1, then 2 and 3).
- **Changing the layout** keeps each chat in its slot; going to fewer slots keeps the chats of the slots that remain and
  remembers the others' places for going back *(my call)*.
- **Zoom (⌥Z, the pane's ⤢):** the focused pane takes the whole grid; again restores the layout.
- **Shortcuts line (2A, under the grid):** `⌥1–4 focus a pane · ⌥Z zoom · ⌥N next that needs you · ⌘0 chat list`, with
  `⌥1–6` in `3×2`. 2A's trailing note ("Panes on other Macs open over SSH…") waits for part 5.

## 5. A Pane (2A)

- **A pane shows a tmux session, not a chat** *(my call, after the builder check)*: after `/clear` or `/resume` in Claude
  Code, or `/new` in Codex, the same process goes on in the same session under a new chat ID, and the pane stays live.
  Its header follows the chat that runs there now (matched by pane process, as part 1's tmux mark is): the newest live
  one when Codex's app-server leaves two; until a new chat's first prompt makes it a listed chat, "new chat" stands for
  its title.
- **Header (2A):** the slot's number on a small rounded square in the repository's color; the repository in bold;
  "› title" in secondary text, cut first; the account (`main`, `work`, …; Codex shows `codex`) in secondary text, where
  2A drew "M2 · work" *(my call: the Mac's name joins in part 5)*; the state on the trailing side in its color
  (`working` blue, `needs you` and `waiting` orange, `idle` gray, with how long, as 2A's "working 22 min"); the ⤢ button.
- **Border (0, 2A):** the pane that has the keyboard: 2 pt blue; else a chat that needs you: 2 pt orange; otherwise 1 pt
  separator. The artboards also drew a dark orange "waiting" (a Codex chat whose words end with a question); Workdeck
  tracks one such state, "needs you" (`SessionStatus.waiting`: a permission prompt, an `AskUserQuestion`, Codex's
  `PermissionRequest`), so there is one orange *(my call)*. Artboard 0 drew blue around the pane of the chat picked in
  the list; here blue marks the keyboard, which the user chose to keep apart from the pick (§8).
- **Body:** the chat's terminal, SF Mono 11.5 pt (0) with 1.5 line spacing as the artboards draw it *(my call: the
  terminal's own font size setting waits)*; colors follow the window: dark as the artboards (pane `#121214`-like black,
  text light gray), light as Terminal's Basic profile *(my call)*.
- **Empty pane:** "Empty" with "Show a chat…" opening the picker (§7).
- **A pane whose session ended** (its chat's process exited): keeps its last screen, dimmed, with "ended" in its header,
  until another chat is put there.
- **A pane whose tmux client left** (the session was detached from it with `C-\`, or tmux restarted): "Detached — click to
  attach again" over the last screen *(my call)*.

## 6. Which Chats a Pane Can Show

- Only chats running in Workdeck's tmux (part 1's tmux mark: `WorkdeckTmuxController.sessionName(for:)`, by pane
  process). Others (Terminal, iTerm2, VS Code) cannot be shown: their screen is not Workdeck's to read. They stay in the
  list and the feed, are not draggable into the grid and do not appear in the picker *(my call)*.
- One session shows in one pane at most: putting a chat whose session is on screen into another pane swaps the two.
- A chat that started in Workdeck's tmux after the grid was arranged appears in the picker; the grid does not rearrange
  itself (the user approved: chats change only when placed). An empty slot is not filled on its own *(my call)*.

## 7. Placing Chats

- **Drag** a chat row from the list onto a pane: it shows there; if it was in another pane, the two swap. The drag starts
  as the pointer moves, wherever the row was pressed, and the row under the pointer is on a card *(the user, 2026-12-23)*.
- **A click on a chat row** stays part 1's pick: the feed shows that chat; the keyboard stays in the list and no pane
  changes (the user, 2026-12-16: the pick and the pane with the keyboard are two separate things).
- **The pane picker (0G)** opens from a pane header's title (with a ⌄ after it, as 0G draws) and from an empty pane:
  - a popover under the header, titled "Show in pane N", with "now: repository › title" after it;
  - a "Find a chat" field (repository and title);
  - sections: **Waiting for you, not on screen** (orange caption), **Not on screen**, **On screen · swaps places**
    (dimmed, each with its slot number);
  - each row: the repository's tile, "**repository** › title", the state on the trailing side: `asks a question · 3m`
    (orange; needs you on an `AskUserQuestion`), `needs you · 3m` (orange; a command), `working`, `✓ finished` (idle, its
    last turn ended within 10 minutes *(my call)*), `idle 1 h`;
  - at the bottom "Leave pane N empty", and `↑↓ ⏎ · esc`. 0G's "New chat here…" waits for part 4.
  - Part 1's spec put the picker in part 4; it comes in part 2 because the grid cannot be arranged without it (the user,
    2026-12-16).
- **The list (0):** a chat on screen carries its slot number on a small square in the repository's color at the end of
  its row (0 and 2A). 2A also dims the chats not on screen; 0 does not: 0 wins, no dimming *(my call)*.
- **Kept across launches:** the layout and which tmux session sits in which slot (session names, which are chat IDs or
  `<id>-2`…, in `UserDefaults`; no titles). At the next opening a slot whose session is gone is empty.

## 7a. Opening a Chat While the Window Is Open (the user, 2026-12-16: "into the grid")

While Control Room is open, a chat in Workdeck's tmux opens in the grid instead of a Terminal window:
- **Open** (part 1's row button, the feed header's Open, a double-click, Return) and **a click on the chat in the notch**:
  if its session is on screen, its pane takes the keyboard and the window comes forward; if not, it goes into the first
  empty pane; with none empty, the picker opens on the pane that has the keyboard (pane 1 when none has), with this chat
  first and selected, so Return puts it there.
- **A new chat in Workdeck's tmux** (the Chats window, a quick note's hand-off, with "Run Terminal chats in tmux" on): no
  Terminal window; its session goes into the first empty pane, or, with none empty, it is only listed (the grid does not
  rearrange itself, §6).
- Chats outside Workdeck's tmux open as before (their terminal comes forward), and with the window closed everything opens
  as before, in Terminal.
- The entry points: `SessionOpening.open` and `WorkdeckTmuxController.attach` (Open and the notch),
  `WorkdeckTmuxController.run` (new chats); they ask Control Room first while it is open *(the plan shapes how)*.

## 8. Focus and Keys

- **Two separate choices (the user, 2026-12-16):** the chat picked in the list decides what the feed shows; the pane with
  the keyboard (blue border) decides where typing goes. A click in a pane, ⌥1–6 and ⌥N move the keyboard only: the feed
  stays as it was (Everyone, say). The list keeps its ↑↓ and Return while it has the keyboard; they never reach a pane.
- A click in a pane gives it the keyboard; ⌥1–⌥6 give it to pane 1–6. Everything typed goes to that pane's terminal:
  letters, Return, Esc, arrows, Tab, Control keys, ⌘C/⌘V (copy and paste), as in Terminal. Option sends Meta (Esc-prefixed) for
  the agents' key bindings *(my call)*, except the window's shortcuts.
- **The window's shortcuts** are taken before the terminal sees them: ⌥1–6, ⌥Z, ⌥N, ⌘0 *(and part 1's own)*.
- **⌥N:** the focus goes to the next pane, after the focused one in slot order, whose chat needs you; when none on screen
  does but one off screen does, the picker opens for the focused pane with that section first *(my call)*.
- **Scrolling and copying** *(my call, after the builder check)*: the wheel goes to tmux and scrolls the chat's history
  (Workdeck's tmux already has `mouse on`); typing returns to the bottom as tmux does. A drag is the pane's own selection,
  as in Terminal, copied with ⌘C: drags are not sent to tmux. If SwiftTerm cannot send the wheel while keeping drags, a
  plain drag goes to tmux (which copies on release into the clipboard, OSC 52) and ⌥-drag is the pane's own selection;
  the plan says which.
- **A plain click (changed after implementation, user, 2026-12-17)** goes to tmux once it is over, when the chat asks
  for the mouse, so an agent's menu (Claude Code's questions) takes clicks as in a terminal: the pane handles it first,
  then SwiftTerm sends its press and release at the click's cell. A drag, a click that leaves a selection (a double
  click's second click; its first is a plain click) and a click with ⌘, ⌥, ⇧ or ⌃ stay the pane's.
- **A drag (changed after implementation, user, 2026-12-17)** goes to the chat when it tracks the mouse with a button
  held (button-event or any-event tracking, `ESC [ ? 1002 h` or `1003 h`; tmux always asks for one with its mouse on,
  and its `MouseDrag1Pane` hands a drag to a program that takes the mouse): a plain left press, its drag and its release
  go there as SwiftTerm reports them, so Claude Code selects over the whole conversation, scrolls when the drag passes
  the top or bottom edge, and copies on release (`pbcopy`, and tmux's paste buffer). A plain click then reaches the
  chat as it happens, once. Modifiers pressed during that drag are left out of its reports (tmux binds ⌥ and ⌃ drags
  to moving the pane and opening one), and the wheel goes to the chat as SwiftTerm reports it until the button is up.
  **⌥-drag is the pane's own selection** there, as in iTerm2: reporting off while the button is held, a normal
  selection (not SwiftTerm's ⌥ block), copied with ⌘C or the right click's Copy; nothing of it reaches the chat. A
  press with ⌘, ⇧ or ⌃ stays the pane's as before. Over a program that takes no mouse, tmux still asks for
  button-event tracking, so a plain drag reaches tmux, which selects in its copy mode and copies on release (its
  buffer, and OSC 52 to the pane, which writes the pasteboard). A terminal asked only for presses (x10, normal
  tracking) keeps the rule above: a drag is the pane's selection and a plain click goes on to tmux once it is over;
  one asked for no mouse sends nothing.
- The pane takes the size it is drawn at; tmux's `window-size latest` gives the session the size of the client typed in
  last. A chat also open in a Terminal tab shows cut or with empty edges there until typed in again: accepted (the user:
  that is a rare case).

## 9. Privacy

- A pane's screen and scrollback are in memory only while the pane shows, in SwiftTerm's buffer: never stored, logged,
  copied into diagnostics, the feedback attachment or `recap.json`. Closing the window drops them.
- The tmux client's arguments carry the session's name only (a chat ID or `<id>-2`), as `workdeck attach` does; no title
  or text is ever a process argument.
- The slots in `UserDefaults` are session IDs, as `recap.json` keeps them.
- `docs/install.md`'s privacy list gains a line: the terminals of chats in Workdeck's tmux are shown in Control Room,
  held in memory while shown, never stored.

## 10. Lifecycle

- A pane with a chat runs one tmux client: `WorkdeckTmux.clientArguments(tmux, WorkdeckTmux.attach(name:))` (the same
  server, socket `workdeck`, `-N` so it never starts one), in a pseudo-terminal whose size is the pane's, with
  `TERM=xterm-256color` and the app's environment without `TMUX` and `TMUX_TMPDIR`.
- Clients run only while the window is open and the pane shows the chat. Closing the window, emptying a pane or putting
  another chat in it ends that client (its process is terminated, which detaches it; the session and the agent keep
  running).
- The tmux binary and server come from `WorkdeckTmuxController` (part 1's `installedTmux()`); without tmux installed the
  grid shows the setting's text instead of panes (`TmuxSettingText`).
- Nothing is read or run for the grid while the window is closed (part 1's rule).

## 11. Edge Cases

- **No chat in Workdeck's tmux:** empty panes, the header says "0 of 0 on screen", and the empty pane's text points at
  Settings → Run Terminal chats in tmux.
- **The same chat in a Terminal tab too:** both show it; the size follows the last one typed in (§8).
- **A chat ends while shown:** its session ends; the pane keeps the last screen, "ended" (§5).
- **`/clear`, `/resume`, Codex's `/new` in a pane:** the session goes on; the pane stays live and its header follows the
  new chat (§5).
- **A chat continued in a new session** (`<id>-2`): it is another session; the pane of the old one shows "ended" *(my call)*.
- **tmux server restarts:** every client leaves; panes show "Detached — click to attach again".
- **Very small panes** (a 3×2 grid on a small window): the terminal runs at whatever columns fit; no minimum *(my call)*.
- **Sleep and wake, a display change:** clients keep running; the panes redraw at their size.
- **VoiceOver:** each pane is an element named "pane N, repository, title, state"; the terminal's text is SwiftTerm's
  accessibility *(the plan checks what SwiftTerm offers)*.

## 12. Testing

- **Pure:** the grid model (layouts, slots, swaps, the remembered places when the layout shrinks, zoom, focus order, ⌥N),
  the picker's sections, states and search, the header's counts, the persistence round trip, a pane following its
  session's chat across `/clear`, where Open and a new chat go (§7a), the client's arguments and environment.
- **Hosted:** a pane view with a fake process (no tmux) laid out in a window: header, border, empty and ended states.
- **With a real tmux** (skipped when none is installed): a pane attaches to a session started on a test socket (never
  Workdeck's), shows its output, and its process ends when the pane closes, leaving the session running.
- **Manual pass:** `docs/testing.md` gains checks for typing, Esc, colors, scrolling, copy and paste, the picker, drag,
  zoom, ⌥N, the same chat in a Terminal tab, and closing the window.

## 13. Documentation

`docs/control-room.md` (the grid), `CLAUDE.md` (the architecture paragraph; SwiftTerm among the agreed dependencies:
MIT, SPM, the pinned version and rule), `docs/install.md` (privacy), `CHANGELOG.md` (Control Room's Unreleased line),
`TODO.md` item 22 (part 2 done when it is), and SwiftTerm credited in `README.md` beside DynamicNotchKit (the app has no
list of its own; a one-line exception to part 2's README non-goal) *(my call)*.
