import CoreGraphics
import MapCore
import MapRender

/// A grab point on the drawing selection.
enum DrawHandle: Equatable {
    /// A corner or edge of the bounding box: -1/0/1 on each axis.
    case box(x: Int, y: Int)
    /// An existing point of a line or arrow.
    case point(Int)
    /// The middle of a segment: dragging it adds a bend.
    case bend(after: Int)
    /// Turns the selection around its middle.
    case turn
}

/// The pure half of drawing interaction: hit tests, handles, resizing and
/// alignment snapping. No views, no state.
enum DrawingGeometry {
    // MARK: hits

    /// The topmost element under `point`. `front` limits the search to
    /// what draws above the mind map, `!front` to what draws behind it.
    static func hit(
        _ point: CGPoint, in drawings: [PlacedDrawing], front: Bool, slop: CGFloat,
        nodeFrames: [CGRect]
    ) -> PlacedDrawing? {
        drawings.last { drawing in
            drawing.element.liesBehindMap != front && !drawing.element.isLocked
                && touches(drawing, point, slop: slop, in: drawings, nodeFrames: nodeFrames)
        }
    }

    static func touches(
        _ drawing: PlacedDrawing, _ point: CGPoint, slop: CGFloat, in drawings: [PlacedDrawing],
        nodeFrames: [CGRect]
    ) -> Bool {
        let element = drawing.element
        guard drawing.paintBounds.insetBy(dx: -slop, dy: -slop).contains(point) else { return false }
        // From here on the element is upright.
        let point = drawing.turn.isIdentity ? point : point.applying(drawing.turn.inverted())
        switch element.kind {
        case .text:
            return true
        case .pen:
            return near(polyline(element.cgPoints), point, slop + CGFloat(element.style.strokeWidth))
        case .line, .arrow:
            guard let route = drawing.route else { return false }
            if drawing.labelBox?.contains(point) == true || element.isFilledLoop && route.contains(point) {
                return true
            }
            return near(route, point, slop + CGFloat(element.style.strokeWidth) / 2)
        default:
            let outline = SketchShape.outline(
                element.kind, in: element.frame, rounded: element.style.rounded)
            if near(outline, point, slop) { return true }
            guard outline.contains(point) else { return false }
            if element.kind == .frame {
                // Only its edge and title: the inside belongs to its contents.
                guard element.text?.isEmpty == false else { return false }
                return SketchText.box(for: element).contains(point)
            }
            if element.style.fill != nil || element.kind == .note || element.kind == .image { return true }
            if let text = element.text, !text.isEmpty, SketchText.box(for: element).contains(point) {
                return true
            }
            // An empty frame drawn around other things grabs by its edge,
            // so clicks and marquees reach what is inside.
            let frame = element.frame
            return !nodeFrames.contains { frame.contains($0) }
                && !drawings.contains { $0.element.id != element.id && frame.contains($0.frame) }
        }
    }

    private static func near(_ path: CGPath, _ point: CGPoint, _ distance: CGFloat) -> Bool {
        path.copy(strokingWithWidth: distance * 2, lineCap: .round, lineJoin: .round, miterLimit: 2)
            .contains(point)
    }

    private static func polyline(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        return path
    }

    // MARK: handles

    static func handles(for selected: [PlacedDrawing]) -> [(handle: DrawHandle, at: CGPoint)] {
        if selected.count == 1, let only = selected.first, only.element.kind.isLinear {
            let points = only.element.cgPoints
            var result = points.enumerated().map { (DrawHandle.point($0.offset), $0.element) }
            // A routed connector has no segments of its own to bend.
            guard points.count > 1, only.element.style.route == .straight || points.count > 2 else {
                return result
            }
            for index in 0..<(points.count - 1) {
                let (from, to) = (points[index], points[index + 1])
                guard hypot(from.x - to.x, from.y - to.y) > 50 else { continue }
                // Halfway, or a quarter in where the label is in the way.
                let spots = [0.5, 0.25, 0.75].map { (part: CGFloat) in
                    CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
                }
                let label = only.labelBox?.insetBy(dx: -8, dy: -8)
                if let spot = spots.first(where: { label?.contains($0) != true }) {
                    result.append((.bend(after: index), spot))
                }
            }
            return result
        }
        guard let (box, turn) = frame(of: selected) else { return [] }
        let sides = selected.count == 1 && selected[0].element.kind.isShape
        var result: [(DrawHandle, CGPoint)] = []
        for y in -1...1 {
            for x in -1...1 where (x, y) != (0, 0) && (sides || (x != 0 && y != 0)) {
                result.append((.box(x: x, y: y), anchor(x, y, in: box).applying(turn)))
            }
        }
        if !selected.contains(where: { $0.element.kind == .frame }) {
            result.append((.turn, anchor(1, -1, in: box).applying(turn)))
        }
        return result
    }

    static func anchor(_ x: Int, _ y: Int, in box: CGRect) -> CGPoint {
        CGPoint(
            x: box.midX + box.width / 2 * CGFloat(x), y: box.midY + box.height / 2 * CGFloat(y))
    }

    /// The box the handles sit on: one element's own, turned with it, or
    /// the upright one around several.
    static func frame(of selected: [PlacedDrawing]) -> (box: CGRect, turn: CGAffineTransform)? {
        if selected.count == 1, let only = selected.first { return (only.element.frame, only.turn) }
        return bounds(of: selected).map { ($0, .identity) }
    }

