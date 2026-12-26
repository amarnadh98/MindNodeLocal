import AppKit
import CanvasKit
import MapCore
import Testing

@testable import Arbor

/// Right-click menus, copied styles, shape changes and starter diagrams
/// (SPEC §6.2, F-DRW-11…13).
@MainActor
struct ContextMenuTests {
    private func show(_ model: MapModel?) throws -> (MapDocument, DocumentWindowController) {
        let document = MapDocument()
        if let model { document.adoptImportedModel(model) } else { document.startsAsDiagram = true }
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        controller.clipboard = NSPasteboard.withUniqueName()
        if NSApp.mainMenu == nil { NSApp.mainMenu = (NSApp.delegate as? AppDelegate)?.buildMenu() }
        StyleClipboard.shared.content = nil
        return (document, controller)
    }

    private func box(_ id: String, x: Double, kind: DrawElement.Kind = .rectangle) -> DrawElement {
        DrawElement(
            id: id, kind: kind, x: x, y: 0, width: 120, height: 70, text: id,
            style: DrawStyle(fill: "blue"), seed: 1)
    }

    private func menu(_ controller: DocumentWindowController, at model: CGPoint) throws -> NSMenu {
        try #require(controller.canvas.contextMenu(at: controller.canvas.camera.screenPoint(for: model)))
    }

    private func titles(_ menu: NSMenu) -> [String] { menu.items.filter { !$0.isSeparatorItem }.map(\.title) }

    @Test func aNodeIsSelectedAndGetsItsCommands() throws {
        let (document, controller) = try show(FocusFindFixtures.model())
        defer { document.close() }
        let frame = try #require(controller.canvas.scene?.nodes["b"]?.frame)
        let menu = try menu(controller, at: CGPoint(x: frame.midX, y: frame.midY))
        #expect(controller.canvas.selection == ["b"])
        let names = titles(menu)
        for name in ["Edit Title", "Add Child", "Tags…", "Copy Style", "Cut", "Copy", "Paste", "Delete"] {
            #expect(names.contains(name), "\(name) is missing")
        }
        #expect(!names.contains("Paste Style"), "nothing copied yet")
        #expect(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
        #expect(menu.items.last?.isSeparatorItem == false)
    }

