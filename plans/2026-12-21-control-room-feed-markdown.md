# Control Room: Markdown Drawn in the Feed — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** agents' words in Control Room's feed bubbles are drawn from their Markdown (headings, inline styles, links,
lists, quotes, rules, code blocks, tables); prompts and sent bubbles show as typed.

**Architecture:** a pure `FeedMarkdown.parse` turns a text into flat `FeedMarkdownBlock`s through Apple's
`AttributedString(markdown:)` (full syntax); `ControlRoomMarkdownView` draws blocks; `ControlRoomWords` draws `.words`
through it, cut at six lines' height, with parses cached by the controller while the window is open.

**Tech Stack:** Swift 6, SwiftUI (macOS 26), Foundation's Markdown parser, Swift Testing.

**Spec:** `specs/2026-12-21-control-room-feed-markdown-design.md`

## Global Constraints

- Body 13.5 pt with `ControlRoomWordsText.lineSpacing`; blocks 8 pt apart; headings 1–2: 15 pt bold, line height 1.3;
  3–6: 13.5 pt bold.
- Inline code SF Mono 12.5 pt, no background. Links: dark `#4DA3FF`, light the system link color; only `http`/`https`
  open (default browser); other schemes drawn in the link color, inert. Bare `http(s)://…` outside code are links.
