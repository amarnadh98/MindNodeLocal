import CoreGraphics
import CoreText
import Foundation
import MapCore
import MapRender

/// SVG for everything that is not a node or a branch: drawings,
/// connections, boundaries and summary braces.
enum SVGOverlayElement {
    static func emit(
        _ drawing: PlacedDrawing, variant: ThemeVariant, options: SVGExportOptions,
        into lines: inout [String]
    ) {
        let element = drawing.element
        let opacity = element.style.opacity
        var attributes = opacity < 1 ? " opacity=\"\(SVGSupport.number(opacity))\"" : ""
        if let angle = element.angle, angle != 0 {
            let turn = [angle * 180 / .pi, element.frame.midX, element.frame.midY].map(SVGSupport.number)
            attributes += " transform=\"rotate(\(turn.joined(separator: " ")))\""
        }
        lines.append("<g\(attributes)>")
        if let uri = drawing.picture.flatMap(SVGMediaElement.pngDataURI) {
            let frame = element.frame
            lines.append(
                "<image x=\"\(SVGSupport.number(frame.minX))\" y=\"\(SVGSupport.number(frame.minY))\" "
                    + "width=\"\(SVGSupport.number(frame.width))\" height=\"\(SVGSupport.number(frame.height))\" "
                    + "preserveAspectRatio=\"none\" href=\"\(uri)\"/>")
        }
        for ink in SketchRenderer.inks(for: drawing, variant: variant) {
            lines.append(
                path(ink.path, fill: ink.fill, stroke: ink.stroke, width: ink.lineWidth, dash: ink.dash))
        }
        let color = SketchRenderer.textColor(element, variant: variant)
        for (text, line, origin) in SketchText.lines(drawing, color: color) {
            if options.textAsOutlines {
                lines.append(path(glyphs(of: line, at: origin), fill: color))
            } else {
                lines.append(
                    textElement(
                        text, at: origin, family: family(element.style.font),
                        size: CGFloat(element.style.fontSize), color: color))
            }
        }
        lines.append("</g>")
    }

    static func emit(_ boundary: BoundaryVisual, options: SVGExportOptions, into lines: inout [String]) {
        lines.append(
            path(
                boundary.outline, fill: boundary.fillColor, stroke: boundary.strokeColor,
                width: boundary.lineWidth, dash: boundary.dash ? RelationRenderer.dashPattern : []))
        label(
            boundary.title, center: boundary.titleCenter, font: boundary.titleFont,
            color: boundary.titleColor, options: options, into: &lines)
    }

    static func emit(_ summary: SummaryVisual, into lines: inout [String]) {
        lines.append(path(summary.brace, stroke: summary.color, width: summary.lineWidth))
    }

    static func emit(
        _ connection: ConnectionVisual, options: SVGExportOptions, into lines: inout [String]
    ) {
        lines.append(
            path(
                connection.path, stroke: connection.color, width: connection.lineWidth,
                dash: connection.dash ? RelationRenderer.dashPattern : []))
        for arrow in [connection.arrowStart, connection.arrowEnd].compactMap({ $0 }) {
            lines.append(path(arrow, fill: connection.color))
        }
        if let background = connection.labelBackground, connection.label?.isEmpty == false {
            lines.append(
                path(RelationRenderer.labelPill(connection, measurer: TextMeasurer()), fill: background))
        }
        label(
            connection.label, center: connection.labelCenter, font: connection.labelFont,
            color: connection.labelColor, options: options, into: &lines)
    }

    // MARK: pieces

    private static func path(
        _ path: CGPath, fill: CGColor? = nil, stroke: CGColor? = nil, width: CGFloat = 0,
        dash: [CGFloat] = []
    ) -> String {
        var attributes = " fill=\"\(fill.map(SVGSupport.cssColor) ?? "none")\""
        if let stroke {
            attributes += " stroke=\"\(SVGSupport.cssColor(stroke))\""
            attributes += " stroke-width=\"\(SVGSupport.number(width))\""
            attributes += " stroke-linecap=\"round\" stroke-linejoin=\"round\""
            if !dash.isEmpty {
                let pattern = dash.map(SVGSupport.number).joined(separator: " ")
                attributes += " stroke-dasharray=\"\(pattern)\""
            }
        }
        return "<path d=\"\(SVGSupport.pathData(path))\"\(attributes)/>"
    }

    private static func label(
        _ text: String?, center: CGPoint, font: FontSpec, color: CGColor, options: SVGExportOptions,
        into lines: inout [String]
    ) {
        guard let text, !text.isEmpty else { return }
        let attributed = TextMeasurer().attributed(
            NodeTitle(text: text), font: font, color: color, lineHeight: 1.25)
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let origin = CGPoint(x: center.x - width / 2, y: center.y + (ascent - descent) / 2)
        if options.textAsOutlines {
            lines.append(path(glyphs(of: line, at: origin), fill: color))
        } else {
            lines.append(
                textElement(
                    text, at: origin, family: SVGSupport.fontFamily(font), size: font.size,
                    weight: SVGSupport.fontWeight(font.weight), color: color))
        }
    }

    private static func textElement(
        _ text: String, at origin: CGPoint, family: String, size: CGFloat, weight: String = "400",
        color: CGColor
    ) -> String {
        "<text x=\"\(SVGSupport.number(origin.x))\" y=\"\(SVGSupport.number(origin.y))\""
            + " font-family=\"\(family)\" font-size=\"\(SVGSupport.number(size))\""
            + " font-weight=\"\(weight)\" fill=\"\(SVGSupport.cssColor(color))\">"
            + SVGSupport.escapeText(text) + "</text>"
    }

    private static func family(_ font: DrawStyle.Font) -> String {
        switch font {
        case .hand: "'Chalkboard SE', 'Comic Sans MS', cursive"
        case .sans: "-apple-system, BlinkMacSystemFont, sans-serif"
        case .serif: "'New York', Georgia, serif"
        case .mono: "Menlo, monospace"
        }
    }

    /// The line's glyph shapes in y-down space, baseline starting at `origin`.
    private static func glyphs(of line: CTLine, at origin: CGPoint) -> CGPath {
        let result = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[kCTFontAttributeName] else { continue }
            let font = value as! CTFont  // swiftlint:disable:this force_cast
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            for (glyph, position) in zip(glyphs, positions) {
                guard let outline = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                result.addPath(
                    outline,
                    transform: CGAffineTransform(
                        a: 1, b: 0, c: 0, d: -1, tx: origin.x + position.x, ty: origin.y - position.y))
            }
        }
        return result
    }
}
