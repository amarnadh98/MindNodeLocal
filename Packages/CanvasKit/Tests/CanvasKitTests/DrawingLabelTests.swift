import AppKit
import MapCore
import MapRender
import Testing

@testable import CanvasKit

/// Words on arrows, and frames that hold their contents (F-DRW-4/8).
@MainActor
struct DrawingLabelTests {
    private func write(_ text: String, in harness: BoardHarness) {
        let editor = harness.view.subviews.compactMap { $0 as? DrawingTextView }.first
        #expect(editor != nil, "the label opens for typing")
        editor?.string = text
        harness.board.commitText()
    }

    private func drawArrow(_ harness: BoardHarness) {
        harness.key("a")
        harness.drag((200, 300), (600, 300))
    }

    @Test func doubleClickingAnArrowLabelsItInOneUndoStep() throws {
        let harness = BoardHarness()
        drawArrow(harness)
        let before = harness.commands.count
        // The middle, where the bend dot of a selected line sits.
        harness.click(400, 300)
        harness.click(400, 300, clicks: 2)
        write("HTTPS", in: harness)
        let arrow = try #require(harness.elements.first)
        #expect(arrow.text == "HTTPS" && arrow.points?.count == 2, "labelled, not bent")
        #expect(harness.commands.count == before + 1)
        #expect(harness.board.accessibilityElements.first?.accessibilityLabel()?.contains("HTTPS") == true)

        let placed = try #require(harness.board.placed.first)
        let box = try #require(placed.labelBox)
        #expect(abs(box.midX - placed.frame.midX) < 1 && placed.paintBounds.contains(box))
        let line = try #require(SketchRenderer.inks(for: placed, variant: .light).first)
        #expect(line.path.intersection(CGPath(rect: box, transform: nil)).isEmpty)
        #expect(
            !line.path.copy(strokingWithWidth: 2, lineCap: .butt, lineJoin: .miter, miterLimit: 1)
                .contains(CGPoint(x: box.midX, y: box.midY)))

