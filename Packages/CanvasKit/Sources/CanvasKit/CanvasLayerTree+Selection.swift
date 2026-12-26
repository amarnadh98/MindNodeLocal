import AppKit
import MapRender

/// Selection rings.
extension CanvasLayerTree {
    /// Selection rings for the visible selected ids (§7.6's 120 ms
    /// fade rides CA's default action; ring geometry lives in model
    /// space so the camera transform carries it).
    public func updateSelection(_ selection: Set<String>, color: CGColor, camera: Camera) {
        let stale = selectionRings.filter { !selection.contains($0.key) || scene?.nodes[$0.key] == nil }
        for (id, ring) in stale {
            ring.removeFromSuperlayer()
            selectionRings.removeValue(forKey: id)
        }
        for id in selection.sorted() {
            guard let node = scene?.nodes[id], nodeLayers[id] != nil else { continue }
            let ring: CAShapeLayer
            if let existing = selectionRings[id] {
                ring = existing
            } else {
                ring = CAShapeLayer()
                ring.fillColor = nil
                ring.strokeColor = color
                ring.zPosition = 2
                ring.lineWidth = 2.5 / camera.scale
                ring.transform = Self.modelSpaceTransform(for: camera)
                content.addSublayer(ring)
                selectionRings[id] = ring
            }
            ring.path = Self.ringPath(node: node)
            let shift = dragShift?.offset(id) ?? .zero
            ring.position = CGPoint(x: shift.x * camera.scale, y: shift.y * camera.scale)
            ring.lineWidth = 2.5 / camera.scale
        }
    }

    /// Rings travel with their nodes: same spring, same offset.
    func springSelectionRings(plan: RelayoutPlan, camera: Camera) {
        for (id, ring) in selectionRings {
            var offset = releasedShift?.offset(id) ?? .zero
            if case .spring(let from, let to)? = plan.moves[id] {
                offset.x += from.x - to.x
                offset.y += from.y - to.y
            }
            guard offset != .zero else { continue }
            RelayoutAnimator.spring(
                ring,
                from: CGPoint(x: offset.x * camera.scale, y: offset.y * camera.scale), to: .zero)
        }
    }

    static func ringPath(node: SceneNode) -> CGPath {
        let ring = node.frame.insetBy(dx: -3, dy: -3)
        let radius: CGFloat = node.style.shape == .underline ? 4 : min(10, node.style.cornerRadius + 3)
        return CGPath(
            roundedRect: ring, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}
