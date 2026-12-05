import CanvasKit
import CoreGraphics
import Foundation
import MapCore
import MapRender

/// The outline row's geometry (F-OUT-2/5/6): one pure layout shared by
/// the row cell and the height-of-row delegate, so the measured height
/// and the drawn rows can never disagree. The title wraps, an optional
/// note preview adds its two lines, and the optional image thumbnail,
/// tag pills, task mark and due chip sit on the same row.
///
/// The measurer is the ONE shared `TextMeasurer` (SPEC §9); the canvas,
/// export, Quick Look and this outline therefore wrap at identical
/// widths. Sizes are points.
@MainActor
enum OutlineRowMetrics {
    static let measurer = TextMeasurer()
    static let titleFont = FontSpec(size: 13)
    static let noteFont = FontSpec(size: 11)
    static let minimumHeight: CGFloat = 24
    static let verticalInset: CGFloat = 4
    static let horizontalInset: CGFloat = 4
    static let checkboxSize: CGFloat = 14
    static let gap: CGFloat = 4
    static let thumbnailSize: CGFloat = 30
    static let noteGap: CGFloat = 2
    static let tagHeight: CGFloat = 15
    static let tagGap: CGFloat = 4
    static let indicatorWidth: CGFloat = 13
    static let indicatorGap: CGFloat = 2
    static let emptyTitleLineHeight: CGFloat = 16

    /// One row's laid-out pieces, in the cell's flipped coordinates.
    struct Frames {
        let height: CGFloat
        let taskRect: CGRect?
        let dueRect: CGRect?
        let titleRect: CGRect
        let noteRect: CGRect?
        let tagsRect: CGRect?
        let thumbnailRect: CGRect?
        let indicatorsRect: CGRect?
    }

    /// The row height for `width` points of content — the height
    /// delegate's answer. Calls the same `layout` the cell draws with.
    static func height(
        node: Node, decorations: NodeDecorations?, options: OutlineOptions, width: CGFloat
    ) -> CGFloat {
        layout(node: node, decorations: decorations, options: options, width: width).height
    }

    /// Lays `node`'s row out inside `width` points of content.
    static func layout(
        node: Node, decorations: NodeDecorations?, options: OutlineOptions, width: CGFloat
    ) -> Frames {
        let leading = leadingWidth(decorations)
        let indicators = indicatorCount(decorations: decorations, options: options)
        let showsThumbnail =
            options.showsImages && decorations?.image != nil
        let trailingWidth =
            indicators > 0
            ? CGFloat(indicators) * indicatorWidth
                + CGFloat(indicators - 1) * indicatorGap + horizontalInset
            : 0
        let trailing = (showsThumbnail ? thumbnailSize + gap : 0) + trailingWidth
        let titleX = horizontalInset + leading
        let titleWidth = max(60, width - titleX - trailing)

        let titleSize = measurer.nodeTitleSize(node.title, font: titleFont, maxWidth: titleWidth)
        let titleHeight = max(emptyTitleLineHeight, ceil(titleSize.height))
        let noteText = options.showsNotes ? notePreview(node.note) : nil
        var noteHeight: CGFloat = 0
        if let noteText {
            let size = measurer.nodeTitleSize(
                NodeTitle(text: noteText), font: noteFont, maxWidth: titleWidth)
            noteHeight = max(1, ceil(size.height))
        }
        let pillHeight =
            options.showsTags && !(decorations?.tags.isEmpty ?? true) ? tagHeight + tagGap : 0

        let top = verticalInset
        let titleRect = CGRect(x: titleX, y: top, width: titleWidth, height: titleHeight)

        var taskRect: CGRect?
        if decorations?.task != nil {
            taskRect = CGRect(
                x: horizontalInset, y: top + 1, width: checkboxSize, height: checkboxSize)
        }
        var dueRect: CGRect?
        if let due = decorations?.due {
            let x = horizontalInset + (taskRect == nil ? 0 : checkboxSize + gap)
            dueRect = CGRect(x: x, y: top + 1, width: max(1, due.width), height: 14)
        }

        var noteRect: CGRect?
        if noteHeight > 0 {
            noteRect = CGRect(
                x: titleX, y: titleRect.maxY + noteGap, width: titleWidth, height: noteHeight)
        }

        let afterText = noteRect?.maxY ?? titleRect.maxY
        var tagsRect: CGRect?
        if pillHeight > 0 {
            tagsRect = CGRect(
                x: titleX, y: afterText + tagGap, width: max(1, width - titleX - horizontalInset),
                height: tagHeight)
        }

        var thumbnailRect: CGRect?
        var indicatorsRect: CGRect?
        let right = width - horizontalInset
        if showsThumbnail {
            thumbnailRect = CGRect(
                x: right - thumbnailSize, y: top, width: thumbnailSize, height: thumbnailSize)
        }
        if indicators > 0 {
            let widthNeeded =
                CGFloat(indicators) * indicatorWidth + CGFloat(indicators - 1) * indicatorGap
            indicatorsRect = CGRect(
                x: (thumbnailRect?.minX ?? right) - gap - widthNeeded, y: top + 1,
                width: widthNeeded, height: indicatorWidth)
        }

        let bottom = max(
            tagsRect?.maxY ?? 0, thumbnailRect?.maxY ?? 0, indicatorsRect?.maxY ?? 0,
            noteRect?.maxY ?? 0, titleRect.maxY)
        return Frames(
            height: max(minimumHeight, bottom + verticalInset),
            taskRect: taskRect,
            dueRect: dueRect,
            titleRect: titleRect,
            noteRect: noteRect,
            tagsRect: tagsRect,
            thumbnailRect: thumbnailRect,
            indicatorsRect: indicatorsRect)
    }

    /// The first two non-empty lines of a note, capped so an enormous
    /// note never becomes an enormous row.
    static func notePreview(_ note: String?) -> String? {
        guard let note else { return nil }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: true).prefix(2)
        var text = lines.joined(separator: "\n")
        if text.count > 200 {
            text = String(text.prefix(199)) + "…"
        }
        return text
    }

    private static func leadingWidth(_ decorations: NodeDecorations?) -> CGFloat {
        guard let decorations else { return 0 }
        var width: CGFloat = 0
        if decorations.task != nil {
            width += checkboxSize + gap
        }
        if let due = decorations.due {
            width += max(1, due.width) + gap
        }
        return width
    }

    /// The trailing badges visible on this row: note (only while its
    /// preview is hidden), link, and tags (only while the pills are
    /// hidden). F-OUT-2 asks for the indicators; the richer previews
    /// replace the redundant ones.
    private static func indicatorCount(decorations: NodeDecorations?, options: OutlineOptions) -> Int {
        guard let decorations else { return 0 }
        var count = 0
        if decorations.hasNote, !options.showsNotes { count += 1 }
        if decorations.linkURL != nil { count += 1 }
        if !decorations.tags.isEmpty, !options.showsTags { count += 1 }
        return count
    }
}
