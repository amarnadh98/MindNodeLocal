import AppKit
import MapCore
import MapRender
import Testing

@testable import CanvasKit

/// The drawing board through the canvas's real mouse and key handling
/// (ADR-0049).
@MainActor
final class BoardHarness {
    let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800))
    let window: NSWindow
    var model: MapModel
    var commands: [MapCommand] = []
    var board: DrawingBoard { view.board }

    init(_ model: MapModel = MapModel(theme: ThemeSelection(id: "paper"))) {
        self.model = model
        window = NSWindow(
            contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view)
        rebuild()
        board.onCommand = { [unowned self] command in
            commands.append(command)
            try? command.apply(to: &self.model)
            rebuild()
        }
    }

    func rebuild() {
        view.dragModel = model
        view.setScene(
            SceneGeometry.build(model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer),
            animated: false)
    }

    func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1, _ flags: NSEvent.ModifierFlags)
        -> NSEvent
    {
        NSEvent.mouseEvent(
            with: type, location: view.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: flags,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: clicks, pressure: 1)!
    }

    func click(_ x: CGFloat, _ y: CGFloat, clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: event(.leftMouseDown, x, y, clicks: clicks, flags))
        view.mouseUp(with: event(.leftMouseUp, x, y, clicks: clicks, flags))
    }

    func drag(_ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat), _ flags: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: event(.leftMouseDown, from.0, from.1, flags))
        for step in 1...5 {
            let part = CGFloat(step) / 5
            view.mouseDragged(
                with: event(
                    .leftMouseDragged, from.0 + (to.0 - from.0) * part, from.1 + (to.1 - from.1) * part, flags))
        }
        view.mouseUp(with: event(.leftMouseUp, to.0, to.1, flags))
    }

    func key(_ characters: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        if !view.performKeyEquivalent(with: event) { view.keyDown(with: event) }
    }

    var elements: [DrawElement] { model.drawings ?? [] }
}

@MainActor
struct DrawingBoardTests {
    /// All of a large diagram gets one frame; part of it shows what is picked.
    @Test func aPenStrokeKeepsEveryPointItIsGiven() throws {
        let harness = BoardHarness()
        harness.board.setTool(.pen)
        // Already before the press: what follows it closely must not merge.
        #expect(!NSEvent.isMouseCoalescingEnabled)
        harness.view.mouseDown(with: harness.event(.leftMouseDown, 100, 100, []))
        harness.board.ink(
            along: (1...20).map { CGPoint(x: 100 + CGFloat($0) * 10, y: $0.isMultiple(of: 2) ? 100 : 160) })
        harness.view.mouseUp(with: harness.event(.leftMouseUp, 300, 100, []))
        harness.board.setTool(.select)
        #expect(NSEvent.isMouseCoalescingEnabled)
        let stroke = try #require(harness.model.drawings?.first)
        #expect(stroke.points?.count == 21)
        #expect(stroke.height == 60)
    }

    @Test func aWholeLargeSelectionIsOneFrame() {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = (0..<80).map {
            DrawElement(
                id: "d\($0)", kind: .rectangle, x: Double($0 % 10) * 60, y: Double($0 / 10) * 60, width: 40,
                height: 40, seed: 1)
        }
        let board = BoardHarness(model).board
        board.selectAll()
        #expect(!board.outlinesEach(board.selectedPlaced))
        board.select(Set((0..<70).map { "d\($0)" }))
        #expect(board.outlinesEach(board.selectedPlaced))
        board.select(["d0"])
        #expect(board.outlinesEach(board.selectedPlaced))
    }

    @Test func aLetterPicksTheToolAndADragDrawsOneUndoableShape() throws {
        let harness = BoardHarness()
        harness.key("r")
        #expect(harness.board.tool == .shape(.rectangle))
        harness.drag((100, 100), (260, 180))
        let shape = try #require(harness.elements.first)
        #expect(shape.frame == CGRect(x: 100, y: 100, width: 160, height: 80))
        #expect(harness.commands.count == 1)
        #expect(harness.board.tool == .select)
        #expect(harness.board.selection == [shape.id])
    }

    @Test func aPlainClickDropsADefaultSizedShape() throws {
        let harness = BoardHarness()
        harness.board.setTool(.shape(.diamond))
        harness.click(300, 300)
        let shape = try #require(harness.elements.first)
        #expect(shape.frame.midX == 300 && shape.frame.midY == 300 && shape.width > 100)
    }

    @Test func aLockedToolStaysActive() {
        let harness = BoardHarness()
        harness.key("o", .shift)
        harness.drag((100, 100), (200, 200))
        harness.drag((300, 100), (400, 200))
        #expect(harness.elements.count == 2)
        #expect(harness.board.tool == .shape(.ellipse))
    }

    private func pair() -> BoardHarness {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = [
            DrawElement(
                id: "a", kind: .rectangle, x: 100, y: 100, width: 120, height: 80, style: DrawStyle(fill: "blue")),
            DrawElement(id: "b", kind: .ellipse, x: 500, y: 100, width: 120, height: 80, style: DrawStyle(fill: "red")),
        ]
        return BoardHarness(model)
    }

