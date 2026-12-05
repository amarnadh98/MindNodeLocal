import MapCore
import MapLayout

/// Reads the declared structure of the tree a node belongs to (SPEC
/// §5.3): a root's own `structure` string, inherited by its whole tree.
/// Collapses three call sites (scene geometry, drag resolution, arrow
/// navigation) onto one ancestor walk, so they can never disagree about
/// which structure a node is laid out in.
enum StructureContext {
    /// The structure of `id`'s tree; unset or unknown roots fall back to
    /// the balanced mind map, exactly as `SceneGeometry.rootStructure`
    /// does for layout.
    static func structure(of id: String, in model: MapModel) -> LayoutStructure {
        var current = id
        var seen: Set<String> = [id]
        while let parent = model.nodes[current]?.parent, parent != current,
            !seen.contains(parent)
        {
            seen.insert(parent)
            current = parent
        }
        guard let raw = model.nodes[current]?.structure else {
            return .mindmapBalanced
        }
        return LayoutStructure(rawValue: raw) ?? .mindmapBalanced
    }

    /// Whether `id` is a root of the model (its tree's head).
    static func isRoot(_ id: String, in model: MapModel) -> Bool {
        model.nodes[id]?.parent == nil
    }
}
