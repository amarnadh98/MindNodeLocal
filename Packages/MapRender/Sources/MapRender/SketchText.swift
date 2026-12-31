import CoreGraphics
import CoreText
import Foundation
import MapCore

/// Measures and draws drawing labels with CoreText (used by the canvas,
/// exports and the text editor, so they always agree).
public enum SketchText {
    /// Words are drawn this much wider than their box on each side, so a
    /// rounding error never drops one. Measuring has to allow the same, or a
    /// label that just fits is centred as if it had wrapped.
    public static let slack: CGFloat = 1

    public static func font(_ style: DrawStyle, scale: CGFloat = 1) -> CTFont {
        let size = CGFloat(style.fontSize) * scale
        switch style.font {
        case .hand:
            // Ships with macOS; the same face everywhere, fully offline.
            return CTFontCreateWithName("ChalkboardSE-Regular" as CFString, size, nil)
        case .sans: return CTFontCreateUIFontForLanguage(.system, size, nil)!
        case .serif: return CTFontCreateWithName("NewYork-Regular" as CFString, size, nil)
        case .mono: return CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        }
    }

    public static func attributed(_ text: String, style: DrawStyle, color: CGColor) -> CFAttributedString {
        var alignment: CTTextAlignment =
            switch style.align {
            case .left: .left
            case .center: .center
            case .right: .right
            }
        let paragraph = withUnsafePointer(to: &alignment) { pointer in
            let setting = CTParagraphStyleSetting(
                spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer)
            return CTParagraphStyleCreate([setting], 1)
        }
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font(style), kCTForegroundColorAttributeName: color,
            kCTParagraphStyleAttributeName: paragraph,
        ]
        return CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)
    }

    /// The size `text` needs when wrapped to `width` (nil = never wrap).
    public static func size(_ text: String, style: DrawStyle, width: CGFloat? = nil) -> CGSize {
        // A trailing newline still needs its empty line.
        let shown = text.isEmpty || text.hasSuffix("\n") ? text + " " : text
        let setter = CTFramesetterCreateWithAttributedString(
            attributed(shown, style: style, color: CGColor(gray: 0, alpha: 1)))
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            setter, CFRange(), nil,
            CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude), nil)
        return CGSize(width: ceil(size.width) + 1, height: ceil(size.height))
    }

    /// How far apart the baselines of a label's lines are, and how far the
    /// first one is below the top of its text.
    public static func lineMetrics(_ style: DrawStyle) -> (pitch: CGFloat, first: CGFloat) {
        let setter = CTFramesetterCreateWithAttributedString(
            attributed("x\nx", style: style, color: CGColor(gray: 0, alpha: 1)))
        let height = CGFloat(style.fontSize) * 10
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: height, height: height), transform: nil)
        var origins = [CGPoint](repeating: .zero, count: 2)
        CTFrameGetLineOrigins(CTFramesetterCreateFrame(setter, CFRange(), path, nil), CFRange(), &origins)
        return (origins[0].y - origins[1].y, height - origins[0].y)
    }

    /// The box of a line's label: as wide as its words, up to a limit.
    public static func labelBox(_ text: String, style: DrawStyle, around center: CGPoint) -> CGRect {
        // Attached lines re-place on every drag frame; their words rarely change.
        let key = "\(style.font.rawValue)|\(style.fontSize)|\(text)" as NSString
        let size: CGSize
        if let known = labelSizes.object(forKey: key) {
            size = known.sizeValue
        } else {
            size = Self.size(text, style: style, width: widest(style))
            labelSizes.setObject(NSValue(size: size), forKey: key)
        }
        return CGRect(
            x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width,
            height: size.height)
    }

    // NSCache does its own locking.
    nonisolated(unsafe) private static let labelSizes = NSCache<NSString, NSValue>()

    /// How wide words may make their own box.
    private static func widest(_ style: DrawStyle) -> CGFloat { max(220, style.fontSize * 9) }

    /// The width the longest unbreakable piece of `text` takes.
    static func longestWord(_ text: String, style: DrawStyle) -> CGFloat {
        let string = text as NSString
        let tokens = CFStringTokenizerCreate(
            nil, string, CFRange(location: 0, length: string.length), kCFStringTokenizerUnitLineBreak, nil)
        var longest: CGFloat = 0
        while CFStringTokenizerAdvanceToNextToken(tokens) != [] {
            let range = CFStringTokenizerGetCurrentTokenRange(tokens)
            let word = string.substring(with: NSRange(location: range.location, length: range.length))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !word.isEmpty { longest = max(longest, size(word, style: style).width) }
        }
        return longest
    }

    /// The least length between `short` and `long` that is enough.
    private static func least(
        _ short: Double, _ long: Double, _ isEnough: (Double) -> Bool
    ) -> Double {
        var (short, long) = (short, long)
        while long - short > 0.1 {
            let middle = (short + long) / 2
            if isEnough(middle) { long = middle } else { short = middle }
        }
        return long.rounded(.up)
    }

    /// Gives changed words the room they need: bare text takes the size of
    /// its words; a shape grows wider so that no word is split (up to a
    /// limit), then taller until all of them fit.
    public static func fit(_ element: inout DrawElement) {
        if element.kind == .text {
            let size = size(element.text ?? "", style: element.style)
            element.width = size.width
            element.height = size.height
            return
        }
        guard element.kind.isShape, element.kind != .frame, element.kind != .image,
            let text = element.text
        else { return }
        var area = SketchShape.textRect(element.kind, in: element.frame)
        let word = min(longestWord(text, style: element.style), widest(element.style)) - slack * 2
        if word > area.width, area.width > 0 {
            let width = least(element.width, element.width * Double(word / area.width) + 1) { width in
                var frame = element.frame
                frame.size.width = width
                return SketchShape.textRect(element.kind, in: frame).width >= word
            }
            element.x -= (width - element.width) / 2
            element.width = width
            area = SketchShape.textRect(element.kind, in: element.frame)
        }
        let needed = size(text, style: element.style, width: area.width + slack * 2).height
        guard needed > area.height, area.height > 0 else { return }
        // In proportion is always enough, but the margin around the words
        // need not grow with them: look for the least height that does.
        let height = least(element.height, element.height * Double(needed / area.height)) { height in
            var frame = element.frame
            frame.size.height = height
            return SketchShape.textRect(element.kind, in: frame).height >= needed
        }
        element.y -= (height - element.height) / 2
        element.height = height
    }

    /// Whether the shape is only as tall as its words need.
    public static func fills(_ element: DrawElement) -> Bool {
        guard element.kind.isShape, element.kind != .frame, element.kind != .image,
            let text = element.text, !text.isEmpty
        else { return false }
        let area = SketchShape.textRect(element.kind, in: element.frame)
        return size(text, style: element.style, width: area.width + slack * 2).height > area.height - 2
    }

    /// Bare text from another app in the room our fonts need: its own box
    /// was measured with different ones, and words that miss it are not
    /// drawn at all. The side or middle it hangs from stays put.
    public static func settled(_ elements: [DrawElement]) -> [DrawElement] {
        elements.map { element in
            guard element.kind == .text else { return element }
            var text = element
            fit(&text)
            let room = element.width - text.width
            switch element.style.align {
            case .center: text.x += room / 2
            case .right: text.x += room
            default: break
            }
            text.y += (element.height - text.height) / 2
            return text
        }
    }

    /// Where a placed drawing's words go.
    public static func box(for drawing: PlacedDrawing) -> CGRect {
        drawing.labelBox ?? box(for: drawing.element)
    }

    /// The label's own box: centred vertically in the shape's text area; a
    /// frame's title sits at its top.
    public static func box(for element: DrawElement) -> CGRect {
        if element.kind == .image {
            // A caption hangs below its picture.
            let words = element.text?.isEmpty == false ? element.text ?? "" : " "
            let center = CGPoint(x: element.frame.midX, y: element.frame.maxY)
            let box = labelBox(words, style: element.style, around: center)
            return box.offsetBy(dx: 0, dy: box.height / 2 + 4)
        }
        let area = SketchShape.textRect(element.kind, in: element.frame)
        guard let text = element.text, element.kind != .text else { return area }
        let height = size(text, style: element.style, width: area.width + slack * 2).height
        let top = element.kind == .frame ? area.minY : area.midY - height / 2
        return CGRect(x: area.minX, y: top, width: area.width, height: height)
    }

    /// The wrapped lines of the label and where each baseline starts, for
    /// SVG. Same framesetter as `draw`, so breaks and positions agree.
    public static func lines(
        _ drawing: PlacedDrawing, color: CGColor
    ) -> [(text: String, line: CTLine, origin: CGPoint)] {
        let element = drawing.element
        guard let text = element.text, !text.isEmpty else { return [] }
        let box = box(for: drawing).insetBy(dx: -slack, dy: -2)
        let setter = CTFramesetterCreateWithAttributedString(
            attributed(text, style: element.style, color: color))
        let path = CGPath(rect: CGRect(origin: .zero, size: box.size), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(), path, nil)
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)
        return zip(lines, origins).map { line, origin in
            let range = CTLineGetStringRange(line)
            let part = (text as NSString).substring(
                with: NSRange(location: range.location, length: range.length))
            return (
                part.trimmingCharacters(in: .newlines), line,
                CGPoint(x: box.minX + origin.x, y: box.maxY - origin.y)
            )
        }
    }

    /// Draws into a flipped (y-down) context.
    public static func draw(_ drawing: PlacedDrawing, color: CGColor, in context: CGContext) {
        let element = drawing.element
        guard let text = element.text, !text.isEmpty else { return }
        // A hair of slack: CoreText drops a line that misses by a rounding error.
        let box = box(for: drawing).insetBy(dx: -slack, dy: -2)
        let setter = CTFramesetterCreateWithAttributedString(
            attributed(text, style: element.style, color: color))
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: box.minX, y: box.maxY)
        context.scaleBy(x: 1, y: -1)
        let path = CGPath(rect: CGRect(origin: .zero, size: box.size), transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), path, nil), context)
        context.restoreGState()
    }
}
