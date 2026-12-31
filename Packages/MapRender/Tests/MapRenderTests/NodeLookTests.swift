import CoreGraphics
import MapCore
import Testing

@testable import MapRender

/// ADR-0050: one look for every node below the root, in every theme.
struct NodeLookTests {
    private func theme(_ base: Theme, _ look: NodeLook) -> Theme {
        base.applyingDocumentOverrides(ThemePatch(nodeLook: look))
    }

    @Test func everyThemeDrawsEveryLevelInTheChosenLook() {
        for base in BuiltInThemes.all {
            for variant in [ThemeVariant.light, .dark] {
                for level in 1...4 {
                    let box = theme(base, .boxes).resolvedStyle(
                        level: level, level1Index: 0, variant: variant)
                    #expect(box.shape.drawsBackground, "\(base.id) level \(level)")
                    #expect(
                        box.fillColor != nil || box.borderWidth > 0,
                        "\(base.id) level \(level) box is visible")
                    let line = theme(base, .lines).resolvedStyle(
                        level: level, level1Index: 0, variant: variant)
                    #expect(line.shape == .underline, "\(base.id) level \(level)")
                    #expect(line.underlineWidth > 0 && line.fillColor == nil)
                }
                #expect(theme(base, .lines).scheme(for: variant).levels.root.shape.drawsBackground)
            }
        }
    }

    @Test func applyingALookTwiceChangesNothing() {
        for base in BuiltInThemes.all {
            for look in NodeLook.allCases {
                let once = theme(base, look)
                #expect(theme(once, look) == once, "\(base.id) \(look)")
            }
        }
    }

    @Test func noLookKeepsTheTheme() {
        #expect(BuiltInThemes.paper.applyingDocumentOverrides(ThemePatch()) == BuiltInThemes.paper)
    }

    /// A single node can still go against the map's look.
    @Test func perNodeOverrideStillFlipsTheClass() {
        for base in BuiltInThemes.all {
            let line = theme(base, .boxes).resolvedStyle(
                level: 3, level1Index: 0, variant: .light, overrides: NodeStylePatch(shape: .underline))
            #expect(line.shape == .underline && line.underlineWidth > 0, "\(base.id)")
            let box = theme(base, .lines).resolvedStyle(
                level: 1, level1Index: 0, variant: .light, overrides: NodeStylePatch(shape: .roundedRect))
            #expect(box.shape == .roundedRect, "\(base.id)")
            #expect(box.fillColor != nil || box.borderWidth > 0, "\(base.id)")
        }
    }
}
