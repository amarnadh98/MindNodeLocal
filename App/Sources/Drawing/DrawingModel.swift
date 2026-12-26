import CanvasKit
import MapCore
import Observation

/// What the drawing palettes show, mirrored from the canvas's board.
@MainActor
@Observable
final class DrawingModel {
    private(set) var tool: DrawTool = .select
    private(set) var isLocked = false
    private(set) var style = DrawStyle()
    private(set) var kinds: Set<DrawElement.Kind> = []
    private(set) var selectionCount = 0
    private(set) var hasLineLabel = false
    private(set) var isGrouped = false
    private(set) var canRotate = false
    /// The turn of the selection in whole degrees.
    private(set) var degrees = 0
    /// The shape kept in the palette's "more shapes" slot.
    private(set) var extraShape: DrawElement.Kind = .hexagon

    @ObservationIgnored weak var board: DrawingBoard?
    @ObservationIgnored var insertStarter: ((DiagramStarter) -> Void)?
    var library = ShapeLibrary.shared
    @ObservationIgnored var insertShape: ((SavedShape) -> Void)?
    @ObservationIgnored var saveShape: (() -> Void)?
    @ObservationIgnored var importShapes: (() -> Void)?

    /// The shapes with a slot of their own; the rest share one.
    static let mainShapes: [DrawElement.Kind] = [.rectangle, .ellipse, .diamond, .cylinder]
    static let extraShapes: [DrawElement.Kind] = [
        .hexagon, .parallelogram, .queue, .cloud, .document, .person,
    ]

    func refresh() {
        guard let board else { return }
        tool = board.tool
        isLocked = board.isToolLocked
        style = board.shownStyle
        kinds = board.shownKinds
        selectionCount = board.selection.count
        hasLineLabel =
            board.selected.contains { $0.kind.isLinear && $0.text?.isEmpty == false }
            || (board.isEditingText && board.labelled?.kind.isLinear == true)
        canRotate = board.canRotate
        hasLoop = board.selected.contains(where: \.isLoop)
        canDropOutline = board.selected.contains {
            $0.style.fill != nil && $0.liesBehindMap && ![.frame, .image, .note].contains($0.kind)
        }
        degrees = Int(((board.selected.first { $0.angle != nil }?.angle ?? 0) * 180 / .pi).rounded())
        isGrouped = board.selected.contains { $0.group != nil }
        if case .shape(let kind) = tool, Self.extraShapes.contains(kind) { extraShape = kind }
    }

    /// The style panel has something to say.
    var showsStyle: Bool { !kinds.isEmpty }

    /// The shape to show as current when the selection can be changed to
    /// another one.
    var changeableShape: DrawElement.Kind? {
        guard selectionCount > 0 else { return nil }
        return DrawElement.Kind.interchangeable.first(where: kinds.contains)
    }

    /// Something with an outline and a fill; a picture has neither.
    var hasShapes: Bool { kinds.contains { $0.isShape && $0 != .image } }
    /// A closed line can be filled like a shape.
    var hasFill: Bool { hasShapes || hasLoop }
    /// A selection that keeps showing without its outline.
    private(set) var canDropOutline = false
    private var hasLoop = false
    var hasLines: Bool { kinds.contains(where: \.isLinear) }
    var hasText: Bool { hasLineLabel || kinds.contains(where: \.holdsText) }
    var hasOnlyText: Bool { kinds.isSubset(of: [.text, .image]) }
}