    /// The angle to add when the pointer goes from `start` to `point`
    /// around `center`, for something now at `angle`. ⇧ steps by 15°;
    /// otherwise upright and sideways hold on a little.
    static func turned(
        from start: CGPoint, to point: CGPoint, around center: CGPoint, angle: CGFloat, steps: Bool, free: Bool
    ) -> CGFloat {
        let swept =
            atan2(point.y - center.y, point.x - center.x) - atan2(start.y - center.y, start.x - center.x)
        let wanted = angle + swept
        if steps {
            let step = CGFloat.pi / 12
            return (wanted / step).rounded() * step - angle
        }
        let square = (wanted / (.pi / 2)).rounded() * (.pi / 2)
        return !free && abs(wanted - square) < 0.05 ? square - angle : swept
    }

    static func bounds(of drawings: [PlacedDrawing]) -> CGRect? {
        let box = drawings.reduce(CGRect.null) { $0.union($1.frame) }
        return box.isNull ? nil : box
    }

    /// `box` after dragging its (x, y) handle to `point`. Sides never
    /// cross: the box stops at `minimum`.
    static func resized(
        _ box: CGRect, x: Int, y: Int, to point: CGPoint, proportional: Bool, centered: Bool,
        minimum: CGFloat = 8
    ) -> CGRect {
        var width = box.width
        var height = box.height
        let reach: CGFloat = centered ? 2 : 1
        let fixed = anchor(centered ? 0 : -x, centered ? 0 : -y, in: box)
        if x != 0 { width = max((point.x - fixed.x) * CGFloat(x) * reach, minimum) }
        if y != 0 { height = max((point.y - fixed.y) * CGFloat(y) * reach, minimum) }
        if proportional, box.width > 0, box.height > 0 {
            let scale: CGFloat =
                if x == 0 { height / box.height } else if y == 0 { width / box.width } else {
                    max(width / box.width, height / box.height)
                }
            width = box.width * scale
            height = box.height * scale
        }
        let originX = centered || x == 0 ? box.midX - width / 2 : (x > 0 ? box.minX : box.maxX - width)
        let originY = centered || y == 0 ? box.midY - height / 2 : (y > 0 ? box.minY : box.maxY - height)
        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    /// The rect a create-drag spans: ⇧ squares it, ⌥ grows from the center.
    static func created(from start: CGPoint, to end: CGPoint, square: Bool, centered: Bool) -> CGRect {
        var dx = end.x - start.x
        var dy = end.y - start.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        }
        if centered {
            return CGRect(
                x: start.x - abs(dx), y: start.y - abs(dy), width: abs(dx) * 2, height: abs(dy) * 2)
        }
        return CGRect(
            x: min(start.x, start.x + dx), y: min(start.y, start.y + dy), width: abs(dx),
            height: abs(dy))
    }

    /// ⇧ while drawing a line: the nearest 15° direction.
    static func constrained(_ point: CGPoint, from origin: CGPoint) -> CGPoint {
        let length = hypot(point.x - origin.x, point.y - origin.y)
        let step = CGFloat.pi / 12
        let angle = (atan2(point.y - origin.y, point.x - origin.x) / step).rounded() * step
        return CGPoint(x: origin.x + cos(angle) * length, y: origin.y + sin(angle) * length)
    }

    // MARK: snapping

    struct Guide: Equatable {
        let from: CGPoint
        let to: CGPoint
    }

    /// The small nudge that lines `box` up with an edge or center of one
    /// of `others`, plus the guide lines that explain it.
    static func snap(
        _ box: CGRect, to others: [CGRect], within distance: CGFloat
    ) -> (offset: CGPoint, guides: [Guide]) {
        func best(_ mine: [CGFloat], _ theirs: (CGRect) -> [CGFloat]) -> CGFloat? {
            var result: CGFloat?
            for other in others {
                for shift in mine.flatMap({ line in theirs(other).map { $0 - line } })
                where abs(shift) <= distance && abs(shift) < abs(result ?? .infinity) {
                    result = shift
                }
            }
            return result
        }
        let xs: (CGRect) -> [CGFloat] = { [$0.minX, $0.midX, $0.maxX] }
        let ys: (CGRect) -> [CGFloat] = { [$0.minY, $0.midY, $0.maxY] }
        let dx = best(xs(box), xs)
        let dy = best(ys(box), ys)
        let moved = box.offsetBy(dx: dx ?? 0, dy: dy ?? 0)
        var guides: [Guide] = []
        for other in others {
            let span = moved.union(other)
            if dx != nil {
                for x in xs(moved) where xs(other).contains(where: { abs($0 - x) < 0.01 }) {
                    guides.append(
                        Guide(from: CGPoint(x: x, y: span.minY), to: CGPoint(x: x, y: span.maxY)))
                }
            }
            if dy != nil {
                for y in ys(moved) where ys(other).contains(where: { abs($0 - y) < 0.01 }) {
                    guides.append(
                        Guide(from: CGPoint(x: span.minX, y: y), to: CGPoint(x: span.maxX, y: y)))
                }
            }
        }
        return (CGPoint(x: dx ?? 0, y: dy ?? 0), guides)
    }
}
