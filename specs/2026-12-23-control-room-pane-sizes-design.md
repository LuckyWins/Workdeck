# Workdeck — Control Room: Panes of Any Size, and a Grid of Your Own

**Status:** Implemented, 2026-12-24 (what was decided on the way is at the end, "Decided while building", and wins over what
stands before it). Approved, 2026-12-23. `TODO.md` item 22. Branch `feature/control-room` (the merge into `develop` is the
user's call). Changes part 2's grid (`specs/2026-12-16-control-room-2-terminals-design.md`, §4), whose panes in a layout
are all of one size until now, and whose four layouts are fixed. Drawn on the design canvas: 0U (the window, its borders
can be dragged) and 0U′ (step by step), approved by the user on 2026-12-23; 0V (the card that builds a grid) and 0V′ (step
by step). Where 0U still names the layouts in words, 0V's drawings count.

## Intent

The user (2026-12-23): in a column with two chats they wanted to give one of them a little more height. The screen had
the room, but the only way was to zoom that pane over the whole grid. The borders between panes should be draggable, one
pane growing as its neighbor shrinks, and where borders meet, one drag should move both ways at once. Then: the four
layouts are not enough; an icon beside them should open a card to put together the grid one wants. Both are built together,
and the layouts' names in words give way to small drawings, theirs and one's own alike.

**Goals:** any border between panes, and any crossing, can be dragged; sizes last, for each layout its own, over closing
the window and a restart; up to three grids of one's own beside the four layouts.

**Non-goals:** sizes that follow a chat or go back by themselves; more than six panes; resizing by keys; names for one's
own grids; changing or deleting the four layouts; panes nested deeper than columns of panes or rows of panes.

**Must not happen:** a pane too small to answer its chat in; a client that restarts, loses its screen or its keyboard
because of a drag; a click or drag meant for a terminal taken by a border; a chat ended because a grid has fewer panes.

## Approaches

1. **Columns of panes, or rows of panes, with shares.** The user picked shares inside
   the layouts on 2026-12-23; rows, and one's own grids in this form, are this spec's proposal. A layout keeps the columns'
   widths and, in each column, the panes' heights; or the rows' heights and, in each row, the panes' widths. The four
   layouts are four such grids, one's own are more of them. Slots, pins and the zoom do not change. Columns alone were
   weighed too: they cannot give a wide pane over smaller ones.
2. **Free splitting, as tmux and iTerm do.** Any pane split either way. The most flexible, and it covers a grid of one's
   own, but the numbers, the six slots, what is remembered and the automatic fill would all be rebuilt.
3. **AppKit's split views.** No crossings and no lining up, both to be written anyway, and terminals would be made anew
   when the layout changes.

## Design

### 1. Sizes

- A layout's sizes are shares of the grid: the columns' widths, and in each column the heights of its panes. `2×1` has
  two columns of one pane, `1 + 2` a column of one and a column of two, `2×2` two columns of two, `3×2` three of two. The
  8 pt gaps are taken off first, then the rest is shared. Equal shares are exactly today's panes.
- Below, "column" and "height" are for a grid of columns. In a grid of rows the same holds the other way round: a border
  inside a row changes two panes' widths, one between rows the rows' heights.
- Sizes belong to the place, not to the chat: a chat that moves takes its new pane's size.
- Each layout keeps its own, one's own grids too; changing the layout changes no other's.
- Kept in `UserDefaults` under `controlRoom.grid.sizes`: for each layout, by its raw value or a grid's identifier, the columns, each with its
  width and its panes' heights. Numbers only. A missing, unreadable or impossible value (another count, a share not above
  zero, a sum that is not 1 within rounding) gives that layout equal shares. Written once, as a drag ends.

### 2. Dragging

- **A border inside a column** changes the heights of the two panes it separates and nothing else. **A border between
  two columns** changes the widths of those two columns, all their panes with them.
- **A crossing** is where a border inside a column meets one between columns. When the columns on both sides have their
  borders at the same height, it is one crossing (a cross), and moves the width and both heights. Else there are two (each
  a T), and each moves the width and the height in its own column only. `3×2` has crossings at both of its borders between
  columns, `1 + 2` one, `2×1` none. A crossing's area is 20 × 20 pt over the gaps, and it wins over the borders under it.
