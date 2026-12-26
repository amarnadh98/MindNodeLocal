# ADR-0052: Pasted Mermaid becomes a drawing

**Status:** Accepted. **Date:** 2026-12-26.

## Context

Architecture notes, READMEs and AI answers write diagrams as Mermaid text.
Someone learning offline wants to keep and edit them beside the mind map.
The official renderer is JavaScript and would need a web view and a large
bundled dependency.

## Decision

- `MermaidIO` (MapIO, no dependency) reads flowcharts (with subgraphs), sequence,
  class, state and entity-relationship diagrams, and returns ordinary `DrawElement`s. Nothing remembers
  the Mermaid source, and there is no export to Mermaid.
- Paste recognises it, bare or as one fenced block. Text that merely contains
  a diagram, and diagram types we do not read, paste as words like before.
  Draw ▸ Insert Diagram ▸ Mermaid from Clipboard makes it discoverable.
- Flowcharts are laid out in layers (longest path). Every subgraph gets a lane
  of its own across the layers, so a frame holds its own nodes and no others.
  This can be wider than Mermaid's result. Links across several layers bend
  around what lies between.
- Mermaid's own colours and classes are ignored: palette names keep the
  drawing readable in light and dark.

## Consequences

No file format change. Class, state and entity diagrams share the flowchart
layout. A class or table is one box with its members as text, so it moves,
restyles and takes arrows as a whole. Crow's feet are written out instead
("1 to many"), and hollow heads become the closest head we have.
