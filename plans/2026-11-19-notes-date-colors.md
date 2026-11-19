# Quick Notes Date Colors Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An open note's due date shows one of four states (overdue red capsule, today yellow capsule, soon green text, later gray), and the date typed in the note field takes the same state's color.

**Architecture:** A pure classifier `NotesDateText.state(of:hasTime:now:calendar:) -> DueState` beside the existing date text helpers. `OpenItemDetail.due` carries the `DueState` instead of `isSoon`. `DueState` maps to one `NSColor` (and `Color`) used by `OpenItemRow` and by `NoteTextView`'s date tint, which `NoteTextDecorations.dateColor` feeds.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Swift Testing.

**Spec:** `specs/2026-11-19-notes-date-colors-design.md`

**Revised after trying it (2026-11-19):** no capsule; today green, soon yellow; soon is tomorrow and the day after. The spec holds the final rules; the tasks below are as planned.

## Global Constraints

- Overdue `NSColor.systemRed`, today `.systemYellow`, soon `.systemGreen`; later is the panel's secondary gray in rows.
- Overdue and today draw as a capsule (state color text over the same color at about 0.22 opacity); soon is colored text only.
- A selected row stays all white: a capsule turns translucent white with white text.
- Undated rows (age, hand-off), done rows, the edit line's "Reminds …", sorting: unchanged.
- English only; no commits until the user says "коммить" (commit steps below run then).

## Review Focus

1. A note due today at a time already past (10:00 at 15:00) → overdue, red.
2. A note due today without a time at 23:59 → still today, yellow; at 00:00 the next day → overdue.
3. Day offset 6 → soon (green); offset 7 → later (gray), matching where the text switches from "Sat" to "Nov 26".
4. Typing "tomorrow" then editing it to "today at 8" while it is 15:00 → the field's tint turns from green to red.
5. The selected row with an overdue or today date → white text in a white capsule, no yellow on the accent blue.

---

### Task 1: The classifier and the row

**Files:**
- Modify: `Workdeck/Features/Notes/Panel/NotesPanelModel.swift` (`OpenItemDetail` at ~31, `detail(of:)` at ~961, `NotesDateText` at ~1292)
- Modify: `Workdeck/Features/Notes/Panel/OpenItemsView.swift` (`OpenItemRow.detail` at ~350)
- Modify: `Workdeck/Features/Notes/Panel/NotesPanelView.swift` (`NotesPanelStyle`)
- Create: `WorkdeckTests/Notes/DueStateTests.swift`
- Modify: `WorkdeckTests/Notes/NotesPanelModelTests.swift:816-817`

**Interfaces:**
- Produces: `nonisolated enum DueState: Equatable, Sendable { case overdue, today, soon, later }`; `NotesDateText.state(of date: Date, hasTime: Bool, now: Date, calendar: Calendar) -> DueState`; `OpenItemDetail.due(String, state: DueState)`; `NotesPanelStyle.dueColor(_ state: DueState) -> NSColor` (later → `NSColor.white.withAlphaComponent(0.5)`, the same gray as `secondary`).

- [ ] **Step 1: Write the failing tests** in `DueStateTests` (calendar and clock as in `EditDatePhraseTests`: Moscow, Friday 2026-11-06 14:32), parameterized `(DateComponents, hasTime, DueState)`:
  - Nov 5 10:00, true → `.overdue`; Nov 5, false → `.overdue`
  - Nov 6 10:00, true → `.overdue` (past time today); Nov 6 14:32, true → `.today` (not before now); Nov 6 18:00, true → `.today`; Nov 6, false → `.today`
  - Nov 7, false → `.soon`; Nov 12 23:00, true → `.soon` (offset 6); Nov 13, false → `.later` (offset 7); Dec 24, false → `.later`
  - One more test: `allDayTodayTurnsOverdueAtMidnight`: Nov 6, false, with now Nov 6 23:59 → `.today`; now Nov 7 00:00 → `.overdue`.
  - In `openItemsShowDueDateHandOffOrAge` change the expectations to `.due("Tomorrow, 16:00", state: .soon)` and `.due("Yesterday", state: .overdue)`.
