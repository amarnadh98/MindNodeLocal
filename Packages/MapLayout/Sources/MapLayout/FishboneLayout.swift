import CoreGraphics
import Foundation

/// F-LAY-8 **fishbone**: the root is the head; level-1 ribs leave the head
/// at alternating ±60° angles, and each rib's descendants run out as
/// horizontal bones (SPEC §5.3).
///
/// A rib child's **left-edge midpoint** is placed exactly on the ±60° ray
/// from the head's right-edge midpoint, so the connector the canvas draws
/// between those two anchors is the rib. Each rib's horizontal bone
/// subtree is laid out by the one-sided engine and owns a disjoint
/// horizontal band, so ribs can never collide with each other or with the
/// head.
enum FishboneLayout {
    static func layout(root: LayoutNode, spacing: LayoutSpacing) -> LayoutResult {
        var frames: LayoutResult = [root.id: CGRect(origin: .zero, size: root.size)]
        guard !root.children.isEmpty else { return frames }

        let spineY = root.size.height / 2
        let ribSlope = tan(CGFloat.pi / 3)
        var cursorX = root.size.width + spacing.rootGap
        for (index, child) in root.children.enumerated() {
            let above = index % 2 == 0
            let subtree = MindmapLayout.layout(root: child, spacing: spacing, mirror: false)
            let bounds = unionBounds(subtree)
            guard let childFrame = subtree[child.id] else { continue }
            let dx = cursorX - bounds.minX
            let childLeft = childFrame.minX + dx
            let targetMidY =
                spineY + (above ? -1 : 1) * ribSlope * (childLeft - root.size.width)
            let dy = targetMidY - childFrame.midY
            for (id, frame) in subtree {
                frames[id] = frame.offsetBy(dx: dx, dy: dy)
            }
            cursorX += bounds.width + spacing.subtreeGap
        }
        return frames
    }

    private static func unionBounds(_ frames: LayoutResult) -> CGRect {
        var minX = CGFloat.infinity
        var minY = CGFloat.infinity
        var maxX = -CGFloat.infinity
        var maxY = -CGFloat.infinity
        for frame in frames.values {
            minX = min(minX, frame.minX)
            minY = min(minY, frame.minY)
            maxX = max(maxX, frame.maxX)
            maxY = max(maxY, frame.maxY)
        }
        guard minX.isFinite else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
