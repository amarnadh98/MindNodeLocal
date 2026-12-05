import AppKit
import CanvasKit
import Foundation
import MapCore
import Testing

@testable import Arbor

/// Hosted tests for the deepened M4 outline (F-OUT-2/5/6): variable
/// row heights with note previews, the open-tasks-only filter,
/// type-select, and the persisted options behind View ▸ Outline
/// Options.
@MainActor
struct OutlineDepthTests {
    @Test func notePreviewGrowsTheRowAndMultiLineTitlesWrap() throws {
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        let outline = controller.outlineController
        let rootID = try #require(document.model.roots.first)
        let longTitle = "A deliberately long outline title that has to wrap onto a second line in a narrow pane"
        let node = Node(
            id: "note-row", title: NodeTitle(text: longTitle),
            note: "First note line\nSecond note line\nThird line stays hidden")
        try document.store.perform(.addChild(parent: rootID, index: nil, node: node))

        controller.showOutlineViewAction(nil)
        OutlinePreferences.set(.notes, value: false)
        outline.reloadOptions()
        let withoutNotes = outline.height(ofRow: "note-row")

        OutlinePreferences.set(.notes, value: true)
        outline.reloadOptions()
        let withNotes = outline.height(ofRow: "note-row")

        #expect(withoutNotes > OutlineViewController.rowHeight)
        #expect(withNotes > withoutNotes)
        // The preview keeps only the first two lines.
        let content = try #require(outline.content(for: "note-row"))
        #expect(content.notePreview == "First note line\nSecond note line")
    }

    @Test func openTasksOnlyShowsOpenTasksAndTheirAncestors() throws {
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        let outline = controller.outlineController
        let rootID = try #require(document.model.roots.first)

        try document.store.perform(
            .addChild(
                parent: rootID, index: nil,
                node: Node(id: "branch", title: NodeTitle(text: "Branch"))))
        try document.store.perform(
            .addChild(
                parent: "branch", index: nil,
                node: Node(
                    id: "open", title: NodeTitle(text: "Open"),
                    task: NodeTask(done: false))))
        try document.store.perform(
            .addChild(
                parent: rootID, index: nil,
                node: Node(
                    id: "done", title: NodeTitle(text: "Done"),
                    task: NodeTask(done: true))))
        try document.store.perform(
            .addChild(
                parent: rootID, index: nil,
                node: Node(id: "plain", title: NodeTitle(text: "Plain"))))

        controller.showOutlineViewAction(nil)
        OutlinePreferences.set(.openTasksOnly, value: true)
        outline.reloadOptions()
        var displayed = Self.displayedIDs(outline)
        #expect(displayed.contains(rootID))
        #expect(displayed.contains("branch"))
        #expect(displayed.contains("open"))
        #expect(!displayed.contains("done"))
        #expect(!displayed.contains("plain"))

        OutlinePreferences.set(.openTasksOnly, value: false)
        outline.reloadOptions()
        displayed = Self.displayedIDs(outline)
        #expect(displayed.contains("done"))
        #expect(displayed.contains("plain"))
    }

    @Test func typingLettersJumpsToTheNextMatchingRow() throws {
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        let outline = controller.outlineController
        let rootID = try #require(document.model.roots.first)
        for title in ["Alpha", "Beta", "Bravo"] {
            try document.store.perform(
                .addChild(
                    parent: rootID, index: nil,
                    node: Node(id: title, title: NodeTitle(text: title))))
        }

        controller.showOutlineViewAction(nil)
        outline.selectRows(ids: ["Alpha"])

        // "b" jumps to Beta; "r" continues the prefix to Bravo.
        outline.outlineView.keyDown(with: Self.keyEvent("b"))
        #expect(outline.primarySelectedRowID() == "Beta")
        outline.outlineView.keyDown(with: Self.keyEvent("r"))
        #expect(outline.primarySelectedRowID() == "Bravo")
    }

    @Test func outlineOptionsPersistInUserDefaults() {
        let suiteName = "outline-options-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        let previous = OutlinePreferences.defaults
        OutlinePreferences.defaults = suite
        defer {
            OutlinePreferences.defaults = previous
            suite.removePersistentDomain(forName: suiteName)
        }
        OutlinePreferences.reset()

        #expect(OutlinePreferences.options == OutlineOptions())
        OutlinePreferences.set(.notes, value: true)
        OutlinePreferences.set(.openTasksOnly, value: true)
        #expect(suite.bool(forKey: OutlinePreferences.key(for: .notes)))
        #expect(suite.bool(forKey: OutlinePreferences.key(for: .openTasksOnly)))
        #expect(OutlinePreferences.options.showsNotes)
        #expect(OutlinePreferences.options.showsOpenTasksOnly)

        // Toggling flips the persisted value (tags default on → off).
        #expect(OutlinePreferences.toggle(.tags) == false)
        #expect(
            suite.object(forKey: OutlinePreferences.key(for: .tags)) as? Bool == false)
    }

    // MARK: helpers

    private static func displayedIDs(_ outline: OutlineViewController) -> [String] {
        (0..<outline.outlineView.numberOfRows).compactMap {
            outline.outlineView.item(atRow: $0) as? String
        }
    }

    private static func makeShownDocument() throws -> (MapDocument, DocumentWindowController) {
        let document =
            try #require(
                try NSDocumentController.shared.makeUntitledDocument(
                    ofType: AppIdentity.documentUTI) as? MapDocument)
        document.makeWindowControllers()
        let controller =
            try #require(document.windowControllers.first as? DocumentWindowController)
        controller.viewStateStore = ViewStateStore(
            baseURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("outline-depth-tests-\(UUID().uuidString)"))
        controller.showWindow(nil)
        controller.canvas.commitEditing()
        document.undoManager?.groupsByEvent = false
        return (document, controller)
    }

    private static func keyEvent(_ key: String) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!
    }
}
