import AppKit
import CanvasKit
import MapCore
import MapIO
import MapRender

/// The hand-drawn layer's document wiring (ADR-0049): commands, the Draw
/// menu's actions, and the clipboard.
@MainActor
extension DocumentWindowController {
    static let drawingType = NSPasteboard.PasteboardType("com.arbor.drawing")
    /// The bytes behind copied pictures, by asset name.
    static let drawingAssetsType = NSPasteboard.PasteboardType("com.arbor.drawing-assets")

    var board: DrawingBoard { canvas.board }

    func installDrawing() {
        board.isEditable = { [weak self] in self?.store?.isReadOnly == false }
        drawingChrome.attach(to: canvas)
        drawingChrome.model.insertStarter = { [weak self] in self?.insertStarter($0) }
        installShapeLibrary()
        installContextMenu()
        board.onCommand = { [weak self] command in
            self?.perform(command) { _ in [] }
        }
    }

    // MARK: Draw menu

    /// The menu item's tag is the tool's index in `DrawTool.all`.
    @objc func pickDrawToolAction(_ sender: NSMenuItem) {
        guard DrawTool.all.indices.contains(sender.tag) else { return }
        board.setTool(DrawTool.all[sender.tag])
        window?.makeFirstResponder(canvas)
    }

    /// The menu item's tag is the kind's index in `interchangeable`.
    @objc func changeDrawingShapeAction(_ sender: NSMenuItem) {
        if let kind = DrawElement.Kind.interchangeable[safe: sender.tag] { board.convert(to: kind) }
    }

    @objc func insertStarterAction(_ sender: NSMenuItem) {
        if let starter = DiagramStarter.all[safe: sender.tag] { insertStarter(starter) }
    }

