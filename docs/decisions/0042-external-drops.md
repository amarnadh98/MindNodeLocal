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
   Only `http`, `https`, `mailto` and `file` URLs become link nodes (from
   either `public.url` or a bare URL string). Any other scheme — `todo:`,
   `x-apple:`, an app's private scheme — is outline text, so it becomes
   text nodes instead of a link the app cannot open.
4. **Canvas placement.** A drop on a node parents the parsed hierarchy as
   that node's last children; empty canvas inserts roots. A drop on a
   folded node unfolds it in the same grouped command, so the content is
   visible and the selection scrolls to it, exactly like the outline. Text/
   Markdown/OPML roots dropped on empty canvas carry the same floating
   offset the double-click path uses (F-CAN-5), computed from a probe
   layout, so the result appears at the drop point. Only the first
   top-level root takes the offset; a multi-root drop keeps the rest at
   their auto slots.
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
8. **Hover is types-only; payloads are read once on accept.** Both views
   validate a drag from `NSPasteboard.types` alone — never from `.string`
   or file contents — so `draggingUpdated` stays cheap for huge payloads.
   The NSString/file is materialised once in `performDrop`/`acceptDrop`.
   Text payloads larger than **2 MB** are refused with the system beep
   (no sheet: a modal panel in the middle of a drag is worse than the
   missing insert), and text files are size-checked from file metadata
   before any read. The cap protects the single undo step and the model
   from an accidental giant paste.
9. **Drags from the canvas's own editors are not drops.** The inline node
   title editor and the connection-label editor mark themselves as
   `CanvasInternalDragSource`; dragging selected text out of them and
   back onto the canvas is an edit, never a new node. This complements
   the existing `isEditing` guard for the session's whole lifetime.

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
- A drag from another app that declares only an unknown scheme falls back
  to text; the link node is never created for a URL Arbor could not open.
- A >2 MB text drop is a beep and no change: the user can still paste the
  content in smaller pieces or import the file.
