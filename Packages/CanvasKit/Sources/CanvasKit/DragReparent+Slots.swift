import CoreGraphics
import MapCore

/// Drop-slot resolution for the hover paths (F-EDT-5): the stacking axis
/// children follow, the slot a cursor picks among them, and the
/// insertion line drawn for it. Split from `DragReparent.swift` to keep
/// each type body reviewable.
extension DropTargetResolver {
    // MARK: hover slots

    /// The axis siblings stack along, derived from where the children
    /// actually sit — not from the branch axis, which describes the
    /// connector near its endpoints and lies for radial/timeline/fishbone
    /// (their level-1 children run along x while their branches leave
    /// horizontally). Radial fans around the parent, so it gets its own
    /// angle-ordered case. Otherwise the children's frame centres decide:
    /// a column (tree/list rows, mind-map branches) is vertical, a row
    /// (org rows, timeline/fishbone level-1) horizontal. A parent with no
    /// visible branch or fewer than two children falls back to its
    /// branch axis, then the mind-map default.
    public static func siblingStacking(
        of parent: String, in scene: CanvasScene, model: MapModel
    ) -> SiblingStack {
        let structure = StructureContext.structure(of: parent, in: model)
        if structure == .radial {
            return .radial
        }
        let frames = (model.nodes[parent]?.children ?? []).compactMap {
            scene.nodes[$0]?.frame
        }
        if frames.count > 1 {
            let ys = frames.map(\.midY)
            let xs = frames.map(\.midX)
            if strictlyIncreasing(ys) {
                return .vertical
            }
            if strictlyIncreasing(xs) {
                return .horizontal
            }
        }
        for branch in scene.branches where branch.parentID == parent {
            return branch.axis == .horizontal ? .vertical : .horizontal
        }
        return .vertical
    }

    private static func strictlyIncreasing(_ values: [CGFloat]) -> Bool {
        zip(values, values.dropFirst()).allSatisfy { $0 < $1 }
    }

    /// The slot `point` picks among `parent`'s children: the pre-drop
    /// index of the first child the cursor precedes along the stacking
    /// axis, appending when it follows them all. Anchors skip invisible
    /// and dragged children; a balanced root anchors on the cursor's side.
    static func slotIndex(
        model: MapModel,
        scene: CanvasScene,
        parent: String,
        point: CGPoint,
        excluded: Set<String>
    ) -> Int {
        let children = model.nodes[parent]?.children ?? []
        let anchors = anchorList(model: model, scene: scene, parent: parent, excluded: excluded)
        guard !anchors.isEmpty else { return children.count }
        let stack = siblingStacking(of: parent, in: scene, model: model)
        if case .radial = stack {
            guard let parentFrame = scene.nodes[parent]?.frame else { return children.count }
            return radialSlotIndex(
                anchors: anchors,
                center: CGPoint(x: parentFrame.midX, y: parentFrame.midY),
                point: point)
        }
        let candidates = sideAnchors(
            anchors: anchors, parentFrame: scene.nodes[parent]?.frame, point: point, stack: stack)
        let anchorCoordinate: (Anchor) -> CGFloat =
            stack == .vertical ? { $0.frame.midY } : { $0.frame.midX }
        let cursor = stack == .vertical ? point.y : point.x
        for anchor in candidates where cursor < anchorCoordinate(anchor) {
            return anchor.index
        }
        return children.count
    }

    /// The insertion slot among radial siblings: the clockwise angular
    /// gap around the parent that contains the cursor, named by the
    /// anchor the slot lands before. Model order is clockwise order in
    /// `RadialLayout`, so adjacent anchors in that order bound every gap,
    /// with the last→first pair closing the circle.
    static func radialSlotIndex(anchors: [Anchor], center: CGPoint, point: CGPoint) -> Int {
        guard anchors.count > 1 else { return anchors.first?.index ?? 0 }
        let angles = anchors.map {
            radialAngle(of: CGPoint(x: $0.frame.midX, y: $0.frame.midY), around: center)
        }
        let cursor = radialAngle(of: point, around: center)
        for index in angles.indices {
            let next = angles[(index + 1) % angles.count]
            let span = clockwiseAngle(from: angles[index], to: next)
            let travelled = clockwiseAngle(from: angles[index], to: cursor)
            if travelled < span {
                return anchors[(index + 1) % anchors.count].index
            }
        }
        return anchors.first?.index ?? 0
    }

    /// The insertion line to draw for landing at `index` under `parent`
    /// (the `.reparent` placeholder; `.insertBetween` carries its own).
    /// Nil when there is no corridor to draw in (childless/folded parent).
    public static func slotLine(
        model: MapModel,
        scene: CanvasScene,
        parent: String,
        index: Int,
        dragged: Set<String>
    ) -> DropLine? {
        let children = model.nodes[parent]?.children ?? []
        let anchors = anchorList(model: model, scene: scene, parent: parent, excluded: dragged)
        guard let parentFrame = scene.nodes[parent]?.frame, let last = anchors.last else {
            return nil
        }
        let stack = siblingStacking(of: parent, in: scene, model: model)
        if case .radial = stack {
            return radialSlotLine(
                parentFrame: parentFrame, anchors: anchors, index: index,
                childCount: children.count)
        }
        let boundary: CGFloat
        if index < children.count, let later = anchors.first(where: { $0.index == index }) {
            if let previous = anchors.last(where: { $0.index < index }) {
                boundary =
                    stack == .vertical
                    ? (previous.frame.maxY + later.frame.minY) / 2
                    : (previous.frame.maxX + later.frame.minX) / 2
            } else {
                boundary =
                    stack == .vertical
                    ? later.frame.minY - halfSiblingGap
                    : later.frame.minX - halfSiblingGap
            }
        } else {
            boundary =
                stack == .vertical
                ? last.frame.maxY + halfSiblingGap
                : last.frame.maxX + halfSiblingGap
        }
        return insertionLine(parentFrame: parentFrame, anchors: anchors, stack: stack, boundary: boundary)
    }
}