    @Test func arrowsAttachAndFollowWhatTheyPointAt() throws {
        let harness = pair()
        harness.key("a")
        harness.drag((160, 140), (560, 140))
        let arrow = try #require(harness.elements.last)
        #expect(arrow.start?.target == "a" && arrow.end?.target == "b")
        harness.board.select([])
        harness.drag((560, 140), (560, 440), .command)
        let placed = try #require(harness.board.placedDrawing(arrow.id))
        #expect(placed.element.cgPoints.last!.y > 350)
        #expect(harness.elements.last?.end?.target == "b")
    }

    @Test func deletingATargetLeavesTheArrowWhereItWas() throws {
        let harness = pair()
        harness.key("a")
        harness.drag((160, 140), (560, 140))
        let before = try #require(harness.board.placed.last?.element.cgPoints)
        harness.board.select(["b"])
        harness.key("\u{7f}", code: 51)
        #expect(harness.elements.count == 2)
        #expect(harness.elements.last?.end == nil)
        #expect(harness.elements.last?.cgPoints == before)
    }

    @Test func draggingSnapsToANeighbourAndOptionDuplicates() throws {
        let harness = pair()
        harness.drag((160, 140), (200, 143))
        #expect(harness.elements[0].frame.minY == 100)
        #expect(harness.elements[0].frame.minX == 140)
        harness.drag((200, 140), (200, 440), [.option, .command])
        #expect(harness.elements.count == 3)
        #expect(harness.elements[0].frame.minY == 100)
        #expect(harness.elements[2].frame.minY == 400)
    }

    @Test func cornerHandlesResize() {
        let harness = pair()
        harness.click(160, 140)
        harness.drag((224, 184), (324, 234))
        #expect(harness.elements[0].frame == CGRect(x: 100, y: 100, width: 220, height: 130))
    }

    @Test func marqueeArrowsEscapeAndGroups() {
        let harness = pair()
        harness.drag((50, 50), (700, 300))
        #expect(harness.board.selection == ["a", "b"])
        harness.board.group()
        harness.key("\u{f703}", code: 124, .shift)
        #expect(harness.elements.map(\.x) == [110, 510])
        harness.key("\u{1b}", code: 53)
        #expect(harness.board.selection.isEmpty)
        harness.click(170, 140)
        #expect(harness.board.selection == ["a", "b"])
    }

