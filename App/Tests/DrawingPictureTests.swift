import AppKit
import CanvasKit
import MapCore
import MapIO
import MapRender
import SceneExport
import Testing

@testable import Arbor

/// Pictures in a diagram and searching its words (F-DRW-9/10).
@MainActor
struct DrawingPictureTests {
    private func makeDiagram(_ model: MapModel? = nil) throws -> (MapDocument, DocumentWindowController) {
        let document = MapDocument()
        if let model { document.adoptImportedModel(model) } else { document.startsAsDiagram = true }
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        controller.clipboard = NSPasteboard.withUniqueName()
        return (document, controller)
    }

    /// Top half red, bottom half blue.
    private func png(width: Int = 400, height: Int = 200) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private func waitForPicture(_ controller: DocumentWindowController) async throws -> CGImage {
        for _ in 0..<200 {
            if let picture = controller.canvas.scene?.drawings.first?.picture { return picture }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileReadUnknown)
    }

    private func file(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try data.write(to: url)
        return url
    }

    @Test func aVectorPictureIsShownAndStaysVector() async throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        let svg = """
            <?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">\
            <rect width="40" height="20" fill="#ff0000"/></svg>
            """
        #expect(controller.mediaCoordinator.insertPictures([Data(svg.utf8)], around: .zero) == 1)
        let element = try #require(document.model.drawings?.first)
        #expect(element.asset?.hasSuffix(".svg") == true && element.width == element.height * 2)
        let picture = try await waitForPicture(controller)
        let color = try #require(NSBitmapImageRep(cgImage: picture).colorAt(x: picture.width / 2, y: 5))
        #expect(color.redComponent > 0.9 && color.greenComponent < 0.2)
        let bytes = try #require(element.asset.flatMap(document.assetData))
        #expect(bytes == Data(svg.utf8))
    }

    @Test func savedShapesComeBackInAnotherDocumentWithTheirPictures() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (first, one) = try makeDiagram()
        let library = ShapeLibrary(directory: folder)
        one.drawingChrome.model.library = library
        try one.mediaCoordinator.insertPictures([png()], around: .zero)
        one.saveShapeAction(nil)
        first.close()
        let shape = try #require(ShapeLibrary(directory: folder).shapes.first)
        #expect(shape.elements.count == 1 && shape.assets.count == 1)
        #expect(library.thumbnail(of: shape, size: CGSize(width: 84, height: 60), variant: .light) != nil)

        let (second, two) = try makeDiagram()
        defer { second.close() }
        two.insertShape(shape)
        two.insertShape(shape)
        let placed = try #require(second.model.drawings)
        #expect(placed.count == 2 && placed[0].id != placed[1].id)
        #expect(!placed[0].bounds.intersects(placed[1].bounds))
        #expect(placed[0].asset.flatMap(second.assetData) != nil)

        try library.rename(shape.id, to: "Logo")
        #expect(ShapeLibrary(directory: folder).shapes.map(\.name) == ["Logo"])
    }

    @Test func anExcalidrawLibraryImportsOnceAndItsShapesCanBeDrawn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func element(_ id: String, _ type: String, y: Int) -> String {
            """
            {"id":"\(id)","type":"\(type)","x":0,"y":\(y),"width":120,"height":40,"angle":0,
             "strokeColor":"#1e1e1e","backgroundColor":"#b2f2bb","fillStyle":"solid","strokeWidth":2,
             "strokeStyle":"solid","roughness":1,"opacity":100,"groupIds":["g"],"seed":5,"isDeleted":false}
            """
        }
        let file = Data(
            """
            {"type":"excalidrawlib","version":2,"libraryItems":[
             {"id":"1","name":"Server","elements":[\(element("a", "rectangle", y: 0)),\(element("b", "rectangle", y: 45))]},
             {"id":"2","elements":[\(element("c", "diamond", y: 0))]}]}
            """.utf8)
        let library = ShapeLibrary(directory: folder)
        #expect(try library.importLibrary(file) == 2)
        #expect(try library.importLibrary(file) == 0)
        #expect(ShapeLibrary(directory: folder).shapes.map(\.name) == ["Diamond", "Server"])

        let server = try #require(library.shapes.last)
        #expect(library.thumbnail(of: server, size: CGSize(width: 84, height: 60), variant: .dark) != nil)
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        controller.insertShape(server)
        let placed = try #require(document.model.drawings)
        #expect(placed.count == 2 && placed[1].y - placed[0].y == 45)
        #expect(placed[0].group != nil && placed[0].group == placed[1].group)
    }

    @Test func aDroppedImageLandsWhereItWasDroppedAndSurvivesSaving() async throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        let url = try file(png())
        defer { try? FileManager.default.removeItem(at: url) }
        controller.canvas.onDropFiles?([url], nil, CGPoint(x: 500, y: 300))
        let element = try #require(document.model.drawings?.first)
        #expect(element.kind == .image && element.width == 320 && element.height == 160)
        #expect(element.x == 340 && element.y == 220 && document.model.nodes.isEmpty)
        #expect(document.undoManager?.undoActionName == "Insert Picture")
        #expect(try await waitForPicture(controller).width == 400, "full size, not a thumbnail")

        let reopened = MapDocument()
        try reopened.read(
            from: document.fileWrapper(ofType: AppIdentity.documentUTI), ofType: AppIdentity.documentUTI)
        let asset = try #require(reopened.model.drawings?.first?.asset)
        #expect(try reopened.assetData(asset) == png())
    }

    @Test func exportsShowThePictureTheRightWayUp() async throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        try controller.mediaCoordinator.insertPictures([png()], around: .zero)
        _ = try await waitForPicture(controller)
        let scene = try #require(controller.canvas.scene)
        let image = try ImageExporter.export(
            scene: scene, model: document.model, options: ImageExportOptions(format: .png))
        let bitmap = try #require(NSBitmapImageRep(data: image.data))
        let top = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh * 3 / 8))
        let bottom = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh * 5 / 8))
        #expect(top.redComponent > 0.8 && top.blueComponent < 0.3)
        #expect(bottom.blueComponent > 0.8 && bottom.redComponent < 0.3)
        #expect(SVGExporter.export(scene: scene, model: document.model).contains("<image "))

        // … and Excalidraw gets the file, and gives it back.
        let data = try ExcalidrawIO.exportDocument(
            document.model.drawings ?? [], pictures: { document.assetData($0) })
        let back = try #require(try ExcalidrawIO.importElements(data).first)
        let asset = try #require(back.asset)
        #expect(back.kind == .image)
        #expect(try ExcalidrawIO.pictures(in: data)[asset] == png())
    }

    @Test func pastingAPictureIntoAnotherDocumentBringsItsFile() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        try controller.mediaCoordinator.insertPictures([png()], around: .zero)
        controller.board.selectAll()
        #expect(controller.copyDrawings())
        let (other, target) = try makeDiagram()
        defer { other.close() }
        target.clipboard = controller.clipboard
        #expect(target.pasteDrawings())
        let asset = try #require(other.model.drawings?.first?.asset)
        #expect(try other.assetData(asset) == png())
    }

    @Test func aPastedImageStaysOnTheSelectedNodeInAMindMap() throws {
        let (document, controller) = try makeDiagram(FocusFindFixtures.model())
        defer { document.close() }
        controller.canvas.setSelection(["b"])
        controller.clipboard.clearContents()
        try controller.clipboard.setData(png(), forType: .png)
        #expect(controller.mediaCoordinator.pasteImageIfPresent(controller.clipboard))
        #expect(document.model.nodes["b"]?.image != nil && document.model.drawings == nil)
    }

    @Test func findReachesDrawingsAndReplacesInOneStep() throws {
        var model = FocusFindFixtures.model()
        model.drawings = [
            DrawElement(
                id: "db", kind: .cylinder, x: 5000, y: 4000, width: 120, height: 100, text: "beta store", seed: 1),
            DrawElement(id: "t", kind: .text, x: 0, y: 900, width: 40, height: 24, text: "beta", seed: 2),
        ]
        let (document, controller) = try makeDiagram(model)
        defer { document.close() }
        controller.findAction(nil)
        controller.focusFind.setFindQuery("beta store")
        #expect(controller.focusFind.matches.map(\.nodeID) == ["db"])
        #expect(controller.board.selection == ["db"] && controller.canvas.selection.isEmpty)
        #expect(controller.canvas.overlays.currentHighlightID == "db")
        let view = controller.canvas.cameraDestination.visibleRect(viewportSize: controller.canvas.bounds.size)
        #expect(view.contains(CGRect(x: 5000, y: 4000, width: 120, height: 100)))

        controller.focusFind.setFindQuery("beta")
        #expect(controller.focusFind.matches.count == 6)
        #expect(controller.board.selection.isEmpty, "a node match lets go of the drawing")
        controller.focusFind.replaceAll(with: "a much longer name")
        let drawings = try #require(document.model.drawings)
        #expect(drawings.map(\.text) == ["a much longer name store", "a much longer name"])
        #expect(drawings[1].width > 100, "the text box makes room")
        document.undoManager?.undo()
        #expect(document.model.drawings == model.drawings)
    }
}
