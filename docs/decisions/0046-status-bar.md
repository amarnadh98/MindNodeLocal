# ADR-0046: The document status bar

Date: 2026-12-06
Status: Accepted

## Context

SPEC §4.1 draws a status line under the canvas — "zoom 100% · 42 nodes ·
3/7 tasks · filter: #exam" — and says it auto-hides. The audit (§3.2
item 11) found no status bar at all, and Settings ▸ Appearance carried a
disabled "Show status bar — Not built yet" row. The window's main view is
swapped between the canvas, the outline and the side-by-side split
(⌘1/⌘2/⌘3), the inspector/notes panes can wrap the main view lazily, and
the canvas already hosts overlays (the minimap, tips, the filter bar).
The spec does not say whether the status bar reserves layout space,
where its preference lives, or how it updates without walking the model
on every camera frame.

## Decision

1. **The bar is an overlay, not a layout row.** `StatusBarView` is a
   22 pt `NSVisualEffectView` pinned to the bottom edge of whichever main
   view is showing, exactly like the minimap. `window.contentView` keeps
   being the canvas (or outline/split) instance, so the view-mode swap,
   the inspector split and the existing identity-based tests are
   untouched. When the mode changes the controller re-parents the same
   bar instance — only when the host view actually changes — and it
   never rebuilds. Outline mode attaches it to the outline pane;
   Side-by-side keeps it on the map pane, because a direct subview of an
   `NSSplitView` becomes a third pane. The minimap's bottom margin grows
   by the bar's height while both share the canvas. The floating find
   and filter bars dock **above** the strip's 22 pt (and re-dock when it
   toggles), so a ⌘1/⌘2/⌘3 re-parent can never cover the find field or
   steal its clicks.
2. **Counts are computed on model changes only.** `makeStatusBarSnapshot`
   walks the node map once per store change and caches node count and
   task done/total in the view; camera frames call `setZoom(percent:)`,
   which writes only when the whole percentage changes. No model walk
   happens on pan/zoom.
3. **The filter label resolves names.** The bar reads the existing
   `MediaCoordinator` filter (never a second source of truth) and maps
   tag ids through `model.tags` to `#name`, joining the filter's other
   terms in the same order as its query string. Filter changes call
   `refreshStatusBar()`; the filter remains view state.
4. **The zoom face is a reset control.** Clicking it goes to 100 %
   through `canvas.zoomToScale(1)`; when already at 100 % it fits the map
   (⌘9), the two destinations the toolbar's zoom pull-down offers. It is
   a borderless button whose VoiceOver label names both behaviours for
   the current percentage, plus a tooltip.
5. **Visibility is a per-user preference, on by default.** The key is
   `arbor.showsStatusBar`, shared by View ▸ **Show Status Bar** and
   Settings ▸ Appearance (the 1.0 spelling `ShowsStatusBar` is migrated
   once at launch). The menu item carries no key equivalent, so it
   cannot collide with the §6.1 map (checked by grep). Absent storage
   reads as visible. Both doors go through one
   `applyStatusBarPreference` path that updates EVERY open document
   window, so the menu checkmark, Settings and each strip agree.
6. **Light/dark, Reduce Transparency and VoiceOver follow AppKit.** The
   visual-effect material is `.underWindowBackground` (the same fallback
   path the minimap uses), labels are `.secondaryLabelColor` at the small
   system size, and the bar is one labelled accessibility group with a
   readable summary.
7. **Deviation from SPEC §4.1's drawing.** The spec sketches a
   full-window-wide status line that auto-hides. Arbor instead makes it a
   per-main-pane overlay at the very bottom, shows it by default, and
   leaves hiding to the shared preference (View ▸ Show Status Bar,
   Settings ▸ Appearance). Auto-hiding was rejected as unpredictable
   chrome: the find bar needs a fixed bottom edge to dock against, and a
   strip that vanishes on its own would move the minimap and the bars
   underneath the pointer. The full-width row would also have to nest a
   new content view around the canvas/outline/split swap, breaking the
   view-identity contract the mode switch and the inspector rely on.

## Consequences

- The status bar adds no content-view nesting and no layout thrash; the
  minimap and contextual bar keep their existing overlay rules.
- A map edit is the only cost: one O(nodes) count pass, already inside
  the store-change path. Camera moves write a string only when the zoom
  percentage changes.
- The Settings row is now wired, and the menu checkmark plus the
  preference round-trip are covered by hosted tests alongside the
  counts/filter values and the click-to-reset zoom.
