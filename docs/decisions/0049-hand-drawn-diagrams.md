# ADR-0049: Hand-drawn diagrams beside the mind map

**Status:** Accepted. **Date:** 2026-12-24.

## Context

SPEC §2.3 ruled out a general whiteboard. The product owner wants one
offline app for learning that covers mind maps *and* Excalidraw-style
architecture sketches.

## Decision

1. **One canvas, one document.** `MapModel.drawings` is an optional,
   z-ordered array of `DrawElement` in the mind map's coordinate space
   (`formatVersion` 7; older files migrate by simply lacking it). A pure
   diagram is a document with no nodes.
2. **One command.** `setDrawings` replaces the array and is its own
   inverse. Gestures edit a working copy and commit once, on mouse-up.
3. **Bindings, not baked ends.** An arrow stores what it is attached to;
   `DrawingPlacement` resolves the visible route on every scene build. An
   arrow therefore follows a mind-map relayout with no model change.
4. **One renderer.** `SketchRenderer` turns a placed element into flat
   ink (paths with a fill or stroke). The canvas (Core Animation shape
   layers), PNG, PDF, SVG, print and Quick Look all draw that ink. The
   wobble is a pure function of the stored seed.
5. **Named colors** resolve per appearance; imported ones that match no
   name stay literal.
6. **No dependency.** The pen, hatching and Excalidraw JSON are our own
   code; the hand font ships with macOS.

## Consequences

- Shapes sit behind the mind map; strokes and text sit in front.
- Rotation came later; see the addendum.
- Everything drawn over the canvas lives in `CanvasLayerTree.content`;
  AppKit flips the backing layer, so the outer `root` is mirrored.
- Subtree export leaves drawings out: they belong to the page.

## Addendum: line labels and frames (2026-12)

- A line's label is the element's own `text`, not a second element. It is centred halfway along the *resolved* route, so it needs no stored position and follows every re-route. The renderer cuts the ink around it instead of painting a background patch, which stays correct over fills, in dark mode and in vector exports.
- `frame` is a shape kind. What it holds is decided by geometry when an edit starts (everything unlocked and fully inside), so there is no membership to store or to go stale. Only its edge and title can be grabbed; the inside belongs to its contents.
- Both ship within `formatVersion` 7, which has not been released.

## Addendum: pictures and search (2026-12)

- `image` is a shape kind whose `asset` names a file in the package's `assets/`, the store node images already use, so equal pictures are kept once. The caption is the element's `text`, drawn below the frame.
- The decoded picture travels on `PlacedDrawing`, so every renderer gets it from the scene. It is decoded up to 2048 px, separately from the 512 px node thumbnails.
- An image without a node to go to becomes a picture when the document has drawings or no mind map, and a new image node otherwise.
- Copying puts the picture files on the pasteboard next to the elements, so they can be pasted into another document.
- A search match in a drawing carries the drawing's id with the field `drawing`. Replacing is one `setDrawings` command inside the same undo step as the nodes.

## Addendum: rotation, saved shapes and starters (2026-12)

- An element keeps its upright frame plus an `angle` around its middle. Ink, text and hit tests are worked out upright and turned once, as a transform on the layer, the export context or the SVG group, so turning never redraws the wobble. A line or pen stroke has its points turned instead; a frame stays upright because geometry decides what it holds.
- An attached arrow aims at a spot in the target's upright frame, turned with it. Elbow and curved routes leave from the upright box around the turned shape.
- "My Shapes" are plain JSON files with their pictures inside, outside any document. A placed shape is a copy: changing or deleting the saved one leaves diagrams alone.
- SVG pictures are stored as they are and drawn to a bitmap by AppKit when shown.
- Starter diagrams are ordinary drawings built in code, with no link back once inserted.

## Addendum: filled outlines, borderless shapes and pen input (2026-12)

- A line whose ends meet (within 8 pt, more than three points) is a loop. With a fill it is an area: it paints, layers, exports and takes clicks like a shape (`DrawElement.liesBehindMap`). Published Excalidraw libraries draw most icons this way, so a separate polygon kind would only have needed converting.
- `DrawStyle.stroke == "none"` leaves the outline out. It is allowed only where a fill still shows (`staySeen()`), and never carries over to the next element, so nothing can become invisible.
- Text imported from Excalidraw is measured again on the way in: its box was sized for another font, and Core Text drops lines that do not fit.
- While the pen is in hand the app turns off mouse coalescing, which otherwise straightens quick strokes. The setting is app-wide, so the canvas under the pointer sets it.
- The board remembers each element's placement and works out only what changed (`DrawingPlacement.Memory`).
