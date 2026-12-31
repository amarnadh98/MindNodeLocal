import CoreGraphics
import MapCore

/// One flat piece of ink: a path that is filled, stroked, or both.
public struct SketchInk {
    public var path: CGPath
    public var fill: CGColor?
    public var stroke: CGColor?
    public var lineWidth: CGFloat = 0
    public var dash: [CGFloat] = []
}

/// Turns a placed drawing into vector ink (ADR-0049). The canvas layers,
/// PDF/PNG/SVG export, printing and Quick Look all draw this same output.
public enum SketchRenderer {
    public static func inks(for drawing: PlacedDrawing, variant: ThemeVariant) -> [SketchInk] {
        let element = drawing.element
        let style = element.style
        let color = SketchPalette.stroke(style.stroke, variant: variant)
        let width = CGFloat(style.strokeWidth)
        let amount: CGFloat =
            switch style.sloppiness {
            case .clean: 0
            case .sketchy: 1
            case .wild: 2.4
            }
        // A dashed line drawn twice would fill its own gaps.
        let passes = style.dash == .solid ? 2 : 1
        func stroke(_ path: CGPath, seed: Int = 0, dash: Bool = true) -> SketchInk {
            SketchInk(
                path: SketchPen.rough(path, amount: amount, seed: element.seed &+ seed, passes: passes),
                stroke: color, lineWidth: width, dash: dash ? pattern(style.dash, width) : [])
        }

        if element.kind == .pen {
            return [SketchInk(path: SketchPen.ink(element.cgPoints, width: width * 1.9), fill: color)]
        }
        if element.kind == .text { return [] }
        if element.kind == .image {
            // The picture itself is not ink; until it is there, its place is.
            guard drawing.picture == nil else { return [] }
            return [
                SketchInk(
                    path: SketchShape.outline(.image, in: element.frame, rounded: false),
                    fill: SketchPalette.fill("gray", variant: variant), stroke: color.copy(alpha: 0.3),
                    lineWidth: 1)
            ]
        }
        func filling(_ outline: CGPath) -> [SketchInk] {
            guard let name = style.fill else { return [] }
            if style.fillStyle == .solid || element.kind == .note {
                return [SketchInk(path: outline, fill: SketchPalette.fill(name, variant: variant))]
            }
            // Hatching is ink, not a wash: a stronger tone reads better.
            let tone = SketchPalette.stroke(name, variant: variant).copy(alpha: 0.55)
            let gap = max(width * 3.2, 7)
            return (style.fillStyle == .crossHatch ? [-0.72, 0.72] : [-0.72]).map { angle in
                SketchInk(
                    path: SketchPen.hatch(
                        outline, angle: angle, gap: gap, amount: amount,
                        seed: element.seed &+ (angle > 0 ? 5 : 3)),
                    stroke: tone, lineWidth: max(width * 0.6, 1))
            }
        }
        if let route = drawing.route {
            let fills = element.isFilledLoop ? filling(route) : []
            if !style.hasStroke { return fills }
            var body = stroke(route)
            if let label = drawing.labelBox {
                // The line makes room for its words, whatever lies behind.
                body.path = body.path.lineSubtracting(
                    CGPath(rect: label.insetBy(dx: -5, dy: -1), transform: nil))
            }
            var inks = fills + [body]
            let line = SketchPen.flatten(route).first ?? []
            for (head, points, seed) in [
                (style.endHead, line, 11), (style.startHead, Array(line.reversed()), 13),
            ] where element.kind == .arrow {
                guard let (path, filled) = headPath(head, along: points, width: width) else { continue }
                var ink = stroke(path, seed: seed, dash: false)
                if filled { ink.fill = color }
                inks.append(ink)
            }
            return inks
        }

        let outline = SketchShape.outline(element.kind, in: element.frame, rounded: style.rounded)
        var inks = filling(outline)
        if element.kind != .note, style.hasStroke {
            inks.append(stroke(outline))
            if let details = SketchShape.details(element.kind, in: element.frame) {
                inks.append(stroke(details, seed: 17))
            }
        }
        return inks
    }

    /// Draws one element into a flipped (y-down) model-space context.
    public static func draw(
        _ drawing: PlacedDrawing, variant: ThemeVariant, in context: CGContext
    ) {
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(drawing.turn)
        context.setAlpha(CGFloat(drawing.element.style.opacity))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if let picture = drawing.picture {
            let frame = drawing.element.frame
            context.saveGState()
            context.interpolationQuality = .high
            context.translateBy(x: frame.minX, y: frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(picture, in: CGRect(origin: .zero, size: frame.size))
            context.restoreGState()
        }
        for ink in inks(for: drawing, variant: variant) {
            if let fill = ink.fill {
                context.setFillColor(fill)
                context.addPath(ink.path)
                context.fillPath()
            }
            if let stroke = ink.stroke {
                context.setStrokeColor(stroke)
                context.setLineWidth(ink.lineWidth)
                context.setLineDash(phase: 0, lengths: ink.dash)
                context.addPath(ink.path)
                context.strokePath()
            }
        }
        drawText(drawing, variant: variant, in: context)
        context.endTransparencyLayer()
    }

    public static func drawText(_ drawing: PlacedDrawing, variant: ThemeVariant, in context: CGContext) {
        SketchText.draw(drawing, color: textColor(drawing.element, variant: variant), in: context)
    }

    public static func textColor(_ element: DrawElement, variant: ThemeVariant) -> CGColor {
        SketchPalette.stroke(element.style.stroke, variant: variant)
    }

    private static func pattern(_ dash: DrawStyle.Dash, _ width: CGFloat) -> [CGFloat] {
        switch dash {
        case .solid: []
        case .dashed: [width * 2 + 6, width * 1.5 + 5]
        case .dotted: [0.1, width * 1.6 + 3]
        }
    }

    /// The head at the end of `points`, and whether it is filled.
    private static func headPath(
        _ head: DrawStyle.Head, along points: [CGPoint], width: CGFloat
    ) -> (CGPath, Bool)? {
        guard head != .none, let tip = points.last, points.count > 1 else { return nil }
        let size = 9 + width * 3
        // Aim along the last stretch, not the last (possibly tiny) segment.
        let tail = points.last { hypot($0.x - tip.x, $0.y - tip.y) >= size * 0.8 } ?? points[0]
        let angle = atan2(tip.y - tail.y, tip.x - tail.x)
        func at(_ distance: CGFloat, _ turn: CGFloat) -> CGPoint {
            CGPoint(x: tip.x - cos(angle + turn) * distance, y: tip.y - sin(angle + turn) * distance)
        }
        let path = CGMutablePath()
        switch head {
        case .none: return nil
        case .arrow:
            path.addLines(between: [at(size, 0.42), tip, at(size, -0.42)])
            return (path, false)
        case .triangle:
            path.addLines(between: [at(size, 0.42), tip, at(size, -0.42)])
            path.closeSubpath()
            return (path, true)
        case .dot:
            let radius = 2.5 + width * 1.2
            path.addEllipse(
                in: CGRect(x: tip.x - radius, y: tip.y - radius, width: radius * 2, height: radius * 2))
            return (path, true)
        case .bar:
            path.addLines(between: [at(size * 0.6, .pi / 2), at(size * 0.6, -.pi / 2)])
            return (path, false)
        }
    }
}
