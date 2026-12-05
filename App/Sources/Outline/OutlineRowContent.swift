import CanvasKit
import CoreGraphics
import MapCore
import MapRender

/// One row's pre-resolved view data: the node, the SAME decoration
/// value the canvas draws, the note preview text and a decoded image
/// thumbnail. Built once per reload by the controller (cached), so
/// `viewFor` and the height delegate never rebuild decorations.
struct OutlineRowContent {
    let node: Node
    let decorations: NodeDecorations?
    let notePreview: String?
    let thumbnail: CGImage?
    let options: OutlineOptions

    var due: DueDateBadge? { decorations?.due }
    var tags: [TagPill] { decorations?.tags ?? [] }
}
