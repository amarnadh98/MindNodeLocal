import AppKit
import MapCore
import MapRender
import QuartzCore

/// One drawing element on the canvas: vector ink in shape layers, its
/// label in a bitmap that re-rasters when a zoom settles.
final class DrawingLayer: CALayer {
    private let label = LabelLayer()
    private let picture = CALayer()
    private(set) var shown: PlacedDrawing?
    private var variant: ThemeVariant = .light
    private var hidesLabel = false

    override init() {
        super.init()
        anchorPoint = .zero
        label.anchorPoint = .zero
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(
        _ drawing: PlacedDrawing, variant: ThemeVariant, contentsScale scale: CGFloat, hidesLabel: Bool
    ) {
        defer { opacity = Float(drawing.element.style.opacity) }
        if let shown, self.variant == variant, self.hidesLabel == hidesLabel {
            if shown == drawing { return place(.zero, angle: drawing.element.angle) }
            if let shift = Self.translation(from: shown, to: drawing) {
                // A move or a turn is only that: the ink itself is unchanged.
                return place(shift, angle: drawing.element.angle)
            }
        }
        shown = drawing
        self.variant = variant
        self.hidesLabel = hidesLabel
        place(.zero, angle: drawing.element.angle)
        if let image = drawing.picture {
            picture.contents = image
            picture.contentsGravity = .resize
            picture.minificationFilter = .trilinear
            picture.frame = drawing.element.frame
            if picture.superlayer == nil { insertSublayer(picture, at: 0) }
        } else {
            picture.removeFromSuperlayer()
        }
        let inks = SketchRenderer.inks(for: drawing, variant: variant)
        var layers = (sublayers ?? []).compactMap { $0 as? CAShapeLayer }
        while layers.count > inks.count { layers.removeLast().removeFromSuperlayer() }
        while layers.count < inks.count {
            let layer = CAShapeLayer()
            layer.lineCap = .round
            layer.lineJoin = .round
            insertSublayer(layer, at: UInt32(layers.count))
            layers.append(layer)
        }
        for (layer, ink) in zip(layers, inks) {
            layer.path = ink.path
            layer.fillColor = ink.fill
            layer.strokeColor = ink.stroke
            layer.lineWidth = ink.lineWidth
            layer.lineDashPattern = ink.dash.isEmpty ? nil : ink.dash.map { NSNumber(value: Double($0)) }
        }
        let hasLabel = !hidesLabel && drawing.element.text?.isEmpty == false
        if hasLabel {
            label.drawing = drawing
            label.color = SketchRenderer.textColor(drawing.element, variant: variant)
            label.contentsScale = scale
            // Handwriting faces overhang their line box a little.
            label.frame = SketchText.box(for: drawing).insetBy(dx: -8, dy: -8)
            if label.superlayer == nil { addSublayer(label) }
            label.render()
        } else {
            label.removeFromSuperlayer()
        }
    }

    private func place(_ shift: CGPoint, angle: Double?) {
        position = shift
        var upright = shown?.element
        upright?.angle = angle
        setAffineTransform(upright?.turn ?? .identity)
    }

    func sharpen(to scale: CGFloat) {
        guard label.superlayer != nil, label.contentsScale != scale else { return }
        label.contentsScale = scale
        label.render()
    }

    /// The offset that turns `old` into `new`, when that is all it takes.
    private static func translation(from old: PlacedDrawing, to new: PlacedDrawing) -> CGPoint? {
        let (before, after) = (old.element, new.element)
        guard !before.kind.isLinear, before.kind == after.kind, before.seed == after.seed, before.text == after.text,
            old.picture === new.picture,
            abs(before.width - after.width) < 0.001, abs(before.height - after.height) < 0.001,
            before.points?.count == after.points?.count
        else { return nil }
        var style = before.style
        style.opacity = after.style.opacity
        guard style == after.style else { return nil }
        let shift = CGPoint(x: after.x - before.x, y: after.y - before.y)
        if let from = before.points, let to = after.points {
            // A resized stroke can keep its box only by not moving inside it.
            for (was, now) in zip(from, to)
            where abs(now.x - was.x - shift.x) > 0.001 || abs(now.y - was.y - shift.y) > 0.001 { return nil }
        }
        return shift
    }

    /// The label as a bitmap, produced like the node rasters are.
    private final class LabelLayer: CALayer {
        var drawing: PlacedDrawing?
        var color = CGColor(gray: 0, alpha: 1)

        func render() {
            guard let drawing, bounds.width > 0, bounds.height > 0 else { return }
            // Very large labels stop sharpening before they get heavy.
            let scale = min(contentsScale, 4096 / max(bounds.width, bounds.height))
            guard
                let context = CGContext(
                    data: nil, width: Int((bounds.width * scale).rounded(.up)),
                    height: Int((bounds.height * scale).rounded(.up)), bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: -frame.minX, y: -frame.minY)
            SketchText.draw(drawing, color: color, in: context)
            contents = context.makeImage()
        }
    }
}
