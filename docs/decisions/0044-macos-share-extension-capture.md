# ADR-0044: The macOS Share extension and its capture transfer

Date: 2026-12-05
Status: Accepted

## Context

SPEC F-INT-6 promises a **Share extension**: send text, a URL or an image
from another app (Safari, Notes, Finder) to Arbor, either as a new map or
into the Inbox document. The audit (backlog 10a) records it as the
missing half of M8's Services integration, and SPEC §11.2 already lists
`Extensions/ShareExtension/`.

Two constraints decide the architecture:

1. **The extension is a separate, sandboxed process.** macOS loads an app
   extension only when it is sandboxed, so it cannot open or edit a
   document in place. It must hand the payload to the app, which applies
   it through `MapStore`/`MapCommand` (SPEC §11.3, §14.1's undo rule).
2. **An app group container is not available on the default distribution
   path.** SPEC §13 B ships ad-hoc signed builds. On macOS an ad-hoc app
   that declares `com.apple.security.application-groups` *resolves* the
   group path but the sandbox denies every write into it (verified
   locally: `containerURL(forSecurityApplicationGroupIdentifier:)`
   returns the path, `createDirectory`/`write` fail with EPERM). A design
   that needs the group container would therefore work only for paid
   Developer ID builds — i.e. never for the owner's own builds.

The app already has the pieces an extension may legitimately use: the
`x-arbor://` URL scheme (F-INT-5) and the command-layer inbox append the
Services menu performs.

## Decision

1. **The payload travels over a named pasteboard.** The extension writes
   one versioned `StoredShare` (id, destination, title, content, optional
   PNG bytes) in `ShareTransfer` (MapAutomation) to
   `NSPasteboard(name: "com.arbor.share")` under the custom flavour
   `com.arbor.share.payload`, then opens `x-arbor://capture?id=<id>`.
   Named pasteboards are shared between sandboxed processes without an
   entitlement, do not touch the user's general clipboard, and survive
   the extension process exiting before the app reads. The pasteboard is
   **not** private to Arbor: any process in the login session can read,
   write or clear `com.arbor.share` (see the trust model below). The
   app's `SharePasteboard.take(id:)` decodes the value, checks the id and
   clears the channel only after a matching id — one shot, never replayed
   — and a mismatched or undecodable request leaves a real pending share
   untouched.
2. **The extension never mutates a document.** `ShareViewController` is a
   small AppKit sheet (optional title, destination, one button). It
   resolves the first supported attachment (image › web URL › text),
   downscales images to F-CNT-2's 2048 px long edge as PNG, writes the
   envelope and opens the capture URL. All map building lives in
   `ShareCapture` (MapAutomation), pure and unit-tested.
3. **The app applies a share exactly like its existing capture paths.**
   The new `x-arbor://capture` route runs `ShareImporter`:
   - **New map**: a fresh untitled `MapDocument` whose model comes from
     the same importer as `x-arbor://new` (text), or a root node carrying
     the link (URL, F-CNT-4) or the image asset (F-CNT-2). Identity and
     theme stay the untitled document's (ADR-0037).
   - **Inbox**: the `ServicesResponder` contract — find-or-create the
     Inbox node and append as **one grouped `MapCommand`** on an open
     document (one undo step) or **one atomic coordinated write** on a
     closed one. A title becomes the item's own node, so a page title
     plus a selection reads as one branch.
   An image is stored content-addressed before the command that references
   it, through `MapDocument.addAsset` (open) or a new `PendingAsset`
   argument on `HeadlessMapEditor.apply` (closed).
4. **No inbox configured is a lossless fallback, not a failure.** The
   extension cannot read the app's inbox bookmark, so an "Inbox map"
   share may arrive with no destination. The app opens it as a new map
   and explains where to choose one (Settings ▸ Integrations). Content is
   never dropped.
5. **The envelope is versioned and size-capped.** `ShareTransfer`
   refuses a raw value over 48 MB (`transferTooLarge`) *before*
   `JSONDecoder` runs, then refuses a future version
   (`unsupportedVersion`) before decoding the payload. An image over
   24 MB (`maximumImageBytes`) is rejected on the way in and out, and an
   image on a text/link payload is refused (`unexpectedImage`) so no
   orphan asset can be created. The app then validates the image itself:
   it decodes with ImageIO, rejects unreadable bytes, downscales anything
   over a 4096 px long edge to PNG, and only then stores the
   content-addressed asset (the node's display size follows the validated
   pixels, not the envelope's claim).

   **Trust model.** The channel is the same as `x-arbor://add`: any
   process in the session can write a payload and open the capture URL.
   The id is *correlation*, not authentication — it connects a request to
   a payload, so a stale or stray link cannot apply an unrelated share.
   The app therefore treats the value as untrusted input: decode, check
   the id, validate the URL against `ArborLink`'s http/https allow-list,
   and only then build a command.

## Consequences

- Works on the ad-hoc path (SPEC §13 B), with no new entitlements beyond
  `com.apple.security.app-sandbox` for the extension. The app target is
  unchanged.
- The share sheet appears for `NSExtensionActivationSupportsText`,
  `…WebURLWithMaxCount: 1`, `…WebPageWithMaxCount: 1` and
  `…ImageWithMaxCount: 1`. Multiple attachments are not merged: the first
  supported one is captured (the sheet says so by showing only one item).
- Registration still depends on a signed, trusted install. Ad-hoc builds
  may not appear in the system share menu at all — the same honest
  limitation the Quick Look and Spotlight extensions already carry
  (`docs/io/system-integration.md`).
- The extension has no network access and no telemetry; nothing is
  fetched from a shared URL (SPEC §12). A URL is stored as a link.
- A second Arbor copy — or any other process — in the same login session
  shares the channel by name; the id in the capture URL makes a mismatch
  a readable error rather than a misapplied capture, and the channel is
  cleared only when the matching id is taken. The id correlates, it does
  not authenticate; the payload is validated as untrusted input.
- A capture URL delivered during launch is queued until launch and
  document restoration finish. Applying it earlier would headless-write
  the Inbox while a restoring `MapDocument` still holds the older model
  and autosaves over the share.

## Alternatives considered

- **App group drop folder** — the obvious macOS pattern, rejected because
  it cannot work on ad-hoc builds (see Context) and would make the
  feature disappear for the owner's own distribution path.
- **Payload inside the URL** — fine for short text, but a base64 image
  exceeds LaunchServices' practical URL size and long selections would
  truncate silently.
- **The general pasteboard** — clobbers the user's clipboard and forces
  the app to guess whether the clipboard is a share.
- **A Mach service / XPC listener** — the right tool for a persistent
  client, but far more machinery than one small payload, needs a
  mach-lookup entitlement, and still needs a launch story when the app is
  closed.