    @Test func returnEditsTheLabelAndEscapeCommitsOnce() throws {
        let harness = pair()
        harness.click(160, 140)
        harness.key("\r", code: 36)
        let editor = try #require(harness.view.subviews.compactMap { $0 as? DrawingTextView }.first)
        editor.insertText("Gateway", replacementRange: editor.selectedRange())
        editor.keyDown(
            with: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        #expect(harness.elements[0].text == "Gateway")
        #expect(harness.commands.count == 1)
        #expect(!harness.board.isEditingText)
        #expect(harness.window.firstResponder === harness.view)
    }

    @Test func aConnectorDotAddsALinkedShape() throws {
        let harness = pair()
        harness.click(160, 140)
        let dot = try #require(harness.board.connectors.first { $0.side.y == 1 })
        harness.click(dot.at.x, dot.at.y)
        #expect(harness.elements.count == 4)
        #expect(harness.elements[2].frame.minY > 200)
        #expect(harness.elements[3].start?.target == "a")
        #expect(harness.elements[3].end?.target == harness.elements[2].id)
        #expect(harness.board.isEditingText)
        #expect(harness.commands.count == 1)
    }

    @Test func aDiagramGrowsAndIsWalkedFromTheKeyboard() throws {
        let harness = pair()
        let board = harness.board
        func arrow(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: harness.window.windowNumber, context: nil, characters: "",
                    charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            return harness.view.performKeyEquivalent(with: event)
        }
        harness.window.makeFirstResponder(harness.view)
        // Nothing selected: the keys stay with the menus.
        board.select([])
        #expect(try !arrow(125, .command))

        board.select(["a"])
        #expect(try arrow(125, .command))
        let below = try #require(harness.elements.dropLast().last)
        #expect(harness.elements.count == 4 && below.frame.minY > 200)
        #expect(harness.elements.last?.start?.target == "a" && harness.elements.last?.end?.target == below.id)
        #expect(board.isEditingText && harness.commands.count == 1)
        harness.window.makeFirstResponder(harness.view)
        #expect(!board.isEditingText && board.selection == [below.id])

        #expect(try arrow(126, .option))
        #expect(board.selection == ["a"])
        #expect(try arrow(124, .option))
        #expect(board.selection == ["b"])
        // Nothing further that way: stay, and change nothing.
        #expect(try arrow(124, .option))
        #expect(board.selection == ["b"] && harness.commands.count == 1)

        // Several shapes have no one side to grow from.
        board.select(["a", "b"])
        #expect(!board.canAddLinked)
        #expect(try !arrow(125, .command))
    }

    @Test func theEraserRemovesWhatItSweepsInOneStep() {
        let harness = pair()
        harness.key("e")
        harness.drag((160, 60), (160, 300))
        #expect(harness.elements.map(\.id) == ["b"])
        #expect(harness.commands.count == 1)
    }

    @Test func nodesAndDrawingsAreNeverSelectedTogether() throws {
        var model = sceneModel()
        model.drawings = [DrawElement(id: "a", kind: .rectangle, x: 9000, y: 0, width: 50, height: 50)]
        let harness = BoardHarness(model)
        harness.board.select(["a"])
        harness.view.setSelection(["root"])
        #expect(harness.board.selection.isEmpty)
        harness.board.select(["a"])
        #expect(harness.view.selection.isEmpty)
        // A letter with a node selected renames it; it never picks a tool.
        harness.view.setSelection(["root"])
        harness.key("r")
        #expect(harness.board.tool == .select)
    }

    @Test func aRefusedEditPutsTheDrawingBack() {
        let harness = pair()
        harness.board.onCommand = { _ in }
        harness.drag((160, 140), (300, 500))
        #expect(harness.board.placedDrawing("a")?.frame.minX == 100)
    }

    /// Dragging one shape in a busy diagram stays far inside a frame.
    @Test func movingInALargeDiagramIsCheap() {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = (0..<400).map { index in
            DrawElement(
                id: "s\(index)", kind: .rectangle, x: Double(index % 20) * 200, y: Double(index / 20) * 140,
                width: 140, height: 80, text: "Service \(index)", style: DrawStyle(fill: "blue"))
        }
        let harness = BoardHarness(model)
        harness.view.mouseDown(with: harness.event(.leftMouseDown, 70, 40, []))
        let clock = ContinuousClock()
        let time = clock.measure {
            for step in 1...60 {
                harness.view.mouseDragged(
                    with: harness.event(.leftMouseDragged, 70 + CGFloat(step) * 3, 40 + CGFloat(step), []))
            }
        }
        harness.view.mouseUp(with: harness.event(.leftMouseUp, 250, 100, []))
        #expect(time / 60 < .milliseconds(16))
        print("drawing drag frame: \(time / 60)")
    }

    /// Ink touches only its own stroke, however full the page and however
    /// long the stroke.
    @Test func writingInALargeDiagramIsCheap() throws {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = (0..<1180).map { index in
            var element = DrawElement(
                id: "s\(index)", kind: index.isMultiple(of: 2) ? .rectangle : .arrow,
                x: Double(index % 40) * 200, y: Double(index / 40) * 140,
                width: 140, height: 80, text: "Service \(index)", style: DrawStyle(fill: "blue"))
            if element.kind == .arrow {
                element.setPoints([
                    ModelOffset(x: element.x, y: element.y), ModelOffset(x: element.x + 60, y: element.y),
                ])
                element.start = DrawBinding(target: "s\(index - 1)")
            }
            return element
        }
        let harness = BoardHarness(model)
        harness.board.setTool(.pen)
        harness.view.mouseDown(with: harness.event(.leftMouseDown, 70, 400, []))
        let clock = ContinuousClock()
        var times: [Duration] = []
        for step in 1...1000 {
            let turn = CGFloat(step) / 12
            let point = CGPoint(x: 100 + CGFloat(step) * 0.8, y: 400 + sin(turn) * 60)
            times.append(clock.measure { harness.board.ink(along: [point]) })
        }
        let (early, late) = (times[1..<101].reduce(.zero, +) / 100, times[900...].reduce(.zero, +) / 100)
        print("ink frame: \(early) early, \(late) after 1000 points")
        #expect(late < .milliseconds(8))
        let release = clock.measure {
            harness.view.mouseUp(with: harness.event(.leftMouseUp, 900, 400, []))
        }
        print("ink release: \(release)")
        #expect(harness.board.placedDrawing(try #require(harness.model.drawings?.last?.id)) != nil)
        #expect(harness.model.drawings?.count == 1181)
    }

    /// A filled outline is an area: it takes clicks anywhere inside, and
    /// what comes after it lies on top.
    @Test func aFilledOutlineActsLikeAShape() {
        var loop = DrawElement(id: "loop", kind: .line, style: DrawStyle(fill: "blue"), seed: 1)
        loop.setPoints(
            [(100, 100), (400, 100), (400, 400), (100, 400), (100, 100)].map { ModelOffset(x: $0.0, y: $0.1) })
        let badge = DrawElement(
            id: "badge", kind: .ellipse, x: 150, y: 150, width: 60, height: 60, style: DrawStyle(fill: "red"), seed: 1)
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = [loop, badge]
        let harness = BoardHarness(model)
        #expect(harness.board.hit(CGPoint(x: 300, y: 300), front: false)?.element.id == "loop")
        #expect(harness.board.hit(CGPoint(x: 180, y: 180), front: false)?.element.id == "badge")
        #expect(harness.board.hit(CGPoint(x: 100, y: 300), front: true) == nil)
        #expect(harness.view.scene?.drawingsBehind.map(\.element.id) == ["loop", "badge"])
    }
}
