import CoreGraphics
import QuartzCore

/// A live node drag as the layer tree sees it: which nodes (whole
/// subtrees) are displaced from their laid-out frames, and by how much.
struct DragShift {
    let ids: Set<String>
    var delta: CGPoint

    func offset(_ id: String) -> CGPoint { ids.contains(id) ? delta : .zero }
}

extension SceneBranch {
    /// This branch while one or both of its ends are being dragged.
    func shifted(by shift: DragShift) -> SceneBranch {
        let fromShift = shift.offset(parentID)
        let toShift = shift.offset(childID)
        guard fromShift != .zero || toShift != .zero else { return self }
        return SceneBranch(
            parentID: parentID, childID: childID,
            from: CGPoint(x: from.x + fromShift.x, y: from.y + fromShift.y),
            to: CGPoint(x: to.x + toShift.x, y: to.y + toShift.y),
            direction: direction, axis: axis, startWidth: startWidth, endWidth: endWidth,
            color: color, lineStyle: lineStyle)
    }
}

/// Live node dragging: the real layers follow the pointer (the branch
/// stretches along), and letting go springs them into the next layout.
extension CanvasLayerTree {
    /// Displaces the dragged subtrees. Geometry only — no re-raster.
    func setDragShift(_ shift: DragShift, camera: Camera, viewport: CGSize, backingScale: CGFloat) {
        dragShift = shift
        updateCamera(camera: camera, viewport: viewport, backingScale: backingScale)
        for (id, ring) in selectionRings {
            let offset = shift.offset(id)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.position = CGPoint(x: offset.x * camera.scale, y: offset.y * camera.scale)
            CATransaction.commit()
        }
    }

    /// Ends a drag that changed nothing: everything springs home. A drop
    /// that performed a command already released the shift in `apply`.
    func releaseDragShift(
        camera: Camera, viewport: CGSize, backingScale: CGFloat, reduceMotion: Bool
    ) {
        guard let shift = dragShift else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        dragShift = nil
        releasedShift = reduceMotion ? nil : shift
        realizeVisible(
            camera: camera, viewport: viewport, backingScale: backingScale, plan: nil,
            reduceMotion: reduceMotion)
        for ring in selectionRings.values { ring.position = .zero }
        if !reduceMotion {
            springSelectionRings(plan: RelayoutPlan(moves: [:], branchMorphs: []), camera: camera)
        }
        releasedShift = nil
    }
}
