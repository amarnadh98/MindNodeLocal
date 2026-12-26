import CoreGraphics
import Foundation
import MapCore

/// A tiny deterministic generator (SplitMix64): the same element seed
/// always wobbles the same way, on screen, in exports and across launches.
struct SketchRandom {
    private var state: UInt64

    init(seed: Int) { state = UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15 }

    /// Uniform in −1…1.
    mutating func next() -> CGFloat {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        mixed ^= mixed >> 31
        return CGFloat(Double(mixed >> 11) / Double(1 << 53)) * 2 - 1
    }
}

/// The hand: redraws clean paths the way a person would, hatches areas and
/// turns pointer samples into ink.
enum SketchPen {
    /// Two loose passes over `path`; `amount` 0 returns it untouched.
    static func rough(_ path: CGPath, amount: CGFloat, seed: Int, passes: Int = 2) -> CGPath {
        guard amount > 0 else { return path }
        var random = SketchRandom(seed: seed)
        let result = CGMutablePath()
        for _ in 0..<passes {
            var clean = CGPoint.zero  // where the clean path is
            var start = CGPoint.zero
            func wobble(_ point: CGPoint, _ length: CGFloat) -> CGPoint {
                let reach = min(amount * 1.5, length / 12)
                return CGPoint(x: point.x + random.next() * reach, y: point.y + random.next() * reach)
            }
            func line(to end: CGPoint) {
                let dx = end.x - clean.x
                let dy = end.y - clean.y
                let length = hypot(dx, dy)
                guard length > 0.01 else { return }
                // A slight bow, as a wrist swings around its pivot.
                let bow = random.next() * amount * min(length / 90, 2.2)
                let normal = CGPoint(x: -dy / length * bow, y: dx / length * bow)
                func along(_ part: CGFloat) -> CGPoint {
                    CGPoint(
                        x: clean.x + dx * part + normal.x + random.next() * amount * 0.4,
                        y: clean.y + dy * part + normal.y + random.next() * amount * 0.4)
                }
                result.addCurve(to: wobble(end, length), control1: along(0.35), control2: along(0.7))
                clean = end
            }
            path.applyWithBlock { pointer in
                let element = pointer.pointee
                let points = element.points
                switch element.type {
                case .moveToPoint:
                    clean = points[0]
                    start = clean
                    result.move(to: wobble(clean, 24))
                case .addLineToPoint:
                    line(to: points[0])
                case .addQuadCurveToPoint, .addCurveToPoint:
                    let quad = element.type == .addQuadCurveToPoint
                    let end = quad ? points[1] : points[2]
                    let length = max(hypot(end.x - clean.x, end.y - clean.y), 1)
                    let first =
                        quad
                        ? CGPoint(
                            x: clean.x + (points[0].x - clean.x) * 2 / 3,
                            y: clean.y + (points[0].y - clean.y) * 2 / 3) : points[0]
                    let second =
                        quad
                        ? CGPoint(
                            x: end.x + (points[0].x - end.x) * 2 / 3,
                            y: end.y + (points[0].y - end.y) * 2 / 3) : points[1]
                    result.addCurve(
                        to: wobble(end, length), control1: wobble(first, length),
                        control2: wobble(second, length))
                    clean = end
                case .closeSubpath:
                    line(to: start)
                @unknown default:
                    break
                }
            }
        }
        return result
    }

    /// Parallel strokes across the inside of `outline`.
    static func hatch(
        _ outline: CGPath, angle: CGFloat, gap: CGFloat, amount: CGFloat, seed: Int
    ) -> CGPath {
        let polygons = flatten(outline)
        let turn = CGAffineTransform(rotationAngle: -angle)
        let back = turn.inverted()
        let turned = polygons.map { $0.map { $0.applying(turn) } }
        let heights = turned.joined().map(\.y)
        let lines = CGMutablePath()
        guard let low = heights.min(), let high = heights.max(), gap > 0.5 else { return lines }
        var y = low + gap / 2
        while y < high {
            var crossings: [CGFloat] = []
            for polygon in turned where polygon.count > 2 {
                for index in polygon.indices {
                    let from = polygon[index]
                    let to = polygon[(index + 1) % polygon.count]
                    guard (from.y <= y) != (to.y <= y) else { continue }
                    crossings.append(from.x + (y - from.y) / (to.y - from.y) * (to.x - from.x))
                }
            }
            crossings.sort()
            for pair in stride(from: 0, to: crossings.count - 1, by: 2) {
                lines.move(to: CGPoint(x: crossings[pair], y: y).applying(back))
                lines.addLine(to: CGPoint(x: crossings[pair + 1], y: y).applying(back))
            }
            y += gap
        }
        return rough(lines, amount: amount, seed: seed &+ 7, passes: 1)
    }

    /// The path as polylines, one per subpath.
    static func flatten(_ path: CGPath) -> [[CGPoint]] {
        var result: [[CGPoint]] = []
        path.flattened(threshold: 0.6).applyWithBlock { pointer in
            switch pointer.pointee.type {
            case .moveToPoint: result.append([pointer.pointee.points[0]])
            case .addLineToPoint: result[result.count - 1].append(pointer.pointee.points[0])
            default: break
            }
        }
        return result
    }