    /// Beside another pane the canvas sits in a flipped split view.
    @Test func aRightClickKnowsTheToolsFromTheCanvasInEveryLayout() throws {
        let document = MapDocument()
        document.startsAsDiagram = true
        document.makeWindowControllers()
        defer { document.close() }
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        let canvas = controller.canvas
        func hasMenu(_ x: CGFloat, _ y: CGFloat) throws -> Bool {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .rightMouseDown, location: canvas.convert(CGPoint(x: x, y: y), to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: controller.window?.windowNumber ?? 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return canvas.menu(for: event) != nil
        }
        for mode in [ViewMode.map, .sideBySide] {
            controller.applyViewMode(mode)
            controller.window?.layoutIfNeeded()
            let tools = try #require(controller.drawingChrome.palette?.frame)
            #expect(try !hasMenu(tools.minX + 12, tools.midY), "\(mode): on the tools")
            #expect(try hasMenu(tools.minX + 12, canvas.bounds.maxY - tools.midY), "\(mode): on the canvas")
        }
    }

    @Test func aMultiSelectionSurvivesARightClickInsideIt() throws {
        let (document, controller) = try show(nil)
        defer { document.close() }
        controller.board.insert([box("a", x: 0), box("b", x: 200)], name: "Add")
        let menu = try menu(controller, at: CGPoint(x: 60, y: 35))
        #expect(controller.board.selection == ["a", "b"])
        #expect(titles(menu).contains("Align") && titles(menu).contains("Group"))
        #expect(titles(menu).contains("Change Shape"))
        // … and one elsewhere clears it.
        let empty = try self.menu(controller, at: CGPoint(x: 60, y: 160))
        #expect(controller.board.selection.isEmpty)
        #expect(titles(empty).prefix(2) == ["New Root Here", "Paste"])
        #expect(titles(empty).contains("Insert Diagram"))
    }

    @Test func pasteFromTheMenuLandsWhereTheClickWas() throws {
        let (document, controller) = try show(nil)
        defer { document.close() }
        controller.board.insert([box("a", x: 0)], name: "Add")
        #expect(controller.copyDrawings())
        let menu = try menu(controller, at: CGPoint(x: 60, y: 160))
        controller.pasteHereAction(try #require(menu.items.first { $0.title == "Paste" }))
        let pasted = try #require(document.model.drawings?.last)
        #expect(abs(pasted.x + pasted.width / 2 - 60) < 1 && abs(pasted.y + pasted.height / 2 - 160) < 1)
    }

    @Test func aBoxBecomesADatabaseAndKeepsItsArrows() throws {
        let (document, controller) = try show(nil)
        defer { document.close() }
        var arrow = DrawElement(
            id: "arrow", kind: .arrow, seed: 2, start: DrawBinding(target: "a"), end: DrawBinding(target: "b"))
        arrow.setPoints([ModelOffset(x: 60, y: 35), ModelOffset(x: 260, y: 35)])
        controller.board.insert([box("a", x: 0), box("b", x: 200), arrow], name: "Add")
        controller.board.select(["b"])
        let item = NSMenuItem()
        item.tag = try #require(DrawElement.Kind.interchangeable.firstIndex(of: .cylinder))
        controller.changeDrawingShapeAction(item)
        let after = try #require(document.model.drawings)
        #expect(after.map(\.kind) == [.rectangle, .cylinder, .arrow])
        #expect(after[1].text == "b" && after[2].end?.target == "b")
        #expect(document.undoManager?.undoActionName == "Change Shape")
    }

    @Test func drawingStylesCopyBetweenShapes() throws {
        let (document, controller) = try show(nil)
        defer { document.close() }
        var fancy = box("a", x: 0)
        fancy.style = DrawStyle(stroke: "red", fill: "yellow", dash: .dashed, startHead: .dot)
        var arrow = DrawElement(id: "arrow", kind: .arrow, seed: 2)
        arrow.setPoints([ModelOffset(x: 0, y: 200), ModelOffset(x: 200, y: 200)])
        controller.board.insert([fancy, box("b", x: 200), arrow], name: "Add")
        controller.board.select(["a"])
        controller.copyStyleAction(nil)
        controller.board.select(["b", "arrow"])
        controller.pasteStyleAction(nil)
        let after = try #require(document.model.drawings)
        #expect(after[1].style.dash == .dashed && after[1].style.startHead == .none)
        #expect(after[1].style.fill == "yellow" && after[1].style.stroke == "red")
        #expect(after[2].style.stroke == "red" && after[2].style.fill == nil)
        #expect(after[2].style.startHead == .none && after[2].style.endHead == .arrow)
    }

    @Test func nodeStylesCopyExactlyAndUndoInOneStep() throws {
        var model = FocusFindFixtures.model()
        model.nodes["a"]?.style = NodeStylePatch(fill: "#FF0000")
        model.nodes["b"]?.style = NodeStylePatch(borderWidth: 4)
        let (document, controller) = try show(model)
        defer { document.close() }
        controller.canvas.setSelection(["a"])
        controller.copyStyleAction(nil)
        controller.canvas.setSelection(["b"])
        controller.pasteStyleAction(nil)
        #expect(document.model.nodes["b"]?.style == NodeStylePatch(fill: "#FF0000"))
        document.undoManager?.undo()
        #expect(document.model.nodes["b"]?.style == NodeStylePatch(borderWidth: 4))
        // An unstyled source gives the look back to the theme.
        controller.canvas.setSelection(["b1"])
        controller.copyStyleAction(nil)
        controller.canvas.setSelection(["a"])
        controller.pasteStyleAction(nil)
        #expect((document.model.nodes["a"]?.style ?? NodeStylePatch()) == NodeStylePatch())
    }

    @Test(arguments: DiagramStarter.all)
    func startersAreWellFormed(starter: DiagramStarter) throws {
        let (document, controller) = try show(nil)
        defer { document.close() }
        #expect(controller.drawingChrome.starters?.isHidden == false)
        controller.insertStarter(starter)
        #expect(controller.drawingChrome.starters?.isHidden == true)
        let drawings = try #require(document.model.drawings)
        #expect(drawings.count == starter.elements.count)
        let ids = Set(drawings.map(\.id))
        #expect(ids.count == drawings.count)
        for binding in drawings.flatMap({ [$0.start, $0.end] }).compactMap(\.self) {
            #expect(ids.contains(binding.target))
        }
        // No two shapes overlap.
        let shapes = drawings.filter { $0.kind.isShape && $0.kind != .frame }
        for (index, one) in shapes.enumerated() {
            for other in shapes[(index + 1)...] {
                let first = CGRect(x: one.x, y: one.y, width: one.width, height: one.height)
                let second = CGRect(x: other.x, y: other.y, width: other.width, height: other.height)
                #expect(!first.intersects(second), "\(one.text ?? "") covers \(other.text ?? "")")
            }
        }
        document.undoManager?.undo()
        #expect(document.model.drawings == nil)
    }
}