        // It can still be bent, beside the words.
        let bend = DrawingGeometry.handles(for: [placed]).first { $0.handle == .bend(after: 0) }
        #expect(bend.map { box.contains($0.at) } == false)
    }

    @Test func returnOpensAndEmptyingRemovesTheLabel() {
        let harness = BoardHarness()
        drawArrow(harness)
        harness.key("\r", code: 36)
        write("publishes", in: harness)
        #expect(harness.elements.first?.text == "publishes")
        harness.key("\r", code: 36)
        write("", in: harness)
        #expect(harness.elements.count == 1 && harness.elements.first?.text == nil)
    }

    /// Long words push the outline while they are typed, not when done.
    @Test func aShapeGrowsAndShrinksWhileItIsTypedIn() throws {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = [
            DrawElement(id: "a", kind: .rectangle, x: 100, y: 200, width: 140, height: 60),
            DrawElement(id: "b", kind: .rectangle, x: 100, y: 500, width: 140, height: 60), link("k", "a", "b"),
        ]
        let harness = BoardHarness(model)
        harness.view.camera = Camera(origin: .zero, scale: 1)
        let board = harness.board
        board.select(["a"])
        board.editText(of: "a")
        let editor = try #require(harness.view.subviews.compactMap { $0 as? DrawingTextView }.first)
        func type(_ text: String) {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        }
        func shape() throws -> CGRect { try #require(board.placedDrawing("a")).frame }
        let arrow = try #require(board.placedDrawing("k")).frame

        let long = "Accepts orders, checks stock, takes the payment and tells the warehouse to ship"
        type(long)
        let grown = try shape()
        #expect(grown.height > 100 && abs(grown.midY - 230) < 0.01)
        #expect(grown.insetBy(dx: 0, dy: -2).contains(editor.frame), "the words stay inside")
        #expect(try #require(board.placedDrawing("k")).frame.minY > arrow.minY, "its arrow follows")
        #expect(harness.commands.isEmpty)

        // A new size for the words, mid-typing, is allowed for too.
        board.restyle { $0.fontSize *= 1.5 }
        let bigger = try shape()
        #expect(bigger.height > grown.height)
        board.restyle { $0.fontSize /= 1.5 }

        type("Orders")
        #expect(try shape().height == 60, "and shrinks back")
        type(long)
        harness.commands = []
        board.commitText()
        #expect(try shape() == grown && harness.elements[0].frame == grown, "no jump at the end")
        #expect(harness.commands.count == 1)
    }

    /// The words break into the same lines while typed as once drawn, so
    /// none is cut off and none jumps, in every face and at every zoom.
    @Test(arguments: [DrawStyle.Font.hand, .sans, .serif, .mono])
    func typedLinesBreakWhereTheDrawnOnesDo(font: DrawStyle.Font) throws {
        let texts = [
            "Accepts orders, checks stock, takes the payment and tells the warehouse to ship",
            "API gateway\nrate limits, authentication and request logging", "Internationalisation service",
        ]
        for kind in [DrawElement.Kind.rectangle, .ellipse, .diamond] {
            for (index, text) in texts.enumerated() {
                for width in stride(from: 120.0, through: 220, by: 7) {
                    var model = MapModel(theme: ThemeSelection(id: "paper"))
                    var style = DrawStyle()
                    style.font = font
                    model.drawings = [
                        DrawElement(id: "a", kind: kind, x: 100, y: 200, width: width, height: 60, style: style)
                    ]
                    let harness = BoardHarness(model)
                    let zoom = [0.5, 1, 1.37, 2][Int(width) % 4]
                    harness.view.camera = Camera(origin: .zero, scale: zoom)
                    harness.board.editText(of: "a")
                    let editor = try #require(harness.view.subviews.compactMap { $0 as? DrawingTextView }.first)
                    editor.insertText(text, replacementRange: NSRange(location: 0, length: 0))
                    let typed = lines(of: editor)
                    let fits = editor.bounds.height
                    let top = harness.view.camera.modelPoint(for: editor.frame.origin).y
                    harness.board.commitText()
                    let placed = try #require(harness.board.placed.first)
                    let inked = SketchText.lines(placed, color: CGColor(gray: 0, alpha: 1))
                    let drawn = inked.map { $0.text.trimmingCharacters(in: .whitespaces) }
                    let hop = zip(typed.baselines, inked).map { abs(top + $0 - $1.origin.y) }.max() ?? 0
                    #expect(hop <= 1, "jumps by \(hop): \(font) \(kind) \(index) \(width) zoom \(zoom)")
                    #expect(typed.words == drawn, "\(font) \(kind) text \(index) width \(width) zoom \(zoom)")
                    #expect(typed.height <= fits + 1, "cut off: \(font) \(kind) \(index) \(width) zoom \(zoom)")
                }
            }
        }
    }

    /// A word is never cut in two: the shape widens about its middle, in
    /// the typing preview and once done, but not without end.
    @Test(arguments: [DrawElement.Kind.rectangle, .ellipse, .diamond, .cylinder, .cloud, .hexagon])
    func aShapeWidensForItsLongestWord(kind: DrawElement.Kind) throws {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = [DrawElement(id: "a", kind: kind, x: 300, y: 200, width: 100, height: 60)]
        let harness = BoardHarness(model)
        harness.view.camera = Camera(origin: .zero, scale: 1)
        let board = harness.board
        board.editText(of: "a")
        let editor = try #require(harness.view.subviews.compactMap { $0 as? DrawingTextView }.first)
        editor.insertText("authentication service", replacementRange: NSRange(location: 0, length: 0))
        let grown = try #require(board.placedDrawing("a")).frame
        #expect(grown.width > 130 && abs(grown.midX - 350) < 0.01 && abs(grown.midY - 230) < 0.01)
        board.commitText()
        let placed = try #require(board.placedDrawing("a"))
        #expect(placed.frame == grown && harness.elements[0].frame == grown)
        let drawn = SketchText.lines(placed, color: CGColor(gray: 0, alpha: 1)).map(\.text)
        #expect(drawn.first?.trimmingCharacters(in: .whitespaces) == "authentication")

        board.editText(of: "a")
        write(String(repeating: "x", count: 200), in: harness)
        #expect(harness.elements[0].width < 400, "an endless word still wraps")
    }

    /// Bigger words get room as well; any other change leaves the size be.
    @Test func biggerWordsMakeRoomAndColorsDoNot() throws {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = [
            DrawElement(
                id: "a", kind: .rectangle, x: 100, y: 200, width: 120, height: 30,
                text: "Accepts orders and payments")
        ]
        let harness = BoardHarness(model)
        harness.board.select(["a"])
        let before = harness.elements[0].frame
        harness.board.restyle { $0.stroke = "red" }
        #expect(harness.elements[0].frame == before)
        harness.commands = []
        harness.board.restyle { $0.fontSize = 36 }
        let after = harness.elements[0]
        #expect(after.height > 60 && abs(after.frame.midY - before.midY) < 0.01)
        #expect(SketchText.box(for: after).height <= SketchShape.textRect(.rectangle, in: after.frame).height + 1)
        #expect(harness.commands.count == 1, "one undo step")
    }

    /// A shape dragged smaller than its words stops at them, and the side
    /// that is not dragged stays where it is.
    @Test(arguments: [(-1, -1), (1, 1), (1, -1), (-1, 1)])
    func aShapeStopsAtItsWordsWhenResized(corner: (x: Int, y: Int)) throws {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = [
            DrawElement(
                id: "a", kind: .rectangle, x: 300, y: 200, width: 300, height: 200, text: "Authentication service")
        ]
        let harness = BoardHarness(model)
        harness.view.camera = Camera(origin: .zero, scale: 1)
        harness.board.select(["a"])
        let box = harness.elements[0].frame
        let grip = try #require(
            DrawingGeometry.handles(for: harness.board.placed).first {
                $0.handle == .box(x: corner.x, y: corner.y)
            })
        let fixed = CGPoint(x: corner.x > 0 ? box.minX : box.maxX, y: corner.y > 0 ? box.minY : box.maxY)
        harness.commands = []
        drag(
            harness, grip.at,
            by: CGPoint(
                x: fixed.x + CGFloat(corner.x) * 30 - grip.at.x, y: fixed.y + CGFloat(corner.y) * 12 - grip.at.y),
            .command)
        let after = harness.elements[0]
        #expect(abs((corner.x > 0 ? after.frame.minX : after.frame.maxX) - fixed.x) < 0.01)
        #expect(abs((corner.y > 0 ? after.frame.minY : after.frame.maxY) - fixed.y) < 0.01)
        #expect(after.width < 200 && after.height < 100, "it did get smaller")
        let area = SketchShape.textRect(.rectangle, in: after.frame)
        #expect(area.insetBy(dx: -1, dy: -1).contains(SketchText.box(for: after)))
        let words = SketchText.lines(try #require(harness.board.placed.first), color: CGColor(gray: 0, alpha: 1))
        #expect(words.map { $0.text.trimmingCharacters(in: .whitespaces) } == ["Authentication", "service"])
        #expect(harness.commands.count == 1)
    }

    /// A box that grew for its words passes on its width, not that height;
    /// one made tall by hand is copied as it is.
    @Test func aLinkedShapeIsNotAsTallAsItsSourcesWords() throws {
        for (height, text) in [(60.0, "Accepts orders, checks stock and tells the warehouse to ship"), (300, "Queue")] {
            for side in DrawingBoard.Side.allCases {
                var source = DrawElement(
                    id: "a", kind: .rectangle, x: 400, y: 300, width: 140, height: height, text: text)
                SketchText.fit(&source)
                var model = MapModel(theme: ThemeSelection(id: "paper"))
                model.drawings = [source]
                let harness = BoardHarness(model)
                harness.board.select(["a"])
                harness.board.addLinked(side)
                let next = try #require(harness.elements.first { $0.id != "a" && $0.kind == .rectangle }).frame
                #expect(next.width == 140 && next.height == (height == 60 ? 80 : 300))
                switch side {
                case .left, .right: #expect(abs(next.midY - source.frame.midY) < 0.01)
                case .below: #expect(abs(next.minY - source.frame.maxY - 90) < 0.01)
                case .above: #expect(abs(source.frame.minY - next.maxY - 90) < 0.01)
                }
            }
        }
    }

    /// The typing box covers the drawn words' box, turned or not, while the
    /// camera is anywhere.
    @Test(arguments: [0, 0.6, -2.0], [0.5, 1, 2.5])
    func theTypingBoxCoversTheWords(angle: Double, zoom: Double) throws {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        var shape = DrawElement(id: "a", kind: .rectangle, x: 100, y: 200, width: 200, height: 80, text: "Orders API")
        shape.angle = angle == 0 ? nil : angle
        model.drawings = [shape]
        let harness = BoardHarness(model)
        harness.view.camera = Camera(origin: CGPoint(x: 30, y: 40), scale: zoom)
        let words = SketchText.box(for: shape)
        harness.board.editText(of: "a")
        let editor = try #require(harness.view.subviews.compactMap { $0 as? DrawingTextView }.first)
        func check() {
            for corner in [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)] {
                let model = CGPoint(x: words.minX + corner.x * words.width, y: words.minY + corner.y * words.height)
                let wanted = harness.view.camera.screenPoint(for: model.applying(shape.turn))
                let shown = editor.convert(
                    CGPoint(x: corner.x * editor.bounds.width, y: corner.y * editor.bounds.height), to: harness.view)
                #expect(hypot(wanted.x - shown.x, wanted.y - shown.y) <= 5 * harness.view.camera.scale)
            }
        }
        check()
        harness.view.camera = Camera(origin: CGPoint(x: -20, y: 10), scale: zoom * 1.5)
        harness.view.panByScreen(dx: 5, dy: 5)
        check()
    }

    private func lines(of editor: NSTextView) -> (words: [String], baselines: [CGFloat], height: CGFloat) {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager else {
            return ([], [], 0)
        }
        layout.ensureLayout(for: content.documentRange)
        var words: [String] = []
        var baselines: [CGFloat] = []
        layout.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
            for line in fragment.textLineFragments {
                let text = line.attributedString.string as NSString
                baselines.append(
                    fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y)
                words.append(text.substring(with: line.characterRange).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return true
        }
        return (words, baselines, layout.usageBoundsForTextContainer.maxY)
    }

    private func framed() -> BoardHarness {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        model.drawings = [
            DrawElement(id: "frame", kind: .frame, x: 100, y: 100, width: 500, height: 400, text: "VPC"),
            DrawElement(id: "in1", kind: .rectangle, x: 150, y: 200, width: 100, height: 60),
            DrawElement(id: "in2", kind: .rectangle, x: 400, y: 200, width: 100, height: 60),
            DrawElement(id: "out", kind: .rectangle, x: 700, y: 200, width: 100, height: 60),
            link("inner", "in1", "in2"), link("crossing", "in2", "out"),
        ]
        let harness = BoardHarness(model)
        harness.view.camera = Camera(origin: .zero, scale: 1)
        return harness
    }

    private func link(_ id: String, _ from: String, _ to: String) -> DrawElement {
        var line = DrawElement(
            id: id, kind: .arrow, start: DrawBinding(target: from), end: DrawBinding(target: to))
        line.setPoints([ModelOffset(x: 260, y: 230), ModelOffset(x: 390, y: 230)])
        return line
    }

    private func drag(_ harness: BoardHarness, _ from: CGPoint, by: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
        let camera = harness.view.camera
        let start = camera.screenPoint(for: from)
        let end = camera.screenPoint(for: CGPoint(x: from.x + by.x, y: from.y + by.y))
        harness.drag((start.x, start.y), (end.x, end.y), flags)
    }

    @Test func aFrameMovesWithWhatItHolds() {
        let harness = framed()
        drag(harness, CGPoint(x: 100, y: 400), by: CGPoint(x: 40, y: 30), .command)
        // ⌘ on a drag means "no snapping", so the shift is exact.
        let byID = Dictionary(uniqueKeysWithValues: harness.elements.map { ($0.id, $0) })
        #expect(abs((byID["frame"]?.x ?? 0) - 140) < 0.5 && abs((byID["in1"]?.x ?? 0) - 190) < 0.5)
        #expect(byID["out"]?.x == 700, "what is outside stays")
        #expect(byID["crossing"]?.start?.target == "in2" && byID["crossing"]?.end?.target == "out")
        #expect(byID["inner"]?.start?.target == "in1" && byID["inner"]?.end?.target == "in2")
        #expect(harness.commands.count == 1)
    }

    @Test func theInsideOfAFrameBelongsToItsContents() {
        let harness = framed()
        #expect(harness.board.hit(CGPoint(x: 300, y: 420), front: false) == nil)
        #expect(harness.board.hit(CGPoint(x: 120, y: 120), front: false)?.element.id == "frame", "the title")
        #expect(harness.board.hit(CGPoint(x: 200, y: 230), front: false)?.element.id == "in1")
        harness.board.select(["frame"])
        harness.board.deleteSelection()
        #expect(harness.elements.map(\.id) == ["in1", "in2", "out", "inner", "crossing"])
    }

    @Test func assistiveToolsReachWhatIsInsideAFrame() {
        let harness = framed()
        func name(at point: CGPoint) -> String? {
            let view = harness.view.convert(harness.view.camera.screenPoint(for: point), to: nil)
            let found = harness.view.accessibilityHitTest(harness.window.convertPoint(toScreen: view))
            return (found as? DrawingAccessibilityElement)?.drawingID
        }
        #expect(name(at: CGPoint(x: 200, y: 230)) == "in1")
        #expect(name(at: CGPoint(x: 120, y: 120)) == "frame")
        #expect(name(at: CGPoint(x: 300, y: 420)) == nil, "empty space inside is the canvas")
    }

    @Test func duplicatingAFrameCopiesItsContents() {
        let harness = framed()
        harness.board.select(["frame"])
        harness.board.duplicateSelection()
        #expect(harness.elements.count == 6 + 4, "frame, two boxes and the arrow between them")
    }

    @Test func aNewFrameGoesBehindAndAsksForItsName() {
        let harness = BoardHarness()
        harness.key("r")
        harness.drag((300, 300), (400, 360))
        harness.key("", code: 53)
        harness.key("f")
        harness.drag((200, 200), (600, 500))
        write("Payments", in: harness)
        #expect(harness.elements.map(\.kind) == [.frame, .rectangle])
        #expect(harness.elements.first?.text == "Payments")
        #expect(harness.elements.first.map { $0.height == $0.frame.height } == true)
    }

    @Test func aLinkedShapeInsideAFrameLandsNextToItsSource() throws {
        let harness = framed()
        harness.board.select(["in1"])
        let below = try #require(harness.board.connectors.first { $0.side == CGPoint(x: 0, y: 1) })
        let dot = harness.view.camera.screenPoint(for: below.at)
        harness.click(dot.x, dot.y)
        harness.board.commitText()
        let added = try #require(harness.elements.last { $0.kind == .rectangle })
        #expect(added.x == 150 && added.y == 350)
    }
}
