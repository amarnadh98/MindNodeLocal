# 0048 — Apple Reminders two-way sync: a package sidecar, last-writer merge, tombstones

- **Status:** accepted (M8, F-TSK-4)
- **Date:** 2026-12-06
- **Context:** SPEC §5.6 F-TSK-4 asks for per-document, opt-in two-way sync with
  Apple Reminders via EventKit: title, notes, due date, priority, completion and
  a deep link map both ways; conflicts resolve last-writer-wins; deletions must
  not destroy the other side's data; all inbound changes are one grouped
  `MapCommand`; permission is requested only on opt-in (SPEC §12).

## Decisions

### 1. The link lives in `map.json`; the sync bookkeeping lives in a sidecar

`NodeTask.reminderID` is already part of the v1 `map.json` schema (SPEC §8.2),
so storing EventKit's `calendarItemIdentifier` per node is **not** a schema
change. What the schema does not have is a per-node sync timestamp, and adding
one would force a `formatVersion` bump and a migration for data that is not
user content.

The sync engine therefore keeps its own package entry:

```
My Map.arbor/
├── map.json
├── sync/
│   └── reminders.json
└── …
```

`sync/reminders.json` is document metadata (`ArborPackage` only moves its
bytes; the app's Reminders module owns the codec):

```jsonc
{
  "version": 1,
  "enabled": true,
  "listIdentifier": "EKCalendar…",
  "listTitle": "My Map",
  "inboxNodeID": "node-id",
  "deleteRemindersWithTasks": false,
  "nodes": {
    "node-id": {
      "reminderID": "EKReminder…",
      "lastSyncedAt": "2026-12-06T10:00:00.000Z",
      "lastReminderModified": "2026-12-06T09:59:00.000Z",
      "detached": false
    }
  },
  "tombstones": { "EKReminder…": "2026-12-06T10:00:00.000Z" },
  "lastSyncAt": "2026-12-06T10:00:00.000Z"
}
```

Consequences:

- `formatVersion` stays at **5**; no migration or fixture is needed, and files
  that never sync are byte-identical to before.
- The sidecar is metadata, so a sync pass that changes only timestamps marks
  the document edited and autosave persists it. It is absent until the user
  opts in.
- The deep link (`x-arbor://open?doc=…&node=…`) stored on the reminder is the
  recovery path: if the sidecar is lost (a copied `map.json`, a restored
  backup), an unclaimed reminder still re-attaches to the node it names.

### 2. One list per document, chosen or created; new reminders land under an Inbox node

The sheet offers every existing Reminders list plus "New list — <map name>".
The choice and its `EKCalendar.calendarIdentifier` are stored in the sidecar.
If the list disappears, sync reports "The Reminders list no longer exists" and
asks for another; it never silently creates a replacement list.

New reminders found in the list become children of a configurable **Inbox**
node. The sheet defaults to creating a level-1 "Inbox" node (one undoable
`addChild`, named "Add Inbox Node") under the first root, or a root when the
map has none. If that node is later deleted, the fallback is the first root
for that pass; the sheet lets the user pick another node.

### 3. Mapping

| Arbor node | Reminders (`EKReminder`) | Notes |
|---|---|---|
| `title.text` | `title` | inbound replaces the title with a plain `NodeTitle`; §8.3 runs are dropped when Reminders wins |
| `note` | `notes` | empty/whitespace normalizes to none |
| `task.due` (`YYYY-MM-DD`) | `dueDateComponents` (year/month/day) | date-only; a due *time* in Reminders is dropped, an all-day due is written |
| `task.priority` 1/2/3 | priority 1/5/9 | inverse: 0 → none, 1–4 → 1, 5–8 → 2, 9 → 3 |
| `task.done` | `isCompleted` | completion date is not stored on the node |
| — | `url` | `x-arbor://open?doc=<docID>&node=<nodeID>` (F-REL-5's form); Arbor owns this single URL field |
| `task.repeat` | — | **local-only**: Arbor's rule is not an EventKit recurrence rule and is preserved on inbound |

A reminder's `calendarItemIdentifier` is the link (`task.reminderID`).

### 4. Conflicts: later timestamp wins; ties go to the map

For a linked pair, the planner compares the mapped content. Equal content is a
no-op (only the remembered reminder timestamp refreshes). When content differs:

- local changed = `node.modified > record.lastSyncedAt`
- remote changed = `reminder.lastModifiedDate > record.lastReminderModified`
  (a missing record means "both changed")
- only one side changed → that side wins
- both changed → the later of `node.modified` and `reminder.lastModifiedDate`
  wins; an exact tie goes to the map.

When Reminders wins, the node changes arrive as inbound commands; when the map
wins, the reminder is updated. "Only one side changed" still compares content,
so a timestamp-only EventKit touch does not rewrite an unchanged node.

### 5. Deletions remove the link, not the other side's item

- **Reminder deleted in Reminders** → the node keeps its task and fields; only
  `task.reminderID` is cleared. Its sidecar record is kept with
  `detached: true` so the next pass does not recreate the reminder. Undo of
  that unlink is respected: a detached record never re-links automatically.
- **Task deleted locally** → by default the reminder is **left in the list**
  and the pair's reminder identifier is tombstoned for 60 days so it is not
  re-imported as a new node. The sheet's opt-in
  `deleteRemindersWithTasks` instead deletes the reminder (one EventKit
  deletion; not undoable). A failed delete also leaves a tombstone, never a
  duplicate import.
- **Task turned off** (`task = nil`) or the link cleared by undo → the record
  stays `detached`; the reminder is neither deleted nor re-imported.
- Turning sync off keeps the mapping, records and tombstones, so turning it
  back on does not resurrect deleted items and does not duplicate the
  reminders already in the list.

### 6. One pass = one grouped undo step

All inbound changes of a pass — title edits, note edits, task value changes,
new nodes, link assignments — are collected into ONE
`MapCommand.group(name: "Sync with Reminders", …)` and applied through the
document's `MapStore`. A multi-node pass therefore undoes in one ⌘Z. The
EventKit writes are external side effects and are not part of the undo stack.

The pass is deferred (no EventKit writes, no model writes) while a canvas
editor, outline editor or note editor has focus. The runner also freezes each
inbound change against the node's plan-time title/note/task and skips it if the
user edited the node while the pass was fetching, so a late pass can never
overwrite fresh typing. New nodes use the plan-time parent only if it still
exists, otherwise they are added at the top level instead of failing the group.

### 7. Triggers and permission

- **Document open**: if the sidecar says enabled and access is already
  granted, one pass runs; otherwise only a status row is shown. Opening a
  document never prompts.
- **Task edits**: every `MapStore` change schedules a pass debounced by 700 ms.
- **`EKEventStoreChanged`**: debounced the same way.
- **Retry**: a deferred pass retries in 1.5 s until the editing session ends.

Full Reminders access is requested only from (a) the sync sheet's explicit
opt-in and (b) Settings ▸ Integrations' "Allow Access…". The app declares
`NSRemindersFullAccessUsageDescription` and the sandbox entitlement
`com.apple.security.personal-information.calendars`. Denied, restricted and
write-only states each render a status row with the exact recovery guidance
and a button that opens the Reminders privacy pane; nothing else reads a
reminder.

No network is involved (SPEC §12): EventKit talks to the local accounts the
user already configured.

### 8. Test seam

`ReminderStore` is a protocol for the EventKit boundary. `ReminderMapping`,
`ReminderSyncPlanner` and `ReminderSyncRunner` are pure/headless and run
against a fake store in hosted tests: mapping both directions, last-writer
conflicts, reminder and task deletions, tombstone suppression, the Inbox
import, the deep-link re-attach, one-undo-step application and the
editing-deferral path.

## Alternatives rejected

- **Adding `reminderModifiedAt` to `map.json`**: forces a format bump and a
  migration for scratch data, and every sync pass rewrites the canonical
  model JSON. Rejected.
- **A UserDefaults/Application Support sidecar** (like the F-CAN-8 view
  state): keeps the package untouched but loses the mapping when the map is
  moved between Macs or restored from a file backup, while the reminder URLs
  keep pointing at the docID. Rejected; the package sidecar travels with the
  document.
- **Mirroring deletions in both directions by default**: destroys user data in
  the other app. Rejected; opt-in only, with a tombstone to break resurrection
  loops.
- **Syncing EventKit recurrence rules**: F-TSK-4's mapping does not include
  recurrence, and Arbor's repeat rule is a local convenience. Rejected.
