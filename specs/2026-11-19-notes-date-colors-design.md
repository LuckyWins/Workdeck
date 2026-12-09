# Workdeck — Quick Notes Date Colors Design

**Date:** 2026-11-19
**Status:** Approved

## 1. Overview

The open notes in the quick notes panel color their due date with one rule: orange when the day is today or earlier, gray otherwise (`NotesPanelModel.detail(of:)` → `OpenItemDetail.due(_, isSoon:)`, drawn in `OpenItemRow.detail`). So yesterday's overdue note looks like today's, and tomorrow looks like next month. The date typed in the input is always tinted orange (`NoteTextView.apply`, `drawBackground`).

The user wants to see at a glance what is overdue, what is due today and what is coming up.

Decided with the user (2026-11-19), from mockups:

- **Four states.** Overdue, today, soon, later.
  - **Overdue:** a due time that has passed, even earlier today ("Today, 10:00" at 15:00 is overdue); a date without a time is overdue once its day is over.
  - **Today:** due later today, or today without a time (all day, until midnight, like Apple Reminders, even though its alarm rings at 09:00).
  - **Soon:** tomorrow and the day after (revised 2026-11-19 after trying it: six days lit up dates as far as next Monday).
  - **Later:** further ahead; stays gray as now.
- **Look:** colored text, no capsule (revised 2026-11-19 after trying variant C's capsules in the app).
- **Palette:** overdue red, today green, soon yellow (system colors, the panel is always dark). Revised 2026-11-19 from palette 3's today yellow / soon green: today is the "go" color.

### Goals

- The three states read apart at a glance, without reading the text.
- The row and the input agree: one rule decides the state for both.

### Non-goals

- Colors for notes without a due date (age, "→ Claude ran …"): unchanged, gray.
- Done rows: unchanged, gray.
- The "Reminds tomorrow at 09:00" / "Overdue since …" line while editing: unchanged.
- Sorting: unchanged (overdue first, then by due date).
- The notch, Sessions, Stats: untouched.

## 2. Approaches

1. **One pure classifier (chosen).** A `nonisolated` pure function turns a due date, `hasTime`, `now` and the calendar into the state. `OpenItemDetail.due` carries the state instead of `isSoon`; the row and the input's date tint both map the state to the same colors, kept with the panel's other colors in `NotesPanelStyle`. Testable, one rule.
2. **Color computed in each view.** The row and `NoteTextView` each decide from the date. Rejected: the rule would live twice and could drift, and views cannot be unit tested here.

## 3. Design

- **Classifier.** Next to `NotesDateText` (same day-offset logic: soon is day offset 1...2). With a time: `due < now` → overdue. Without a time: day before today → overdue. Then today, soon, later by day offset. Tests cover each boundary, including a past time earlier today, an all-day today, offset 2 vs 3, midnight and a clock change.
- **Row.** The date in the state's color; later stays secondary gray. The selected row stays all white. The date redraws every minute (`TimelineView(.everyMinute)`), so a due time passing while the panel is open turns it red.
- **Input.** The recognized date's text color and its rounded background in `NoteTextView` take the state's color instead of `systemOrange`, from the date the draft parsed (`NoteDraft` / `NoteDateParser`). A date that lands on "later" draws in the secondary gray over the field's faint background, so a wrong reading still shows. Dimming (`dimmed`) applies as today.
- **Docs.** `docs/quick-notes.md` lines 19 and 48 describe the new colors. `CHANGELOG.md` gets an `### Improved` line under Unreleased. `make screenshots` at the end of the feature, since the quick notes panel looks different.

## 4. Left to the builder

- The type's name and where it lives (a small enum beside `NotesDateText` is expected).
- Whether the demo script (`NotesDemoScript`) needs a dated note per state so the screenshots show all three; it should if it does not already.