    /// Mid-view on a blank page, else to the right of everything there is.
    func insertStarter(_ starter: DiagramStarter) {
        guard store?.isReadOnly == false else { return }
        let size = starter.elements.reduce(CGRect.null) { $0.union($1.frame) }.size
        let point: CGPoint
        if let scene = canvas.scene, !scene.nodes.isEmpty || !scene.drawings.isEmpty {
            point = CGPoint(x: scene.bounds.maxX + 80 + size.width / 2, y: scene.bounds.midY)
        } else {
            point = canvas.camera.modelPoint(for: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
        }
        insertDrawings(starter.elements, name: "Insert \(starter.title)", around: point)
        canvas.zoomToSelection(padding: 90, animated: true)
        // Shown as it will look, not wrapped in selection outlines.
        board.select([])
        window?.makeFirstResponder(canvas)
    }

    @objc func insertPictureAction(_ sender: Any?) { mediaCoordinator.pickPictures() }

    @objc func editDrawingTextAction(_ sender: Any?) {
        if let shape = board.labelled { board.editText(of: shape.id) }
    }

    @objc func arrangeDrawingAction(_ sender: NSMenuItem) {
        let moves: [[DrawElement].ZMove] = [.front, .forward, .backward, .back]
        if moves.indices.contains(sender.tag) { board.reorder(moves[sender.tag]) }
    }

    @objc func alignDrawingsAction(_ sender: NSMenuItem) {
        if let how = DrawingBoard.Alignment(rawValue: sender.tag) { board.align(how) }
    }

    /// The tag is the turn in degrees, clockwise.
    @objc func rotateDrawingsAction(_ sender: NSMenuItem) { board.rotate(by: Double(sender.tag) * .pi / 180) }
    @objc func addLinkedShapeAction(_ sender: NSMenuItem) {
        if let side = DrawingBoard.Side(rawValue: sender.tag) { board.addLinked(side) }
    }
    @objc func straightenDrawingsAction(_ sender: Any?) { board.straighten() }

    @objc func groupDrawingsAction(_ sender: Any?) { board.group() }
    @objc func ungroupDrawingsAction(_ sender: Any?) { board.ungroup() }
    @objc func lockDrawingsAction(_ sender: Any?) { board.lockSelection() }
    @objc func unlockDrawingsAction(_ sender: Any?) { board.unlockAll() }

    @objc func toggleDrawingToolsAction(_ sender: Any?) {
        DocumentPreferences.drawingToolsVisible.toggle()
        drawingChrome.refresh()
    }

    func validateDrawingMenuItem(_ item: NSMenuItem) -> Bool? {
        let canDraw = isCanvasPaneVisible && store?.isReadOnly == false
        let count = board.selection.count
        switch item.action {
        case #selector(pickDrawToolAction(_:)):
            item.state = DrawTool.all.indices.contains(item.tag) && DrawTool.all[item.tag] == board.tool ? .on : .off
            return canDraw
        case #selector(changeDrawingShapeAction(_:)):
            let kind = DrawElement.Kind.interchangeable[safe: item.tag]
            item.state = board.selected.contains { $0.kind == kind } ? .on : .off
            return canDraw && board.selected.contains { DrawElement.Kind.interchangeable.contains($0.kind) }
        case #selector(insertPictureAction(_:)), #selector(insertStarterAction(_:)):
            return canDraw && !canvas.isEditing
        case #selector(insertMermaidAction(_:)):
            return canDraw && !canvas.isEditing
                && clipboard.string(forType: .string).flatMap(MermaidIO.elements) != nil
        case #selector(editDrawingTextAction(_:)):
            return canDraw && board.labelled != nil
        case #selector(arrangeDrawingAction(_:)), #selector(lockDrawingsAction(_:)), #selector(saveShapeAction(_:)):
            return canDraw && count > 0
        case #selector(addLinkedShapeAction(_:)):
            return canDraw && !canvas.isEditing && board.canAddLinked
        case #selector(rotateDrawingsAction(_:)):
            return canDraw && board.canRotate
        case #selector(straightenDrawingsAction(_:)):
            return canDraw && board.selected.contains { $0.angle != nil }
        case #selector(alignDrawingsAction(_:)), #selector(groupDrawingsAction(_:)):
            return canDraw && count > 1
        case #selector(ungroupDrawingsAction(_:)):
            return canDraw && board.selected.contains { $0.group != nil }
        case #selector(unlockDrawingsAction(_:)):
            return canDraw && board.elements.contains(where: \.isLocked)
        case #selector(toggleDrawingToolsAction(_:)):
            item.state = DocumentPreferences.drawingToolsVisible ? .on : .off
            return true
        default:
            return nil
        }
    }

    // MARK: clipboard

    /// Copies the selected drawings: losslessly for Arbor, as a picture
    /// and as their words for everything else.
    func copyDrawings() -> Bool {
        let chosen = board.selectedWithContents
        guard !chosen.isEmpty, let data = try? JSONEncoder().encode(chosen) else { return false }
        let item = NSPasteboardItem()
        item.setData(data, forType: Self.drawingType)
        let assets = pictureBytes(chosen)
        if !assets.isEmpty, let data = try? JSONEncoder().encode(assets) {
            item.setData(data, forType: Self.drawingAssetsType)
        }
        let words = chosen.compactMap(\.text).joined(separator: "\n")
        if !words.isEmpty { item.setString(words, forType: .string) }
        if let image = drawingImage(chosen) { item.setData(image, forType: .png) }
        clipboard.clearContents()
        clipboard.writeObjects([item])
        return true
    }

    /// The stored files behind the pictures among `elements`.
    func pictureBytes(_ elements: [DrawElement]) -> [String: Data] {
        guard let document = document as? MapDocument else { return [:] }
        return Dictionary(
            Set(elements.compactMap(\.asset)).compactMap { name in
                document.assetData(name).map { (name, $0) }
            }, uniquingKeysWith: { first, _ in first })
    }

    /// A 2× PNG of `elements` on a clear background.
    private func drawingImage(_ elements: [DrawElement]) -> Data? {
        let placed = DrawingPlacement.place(
            elements, pictures: { [pictures = canvas.scene?.pictures ?? [:]] in pictures[$0] },
            nodeFrames: { _ in nil })
        let bounds = placed.reduce(CGRect.null) { $0.union($1.paintBounds) }.integral
        guard !bounds.isNull, bounds.width < 8000, bounds.height < 8000,
            let context = CGContext(
                data: nil, width: Int(bounds.width * 2), height: Int(bounds.height * 2),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: bounds.height * 2)
        context.scaleBy(x: 2, y: -2)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        for drawing in placed { SketchRenderer.draw(drawing, variant: .light, in: context) }
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// Pastes drawings (ours or copied from Excalidraw) under the pointer,
    /// else mid-canvas.
    func pasteDrawings() -> Bool {
        guard let item = clipboard.pasteboardItems?.first else { return false }
        let own = item.data(forType: Self.drawingType).flatMap {
            try? JSONDecoder().decode([DrawElement].self, from: $0)
        }
        let text = item.string(forType: .string)
        if own == nil, let diagram = text.flatMap(MermaidIO.elements) {
            insertMermaid(diagram)
            return true
        }
        guard let elements = own ?? text.flatMap(ExcalidrawIO.pastedElements).map(SketchText.settled) else {
            return false
        }
        if store?.isReadOnly == false, let document = document as? MapDocument {
            // Pictures may come from another document: bring their files along.
            let files = item.data(forType: Self.drawingAssetsType).flatMap {
                try? JSONDecoder().decode([String: Data].self, from: $0)
            }
            let foreign = own == nil ? text.map { ExcalidrawIO.pictures(in: Data($0.utf8)) } : nil
            document.addPictures(files ?? foreign ?? [:])
        }
        insertDrawings(elements, name: "Paste Drawing")
        return true
    }

    /// A whole diagram arrives at once, so the view shows all of it.
    private func insertMermaid(_ elements: [DrawElement]) {
        guard store?.isReadOnly == false else { return }
        insertDrawings(SketchText.settled(elements), name: "Insert Mermaid Diagram")
        canvas.zoomToSelection(padding: 60, animated: true)
        board.select([])
    }

    /// Draw ▸ Insert Diagram ▸ Mermaid from Clipboard (F-DRW-16).
    @objc func insertMermaidAction(_ sender: Any?) {
        if let diagram = clipboard.string(forType: .string).flatMap(MermaidIO.elements) { insertMermaid(diagram) }
    }

    func insertDrawings(_ elements: [DrawElement], name: String, around point: CGPoint? = nil) {
        let bounds = elements.reduce(CGRect.null) { $0.union($1.bounds) }
        guard !bounds.isNull else { return }
        var spot = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        if let window, window.isKeyWindow {
            let pointer = canvas.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if canvas.bounds.insetBy(dx: 40, dy: 40).contains(pointer) { spot = pointer }
        }
        let center = point ?? pastePoint ?? canvas.camera.modelPoint(for: spot)
        board.insert(
            elements.copies(
                of: Set(elements.map(\.id)), x: center.x - bounds.midX, y: center.y - bounds.midY),
            name: name)
    }

    /// Select All means the half of the document being worked on.
    func selectAllDrawings() -> Bool {
        guard canvas.selection.isEmpty, !board.elements.isEmpty,
            !board.selection.isEmpty || canvas.scene?.nodes.isEmpty != false
        else { return false }
        board.selectAll()
        return true
    }
}

extension AppDelegate {
    /// File ▸ New Diagram: a blank page for drawing, without the
    /// mind map's "Central Idea".
    @objc func newDiagramAction(_ sender: Any?) {
        let controller = NSDocumentController.shared
        do {
            let document = try controller.makeUntitledDocument(ofType: AppIdentity.documentUTI)
            (document as? MapDocument)?.startsAsDiagram = true
            controller.addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
        } catch {
            NSApp.presentError(error)
        }
    }
}

extension DocumentWindowController {
    /// The point nearest the middle of the view where something new
    /// of `size`, such as a root, fits
    /// without covering a drawing or a node; the space below everything
    /// when the view is full.
    func clearSpotInView(for size: CGSize = CGSize(width: 200, height: 80)) -> CGPoint {
        let camera = canvas.camera
        var taken = canvas.scene?.nodes.values.map(\.frame) ?? []
        taken += canvas.scene?.drawings.map(\.paintBounds) ?? []
        // Kept clear of the edges and the floating palette.
        var view = canvas.bounds.insetBy(dx: 110, dy: 60)
        view.origin.y += 40
        view.size.height -= 40
        let middle = CGPoint(x: view.midX, y: view.midY)
        var best: (point: CGPoint, distance: CGFloat)?
        for x in stride(from: view.minX, through: max(view.minX, view.maxX), by: 20) {
            for y in stride(from: view.minY, through: max(view.minY, view.maxY), by: 20) {
                let point = camera.modelPoint(for: CGPoint(x: x, y: y))
                let frame = CGRect(
                    x: point.x - size.width / 2, y: point.y - size.height / 2,
                    width: size.width, height: size.height)
                guard !taken.contains(where: { $0.intersects(frame) }) else { continue }
                let distance = hypot(x - middle.x, y - middle.y)
                if distance < best?.distance ?? .infinity { best = (point, distance) }
            }
        }
        if let best { return best.point }
        let all = taken.reduce(CGRect.null) { $0.union($1) }
        return CGPoint(x: all.midX, y: all.maxY + size.height)
    }
}
