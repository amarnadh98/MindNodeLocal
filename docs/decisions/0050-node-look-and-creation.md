# ADR-0050: One node look, visible blank nodes, branches that stay put

**Status:** Accepted. **Date:** 2026-12-24.

## Context

New nodes were sometimes a box and sometimes only an underline, because
themes picked the shape by depth. A blank node was a sliver, the shape
could not be changed while typing, and adding a node could throw existing
branches to the other side of the root.

## Decision

1. **`NodeLook`** (boxes, lines, or by level) is a map-wide choice stored
   in the theme patch. New maps use boxes at every depth; existing maps
   keep what they had.
2. The shape toggle works while typing and keeps the draft.
3. A blank node is measured from its placeholder, so it has a node's size
   from the first frame.
4. Automatic sides are stable: a new branch joins the lighter side and
   branches already placed do not move. Balance Map still repartitions.
5. Titles are centred on their cap height (`FontSpec.opticalLift`) in the
   canvas, the editor and every export.

## Consequences

The SVG golden file moved its baselines by 2 to 3 points.
