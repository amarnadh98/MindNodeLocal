import CoreGraphics
import MapRender
import Testing

struct ReadableColorTests {
    private func gray(_ value: CGFloat, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: value, green: value, blue: value, alpha: alpha)
    }

    @Test func faintTextMovesAwayFromItsPaper() throws {
        let onDark = try #require(gray(0.4).readable(on: gray(0.1)).components)
        #expect(onDark[0] > 0.45 && onDark[0] < 0.8, "lighter, not white")
        let onLight = try #require(gray(0.7).readable(on: gray(1)).components)
        #expect(onLight[0] < 0.5 && onLight[0] > 0.2, "darker, not black")
        let seeThrough = try #require(gray(1, alpha: 0.2).readable(on: gray(0.1)).components)
        #expect(seeThrough[0] > 0.45, "transparency counts")
    }

    @Test func readableColorsAndTintsStay() throws {
        #expect(gray(0.9).readable(on: gray(0.1)) == gray(0.9))
        let red = CGColor(srgbRed: 0.6, green: 0.1, blue: 0.1, alpha: 1)
        let text = try #require(red.readable(on: gray(0.1)).components)
        #expect(text[0] > text[1] + 0.2, "still red")
    }
}
