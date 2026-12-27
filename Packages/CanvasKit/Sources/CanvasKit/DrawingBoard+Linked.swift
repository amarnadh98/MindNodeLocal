import AppKit
import MapCore

/// Building and walking a diagram from the keyboard (F-DRW-17): the same
/// linked shape a connector dot adds, and stepping from shape to shape.
extension DrawingBoard {
    public enum Side: Int, CaseIterable, Sendable {
        case right, below, left, above

        var vector: CGPoint {
            switch self {
            case .right: CGPoint(x: 1, y: 0)
            case .below: CGPoint(x: 0, y: 1)
            case .left: CGPoint(x: -1, y: 0)
            case .above: CGPoint(x: 0, y: -1)
            }
        }

        init?(keyCode: UInt16) {
            switch keyCode {
            case 123: self = .left
            case 124: self = .right
            case 125: self = .below
            case 126: self = .above
            default: return nil
            }
        }
    }

    /// The one shape a linked one can grow from.
    var linkSource: DrawElement? {
        guard selection.count == 1, let only = selected.first, only.kind.isShape else { return nil }
        return only
    }

    public var canAddLinked: Bool { linkSource != nil }

    public func addLinked(_ side: Side) {
        guard let from = linkSource else { return }
        addLinkedShape(from: from, side: side.vector, arrow: linkArrow(from: from))
    }

    func linkArrow(from: DrawElement) -> DrawElement {
        var arrow = DrawElement(kind: .arrow, style: style)
        arrow.style.endHead = .arrow
        arrow.style.fill = nil
        arrow.start = DrawBinding(target: from.id)
        return arrow
    }

    /// Selects the nearest shape or text on that side; straight ahead
    /// counts for more than close by but off to the side.
    func step(to side: Side) {
        guard selection.count == 1, let from = selected.first else { return }
        let vector = side.vector
        let start = CGPoint(x: from.bounds.midX, y: from.bounds.midY)
        var best: (id: String, frame: CGRect, cost: CGFloat)?
        for element in elements where element.id != from.id && element.kind.holdsText && !element.isLocked {
            let away = CGPoint(x: element.bounds.midX - start.x, y: element.bounds.midY - start.y)
            let ahead = away.x * vector.x + away.y * vector.y
            let aside = abs(away.x * vector.y) + abs(away.y * vector.x)
            guard ahead > 1, aside <= ahead * 2 else { continue }
            let cost = ahead + aside * 2
            if cost < best?.cost ?? .infinity { best = (element.id, element.bounds, cost) }
        }
        guard let best else { return }
        select([best.id])
        canvas?.reveal(best.frame)
    }
}
