import AppKit
import MapCore
import Testing

@testable import CanvasKit

/// The dragged branch itself follows the pointer (no ghost), and an
/// unproductive drop puts every layer back.
@MainActor
struct LiveDragTests {
    @Test func draggedSubtreeFollowsThePointerAndReturns() throws {
        let harness = DragHarness(model: sceneModel())
        let tree = harness.view.layerTree
        let child = try #require(harness.view.dragModel?.nodes["branch-0"]?.children.first)
        let before = try #require(tree.nodeLayers["branch-0"]?.position)
        let childBefore = try #require(tree.nodeLayers[child]?.position)
        let other = try #require(tree.nodeLayers["branch-1"]?.position)

        try harness.grab("branch-0")
        let start = try harness.center(of: "branch-0")
        harness.drag(to: CGPoint(x: start.x + 60, y: start.y + 35))
        #expect(tree.nodeLayers["branch-0"]?.position == CGPoint(x: before.x + 60, y: before.y + 35))
        #expect(
            tree.nodeLayers[child]?.position
                == CGPoint(x: childBefore.x + 60, y: childBefore.y + 35))
        #expect(tree.nodeLayers["branch-1"]?.position == other)

        #expect(harness.view.handleDragKey("\u{1b}", down: true))
        #expect(tree.nodeLayers["branch-0"]?.position == before)
        #expect(tree.dragShift == nil)
    }

    @Test func zoomFramesKeepTheBitmapAndTheSettlePassSharpensIt() throws {
        let harness = DragHarness(model: sceneModel())
        let tree = harness.view.layerTree
        let before = try #require(tree.nodeRasterKey("root")).rasterScale
        harness.view.zoom(scale: 2, around: CGPoint(x: 600, y: 450))
        #expect(try #require(tree.nodeRasterKey("root")).rasterScale == before)
        tree.rerasterizeVisible(camera: harness.view.camera, backingScale: 1)
        #expect(try #require(tree.nodeRasterKey("root")).rasterScale == 2)
    }
}
