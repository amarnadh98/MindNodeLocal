import AppKit
import MapCore
import MapRender
import Testing

@testable import CanvasKit

/// Words on arrows, and frames that hold their contents (F-DRW-4/8).
@MainActor
struct DrawingLabelTests {
    private func write(_ text: String, in harness: BoardHarness) {
        let editor = harness.view.subviews.compactMap { $0 as? DrawingTextView }.first
        #expect(editor != nil, "the label opens for typing")
        editor?.string = text
        harness.board.commitText()
    }

    private func drawArrow(_ harness: BoardHarness) {
        harness.key("a")
        harness.drag((200, 300), (600, 300))
    }

    @Test func doubleClickingAnArrowLabelsItInOneUndoStep() throws {
        let harness = BoardHarness()
        drawArrow(harness)
        let before = harness.commands.count
        // The middle, where the bend dot of a selected line sits.
        harness.click(400, 300)
        harness.click(400, 300, clicks: 2)
        write("HTTPS", in: harness)
        let arrow = try #require(harness.elements.first)
        #expect(arrow.text == "HTTPS" && arrow.points?.count == 2, "labelled, not bent")
        #expect(harness.commands.count == before + 1)
        #expect(harness.board.accessibilityElements.first?.accessibilityLabel()?.contains("HTTPS") == true)

        let placed = try #require(harness.board.placed.first)
        let box = try #require(placed.labelBox)
        #expect(abs(box.midX - placed.frame.midX) < 1 && placed.paintBounds.contains(box))
        let line = try #require(SketchRenderer.inks(for: placed, variant: .light).first)
        #expect(line.path.intersection(CGPath(rect: box, transform: nil)).isEmpty)
        #expect(
            !line.path.copy(strokingWithWidth: 2, lineCap: .butt, lineJoin: .miter, miterLimit: 1)
                .contains(CGPoint(x: box.midX, y: box.midY)))

        // It can still be bent, beside the words.
        let bend = DrawingGeometry.handles(for: [placed]).first { $0.handle == .bend(after: 0) }
        #expect(bend.map { box.contains($0.at) } == false)
    }

    @Test func returnOpensAndEmptyingRemovesTheLabel() {
        let harness = BoardHarness()
        drawArrow(harness)
        harness.key("\r", code: 36)
        write("publishes", in: harness)
        #expect(harness.elements.first?.text == "publishes")
        harness.key("\r", code: 36)
        write("", in: harness)
        #expect(harness.elements.count == 1 && harness.elements.first?.text == nil)
    }

    private func framed() -> BoardHarness {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = [
            DrawElement(id: "frame", kind: .frame, x: 100, y: 100, width: 500, height: 400, text: "VPC"),
            DrawElement(id: "in1", kind: .rectangle, x: 150, y: 200, width: 100, height: 60),
            DrawElement(id: "in2", kind: .rectangle, x: 400, y: 200, width: 100, height: 60),
            DrawElement(id: "out", kind: .rectangle, x: 700, y: 200, width: 100, height: 60),
            link("inner", "in1", "in2"), link("crossing", "in2", "out"),
        ]
        let harness = BoardHarness(model)
        harness.view.camera = Camera(origin: .zero, scale: 1)
        return harness
    }

    private func link(_ id: String, _ from: String, _ to: String) -> DrawElement {
        var line = DrawElement(
            id: id, kind: .arrow, start: DrawBinding(target: from), end: DrawBinding(target: to))
        line.setPoints([ModelOffset(x: 260, y: 230), ModelOffset(x: 390, y: 230)])
        return line
    }

    private func drag(_ harness: BoardHarness, _ from: CGPoint, by: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
        let camera = harness.view.camera
        let start = camera.screenPoint(for: from)
        let end = camera.screenPoint(for: CGPoint(x: from.x + by.x, y: from.y + by.y))
        harness.drag((start.x, start.y), (end.x, end.y), flags)
    }

    @Test func aFrameMovesWithWhatItHolds() {
        let harness = framed()
        drag(harness, CGPoint(x: 100, y: 400), by: CGPoint(x: 40, y: 30), .command)
        // ⌘ on a drag means "no snapping", so the shift is exact.
        let byID = Dictionary(uniqueKeysWithValues: harness.elements.map { ($0.id, $0) })
        #expect(abs((byID["frame"]?.x ?? 0) - 140) < 0.5 && abs((byID["in1"]?.x ?? 0) - 190) < 0.5)
        #expect(byID["out"]?.x == 700, "what is outside stays")
        #expect(byID["crossing"]?.start?.target == "in2" && byID["crossing"]?.end?.target == "out")
        #expect(byID["inner"]?.start?.target == "in1" && byID["inner"]?.end?.target == "in2")
        #expect(harness.commands.count == 1)
    }

    @Test func theInsideOfAFrameBelongsToItsContents() {
        let harness = framed()
        #expect(harness.board.hit(CGPoint(x: 300, y: 420), front: false) == nil)
        #expect(harness.board.hit(CGPoint(x: 120, y: 120), front: false)?.element.id == "frame", "the title")
        #expect(harness.board.hit(CGPoint(x: 200, y: 230), front: false)?.element.id == "in1")
        harness.board.select(["frame"])
        harness.board.deleteSelection()
        #expect(harness.elements.map(\.id) == ["in1", "in2", "out", "inner", "crossing"])
    }

    @Test func assistiveToolsReachWhatIsInsideAFrame() {
        let harness = framed()
        func name(at point: CGPoint) -> String? {
            let view = harness.view.convert(harness.view.camera.screenPoint(for: point), to: nil)
            let found = harness.view.accessibilityHitTest(harness.window.convertPoint(toScreen: view))
            return (found as? DrawingAccessibilityElement)?.drawingID
        }
        #expect(name(at: CGPoint(x: 200, y: 230)) == "in1")
        #expect(name(at: CGPoint(x: 120, y: 120)) == "frame")
        #expect(name(at: CGPoint(x: 300, y: 420)) == nil, "empty space inside is the canvas")
    }

    @Test func duplicatingAFrameCopiesItsContents() {
        let harness = framed()
        harness.board.select(["frame"])
        harness.board.duplicateSelection()
        #expect(harness.elements.count == 6 + 4, "frame, two boxes and the arrow between them")
    }

    @Test func aNewFrameGoesBehindAndAsksForItsName() {
        let harness = BoardHarness()
        harness.key("r")
        harness.drag((300, 300), (400, 360))
        harness.key("", code: 53)
        harness.key("f")
        harness.drag((200, 200), (600, 500))
        write("Payments", in: harness)
        #expect(harness.elements.map(\.kind) == [.frame, .rectangle])
        #expect(harness.elements.first?.text == "Payments")
        #expect(harness.elements.first.map { $0.height == $0.frame.height } == true)
    }

    @Test func aLinkedShapeInsideAFrameLandsNextToItsSource() throws {
        let harness = framed()
        harness.board.select(["in1"])
        let below = try #require(harness.board.connectors.first { $0.side == CGPoint(x: 0, y: 1) })
        let dot = harness.view.camera.screenPoint(for: below.at)
        harness.click(dot.x, dot.y)
        harness.board.commitText()
        let added = try #require(harness.elements.last { $0.kind == .rectangle })
        #expect(added.x == 150 && added.y == 350)
    }
}
