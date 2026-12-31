import CoreGraphics
import CoreText

extension FontSpec {
    /// The font's ascent under the standard 1.25 export line height —
    /// the baseline distance the outline PDF lays its first line at.
    public var lineHeightAscent: CGFloat {
        CGFloat(CTFontGetAscent(ctFont)) * 1.25
    }

    /// How far a node title moves up to look centered. The 1.25 line
    /// height puts all its extra leading above the line, so a block
    /// centered by its box sits low; half of that leading evens it out.
    public var opticalLift: CGFloat {
        (CGFloat(CTFontGetAscent(ctFont)) + CGFloat(CTFontGetDescent(ctFont))) * 0.125
    }
}
