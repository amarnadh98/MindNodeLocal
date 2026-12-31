import CoreGraphics
import MapCore

/// A drawing element placed on the canvas: bound arrow ends resolved
/// against the current shape and mind-map node frames.
public struct PlacedDrawing: Equatable {
    /// The element; for bound lines `points` are the resolved ones.
    public let element: DrawElement
    /// The clean centre line of a line or arrow.
    public let route: CGPath?
    /// Where words outside the element's own frame go: a picture's caption
    /// below it, a line's label centred halfway along the route, which
    /// leaves a gap for it. Nil without them.
    public let labelBox: CGRect?

    /// The decoded picture of an image; nil while it is being read.
    public let picture: CGImage?

    init(element: DrawElement, route: CGPath?, picture: CGImage? = nil) {
        self.element = element
        self.route = route
        self.picture = picture
        if element.kind == .image, let text = element.text, !text.isEmpty {
            labelBox = SketchText.box(for: element)
            return
        }
        labelBox = route.flatMap { route in
            guard let text = element.text, !text.isEmpty else { return nil }
            return SketchText.labelBox(text, style: element.style, around: Self.middle(of: route))
        }
    }

    public static func == (one: PlacedDrawing, other: PlacedDrawing) -> Bool {
        one.element == other.element && one.route == other.route && one.labelBox == other.labelBox
            && one.picture === other.picture
    }

    /// The point halfway along a line, where its label goes.
    public var labelCenter: CGPoint { route.map(Self.middle) ?? CGPoint(x: frame.midX, y: frame.midY) }

    private static func middle(of route: CGPath) -> CGPoint {
        let points = SketchPen.flatten(route).first ?? []
        guard var last = points.first else { return .zero }
        let lengths = zip(points, points.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        var left = lengths.reduce(0, +) / 2
        for (point, length) in zip(points.dropFirst(), lengths) {
            if length >= left, length > 0 {
                let part = left / length
                return CGPoint(x: last.x + (point.x - last.x) * part, y: last.y + (point.y - last.y) * part)
            }
            left -= length
            last = point
        }
        return last
    }

    public var frame: CGRect {
        guard let route else { return element.bounds }
        return route.boundingBoxOfPath
    }

    /// Turns the element's upright box into its place on the canvas.
    public var turn: CGAffineTransform { element.turn }

    /// `labelBox` as it lies on the canvas.
    public var labelBounds: CGRect? { labelBox?.applying(turn) }

    /// Everything the element can paint, wobble and heads included.
    public var paintBounds: CGRect {
        let slack = CGFloat(element.style.strokeWidth) * 2 + (element.kind.isLinear ? 16 : 6)
        let ink = frame.insetBy(dx: -slack, dy: -slack)
        return labelBounds.map { ink.union($0.insetBy(dx: -8, dy: -8)) } ?? ink
    }
}

extension DrawElement {
    public var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    public var turn: CGAffineTransform {
        guard let angle, angle != 0 else { return .identity }
        return CGAffineTransform(translationX: frame.midX, y: frame.midY).rotated(by: angle)
            .translatedBy(x: -frame.midX, y: -frame.midY)
    }

    public var cgPoints: [CGPoint] { (points ?? []).map { CGPoint(x: $0.x, y: $0.y) } }
}

/// Resolves elements into `PlacedDrawing`s (ADR-0049): arrows follow what
/// they are attached to, so moving a box — or relayouting the mind map —
/// re-routes them with no model change.
public enum DrawingPlacement {
    /// The air between an arrow tip and the outline it points at.
    public static let gap: CGFloat = 6

    /// Something an arrow can attach to.
    struct Target {
        /// The upright box bindings are measured in, and how it is turned.
        let frame: CGRect
        var turn = CGAffineTransform.identity
        let outline: CGPath
        var bounds: CGRect { frame.applying(turn) }
    }

