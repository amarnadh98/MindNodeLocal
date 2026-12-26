import AppKit
import CanvasKit
import MapCore
import MapLayout

/// Keeps a balanced map still while it is being built (ADR-0050).
///
/// The balanced layout re-splits free root children by height on every
/// change, so a branch could jump to the other side of the map because a
/// different one grew by a line. Creating a node therefore stores the
/// sides everything already has: what you placed stays where it is, and
/// Balance Map remains the one command that moves branches across.
@MainActor
extension DocumentWindowController {
    /// Where a new child of `parent` goes: the right side of an empty
    /// root, else the shorter side. `nil` off balanced roots.
    func newChildSide(parent: String) -> SidePin? {
        guard let model = store?.model, isBalancedRoot(parent) else { return nil }
        var heights: [SidePin: CGFloat] = [:]
        for child in model.nodes[parent]?.children ?? [] {
            guard let side = model.nodes[child]?.side ?? shownSide(of: child) else { continue }
            heights[side, default: 0] += extent(of: child)
        }
        return heights[.left, default: 0] < heights[.right, default: 0] ? .left : .right
    }

    /// The side `id` is drawn on when it is a balanced root's child.
    func shownSide(of id: String) -> SidePin? {
        guard let parent = store?.model.nodes[id]?.parent, isBalancedRoot(parent),
            let frame = canvas.scene?.nodes[id]?.frame,
            let rootFrame = canvas.scene?.nodes[parent]?.frame
        else { return nil }
        return frame.midX < rootFrame.midX ? .left : .right
    }

    /// `command`, plus the shown side of every still-free sibling the
    /// new node could push across — still one undo step.
    func holdingSides(around anchors: [String], _ command: MapCommand) -> MapCommand {
        guard let model = store?.model else { return command }
        var parents: Set<String> = []
        for anchor in anchors {
            if isBalancedRoot(anchor) { parents.insert(anchor) }
            if let parent = model.nodes[anchor]?.parent, isBalancedRoot(parent) {
                parents.insert(parent)
            }
        }
        let holds = parents.sorted().flatMap { model.nodes[$0]?.children ?? [] }
            .filter { model.nodes[$0]?.side == nil }
            .compactMap { id in shownSide(of: id).map { MapCommand.setSide(id: id, side: $0) } }
        guard !holds.isEmpty else { return command }
        return .group(name: "Add Node", commands: holds + [command])
    }

    private func isBalancedRoot(_ id: String) -> Bool {
        guard let node = store?.model.nodes[id], node.parent == nil else { return false }
        return node.structure.flatMap(LayoutStructure.init(rawValue:)) ?? .mindmapBalanced
            == .mindmapBalanced
    }

    /// The drawn height of a visible subtree.
    private func extent(of id: String) -> CGFloat {
        guard let model = store?.model, let scene = canvas.scene else { return 0 }
        var bounds = CGRect.null
        var stack = [id]
        while let next = stack.popLast() {
            guard let frame = scene.nodes[next]?.frame else { continue }
            bounds = bounds.union(frame)
            stack += model.nodes[next]?.children ?? []
        }
        return bounds.isNull ? 0 : bounds.height
    }
}
