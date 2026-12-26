import AppKit
import MapCore
import MapRender
import Testing

@testable import CanvasKit

/// A node left without words still says what it is, instead of being an
/// empty box.
@MainActor
struct BlankNodeHintTests {
    /// How many pixels of the node's picture differ from its bare box.
    private func ink(title: String, hidden: Bool = false) throws -> Int {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.nodes = ["root": Node(id: "root", title: NodeTitle(text: title))]
        model.roots = ["root"]
        let scene = SceneGeometry.build(model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer)
        let node = try #require(scene.nodes["root"])
        func bytes(_ hides: Bool) throws -> Data {
            let image = try #require(
                NodeRasterizer.image(
                    node: node, hidesTitle: hides, lod: false, rasterScale: 1,
                    measurer: SceneRenderer.sharedMeasurer))
            return try #require(image.dataProvider?.data as Data?)
        }
        return zip(try bytes(hidden), try bytes(true)).filter { $0 != $1 }.count
    }

    @Test func aBlankNodeShowsItsHintExceptWhileItIsEdited() throws {
        #expect(try ink(title: "") > 100)
        #expect(try ink(title: "", hidden: true) == 0)
        #expect(try ink(title: "Words") > 100)
    }
}