    public static func place(
        _ elements: [DrawElement], pictures: (String) -> CGImage? = { _ in nil },
        nodeFrames: (String) -> CGRect?
    ) -> [PlacedDrawing] {
        guard elements.contains(where: { $0.start != nil || $0.end != nil }) else {
            return elements.map { place($0, start: nil, end: nil, pictures: pictures) }
        }
        let shapes = Dictionary(elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func target(_ binding: DrawBinding?) -> Target? {
            guard let binding else { return nil }
            if let shape = shapes[binding.target], shape.kind.holdsText {
                var turn = shape.turn
                let outline = SketchShape.outline(
                    shape.kind == .person ? .rectangle : shape.kind, in: shape.frame,
                    rounded: shape.style.rounded)
                return Target(
                    frame: shape.frame, turn: turn,
                    outline: turn.isIdentity ? outline : outline.copy(using: &turn) ?? outline)
            }
            return nodeFrames(binding.target).map {
                Target(frame: $0, outline: SketchShape.outline(.rectangle, in: $0, rounded: true))
            }
        }
        return elements.map { place($0, start: target($0.start), end: target($0.end), pictures: pictures) }
    }

    /// What was placed last, so that a change to one drawing in a big
    /// diagram works out only that one and the lines attached to it.
    public struct Memory {
        fileprivate struct Entry {
            var element: DrawElement
            var ends: [End]
            var picture: CGImage?
            var placed: PlacedDrawing
        }
        /// Everything about a line's target that its route depends on.
        fileprivate enum End: Equatable {
            case none
            case shape(DrawElement)
            case node(CGRect)
        }
        fileprivate var entries: [String: Entry] = [:]
        public init() {}
    }

    public static func place(
        _ elements: [DrawElement], remembering memory: inout Memory, pictures: (String) -> CGImage?,
        nodeFrames: (String) -> CGRect?
    ) -> [PlacedDrawing] {
        let hasLines = elements.contains { $0.start != nil || $0.end != nil }
        let shapes =
            hasLines ? Dictionary(elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        func end(_ binding: DrawBinding?) -> Memory.End {
            guard let binding else { return .none }
            if let shape = shapes[binding.target], shape.kind.holdsText { return .shape(shape) }
            return nodeFrames(binding.target).map { .node($0) } ?? .none
        }
        var entries: [String: Memory.Entry] = [:]
        entries.reserveCapacity(elements.count)
        let result = elements.map { element in
            let ends = element.start == nil && element.end == nil ? [] : [end(element.start), end(element.end)]
            let picture = element.kind == .image ? element.asset.flatMap(pictures) : nil
            if let known = memory.entries[element.id], known.element == element, known.ends == ends,
                known.picture === picture
            {
                entries[element.id] = known
                return known.placed
            }
            var neighbours: [DrawElement] = [element]
            for case .shape(let shape) in ends where shape.id != element.id { neighbours.append(shape) }
            let placed = place(neighbours, pictures: pictures, nodeFrames: nodeFrames)[0]
            entries[element.id] = Memory.Entry(element: element, ends: ends, picture: picture, placed: placed)
            return placed
        }
        memory.entries = entries
        return result
    }

    private static func place(
        _ element: DrawElement, start: Target?, end: Target?, pictures: (String) -> CGImage?
    ) -> PlacedDrawing {
        guard element.kind.isLinear else {
            return PlacedDrawing(
                element: element, route: nil,
                picture: element.kind == .image ? element.asset.flatMap(pictures) : nil)
        }
        var points = element.cgPoints
        guard points.count > 1 else { return PlacedDrawing(element: element, route: CGMutablePath()) }
        let last = points.count - 1
        func aim(_ target: Target?, _ binding: DrawBinding?, _ fallback: CGPoint) -> CGPoint {
            guard let target, let binding else { return fallback }
            return CGPoint(
                x: target.frame.minX + target.frame.width * binding.fx,
                y: target.frame.minY + target.frame.height * binding.fy
            ).applying(target.turn)
        }
        let startAim = aim(start, element.start, points[0])
        let endAim = aim(end, element.end, points[last])

        if element.style.route != .straight, points.count == 2 {
            // Connectors leave and arrive square to a side.
            let from = start?.bounds ?? CGRect(origin: startAim, size: .zero)
            let to = end?.bounds ?? CGRect(origin: endAim, size: .zero)
            let gapX = max(to.minX - from.maxX, from.minX - to.maxX)
            let gapY = max(to.minY - from.maxY, from.minY - to.maxY)
            let horizontal = gapX >= gapY
            points[0] = side(from, bound: start != nil, aim: startAim, toward: to, horizontal: horizontal)
            points[1] = side(to, bound: end != nil, aim: endAim, toward: from, horizontal: horizontal)
            var placed = element
            placed.setPoints(points.map { ModelOffset(x: $0.x, y: $0.y) })
            return PlacedDrawing(
                element: placed,
                route: connector(
                    points[0], points[1], horizontal: horizontal,
                    curved: element.style.route == .curved))
        }

        points[0] = clip(start, aim: startAim, from: last == 1 ? endAim : points[1])
        points[last] = clip(end, aim: endAim, from: last == 1 ? startAim : points[last - 1])
        var placed = element
        placed.setPoints(points.map { ModelOffset(x: $0.x, y: $0.y) })
        let path = CGMutablePath()
        if element.style.route == .curved {
            addCatmullRom(points, to: path)
        } else {
            path.addLines(between: points)
        }
        return PlacedDrawing(element: placed, route: path)
    }

    private static func side(
        _ frame: CGRect, bound: Bool, aim: CGPoint, toward other: CGRect, horizontal: Bool
    ) -> CGPoint {
        guard bound else { return aim }
        if horizontal {
            let right = other.midX >= frame.midX
            return CGPoint(x: right ? frame.maxX + gap : frame.minX - gap, y: aim.y)
        }
        let below = other.midY >= frame.midY
        return CGPoint(x: aim.x, y: below ? frame.maxY + gap : frame.minY - gap)
    }

    /// The visible end: where the line first meets the target's outline,
    /// minus the gap. Coming from inside the target nothing is clipped.
    private static func clip(_ target: Target?, aim: CGPoint, from: CGPoint) -> CGPoint {
        guard let target, !target.outline.contains(from) else { return aim }
        var best: CGFloat?
        for polygon in SketchPen.flatten(target.outline) {
            for index in polygon.indices {
                let hit = crossing(from, aim, polygon[index], polygon[(index + 1) % polygon.count])
                if let hit, hit < best ?? .infinity { best = hit }
            }
        }
        let length = hypot(aim.x - from.x, aim.y - from.y)
        guard let best, length > 0 else { return aim }
        let part = max(best - gap / length, 0)
        return CGPoint(x: from.x + (aim.x - from.x) * part, y: from.y + (aim.y - from.y) * part)
    }

    /// How far along `from→to` it crosses `edgeStart→edgeEnd` (0…1), if it does.
    private static func crossing(_ from: CGPoint, _ to: CGPoint, _ edgeStart: CGPoint, _ edgeEnd: CGPoint) -> CGFloat? {
        let ray = CGPoint(x: to.x - from.x, y: to.y - from.y)
        let edge = CGPoint(x: edgeEnd.x - edgeStart.x, y: edgeEnd.y - edgeStart.y)
        let cross = ray.x * edge.y - ray.y * edge.x
        guard abs(cross) > 1e-9 else { return nil }
        let along = ((edgeStart.x - from.x) * edge.y - (edgeStart.y - from.y) * edge.x) / cross
        let across = ((edgeStart.x - from.x) * ray.y - (edgeStart.y - from.y) * ray.x) / cross
        return (0...1).contains(along) && (0...1).contains(across) ? along : nil
    }

    private static func connector(
        _ from: CGPoint, _ to: CGPoint, horizontal: Bool, curved: Bool
    ) -> CGPath {
        let path = CGMutablePath()
        let middle = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        let first = horizontal ? CGPoint(x: middle.x, y: from.y) : CGPoint(x: from.x, y: middle.y)
        let second = horizontal ? CGPoint(x: middle.x, y: to.y) : CGPoint(x: to.x, y: middle.y)
        path.move(to: from)
        if curved {
            path.addCurve(to: to, control1: first, control2: second)
        } else if hypot(first.x - second.x, first.y - second.y) < 1 {
            path.addLine(to: to)
        } else {
            for (corner, next) in [(first, second), (second, to)] {
                let entry = SketchShape.toward(corner, path.currentPoint, 12)
                path.addLine(to: entry)
                path.addQuadCurve(to: SketchShape.toward(corner, next, 12), control: corner)
            }
            path.addLine(to: to)
        }
        return path
    }

    private static func addCatmullRom(_ points: [CGPoint], to path: CGMutablePath) {
        path.move(to: points[0])
        for index in 0..<(points.count - 1) {
            let before = points[max(index - 1, 0)]
            let from = points[index]
            let to = points[index + 1]
            let after = points[min(index + 2, points.count - 1)]
            path.addCurve(
                to: to,
                control1: CGPoint(x: from.x + (to.x - before.x) / 6, y: from.y + (to.y - before.y) / 6),
                control2: CGPoint(x: to.x - (after.x - from.x) / 6, y: to.y - (after.y - from.y) / 6))
        }
    }
}
