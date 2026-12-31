# ADR-0045: Notes get three surfaces — the popover, a floating window and a persistent sidebar

- **Status:** Accepted
- **Date:** 2026-12-05

## Context

SPEC F-CNT-1 (P0) asks for a Markdown-backed note on every node,
opened from ⇧⌘K or the toolbar as a popover **that can be detached to
a floating window**, and switchable to a **persistent Notes sidebar
that follows the selection**. The audit (§1, backlog item 7) found only
the popover: a transient 340×300 SwiftUI `TextEditor` with a preview
toggle, one `setNote` on close, and no way to keep a note visible while
working elsewhere on the map.

Three things were unspecified: how a second trailing split item should
coexist with the M2 inspector, how live Markdown styling should relate
to the stored text, and how a per-keystroke editing surface can still
be one undo step. §8.3 says notes are CommonMark plus GFM and that the
editor is "WYSIWYG-ish: TextKit 2 with live Markdown styling … which
hides the markup when the caret leaves"; the task scope is live
styling while keeping plain Markdown as the stored format.

## Decision

1. **One inspector split hosts both trailing panes.** The existing
   `InspectorPaneController` (the window's `NSSplitViewController`)
   gains a Notes item beside the inspector. Either pane toggles
   independently; the split is created lazily around the current
   content view and torn down only when neither pane remains. `isInstalled`
   keeps its meaning ("the inspector item exists"), and a new `hasSplit`
   covers the view-mode swap. Docs without a pane keep the plain canvas
   content view exactly as before.
2. **Three surfaces share ONE editor.** `NoteEditorViewController`
   hosts a TextKit 2 `NSTextView` and is used by the popover, the
   detached `NSWindow` and the sidebar. The popover's Detach button
   hands its live text **and its session token** to the floating window
   **without committing**, so typing → detach → close is still one
   editing session. Detaching while a window for that node is already
   open hands the live text to that window (it adopts the token) instead
   of focusing it on a stale note and dropping the hand-off. The
   floating window is bound to its node id, titled with the node text
   and follows title changes; it is not a second selection follower.
3. **Plain Markdown is the stored text; the editor styles it live.**
   `MarkdownNoteStyler` applies attributes on every change — headings,
   bold, italic, inline/fenced code, quotes, task lists, bullets, links,
   strikethrough — and dims the syntax markers instead of removing them.
   Hiding markup would desynchronise the caret from the stored string;
   keeping it visible guarantees that what saves is exactly what was
   edited. Dynamic system colours keep light/dark correct. The regexes
   are compiled once, and typing restyles only the affected paragraph
   (expanded to the enclosing fenced code block), not the whole note;
   IME marked-text composition defers both styling and the session
   update until the composition commits.
4. **One editing session is one undo step, scoped by an explicit
   token.** `NoteEditingSession` commits on ~1 s idle, focus loss,
   selection change and surface close. Every commit carries the
   session's `NoteEditSessionToken`; `MapStore` coalesces consecutive
   `setNote`s only when both the node **and** the token match.
   `MapCommand.continuesEdit` therefore never merges an unrelated
   `setNote` — Find & Replace, an AI summary, automation — into an open
   note session, nor two consecutive Replace presses together. The
   session's end calls `MapStore.closeEditSession()`, giving the next
   session a fresh step. The committed text is never dropped on
   click-away.
   - **Save/quit flush.** `MapDocument.fileWrapper` (every save,
     autosave included), `MapDocument.canClose` and
     `ArborApplication.terminate` flush every open note surface first
     (AppKit reviews unsaved documents before it calls
     `applicationShouldTerminate`, which is too late). Words being typed
     on the canvas are committed at the same points, except by a timed
     autosave, which would end the typing. Pending note text is committed
     without ending its session, so a write or a quit can never lose a
     keystroke and the commit dirties the document so AppKit prompts.
   - **A save is also an undo-step boundary** for an open note session
     (`closeEditSession()` after the flush). This is deliberate and
     unavoidable: `NSDocument`'s change-count tracking advances only
     when a new undo group closes, so an undo group that spanned a save
     would let undoing past the save point look clean while the model
     differs from the file. Text typed after a save is therefore its
     own step; the text before the save is never lost.
5. **Deletion is a first-class state.** A store change refreshes every
   surface: the sidebar clears to its empty state when its node is
   deleted, the popover closes, and a detached window closes without a
   write (there is nowhere to commit). Undo that restores the node lets
   the next selection load it again.
6. **Persistent, non-colliding chrome.** View ▸ Notes Sidebar uses
   ⌥⌘N (grep-checked against the live menu) and persists in
   `DocumentPreferences.notesSidebarVisible`, matching the inspector's
   ⌥⌘I behaviour. Hiding the sidebar ends its session and forgets its
   node binding; showing it always (re)binds a session for the current
   selection, so ⌥⌘N twice never leaves typing aimed at a dead session.
7. **External changes never leave a stale surface.** When the model's
   note changes under an open surface (AI, undo/redo, another surface,
   automation), the session's baseline always follows the model. A
   surface with no pending local text adopts the external text even
   while it has focus; a surface with pending text keeps its live text
   and commits it as the deliberate last writer. An external
   `replaceText` also clears the text view's local typing undo stack so
   ⌘Z can never step into pre-replace text.


## Consequences

- Notes are reachable without a modal popover: the sidebar is a
  selection-following editor, and the floating window keeps one node's
  note on screen while the user works elsewhere.
- The editor is keyboard/VoiceOver-accessible (the text view's label
  names the node, the Detach button is labelled) and inherits find,
  spell check and the standard text-editing machinery; ⌘-click opens a
  link from the editable note.
- `MapCore` and `CanvasKit` gain no AppKit dependency; the package
  change is the token-scoped `setNote` coalescing rule, covered by store
  tests. Hosted tests cover selection following, hide→show rebinding,
  the one-step session, detach hand-off (including into an already-open
  window), save-time flushing, external-change reconciliation while
  focused, deleted-node behaviour, partial restyling and the 50k-
  character keystroke budget.
- Per SPEC §8.3, markup hiding on caret exit is deliberately not
  implemented yet; the marker-dimming pass is the documented, robust
  step toward it and a later styling pass can hide markers without
  changing the stored format.