- Lists: "•", "N." (the Markdown's number), ☐/☑ for `[ ]`/`[x]`; marker column, 18 pt per level, 2 pt between items.
  Quotes: 2 pt bar (`#48484E` dark / `separatorColor` light) 8 pt left of the text, secondary text color. Rule: 1 pt
  separator line. Nesting capped at 6 levels.
- Code block: SF Mono 12 pt, `#1B1C20` + 1 pt `#34353B` border dark / `quaternarySystemFill` + `separatorColor` light,
  radius 8, padding 8 × 10, no wrap, sideways scroll when wider; language not shown.
- Table: header semibold 12 pt `#C7C7CC` (light: secondary label), 1 pt `#45464D` line under it; body 12.5 pt, 1 pt
  `#34353B` line under each row but the last (light: separator); cell padding 4 top/bottom, 10 after; Markdown
  alignment; no wrap; columns as wide as their widest cell; sideways scroll when wider. `<br>`/HTML as text.
- Images `![alt](…)` → `[alt]` (`[image]` without alt); nothing fetched. Single newlines inside a paragraph are line
  breaks (also two trailing spaces and `\`).
- A text over 100 000 characters, or one the parser throws on, shows as `ControlRoomText.plain` (today's look).
- Collapsed: six lines' height of the body text (`ControlRoomText.collapsedLines`); cut wherever it falls; Show more /
  Show less as today. A collapsed bubble draws only what can reach the cut: about 1 500 characters
  (`startCharacterLimit`), 8 lines of code, 7 table rows or 14 blocks; its text is selectable once open.
- A bubble holding a table, code block or rule takes the full width `ControlRoomSideLayout` allows; text-only bubbles
  hug as today.
- `.prompt` (your prompt and the sent bubble) shows the text as typed (trimmed), no stripping; `.command` unchanged;
  previews unchanged.
- Words stay display-only: the parse cache lives in `ControlRoomController`, emptied when the window closes; no
  `description`/`customMirror` holds text; nothing logged.
- Build/test with `-skipPackagePluginValidation`; targeted suites only.

## Review Focus

1. A table or code block inside a list item or a quote: drawn indented with its marker/bar, nothing lost (Task 1,
   `blocksInsideListsAndQuotesKeepTheirNesting`).
2. An unclosed fence (a reply cut mid-code): the rest is a code block, no crash, no plain fallback (Task 1,
   `anUnclosedFenceRunsToTheEnd`).
3. A ragged table (rows with fewer or more cells than the header, empty cells): padded to the header's count, extra
   cells dropped (Task 1, `aRaggedTableIsSquaredToItsHeader`).
4. A long unbroken word in a paragraph (a hash, a URL): wraps inside the bubble and never widens it (Task 2,
   `aLongWordWrapsInsideTheBubble`).
5. Words that grow while shown (read again, longer): parsed afresh, the old parse not reused (Task 3,
   `newWordsAreParsedAfresh`).

---

### Task 1: The block model and its parse

**Files:**
- Create: `Workdeck/Features/ControlRoom/Words/FeedMarkdown.swift`
- Test: `WorkdeckTests/ControlRoom/FeedMarkdownTests.swift`

**Interfaces:**
- Produces (all `nonisolated`, `Equatable`, `Sendable`; `description`/`customMirror` leave text out):
  - `struct FeedMarkdownBlock { var kind: Kind; var text: AttributedString; var listDepth: Int; var listMarker: String?; var quoteDepth: Int }`
    with `enum Kind { case heading(level: Int), paragraph, code, table(FeedMarkdownTable), rule }`. Flat, in reading
    order: a list item's first block carries its marker, later blocks of the item only its depth; `text` is the inline
    text for headings and paragraphs (inline traits as `inlinePresentationIntent`, links as `.link` only for http(s),
    other links marked with the attribute `FeedMarkdown.InertLinkAttribute`), the code for `.code` (plain), empty for
    `.table` and `.rule`.
  - `struct FeedMarkdownTable { var alignments: [Alignment]; var header: [AttributedString]; var rows: [[AttributedString]] }`
    with `enum Alignment { case leading, center, trailing }`.
  - `enum FeedMarkdown { static let characterLimit = 100_000; static func parse(_ text: String) -> [FeedMarkdownBlock]? }`
    — `nil` over the limit or when the parser throws.

- [ ] **Step 1: Write the failing tests** (`FeedMarkdownTests`), each building blocks from a literal text:
  - `headingsAndParagraphs` — `"# One\n\nText\n\n### Three"` → kinds `[.heading(1), .paragraph, .heading(3)]`, texts.
  - `inlineTraitsSurvive` — `"**b** *i* ~~s~~ `c`"`: runs carry `.stronglyEmphasized`, `.emphasized`,
    `.strikethrough`, `.code`.
  - `onlyWebLinksOpen` — `[a](https://x.y)` has `.link`; `[f](Sources/a.swift)` and `[m](mailto:a@b.c)` have no
    `.link` and carry `InertLinkAttribute`; a bare `see https://x.y/z.` is a link to `https://x.y/z` (no trailing dot);
    inside `` `https://x.y` `` it is not.
  - `singleNewlinesStayLineBreaks` — `"one\ntwo"` → one paragraph whose characters are `"one\ntwo"`.
  - `listsCarryMarkersAndDepth` — `"- a\n- b\n  1. c\n  2. d\n- [ ] e\n- [x] f"` → markers `["•","•","1.","2.","☐","☑"]`,
    depths `[1,1,2,2,1,1]`; `"3. x\n4. y"` → `["3.","4."]`.
  - `blocksInsideListsAndQuotesKeepTheirNesting` — a code block inside an item has `listDepth 1`, no marker; a table in a
    quote has `quoteDepth 1`; `> > deep` has `quoteDepth 2`; nesting past 6 reads 6.
  - `codeBlocks` — fenced with language and indented code → `.code` with the code exactly (no language, no fence).
  - `anUnclosedFenceRunsToTheEnd` — `"Text\n```\nlet a = 1\nlet b"` → `[.paragraph, .code]`, code `"let a = 1\nlet b"`.
  - `tables` — header, rows, alignments from `| a | b | c |\n|:-|:-:|-:|\n| 1 | **2** | `3` |`, inline traits in cells,
    `\|` a pipe in a cell, `<br>` kept as text.
  - `aRaggedTableIsSquaredToItsHeader` — a short row padded with empty cells, a long row cut to the header's count.
  - `imagesAndHTML` — `![chart](a.png)` → text `"[chart]"`, `![](a.png)` → `"[image]"`, `<b>x</b>` as text.
  - `rules` — `"a\n\n---\n\nb"` → `[.paragraph, .rule, .paragraph]`.
  - `fallbackOverTheLimit` — a text of `characterLimit + 1` characters → `nil`.
  - `noTextInDescriptions` — `String(describing:)` and `String(reflecting:)` of a block and a table hold none of their
    words.

- [ ] **Step 2: Run them to see them fail**

Run: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/FeedMarkdownTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`
Expected: build errors (`FeedMarkdown` unknown).

- [ ] **Step 3: Implement** `FeedMarkdown.parse`: `AttributedString(markdown:options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible))`,
  then walk `runs[\.presentationIntent]` grouping runs by their block identity into flat blocks (the intent's
  components give heading level, list/ordered with ordinal, item, block quote, code block, table/row/cell with column
  alignments, thematic break). Single newlines: make the parser keep them (e.g. turn each single newline outside fences
  and tables into a hard break before parsing) — the test decides, not the method. Bare URLs: `NSDataDetector` link
  matches of `http`/`https` over runs that are not inline code and have no link.

- [ ] **Step 4: Run the same command.** Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 5: Commit** `feat(app): parse agents' markdown into feed blocks`

### Task 2: Drawing the blocks

**Files:**
- Create: `Workdeck/Features/ControlRoom/Views/ControlRoomMarkdownView.swift`
- Test: `WorkdeckTests/ControlRoom/ControlRoomMarkdownViewTests.swift`

**Interfaces:**
- Consumes: Task 1's `FeedMarkdownBlock`, `FeedMarkdownTable`, `FeedMarkdown.InertLinkAttribute`.
- Produces: `struct ControlRoomMarkdownView: View { let blocks: [FeedMarkdownBlock] }` (selectable text in each block);
  `static func styled(_ text: AttributedString, dark: Bool) -> AttributedString` (inline traits to fonts and colors,
  testable); `static func takesFullWidth(_ blocks: [FeedMarkdownBlock]) -> Bool` (a table, code block or rule).

- [ ] **Step 1: Write the failing tests** — rendering with `ControlRoomPixels` (dark and light) and pure checks:
  - `inlineStylesBecomeFonts` — `styled` gives a bold font for `.stronglyEmphasized`, SF Mono 12.5 for `.code`, the
    link color for `.link` and for `InertLinkAttribute` runs (dark `#4DA3FF`).
  - `aCodeBlockHasItsBackgroundAndScrolls` — a code block whose line is wider than 368 pt: pixels of `#1B1C20` (dark)
    behind it; its view is in a horizontal scroll; light uses `quaternarySystemFill`.
  - `aTableLinesUpItsColumns` — the second column's cells start at the same x in every row (measured from the rendered
    grid), the header line `#45464D` under the header (dark), no line under the last row.
  - `aWideTableScrollsInsideTheBubble` — a 6-column table at 368 pt: the view's width stays 368, its content wider.
  - `aLongWordWrapsInsideTheBubble` — a paragraph with a 120-character word renders no wider than the width offered.
  - `takesFullWidthOnlyForWideKinds` — true for blocks holding a table, code or rule; false for text only.
  - `quotesAndListsIndent` — a depth-2 list item's text starts 36 pt in; a quote's bar is drawn left of its text.

- [ ] **Step 2: Run them to see them fail**

Run: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ControlRoomMarkdownViewTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`
Expected: build errors, then failures.

- [ ] **Step 3: Implement** per the Global Constraints: a `VStack(alignment: .leading, spacing: 8)` of blocks; text
  blocks `Text(styled)` with `.textSelection(.enabled)`; the list marker in a fixed column (`Text(marker)` then the
  text, aligned first baseline); quote bars as leading overlays; code in `ScrollView(.horizontal)` with
  `fixedSize(horizontal: true, …)` text; tables as `Grid` in `ScrollView(.horizontal)`; links open through SwiftUI's
  default `OpenURLAction` (only http(s) carry `.link`). A block whose link text differs from its target gets `.help`
  listing those targets (one per line) *(ruling: SwiftUI `Text` has no per-run tooltip; the block's help carries them)*. Headings get `.accessibilityAddTraits(.isHeader)`; a sideways scroll never takes the feed's vertical scroll (check by hand, CR57).

- [ ] **Step 4: Run the same command.** Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 5: Commit** `feat(app): draw markdown blocks for control room's feed`

### Task 3: Words drawn from Markdown, prompts as typed, and the docs

**Files:**
- Modify: `Workdeck/Features/ControlRoom/Views/ControlRoomMessageViews.swift` (`ControlRoomWords`,
  `ControlRoomWordsText`), `Workdeck/Features/ControlRoom/ControlRoomController.swift` (the cache),
  `Workdeck/Features/ControlRoom/Views/ControlRoomFeedView.swift` (hand the cache to the words through the environment)
- Test: `WorkdeckTests/ControlRoom/ControlRoomViewsTests.swift` (or a new `ControlRoomWordsMarkdownTests.swift`)
- Docs: `docs/control-room.md`, `CLAUDE.md`, `docs/testing.md`, `specs/2026-12-15-control-room-1-window-design.md`
  (a "changed 2026-12-21" note at its Markdown lines), `CHANGELOG.md` if its Control Room line mentions plain text,
  the spec's status

**Interfaces:**
- Consumes: `FeedMarkdown.parse`, `ControlRoomMarkdownView`, `takesFullWidth`.
- Produces: `ControlRoomController.markdown(for text: String) -> [FeedMarkdownBlock]?` (cached by text, emptied when the
  window closes, alongside the words); an environment value `\.controlRoomMarkdown: (String) -> [FeedMarkdownBlock]?`
  (default: `FeedMarkdown.parse` uncached, for views shown alone in tests); `ControlRoomWords.collapsedHeight: CGFloat`
  (six lines of the 13.5 pt body with its spacing).

- [ ] **Step 1: Write the failing tests**
  - `agentsWordsAreDrawnFromMarkdown` — a turn's words `"**Done**\n\n| a | b |\n|-|-|\n| 1 | 2 |"` in the feed: the
    bubble holds a `ControlRoomMarkdownView` (no `|---|` text drawn), and takes the full bubble width.
  - `promptsAndSentBubblesShowAsTyped` — a prompt `"Run the **full** suite"` and a sent message show the asterisks.
  - `aLongTableIsCutAtSixLinesWithShowMore` — words with a 20-row table: the bubble's height is
    `collapsedHeight` (± 1) with Show more; after Show more it grows to the whole.
  - `shortWordsHaveNoShowMore` — two lines of Markdown: no Show more.
  - `newWordsAreParsedAfresh` — `markdown(for:)` of a text, then of a longer text: the second result has the new
    blocks; the cache is empty after the window closes.
  - `overTheLimitShowsPlainText` — 100 001 characters: today's plain text, no crash.

- [ ] **Step 2: Run them to see them fail**

Run: `xcodebuild -skipPackagePluginValidation -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/ControlRoomViewsTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"`
Expected: the new tests fail.

- [ ] **Step 3: Implement.** `ControlRoomWords`: `.words` draws `ControlRoomMarkdownView` (blocks from the
  environment's parser; `nil` → today's plain path); collapsed: only the blocks that can reach the cut
  (`startCharacterLimit`), clipped to `collapsedHeight`, isCut when the whole's measured height is more
  than `collapsedHeight + 1`; Show more / Show less and their animation and hold as today. `.prompt`: `shown` returns
  the text trimmed, no `plain`. `.command` unchanged. Full width per `takesFullWidth`.

- [ ] **Step 4: Run the same command, then `ControlRoomGridViewsTests`, `ControlRoomComposerViewTests`,
  `ControlRoomQuickAnswerViewTests`, `FeedBuilderTests`, `FeedMarkdownTests`, `ControlRoomMarkdownViewTests`.**
  Expected: `** TEST SUCCEEDED **` each; existing tests that expected stripped prompts change to as-typed (list each).

- [ ] **Step 5: Docs.** `docs/control-room.md`: agents' replies are drawn as Markdown (tables, code, lists, headings,
  inline styles; only web links open; long ones cut at six lines' height); your prompts show as typed.
  `CLAUDE.md` (Control Room part): `FeedMarkdown` (Words/) and `ControlRoomMarkdownView` (Views/), the cache in the
  controller dropped on close, `ControlRoomText.plain` for previews and the fallback only. `docs/testing.md`: a row
  `CR57 | Markdown in the feed` (a reply with a heading, bold, inline code, a link, a list, a code block and a table;
  a long table cut with Show more; a wide table scrolling; a prompt with `**` as typed). Part 1's spec: "changed
  2026-12-21: agents' Markdown is drawn, prompts show as typed (specs/2026-12-21-control-room-feed-markdown-design.md)".
  The spec's status `Implemented, 2026-12-21`.

- [ ] **Step 6: Commit** `feat(app): draw agents' markdown in control room's feed`
