import CoreGraphics
import MapCore
import Testing

@testable import MapRender

/// Hand-drawn ink (ADR-0049): stable, bounded, and attached where it says.
struct SketchTests {
    private func box(_ id: String, _ x: Double, _ y: Double) -> DrawElement {
        DrawElement(id: id, kind: .rectangle, x: x, y: y, width: 100, height: 60, seed: 7)
    }

    private func arrow(_ style: DrawStyle = DrawStyle()) -> DrawElement {
        DrawElement(
            id: "arrow", kind: .arrow, points: [ModelOffset(x: 0, y: 0), ModelOffset(x: 1, y: 1)],
            style: style, seed: 3, start: DrawBinding(target: "a"), end: DrawBinding(target: "b"))
    }

    @Test func theSameElementAlwaysDrawsTheSameInk() throws {
        let placed = DrawingPlacement.place([box("a", 0, 0)]) { _ in nil }[0]
        let first = SketchRenderer.inks(for: placed, variant: .light)
        let second = SketchRenderer.inks(for: placed, variant: .light)
        #expect(first.map(\.path) == second.map(\.path))
    }

    @Test(arguments: DrawElement.Kind.allCases.filter(\.isShape))
    func shapeInkStaysInsideItsPaintBounds(kind: DrawElement.Kind) {
        var style = DrawStyle(fill: "blue", sloppiness: .wild)
        style.strokeWidth = 4
        let element = DrawElement(kind: kind, x: 40, y: 20, width: 160, height: 90, style: style, seed: 5)
        let placed = DrawingPlacement.place([element]) { _ in nil }[0]
        for ink in SketchRenderer.inks(for: placed, variant: .light) {
            #expect(placed.paintBounds.contains(ink.path.boundingBoxOfPath), "\(kind)")
        }
    }

    @Test func anArrowStopsAtTheOutlineAndFollowsItsTarget() throws {
        let near = DrawingPlacement.place([box("a", 0, 0), box("b", 300, 0), arrow()]) { _ in nil }
        let points = near[2].element.cgPoints
        #expect(abs(points[0].x - 106) < 1 && abs(points[1].x - 294) < 1)
        let far = DrawingPlacement.place([box("a", 0, 0), box("b", 500, 0), arrow()]) { _ in nil }
        #expect(abs(far[2].element.cgPoints[1].x - 494) < 1)
    }

    @Test func anArrowAttachesToAMindMapNode() {
        let placed = DrawingPlacement.place([box("a", 0, 0), arrow()]) { id in
            id == "b" ? CGRect(x: 0, y: 200, width: 100, height: 40) : nil
        }
        #expect(abs(placed[1].element.cgPoints[1].y - 194) < 1)
    }

    @Test func elbowConnectorsLeaveSquareToTheSide() {
        let placed = DrawingPlacement.place(
            [box("a", 0, 0), box("b", 300, 200), arrow(DrawStyle(route: .elbow))]) { _ in nil }
        let points = placed[2].element.cgPoints
        #expect(points[0] == CGPoint(x: 106, y: 30))
        #expect(points[1] == CGPoint(x: 294, y: 230))
    }

    @Test(arguments: 100...180)
    func aLabelIsCentredAtEveryWidth(width: Int) throws {
        let element = DrawElement(
            kind: .rectangle, x: 0, y: 0, width: Double(width), height: 120, text: "API gateway", seed: 1)
        let placed = DrawingPlacement.place([element]) { _ in nil }[0]
        let lines = SketchText.lines(placed, color: CGColor(gray: 0, alpha: 1))
        let size = SketchText.size("API gateway", style: element.style)
        let first = try #require(lines.first?.origin.y)
        let last = try #require(lines.last?.origin.y)
        // Baselines sit a little below the middle of the words, never above.
        #expect((first + last) / 2 > 60 && (first + last) / 2 < 60 + size.height / 2)
    }

    @Test func labelsAreMeasuredLikeTheyAreDrawn() {
        let style = DrawStyle()
        let one = SketchText.size("API gateway", style: style)
        let wrapped = SketchText.size("API gateway", style: style, width: one.width * 0.7)
        #expect(wrapped.height > one.height * 1.5)
        #expect(SketchText.size("a\n", style: style).height > SketchText.size("a", style: style).height * 1.5)
    }

    @Test func aClosedLineFillsAndAShapeCanGoWithoutItsOutline() {
        var loop = DrawElement(id: "l", kind: .line, style: DrawStyle(fill: "blue", fillStyle: .solid), seed: 1)
        loop.setPoints([(0, 0), (90, 0), (45, 80), (0, 0)].map { ModelOffset(x: $0.0, y: $0.1) })
        var open = loop
        open.setPoints([(0, 0), (90, 0), (45, 80), (0, 60)].map { ModelOffset(x: $0.0, y: $0.1) })
        var bare = DrawElement(
            id: "b", kind: .rectangle, width: 50, height: 50, style: DrawStyle(fill: "red", fillStyle: .solid), seed: 1)
        bare.style.stroke = DrawStyle.noStroke
        let inks = DrawingPlacement.place([loop, open, bare], nodeFrames: { _ in nil })
            .map { SketchRenderer.inks(for: $0, variant: .light) }
        #expect(inks[0].count == 2 && inks[0][0].fill != nil && inks[0][1].stroke != nil)
        #expect(inks[1].allSatisfy { $0.fill == nil })
        #expect(inks[2].count == 1 && inks[2][0].stroke == nil)
    }

    @Test func textFromAnotherAppGetsTheRoomItNeeds() {
        var style = DrawStyle(fontSize: 24)
        style.align = .center
        let tight = DrawElement(id: "t", kind: .text, x: 100, y: 50, width: 20, height: 12, text: "CDN", style: style)
        let settled = SketchText.settled([tight])[0]
        #expect(settled.width > 30 && settled.height > 24)
        #expect(abs(settled.frame.midX - 110) < 0.01 && abs(settled.frame.midY - 56) < 0.01)
    }
}
