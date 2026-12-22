# Workdeck — Control Room, Part 2b: The Grid Fills Itself

**Status:** Implemented, 2026-12-17 (plan values: the list goes to its rail on its own, with the chat panel hidden, only below 762 pt (1130 minus the panel's 368), which is under the window's minimum, so effectively only by ⌘0; the shortcuts line gains `⌥⌘0 chat panel` and drops trailing entries whole at narrow widths; the pin of an automatic pane takes no room until hovered). `TODO.md` item 22. Branch `feature/control-room` (every Control Room part lands there;
the merge into `develop` is the user's call). Builds on part 2, `specs/2026-12-16-control-room-2-terminals-design.md`,
and changes its §4, §6, §7 and §7a where this document says so.

## 1. Intent

The user tried part 2's grid and asked for four things (2026-12-16):
- the grid shows the current chats on its own, up to as many as the layout has panes, instead of each being picked by
  hand;
- a layout for two chats: "often there are just 2, and here the smallest has 3";
- the working line at the bottom of the chat panel without the project's name, since the panel is narrow;
- the chat panel on the right collapses like the list on the left.

Their rule for the first: "don't touch my arrangement if I set it myself". The grid fills only what the user has not
set.

**Non-goals:** more than six panes (the user: "six is probably not needed"); a layout that changes on its own with the
number of chats (the user: "no, I change it myself"); a strip left when the chat panel is hidden (the user: "let it
disappear entirely, the border is enough").

**Reference:** the design canvas (kept out of the repository): artboards **0**, **2A** and **0G** as in part 2, and the
new artboard **0I** "The grid fills itself · 2×1 · chat panel hidden", drawn for this part: the pin in a pane's header,
a pinned empty pane, the layout switch with `2×1`, the chat panel's button and the window with the panel hidden.

## 2. Approaches

- **A. The pin lives in the grid (chosen by the user).** `ControlRoomGrid` gains a pinned mark per slot; one pure
  function decides which chat goes into which unpinned pane from the live chats, which need you, the keyboard and the
  zoom; the controller calls it after each tmux read and each refresh. Only pinned panes are stored *(all since 2026-12-22, §9)*.
- B. Automatic panes as a layer over the grid: the grid keeps pinned panes only, another object the automatic ones.
  Two sources for "what is in pane 3"; swaps, drops and the picker would have to know both.
- C. Lay the grid out afresh from the list's order each time: chats would jump on every change of activity. Dropped.

## 3. Pinned and Automatic Panes

- **A pane is pinned** when the user set it:
  - a chat placed from the picker (0G) or dropped from the list;
  - "Leave pane N empty" (a pinned empty pane);
  - a chat placed by Open, a click on the chat in the notch or Return in the list (§6);
  - the pin in the pane's header clicked on an automatic pane.
- **The pin belongs to the pane, not the chat.** A placement pins its target pane; when it swaps two panes the other
  pane keeps its own state *(my call)*.
- **Every other pane is automatic.**
- **Header (0I):** a pin between the state and ⤢. On a pinned pane it is filled, in the primary color; on an automatic
  one it is an outline, shown while the pointer is over the header *(my call: 0I draws it faint)*. Help: "Pinned: the
  grid keeps this pane as you set it. Click to unpin" / "Pin: keep this chat here". VoiceOver: "Unpin pane N" / "Pin
  pane N".
- **Unpinning** leaves the chat where it is: the pane becomes automatic, and its chat stays until §4 moves it.
- **A pinned empty pane (0I):** the empty pane's header with its filled pin; "Kept empty" over "Show a chat…".
  Unpinned, it says "Empty" as in part 2 and fills when a chat comes.
- **A pinned pane whose chat ended** keeps its last screen, dimmed with "ended" (part 2 §5); nothing replaces it.

## 4. How Automatic Panes Fill

One pure function, run while the window is open, after the first tmux read (part 2's `mayAttach` rule), after every
tmux read and every refresh of the chats' states:

- **Candidates:** the chats in Workdeck's tmux (part 2 §6) that are not in any slot, shown or remembered (a slot past
  the layout's count; one chat sits in one slot at most). Those that need you come first, then the rest; each group in
  the list's order (latest activity first).
- **Fill:** each shown automatic pane that is empty, or whose chat ended (its client ended and its session is gone,
  part 2's R17), takes the next candidate, in slot order.
- **Give way:** while a candidate needs you and no pane is free, the automatic pane whose chat is idle (not working,
  not needing you), the one active longest ago, takes it. Never the pane with the keyboard, never the zoomed pane, and
  never a pane whose session has no chat yet (the gap after `/clear`) *(my call)*. When no pane can give way the header
  says "· +K waiting off screen" as in part 2, and ⌥N opens the picker.
- **Nothing else moves a chat:** a chat in an automatic pane stays there until it ends or gives way; chats never move
  from one pane to another on their own; a pinned pane is never touched.
- **Layouts:** going to a smaller layout forgets the automatic panes that are no longer shown (pinned ones are
  remembered, as part 2 does); a larger one fills its new automatic panes *(my call)*.
- **Opening the window:** each chat that still runs is back in its pane, an automatic one too *(changed 2026-12-22, the
  user: after a restart the panes had other numbers though nothing had changed; before, automatic panes started empty)*;
  automatic panes whose chat is gone fill from the candidates. A pinned slot whose session is gone at the opening (part
  2's prune) becomes an empty automatic pane, not a pinned empty one *(my call: the user did not ask for that empty
  pane)*.

## 5. A Layout for Two Chats

- **`2×1`:** two panes side by side, the full height of the grid; slots 1 and 2. Raw value `2x1`, label `2×1`.
- **The layout switch (0I):** `2×1 · 1 + 2 · 2×2 · 3×2`, by the number of panes. Artboard 0 drew
  `2×2 · 1 + 2 · 3×2`, without a two-pane layout; the order by count is my call, put to the user with the approaches.
  The default stays `2×2`.
- **Shortcuts line:** `⌥1–2` in `2×1`; ⌥3–⌥6 are taken there and do nothing, as ⌥5–⌥6 in `2×2`.

## 6. Opening a Chat While the Window Is Open (part 2 §7a, changed)

- **Open, the notch, Return:** a chat whose session is on screen: its pane takes the keyboard (unchanged). Otherwise it
  goes, in this order, into an empty automatic pane, an automatic pane whose chat ended, the idle automatic pane active
  longest ago, the working automatic pane active longest ago; never a pane whose chat needs you or the pane with the
  keyboard *(my call)*. The pane is then pinned and takes the keyboard. With no such pane, the picker opens on the pane
  with the keyboard, as in part 2.
- **A new chat in Workdeck's tmux** (the Chats window, a quick note's hand-off): into the first empty automatic pane,
  else the first automatic pane whose chat ended; the pane stays automatic. With none it waits in the list, like any
  candidate. Part 2's R25 also took a pinned pane whose chat ended; it no longer does.
- **Changed 2026-12-18** (found in real use: with every pane pinned a new chat showed nowhere): when no automatic pane
  can take a chat, Open and a new chat take a shown pinned pane the user left empty or whose chat ended, which stays
  pinned; never one showing a chat. With no pane at all the grid does not show the chat and it opens in Terminal as
  with the window closed; the picker no longer opens for it and nothing only waits in the list. A pinned pane stored
  empty counts as left empty only when `controlRoom.grid.keptEmpty` lists it. Ruling C49: Open's order is an empty
  automatic pane, an ended automatic pane, a pinned pane left empty or ended, the idlest automatic, the quietest working
  automatic (no chat is displaced while a pinned pane is free); a new chat's is an empty automatic, an ended automatic,
  then a pinned pane left empty or ended. A pane on screen whose client ended (detached or ended) attaches again when
  its session is opened or started anew.

## 7. Hiding the Chat Panel

- **Button (0I):** in the toolbar's trailing end, after Needs you: `sidebar.right`, help "Hide the chat panel (⌥⌘0)" /
  "Show the chat panel (⌥⌘0)" *(my call: the list's button is in the toolbar's leading end, so this one mirrors it; 0I
  draws the toolbar's row the window has)*. **⌥⌘0** toggles it too: a command key, so it comes before the terminal as ⌘0
  does.
- **Hidden:** the panel disappears entirely and the grid takes its width. Nothing stays in its place.
- **Needs you (changed after implementation, user, 2026-12-17):** the feed's filter shows in the toolbar only while
  the panel shows, as Xcode's inspector buttons go with the inspector, and as an icon (Mail's filter symbol, filled while
  on) instead of the text button, which was too large; the panel's button stays alone at the trailing end.
- **The list's rail:** while the panel is hidden the list goes to its rail only by ⌘0 or its button: the width at which
  it goes on its own (1130 pt) counts the panel, so without it that width is under the window's minimum *(my call)*. The
  window's minimum width (940 pt) stays.
- **While hidden** a click on a list row still picks it (the panel shows that chat when it comes back); Needs you still
  filters the list *(my call)*.
- **Kept:** whether the panel is hidden, in `UserDefaults` (`controlRoom.chatPanelHidden`), like the grid's layout
  *(my call: someone who hides it for room wants it hidden next time)*.

## 8. The Working Line

Everyone's working line names chats without their project: `Review screen is working`, `Review screen and Docs pass are
working`, `A, B and 2 more are working`; a chat with no title of its own shows its project's name, as now. VoiceOver keeps
the project: "Review screen in Workdeck is working".

## 9. Storage

- `controlRoom.grid.slots`: the session names of all panes, automatic ones too since 2026-12-22 (they were saved empty
  before). Unchanged key and form; an older build loads them as automatic panes.
- `controlRoom.grid.pinned` (new): the pinned slots' numbers, pinned empty ones included.
- **Migration:** with no `controlRoom.grid.pinned`, every saved slot with a session is pinned: part 2 placed every chat
  by hand.
- No titles, as in part 2 §9. Nothing else is stored.

## 10. Edge Cases

- **More chats than automatic panes, none needing you:** the extra ones wait in the list; nothing rotates.
- **Several chats need you at once off screen:** each takes the next idle automatic pane, one per pane, in §4's order.
- **Every pane pinned:** nothing fills; Open and a new chat take a pinned pane left empty or ended, else open in Terminal (§6, changed 2026-12-18).
- **The chat with the keyboard ends in an automatic pane:** the pane gives up the keyboard (part 2) and then fills.
- **Zoomed:** the zoomed pane never changes on its own; the hidden panes fill as usual.
- **No tmux, or no chat in it:** as part 2 §11.
- **The same chat pinned in a remembered slot** (past the layout's count) is not a candidate for a shown automatic pane
  (§4): it shows again when the layout grows.

## 11. Testing

- The fill function (pure): fills empty and ended automatic panes in order; needs-you first; gives way only from an
  idle automatic pane, the one active longest ago, never the keyboard's, the zoomed one or one without a chat; never
  touches a pinned pane; never moves a chat between panes; a remembered pinned chat is not a candidate; a smaller layout
  forgets hidden automatic panes.
- The grid model: pinning on place, drop, "Leave pane N empty"; a swap pins only the target; unpin keeps the chat;
  storage and the migration.
- §6's order for Open and for a new chat; the panel's toggle, ⌥⌘0 and its rail width; `2×1`'s slots and keys; the
  working line's text and spoken text.
- Manual checks in `docs/testing.md`, CR31 onward: auto fill on opening; a chat needing you takes an idle pane; pin and
  unpin; a pinned empty pane; `2×1`; hiding the panel and ⌥⌘0; the working line.

## 12. Documentation

`docs/control-room.md` (the grid fills itself, pins, `2×1`, hiding the panel), `docs/testing.md` (CR31…), the
`CHANGELOG.md` line under Unreleased, `CLAUDE.md`'s Control Room paragraph, `TODO.md` item 22.