- [ ] **Step 2: Run** `xcodebuild -scheme Workdeck -destination 'platform=macOS' test -only-testing:WorkdeckTests/DueStateTests -only-testing:WorkdeckTests/NotesPanelModelTests 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"` → build errors (`DueState` undefined).
- [ ] **Step 3: Implement** `DueState`, `NotesDateText.state` (with a time: `date < now` → overdue; without: day offset < 0 → overdue; then offset 0 → today, 1...6 → soon, else later; reuse `dayOffset`), `OpenItemDetail.due(_, state:)` and `detail(of:)`. Update the `OpenItemDetail.due` doc comment.
- [ ] **Step 4: Draw the row.** In `OpenItemRow.detail`, `.due(text, state)`: overdue/today → `Text(text)` with `.padding(.horizontal, 5)` and a `Capsule().fill(color.opacity(0.22))` background, text in `color`; soon → `Text(text)` in `color`; later → `NotesPanelStyle.secondary`. Selected: text white, capsule `Color.white.opacity(0.22)` for overdue/today. Colors from `NotesPanelStyle.dueColor`. The capsule must not change the second line's height (`minHeight: 18` stays).
- [ ] **Step 5: Run** the command from Step 2 → both suites pass.
- [ ] **Step 6: Commit** `feat(notes): color due dates by overdue, today and soon`

### Task 2: The note field's tint

**Files:**
- Modify: `Workdeck/Features/Notes/Panel/NoteTextView.swift` (`NoteTextDecorations` ~89, `apply` ~384, `drawBackground` ~433)
- Modify: `Workdeck/Features/Notes/Panel/NotesPanelView.swift` (`decorations(of:)` ~303)
- Modify: `Workdeck/Features/Notes/Panel/NotesPanelModel.swift` (near `parsedDate` ~71)
- Test: `WorkdeckTests/Notes/NotesPanelModelTests.swift`

**Interfaces:**
- Consumes: `DueState`, `NotesDateText.state`, `NotesPanelStyle.dueColor` from Task 1.
- Produces: `NotesPanelModel.parsedDateState: DueState?` (state of `parsedDate` at `now()`, nil without one); `NoteTextDecorations.dateColor: NSColor?`.

- [ ] **Step 1: Write the failing test** `typedDateTakesItsDueState` in `NotesPanelModelTests`: with the suite's clock, typing a line with "tomorrow" → `model.parsedDateState == .soon`; a line with a time earlier today → `.overdue`; a line with today later → `.today`; no date → `nil`. Use the suite's existing helper for typing a draft.
- [ ] **Step 2: Run** `... -only-testing:WorkdeckTests/NotesPanelModelTests ...` → fails to build.
- [ ] **Step 3: Implement** `parsedDateState`; `decorations(of:)` sets `dateColor = model.parsedDateState.map(NotesPanelStyle.dueColor)`; `apply` and `drawBackground` use `decorations.dateColor ?? .systemOrange` where they use `.systemOrange` now (text with `alpha`, background at 0.18). Later's gray keeps a visible tint, as the spec asks.
- [ ] **Step 4: Run** → passes.
- [ ] **Step 5: Commit** `feat(notes): tint the typed date by its due state`

### Task 3: Docs, changelog, screenshots

**Files:**
- Modify: `docs/quick-notes.md:19`, `:48`
- Modify: `CHANGELOG.md` (`## Unreleased` → `### Improved`)
- Modify: `WorkdeckTests/Screenshots/ScreenshotFixtures.swift` (`notes(leavingOut:)` ~223)
- Regenerate: `docs/media/screenshots/` (notes images)

- [ ] **Step 1: Fixture dates.** The clock is Monday 2026-10-12 09:00. Give "Fix the footer spacing" Sunday Oct 11 without a time (overdue), "Ask Sam about the limits" Oct 12 16:00 (today), "Tune the letter weights" Wednesday Oct 14 without a time (soon); the rest stay undated.
- [ ] **Step 2: Docs.** Line 19: a recognized date is tinted in the color of the day it lands on. Line 48: overdue in a red capsule, today in a yellow one, the next six days green. Changelog `### Improved`: "Quick notes show overdue, today and upcoming dates in their own colors." (the user may reword).
- [ ] **Step 3: Run the whole suite** `xcodebuild -scheme Workdeck -destination 'platform=macOS' test 2>&1 | grep -E "error:|recorded an issue|Test run with|\*\* TEST"` → `** TEST SUCCEEDED **`.
- [ ] **Step 4: Screenshots** `make screenshots`; look at the notes panel images: the three states read apart; commit only images that really changed (`notch-expanded.png` only if it looks different).
- [ ] **Step 5: Commit** `docs(notes): describe due date colors`
