# ADR-0039: Cross-map links resolve through the library index; "Linked From" is a popover

- **Status:** Accepted
- **Date:** 2026-12-05

## Context

SPEC F-REL-5 promises two things that stopped one layer short:

1. **Cross-map node links open the target.** `x-arbor://open?doc=…&node=…`
   already routed same-document jumps, but another document went to
   `DocumentWindowController.onOpenExternalDocument` — a closure that no
   code path ever assigned. Every such click was a silent no-op (the only
   trace was a "deferred" log line). The Concept Index also writes links,
   in the path form `x-arbor://<docID>/<nodeID>` (`MapLibrary.ArborLink`),
   which `MapCore.ArborLink.parse` did not accept at all — those links
   parsed as an empty same-document jump.
2. **Backlinks are visible.** The requirement says an inspector "Linked
   From" section fed by the library index (F-LIB-3). The index query
   existed (`LibraryDatabase.backlinks(toDocID:nodeID:)`, shape-backed
   from indexed `links` rows); no UI consumed it.

Constraints on this slice: inspector Style is being edited by another
agent, so `InspectorStyleTab.swift` must not change; a dead link must
never fail silently; the resolution path should reuse
`AutomationRouter`'s `x-arbor://open` machinery rather than duplicate
its front/select/async-open logic.

## Decision

1. **One router, assigned at window creation.**
   `ExternalLinkRouter` (App/Sources/Links) is the open path for a
   `(docID, nodeID)` link. `MapDocument.makeWindowControllers()` assigns
   `controller.onOpenExternalDocument` once, so every window — existing or
   opened later — carries it. `openArborLink` simply forwards to the seam.

2. **Resolution ladder = open document → library index → recents/scan.**
   The docID resolves against the open documents first (their model ids
   are authoritative), then the library index (`LibraryDatabase.entry(docID:)`,
   added here — case-insensitive because links lowercase ids and the model
   need not), then the existing `AppMapDirectory` recents + container scan
   for a map the index has not seen yet. The index reaches the router
   through the `LinkIndexProviding` protocol (`LibraryCoordinator`
   conforms at launch); tests inject a coordinator or a fake. The index is
   *not* opened a second time — one SQLite connection, owned by the
   Library, stays the source of truth.

3. **Opening reuses `AutomationRouter`.** `AutomationRouter.openResolvedMap(at:docID:node:)`
   fronts an open document in place or opens the exact resolved URL via
   `NSDocumentController`, then selects/centres the node after load —
   the same helpers as the URL-scheme route. No second open-path
   implementation.

4. **Dead links surface.** When nothing resolves, a non-modal warning
   sheet on the window that carried the click reads **"Linked map not
   found"** and names the reference. Nothing is created, moved or
   mutated.

5. **Both link forms parse.** `MapCore.ArborLink.parse` now accepts the
   query form (SPEC) *and* the path form the Concept Index writes. This
   is backward compatible: the path form was unparseable before, so no
   stored link changes meaning.

6. **"Linked From" is a popover, not an inspector section.** Format ▸
   Linked From… (enabled with a selection) opens a small transient
   popover anchored to the selected node, showing one row per indexed
   backlink (node title, document title, path as tooltip). Rows are
   buttons that follow the link through the same router; the list is
   view-only. This keeps the requirement reachable when the inspector is
   hidden, avoids the file under concurrent edit, and gives the keyboard
   a menu door (§14.1 item 2) without inventing a shortcut. A future
   inspector Node tab can host the same `BacklinksPanelController`
   content — no data-layer change is needed.

No schema change; no new dependency; no network I/O. The index query is
read-only and disposable, as ADR-0016 specifies.

## Consequences

- Cross-map links work from a node badge, ⌥⌘K, and the Concept Index's
  generated links, and a moved/deleted target explains itself instead of
  doing nothing.
- Backlinks are visible but not (yet) in the inspector; SPEC §5.12's
  wording is satisfied in substance, and ADR-0039 records the placement
  difference for the inspector Node tab's later owner.
- Resolution depends on the index having seen the target. Unindexed
  targets still work if open, in Recents, or in the app's container; a
  library-only folder not yet scanned is reported as not found, which is
  honest and recoverable by opening it once.
