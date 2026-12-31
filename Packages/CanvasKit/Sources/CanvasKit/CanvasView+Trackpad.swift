import AppKit

/// Trackpad and wheel input: panning, zooming, and what a press means
/// before it can reach a node.
extension CanvasView {
    /// Two-finger scroll pans; ⌘ or ⌥ turns it into a zoom at the
    /// pointer (the Figma/Excalidraw/Freeform habit).
    public override func scrollWheel(with event: NSEvent) {
        var dx = event.scrollingDeltaX
        var dy = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas {
            let lineHeight: CGFloat = 12
            dx *= lineHeight
            dy *= lineHeight
        }
        if !event.modifierFlags.isDisjoint(with: [.command, .option]) {
            // Momentum after the fingers lift would keep zooming.
            guard dy != 0, event.momentumPhase.isEmpty else { return }
            zoom(
                scale: camera.scale * exp(min(max(dy, -60), 60) * 0.008),
                around: convert(event.locationInWindow, from: nil))
            return
        }
        panByScreen(dx: dx, dy: dy)
    }

    public override func magnify(with event: NSEvent) {
        let anchor = convert(event.locationInWindow, from: nil)
        zoom(scale: camera.scale * (1 + event.magnification), around: anchor)
    }

    /// Two-finger double-tap: zoom onto the node under the pointer, or
    /// back out to the whole canvas when already close.
    public override func smartMagnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let id = nodeID(at: point), let frame = scene?.nodes[id]?.frame, camera.scale < 1.4 {
            let target = min(max(bounds.width * 0.4 / frame.width, 1.5), 2.5)
            moveCamera(
                to: Camera(
                    origin: CGPoint(
                        x: frame.midX - bounds.midX / target, y: frame.midY - bounds.midY / target),
                    scale: target),
                duration: CameraEasing.fitDuration)
        } else {
            zoomToFit(animated: true)
        }
    }

    func handleToolMouseDown(_ point: CGPoint, with event: NSEvent) -> Bool {
        // Drawing tools, drawing handles and ink above the mind map.
        if pendingConnectionSource == nil, board.mouseDown(at: point, with: event) {
            return true
        }
        // The Node Well "+" acts before any node hit-test: it sits outside
        // the node's frame, but its radius can overlap a neighbour.
        if let handle = addHandle(at: point), let add = onAddChildAtHandle {
            add(handle.nodeID, handle.side)
            return true
        }
        return false
    }

    /// ⌥/⌘ pressed or released during a drag (F-EDT-5); see
    /// CanvasView+Drag.swift.
    public override func flagsChanged(with event: NSEvent) {
        handleFlagsChanged(event.modifierFlags)
        board.flagsChanged(event.modifierFlags)
        super.flagsChanged(with: event)
    }
}