    /// Ink from pointer samples: smoothed, thinner where the hand moved
    /// fast, tapered at both ends. Returned as a filled outline.
    static func ink(_ samples: [CGPoint], width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard let first = samples.first else { return path }
        let points = steadied(samples, reach: width)
        guard points.count > 2 else {
            let radius = width * 0.7
            path.addEllipse(
                in: CGRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2))
            return path
        }
        let last = CGFloat(points.count - 1)
        var left: [CGPoint] = []
        var right: [CGPoint] = []
        var radius = width * 0.5
        for spot in curve(through: points) {
            let target = width * (0.72 - 0.34 * min(spot.speed / 14, 1))
            radius += (target - radius) * (1 - pow(0.75, spot.step))
            let ends = min(spot.place, last - spot.place)
            let tapered = radius * (0.45 + 0.55 * min(ends / 5, 1))
            let normal = CGPoint(x: -spot.heading.y * tapered, y: spot.heading.x * tapered)
            left.append(CGPoint(x: spot.point.x + normal.x, y: spot.point.y + normal.y))
            right.append(CGPoint(x: spot.point.x - normal.x, y: spot.point.y - normal.y))
        }
        addSmooth(left + right.reversed(), closed: true, to: path)
        return path
    }

    /// Takes the tremble out of samples closer together than `reach`.
    /// Samples further apart come from a fast hand: they are the shape of
    /// the letter, not a tremble, and stay.
    private static func steadied(_ samples: [CGPoint], reach: CGFloat) -> [CGPoint] {
        guard samples.count > 2 else { return samples }
        var result = samples
        for _ in 0..<2 {
            let source = result
            for index in 1..<(source.count - 1) {
                let (before, here, after) = (source[index - 1], source[index], source[index + 1])
                let gap = max(hypot(here.x - before.x, here.y - before.y), hypot(after.x - here.x, after.y - here.y))
                let pull = 0.5 * min(1, pow(reach / max(gap, 0.001), 2))
                result[index] = CGPoint(
                    x: here.x + ((before.x + after.x) / 2 - here.x) * pull,
                    y: here.y + ((before.y + after.y) / 2 - here.y) * pull)
            }
        }
        return result
    }

    /// A place on the stroke: where, which way (unit), how far the hand
    /// moved per sample, its place among the samples and the share of a
    /// sample since the spot before.
    private struct Spot {
        var point, heading: CGPoint
        var speed, place, step: CGFloat
    }

    /// A curve through every point, with spots close enough together that
    /// the outline follows it.
    private static func curve(through points: [CGPoint]) -> [Spot] {
        func distance(_ from: CGPoint, _ to: CGPoint) -> CGFloat { max(hypot(to.x - from.x, to.y - from.y), 0.001) }
        func slope(_ index: Int) -> CGPoint {
            let (before, here) = (points[max(index - 1, 0)], points[index])
            let after = points[min(index + 1, points.count - 1)]
            let length = distance(before, here) + distance(here, after)
            return CGPoint(x: (after.x - before.x) / length, y: (after.y - before.y) / length)
        }
        var spots: [Spot] = []
        func add(_ point: CGPoint, _ way: CGPoint, speed: CGFloat, place: CGFloat, step: CGFloat) {
            let length = max(hypot(way.x, way.y), 0.001)
            spots.append(
                Spot(
                    point: point, heading: CGPoint(x: way.x / length, y: way.y / length), speed: speed,
                    place: place, step: step))
        }
        for index in 0..<(points.count - 1) {
            let (from, to) = (points[index], points[index + 1])
            let length = distance(from, to)
            let (leave, arrive) = (slope(index), slope(index + 1))
            let steps = min(max(Int((length / 4).rounded(.up)), 1), 64)
            for step in 0..<steps {
                let part = CGFloat(step) / CGFloat(steps)
                let (square, cube) = (part * part, part * part * part)
                func along(_ from: CGFloat, _ to: CGFloat, _ leave: CGFloat, _ arrive: CGFloat) -> CGFloat {
                    (2 * cube - 3 * square + 1) * from + (3 * square - 2 * cube) * to
                        + ((cube - 2 * square + part) * leave + (cube - square) * arrive) * length
                }
                func turn(_ from: CGFloat, _ to: CGFloat, _ leave: CGFloat, _ arrive: CGFloat) -> CGFloat {
                    (6 * part - 6 * square) * (to - from) / length + (3 * square - 4 * part + 1) * leave
                        + (3 * square - 2 * part) * arrive
                }
                add(
                    CGPoint(
                        x: along(from.x, to.x, leave.x, arrive.x), y: along(from.y, to.y, leave.y, arrive.y)),
                    CGPoint(x: turn(from.x, to.x, leave.x, arrive.x), y: turn(from.y, to.y, leave.y, arrive.y)),
                    speed: length, place: CGFloat(index) + part, step: 1 / CGFloat(steps))
            }
        }
        add(
            points[points.count - 1], slope(points.count - 1), speed: spots.last?.speed ?? 0,
            place: CGFloat(points.count - 1), step: 1)
        return spots
    }

    /// Quadratics through the midpoints of `points`.
    static func addSmooth(_ points: [CGPoint], closed: Bool, to path: CGMutablePath) {
        guard points.count > 2 else {
            path.addLines(between: points)
            return
        }
        func middle(_ from: CGPoint, _ to: CGPoint) -> CGPoint {
            CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        }
        path.move(to: closed ? middle(points[points.count - 1], points[0]) : points[0])
        for index in 0..<(closed ? points.count : points.count - 1) {
            let next = points[(index + 1) % points.count]
            path.addQuadCurve(to: middle(points[index], next), control: points[index])
        }
        if closed { path.closeSubpath() } else { path.addLine(to: points[points.count - 1]) }
    }
}
