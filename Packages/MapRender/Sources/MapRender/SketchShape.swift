import CoreGraphics
import MapCore

/// The clean geometry of a drawing shape: its outline (fill, hit-testing,
/// arrow binding), extra inner strokes, and where its label goes.
public enum SketchShape {
    public static func outline(_ kind: DrawElement.Kind, in rect: CGRect, rounded: Bool) -> CGPath {
        let width = rect.width
        let height = rect.height
        let path = CGMutablePath()
        switch kind {
        case .ellipse:
            path.addEllipse(in: rect)
        case .diamond:
            polygon(
                [
                    CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
                    CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY),
                ], radius: rounded ? min(width, height) * 0.12 : 0, into: path)
        case .hexagon:
            let inset = min(width * 0.22, height * 0.5)
            polygon(
                [
                    CGPoint(x: rect.minX + inset, y: rect.minY),
                    CGPoint(x: rect.maxX - inset, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
                    CGPoint(x: rect.maxX - inset, y: rect.maxY),
                    CGPoint(x: rect.minX + inset, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY),
                ], radius: rounded ? 8 : 0, into: path)
        case .parallelogram:
            let inset = min(width * 0.2, height * 0.5)
            polygon(
                [
                    CGPoint(x: rect.minX + inset, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                    CGPoint(x: rect.maxX - inset, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
                ], radius: rounded ? 8 : 0, into: path)
        case .cylinder:
            let lid = lidHeight(rect)
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + lid))
            addHalfEllipse(path, from: rect.minX, to: rect.maxX, y: rect.minY + lid, bulge: -lid)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - lid))
            addHalfEllipse(path, from: rect.maxX, to: rect.minX, y: rect.maxY - lid, bulge: lid)
            path.closeSubpath()
        case .queue:
            // A cylinder on its side.
            let cap = min(width * 0.12, height * 0.3)
            path.move(to: CGPoint(x: rect.minX + cap, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - cap, y: rect.minY))
            addHalfEllipse(path, x: rect.maxX - cap, fromY: rect.minY, toY: rect.maxY, bulge: cap)
            path.addLine(to: CGPoint(x: rect.minX + cap, y: rect.maxY))
            addHalfEllipse(path, x: rect.minX + cap, fromY: rect.maxY, toY: rect.minY, bulge: -cap)
            path.closeSubpath()
        case .document:
            let wave = min(height * 0.14, 18)
            path.move(to: rect.origin)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - wave))
            path.addCurve(
                to: CGPoint(x: rect.minX, y: rect.maxY - wave),
                control1: CGPoint(x: rect.minX + width * 0.66, y: rect.maxY - wave * 3),
                control2: CGPoint(x: rect.minX + width * 0.33, y: rect.maxY + wave * 1.6))
            path.closeSubpath()
        case .cloud:
            addCloud(path, in: rect)
        case .person:
            let head = min(width * 0.44, height * 0.42)
            path.addEllipse(in: CGRect(x: rect.midX - head / 2, y: rect.minY, width: head, height: head))
            let top = rect.minY + head * 1.12
            let bottom = max(personLabelTop(rect), top + 4)
            let half = min(width / 2, head * 0.95)
            path.move(to: CGPoint(x: rect.midX - half, y: bottom))
            path.addCurve(
                to: CGPoint(x: rect.midX + half, y: bottom),
                control1: CGPoint(x: rect.midX - half, y: top - (bottom - top) * 0.33),
                control2: CGPoint(x: rect.midX + half, y: top - (bottom - top) * 0.33))
            path.closeSubpath()
        default:
            let radius: CGFloat =
                kind == .note
                ? 4 : kind == .frame ? (rounded ? 10 : 0) : rounded ? min(min(width, height) * 0.25, 16) : 0
            polygon(
                [
                    rect.origin, CGPoint(x: rect.maxX, y: rect.minY),
                    CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
                ], radius: radius, into: path)
        }
        return path
    }

    /// Strokes inside the outline that are not part of its silhouette.
    static func details(_ kind: DrawElement.Kind, in rect: CGRect) -> CGPath? {
        let path = CGMutablePath()
        switch kind {
        case .cylinder:
            let lid = lidHeight(rect)
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + lid))
            addHalfEllipse(path, from: rect.minX, to: rect.maxX, y: rect.minY + lid, bulge: lid)
        case .queue:
            let cap = min(rect.width * 0.12, rect.height * 0.3)
            path.move(to: CGPoint(x: rect.maxX - cap, y: rect.minY))
            addHalfEllipse(path, x: rect.maxX - cap, fromY: rect.minY, toY: rect.maxY, bulge: -cap)
        default:
            return nil
        }
        return path
    }

    /// Where the label is centred.
    public static func textRect(_ kind: DrawElement.Kind, in rect: CGRect) -> CGRect {
        switch kind {
        case .text: return rect
        case .frame:
            return rect.insetBy(dx: min(12, rect.width * 0.1), dy: min(9, rect.height * 0.1))
        case .ellipse, .cloud: return rect.insetBy(dx: rect.width * 0.13, dy: rect.height * 0.13)
        case .diamond: return rect.insetBy(dx: rect.width * 0.2, dy: rect.height * 0.2)
        case .hexagon, .parallelogram: return rect.insetBy(dx: rect.width * 0.14, dy: 6)
        case .cylinder:
            let lid = lidHeight(rect)
            return CGRect(
                x: rect.minX + 10, y: rect.minY + lid * 2, width: max(rect.width - 20, 1),
                height: max(rect.height - lid * 3, 1))
        case .queue: return rect.insetBy(dx: rect.width * 0.14, dy: 6)
        case .person:
            let top = personLabelTop(rect)
            return CGRect(x: rect.minX, y: top, width: rect.width, height: max(rect.maxY - top, 1))
        default: return rect.insetBy(dx: min(12, rect.width * 0.1), dy: min(8, rect.height * 0.1))
        }
    }

    private static func personLabelTop(_ rect: CGRect) -> CGFloat {
        rect.maxY - min(28, rect.height * 0.25)
    }

    private static func lidHeight(_ rect: CGRect) -> CGFloat {
        min(rect.height * 0.13, rect.width * 0.18)
    }

    /// A closed polygon with rounded corners.
    private static func polygon(_ points: [CGPoint], radius: CGFloat, into path: CGMutablePath) {
        guard radius > 0.5 else {
            path.addLines(between: points)
            path.closeSubpath()
            return
        }
        for (index, corner) in points.enumerated() {
            let previous = points[(index + points.count - 1) % points.count]
            let next = points[(index + 1) % points.count]
            let entry = toward(corner, previous, radius)
            let exit = toward(corner, next, radius)
            if index == 0 { path.move(to: entry) } else { path.addLine(to: entry) }
            path.addQuadCurve(to: exit, control: corner)
        }
        path.closeSubpath()
    }

    static func toward(_ from: CGPoint, _ to: CGPoint, _ distance: CGFloat) -> CGPoint {
        let length = hypot(to.x - from.x, to.y - from.y)
        guard length > 0 else { return from }
        let step = min(distance, length / 2) / length
        return CGPoint(x: from.x + (to.x - from.x) * step, y: from.y + (to.y - from.y) * step)
    }

    // 4/3: a cubic whose controls sit 4/3 out peaks exactly at `bulge`.
    private static func addHalfEllipse(
        _ path: CGMutablePath, from startX: CGFloat, to endX: CGFloat, y: CGFloat, bulge: CGFloat
    ) {
        let lift = y + bulge * 4 / 3
        path.addCurve(
            to: CGPoint(x: endX, y: y), control1: CGPoint(x: startX, y: lift),
            control2: CGPoint(x: endX, y: lift))
    }

    private static func addHalfEllipse(
        _ path: CGMutablePath, x: CGFloat, fromY: CGFloat, toY: CGFloat, bulge: CGFloat
    ) {
        let lift = x + bulge * 4 / 3
        path.addCurve(
            to: CGPoint(x: x, y: toY), control1: CGPoint(x: lift, y: fromY),
            control2: CGPoint(x: lift, y: toY))
    }

    private static func addCloud(_ path: CGMutablePath, in rect: CGRect) {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }
        path.move(to: at(0.2, 0.92))
        path.addCurve(to: at(0.14, 0.45), control1: at(-0.04, 0.92), control2: at(-0.06, 0.5))
        path.addCurve(to: at(0.38, 0.2), control1: at(0.12, 0.2), control2: at(0.28, 0.1))
        path.addCurve(to: at(0.73, 0.24), control1: at(0.45, -0.06), control2: at(0.68, -0.04))
        path.addCurve(to: at(0.88, 0.5), control1: at(0.86, 0.18), control2: at(0.93, 0.34))
        path.addCurve(to: at(0.8, 0.92), control1: at(1.05, 0.56), control2: at(1.03, 0.92))
        path.closeSubpath()
    }
}
