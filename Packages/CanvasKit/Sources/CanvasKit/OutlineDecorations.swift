import Foundation
import MapCore
import MapRender

/// The outline's bridge to the SAME decoration value the canvas draws
/// (`NodeDecorations`): the task checkbox/progress ring, due chip and
/// priority badge (F-TSK-1/2/3), tag pills (F-TAG-1), note/link/
/// attachment/source badges and the image block (F-CNT-2/7/8).
///
/// The canvas builds these while laying out the scene; the outline
/// builds them once per reload for the displayed rows, through the same
/// `SceneGeometry.decoration` factory, so the two views can never drift
/// on what "has a due chip" means. Pure and headless: the host supplies
/// the measurer (for the due label's width) and the clock.
public enum OutlineDecorations {
    /// Decoration values for `ids`, keyed by node id. Nodes with no
    /// decoration are absent from the result.
    ///
    /// The tag pills are ALWAYS resolved here, even when the outline
    /// hides them: whether a tag shows as a pill under the title or as
    /// the trailing tag glyph is the VIEW's choice (F-OUT-2's indicator
    /// row), so hiding the pills must not strip the tag data the glyph
    /// needs — that would make the indicator dead code.
    public static func decorations(
        in model: MapModel, ids: [String], measurer: TextMeasurer, now: Date
    ) -> [String: NodeDecorations] {
        var tagByID: [String: Tag] = [:]
        for tag in model.tags ?? [] {
            tagByID[tag.id] = tag
        }
        let progress = TaskProgress.index(model)
        var result: [String: NodeDecorations] = [:]
        result.reserveCapacity(ids.count)
        for id in ids {
            guard let node = model.nodes[id] else { continue }
            let value = SceneGeometry.decoration(
                for: node,
                ratio: progress.isEmpty ? nil : progress[id],
                tagByID: tagByID,
                hasTagDefinitions: !tagByID.isEmpty,
                showsTagPills: true,
                measurer: measurer,
                now: now)
            if let value {
                result[id] = value
            }
        }
        return result
    }
}
