import AppKit
import CanvasKit
import MapCore
import MapIO
import Testing

@testable import Arbor

/// The hand-drawn half of a document in a real window (ADR-0049).
@MainActor
struct DrawingDocumentTests {
    private func makeDiagram() throws -> (document: MapDocument, controller: DocumentWindowController) {
        let document = MapDocument()
        document.startsAsDiagram = true
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        controller.clipboard = NSPasteboard.withUniqueName()
        return (document, controller)
    }

    private func box(_ id: String, x: Double = 0) -> DrawElement {
        DrawElement(id: id, kind: .rectangle, x: x, y: 0, width: 100, height: 60, text: id, seed: 1)
    }

    @Test func aDiagramOpensBlankWithItsTools() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        #expect(document.model.nodes.isEmpty)
        #expect(controller.drawingChrome.palette?.isHidden == false)
        controller.board.insert([box("a"), box("b", x: 200)], name: "Add")
        #expect(document.model.drawings?.count == 2)
        #expect(controller.makeStatusBarSnapshot().summaryText == "2 drawings")
    }

    @Test func theStylePanelKeepsClearOfTheSelection() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        let canvas = controller.canvas
        let left = canvas.camera.modelPoint(for: CGPoint(x: 40, y: 200))
        let right = canvas.camera.modelPoint(for: CGPoint(x: canvas.bounds.maxX - 140, y: 200))
        var (one, two) = (box("a", x: left.x), box("b", x: right.x))
        (one.y, two.y) = (left.y, right.y)
        controller.board.insert([one, two], name: "Add")
        let panel = try #require(controller.drawingChrome.stylePanel)
        controller.board.select(["a"])
        #expect(!panel.isHidden && panel.frame.minX > canvas.bounds.midX)
        // The minimap shares that side: the panel stops above it.
        let minimap = try #require(controller.minimap)
        minimap.isHidden = false
        controller.drawingChrome.minimapDidChange()
        #expect(!panel.frame.intersects(minimap.frame))
        controller.board.select(["b"])
        #expect(panel.frame.maxX < canvas.bounds.midX)
    }

    /// Moves that pile up while the app is busy are all drawn, and the
    /// release behind them still arrives as an event of its own.
    @Test func aQuickPenStrokeKeepsTheMovesThatWereWaiting() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        let canvas = controller.canvas
        let window = try #require(canvas.window)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        controller.board.setTool(.pen)
        canvas.mouseDown(with: try event(.leftMouseDown, 200, 200))
        for step in 2...20 {
            window.postEvent(
                try event(.leftMouseDragged, 200 + CGFloat(step) * 10, step.isMultiple(of: 2) ? 200 : 260),
                atStart: false)
        }
        window.postEvent(try event(.leftMouseUp, 400, 200), atStart: false)
        canvas.mouseDragged(with: try event(.leftMouseDragged, 210, 260))
        let release = window.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast, inMode: .eventTracking, dequeue: true)
        #expect(release?.type == .leftMouseUp)
        canvas.mouseUp(with: try event(.leftMouseUp, 400, 200))
        #expect(document.model.drawings?.first?.points?.count == 21)
    }

    @Test func aClosedLineCanBeFilledAndOnlyFilledThingsLoseTheirOutline() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        let board = controller.board
        var loop = DrawElement(id: "loop", kind: .line, style: DrawStyle(fill: "blue"), seed: 1)
        loop.setPoints([(0, 0), (90, 0), (90, 80), (0, 0)].map { ModelOffset(x: $0.0, y: $0.1) })
        var arrow = DrawElement(id: "arrow", kind: .arrow, seed: 1)
        arrow.setPoints([ModelOffset(x: 200, y: 0), ModelOffset(x: 300, y: 0)])
        board.insert([loop, arrow], name: "Add")
        func stroke(_ id: String) -> String? { document.model.drawings?.first { $0.id == id }?.style.stroke }
        let model = DrawingModel()
        model.board = board
        board.select(["arrow"])
        model.refresh()
        #expect(!model.hasFill && !model.canDropOutline)
        board.select(["loop"])
        model.refresh()
        #expect(model.hasFill && model.canDropOutline)
        board.select(["loop", "arrow"])
        board.restyle { $0.stroke = DrawStyle.noStroke }
        #expect(stroke("loop") == DrawStyle.noStroke && stroke("arrow") == "ink")
        #expect(board.style.hasStroke)
        let borderless = try #require(document.model.drawings?.first { $0.id == "loop" })
        board.select(["arrow"])
        board.adoptLook(of: borderless)
        #expect(stroke("arrow") == "ink" && board.style.hasStroke)
        // Without its fill the outline comes back, and Fill stays on offer.
        board.select(["loop"])
        board.restyle { $0.fill = nil }
        model.refresh()
        #expect(stroke("loop") == "ink" && model.hasFill)
    }

    @Test func undoNeverLeavesAnEmptyView() async throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        let canvas = controller.canvas
        // One run-loop pass would merge both inserts into one step.
        document.undoManager?.groupsByEvent = false
        controller.board.insert([box("near")], name: "Add")
        try await Task.sleep(for: .milliseconds(50))
        controller.board.insert([box("far", x: 9_000)], name: "Add")
        try await Task.sleep(for: .milliseconds(50))
        canvas.camera.origin = CGPoint(x: 8_800, y: -200)
        func sees(_ id: String) -> Bool {
            let view = canvas.cameraDestination.visibleRect(viewportSize: canvas.bounds.size)
            return canvas.scene?.drawings.first { $0.element.id == id }.map { view.intersects($0.frame) } ?? false
        }
        #expect(sees("far") && !sees("near"))
        document.undoManager?.undo()
        // Where the view is headed: it glides there, and not at all while
        // the display sleeps.
        for _ in 0..<40 where !sees("near") { try await Task.sleep(for: .milliseconds(50)) }
        #expect(canvas.scene?.drawings.count == 1 && sees("near"))
    }

    @Test func aNewRootLandsInClearSpaceInView() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        let middle = controller.canvas.camera.modelPoint(
            for: CGPoint(x: controller.canvas.bounds.midX, y: controller.canvas.bounds.midY))
        controller.board.insert([box("a", x: middle.x - 50)], name: "Add")
        controller.addRootAction(nil)
        let scene = try #require(controller.canvas.scene)
        let root = try #require(scene.nodes.values.first?.frame)
        let view = controller.canvas.camera.visibleRect(viewportSize: controller.canvas.bounds.size)
        #expect(view.contains(root))
        #expect(!scene.drawings.contains { $0.paintBounds.intersects(root) })
    }

    /// Detached where a drawing already is, a branch settles beside it.
    @Test func aDetachedBranchLandsClearOfDrawings() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        document.undoManager?.groupsByEvent = false
        func step(_ work: () throws -> Void) rethrows {
            document.undoManager?.beginUndoGrouping()
            defer { document.undoManager?.endUndoGrouping() }
            try work()
        }
        try step {
            try document.store.perform(.addRoot(index: nil, node: Node(id: "r", title: NodeTitle(text: "Root"))))
            for id in ["a", "b"] {
                try document.store.perform(
                    .addChild(parent: "r", index: nil, node: Node(id: id, title: NodeTitle(text: id))))
            }
        }
        // Where it lands with nothing in the way.
        controller.canvas.setSelection(["b"])
        step { controller.detachAction(nil) }
        let landing = try #require(controller.canvas.scene?.nodes["b"]?.frame)
        document.undoManager?.undo()
        let home = try #require(controller.canvas.scene?.nodes["b"]?.frame)
        try #require(!home.intersects(landing.insetBy(dx: -10, dy: -10)))

        var drawn = box("d")
        (drawn.x, drawn.y) = (landing.minX, landing.minY)
        (drawn.width, drawn.height) = (landing.width, landing.height)
        step { controller.board.insert([drawn], name: "Add") }
        controller.canvas.setSelection(["b"])
        step { controller.detachAction(nil) }
        let scene = try #require(controller.canvas.scene)
        let moved = try #require(scene.nodes["b"]?.frame)
        #expect(document.model.nodes["b"]?.parent == nil)
        #expect(!scene.drawings.contains { $0.paintBounds.intersects(moved) })
        #expect(!scene.nodes.contains { $0.key != "b" && $0.value.frame.intersects(moved) })
        // One undo puts it back.
        document.undoManager?.undo()
        #expect(document.model.nodes["b"]?.parent == "r")
        #expect(document.model.nodes["b"]?.offset == nil)
    }

    /// macOS brings windows back at launch without `showWindow`.
    @Test func aRestoredWindowShowsItsContent() throws {
        let document = MapDocument()
        document.startsAsDiagram = true
        defer { document.close() }
        try document.store.perform(.setDrawings([box("a")], name: "Add"))
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        #expect(controller.canvas.scene == nil)
        controller.windowWasRestored()
        #expect(controller.canvas.scene?.drawings.count == 1)
    }

    @Test func openRecentListsFilesAndTellsNamesakesApart() {
        let menu = NSMenu()
        RecentDocumentsMenu.shared.fill(
            menu, with: ["/one/Plan.arbor", "/two/Plan.arbor", "/two/Notes.arbor"].map { URL(filePath: $0) })
        let titles = menu.items.map(\.title)
        #expect(titles[0].hasSuffix("— one") && titles[1].hasSuffix("— two"))
        #expect(!titles[2].contains("—"))
        #expect(titles.last == "Clear Menu")
    }

    @Test func aPinnedAppearanceCoversTheWholeWindow() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        try document.store.perform(.setAppearance(mode: .light))
        #expect(controller.window?.appearance?.name == .aqua)
        try document.store.perform(.setAppearance(mode: .dark))
        #expect(controller.window?.appearance?.name == .darkAqua)
        try document.store.perform(.setAppearance(mode: .auto))
        #expect(controller.window?.appearance == nil)
    }

    @Test func menuActionsAreUndoable() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        document.undoManager?.groupsByEvent = false
        controller.board.insert([box("a"), box("b", x: 200)], name: "Add")
        controller.board.selectAll()
        controller.groupDrawingsAction(nil)
        let group = document.model.drawings?.first?.group
        #expect(group != nil && document.model.drawings?.allSatisfy { $0.group == group } == true)
        document.undoManager?.undo()
        #expect(document.model.drawings?.allSatisfy { $0.group == nil } == true)
    }

    @Test func copyPasteKeepsTheShapeAndTakesExcalidrawToo() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        controller.board.insert([box("a")], name: "Add")
        controller.board.select(["a"])
        #expect(controller.copyDrawings())
        #expect(controller.clipboard.string(forType: .string) == "a")
        #expect(controller.pasteDrawings())
        #expect(document.model.drawings?.count == 2)

        let foreign = try ExcalidrawIO.exportDocument([box("x"), box("y", x: 300)])
        controller.clipboard.clearContents()
        controller.clipboard.setString(String(decoding: foreign, as: UTF8.self), forType: .string)
        #expect(controller.pasteDrawings())
        #expect(document.model.drawings?.count == 4)
    }

    @Test func pastedMermaidBecomesADiagramInOneStep() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        let item = NSMenuItem()
        item.action = #selector(DocumentWindowController.insertMermaidAction(_:))
        controller.clipboard.clearContents()
        controller.clipboard.setString("just words", forType: .string)
        #expect(!controller.validateMenuItem(item))
        #expect(!controller.pasteDrawings())

        controller.clipboard.clearContents()
        controller.clipboard.setString("flowchart LR\nweb[Web app] -->|asks| db[(Data)]", forType: .string)
        #expect(controller.validateMenuItem(item))
        #expect(controller.pasteDrawings())
        let drawings = document.model.drawings ?? []
        #expect(Set(drawings.map(\.kind)) == [.rectangle, .cylinder, .arrow])
        let arrow = try #require(drawings.first { $0.kind == .arrow })
        // Copies get ids of their own; the arrow follows its shapes.
        #expect(drawings.contains { $0.id == arrow.start?.target && $0.text == "Web app" })
        document.undoManager?.undo()
        #expect(document.model.drawings?.isEmpty != false)
    }

    @Test func readOnlyDocumentsOnlyLook() throws {
        let (document, controller) = try makeDiagram()
        defer { document.close() }
        document.store.isReadOnly = true
        controller.drawingChrome.refresh()
        #expect(controller.drawingChrome.palette?.isHidden == true)
        controller.board.setTool(.arrow)
        #expect(controller.board.tool == .select)
    }

    @Test func anImportedDiagramIsNamedAfterItsFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Payments.excalidraw")
        let shape = #"{"id":"a","type":"rectangle","x":0,"y":0,"width":90,"height":60}"#
        try Data(#"{"type":"excalidraw","version":2,"elements":[\#(shape)]}"#.utf8).write(to: url)
        let document = MapDocument()
        defer { document.close() }
        try document.read(from: url, ofType: "com.excalidraw.scene")
        #expect(document.model.drawings?.count == 1)
        #expect(document.displayName == "Payments")
        // Also after a relaunch, from the draft kept for it.
        let draft = folder.appendingPathComponent("draft.arbor")
        try document.writeSafely(to: draft, ofType: AppIdentity.documentUTI, for: .autosaveElsewhereOperation)
        let restored = MapDocument()
        defer { restored.close() }
        try restored.read(from: draft, ofType: AppIdentity.documentUTI)
        #expect(restored.displayName == "Payments")
    }

    @Test func excalidrawExportCarriesTheMindMap() throws {
        var model = MapModel.emptyDocument()
        model.nodes["r"] = Node(id: "r", title: NodeTitle(text: "Root"))
        var child = Node(id: "c", title: NodeTitle(text: "Child"))
        child.parent = "r"
        model.nodes["c"] = child
        model.nodes["r"]?.children = ["c"]
        model.roots = ["r"]
        model.drawings = [box("a")]
        let data = try ExportCoordinator.exportData(
            choice: ExportChoice(formatID: "excalidraw"), model: model, scene: nil, selection: [],
            variant: .light, documentTitle: "t")
        let elements = try ExcalidrawIO.importElements(data)
        #expect(Set(elements.compactMap(\.text)) == ["Root", "Child", "a"])
        #expect(elements.contains { $0.kind == .line })
    }
}
