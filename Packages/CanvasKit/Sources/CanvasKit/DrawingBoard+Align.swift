import AppKit
import MapCore
import MapRender

/// Aligning and distributing a selection.
extension DrawingBoard {
    public enum Alignment: Int, CaseIterable, Sendable {
        case left, centerX, right, top, centerY, bottom, spreadX, spreadY
    }

    /// Lines the selected elements up, or spaces them evenly.
    public func align(_ how: Alignment) {
        let items = selected.filter { !$0.kind.isLinear }
        guard items.count > 1 else { return }
        let box = items.reduce(CGRect.null) { $0.union($1.bounds) }
        var shifts: [String: CGPoint] = [:]
        switch how {
        case .spreadX, .spreadY:
            let horizontal = how == .spreadX
            let sorted = items.sorted { horizontal ? $0.bounds.midX < $1.bounds.midX : $0.bounds.midY < $1.bounds.midY }
            let used = sorted.reduce(0) { $0 + (horizontal ? $1.bounds.width : $1.bounds.height) }
            let gap = ((horizontal ? box.width : box.height) - used) / CGFloat(sorted.count - 1)
            var cursor = horizontal ? box.minX : box.minY
            for item in sorted {
                shifts[item.id] =
                    horizontal
                    ? CGPoint(x: cursor - item.bounds.minX, y: 0) : CGPoint(x: 0, y: cursor - item.bounds.minY)
                cursor += (horizontal ? item.bounds.width : item.bounds.height) + gap
            }
        default:
            for item in items {
                let frame = item.bounds
                shifts[item.id] =
                    switch how {
                    case .left: CGPoint(x: box.minX - frame.minX, y: 0)
                    case .centerX: CGPoint(x: box.midX - frame.midX, y: 0)
                    case .right: CGPoint(x: box.maxX - frame.maxX, y: 0)
                    case .top: CGPoint(x: 0, y: box.minY - frame.minY)
                    case .centerY: CGPoint(x: 0, y: box.midY - frame.midY)
                    default: CGPoint(x: 0, y: box.maxY - frame.maxY)
                    }
            }
        }
        // What a frame holds goes with it, unless it is lined up itself.
        for frame in items where frame.kind == .frame {
            for id in elements.includingFrameContents([frame.id]) where shifts[id] == nil {
                shifts[id] = shifts[frame.id]
            }
        }
        let new = elements.map { element in
            guard let shift = shifts[element.id] else { return element }
            var copy = element
            copy.translate(x: shift.x, y: shift.y)
            return copy
        }
        commit(new, name: "Align Drawings")
    }
}
