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
   hands its live text to the floating window **without committing**,
   so typing → detach → close is still one editing session. The floating
   window is bound to its node id, titled with the node text and follows
   title changes; it is not a second selection follower.
3. **Plain Markdown is the stored text; the editor styles it live.**
   `MarkdownNoteStyler` applies attributes on every change — headings,
   bold, italic, inline/fenced code, quotes, task lists, bullets, links,
   strikethrough — and dims the syntax markers instead of removing them.
   Hiding markup would desynchronise the caret from the stored string;
   keeping it visible guarantees that what saves is exactly what was
   edited. Dynamic system colours keep light/dark correct.
4. **One editing session is one undo step.** `NoteEditingSession`
   commits on ~1 s idle, focus loss, selection change and surface
   close. `MapCommand.continuesEdit` now coalesces consecutive
   `setNote`s on the same node, so the idle/focus commits share the
   session's first inverse; the session's end calls
   `MapStore.closeEditSession()`, giving the next session a fresh step.
   The committed text is never dropped on click-away.
5. **Deletion is a first-class state.** A store change refreshes every
   surface: the sidebar clears to its empty state when its node is
   deleted, the popover closes, and a detached window closes without a
   write (there is nowhere to commit). Undo that restores the node lets
   the next selection load it again.
6. **Persistent, non-colliding chrome.** View ▸ Notes Sidebar uses
   ⌥⌘N (grep-checked against the live menu) and persists in
   `DocumentPreferences.notesSidebarVisible`, matching the inspector's
   ⌥⌘I behaviour.

## Consequences

- Notes are reachable without a modal popover: the sidebar is a
  selection-following editor, and the floating window keeps one node's
  note on screen while the user works elsewhere.
- The editor is keyboard/VoiceOver-accessible (labelled text view,
  labelled Detach button) and inherits find, spell check and the
  standard text-editing machinery.
- `MapCore` and `CanvasKit` gain no AppKit dependency; the only
  package change is the `setNote` coalescing rule, covered by store
  tests. Hosted tests cover selection following, the one-step session,
  detach hand-off, close-time commit and deleted-node behaviour.
- Per SPEC §8.3, markup hiding on caret exit is deliberately not
  implemented yet; the marker-dimming pass is the documented, robust
  step toward it and a later styling pass can hide markers without
  changing the stored format.
