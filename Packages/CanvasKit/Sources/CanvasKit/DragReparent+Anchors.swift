import CoreGraphics
import MapCore

/// Sibling anchors, gap corridors and the radial-angle helpers the drop
/// resolver works in. Split from `DragReparent.swift` to keep each type
/// body reviewable.
extension DropTargetResolver {
    // MARK: sibling anchors

    /// A visible, non-excluded child of a parent, with its pre-drop index.
    struct Anchor {
        let id: String
        let index: Int
        let frame: CGRect
    }

    /// The parent's anchor children in model order — which is the
    /// stacking order of every current layout (each side of a balanced
    /// root preserves model order top-to-bottom).
    static func anchorList(
        model: MapModel, scene: CanvasScene, parent: String, excluded: Set<String>
    ) -> [Anchor] {
        var result: [Anchor] = []
        for (index, childID) in (model.nodes[parent]?.children ?? []).enumerated() {
            guard let frame = scene.nodes[childID]?.frame, !excluded.contains(childID) else {
                continue
            }
            result.append(Anchor(id: childID, index: index, frame: frame))
        }
        return result
    }

    /// A balanced root fans both sides: anchors stay on the cursor's side
    /// of the parent. Any other parent (or a one-sided root) keeps all.
    static func sideAnchors(
        anchors: [Anchor], parentFrame: CGRect?, point: CGPoint, stack: SiblingStack
    ) -> [Anchor] {
        guard stack != .radial else { return anchors }
        let columns = splitBySide(anchors: anchors, parentFrame: parentFrame, stack: stack)
        guard columns.count > 1 else { return columns.first ?? anchors }
        let center = stack == .vertical ? parentFrame?.midX ?? 0 : parentFrame?.midY ?? 0
        let cursor = stack == .vertical ? point.x : point.y
        let side = cursor < center ? columns[0] : columns[1]
        return side.isEmpty ? anchors : side
    }

    /// Splits anchors into the parent's two sides when it fans both ways
    /// (a balanced root); otherwise one column.
    static func splitBySide(
        anchors: [Anchor], parentFrame: CGRect?, stack: SiblingStack
    ) -> [[Anchor]] {
        guard stack != .radial, let parentFrame, anchors.count > 1 else { return [anchors] }
        let coordinate: (CGRect) -> CGFloat = stack == .vertical ? { $0.midX } : { $0.midY }
        let center = stack == .vertical ? parentFrame.midX : parentFrame.midY
        let before = anchors.filter { coordinate($0.frame) < center }
        let after = anchors.filter { coordinate($0.frame) >= center }
        return before.isEmpty || after.isEmpty ? [anchors] : [before, after]
    }

    // MARK: gap corridors

    struct GapCandidate {
        let parent: String
        let index: Int
        let line: DropLine
        let distance: CGFloat
    }

    /// The gap corridor containing `point`, nearest to it. Corridors of
    /// nested subtrees can overlap; distance to the insertion line
    /// resolves the tie, then parent and index for determinism.
    static func nearestGap(
        model: MapModel, scene: CanvasScene, point: CGPoint, excluded: Set<String>
    ) -> GapCandidate? {
        var best: GapCandidate?
        for parent in scene.nodes.keys.sorted() {
            guard let parentFrame = scene.nodes[parent]?.frame else { continue }
            let anchors = anchorList(
                model: model, scene: scene, parent: parent, excluded: excluded)
            guard anchors.count > 1 else { continue }
            let stack = siblingStacking(of: parent, in: scene, model: model)
            for column in splitBySide(anchors: anchors, parentFrame: parentFrame, stack: stack) {
                for position in column.indices.dropLast() {
                    let before = column[position]
                    let after = column[position + 1]
                    guard let zone = gapZone(parentFrame: parentFrame, before: before, after: after, stack: stack),
                        zone.contains(point)
                    else { continue }
                    let boundary =
                        stack == .vertical
                        ? (before.frame.maxY + after.frame.minY) / 2
                        : (before.frame.maxX + after.frame.minX) / 2
                    guard
                        let line = insertionLine(
                            parentFrame: parentFrame, anchors: column, stack: stack, boundary: boundary)
                    else { continue }
                    let candidate = GapCandidate(
                        parent: parent, index: after.index, line: line,
                        distance: distance(from: point, to: line))
                    if let current = best {
                        let currentKey = (current.distance, current.parent, current.index)
                        let candidateKey = (candidate.distance, candidate.parent, candidate.index)
                        guard candidateKey < currentKey else { continue }
                    }
                    best = candidate
                }
            }
        }
        return best
    }

