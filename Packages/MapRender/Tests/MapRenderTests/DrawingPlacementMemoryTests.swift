import CoreGraphics
import MapCore
import Testing

@testable import MapRender

struct DrawingPlacementMemoryTests {
    /// Remembered placements are what a fresh one would give, whatever
    /// changed in between.
    @Test func rememberedPlacementsAreNeverStale() {
        func line(_ id: String, from: String?, to: String?) -> DrawElement {
            var element = DrawElement(id: id, kind: .arrow, text: id, seed: 1)
            element.setPoints([ModelOffset(x: 0, y: 0), ModelOffset(x: 300, y: 200)])
            element.start = from.map { DrawBinding(target: $0) }
            element.end = to.map { DrawBinding(target: $0) }
            return element
        }
        func box(_ id: String, _ x: Double) -> DrawElement {
            DrawElement(id: id, kind: .rectangle, x: x, y: x / 2, width: 100, height: 60, text: id, seed: 1)
        }
        var elements = [
            box("a", 0), box("b", 400), line("ab", from: "a", to: "b"), line("an", from: "a", to: "node"),
            line("free", from: nil, to: nil),
        ]
        var node: CGRect? = CGRect(x: 100, y: 500, width: 120, height: 40)
        var memory = DrawingPlacement.Memory()
        func check(_ step: Comment) {
            let nodes: (String) -> CGRect? = { $0 == "node" ? node : nil }
            let fresh = DrawingPlacement.place(elements, nodeFrames: nodes)
            for _ in 0..<2 {
                let known = DrawingPlacement.place(
                    elements, remembering: &memory, pictures: { _ in nil }, nodeFrames: nodes)
                #expect(known == fresh, step)
            }
        }
        check("first")
        elements[1].x += 250
        check("a box moved")
        elements[0].width = 220
        check("a box resized")
        elements[0].angle = 0.6
        check("a box turned")
        node = node?.offsetBy(dx: 90, dy: -200)
        check("the node moved")
        elements.swapAt(0, 2)
        check("the order changed")
        elements.removeAll { $0.id == "b" }
        check("a target went away")
        node = nil
        check("the node went away")
        elements.append(box("b", 50))
        check("the target came back")
    }
}
