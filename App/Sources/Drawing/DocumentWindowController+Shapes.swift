import AppKit
import CanvasKit
import MapCore
import UniformTypeIdentifiers

/// Saving drawings to "My Shapes" and placing them again (F-DRW-15).
@MainActor
extension DocumentWindowController {
    func installShapeLibrary() {
        drawingChrome.model.insertShape = { [weak self] in self?.insertShape($0) }
        drawingChrome.model.saveShape = { [weak self] in self?.saveShapeAction(nil) }
        drawingChrome.model.importShapes = { [weak self] in self?.importShapesAction(nil) }
    }

    @objc func saveShapeAction(_ sender: Any?) {
        let chosen = board.selectedWithContents
        guard !chosen.isEmpty else { return }
        // Copies let go of arrows' ends that are not saved with them.
        let kept = chosen.copies(of: Set(chosen.map(\.id)), x: 0, y: 0)
        let shape = SavedShape(
            name: ShapeLibrary.name(for: kept), elements: kept, assets: pictureBytes(kept))
        do { try drawingChrome.model.library.add([shape]) } catch { NSApp.presentError(error) }
    }

    @objc func importShapesAction(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.message = "Choose an Excalidraw library file."
        panel.allowedContentTypes = [UTType(filenameExtension: "excalidrawlib") ?? .json, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            _ = try drawingChrome.model.library.importLibrary(Data(contentsOf: url))
        } catch { NSApp.presentError(error) }
    }

    /// Places a saved shape in the nearest free spot in view.
    func insertShape(_ shape: SavedShape) {
        guard store?.isReadOnly == false else { return }
        (document as? MapDocument)?.addPictures(shape.assets)
        let size = shape.elements.reduce(CGRect.null) { $0.union($1.bounds) }.size
        insertDrawings(shape.elements, name: "Insert \(shape.name)", around: clearSpotInView(for: size))
    }
}
