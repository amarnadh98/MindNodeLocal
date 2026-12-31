import AppKit
import Foundation
import MapCore
import Testing

@testable import Arbor
@testable import CanvasKit

/// Hosted app tests for the three note surfaces (F-CNT-1): the
/// persistent Notes sidebar following the selection, one undo step per
/// editing session even when idle commits interleave, the detached
/// window committing on close, and deleted-node behaviour (sidebar
/// empty state, floating window closing without a lost-text write).
@MainActor
struct NotesSurfaceTests {
    // MARK: helpers

    private static func makeShownDocument() throws -> (MapDocument, DocumentWindowController) {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        var model = document.model
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for id in ["root", "alpha", "beta"] {
            model.nodes[id] = Node(id: id, title: NodeTitle(text: id), created: date, modified: date)
        }
        model.roots = ["root"]
        model.nodes["root"]?.children = ["alpha", "beta"]
        model.nodes["alpha"]?.parent = "root"
        model.nodes["beta"]?.parent = "root"
        document.store.replaceModel(model)
        document.undoManager?.removeAllActions()
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        controller.canvas.commitEditing()
        return (document, controller)
    }

    private static func revealSidebar(_ controller: DocumentWindowController) {
        guard !controller.notesSidebar.isVisible else { return }
        controller.toggleNotesSidebarAction(nil)
    }

    // MARK: panes keep the window

    @Test func panesKeepTheWindowAndStandBesideTheMap() throws {
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.notesSidebarVisible = false
            DocumentPreferences.inspectorVisible = false
            document.close()
        }
        let window = try #require(controller.window)
        window.setFrame(NSRect(x: 40, y: 80, width: 1100, height: 620), display: true)
        let frame = window.frame
        func settle() {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        let canvas = controller.canvas
        func place() -> CGFloat {
            canvas.convert(canvas.camera.screenPoint(for: .zero), to: nil).x
        }
        let still = place()
        controller.toggleSlidesSidebarAction(nil)
        settle()
        #expect(window.frame == frame)
        #expect(abs(place() - still) < 1, "the map holds still")
        #expect(canvas.convert(canvas.bounds, to: nil).minX >= SlidesSidebarController.width)
        controller.toggleNotesSidebarAction(nil)
        settle()
        #expect(window.frame == frame)
        controller.inspector.toggleVisibility()
        settle()
        #expect(window.frame == frame)
        #expect(canvas.frame.width > 150 && canvas.frame.height > 400)
        #expect((controller.inspector.inspectorItem?.viewController.view.frame.width ?? 0) >= 260)
        let items = controller.inspector.splitController?.splitViewItems ?? []
        #expect(items.count == 4 && items.first === controller.inspector.slidesItem)
        #expect(items.last === controller.inspector.notesItem)
        controller.inspector.toggleVisibility()
        controller.toggleNotesSidebarAction(nil)
        controller.toggleSlidesSidebarAction(nil)
        settle()
        #expect(window.frame == frame && !controller.inspector.hasSplit)
        #expect(canvas.convert(canvas.bounds, to: nil).minX == 0)
        #expect(abs(place() - still) < 1)
    }

    // MARK: sidebar follows the selection

    @Test func notesSidebarFollowsSelectionAndPersistsVisibility() throws {
        DocumentPreferences.notesSidebarVisible = false
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.notesSidebarVisible = false
            document.close()
        }
        let canvas = controller.canvas

        #expect(!controller.notesSidebar.isVisible, "hidden by default")
        #expect(controller.window?.contentView === canvas, "no pane: the plain canvas")

        canvas.setSelection(["alpha"])
        controller.toggleNotesSidebarAction(nil)
        #expect(controller.notesSidebar.isVisible)
        #expect(DocumentPreferences.notesSidebarVisible, "visibility persists")
        #expect(controller.notesSidebar.currentNodeID == "alpha")
        #expect(controller.notesSidebar.text.isEmpty)

        // Typing stays in the session; the next selection commits it
        // and loads the new node's note.
        controller.notesSidebar.text = "Alpha note"
        canvas.setSelection(["beta"])
        #expect(document.model.nodes["alpha"]?.note == "Alpha note")
        #expect(controller.notesSidebar.currentNodeID == "beta")
        #expect(controller.notesSidebar.text.isEmpty)

