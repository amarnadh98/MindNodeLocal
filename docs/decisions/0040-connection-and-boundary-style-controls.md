# ADR-0040: Connection and boundary style controls

- **Status:** Accepted
- **Date:** 2026-12-05

## Context

SPEC F-STY-2 requires Inspector ▸ Style to be context-aware for nodes,
text, branches, **connections** and **boundaries**, and F-REL-1/2 give
both relations a full visual vocabulary (connection label, color,
width, dash, arrowheads, curve/straight; boundary fill, stroke,
padding, title). The models and the `editConnection`/`editBoundary`
commands shipped in M3, but the inspector still showed a disabled
placeholder claiming the objects did not exist (audit §3.1 item 6) and
boundaries were not selectable at all. The model also had no boundary
fill or padding override: `ConnectionStyle` carried only the shared
stroke fields, and reusing the stroke `color` for the fill made one
picker change both.

## Decision

1. **Selection is the editor's context.** The canvas keeps three
   exclusive selections: nodes (`CanvasView.selection`), connections
   (`selectedConnectionIDs`) and boundaries (`selectedBoundaryIDs`, new).
   A boundary is hit-tested on its **outline stroke only** — never its
   interior — so it can wrap nodes without stealing their clicks. Every
   relation-selection change fires `onRelationSelectionChange`, which
   refreshes the inspector; a node or empty-canvas click clears the
   relation selection. Selected boundaries render with the same accent
   halo connections already had.

2. **Each pick is one command.** `RelationCommands.setConnectionStyle`,
   `setBoundaryStyle`, and `setBoundaryTitle` build one
   `editConnection`/`editBoundary` and return nil for a no-op (no
   phantom undo step). `performConnectionStyle`/
   `performBoundaryStyle` group one edit per selected relation into one
   undo step. Label and title text fields commit on Return, so typing is
   never one undo step per keystroke.

3. **Boundary-only style fields, optional and stamp-migrated.**
   `ConnectionStyle` — already reused on disk for boundaries — gains
   optional `fillColor` and `padding`. `color` remains the stroke;
   `fillColor` is an independent fill tint (rendered at the theme's 10%
   alpha). Both are optional with nil = the theme's value, so this is a
   **formatVersion 5** schema addition with a stamp-only
   `v4ToV5` migration and a `map-v4` fixture. Connections ignore the
   boundary-only fields and boundaries ignore the connection-only ones.

   **`color` never implies a fill.** A stroke-only override changes
   only the stroke (at the theme's 60% alpha) and leaves the fill at
   the theme's tint; only an explicit `fillColor` replaces it (at 10%).
   The two pickers are therefore fully independent, which is what the
   inspector promises: the Fill Tint row shows the theme tint with no
   override dot exactly when the renderer uses the theme tint.

4. **One renderer.** The new values resolve in
   `Theme.resolvedBoundaryStyle` and flow through the existing
   `SceneBoundary → BoundaryVisual → RelationRenderer` path, which the
   canvas rasters, export and Quick Look all share. Light/dark comes
   from the existing per-variant theme rebuild; no hex is persisted by
   the controls.

## Consequences

- The inspector's Style tab has three real contexts (nodes, connection,
  boundary) and no "coming soon" placeholder.
- Boundaries become first-class selectable/deletable objects; ⌫ removes a
  selected boundary (one grouped removal).
- A boundary's stroke and fill picks are independent; recoloring the
  stroke never changes the tinted fill, so the inspector's Fill Tint
  row (theme value + no dot) always matches what renders.
- `formatVersion` 5; pre-v5 files decode unchanged and keep their
  appearance. Any future boundary-only property should follow the same
  optional-field + stamp-step pattern until a breaking change forces a
  real migration.
