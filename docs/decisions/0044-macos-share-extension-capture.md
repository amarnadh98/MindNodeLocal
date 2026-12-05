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

1. **The payload travels over a session-scoped named pasteboard.** The
   extension writes one versioned `StoredShare` (id, destination, title,
   content, optional PNG bytes) in `ShareTransfer` (MapAutomation) to
   `NSPasteboard(name: "com.arbor.share")` under the custom flavour
   `com.arbor.share.payload`, then opens `x-arbor://capture?id=<id>`.
   Named pasteboards are shared between sandboxed processes without an
   entitlement, do not touch the user's general clipboard, and survive
   the extension process exiting before the app reads. The app's
   `SharePasteboard.take(id:)` decodes the value, checks the id and
   clears the channel — one shot, never replayed.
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
   refuses a future version (`unsupportedVersion`) before decoding the
   payload, and refuses images over 24 MB. The named pasteboard is
   readable by other processes in the session, so the app treats the
   value as untrusted input: decode, check the id, validate the URL
   against `ArborLink`'s http/https allow-list, and only then build a
   command.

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
- A second Arbor copy in the same login session shares the channel by
  name; the id in the capture URL makes a mismatch a readable error
  rather than a misapplied capture. The channel is cleared on every take.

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
