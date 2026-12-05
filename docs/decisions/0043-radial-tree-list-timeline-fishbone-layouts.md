# ADR-0043: Radial, tree/list, timeline and fishbone layouts

- **Status:** Accepted
- **Date:** 2026-12-05

## Context

SPEC §5.3's F-LAY-5…8 (radial, tree/list, timeline, fishbone) were listed
as P1 structures, but `LayoutStructure` only resolved the balanced,
right/left, org up/down and logic-chart cases. The inspector therefore
could not offer them, and even a hand-edited `node.structure` string
fell back to the balanced map. The audit (item 9, §3.3 item 13) calls
for four dedicated placers behind the existing
`TreeLayout.layout(root:structure:spacing:)` switch, plus connector
geometry so their branches read correctly.

## Decision

1. **Four dedicated placers, not tidy-tree transforms.**
   - `RadialLayout` gives every node an angular wedge proportional to its
     subtree's leaf count. Nodes on one depth share a ring radius chosen
     as the larger of (a) the previous ring plus both rings' largest
     bounding radius plus the level gap, and (b) the radius at which every
     node's bounding circle fits inside its wedge with half a sibling gap.
     That makes same-ring and adjacent-ring overlap impossible by
     construction for arbitrary node sizes. The root stays at `(0, 0)`.
   - `TreeListLayout` stacks pre-order rows and sets `x = depth × indent`
     (indent = level gap + sibling gap), so every node owns a distinct
     row and overlap cannot occur regardless of width.
   - `TimelineLayout` puts level-1 milestones on a horizontal spine,
     alternating above/below it, and lays each milestone's descendants
     with the org engine (up for above, down for below). Every milestone
     subtree reserves a disjoint horizontal band.
   - `FishboneLayout` places each level-1 child's left-edge midpoint on
     the ±60° ray from the head's right-edge midpoint; its descendants
     are the one-sided horizontal bones. Rib bands are disjoint.
2. **Stored strings are additive.** New raw values are `radial`,
   `tree.list`, `timeline` and `fishbone`. `Node.structure` has always
   been an optional string; no schema key was added. `formatVersion`
   therefore stays 4: an older reader decodes an unknown string and
   `SceneGeometry.rootStructure` falls back to the balanced map, exactly
   as it already did for any unknown value. A canvas test pins that
   fallback.
3. **Connector geometry follows the structure.** The canvas picks
   anchors per edge: down/up for tree/list, horizontal at the timeline
   head then vertical inside a milestone, right for fishbone ribs, and
   the nearest horizontal/vertical side for radial. Root "+" handles
   expose all four sides for radial, below for tree/list, and right for
   timeline/fishbone.
4. **Incremental == full by construction.** The four placers are not
   per-level tidy-tree contour stacks, so they do not reuse
   `LayoutState` entries. `IncrementalLayout.update` materializes the
   source tree for these structures and runs the same full placer; the
   result is bit-identical to `TreeLayout.layout`. This costs one full
   pass per edit for these four structures only, while the tidy-tree
   structures keep their cached incremental path.

## Consequences

- The inspector's Layout structure picker lists all ten implemented
  structures; F-LAY-9/10 (brace, matrix) remain post-1.0.
- Release-mode 5k-node layouts measured locally: radial 1.3 ms,
  tree/list 0.3 ms, timeline 4.2 ms, fishbone 4.1 ms — inside the
  SPEC §11.8 10 ms full-layout budget.
- The generic structure suites now cover all ten structures: every node
  once, root at origin, no overlaps on random trees, determinism and
  incremental equality. Structure-specific tests pin wedge
  proportionality, indentation, timeline alternation and the ±60° ribs.
- No migration or fixture is required, and older readers cannot crash on
  a newer map's structure string.
