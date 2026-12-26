import AppKit
import QuartzCore

/// Selection outlines, handles, guides and the attach highlight: always
/// drawn at screen size, whatever the zoom.
@MainActor
final class DrawingChrome {
    struct State {
        var outlines: [(box: CGRect, angle: CGFloat)]
        var box: CGRect?
        var showsOutlines: Bool
        var handles: [(handle: DrawHandle, at: CGPoint)]
        var connectors: [CGPoint]
        var guides: [DrawingGeometry.Guide]
        var attachTarget: CGRect?
    }

    let root = CALayer()
    private let outline = CAShapeLayer()
    private let attach = CAShapeLayer()
    private let guide = CAShapeLayer()
    private let handle = CAShapeLayer()
    private let dots = CAShapeLayer()

    init() {
        for layer in [outline, attach, guide, handle, dots] {
            layer.fillColor = nil
            layer.lineWidth = 1.5
            root.addSublayer(layer)
        }
        guide.lineWidth = 1
        guide.strokeColor = NSColor.systemPink.cgColor
        attach.lineWidth = 3
        handle.fillColor = NSColor.white.cgColor
    }

    func update(_ state: State, camera: Camera, color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func screen(_ rect: CGRect) -> CGRect {
            CGRect(
                origin: camera.screenPoint(for: rect.origin),
                size: CGSize(width: rect.width * camera.scale, height: rect.height * camera.scale))
        }
        let outlines = CGMutablePath()
        if state.showsOutlines {
            for (box, angle) in state.outlines {
                let rect = screen(box)
                outlines.addRect(
                    rect.insetBy(dx: -4, dy: -4),
                    transform: Self.turn(angle, around: CGPoint(x: rect.midX, y: rect.midY)))
            }
        }
        if let box = state.box { outlines.addRect(screen(box).insetBy(dx: -10, dy: -10)) }
        outline.path = outlines
        outline.strokeColor = color
        outline.opacity = state.outlines.count > 1 ? 0.6 : 1

        attach.path = state.attachTarget.map {
            CGPath(
                roundedRect: screen($0).insetBy(dx: -6, dy: -6), cornerWidth: 10, cornerHeight: 10,
                transform: nil)
        }
        attach.strokeColor = color.copy(alpha: 0.55)

        let lines = CGMutablePath()
        for line in state.guides {
            lines.move(to: camera.screenPoint(for: line.from))
            lines.addLine(to: camera.screenPoint(for: line.to))
        }
        guide.path = lines

        let grips = CGMutablePath()
        let angle = state.outlines.count == 1 ? state.outlines[0].angle : 0
        for (kind, at) in state.handles {
            let point = Self.gripPoint(kind, at, state: state, camera: camera)
            switch kind {
            case .box:
                grips.addRoundedRect(
                    in: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9),
                    cornerWidth: 2.5, cornerHeight: 2.5, transform: Self.turn(angle, around: point))
            case .point:
                grips.addEllipse(in: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
            case .turn:
                grips.addEllipse(in: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14))
                // A round arrow, so it reads as "turn".
                let arrow = CGMutablePath()
                arrow.addArc(center: point, radius: 3.4, startAngle: -0.4, endAngle: 4.2, clockwise: false)
                grips.addPath(arrow.copy(strokingWithWidth: 0.4, lineCap: .round, lineJoin: .round, miterLimit: 2))
                grips.addLines(between: [
                    CGPoint(x: point.x + 0.6, y: point.y - 1.2), CGPoint(x: point.x + 3.4, y: point.y - 1.2),
                    CGPoint(x: point.x + 3.4, y: point.y - 4),
                ])
            case .bend:
                grips.addEllipse(in: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7))
            }
        }
        handle.path = grips
        handle.strokeColor = color

        let plus = CGMutablePath()
        for at in state.connectors {
            let point = camera.screenPoint(for: at)
            plus.addEllipse(in: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9))
        }
        dots.path = plus
        dots.fillColor = color.copy(alpha: 0.45)
        dots.strokeColor = nil
    }

    /// Box grips sit on the padded outline, not on the shape's own ink.
    static func gripPoint(
        _ handle: DrawHandle, _ at: CGPoint, state: State, camera: Camera
    ) -> CGPoint {
        gripPoint(
            handle, at, padding: state.box == nil ? 4 : 10,
            angle: state.outlines.count == 1 ? state.outlines[0].angle : 0, camera: camera)
    }

    static func gripPoint(
        _ handle: DrawHandle, _ at: CGPoint, padding: CGFloat, angle: CGFloat, camera: Camera
    ) -> CGPoint {
        let point = camera.screenPoint(for: at)
        let away: CGPoint
        switch handle {
        case .box(let x, let y): away = CGPoint(x: padding * CGFloat(x), y: padding * CGFloat(y))
        // Out past the corner, clear of the dots that add a linked shape.
        case .turn: away = CGPoint(x: padding + 15, y: -padding - 15)
        case .point, .bend: return point
        }
        let turned = away.applying(CGAffineTransform(rotationAngle: angle))
        return CGPoint(x: point.x + turned.x, y: point.y + turned.y)
    }

    private static func turn(_ angle: CGFloat, around point: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: point.x, y: point.y).rotated(by: angle)
            .translatedBy(x: -point.x, y: -point.y)
    }
}
