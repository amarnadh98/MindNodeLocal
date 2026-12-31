import AppKit
import CanvasKit
import MapCore
import MapIO
import Testing

@testable import Arbor

/// F-DOC-2: words still being typed are part of the document when it is
/// saved, closed or quit; a timed autosave leaves the typing alone.
@Suite(.serialized)
@MainActor
struct UnfinishedTypingTests {
    enum Place: CaseIterable, Sendable { case node, shape, connection }

    /// A document with "Half" typed into the given place and not finished.
    private func typing(in place: Place) throws -> (MapDocument, DocumentWindowController) {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI) as? MapDocument)
        var model = document.model
        let now = Date()
        model.roots = ["root"]
        model.nodes = [
            "root": Node(
                id: "root", children: ["n"], title: NodeTitle(text: "Idea"), created: now, modified: now),
            "n": Node(id: "n", parent: "root", title: NodeTitle(text: "Old"), created: now, modified: now),
        ]
        model.connections = [Connection(id: "k", from: "root", to: "n", label: "Old")]
        model.drawings = [DrawElement(id: "a", kind: .rectangle, x: 600, y: 400, width: 160, height: 80, text: "Old")]
        document.store.replaceModel(model)
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        document.updateChangeCount(.changeCleared)
        let canvas = controller.canvas
        switch place {
        case .node:
            canvas.setSelection(["n"])
            canvas.beginEditing(nodeID: "n")
        case .shape: controller.board.editText(of: "a")
        case .connection:
            canvas.setConnectionSelection(["k"])
            canvas.beginConnectionLabelEditing()
        }
        let editor = try #require(controller.window?.firstResponder as? NSTextView)
        editor.insertText("Half", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        return (document, controller)
    }

    private func words(_ place: Place, in model: MapModel) -> String? {
        switch place {
        case .node: model.nodes["n"]?.title.text
        case .shape: model.drawings?.first?.text
        case .connection: model.connections?.first?.label
        }
    }

    @Test(arguments: Place.allCases)
    func savingIncludesThem(place: Place) async throws {
        let (document, _) = try typing(in: place)
        defer { document.close() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Map.arbor")
        try document.writeSafely(to: url, ofType: AppIdentity.documentUTI, for: .saveOperation)
        let saved = try ArborPackage.read(from: FileWrapper(url: url))
        #expect(words(place, in: saved.model) == "Half")
    }

    @Test(arguments: Place.allCases)
    func aTimedAutosaveDoesNotInterrupt(place: Place) throws {
        let (document, controller) = try typing(in: place)
        defer { document.close() }
        let editor = controller.window?.firstResponder
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try document.writeSafely(
            to: folder.appendingPathComponent("Map.arbor"), ofType: AppIdentity.documentUTI,
            for: .autosaveElsewhereOperation)
        #expect(controller.window?.firstResponder === editor && editor is NSTextView)
    }

    /// ⌘W on a saved map: AppKit saves what changed, so it has to know.
    @Test(arguments: Place.allCases)
    func closingSavesThem(place: Place) async throws {
        let (document, controller) = try typing(in: place)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Map.arbor")
        try document.writeSafely(to: url, ofType: AppIdentity.documentUTI, for: .autosaveElsewhereOperation)
        document.fileURL = url
        document.fileType = AppIdentity.documentUTI
        document.fileModificationDate =
            try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        NSDocumentController.shared.addDocument(document)
        #expect(!document.isDocumentEdited)
        controller.window?.performClose(nil)
        for _ in 0..<200 where NSDocumentController.shared.documents.contains(document) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!NSDocumentController.shared.documents.contains(document), "closed without asking")
        let saved = try ArborPackage.read(from: FileWrapper(url: url))
        #expect(words(place, in: saved.model) == "Half")
        document.close()
    }

    @Test(arguments: Place.allCases)
    func quittingKeepsThem(place: Place) throws {
        // Quitting goes through here before AppKit looks for unsaved work.
        #expect(NSApp is ArborApplication)
        let (document, _) = try typing(in: place)
        defer { document.close() }
        NSDocumentController.shared.addDocument(document)
        #expect(!document.isDocumentEdited)
        MapDocument.finishAllTyping()
        #expect(words(place, in: document.model) == "Half" && document.isDocumentEdited)
    }

    /// Nothing typed, nothing to ask about.
    @Test func anUntouchedEditorLeavesTheDocumentClean() throws {
        let (document, controller) = try typing(in: .shape)
        defer { document.close() }
        controller.board.commitText()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        document.updateChangeCount(.changeCleared)
        controller.board.editText(of: "a")
        document.finishTyping()
        #expect(!document.isDocumentEdited)
    }
}
