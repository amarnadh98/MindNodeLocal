import AppKit
import MapCore
import Testing

@testable import CanvasKit

/// Everything drawn over the map must land under the pointer. AppKit
/// flips the view's backing layer, so a layer hosted in the wrong place is
/// mirrored on screen while every model-space number still looks right.
@MainActor
struct OverlayGeometryTests {
    private func hosted(_ model: MapModel) -> (CanvasView, NSWindow) {
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(
            contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.dragModel = model
        view.setScene(
            SceneGeometry.build(model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer),
            animated: false)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        return (view, window)
    }

    @Test func overlayLayersShareTheViewsTopLeftOrigin() throws {
        let (view, window) = hosted(sceneModel())
        defer { window.close() }
        let backing = try #require(view.layer)
        for (name, layer) in [
            ("rubber band", view.rubberBandLayer), ("drawings", view.board.front),
            ("connection preview", view.relationPreviewLayer),
        ] {
            let probe = CALayer()
            probe.frame = CGRect(x: 10, y: 20, width: 30, height: 40)
            layer.addSublayer(probe)
            #expect(probe.convert(probe.bounds, to: backing) == CGRect(x: 10, y: 20, width: 30, height: 40), "\(name)")
        }
        let children = view.layerTree.root.sublayers ?? []
        #expect(children == [view.layerTree.content], "overlays belong in the content layer")
    }

    @Test func aDrawnShapeAppearsWhereItWasDrawnAndRightSideUp() throws {
        var model = MapModel.emptyDocument(docID: "drawn")
        var style = DrawStyle(stroke: "#000000", sloppiness: .clean)
        style.strokeWidth = 6
        model.drawings = [
            DrawElement(id: "a", kind: .rectangle, x: 100, y: 40, width: 200, height: 60, style: style)
        ]
        let (view, window) = hosted(model)
        defer { window.close() }
        let layer = try #require(view.board.behind.sublayers?.first?.sublayers?.first as? CAShapeLayer)
        let box = try #require(layer.path).boundingBoxOfPath
        let onScreen = layer.convert(box, to: try #require(view.layer))
        #expect(abs(onScreen.minY - 40) < 1 && abs(onScreen.maxY - 100) < 1)
    }
}