        controller.notesSidebar.text = "Beta note"
        canvas.setSelection(["alpha"])
        #expect(document.model.nodes["beta"]?.note == "Beta note")
        #expect(controller.notesSidebar.text == "Alpha note", "the sidebar follows back")

        // The persisted preference survives a fresh window show path.
        controller.toggleNotesSidebarAction(nil)
        #expect(!controller.notesSidebar.isVisible)
        #expect(!DocumentPreferences.notesSidebarVisible)
        #expect(controller.window?.contentView === canvas, "unwrapped: the plain canvas")
    }

    @Test func notesSidebarAndInspectorShareTheSplitIndependently() throws {
        DocumentPreferences.inspectorVisible = false
        DocumentPreferences.notesSidebarVisible = false
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.inspectorVisible = false
            DocumentPreferences.notesSidebarVisible = false
            document.close()
        }
        controller.canvas.setSelection(["alpha"])

        controller.toggleInspectorAction(nil)
        controller.toggleNotesSidebarAction(nil)
        #expect(controller.inspector.isVisible)
        #expect(controller.notesSidebar.isVisible)
        #expect(controller.window?.contentView !== controller.canvas)

        // Turning one pane off leaves the other pane (and the split)
        // intact; the canvas is still the main item.
        controller.toggleInspectorAction(nil)
        #expect(!controller.inspector.isInstalled)
        #expect(controller.notesSidebar.isVisible)
        #expect(controller.window?.contentView !== controller.canvas)
        #expect(controller.inspector.mainController?.view.subviews.first === controller.canvas)

        controller.toggleNotesSidebarAction(nil)
        #expect(controller.window?.contentView === controller.canvas, "no pane: plain canvas again")
    }

    // MARK: one undo step per session

    @Test func oneEditingSessionIsOneUndoStepAcrossIdleCommits() throws {
        DocumentPreferences.notesSidebarVisible = false
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.notesSidebarVisible = false
            document.close()
        }
        document.undoManager?.groupsByEvent = false
        let canvas = controller.canvas
        canvas.setSelection(["alpha"])
        Self.revealSidebar(controller)

        // Three idle commits in ONE session: each reaches the model, but
        // the store coalesces them behind the session's first inverse.
        controller.notesSidebar.text = "first"
        controller.notesSidebar.session?.commitNow()
        controller.notesSidebar.text = "first\nsecond"
        controller.notesSidebar.session?.commitNow()
        controller.notesSidebar.text = "first\nsecond\nthird"
        controller.notesSidebar.session?.commitNow()
        #expect(document.model.nodes["alpha"]?.note == "first\nsecond\nthird")

        // A selection change ends the session; one undo restores the
        // pre-session state, not an intermediate commit.
        canvas.setSelection(["beta"])
        let undoManager = try #require(document.undoManager)
        undoManager.undo()
        #expect(document.model.nodes["alpha"]?.note == nil)
        #expect(!undoManager.canUndo)

        // A later session on the same node is its own undo step.
        canvas.setSelection(["alpha"])
        controller.notesSidebar.text = "another session"
        canvas.setSelection(["beta"])
        #expect(undoManager.canUndo, "the second session registered its own step")
        undoManager.undo()
        #expect(document.model.nodes["alpha"]?.note == nil)
        #expect(!undoManager.canUndo, "only the second session was undone")
    }

    @Test func closingTheWindowFlushesAnOpenSidebarSession() throws {
        DocumentPreferences.notesSidebarVisible = false
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.notesSidebarVisible = false
            document.close()
        }
        controller.canvas.setSelection(["alpha"])
        Self.revealSidebar(controller)
        controller.notesSidebar.text = "written just before close"

        // Window close is a final commit point (click-away never loses
        // text) — the document window's delegate path flushes it.
        controller.closeNoteSurfaces()
        #expect(document.model.nodes["alpha"]?.note == "written just before close")
    }

    @Test func hidingAndShowingTheSidebarKeepsTypingAlive() throws {
        DocumentPreferences.notesSidebarVisible = false
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.notesSidebarVisible = false
            document.close()
        }
        controller.canvas.setSelection(["alpha"])
        Self.revealSidebar(controller)
        controller.notesSidebar.text = "before hide"

        // ⌥⌘N twice: hide ends the session, show must bind a fresh one
        // for the still-selected node or keystrokes land on nil.
        controller.toggleNotesSidebarAction(nil)
        #expect(controller.notesSidebar.currentNodeID == nil, "hide forgets the binding")
        controller.toggleNotesSidebarAction(nil)
        #expect(controller.notesSidebar.currentNodeID == "alpha")
        #expect(controller.notesSidebar.session != nil, "show rebinds the session")

        controller.notesSidebar.text = "typed after show"
        controller.canvas.setSelection(["beta"])
        #expect(document.model.nodes["alpha"]?.note == "typed after show")
    }

    @Test func flushCommitsEveryOpenNoteSurfaceBeforeASave() throws {
        DocumentPreferences.notesSidebarVisible = false
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.notesSidebarVisible = false
            document.close()
        }
        controller.canvas.setSelection(["alpha"])
        Self.revealSidebar(controller)
        controller.notesSidebar.text = "pending sidebar text"
        controller.openDetachedNote(nodeID: "beta")
        controller.detachedNoteWindows["beta"]?.text = "pending window text"
        controller.noteAction(nil)
        controller.notePopoverHolder?.text = "pending sidebar text"

        // The save/quit hook commits every surface without ending its
        // session, so the write below sees the live text.
        document.flushOpenNoteEditors()
        #expect(document.model.nodes["alpha"]?.note == "pending sidebar text")
        #expect(document.model.nodes["beta"]?.note == "pending window text")
    }

    // MARK: external changes

    @Test func focusedSidebarAdoptsAnExternalNoteChangeWithNoLocalEdits() throws {
        DocumentPreferences.notesSidebarVisible = false
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.notesSidebarVisible = false
            document.close()
        }
        controller.canvas.setSelection(["alpha"])
        Self.revealSidebar(controller)
        controller.notesSidebar.editor.focusEditor()
        #expect(controller.notesSidebar.editor.isEditing, "the sidebar editor owns the caret")
        #expect(controller.notesSidebar.text.isEmpty)

        // AI/another surface writes the note while this editor is
        // focused but has no pending text: it must adopt the change
        // instead of committing its stale baseline later.
        try document.store.perform(.setNote(id: "alpha", note: "from AI"), author: .ai)
        #expect(controller.notesSidebar.text == "from AI")

        // A focus-loss commit must not wipe the adopted text.
        controller.notesSidebar.session?.commitNow()
        #expect(document.model.nodes["alpha"]?.note == "from AI")
    }

    @Test func focusedSidebarKeepsPendingTextWhenBothSurfacesChanged() throws {
        DocumentPreferences.notesSidebarVisible = false
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.notesSidebarVisible = false
            document.close()
        }
        controller.canvas.setSelection(["alpha"])
        Self.revealSidebar(controller)
        controller.notesSidebar.editor.focusEditor()
        controller.notesSidebar.text = "local draft"
        #expect(controller.notesSidebar.editor.isEditing)

        try document.store.perform(.setNote(id: "alpha", note: "external"), author: .ai)
        #expect(controller.notesSidebar.text == "local draft", "the live edit is not clobbered")

        // The local (deliberate) commit is the last writer.
        controller.notesSidebar.session?.commitNow()
        #expect(document.model.nodes["alpha"]?.note == "local draft")
    }

    // MARK: detached window

    @Test func detachingIntoAnAlreadyOpenWindowKeepsTheLiveText() throws {
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        document.undoManager?.groupsByEvent = false
        controller.canvas.setSelection(["alpha"])

        controller.noteAction(nil)
        controller.notePopoverHolder?.text = "first hand-off"
        controller.notePopoverHolder?.detach()
        let window = try #require(controller.detachedNoteWindows["alpha"])
        #expect(window.text == "first hand-off")

        // A second Detach for the same node must hand its live text to
        // the existing window, not drop it on an early return.
        controller.noteAction(nil)
        controller.notePopoverHolder?.text = "second hand-off"
        controller.notePopoverHolder?.detach()
        #expect(controller.detachedNoteWindows["alpha"] === window, "the window is reused")
        #expect(window.text == "second hand-off", "the live text is not dropped")

        window.close()
        #expect(document.model.nodes["alpha"]?.note == "second hand-off")
        document.undoManager?.undo()
        #expect(document.model.nodes["alpha"]?.note == nil)
    }

    @Test func detachedNoteWindowCommitsOneUndoStepOnClose() throws {
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        document.undoManager?.groupsByEvent = false

        controller.openDetachedNote(nodeID: "alpha")
        let window = try #require(controller.detachedNoteWindows["alpha"])
        #expect(window.window?.title == "alpha", "titled with the node text")
        #expect(window.window?.isVisible == true)

        window.text = "Floating note"
        window.close()
        #expect(document.model.nodes["alpha"]?.note == "Floating note")
        #expect(controller.detachedNoteWindows["alpha"] == nil, "the host drops it")

        document.undoManager?.undo()
        #expect(document.model.nodes["alpha"]?.note == nil, "one undo clears the session")
    }

    @Test func detachingThePopoverCarriesTheLiveTextIntoOneSession() throws {
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        document.undoManager?.groupsByEvent = false
        controller.canvas.setSelection(["alpha"])

        controller.noteAction(nil)
        let popover = try #require(controller.notePopoverHolder)
        popover.text = "detached live text"
        popover.detach()

        #expect(controller.notePopoverHolder == nil)
        let window = try #require(controller.detachedNoteWindows["alpha"])
        #expect(window.text == "detached live text", "the live text survives the hand-off")

        window.close()
        #expect(document.model.nodes["alpha"]?.note == "detached live text")
        document.undoManager?.undo()
        #expect(document.model.nodes["alpha"]?.note == nil, "detach + window close is ONE undo step")
    }

    @Test func detachedWindowFollowsTheNodeTitle() throws {
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        controller.openDetachedNote(nodeID: "alpha")
        let window = try #require(controller.detachedNoteWindows["alpha"])

        try document.store.perform(.editText(id: "alpha", title: NodeTitle(text: "Renamed")))
        #expect(window.window?.title == "Renamed")
    }
}

