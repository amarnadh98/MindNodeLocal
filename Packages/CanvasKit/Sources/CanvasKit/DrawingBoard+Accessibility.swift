import AppKit
import MapCore
import MapRender

/// One drawing as VoiceOver sees it: what it is, what it says, what it
/// links. Pressing it selects it. Isolation works as in
/// `CanvasAccessibilityElement`: AppKit asks on the main thread only.
final class DrawingAccessibilityElement: NSAccessibilityElement {
    let drawingID: String
    private weak var board: DrawingBoard?

    init(id: String, name: String, board: DrawingBoard, canvas: CanvasView?) {
        drawingID = id
        self.board = board
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityRoleDescription("drawing")
        setAccessibilityLabel(name)
        setAccessibilityEnabled(true)
        setAccessibilityParent(canvas)
    }

    override func accessibilityFrame() -> NSRect {
        let (board, id) = (board, drawingID)
        return MainActor.assumeIsolated { board?.screenFrame(of: id) ?? .zero }
    }

    override func isAccessibilitySelected() -> Bool {
        let (board, id) = (board, drawingID)
        return MainActor.assumeIsolated { board?.selection.contains(id) ?? false }
    }

    override func accessibilityPerformPress() -> Bool {
        let (board, id) = (board, drawingID)
        MainActor.assumeIsolated { board?.select([id]) }
        return board != nil
    }

    override func accessibilityPerformShowMenu() -> Bool {
        let (board, id) = (board, drawingID)
        return MainActor.assumeIsolated {
            guard let canvas = board?.canvas, let drawing = board?.placedDrawing(id) else { return false }
            board?.select([id])
            // A line is only hit on its stroke, a frame on its edge.
            canvas.showContextMenu(at: canvas.camera.screenPoint(for: drawing.middleForMenu))
            return true
        }
    }
}

extension PlacedDrawing {
    /// A point a click would find the drawing at.
    fileprivate var middleForMenu: CGPoint {
        if let points = element.points, let first = points.first { return CGPoint(x: first.x, y: first.y) }
        return element.kind == .frame
            ? CGPoint(x: frame.midX, y: frame.minY) : CGPoint(x: frame.midX, y: frame.midY)
    }
}

extension DrawingBoard {
    /// Where the selection shows in the canvas view; nil while a drag is
    /// changing it. Panels use it to stay out of the way.
    public var settledSelectionRect: CGRect? {
        guard gesture == nil, let canvas,
            let box = DrawingGeometry.bounds(of: placed.filter { selection.contains($0.element.id) })
        else { return nil }
        let scale = canvas.camera.scale
        return CGRect(
            origin: canvas.camera.screenPoint(for: box.origin),
            size: CGSize(width: box.width * scale, height: box.height * scale))
    }

    /// The drawing a click at `point` (model space) would pick.
    func drawingID(at point: CGPoint) -> String? {
        (hit(point, front: true) ?? hit(point, front: false))?.element.id
    }

    /// One element per drawing, made when something such as VoiceOver asks:
    /// naming them all after every edit would hold up large diagrams.
    var accessibilityElements: [DrawingAccessibilityElement] {
        if let spokenElements { return spokenElements }
        let byID = Dictionary(elements.map { ($0.id, $0) }) { first, _ in first }
        let made = elements.map {
            DrawingAccessibilityElement(id: $0.id, name: spokenName($0, among: byID), board: self, canvas: canvas)
        }
        spokenElements = made
        return made
    }

    fileprivate func screenFrame(of id: String) -> NSRect {
        guard let canvas, let frame = placedDrawing(id)?.frame else { return .zero }
        let scale = canvas.camera.scale
        return NSAccessibility.screenRect(
            fromView: canvas,
            rect: CGRect(
                origin: canvas.camera.screenPoint(for: frame.origin),
                size: CGSize(width: frame.width * scale, height: frame.height * scale)))
    }

    /// "Database: Orders" or "Arrow from Gateway to Orders".
    func spokenName(_ element: DrawElement, among drawings: [String: DrawElement]) -> String {
        let kind = DrawTool.title(of: element.kind)
        if element.kind.isLinear {
            func name(_ binding: DrawBinding?) -> String? {
                guard let id = binding?.target else { return nil }
                if let shape = drawings[id] {
                    return shape.text ?? DrawTool.title(of: shape.kind)
                }
                return canvas?.dragModel?.nodes[id]?.title.text
            }
            return kind + (element.text.map { " “\($0)”" } ?? "")
                + (name(element.start).map { " from \($0)" } ?? "")
                + (name(element.end).map { " to \($0)" } ?? "")
        }
        return element.text.map { "\(kind): \($0)" } ?? kind
    }

    func announceSelection() {
        guard let canvas, NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: canvas, notification: .selectedChildrenChanged)
    }
}
