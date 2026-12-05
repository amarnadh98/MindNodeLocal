import CoreGraphics

/// F-LAY-7 **timeline (horizontal)**: a level-1 spine whose milestones
/// alternate above and below it, with each milestone's children stacked
/// outward from the spine (SPEC §5.3). The head (root) sits at the layout
/// origin, left of the spine.
///
/// Each level-1 subtree is laid out by the org engine — up for an
/// above-spine milestone, down for a below-spine one — so grandchildren
/// stack with the tidy tree's proven no-overlap contour. Subtrees reserve
/// disjoint horizontal bands in document order, which keeps neighbouring
/// milestones from ever sharing a column no matter how tall either side
/// grows.
enum TimelineLayout {
    static func layout(root: LayoutNode, spacing: LayoutSpacing) -> LayoutResult {
        var frames: LayoutResult = [root.id: CGRect(origin: .zero, size: root.size)]
        guard !root.children.isEmpty else { return frames }

        let spineY = root.size.height / 2
        var cursorX = root.size.width + spacing.rootGap
        for (index, child) in root.children.enumerated() {
            let above = index % 2 == 0
            let subtree = OrgLayout.layout(root: child, spacing: spacing, mirror: above)
            let bounds = unionBounds(subtree)
            guard let childFrame = subtree[child.id] else { continue }
            let dx = cursorX - bounds.minX
            // The milestone's near edge clears the spine by the root gap:
            // its bottom for an above milestone, its top for a below one.
            let dy =
                above
                ? spineY - spacing.rootGap - childFrame.maxY
                : spineY + spacing.rootGap - childFrame.minY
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
