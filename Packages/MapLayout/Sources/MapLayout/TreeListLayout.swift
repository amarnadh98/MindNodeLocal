import CoreGraphics

/// F-LAY-6 **tree / list (indented)**: a vertical file-tree style outline —
/// pre-order rows stacked top to bottom, with `x = depth × indent`, as
/// SPEC §9 defines. Every node owns a distinct horizontal row, so the
/// placement cannot overlap regardless of node widths; the row gap is the
/// sibling gap and the indent grows with the spacing preset.
enum TreeListLayout {
    /// One depth step's horizontal indent. The level gap carries the
    /// structural distance and the sibling gap keeps the labels clear of
    /// the connector, so Narrow/Default/Wide all stay proportional.
    static func indent(_ spacing: LayoutSpacing) -> CGFloat {
        spacing.levelGap + spacing.siblingGap
    }

    static func layout(root: LayoutNode, spacing: LayoutSpacing) -> LayoutResult {
        var frames: LayoutResult = [:]
        let indent = indent(spacing)
        var cursorY: CGFloat = 0
        func walk(_ node: LayoutNode, depth: Int) {
            frames[node.id] = CGRect(
                x: CGFloat(depth) * indent,
                y: cursorY,
                width: node.size.width,
                height: node.size.height)
            cursorY += node.size.height + spacing.siblingGap
            for child in node.children {
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return frames
    }
}
