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
        #expect(controller.inspector.mainController?.view === controller.canvas)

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

    // MARK: detached window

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
