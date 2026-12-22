# Workdeck — Control Room: Markdown Drawn in the Feed

**Status:** Implemented, 2026-12-21; changed 2026-12-22 after the user tried it (see "Changed 2026-12-22" at the end, which wins
over what stands before it). `TODO.md` item 22. Branch `feature/control-room` (the merge into `develop` is the
user's call). Changes control room part 1's "Markdown shows as plain text" (`specs/2026-12-15-control-room-1-window-design.md`
§5, the long words bullet, and the prompt's "Drawn like the agent's words" line) for agents' words and for prompts.

## Intent

The user (2026-12-21) read an agent's reply with a table in the chat panel: in the terminal it looked fine, in the feed
"a mess" — the feed shows agents' Markdown as plain text (`ControlRoomText.plain`), so a table keeps its pipes and its
`|---|` row in a proportional font, code blocks lose their monospace, and bold, headings and inline code lose their
look. They want tables and code drawn, and the inline styles too. They approved a mockup (a private design canvas made
2026-12-21, "Control Room — Markdown in the feed"; its link stays out of the repository) as drawn, and picked approach A
below.

**Goals:** an agent's words in a feed bubble look as the agent wrote them: headings, paragraphs with bold, italics,
strikethrough, inline code and links, lists (nested, ordered, unordered), block quotes, rules, fenced and indented code
blocks, and tables.

**Non-goals:** the user's own prompts drawn as Markdown (they show as typed, see Behavior); a chat row's preview line in
the list (stays plain, one line); images (never loaded); raw HTML (shown as text);
selecting across blocks.

**Anti-goals:** a long feed that renders slower than today; a reply that looks unlike the canvas's bubble (artboard
1F); anything of an agent's words leaving memory (they stay display-only, as today).

## Approaches

- **A. Apple's Markdown parser and SwiftUI blocks (picked by the user).** `AttributedString(markdown:options:)` with
  full syntax gives runs with `presentationIntent` (blocks: headings, paragraphs, lists and items, block quotes, code
  blocks, tables with rows and cells, rules) and `inlinePresentationIntent` / `link` (inline). A pure step turns that
  into a block model; each block is a SwiftUI view. No dependency; tables and code can scroll sideways; the collapse
  works as today. Selection stays within one block.
- B. One AppKit text view per message with `NSTextTable` blocks: selection across the message, but tables and code
  cannot scroll sideways (they squeeze and wrap in a 368 pt panel), dozens of text views in a long feed, the collapse
  rewritten.
- C. A third-party Markdown renderer: least code and the fullest Markdown, but a new dependency (to be agreed
  separately, CLAUDE.md), its look and link behavior to bend to the canvas, and known slow on long documents in a long,
  live-updating feed.

## Behavior

### Where

- **Agents' words** (`ControlRoomWords` with the `.words` look: a turn's words in Everyone and in a chat's own feed, and
  the words of a needs-you message) are drawn from their Markdown.
- **Your prompts** (`.prompt`, the blue bubble) show exactly as typed: no stripping, no drawing (today `plain` strips
  them; the mockup shows `**full**` with its asterisks).
- **A waiting command** (`.command`) stays as written, monospaced, as today.
- **A chat row's preview** in the list stays `ControlRoomText.previewLine` (plain, one line), unchanged.

### Blocks (dark values from artboard 1F and the mockup; light values *my call*, the system's equivalents)

- **Text:** 13.5 pt, the bubble's line spacing (`ControlRoomWordsText.lineSpacing`, about 1.45), primary color; blocks
  8 pt apart; the bubble as today (`#2A2B31`, radius 16/16/16/5).
- **Inline:** bold, italic, bold italic, strikethrough as their font traits; inline code in SF Mono 12.5 pt, no
  background (as 1F draws `npm run migrate`); a link in the feed's link blue (`#4DA3FF` dark, the system link color
  light). Only `http` and `https` links open, in the default browser, on click; any other link (a file path, a
  relative link, `mailto:`) is drawn in the link color and does nothing *(my call)*.
