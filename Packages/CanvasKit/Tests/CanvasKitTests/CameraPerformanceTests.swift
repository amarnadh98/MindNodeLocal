import CoreGraphics
import Foundation
import MapCore
import MapRender
import Testing

@testable import CanvasKit

/// SPEC §11.8: "Pan/zoom 120 fps". Drives a real `CanvasView` through a
/// gesture's worth of camera events and reports the main-thread cost per
/// event. The budget only bites in release builds.
@MainActor
struct CameraPerformanceTests {
    /// The budgets are for a Mac someone works on. Shared CI runners are
    /// 2–3× slower, so there they only catch a change of kind.
    private let slack: Double = ProcessInfo.processInfo.environment["CI"] == nil ? 1 : 3

    private func canvas(nodeCount: Int) -> CanvasView {
        var model = MapModel.emptyDocument(docID: "camera-perf")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        model.roots = ["n0"]
        for index in 0..<nodeCount {
            model.nodes["n\(index)"] = Node(
                id: "n\(index)", parent: index == 0 ? nil : "n\((index - 1) / 6)",
                children: (index * 6 + 1..<index * 6 + 7).filter { $0 < nodeCount }.map { "n\($0)" },
                title: NodeTitle(text: "Node \(index) with a title of some length"),
                created: date, modified: date)
        }
        let view = CanvasView(frame: CGRect(x: 0, y: 0, width: 1_440, height: 900))
        view.wantsLayer = true
        view.scene = SceneGeometry.build(
            model: model, variant: .light, measurer: TextMeasurer())
        view.zoomToFit()
        return view
    }

    private func perEvent(_ count: Int, _ body: (Int) -> Void) -> Double {
        let start = ContinuousClock.now
        for index in 0..<count { body(index) }
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.attoseconds) / 1e15 / Double(count)
            + Double(elapsed.components.seconds) * 1_000 / Double(count)
    }

    @Test(arguments: [150, 5_000])
    func panAndZoomStayInsideAFrame(nodeCount: Int) {
        let view = canvas(nodeCount: nodeCount)
        view.zoom(scale: 0.8, around: CGPoint(x: 720, y: 450))
        let pan = perEvent(120) { _ in view.panByScreen(dx: 3, dy: 2) }
        let zoom = perEvent(120) { index in
            view.zoom(
                scale: view.camera.scale * (index < 60 ? 1.01 : 0.99),
                around: CGPoint(x: 720, y: 450))
        }
        print("camera: \(nodeCount) nodes pan \(pan) ms zoom \(zoom) ms")
        #if !DEBUG
            #expect(pan < 4 * slack)
            #expect(zoom < 4 * slack)
        #endif
    }

    /// A big architecture drawing: 600 labelled shapes and 400 arrows that
    /// follow them.
    @Test func aLargeDrawingStaysInsideAFrame() {
        var model = MapModel(theme: ThemeSelection(id: "paper"))
        var drawings = (0..<600).map { index in
            DrawElement(
                id: "s\(index)", kind: .rectangle, x: Double(index % 30) * 220, y: Double(index / 30) * 160,
                width: 140, height: 80, text: "Service \(index)", style: DrawStyle(fill: "blue"))
        }
        drawings += (0..<400).map { index in
            DrawElement(
                id: "a\(index)", kind: .arrow, x: 0, y: 0, width: 10, height: 10,
                points: [ModelOffset(x: 0, y: 0), ModelOffset(x: 10, y: 10)],
                start: DrawBinding(target: "s\(index)"), end: DrawBinding(target: "s\(index + 31)"))
        }
        model.drawings = drawings
        let harness = BoardHarness(model)
        let view = harness.view
        view.mouseDown(with: harness.event(.leftMouseDown, 70, 15, []))
        let drag = perEvent(120) { step in
            view.mouseDragged(
                with: harness.event(.leftMouseDragged, 70 + CGFloat(step), 15 + CGFloat(step) / 2, []))
        }
        let drop = perEvent(1) { _ in view.mouseUp(with: harness.event(.leftMouseUp, 190, 75, [])) }
        let pan = perEvent(120) { _ in view.panByScreen(dx: 3, dy: 2) }
        view.zoomToFit()
        let zoom = perEvent(120) { index in
            view.zoom(
                scale: view.camera.scale * (index < 60 ? 1.01 : 0.99), around: CGPoint(x: 500, y: 400))
        }
        print("drawing: 1000 elements drag \(drag) ms drop \(drop) ms pan \(pan) ms zoom \(zoom) ms")
        #expect(harness.elements.first { $0.id == "s0" }?.x != 0)
        #if !DEBUG
            #expect(drag < 4 * slack)
            #expect(pan < 4 * slack)
            #expect(zoom < 4 * slack)
            #expect(drop < 16 * slack)
        #endif
    }
}