- **Lining up:** a height within 8 pt of the next column's border holds there, so a cross can be put together again; so
  does one within 8 pt of the middle, and a width within 8 pt of equal columns. A drag that goes on leaves it.
- **Double-click** makes the two panes, or the two columns, of that border equal; on a crossing, both ways.
- The grab area of a border is its 8 pt gap, no point of a pane *(my call: 0U′ draws no wider; the terminal keeps its
  edges for its own selection)*.
- **The pointer** is the row-resize or column-resize one; over a crossing, the four-way one macOS has for moving, over the
  area and for the whole drag.
- The terminals resize as the drag goes on. tmux and the agent hear only of a changed number of columns or rows, and at
  most ten times a second *(my call)*; the last size is always sent as the drag ends. Panes that keep their size hear
  nothing.

### 3. How it looks

- At rest nothing is drawn, as today. With the pointer on a border, or while it is dragged, a line of 2 pt, white at 55 %
  (black at 45 % in a light window, *my call*), runs along it through the gap. On a crossing, all the borders it moves are
  drawn, and a white dot of 10 pt where they meet.
- No animation, except that a double-click eases to equal in 0.2 s; with Reduce Motion it does not.

### 4. The smallest pane

- 40 columns by 8 rows of text, with the header *(to be tried on a real Claude Code question with four answers in the
  plan's first task, and raised when that does not fit)*. A border stops there; the pointer goes on alone.
- A drag moves only the panes beside it: at its limit it does not push the next one.
- **A smaller window** keeps the shares. Where one would put a pane under the smallest size, that pane is drawn at it and
  the others in that row or column give the room; the kept shares do not change, so a larger window brings them back. In
  a window too small for all of them, that direction is drawn in equal parts and its borders cannot be dragged.

### 5. The layout switch

- Every layout is a small drawing of its panes, 22 × 14 pt, on the same capsule as today; the words are gone. Its name shows
  on hover and is what VoiceOver reads: `2×1`, `1 + 2`, `2×2`, `3×2`, and for one's own what it is made of ("Columns of 1,
  2 and 1 panes", *my call*). A drawing shows the sizes a grid was saved with, not every later drag; the four are drawn
  with equal panes *(my call: a button that keeps changing is hard to find)*.
- One's own come after a thin line, in the order they were made, three at most. Right of the capsule is a round `+`,
  "New grid"; with three grids it is dim and its hover says "Delete a grid first".
- A right-click on one of one's own gives Edit… and Delete. Delete asks nothing: no chat ends, and a grid is quickly made
  again *(my call)*. When it was the one shown, 2×2 takes its place.
- In a narrow window the counts beside "Terminals" are cut before the switch.

### 6. The card that builds a grid

- One of Control Room's cards (`ControlRoomDialogCard`): over the dimmed window, Return saves, Esc cancels, no key reaches
  a pane. "New grid", or "Edit grid" with Delete.
- A new one starts as the grid on screen, with its sizes. **Made of: Columns / Rows** turns it: the panes in each stay, up
  to that way's limits, and the sizes are equal again.
- The grid is drawn large with its panes' numbers. `−` and `+` at each column (or row) take or add a pane, whose heights
  are equal then; `−` in a column of one takes the column. The dashed `+` adds a column of one pane, as wide as an equal
  share. Borders are dragged right there by §2's rules, crossings included, down to the smallest pane at the grid's present
  size.
- **Limits:** two to six panes, up to 4 columns of up to 3, or up to 3 rows of up to 4. What would pass one is dim.
- **Numbers** go column by column from the top, or row by row; columns that all have the same number of panes are numbered
  across, as 2×2 and 3×2 are. ⌥1–6, the pins and the fill go by these numbers.
- Under it "4 of 6 panes", and when fewer panes are left than chats on screen: "1 chat leaves the screen and keeps running".
- **Save** shows the grid at once. Chats keep their pane numbers; those past the last one leave the screen as with a smaller
  layout today, and are back with a larger one. Saving an edited grid sets its sizes too.
- **Kept** in `UserDefaults` under `controlRoom.grid.own`: for each an identifier, columns or rows, and the shares; numbers
  only. `controlRoom.grid.layout` names it by its identifier. A damaged one is left out; a layout that is not there any more
  loads as 2×2 with the chats kept in their slots.

### 7. The rest of the window

- **The shortcuts line** under the grid shows the grid's own count (`⌥1–5`).
- **Zoom:** no border can be dragged under it; the panes keep their sizes and are back as they were.
- **The picker, a card or the welcome over the window:** borders take no pointer. The picker opens under its pane's header,
  wherever that is now.
- A drag gives no pane the keyboard and takes it from none.
- A chat's drag from the list drops on panes as before; a border is no target.
- An ended pane keeps its last screen; at a new size it is cut or has room left, and is not sent again.
- **The chat panel, the list and the rail** change the grid's width as today; the shares hold.
- **VoiceOver:** each border is a splitter with a name ("Between panes 2 and 4", "Between columns 1 and 2") and a value in
  percent, and can be moved by 5 % steps. Crossings are left out: the borders do the same.

## Testing

- Pure, without a window: frames for every layout from shares, equal ones the same as today to the point; drags, limits,
  lining up, crosses and Ts, reset; a small window; reading what is stored, damaged values included; the same
  for rows; numbers for every shape; the card's adding, taking, turning and limits.
- In an offscreen window, with events sent to the grab areas: a border, a crossing and a double-click; that a press beside
  the gap reaches the terminal; that a drag keeps the client and the keyboard; how often a size is sent; the
  switch and its menu; the card's keys, Save, Edit and Delete; that no session ends when a grid with fewer panes is saved.
- By hand: two or more working chats while dragging, in Claude Code and Codex; the four-way pointer; a restart.

## Left to the builder

Whether one AppKit view holds all grab areas or each has its own; the names of types; how the ten times a second are kept.

## Decided while building

- **The smallest pane** stays at 40 × 8: a real Claude Code question with four answers could be read and answered there. A
  permission menu whose choice wraps over six lines can hide its first choice at some sizes; that is Claude Code's scrolling.
- **Lining up.** "The middle" and "equal columns" are both where the border's own two sides are equal, as the double-click has it.
  With three or four columns that is not a third or a quarter of the grid unless the other columns already are.
- **Lined-up borders of columns with different numbers of panes** can drift apart by a point or two when the grid's size changes, as
  their gaps differ; they are two Ts then until lined up again.
- **A crossing** takes only the gaps inside its 20 × 20 pt, so no pane's corner is taken. Of two that overlap, the nearer wins.
- **A drag keeps the shares it does not touch,** also where a small window draws them otherwise. It ends with its layout, with a new
  size of the grid, with the window, and when a zoom, the picker or a card comes; what was dragged so far is kept for its layout.
- **Ten times a second** is kept by each terminal: the first size goes out at once, the last within 100 ms. tmux's own question for
  the size gets the size last sent.
- **The look.** The four-way pointer is drawn from an SF Symbol, as AppKit has no public one. The dot has a faint edge in a light
  window. Held at the next column's border, the line runs on through it.
- **VoiceOver:** a border's value is how far along its line it is. The switch is a group of buttons, the shown one selected.
- **Stored values.** Each damaged value costs only itself. When the shown grid is not there any more, 2×2 loads with every chat in its
  slot; the first tmux read then lets go of automatic ones past pane 4, so they can take a free pane. Pinned ones are remembered.
- **An older Workdeck** does not know an own grid: with one shown, it opens an empty 2×2 and the grid's slots and pins are lost there.
- **The card.** Edit… starts from the sizes last dragged. A click on the dim cancels only while nothing was changed. Tab reaches
  Columns, Rows, every `−` and `+`, the dashed one and Delete. A row too low for `−` over `+` has them side by side. The drawing has the
  window's grid's proportions, but is never under 260 × 160 pt. The count of chats that leave is less the automatic ones a free
  automatic pane that stays takes, and less those that ended.
- **Saving an edited grid** drops the sizes dragged since. When the pane with the keyboard goes with it, the list gets the keyboard.
- **A narrow pane's header:** with no room left for the project the account goes, then the state is cut, and hidden under 24 pt.
