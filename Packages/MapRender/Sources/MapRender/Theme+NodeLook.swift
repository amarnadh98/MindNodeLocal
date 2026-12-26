import MapCore

/// The map-wide Boxes/Lines look (ADR-0050). Built-in themes mix shapes
/// by depth (boxes near the root, text on a line further out); a map can
/// ask for one look throughout. It is resolved here, as a theme with
/// rewritten level styles, so canvas, export, print and Quick Look all
/// follow without knowing about it.
extension ThemeLevels {
    /// Every level below the root redrawn in `look`. A level that already
    /// draws that way keeps its own style; applying twice changes nothing.
    public func applying(_ look: NodeLook) -> ThemeLevels {
        var levels = self
        switch look {
        case .boxes:
            // Nearest boxed ancestor level first, so depth still reads.
            if !level1.shape.drawsBackground {
                levels.level1 = Theme.recast(level1, to: .roundedRect, donor: boxDonor)
            }
            if !level2.shape.drawsBackground {
                levels.level2 = Theme.recast(
                    level2, to: .roundedRect, donor: Self.quieterBox(than: levels.level1))
            }
            if !level3Plus.shape.drawsBackground {
                levels.level3Plus = Theme.recast(
                    level3Plus, to: .roundedRect, donor: levels.level2)
            }
        case .lines:
            let donor = lineDonor
            for path in [\ThemeLevels.level1, \.level2, \.level3Plus]
            where levels[keyPath: path].shape != .underline {
                levels[keyPath: path] = Theme.recast(
                    levels[keyPath: path], to: .underline, donor: donor)
                levels[keyPath: path].shadow = []
                levels[keyPath: path].minWidth = nil
            }
        }
        return levels
    }

    /// The box a "Box" choice borrows on a line level: the theme's
    /// level-1 look, or a plain tinted box when level 1 is itself a line.
    var boxDonor: ThemeLevelStyle {
        if level1.shape.drawsBackground { return level1 }
        var box = level1
        box.shape = .roundedRect
        box.fill = .palette(alpha: 0.16)
        box.border = nil
        box.cornerRadius = 10
        box.paddingWidth = 16
        box.paddingHeight = 10
        return box
    }

    /// The line a "Line" choice borrows on a box level: the theme's own
    /// underline look, or a plain 2 pt one when no level draws a line.
    var lineDonor: ThemeLevelStyle {
        if level3Plus.shape == .underline { return level3Plus }
        if level2.shape == .underline { return level2 }
        var line = level3Plus
        line.shape = .underline
        line.fill = .none
        line.border = ThemeBorder(paint: .palette, width: 2)
        line.cornerRadius = 0
        line.paddingWidth = 2
        line.paddingHeight = 3
        return line
    }

    /// A deeper level's box: tighter padding, and a lighter tint of a
    /// tinted parent. A solid parent becomes an outline instead, because
    /// the deeper level's text color is chosen for the canvas and would
    /// not be readable on a solid fill.
    private static func quieterBox(than parent: ThemeLevelStyle) -> ThemeLevelStyle {
        var box = parent
        box.paddingWidth = min(parent.paddingWidth, 14)
        box.paddingHeight = min(parent.paddingHeight, 7)
        box.cornerRadius = min(parent.cornerRadius, 9)
        switch parent.fill {
        case .palette(let alpha) where alpha <= 0.5:
            box.fill = .palette(alpha: alpha * 0.7)
        case .palette, .solid, .none:
            box.fill = .none
            box.border = ThemeBorder(paint: .palette, width: 1.5)
        }
        return box
    }
}
