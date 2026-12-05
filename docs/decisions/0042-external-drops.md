# ADR-0042: External drops on the canvas and the outline

Date: 2026-12-05
Status: Accepted

## Context

SPEC §6.2 says a drop "from Finder or other apps" turns images into image
nodes, files into attachment nodes, "text, Markdown and OPML into a
hierarchy", and URLs into link nodes. F-OUT-4 says outline rows accept the
same external content: a drop on a row parents it there, a drop between
rows inserts siblings. Neither was implemented: the canvas registered only
`.fileURL/.png/.tiff`, and the outline accepted only its own row UTI.

`MapIO.PasteboardParser` already parses plain text, Markdown and OPML into
`PastedSubtree`s and builds one `MapCommand.insertSubtrees` with fresh ids
and timestamps, so the drop work is routing, placement and URL semantics —
not a second parser.

## Decision

1. **One classifier, both views.** `CanvasKit.CanvasDropClassifier`
   reads a pasteboard into its four external flavours: raw image bytes,
   file URLs, a URL plus an optional page title, and outline text with a
   declared format (`.opml`, `.markdown`, `.auto`). Canvas and outline
   consume the same classifier, so their acceptance rules cannot drift.
2. **Routing order is image → files → URL → text.** Image bytes keep the
   M3 image path. A file-URL drop whose files are all `.opml`, `.md`/
   `.markdown` or `.txt`/`.text` is read and parsed as a hierarchy; any
   other file drop stays attachment content. `public.url` wins over the
   text flavour because every URL drag also carries text; a plain text
   string that is exactly one URL is treated as a URL (a link node, not a
   one-row outline).
3. **Page titles come only from the pasteboard.** The node is titled from
   `public.url-name`, else from the `.string` flavour when it is neither
   the URL nor another URL, else from the URL itself. No network request
   is made to fetch a page `<title>`: SPEC §12/§2.2 forbid network access
   that the user did not enable. A URL without a scheme gets `https://` on
   the stored link, matching ⌘K's auto-https rule; the visible title keeps
   what the user dropped.
4. **Canvas placement.** A drop on a node parents the parsed hierarchy as
   that node's last children; empty canvas inserts roots. Text/Markdown/
   OPML roots dropped on empty canvas carry the same floating offset the
   double-click path uses (F-CAN-5), computed from a probe layout, so the
   result appears at the drop point. Only the first top-level root takes
   the offset; a multi-root drop keeps the rest at their auto slots.
5. **Outline placement.** On a row, the drop appends as the row's last
   child and unfolds a folded target in the same grouped step. In a gap,
   the new rows land as siblings directly below the row above the gap,
   using the same side-aware model index as an internal row drag
   (`OutlineCommands.insertIndex(below:)`): on a balanced root's left side
   "below" is a lower model index. A gap above a group's first child reads
   as the group's first child. Internal row reordering is unchanged.
6. **One drop, one undo step.** Every path builds one `insertSubtrees`
   command — grouped with `setOffset` or `setFolded` where placement needs
   it — through `MapStore.perform`. Nothing mutates the model in the view.
7. **Drop highlight is view state.** The canvas rings the node an
   in-flight drag would land on (`CanvasOverlays.dropHighlightID`) instead
   of changing the selection as the old file-drop code did. The selection
   only moves when the drop actually performs a command.

## Consequences

- Dragging text over the canvas no longer changes the selection just by
  passing over a node.
- A `.md`/`.opml` file dropped on the canvas becomes map content, not an
  invisible attachment; the same file type dropped on an outline row
  becomes a subtree there.
- URL titles are best-effort from the source app's pasteboard; the link
  always stores a usable URL.
- Mixed multi-file drops fall back to the attachment path (all files are
  attached) rather than partially parsing one and attaching the rest, so
  one drop still means one intent.
