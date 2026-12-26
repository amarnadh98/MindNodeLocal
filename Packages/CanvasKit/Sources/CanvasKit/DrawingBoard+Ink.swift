import AppKit
import MapCore
import MapRender

/// Freehand input. macOS merges the mouse moves an app has not read yet
/// into one, which cuts the corners off a quick stroke. While the pen is
/// in hand the board asks for every one of them, and draws once for all that
/// are waiting, so a big diagram does not make the ink trail behind.
extension DrawingBoard {
    var isInking: Bool {
        if case .pen = gesture { true } else { false }
    }

    /// The setting is the whole app's and counts from when the mouse moves,
    /// so waiting for the press would lose the start of the stroke. The
    /// canvas under the pointer has the say.
    func askForMoves() {
        let merges = tool != .pen
        if NSEvent.isMouseCoalescingEnabled != merges { NSEvent.isMouseCoalescingEnabled = merges }
    }

    func mouseDragged(with event: NSEvent, at view: CGPoint) -> Bool {
        guard isInking, let canvas else { return mouseDragged(to: view, flags: event.modifierFlags) }
        var trail = [view]
        while let next = canvas.window?.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast, inMode: .eventTracking, dequeue: false),
            next.type == .leftMouseDragged,
            let move = canvas.window?.nextEvent(
                matching: .leftMouseDragged, until: .distantPast, inMode: .eventTracking, dequeue: true)
        {
            trail.append(canvas.convert(move.locationInWindow, from: nil))
        }
        ink(along: trail)
        return true
    }

    /// Adds the points to the stroke, leaving out those within a pixel of
    /// the one before.
    func ink(along trail: [CGPoint]) {
        guard let canvas, case .pen(var element) = gesture else { return }
        var points = element.points ?? []
        let before = points.count
        for view in trail {
            let point = canvas.camera.modelPoint(for: view)
            if let last = points.last, hypot(point.x - last.x, point.y - last.y) < 1 / canvas.camera.scale {
                continue
            }
            points.append(offset(point))
        }
        guard points.count > before else { return }
        element.setPoints(points)
        gesture = .pen(element)
        working = elements + [element]
        // Nothing else moves while the pen writes.
        if !showAgain(element) { refresh() }
    }

    /// Updates the topmost drawing alone; false when it is not on show yet.
    func showAgain(_ element: DrawElement) -> Bool {
        guard let canvas, placed.last?.element.id == element.id, let layer = layers[element.id],
            let drawing = DrawingPlacement.place([element], nodeFrames: { _ in nil }).first
        else { return false }
        placed[placed.count - 1] = drawing
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.show(
            drawing, variant: canvas.scene?.variant ?? canvas.effectiveVariant, contentsScale: labelScale,
            hidesLabel: false)
        CATransaction.commit()
        return true
    }
}
