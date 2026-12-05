import CoreGraphics
import MapCore
import Testing

@testable import MapRender

/// ADR-0040's independence contract for the boundary pickers: a stroke
/// override never recolors the fill (and vice versa), so the inspector's
/// theme-value rows always match what renders.
struct BoundaryStyleResolveTests {
    private let theme = BuiltInThemes.theme(id: "paper")

    @Test func strokeOverrideKeepsTheThemeFillTint() {
        let base = theme.resolvedBoundaryStyle(variant: .light)
        let themed = theme.resolvedBoundaryStyle(
            variant: .light, overrides: ConnectionStyle(color: "#46A758"))

        #expect(PaperTheme.hex(of: themed.stroke) == 0x46A758)
        #expect(abs(themed.stroke.alpha - 0.6) < 0.001)
        // The fill stays the theme's tint at the theme's 10% alpha.
        #expect(PaperTheme.hex(of: themed.fill) == PaperTheme.hex(of: base.fill))
        #expect(abs(themed.fill.alpha - 0.10) < 0.001)
    }

    @Test func fillOverrideKeepsTheThemeStroke() {
        let base = theme.resolvedBoundaryStyle(variant: .light)
        let themed = theme.resolvedBoundaryStyle(
            variant: .light, overrides: ConnectionStyle(fillColor: "#FFC53D"))

        #expect(PaperTheme.hex(of: themed.fill) == 0xFFC53D)
        #expect(abs(themed.fill.alpha - 0.10) < 0.001)
        #expect(PaperTheme.hex(of: themed.stroke) == PaperTheme.hex(of: base.stroke))
    }

    @Test func explicitFillWinsIndependentlyOfTheStroke() {
        let themed = theme.resolvedBoundaryStyle(
            variant: .light,
            overrides: ConnectionStyle(color: "#46A758", fillColor: "#FFC53D"))

        #expect(PaperTheme.hex(of: themed.stroke) == 0x46A758)
        #expect(PaperTheme.hex(of: themed.fill) == 0xFFC53D)
    }
}
