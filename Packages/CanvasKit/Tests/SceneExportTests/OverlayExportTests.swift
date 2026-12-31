import AppKit
import CanvasKit
import MapCore
import MapRender
import PDFKit
import Testing

@testable import SceneExport

/// Drawings, connections and boundaries must reach every export, looking
/// the way the canvas draws them.
@MainActor
struct OverlayExportTests {
    private func model() -> MapModel {
        var model = ExportFixtures.canonicalMap()
        model.connections = [
            Connection(id: "link", from: "alpha-node", to: "beta-node", label: "depends on")
        ]
        model.boundaries = [Boundary(id: "area", nodes: ["alpha-node"], title: "Backend")]
        model.drawings = [
            DrawElement(
                id: "db", kind: .cylinder, x: -400, y: -300, width: 140, height: 100, text: "Orders",
                style: DrawStyle(stroke: "blue", fill: "blue"), seed: 7),
            DrawElement(
                id: "flow", kind: .arrow, points: [ModelOffset(x: -260, y: -250), ModelOffset(x: 0, y: 0)],
                text: "writes", seed: 8, start: DrawBinding(target: "db"), end: DrawBinding(target: "root-node")),
            DrawElement(id: "vpc", kind: .frame, x: -440, y: -360, width: 220, height: 200, text: "VPC", seed: 9),
        ]
        return model
    }

    @Test func svgCarriesRelationsAndDrawings() throws {
        let model = model()
        let svg = SVGExporter.export(scene: ExportFixtures.scene(for: model), model: model)
        for text in ["depends on", "Backend", "Orders", "writes", "VPC"] { #expect(svg.contains(">\(text)</text>")) }
        try #expect(XMLDocument(xmlString: svg).rootElement()?.name == "svg")
        let outlined = SVGExporter.export(
            scene: ExportFixtures.scene(for: model), model: model,
            options: SVGExportOptions(textAsOutlines: true))
        #expect(!outlined.contains("<text"))
    }

    @Test func pdfTextIncludesLabels() throws {
        let model = model()
        let data = try PDFExporter.export(
            scene: ExportFixtures.scene(for: model), model: model,
            options: PDFExportOptions(content: .map(.wholeMap)))
        let text = try #require(PDFDocument(data: data)?.string)
        for label in ["depends on", "Backend", "Orders", "writes", "VPC"] { #expect(text.contains(label), "\(label)") }
    }

    @Test func boundsCoverDrawingsAndASubtreeLeavesThemOut() {
        let model = model()
        let scene = ExportFixtures.scene(for: model)
        let whole = ExportGeometry.content(scene: scene, model: model, content: .wholeMap, margin: 0)
        #expect(whole.bounds.contains(CGRect(x: -400, y: -300, width: 140, height: 100)))
        let part = ExportGeometry.content(
            scene: scene, model: model, content: .subtree(["alpha-node"]), margin: 0)
        #expect(part.drawings.isEmpty && part.connections.isEmpty && part.boundaries.count == 1)
    }

    @Test func aDiagramWithoutNodesExports() throws {
        var model = MapModel.emptyDocument(docID: "diagram")
        model.nodes = [:]
        model.roots = []
        model.drawings = [DrawElement(id: "a", kind: .rectangle, width: 200, height: 100, seed: 3)]
        let image = try ImageExporter.export(
            scene: ExportFixtures.scene(for: model), model: model,
            options: ImageExportOptions(format: .png))
        #expect(!image.data.isEmpty)
    }
}
