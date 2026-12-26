import CoreGraphics
import Foundation

extension CGColor {
    /// WCAG AA for body text (SPEC §11.6).
    public static let readableContrast = 4.5

    /// This color as text on `background`: unchanged when it reads well,
    /// else moved toward white or black just far enough. For text that
    /// borrows a line's color.
    public func readable(on background: CGColor) -> CGColor {
        guard let paper = background.sRGB, var ink = sRGB else { return self }
        ink = zip(ink, paper).map { $0 * alpha + $1 * (1 - alpha) }
        let paperLight = Self.luminance(paper)
        func contrast(_ color: [CGFloat]) -> Double {
            let light = Self.luminance(color)
            return (max(light, paperLight) + 0.05) / (min(light, paperLight) + 0.05)
        }
        guard contrast(ink) < Self.readableContrast else { return self }
        let end: CGFloat = contrast([1, 1, 1]) >= contrast([0, 0, 0]) ? 1 : 0
        for step in 1...20 {
            let share = CGFloat(step) / 20
            let mixed = ink.map { $0 + (end - $0) * share }
            if contrast(mixed) >= Self.readableContrast || step == 20 {
                return CGColor(srgbRed: mixed[0], green: mixed[1], blue: mixed[2], alpha: 1)
            }
        }
        return self
    }

    private var sRGB: [CGFloat]? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let parts = converted(to: space, intent: .defaultIntent, options: nil)?.components,
            parts.count >= 3
        else { return nil }
        return Array(parts.prefix(3))
    }

    private static func luminance(_ parts: [CGFloat]) -> Double {
        let linear = parts.map { part in
            part <= 0.03928 ? Double(part) / 12.92 : pow((Double(part) + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
}
