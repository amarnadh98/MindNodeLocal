# ADR-0047: Deepened outline — variable rows, options and type-select

**Status:** Accepted (M4). **Date:** 2026-12-06.

## Context

SPEC §5.9 (F-OUT-2/5/6) asks the outline for variable rows carrying
inline note previews, images, tags and task metadata, an open-tasks-only
filter and type-select, on a 5k-node map. The M4 outline drew a fixed
24 pt single-line title with trailing note/link/tag glyphs, which is
below MindNode's outline density and makes task metadata invisible in
this view even though the canvas has drawn it since M3.

## Decision

1. **One shared decoration value.** The outline does not re-derive
   `hasNote`, tags, task state or due labels. `OutlineDecorations`
   calls the canvas's `SceneGeometry.decoration` factory once per
   reload for the displayed ids, so the two views cannot disagree about
   what a due chip or a task mark is (F-TSK-1/2/3, F-TAG-1).
2. **One layout function.** `OutlineRowMetrics.layout` computes both
   the row height and the cell's frames from the same values: the
   title is measured by the shared `TextMeasurer` at the row's real
   width, the note adds at most two measured lines, and tags add one
   15 pt pill row. The height delegate and the row cell cannot drift.
3. **Memoized heights, incremental reload.** A height entry is keyed by
   a signature of the height-relevant node fields, the options, the
   row width and the depth. A reload prunes rows that disappeared and
   only re-measures a row whose signature changed. When the row
   projection (ids, depths) and options are unchanged, the controller
   reloads only the row indexes whose `Node` value changed and tells
   the outline those heights moved; a structural change (fold,
   reorder, filter) takes the full reload it already needed.
4. **Options are app-level and persisted** in UserDefaults like the
   inspector's visibility (`OutlinePreferences`): notes off by
   default (the outline stays dense), images and tags on. The View ▸
   Outline Options submenu is the editor and refreshes every open
   document window.
5. **The open-tasks filter is part of the pure projection.**
   `OutlineModel.openTaskScope` is one iterative post-order walk
   returning every not-done task plus its ancestors; the datasource
   reuses that cached scope for every `numberOfChildren`/`child` call
   instead of recomputing it. Folding still wins: a folded ancestor
   hides its open-task descendants.
6. **Type-select is pure and memoryless in the model.**
   `OutlineModel.typeSelectTarget` finds the first row after the
   current selection (wrapping) whose title starts with the typed
   prefix, case- and diacritic-insensitively. The controller keeps the
   typed prefix for 0.8 s between keystrokes; editing sessions keep
   the keyboard as before.
7. **Heights follow the width, and the width is part of the key.** A
   row's height is a function of the width it is drawn at, so the memo
   is keyed by the *content signature* — title, note, image block,
   task mark, due-chip width, tags, options and the row's own content
   width (which already encodes its depth) — rather than compared
   against one "current width" value. Two rows at different depths can
   therefore both hit the cache on the same reload. `columnDidResize`
   and frame-change notifications (a split drag included) clear the
   memo and re-ask the outline for every row's height, coalesced to one
   pass per runloop turn. On first show the view has no width yet, so
   `height(ofRow:)` answers the minimum row height and caches nothing;
   `viewDidLayout` measures every row once the real width arrives.
   Measuring against a fallback width would clip a wrapped title in a
   narrow pane, which is exactly the failure this avoids.
8. **The filter has a "recently inserted" allowance.** The open-tasks
   filter is a projection, so a node the user just dropped or created
   can be a non-task (or a not-yet-titled row from ⏎) and would vanish
   in the same breath as the drop. `OutlineCommands.insertedNodeIDs`
   reports what a command creates (or where it moves a node);
   `perform` records that set *before* the command, so the reload the
   store triggers synchronously includes it in the scope. The
   allowance survives the insert's own reload and the next one, then
   expires — and toggling the filter clears it immediately. Choosing
   visibility over a beep keeps a drop lossless (the node is in the
   document either way; refusing it would be the only thing that made
   the gesture feel rejected).
9. **The view chooses pills or the glyph, never the data.** Tag values
   are always resolved into the decoration, even when Show Tags is
   off; the row then draws the trailing tag indicator instead of the
   pill row. Hiding a display option must not delete the data another
   presentation reads. Likewise a decoded thumbnail reloads the
   outline's image rows, not just the canvas.

## Consequences

- Variable rows change the outline's vertical density; the row view's
  indent guides draw through the full (now taller) row.
- Notes/images/tags are view-only options and never dirty the
  document; hiding a note does not delete it.
- The filter is a projection over `node.folded`; reordering while the
  filter is active keeps working against the displayed rows.
- The height cache is bounded by the displayed rows (pruned on every
  reload), so a 5k-node map stores at most 5k signatures, not a
  growing history.
- A width change re-measures every displayed row once; AppKit only
  creates cells for the visible rows, so a 5k-node map pays one
  measurement pass, not 5k cell builds.
- The filter allowance is a small set of ids, pruned against the model
  on every reload; a node inserted while the filter is on stays
  visible after the filter is toggled off and back on (it is then in
  the normal projection — or not, as the filter says).
