import CoreGraphics
import MapCore
import MapLayout
import MapRender

/// The scene build's *inputs* half (SPEC §11.3), split out of
/// `SceneGeometry` to keep the enum body under the lint budgets (the
/// per-node measurement source lives in `SceneGeometry+Media`): the
/// fold-count helpers, the depth/level-1 ancestry walk and the
/// manual-offset accumulation.
extension SceneGeometry {
    /// Same count from just the folded node's child list — the assembly
    /// loop's form: only folded nodes (rare) pay the walk, and the
    /// §11.8 fast path never copies the big `Node` value to ask "is this
    /// node folded?".
    static func foldedDescendantCount(ofChildren children: [String], in model: MapModel) -> Int {
        var count = 0
        var stack = children
        while let current = stack.popLast() {
            guard let child = model.nodes[current] else { continue }
            count += 1
            stack.append(contentsOf: child.children)
        }
        return count
    }

    /// The structure of a root's tree: the root's own override, else the
    /// document default (SPEC §5.3: structure is inherited until
    /// overridden; the canvas default is the balanced mind map).
    static func rootStructure(_ model: MapModel, rootID: String) -> LayoutStructure {
        guard let raw = model.nodes[rootID]?.structure,
            let structure = LayoutStructure(rawValue: raw)
        else {
            return .mindmapBalanced
        }
        return structure
    }

    /// Depth from the root and the level-1 ancestor that colors this
    /// node's branch, for every node the scene can show (folded subtrees
    /// pruned) — one walk, no ancestor chains per node.
    ///
    /// The same walk sums the manual offsets (SPEC §9: "offset is added
    /// after auto layout; descendants move with it"); nodes that stay
    /// where layout put them have no entry in `offsets`.
    static func ancestryMap(
        model: MapModel, rootID: String
    ) -> (ancestry: [String: AncestryInfo], offsets: [String: CGPoint]) {
        var result: [String: AncestryInfo] = [:]
        result.reserveCapacity(model.nodes.count)
        var offsets: [String: CGPoint] = [:]
        func walk(_ id: String, depth: Int, level1: String, inherited: CGPoint) {
            guard let node = model.nodes[id] else { return }
            // The level-1 ancestor of a root (depth 0) and of a
            // first-level node is the node itself.
            let ownLevel1 = depth <= 1 ? id : level1
            result[id] = AncestryInfo(depth: depth, level1AncestorID: ownLevel1)
            var shift = inherited
            if let offset = node.offset {
                shift.x += offset.x
                shift.y += offset.y
            }
            if shift != .zero { offsets[id] = shift }
            guard !node.folded else { return }
            for childID in node.children {
                walk(childID, depth: depth + 1, level1: ownLevel1, inherited: shift)
            }
        }
        walk(rootID, depth: 0, level1: rootID, inherited: .zero)
        return (result, offsets)
    }

    static func side(of node: Node) -> LayoutSide? {
        guard let sidePin = node.side else { return nil }
        return sidePin == .left ? .left : .right
    }
}