/// The styler and deleted-node cases, split out so neither the core
/// surface suite nor this one trips the type-length budget.
extension NotesSurfaceTests {
    // MARK: live Markdown styling

    @Test func markdownStylerStylesInPlaceWithoutChangingTheText() throws {
        let source = "# Heading\n**bold** *italic* `code` [link](https://example.com)\n- [ ] task\n> quote"
        let storage = NSTextStorage(string: source)
        MarkdownNoteStyler.apply(to: storage)

        #expect(storage.string == source, "styling never changes the stored Markdown")

        let text = source as NSString
        let headingFont = try #require(
            storage.attribute(.font, at: text.range(of: "Heading").location, effectiveRange: nil) as? NSFont)
        #expect(headingFont.pointSize > 13, "headings are larger")

        let boldFont = try #require(
            storage.attribute(.font, at: text.range(of: "bold").location, effectiveRange: nil) as? NSFont)
        #expect(boldFont.fontDescriptor.symbolicTraits.contains(.bold))

        let italicFont = try #require(
            storage.attribute(.font, at: text.range(of: "italic").location, effectiveRange: nil) as? NSFont)
        #expect(italicFont.fontDescriptor.symbolicTraits.contains(.italic))

        let codeFont = try #require(
            storage.attribute(.font, at: text.range(of: "code").location, effectiveRange: nil) as? NSFont)
        #expect(codeFont.isFixedPitch, "inline code is monospaced")

        let link = storage.attribute(.link, at: text.range(of: "link").location, effectiveRange: nil)
        #expect(link as? URL == URL(string: "https://example.com"))
    }

    @Test func partialRestyleKeepsTheRestOfTheNoteStyled() throws {
        let source = "**first** paragraph\nsecond paragraph with *italic*"
        let storage = NSTextStorage(string: source)
        MarkdownNoteStyler.apply(to: storage)

        // Type at the end of the second paragraph and restyle only that
        // paragraph: the first paragraph's bold must survive.
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: "!")
        let edit = NSRange(location: storage.length - 1, length: 0)
        MarkdownNoteStyler.apply(to: storage, editedRange: edit)

        let text = storage.string as NSString
        let bold = try #require(
            storage.attribute(.font, at: text.range(of: "first").location, effectiveRange: nil) as? NSFont)
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
        let italic = try #require(
            storage.attribute(.font, at: text.range(of: "italic").location, effectiveRange: nil) as? NSFont)
        #expect(italic.fontDescriptor.symbolicTraits.contains(.italic))
    }

    @Test func partialRestyleExpandsToTheEnclosingFencedCodeBlock() throws {
        let source = "# Heading\n```\nlet value = 1\n```\nafter"
        let storage = NSTextStorage(string: source)
        MarkdownNoteStyler.apply(to: storage)

        let codeRange = (source as NSString).range(of: "let value")
        let editLocation = codeRange.location + codeRange.length
        storage.replaceCharacters(in: NSRange(location: editLocation, length: 0), with: "x")
        MarkdownNoteStyler.apply(
            to: storage, editedRange: NSRange(location: editLocation, length: 0))

        let text = storage.string as NSString
        let codeFont = try #require(
            storage.attribute(.font, at: text.range(of: "let value").location, effectiveRange: nil) as? NSFont)
        #expect(codeFont.isFixedPitch, "the whole fenced block stays monospaced")
        #expect(
            storage.attribute(.backgroundColor, at: text.range(of: "let value").location, effectiveRange: nil) != nil)
    }

    @Test func keystrokeRestyleOfAFiftyThousandCharacterNoteIsFast() throws {
        let paragraph = "**bold** *italic* `code` [link](https://example.com) plain text\n"
        var source = ""
        while source.utf16.count < 50_000 { source += paragraph }
        let storage = NSTextStorage(string: source)
        MarkdownNoteStyler.apply(to: storage)

        let edit = NSRange(location: storage.length / 2, length: 0)
        let elapsed = ContinuousClock().measure {
            for _ in 0..<10 {
                MarkdownNoteStyler.apply(to: storage, editedRange: edit)
            }
        }
        // Whole-document restyling of 50k characters is ~0.2 s for ten
        // keystrokes; the edited-paragraph path is ~0.002 s. This bound
        // catches a regression back to the full pass while leaving CI
        // headroom.
        #expect(elapsed < .milliseconds(80))
    }

    // MARK: deleted nodes

    @Test func deletingTheSidebarNodeShowsTheEmptyState() throws {
        DocumentPreferences.notesSidebarVisible = false
        let (document, controller) = try Self.makeShownDocument()
        defer {
            DocumentPreferences.notesSidebarVisible = false
            document.close()
        }
        controller.canvas.setSelection(["root"])
        Self.revealSidebar(controller)
        controller.notesSidebar.text = "draft that has nowhere to go"

        // Deleting the last root leaves no selection: the sidebar shows
        // its empty state instead of a stale editor.
        controller.deleteSubtreeAction(nil)
        #expect(document.model.nodes["root"] == nil)
        #expect(controller.canvas.selection.isEmpty)
        #expect(controller.notesSidebar.currentNodeID == nil)
        #expect(controller.notesSidebar.isEmptyStateVisible, "the sidebar shows its empty state")

        // Undo brings the node back; selecting it loads its note again.
        document.undoManager?.undo()
        controller.canvas.setSelection(["root"])
        #expect(controller.notesSidebar.isEmptyStateVisible == false)
        #expect(controller.notesSidebar.text.isEmpty)
    }

    @Test func deletingADetachedNotesNodeClosesTheWindow() throws {
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        controller.openDetachedNote(nodeID: "beta")
        let window = try #require(controller.detachedNoteWindows["beta"])
        window.text = "never committed"

        controller.canvas.setSelection(["beta"])
        controller.deleteSubtreeAction(nil)

        #expect(document.model.nodes["beta"] == nil)
        #expect(controller.detachedNoteWindows["beta"] == nil, "the window closes")
        #expect(window.window?.isVisible == false)

        // The delete is the only new undo step: the draft never became a
        // `setNote` against a node that was on its way out.
        document.undoManager?.undo()
        #expect(document.model.nodes["beta"]?.note == nil)
    }
}
