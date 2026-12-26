import CoreGraphics
import MapCore

/// The drawing palette (ADR-0049): each name resolves to a stroke or a
/// fill tone per appearance, so a diagram drawn in light mode stays
/// legible in dark mode. A literal `#RRGGBB` is used as it is.
public enum SketchPalette {
    public static let names = [
        "ink", "gray", "red", "orange", "yellow", "green", "teal", "blue", "purple", "pink",
    ]

    private struct Tone {
        let stroke: UInt32
        let darkStroke: UInt32
        let fill: UInt32
        let darkFill: UInt32

        init(_ stroke: UInt32, _ darkStroke: UInt32, _ fill: UInt32, _ darkFill: UInt32) {
            self.stroke = stroke
            self.darkStroke = darkStroke
            self.fill = fill
            self.darkFill = darkFill
        }
    }

    private static let tones: [String: Tone] = [
        "ink": Tone(0x1E1E1E, 0xE8E8EA, 0xE9E9EC, 0x3A3A3E),
        "gray": Tone(0x74777D, 0xA0A3AA, 0xF1F1F3, 0x2C2C30),
        "red": Tone(0xD93A3F, 0xFF7B7E, 0xFFD9D9, 0x5A2629),
        "orange": Tone(0xDB6A12, 0xFFA057, 0xFFE4C9, 0x573318),
        "yellow": Tone(0xB98900, 0xFFD250, 0xFFF0B3, 0x524211),
        "green": Tone(0x2E8F45, 0x6FD487, 0xD3F2D9, 0x1F4728),
        "teal": Tone(0x0E8778, 0x4FD0C0, 0xCDF1EC, 0x17443F),
        "blue": Tone(0x1B73D8, 0x74B4FF, 0xD5E8FF, 0x1D3A5E),
        "purple": Tone(0x7F45C4, 0xC09AF5, 0xE9DDFB, 0x3D2A5A),
        "pink": Tone(0xC93590, 0xFF8ACB, 0xFFDCEF, 0x562543),
    ]

    public static func stroke(_ name: String, variant: ThemeVariant) -> CGColor {
        guard let tone = tones[name] else { return literal(name) ?? stroke("ink", variant: variant) }
        return PaperTheme.color(fromHex: variant == .dark ? tone.darkStroke : tone.stroke)
    }

    public static func fill(_ name: String, variant: ThemeVariant) -> CGColor {
        guard let tone = tones[name] else { return literal(name) ?? fill("ink", variant: variant) }
        return PaperTheme.color(fromHex: variant == .dark ? tone.darkFill : tone.fill)
    }

    private static func literal(_ hex: String) -> CGColor? {
        guard hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16)
        else { return nil }
        return PaperTheme.color(fromHex: value)
    }
}