- **Headings:** levels 1–2 at 15 pt bold, line height 1.3; levels 3–6 at 13.5 pt bold.
- **Lists:** "•" for unordered items, "N." for ordered (the number the Markdown gives), the marker in a column so a
  wrapped line aligns with the text, 18 pt indent per nesting level, 2 pt between items; a task item's `[ ]` / `[x]`
  drawn as ☐ / ☑ when the parser leaves them as text *(my call)*.
- **Block quote:** a 2 pt bar (`#48484E` dark, separator color light) 8 pt left of the text, text in the secondary
  color; nested quotes add bars.
- **Rule:** a 1 pt line in the separator color across the bubble.
- **Code block** (fenced or indented): SF Mono 12 pt on `#1B1C20` with a 1 pt `#34353B` border, radius 8, padding
  8 × 10 (light: `quaternarySystemFill`, `separatorColor`); lines never wrap; wider than the bubble it scrolls
  sideways inside it; the fence's language is not shown *(my call)*.
- **Table:** header cells semibold 12 pt in `#C7C7CC` with a 1 pt `#45464D` line under them; body cells 12.5 pt with a
  1 pt `#34353B` line under each row but the last; cells padded 4 pt top and bottom, 10 pt after; each column aligned
  as the Markdown says (left, center, right); cells never wrap; columns at least as wide as their widest cell, a narrower table stretched to the bubble; wider than the
  bubble the table scrolls sideways inside it. Cell text has the inline styles. No colors of their own for numbers
  like `+84 −21` *(the mockup's coloring was only an idea; the user agreed to leave it out)*.
- **Images:** `![alt](…)` shows `[alt]` (`[image]` without alt) as text; nothing is fetched.
- **HTML:** shown as written, as text.
- **Unparseable input:** when the parser throws, the words show as today's plain text (`ControlRoomText.plain`).

### Settled for the builder (*my calls*, from the builder check)

- **Bubble width:** a bubble holding a table, a code block or a rule takes the full width a bubble may take (as the
  mockup draws it); a bubble of text only hugs its text as today. A table or code block wider than that scrolls.
- **Line breaks:** a single newline inside a paragraph stays a line break, as today's feed and the terminal show it
  (not CommonMark's soft break to a space); trailing double spaces and backslash breaks are line breaks too.
- **Bare URLs:** `http(s)://…` and `www.…` written bare are links like written ones (Foundation's parser autolinks
  them outside code; `www.` opens as `http://`); a bare email is drawn as an inert link. A link whose text differs from
  its target shows the target in its block's help tooltip (SwiftUI has no per-link tooltip).
- **Parse bound:** the whole text is parsed once (cached); a text over 100 000 characters is shown as today's plain
  text instead. A collapsed bubble draws blocks only until they pass the cut's height (from the parse of the whole, so
  a fence or a table is never read half).
- **Nesting:** lists and quotes nest up to 6 levels; deeper ones draw at the sixth.
- **Table cells:** inline styles; `<br>` and other HTML as text; an escaped `\|` is a pipe in the cell.
- **Copy:** within one block; a table cell copies its own text, a list item its text without the marker.
- **Your sent bubble** (`you → …`, with its `Not sent:` line) shows as typed, like a prompt. Everyone's feed and a
  chat's own feed cut at the same height.
- **Measures:** a text's heights are measured once and kept with its parse; the hidden measure copies of today may go.

### Collapse and Show more

- A collapsed bubble shows the first six lines' height of 13.5 pt text (`ControlRoomText.collapsedLines` × the line's
  height with its spacing) and cuts there, through whatever block falls there, a table or a code block included (the
  user, 2026-12-21: "the cut is fine"); "Show more" opens it with today's animation, "Show less" closes it as today.
- A message is "cut" when its drawn height is more than that height; otherwise no Show more.
- A collapsed long message does not lay out all its blocks: only as many as can reach the cut, as
  `collapsedCharacterLimit` keeps a collapsed text as written from laying out in full. For drawn words the start is
  about 1 500 characters of text, 8 lines of code, 7 table rows or 14 blocks (`startCharacterLimit`), so a feed scrolls
  past long replies without dropping frames; a cut table's columns are as wide as the whole's (by each column's longest
  cell).

