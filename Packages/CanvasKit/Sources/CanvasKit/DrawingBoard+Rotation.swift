import AppKit
import MapCore
import MapRender

/// Turning a selection (F-DRW-14).
extension DrawingBoard {
    /// A frame stays upright, so a selection with one does not turn.
    public var canRotate: Bool { !selection.isEmpty && !selected.contains { $0.kind == .frame } }

    /// Turns the selection around its middle.
    public func rotate(by angle: Double) {
        let ids = selection
        guard canRotate, let box = DrawingGeometry.bounds(of: placed.filter { ids.contains($0.element.id) }) else {
            return
        }
        commit(rotated(elements, ids, by: angle, around: CGPoint(x: box.midX, y: box.midY)), name: "Rotate Drawing")
        onChange?()
    }

    /// Sets every selected element upright again, each where it is.
    public func straighten() {
        edit("Straighten Drawing") { $0.angle = nil }
        onChange?()
    }

    func rotated(
        _ source: [DrawElement], _ ids: Set<String>, by angle: Double, around center: CGPoint
    ) -> [DrawElement] {
        source.map { element in
            guard ids.contains(element.id) else { return element }
            var copy = element
            copy.rotate(by: angle, around: center)
            return copy
        }
    }
}
