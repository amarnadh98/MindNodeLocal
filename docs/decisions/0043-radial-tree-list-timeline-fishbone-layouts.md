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
     construction for arbitrary node sizes. A child's wedge is floored at
     10° (or an equal share when even that does not fit), so a wildly
     unbalanced tree cannot drive the ring-fit radius to infinity. The
     root stays at `(0, 0)`.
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
   anchors per edge: horizontal at the timeline head then vertical inside
   a milestone, right for fishbone ribs, and the nearest horizontal/
   vertical side for radial. Tree/list draws an **outline rail**: the
   connector leaves the parent's bottom edge at a rail halfway between
   the two columns and enters each child's left mid-edge. Because the
   rail is strictly left of the child column, a wide parent's connector
   can no longer sweep across an earlier sibling row (the regression an
   actual-cubic geometry test now pins).
4. **The Node Well follows where children grow.** A node with branches
   puts its "+" on the side those branches leave towards, so an
   above-spine timeline milestone grows upward even though its incoming
   spine branch runs horizontally; a childless timeline milestone uses
   its side of the spine. Radial roots offer a single "+" (its layout
   ignores side pins), tree/list roots below, timeline/fishbone roots
   right.
5. **Drag and arrow navigation read the structure, not the branch
   axis.** Sibling stacking for a drop is derived from the children's
   frames (`tree.list` rows are vertical; timeline/fishbone level-1
   milestones and ribs are horizontal; radial is ordered clockwise by
   angle around the parent), with the branch axis only as a fallback.
   Arrows mirror that: tree/list ↑/↓ walk visible rows and ←/→ go to
   parent/first child; timeline/fishbone ←/→ step between level-1
   siblings along the spine (← past the first returns to the head) while
   deeper subtrees keep the branch rules.
6. **Incremental == full by construction.** The four placers are not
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
  proportionality and the floored unbalance case, indentation, timeline
  alternation, the ±60° ribs, the tree/list rail on a wide parent,
  per-structure drop slots, Node Well sides and arrow semantics.
- No migration or fixture is required, and older readers cannot crash on
  a newer map's structure string.
