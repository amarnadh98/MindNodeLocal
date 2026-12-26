import AppKit
import MapCore
import MapRender
import Testing

@testable import CanvasKit

/// Turning drawings (F-DRW-14).
@MainActor
struct DrawingRotationTests {
    private func harness(_ drawings: [DrawElement]) -> BoardHarness {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = drawings
        return BoardHarness(model)
    }

    private func box(_ id: String = "a", x: Double = 300, angle: Double? = nil) -> DrawElement {
        DrawElement(
            id: id, kind: .rectangle, x: x, y: 300, width: 200, height: 80, text: "Turned",
            style: DrawStyle(fill: "blue"), angle: angle)
    }

    private func isClose(_ one: CGPoint, _ other: CGPoint, _ slack: CGFloat = 0.01) -> Bool {
        hypot(one.x - other.x, one.y - other.y) < slack
    }

    @Test func draggingTheRoundHandleTurnsOnceAndUndoes() throws {
        let harness = harness([box()])
        harness.board.select(["a"])
        let grip = DrawingChrome.gripPoint(
            .turn, CGPoint(x: 500, y: 300), padding: 4, angle: 0, camera: harness.view.camera)
        // A quarter turn clockwise about the middle (400, 340).
        harness.drag((grip.x, grip.y), (400 - (grip.y - 340), 340 + (grip.x - 400)))
        let turned = try #require(harness.elements.first)
        #expect(abs((turned.angle ?? 0) - .pi / 2) < 0.001)
        #expect(turned.frame == box().frame)
        #expect(harness.commands.count == 1)
        let bounds = try #require(harness.board.placedDrawing("a")).frame
        #expect(abs(bounds.width - 80) < 0.01 && abs(bounds.height - 200) < 0.01)
    }

    @Test func clicksFollowTheTurnedShape() {
        let harness = harness([box(angle: .pi / 2)])
        #expect(harness.board.drawingID(at: CGPoint(x: 400, y: 420)) == "a")
        #expect(harness.board.drawingID(at: CGPoint(x: 480, y: 340)) == nil)
    }

    @Test func resizingATurnedShapeHoldsTheOppositeCorner() throws {
        let harness = harness([box(angle: 0.5)])
        harness.board.select(["a"])
        let old = harness.elements[0]
        let fixed = CGPoint(x: 300, y: 300).applying(old.turn)
        let corner = CGPoint(x: 500, y: 380).applying(old.turn)
        let grip = DrawingChrome.gripPoint(
            .box(x: 1, y: 1), corner, padding: 4, angle: 0.5, camera: harness.view.camera)
        harness.drag((grip.x, grip.y), (grip.x + 60, grip.y + 70))
        let new = harness.elements[0]
        #expect(new.width > 230 && new.angle == 0.5)
        #expect(isClose(new.frame.origin.applying(new.turn), fixed))
        let moved = CGPoint(x: new.frame.maxX, y: new.frame.maxY).applying(new.turn)
        #expect(isClose(moved, CGPoint(x: corner.x + 60, y: corner.y + 70)))
    }

    @Test func aSelectionTurnsTogetherAndKeepsItsArrow() throws {
        var arrow = DrawElement(
            id: "link", kind: .arrow, start: DrawBinding(target: "a"), end: DrawBinding(target: "b"))
        arrow.setPoints([ModelOffset(x: 400, y: 340), ModelOffset(x: 900, y: 340)])
        let harness = harness([box(), box("b", x: 700), arrow])
        harness.board.select(["a", "b", "link"])
        harness.board.rotate(by: .pi / 2)
        #expect(harness.elements[0].frame.midX == harness.elements[1].frame.midX)
        let line = try #require(harness.board.placedDrawing("link")).element.cgPoints
        #expect(abs(line[0].x - line[1].x) < 0.01)
        let upper = try #require(harness.board.placedDrawing("a")).frame
        #expect(abs(line[0].y - upper.maxY - DrawingPlacement.gap) < 1)
        harness.board.straighten()
        #expect(harness.elements.allSatisfy { $0.angle == nil })
    }

    @Test func framesStayUpright() {
        let harness = harness([DrawElement(id: "f", kind: .frame, x: 0, y: 0, width: 300, height: 200)])
        harness.board.select(["f"])
        harness.board.rotate(by: 1)
        #expect(!harness.board.canRotate && harness.commands.isEmpty)
    }

    @Test func theLayerFollowsMovesTurnsAndUndoWithoutRedrawing() throws {
        let layer = DrawingLayer()
        func show(_ element: DrawElement) {
            let placed = DrawingPlacement.place([element], nodeFrames: { _ in nil })[0]
            layer.show(placed, variant: .light, contentsScale: 1, hidesLabel: false)
            // Any point of the first ink lands where the element puts it.
            let first = layer.shown?.element ?? element
            let shown = first.frame.origin.applying(layer.affineTransform())
            let there = CGPoint(x: shown.x + layer.position.x, y: shown.y + layer.position.y)
            #expect(isClose(there, element.frame.origin.applying(element.turn)))
        }
        let start = box()
        show(start)
        var moved = start
        moved.angle = 0.7
        moved.translate(x: 50, y: 20)
        show(moved)
        // Still the ink of the first drawing, only placed anew.
        #expect(layer.shown?.element == start)
        show(start)
        show(moved)
    }

    @Test func shiftStepsAndUprightHolds() {
        let center = CGPoint.zero
        func turn(_ degrees: CGFloat, steps: Bool = false, free: Bool = false) -> CGFloat {
            let angle = degrees * .pi / 180
            return DrawingGeometry.turned(
                from: CGPoint(x: 10, y: 0), to: CGPoint(x: 10 * cos(angle), y: 10 * sin(angle)), around: center,
                angle: 0, steps: steps, free: free) * 180 / .pi
        }
        #expect(abs(turn(40, steps: true) - 45) < 0.01)
        #expect(abs(turn(88) - 90) < 0.01)
        #expect(abs(turn(88, free: true) - 88) < 0.01)
    }
}
