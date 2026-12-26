import CanvasKit
import Foundation
import MapCore
import MapRender

extension DocumentWindowController {
    /// `command`, with every branch it turns into a tree of its own moved the
    /// shortest way clear of the drawings it would land on, in one undo step.
    func keepingDrawingsClear(_ command: MapCommand) -> MapCommand {
        guard let store, let scene = canvas.scene, !scene.drawings.isEmpty else { return command }
        var after = store.model
        guard (try? command.apply(to: &after)) != nil else { return command }
        let detached = after.roots.filter { store.model.nodes[$0]?.parent != nil }
        guard !detached.isEmpty else { return command }
        let landed = SceneGeometry.build(
            model: after, variant: currentVariant(), measurer: SceneRenderer.sharedMeasurer,
            theme: ThemeCatalog.shared.theme(for: after))

        var moves: [MapCommand] = []
        var settled: [CGRect] = []
        for id in detached {
            let branch = branchIDs(of: id, in: after)
            let old = box(of: branch, in: scene)
            let new = box(of: branch, in: landed)
            // What the branch already lay on, such as a frame around the
            // whole map, is not in its way.
            let drawings = scene.drawings.map(\.paintBounds).filter { !$0.intersects(old) }
            guard !new.isNull, drawings.contains(where: { $0.intersects(new) }) else { continue }
            let others = landed.nodes.filter { !branch.contains($0.key) }.map(\.value.frame)
            let shift = Self.shortestShift(of: new, clearOf: drawings + others + settled)
            settled.append(new.offsetBy(dx: shift.x, dy: shift.y))
            let offset = after.nodes[id]?.offset
            moves.append(
                .setOffset(
                    id: id, offset: ModelOffset(x: (offset?.x ?? 0) + shift.x, y: (offset?.y ?? 0) + shift.y)))
        }
        return moves.isEmpty ? command : .group(name: command.displayName, commands: [command] + moves)
    }

    /// The smallest straight move, down, up, right or left, that takes `box`
    /// clear of `taken`.
    static func shortestShift(of box: CGRect, clearOf taken: [CGRect], gap: CGFloat = 24) -> CGPoint {
        func slide(_ next: (CGRect, CGRect) -> CGPoint) -> CGPoint {
            var moved = box
            while let hit = taken.first(where: { $0.insetBy(dx: 1 - gap, dy: 1 - gap).intersects(moved) }) {
                moved.origin = next(moved, hit)
            }
            return CGPoint(x: moved.minX - box.minX, y: moved.minY - box.minY)
        }
        let shifts = [
            slide { CGPoint(x: $0.minX, y: $1.maxY + gap) },
            slide { CGPoint(x: $0.minX, y: $1.minY - gap - $0.height) },
            slide { CGPoint(x: $1.maxX + gap, y: $0.minY) },
            slide { CGPoint(x: $1.minX - gap - $0.width, y: $0.minY) },
        ]
        return shifts.min { abs($0.x + $0.y) < abs($1.x + $1.y) } ?? .zero
    }

    private func branchIDs(of root: String, in model: MapModel) -> Set<String> {
        var found: Set<String> = []
        var open = [root]
        while let id = open.popLast() {
            found.insert(id)
            open += model.nodes[id]?.children ?? []
        }
        return found
    }

    private func box(of ids: Set<String>, in scene: CanvasScene) -> CGRect {
        ids.reduce(.null) { box, id in scene.nodes[id].map { box.union($0.frame) } ?? box }
    }
}
