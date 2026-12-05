import AppKit
import CanvasKit
import Foundation
import MapCore
import MapRender
import Testing

@testable import Arbor

/// Hosted app tests for the relation style controls (F-REL-1/2, ADR-0040):
/// the canvas's exclusive relation selection, the connection and boundary
/// inspector sections, and every pick as one undoable `MapStore` command.
@MainActor
struct InspectorRelationTests {
    // MARK: F-REL-1/2 relation styling (audit §3.1 item 6)

    private func makeRelationDocument() throws -> (
        document: MapDocument, controller: DocumentWindowController
    ) {
        var model = MapModel.emptyDocument()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let rootID = "root"
        model.nodes[rootID] = Node(
            id: rootID, title: NodeTitle(text: "Root"), created: date, modified: date)
        model.roots = [rootID]
        for id in ["alpha", "beta"] {
            model.nodes[id] = Node(
                id: id, parent: rootID, title: NodeTitle(text: id), created: date, modified: date)
            model.nodes[rootID]?.children.append(id)
        }
        model.connections = [Connection(id: "conn", from: "alpha", to: "beta")]
        model.boundaries = [Boundary(id: "bd", nodes: ["alpha"])]

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("relation-inspector-\(UUID().uuidString).arbor")
        defer { try? FileManager.default.removeItem(at: url) }
        try ArborPackage.write(model, meta: PackageMeta(docID: model.docID), to: url)

        let document = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: url, ofType: AppIdentity.documentUTI) as? MapDocument)
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        return (document, controller)
    }

    @Test func connectionStyleControlsDriveOneUndoableCommand() throws {
        let (document, controller) = try makeRelationDocument()
        defer { document.close() }
        let canvas = controller.canvas

        // The canvas selection makes the inspector context-aware: the
        // connection section, not the node sections.
        canvas.setConnectionSelection(["conn"])
        #expect(controller.inspector.model.selectionKind == .connection)
        #expect(controller.inspector.model.selectedConnection?.id == "conn")

        // One style pick = one editConnection through the store.
        let style = ConnectionStyle(
            color: "#E5484D", width: 3, dash: false, arrowheads: .both, lineStyle: .straight)
        controller.inspector.model.onConnectionStyle?(style)
        #expect(document.store.model.connections?.first?.style == style)
        let sceneConnection = try #require(canvas.scene?.connections.first)
        #expect(sceneConnection.straight)
        #expect(sceneConnection.style.width == 3)
        #expect(sceneConnection.style.arrowheads == .both)
        #expect(PaperTheme.hex(of: sceneConnection.style.color) == 0xE5484D)

        let undoManager = document.store.undoManager
        #expect(undoManager.canUndo)
        undoManager.undo()
        #expect(document.store.model.connections?.first?.style == nil)
        #expect(!undoManager.canUndo, "one pick is exactly one undo step")
        // The scene still renders a resolved style, now the theme's own
        // (the stored override cleared).
        let restored = try #require(canvas.scene)
        let themeConnection = BuiltInThemes.theme(id: "paper").connection
        #expect(restored.connections.first?.style.width == CGFloat(themeConnection.width))
        #expect(restored.connections.first?.style.arrowheads == .end)
    }

    @Test func connectionLabelCommitIsOneUndoableCommand() throws {
        let (document, controller) = try makeRelationDocument()
        defer { document.close() }
        controller.canvas.setConnectionSelection(["conn"])

        controller.inspector.model.onConnectionLabel?("relates")
        #expect(document.store.model.connections?.first?.label == "relates")

        let undoManager = document.store.undoManager
        undoManager.undo()
        #expect(document.store.model.connections?.first?.label == nil)
        #expect(!undoManager.canUndo, "one commit is exactly one undo step")
    }

    @Test func boundaryStyleControlsDriveOneUndoableCommand() throws {
        let (document, controller) = try makeRelationDocument()
        defer { document.close() }
        let canvas = controller.canvas

        // Boundary selection comes from the outline click (the canvas
        // hit test) — this is the same setter the click path calls.
        canvas.setBoundarySelection(["bd"])
        #expect(controller.inspector.model.selectionKind == .boundary)
        #expect(controller.inspector.model.selectedBoundary?.id == "bd")

        // One pick = one editBoundary; the renderer resolves the new
        // stroke/fill/padding on the next scene.
        let style = ConnectionStyle(
            color: "#46A758", width: 3, dash: false, lineStyle: .curve,
            fillColor: "#FFC53D", padding: 24)
        controller.inspector.model.onBoundaryStyle?(style)
        #expect(document.store.model.boundaries?.first?.style == style)
        let sceneBoundary = try #require(canvas.scene?.boundaries.first)
        #expect(sceneBoundary.style.padding == 24)
        #expect(sceneBoundary.style.lineWidth == 3)
        #expect(PaperTheme.hex(of: sceneBoundary.style.fill) == 0xFFC53D)
        #expect(PaperTheme.hex(of: sceneBoundary.style.stroke) == 0x46A758)

        let undoManager = document.store.undoManager
        #expect(undoManager.canUndo)
        undoManager.undo()
        #expect(document.store.model.boundaries?.first?.style == nil)
        #expect(!undoManager.canUndo, "one pick is exactly one undo step")
    }

    @Test func boundaryTitleCommitIsOneUndoableCommand() throws {
        let (document, controller) = try makeRelationDocument()
        defer { document.close() }
        controller.canvas.setBoundarySelection(["bd"])

        controller.inspector.model.onBoundaryTitle?("Scope")
        #expect(document.store.model.boundaries?.first?.title == "Scope")
        #expect(controller.canvas.scene?.boundaries.first?.title == "Scope")

        let undoManager = document.store.undoManager
        undoManager.undo()
        #expect(document.store.model.boundaries?.first?.title == nil)
        #expect(!undoManager.canUndo, "one commit is exactly one undo step")
    }

    @Test func boundaryStrokePickLeavesTheThemeFillOnScreenAndInTheInspector() throws {
        let (document, controller) = try makeRelationDocument()
        defer { document.close() }
        let canvas = controller.canvas
        canvas.setBoundarySelection(["bd"])
        let themeFillHex = BuiltInThemes.theme(id: "paper").boundary.fillColor
        let themeFill = try #require(ThemeHex.color(themeFillHex))

        // A stroke-only pick (the inspector's Stroke row).
        controller.inspector.model.onBoundaryStyle?(ConnectionStyle(color: "#46A758"))
        let sceneBoundary = try #require(canvas.scene?.boundaries.first)
        #expect(PaperTheme.hex(of: sceneBoundary.style.stroke) == 0x46A758)
        #expect(PaperTheme.hex(of: sceneBoundary.style.fill) == PaperTheme.hex(of: themeFill))
        // The inspector shows the rendered theme tint, and only the
        // stroke row carries an override.
        #expect(controller.inspector.model.selectedBoundary?.style?.fillColor == nil)
        #expect(controller.inspector.model.selectedBoundary?.style?.color == "#46A758")
    }

    @Test func nodeSelectionAfterABoundaryMakesDeleteActOnTheNode() throws {
        let (document, controller) = try makeRelationDocument()
        defer { document.close() }
        let canvas = controller.canvas

        // The repro: select the boundary's outline, then pick a node in
        // the outline sidebar (the same `setSelection` route as arrows).
        canvas.setBoundarySelection(["bd"])
        #expect(controller.inspector.model.selectionKind == .boundary)
        canvas.setSelection(["beta"])
        #expect(canvas.selectedBoundaryIDs.isEmpty)
        #expect(canvas.selectedConnectionIDs.isEmpty)
        #expect(controller.inspector.model.selectionKind == .nodes)

        // ⌫ must delete the node, never the boundary that was selected
        // before it.
        controller.deleteSubtreeAction(nil)
        #expect(document.store.model.nodes["beta"] == nil)
        #expect(document.store.model.boundaries?.contains { $0.id == "bd" } == true)
    }
}
