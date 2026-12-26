import AppKit
import MapCore
import Testing

@testable import CanvasKit

/// The label beside the pointer during a node drag (F-EDT-5).
@MainActor
struct DragHintTests {
    @Test func namesTheChoicesOverEmptyCanvas() throws {
        let harness = DragHarness(model: sceneModel())
        let view = harness.view
        try harness.grab("branch-0")
        // Beyond the column of its siblings, where nothing is highlighted.
        let empty = CGPoint(x: harness.scene.bounds.midX, y: harness.scene.bounds.maxY + 150)
        harness.drag(to: empty)
        guard case .active(let session) = view.drag else {
            Issue.record("no drag")
            return
        }
        session.target = .newRoot(at: empty)
        #expect(CanvasView.dragHint(session, movesRoots: false)?.contains("⌥") == true)
        #expect(CanvasView.dragHint(session, movesRoots: true) == nil)

        view.handleFlagsChanged(.option)
        #expect(view.dragHint.superview === view && view.dragHint.text == "Stays where you drop it")
        #expect(view.bounds.contains(view.dragHint.frame))
        #expect(view.hitTest(CGPoint(x: view.dragHint.frame.midX, y: view.dragHint.frame.midY)) !== view.dragHint)
        view.handleFlagsChanged([])
        _ = view.handleDragKey("d", down: true)
        #expect(view.dragHint.text == "Becomes a map of its own")
        _ = view.handleDragKey("d", down: false)

        session.target = .reparent(parent: "root", index: 0)
        #expect(CanvasView.dragHint(session, movesRoots: false) == nil)
        harness.drop(at: empty)
        #expect(view.dragHint.superview == nil && view.dragHint.text == nil)
    }

    @Test func staysInsideTheWindowAtItsEdges() {
        let hint = DragHintView()
        hint.text = "Goes back"
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        for pointer in [CGPoint(x: 2, y: 2), CGPoint(x: 398, y: 298), CGPoint(x: 398, y: 2)] {
            hint.place(at: pointer, in: bounds)
            #expect(bounds.contains(hint.frame) && !hint.frame.contains(pointer))
        }
    }
}