    /// The hover-accepting rect between stacked siblings `a` (before) and
    /// `after`, spanning the branch corridor from the parent's edge to just
    /// past the children's outer edge.
    static func gapZone(
        parentFrame: CGRect, before: Anchor, after: Anchor, stack: SiblingStack
    ) -> CGRect? {
        switch stack {
        case .vertical:
            let childrenRight = before.frame.midX >= parentFrame.midX
            let xMin =
                childrenRight
                ? parentFrame.maxX
                : min(before.frame.minX, after.frame.minX) - corridorPad
            let xMax =
                childrenRight
                ? max(before.frame.maxX, after.frame.maxX) + corridorPad
                : parentFrame.minX
            return validRect(xMin: xMin, yMin: before.frame.maxY, xMax: xMax, yMax: after.frame.minY)
        case .horizontal:
            let childrenBelow = before.frame.midY >= parentFrame.midY
            let yMin =
                childrenBelow
                ? parentFrame.maxY
                : min(before.frame.minY, after.frame.minY) - corridorPad
            let yMax =
                childrenBelow
                ? max(before.frame.maxY, after.frame.maxY) + corridorPad
                : parentFrame.minY
            return validRect(xMin: before.frame.maxX, yMin: yMin, xMax: after.frame.minX, yMax: yMax)
        case .radial:
            // Radial siblings are ordered by angle, not by a corridor
            // between two frames; the angle-based slot in `slotIndex`
            // handles a hover anywhere around the parent instead.
            return nil
        }
    }

    /// The insertion-line segment at stacking coordinate `boundary`,
    /// spanning the corridor from the parent's edge to the children
    /// column's inner edge.
    static func insertionLine(
        parentFrame: CGRect, anchors: [Anchor], stack: SiblingStack, boundary: CGFloat
    ) -> DropLine? {
        guard let first = anchors.first, let last = anchors.last else { return nil }
        switch stack {
        case .vertical:
            let childrenRight = first.frame.midX >= parentFrame.midX
            let parentEdge = childrenRight ? parentFrame.maxX : parentFrame.minX
            let innerEdge =
                childrenRight
                ? min(first.frame.minX, last.frame.minX)
                : max(first.frame.maxX, last.frame.maxX)
            guard parentEdge != innerEdge else { return nil }
            return DropLine(
                start: CGPoint(x: parentEdge, y: boundary),
                end: CGPoint(x: innerEdge, y: boundary))
        case .horizontal:
            let childrenBelow = first.frame.midY >= parentFrame.midY
            let parentEdge = childrenBelow ? parentFrame.maxY : parentFrame.minY
            let innerEdge =
                childrenBelow
                ? min(first.frame.minY, last.frame.minY)
                : max(first.frame.maxY, last.frame.maxY)
            guard parentEdge != innerEdge else { return nil }
            return DropLine(
                start: CGPoint(x: boundary, y: parentEdge),
                end: CGPoint(x: boundary, y: innerEdge))
        case .radial:
            return nil
        }
    }

    /// The angular insertion guide for a radial parent: a short ray from
    /// the parent's edge through the bisector of the gap the slot lands
    /// in, reaching the siblings' average distance. `index` is a child's
    /// pre-drop index; anything at or past the end uses the wrap gap
    /// between the last and first anchor.
    static func radialSlotLine(
        parentFrame: CGRect, anchors: [Anchor], index: Int, childCount: Int
    ) -> DropLine? {
        guard anchors.count > 1 else { return nil }
        let center = CGPoint(x: parentFrame.midX, y: parentFrame.midY)
        let angles = anchors.map {
            radialAngle(of: CGPoint(x: $0.frame.midX, y: $0.frame.midY), around: center)
        }
        let later =
            index < childCount
            ? (anchors.firstIndex { $0.index == index } ?? 0)
            : 0
        let earlier = (later - 1 + anchors.count) % anchors.count
        let boundary =
            angles[earlier]
            + clockwiseAngle(from: angles[earlier], to: angles[later]) / 2
        let direction = CGPoint(x: cos(boundary), y: sin(boundary))
        let distance =
            angles.isEmpty
            ? 0
            : anchors.reduce(CGFloat(0)) {
                $0 + hypot($1.frame.midX - center.x, $1.frame.midY - center.y)
            } / CGFloat(anchors.count)
        let start = CGPoint(
            x: center.x + direction.x * parentFrame.width / 2,
            y: center.y + direction.y * parentFrame.height / 2)
        let end = CGPoint(
            x: center.x + direction.x * distance,
            y: center.y + direction.y * distance)
        return DropLine(start: start, end: end)
    }

    /// The bearing of `point` around `center`, in `[0, 2π)`.
    static func radialAngle(of point: CGPoint, around center: CGPoint) -> CGFloat {
        let angle = atan2(point.y - center.y, point.x - center.x)
        return angle < 0 ? angle + 2 * .pi : angle
    }

    /// The clockwise sweep from `start` to `end`, in `[0, 2π)`.
    static func clockwiseAngle(from start: CGFloat, to end: CGFloat) -> CGFloat {
        let delta = end - start
        return delta < 0 ? delta + 2 * .pi : delta
    }
}
