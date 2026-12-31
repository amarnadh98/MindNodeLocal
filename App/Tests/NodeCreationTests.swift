import AppKit
import CanvasKit
import MapCore
import Testing

@testable import Arbor

/// Creating nodes in a real window (ADR-0050): consistent look, visible
/// blank nodes, shape changes while typing, and branches that stay put.
@MainActor
struct NodeCreationTests {
    private func makeUntitled() throws -> (document: MapDocument, controller: DocumentWindowController) {
        let document = MapDocument()
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        return (document, controller)
    }

    private func type(_ text: String, in controller: DocumentWindowController) {
        let view = controller.canvas.subviews.compactMap { $0 as? NSTextView }.last
        view?.insertText(text, replacementRange: view?.selectedRange() ?? NSRange())
    }

    @Test func newMapsUseOneLookAtEveryDepth() throws {
        let (document, controller) = try makeUntitled()
        defer { document.close() }
        type("Root", in: controller)
        for name in ["a", "b", "c", "d"] {
            controller.addChildAction(nil)
            let id = try #require(controller.canvas.editingNodeID)
            let node = try #require(controller.canvas.scene?.nodes[id])
            #expect(node.style.shape.drawsBackground, "\(name) is a box like the rest")
            #expect(node.frame.width > 50, "a blank node is a real node, not a sliver")
            type(name, in: controller)
        }
    }

    @Test func shapeChangesWhileTypingKeepTheDraft() throws {
        let (document, controller) = try makeUntitled()
        defer { document.close() }
        type("Root", in: controller)
        controller.addChildAction(nil)
        type("draft", in: controller)
        let id = try #require(controller.canvas.editingNodeID)
        controller.toggleNodeShapeAction(nil)
        #expect(controller.canvas.scene?.nodes[id]?.style.shape == .underline)
        #expect(controller.canvas.editingNodeID == id, "still typing")
        #expect(controller.canvas.editingDraftTitle?.text == "draft")
        controller.toggleNodeShapeAction(nil)
        #expect(controller.canvas.scene?.nodes[id]?.style.shape.drawsBackground == true)
    }

    @Test func mapLookIsOneUndoStepAndClearsContradictions() throws {
        let (document, controller) = try makeUntitled()
        defer { document.close() }
        type("Root", in: controller)
        controller.addChildAction(nil)
        type("a", in: controller)
        controller.canvas.commitEditing()
        let id = try #require(controller.canvas.selection.first)
        controller.setNodeShapeClass(box: true)
        document.store.undoManager.removeAllActions()
        controller.setNodeLook(.lines)
        #expect(controller.canvas.scene?.nodes[id]?.style.shape == .underline)
        document.store.undoManager.undo()
        #expect(document.model.nodes[id]?.style?.shape == .roundedRect)
        #expect(!document.store.undoManager.canUndo)
    }

    @Test func branchesNeverChangeSidesWhileBuilding() throws {
        let (document, controller) = try makeUntitled()
        defer { document.close() }
        type("Root", in: controller)
        controller.addChildAction(nil)
        let first = try #require(controller.canvas.editingNodeID)
        type("first", in: controller)
        #expect(document.model.nodes[first]?.side == .right, "the first branch reads rightwards")
        for index in 0..<4 {
            controller.addSiblingBelowAction(nil)
            type("sibling \(index)\nwith\nlines", in: controller)
        }
        controller.canvas.commitEditing()
        let root = try #require(document.model.roots.first)
        let children = try #require(document.model.nodes[root]?.children)
        #expect(children.count == 5)
        #expect(children.allSatisfy { document.model.nodes[$0]?.side == .right })
    }
}
