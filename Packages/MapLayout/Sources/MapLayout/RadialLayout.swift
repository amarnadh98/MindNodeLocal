import CoreGraphics
import Foundation

/// F-LAY-5 **radial**: root children spread evenly around 360°, sized by
/// subtree weight, deeper levels fanning outward (SPEC §9).
///
/// Each node receives an angular wedge proportional to its subtree's leaf
/// count; its rectangle is centred on the wedge's mid-angle. Nodes at one
/// depth share a ring radius, computed as the larger of
///
/// - the previous ring plus both rings' largest bounding radius plus the
///   level gap (so adjacent rings cannot touch), and
/// - the radius at which every node's bounding circle fits inside its
///   own wedge with half a sibling gap to spare (so same-ring neighbours
///   cannot touch either).
///
/// That makes overlap impossible by construction for arbitrary node
/// sizes, and the pass is linear in the number of nodes: one leaf-count
/// post-order, one wedge assignment, one placement loop.
enum RadialLayout {
    /// The narrowest wedge any child may receive. Splitting a parent's
    /// span by leaf count alone can hand a tiny subtree a near-zero
    /// wedge, and the ring-fit radius `(r + gap/2) / sin(wedge/2)` then
    /// explodes; flooring the angle keeps every ring finite for wildly
    /// unbalanced trees while leaving proportional wedges (the common
    /// case, all above the floor) untouched.
    static let minimumWedge: CGFloat = 2 * .pi / 36

    struct Wedge: Equatable {
        let lo: CGFloat
        let hi: CGFloat
        let depth: Int

        var width: CGFloat { hi - lo }
        var mid: CGFloat { (lo + hi) / 2 }
    }

    private struct Item {
        let id: String
        let size: CGSize
        let wedge: Wedge
    }

    /// The angular wedge of every node. Exposed to tests: the root's
    /// children's wedge widths are proportional to their leaf counts.
    static func wedgeMap(root: LayoutNode) -> [String: Wedge] {
        var leaves: [String: Int] = [:]
        _ = countLeaves(root, into: &leaves)
        var wedges: [String: Wedge] = [:]
        let fullTurn = 2 * CGFloat.pi
        assignWedges(
            root, lo: -CGFloat.pi / 2, hi: -CGFloat.pi / 2 + fullTurn,
            depth: 0, leaves: leaves, into: &wedges)
        return wedges
    }

    static func layout(root: LayoutNode, spacing: LayoutSpacing) -> LayoutResult {
        var frames: LayoutResult = [root.id: CGRect(origin: .zero, size: root.size)]
        guard !root.children.isEmpty else { return frames }

        let wedges = wedgeMap(root: root)
        var items: [Item] = []
        collectItems(root, wedges: wedges, into: &items)

        let maxDepth = items.map(\.wedge.depth).max() ?? 0
        var maxRadius = [CGFloat](repeating: 0, count: maxDepth + 1)
        var slotRadius = [CGFloat](repeating: 0, count: maxDepth + 1)
        var ringCount = [Int](repeating: 0, count: maxDepth + 1)
        let fullTurn = 2 * CGFloat.pi
        for item in items {
            let depth = item.wedge.depth
            let radius = hypot(item.size.width, item.size.height) / 2
            maxRadius[depth] = max(maxRadius[depth], radius)
            ringCount[depth] += 1
            // A single node on a ring has no same-ring neighbour to clear.
            guard item.wedge.width > 0, item.wedge.width < fullTurn else { continue }
            let fit =
                (radius + spacing.siblingGap / 2) / sin(item.wedge.width / 2)
            slotRadius[depth] = max(slotRadius[depth], fit)
        }

        var ring = [CGFloat](repeating: 0, count: maxDepth + 1)
        if maxDepth >= 1 {
            for depth in 1...maxDepth {
                let gap = depth == 1 ? spacing.rootGap : spacing.levelGap
                let separation = ring[depth - 1] + maxRadius[depth - 1] + maxRadius[depth] + gap
                let fit = ringCount[depth] > 1 ? slotRadius[depth] : 0
                ring[depth] = max(separation, fit)
            }
        }

        let center = CGPoint(x: root.size.width / 2, y: root.size.height / 2)
        for item in items where item.wedge.depth > 0 {
            let angle = item.wedge.mid
            let point = CGPoint(
                x: center.x + cos(angle) * ring[item.wedge.depth],
                y: center.y + sin(angle) * ring[item.wedge.depth])
            frames[item.id] = CGRect(
                x: point.x - item.size.width / 2,
                y: point.y - item.size.height / 2,
                width: item.size.width,
                height: item.size.height)
        }
        // The root stays at the layout origin (SPEC §9), whatever its
        // wedge's mid-angle would produce.
        frames[root.id] = CGRect(origin: .zero, size: root.size)
        return frames
    }

    private static func countLeaves(_ node: LayoutNode, into counts: inout [String: Int]) -> Int {
        guard !node.children.isEmpty else {
            counts[node.id] = 1
            return 1
        }
        var total = 0
        for child in node.children {
            total += countLeaves(child, into: &counts)
        }
        counts[node.id] = total
        return total
    }

    private static func assignWedges(
        _ node: LayoutNode,
        lo: CGFloat,
        hi: CGFloat,
        depth: Int,
        leaves: [String: Int],
        into wedges: inout [String: Wedge]
    ) {
        wedges[node.id] = Wedge(lo: lo, hi: hi, depth: depth)
        guard !node.children.isEmpty else { return }
        let total = node.children.reduce(0) { $0 + (leaves[$1.id] ?? 1) }
        guard total > 0 else { return }
        let spans = childSpans(
            weights: node.children.map { leaves[$0.id] ?? 1 }, span: hi - lo)
        var cursor = lo
        for (child, childSpan) in zip(node.children, spans) {
            assignWedges(
                child, lo: cursor, hi: cursor + childSpan, depth: depth + 1,
                leaves: leaves, into: &wedges)
            cursor += childSpan
        }
    }

    /// The angular span each child receives: proportional to its leaf
    /// weight, but never below `minimumWedge` (or an equal share when
    /// even the floor does not fit). Floored children are taken out of
    /// the proportional pool first, so the rest still add up to `span`.
    private static func childSpans(weights: [Int], span: CGFloat) -> [CGFloat] {
        let count = weights.count
        guard count > 0, span > 0 else { return Array(repeating: 0, count: count) }
        let floor = min(minimumWedge, span / CGFloat(count))
        var spans = [CGFloat](repeating: 0, count: count)
        var active = Array(0..<count)
        var remaining = span
        while !active.isEmpty {
            let weight = active.reduce(CGFloat(0)) { $0 + CGFloat(weights[$1]) }
            func share(_ index: Int) -> CGFloat {
                weight > 0
                    ? remaining * CGFloat(weights[index]) / weight
                    : remaining / CGFloat(active.count)
            }
            let floored = active.filter { share($0) < floor }
            guard !floored.isEmpty else {
                for index in active { spans[index] = share(index) }
                break
            }
            for index in floored {
                spans[index] = floor
                remaining = max(0, remaining - floor)
            }
            let flooredSet = Set(floored)
            active.removeAll { flooredSet.contains($0) }
        }
        return spans
    }

    private static func collectItems(
        _ node: LayoutNode, wedges: [String: Wedge], into items: inout [Item]
    ) {
        if let wedge = wedges[node.id] {
            items.append(Item(id: node.id, size: node.size, wedge: wedge))
        }
        for child in node.children {
            collectItems(child, wedges: wedges, into: &items)
        }
    }
}
