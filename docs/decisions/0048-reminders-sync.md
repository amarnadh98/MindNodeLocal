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

**Switching lists moves the links, it does not strand them.** `enable` notices
that the stored list identifier changed and marks the next pass `relink`: a
node whose reminder is not in the new list is re-attached to an unclaimed
reminder that already carries its deep link (or, failing that, a URL-less
reminder with the same title) — otherwise the reminder is recreated in the new
list from the node's content and the node's link is rewritten to the new
identifier. The old list's reminder is left alone (it is the user's), nothing
is tombstoned, and no task is unlinked or imported as a duplicate. The same
"adopt, don't duplicate" rule keeps a re-created list from doubling the map.

New reminders found in the list become children of a configurable **Inbox**
node. The sheet defaults to creating a level-1 "Inbox" node (one undoable
`addChild`, named "Add Inbox Node") under the first root, or a root when the
map has none. **The Inbox is created by `enable` itself, after the permission,
list and state steps succeeded**, so a failed opt-in leaves the map untouched;
a nil choice means "create one". If that node is later deleted, the fallback is
the first root for that pass; the sheet lets the user pick another node.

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
  `detached: true` and `detachReason: "reminderGone"` so the next pass does not
  recreate the reminder.
- **Task deleted locally** → by default the reminder is **left in the list**
  and the pair's reminder identifier is tombstoned for 60 days so it is not
  re-imported as a new node. The sheet's opt-in
  `deleteRemindersWithTasks` instead deletes the reminder (one EventKit
  deletion; not undoable). A failed delete also leaves a tombstone, never a
  duplicate import.
- **Only an explicit delete command mirrors into Reminders.** The coordinator
  records the node ids of a forward `deleteSubtrees`/`deleteNodePromotingChildren`
  (groups included) and the planner forgets — and, if opted in, deletes — only
  those records. Undo, redo, revert, an import undo and a reload therefore
  never delete a reminder: the record simply waits for the node to come back,
  and a redo re-links it.
- **Task turned off** (`task = nil`) → the record stays detached
  (`detachReason: "taskOff"`); the reminder is neither deleted nor re-imported.
  **Turning the task back on relinks it**: the same reminder when it still
  exists, otherwise the record is dropped and the task earns a fresh reminder
  in that same pass. The same repair covers **undo of a link assignment** (a
  record whose link vanished under it): no dead record is left behind.
- **A reminder whose deep link names another document or node** is never
  merged, adopted or driven. The node's link is dropped and its record is
  marked `detachReason: "foreign"`, so a copied map cannot fight the original
  over one reminder.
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
- **`EKEventStoreChanged`**: debounced the same way, except that the echo of
  our own commit is ignored for a 2 s window (see §9).
- **Retry**: a deferred pass retries in 1.5 s until the editing session ends.
- **Serialized**: one pass runs at a time. A trigger (manual Sync Now, a task
  edit, an EventKit change) that arrives mid-pass queues exactly one follow-up
  instead of starting a second pass, so two passes can never interleave their
  sidecar writes.
- **List lookup is cached** for 60 s (`lists()` is not re-read on the main
  actor for every pass); a pass whose list is absent from the cache refreshes
  once and then reports "The Reminders list no longer exists".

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
editing-deferral path. `MapDocument.remindersBackendOverride` injects the fake
into a document's real coordinator, so the lifecycle itself (list switching,
pass serialization, the notification echo, Inbox creation) is tested too.

### 9. One reminder, one node, one document — and an idle pass is free

The first implementation let two nodes (or two documents) claim one
`reminderID`. Each wrote the reminder, EventKit echoed `EKEventStoreChanged`,
the other side re-read it and wrote back: an endless EventKit-write and
document-dirtying loop. The rules that make repeated passes stable:

- **Duplicates and pastes never inherit a link.** `MapCommand.duplicate` and
  `MapIO.PasteboardParser.insertCommand` clear `task.reminderID` on every
  copied node — a copy is a new task that earns its own reminder.
- **A pass dedupes links.** Linked nodes are ranked record-owner first, then
  oldest, then id; the first keeps the reminder and every later claimant is
  unlinked (and gets its own reminder on the following pass). The keeper's
  reminder is never rewritten on behalf of the copy.
- **Deep links are authoritative for ownership.** A reminder whose
  `x-arbor://open?doc=…&node=…` names another document (or another node) is
  never merged with this node; the node is unlinked and permanently detached.
  A reminder that names one of this document's nodes is also never imported as
  a new node, so a stale link cannot duplicate a task.
- **A duplicated package opens detached.** A copy of a map carries the
  original's docID, links and sidecar. On open, `MapDocument` detects a live
  document that already owns that docID, mints a fresh docID, strips every
  `task.reminderID` and clears the sidecar (sync off, no records); Library ▸
  Duplicate does the same to the copy on disk (reusing the package wrapper so
  assets and review logs survive). Turning sync on in the copy is the explicit
  opt-in that creates fresh reminders — it can never drive the original's.
- **An idle pass changes nothing.** A pass with no EventKit write and no map
  change returns a byte-identical sidecar: no `lastSyncAt` bump, no
  document-dirtying autosave. Equal-content pairs only refresh the remembered
  reminder timestamp when it actually differs. Without this every 700 ms
  debounce would mark an untouched map edited.
- **Our own writes do not re-trigger us.** The runner reports how many
  EventKit writes it performed; the coordinator ignores `EKEventStoreChanged`
  for a 2 s window after such a commit. A change after the window is another
  app's edit and syncs normally.

Regression tests (`RemindersSyncTests` + the stability extension) cover: a
duplicated task settling after two passes with zero further writes, a foreign
deep link never driving the reminder, an idle pass leaving the sidecar alone, a
list switch recreating and re-attaching links, off→on relinking, undo of a
link repairing itself, an undone paste never deleting a reminder, the delete
command extraction, the detached-copy reset, one-pass-at-a-time
serialization, the cached list lookup, and the self-echo guard.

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