### Interaction

- Text is selectable within each paragraph, heading, list item, quote, code block and table cell (`.textSelection`),
  as today within the whole text; copying gives the characters as drawn. A cut message's text only once Show more opened
  it (after the review, 2026-12-22: text that can be selected is most of what a cut reply costs a feed that scrolls).
- A sideways-scrolling table or code block scrolls with a trackpad's horizontal swipe or a mouse with Shift; it never
  takes the feed's vertical scroll.
- VoiceOver reads the blocks in order; a heading is a header; a table reads row by row. Of a cut message it reads what
  shows, then Show more.

### Performance and privacy

- A message's text is parsed once per text, not on every render (the feed refreshes up to four times a second and the
  bubble's view is made again each time): cached, keyed by the text.
- The parsed blocks are words: in memory only while the window is open, never logged, never in `description`,
  `customMirror`, `UserDefaults`, Copy Diagnostics or a process argument — as the words are today.

## Left to the builder

- The block model's names and shape, and where the cache lives (the view, the reader, or a small cache the controller
  holds and drops with the words when the window closes).
- How the six lines' height is computed and how a collapsed message limits what it lays out, within the rules above.
- Tests: the parse into blocks for each kind (headings, inline traits, links with their schemes, nested lists,
  ordered numbers, quotes, code with and without a fence, tables with alignment and inline cells, images, HTML, the
  plain fallback); a rendered bubble's look in dark and light for a table and a code block; the collapse's cut and
  Show more with a table; a wide table scrolling; prompts shown as typed.
- Docs: `docs/control-room.md` (agents' Markdown is drawn; prompts as typed), `CLAUDE.md`'s Feed and Views
  descriptions (`ControlRoomText.plain` now serves previews and the fallback only), `docs/testing.md` (a manual row for
  a reply with a table, code and a long collapsed table), part 1's spec gets a "changed 2026-12-21" note at its
  Markdown lines, `CHANGELOG.md`'s Control Room entry if it mentions plain text.

## Changed 2026-12-22

The user tried it in the installed app: a reply was cut through the middle of its sixth line, a web link gave no sign that
it can be clicked, code had one color, and tables "lack borders, which help when there is much data".

- **The cut** falls after the sixth line, midway to the seventh, whatever the blocks: a heading, a wrapped line, a line of
  code (an empty one too) and a table's row are a line each, what stands side by side is one. A reply of six lines or fewer
  has no Show more, however tall. The lines are read from the texts' own layouts; until then the old height stands in.
- **Links that open** get a hand, an underline and a tooltip with their address (when their words are not the address), and
  open on the first click also while another app is in front. SwiftUI gives a link in a text none of that, so a button lies
  over its words; a selection therefore starts beside a link, not in it. Links that do not open stay as they were, their
  targets in their text's tooltip.
- **Code colors**, by the language the fence names: keywords, strings, numbers, comments, types (also keys, attributes and
  shell variables), calls (also shell commands) in the colors of Xcode's default themes, a diff's lines green and red *(my
  call)*. A one-pass lexer of our own, as a library would be a new dependency: it knows words by their shape, not the
  grammar. No language, or an unknown one, stays in one color, as output and logs are; so does a block over 20,000 bytes.
- **Tables** stand in a box like a code block's (radius 8) with a 1 pt line between every two rows and columns, all
  `#4A4B53` (light: the separator): the rows' `#34353B` was nearly the bubble's `#2A2B31`. The header is filled `#34353B`
  (light: the quaternary fill); cells are padded 5 pt top and bottom, 10 pt at both sides *(my call)*.
- **Speed:** measured on 120 long replies with a table, code and lists each, 40 pt a step: 14–15 ms at the 95th percentile
  before, 15–16 ms after; the usual step 3.5 and 4 ms.
