# ADR-0038: Task due chips, priority badges and recurrence semantics

- **Status:** Accepted
- **Date:** 2026-12-05

## Context

The model has carried a task's `due`, `priority` and `repeat` since M3
(`NodeTask`), the details sheet writes them, and the filter engine reads
them — but no node ever drew a due date or priority, and completing a
repeating task only flipped `done`. F-TSK-3 promises "overdue tasks show
a red date chip" and a repeat rule that recurs. This ADR records the
decisions the spec leaves open: where the chips live, how the label and
the overdue boundary are defined, what a completion of a repeating task
means, and which rule syntax is accepted.

## Decision

1. **The chips live in the leading decoration column.** The due chip and
   the priority badge join the task checkbox and the marker row before
   the title; they are part of `NodeDecorations`, so the canvas, export
   and Quick Look all draw them through the one shared `NodeRenderer`.
   The chip's label is measured by the shared `TextMeasurer` at
   scene-build time and its width is a **layout input**
   (`NodeDecorations(due:)` → `NodeDecorationMetrics.leadingWidth` →
   `NodeRenderer.contentSize`, the same path the image block and tag
   pills use). Bigger text therefore widens the node rather than
   painting outside it.

2. **The chip label is relative near the present, absolute beyond it.**
   `TaskRecurrence.label(due:now:)` returns "Yesterday", "Today" or
   "Tomorrow" when the due day is within one day of `now`, otherwise a
   short "Dec 1" (and "Dec 1, 2027" when the year differs). The month
   names are the en_US_POSIX forms, matching the app's other literal
   strings; the *day* arithmetic always uses a Gregorian calendar in the
   user's time zone, because a due date is a calendar day, not an
   instant.

3. **Overdue means strictly before today**, not "before this instant".
   A due date equal to today is not red. The scene build takes an
   explicit `now` (defaulting to `Date()`), so host tests pin the day
   instead of depending on the clock.

4. **The colors are semantic, not theme fields.** The overdue chip is a
   solid semantic red with white text; the normal chip is a capsule
   tinted from the node's resolved `textColor`, so light and dark both
   read correctly and no `.arbortheme` schema change is needed. The
   priority badge (1–3) is a 14 pt filled square — high red, medium
   amber, low slate, white digit — because a priority is a semantic
   level, not a theme color. Theme-aware chrome around the badge (pill
   row, markers, title) is unchanged.

5. **Recurrence is pure and calendar-based.** `TaskRecurrence.advance(
   due:rule:now:calendar:)` steps a due date to the next occurrence that
   is **strictly after `now`'s day**: a task due today or overdue jumps
   forward one interval at a time, while a task completed early advances
   from its own due date (keeping weekday/month-day alignment). A
   missing or unparsable due date starts from today, so the first
   completion still schedules the next occurrence.

   Month and year steps keep a **day-of-month anchor** derived from the
   stored due date, because only `due` is stored (no separate anchor
   field and no format change): if the due day is its month's last day,
   every later occurrence keeps month-end semantics ("the last day stays
   the last day"); otherwise the anchor is that day-of-month, clamped to
   the target month's length. The step is measured from the **original**
   due day on every iteration, not from the previous clamped result, so
   overdue catch-up follows the same table as one-at-a-time completion.
   The tables are therefore 31 Jan → 28 Feb → 31 Mar → 30 Apr, and 29
   Feb → 28 Feb → … → 29 Feb in the next leap year. A consequence of
   storing only `due` is that once a non-month-end day clamps into a
   short month (30 Jan → 28 Feb), the stored day *is* that month's last
   day, so the next occurrence adopts month-end semantics (→ 31 Mar).
   Documented rather than guessed around: the alternative would need an
   extra persisted anchor field.

   Accepted rules (case-insensitive): `daily`, `weekly`, `monthly`,
   `yearly`, and the custom interval `every:<n>:<day|week|month|year>`
   (`every:2:week` = fortnightly). "custom" with no interval, `none`,
   nil or an unknown string cannot advance and returns `nil`. The details
   sheet still offers the four named rules; the custom syntax is read
   from the model (imports, future UI), and a nil result means a plain
   completion.

6. **Completing a repeating task schedules, it does not finish.**
   `MapCommand.completeOrReopen(ids:done:now:in:)` builds ONE command: a
   repeating open task is replaced by `.setTaskValue` with `done: false`
   and the advanced `due`; every other task flips through
   `.setTaskDone`. Reopening never advances. A mixed selection is one
   `.group(name: "Complete Task", …)`, whose inverse is exact per part,
   so one ⌘Z restores every task's previous `done`/`due`/`priority`/
   `repeat`. The checkbox click, ⌃⌘T and the progress ring's
   complete-all all go through this factory. Seeds that are already done
   and non-task ids produce no command (no phantom undo step).

7. **No file-format change.** `due`, `priority` and `repeat` already
   round-trip through SPEC §8.2, so `formatVersion` is not bumped and no
   migration fixture is needed.

8. **Accessibility speaks the chips.** The canvas row's value gains
   "due Dec 1" / "overdue Dec 1" and "priority 1" alongside the task
   state, so VoiceOver users hear what the chip shows.

9. **Chips refresh when the day does.** Scene rebuilds are driven by
   model changes and dirty nodes, so a map left open across midnight
   would otherwise keep "Today" on yesterday's date. Each document
   window observes `NSCalendarDayChanged`, `NSSystemClockDidChange` and
   `NSWorkspace.didWakeNotification` and performs a **full** scene
   rebuild (no command dirtied the label inputs). The rebuild reads an
   injectable `currentDate`, so hosted tests pin the day and post the
   notification instead of waiting for a real midnight.

   The label itself no longer builds a `DateFormatter` per call: it
   reads the day components and a fixed en_US_POSIX short-month table,
   keeping the labels byte-identical while removing ~863 ms from a
   5,000-node scene build (§11.8). A MapCore release-mode timing test
   guards the budget.

## Consequences

- Task metadata is visible on the canvas, in exports and in Quick Look
  from the same renderer, and a size change anywhere is covered by the
  existing incremental layout path (`setTaskDetails`/`setTaskValue`
  dirty the node).
- Completing a repeating task is undoing one command, not two; the
  task's history stays a single step in the undo menu ("Complete Task").
- A user who wants a repeating task to "end" must clear its repeat rule;
  this matches the model's single `done` flag and avoids inventing an
  occurrence log the spec does not ask for.
- The chip label's fixed English month names are a display detail, not
  stored data; a future localization pass changes `TaskRecurrence.label`
  only.
