import AppKit
import CoreGraphics
import Foundation
import MapCore
import MapRender
import Testing

@testable import CanvasKit

/// F-CAN-6's geometry, headless: the scene→minimap fit transform, the
/// viewport-rect mapping, click-point → camera-centre, and the auto-hide
/// predicate.
struct MinimapProjectionTests {
    @Test func fitScalesTheSceneIntoTheContentArea() throws {
        let projection = try #require(
            MinimapProjection.fit(
                sceneBounds: CGRect(x: -100, y: -25, width: 200, height: 50),
                in: CGSize(width: 200, height: 120),
                padding: 10))

        // The fit scale is limited by the tighter axis: the content area
        // is 180×100 points for a 200×50 scene → 0.9.
        #expect(abs(projection.scale - 0.9) < 1e-9)

        // The scene's centre lands on the minimap's centre.
        let centre = projection.point(for: CGPoint(x: 0, y: 0))
        #expect(abs(centre.x - 100) < 1e-9)
        #expect(abs(centre.y - 60) < 1e-9)

        // The mapped scene sits inside the padded content rect.
        let mapped = projection.rect(for: CGRect(x: -100, y: -25, width: 200, height: 50))
        #expect(mapped.minX >= 10 - 1e-9)
        #expect(mapped.maxX <= 190 + 1e-9)
        #expect(mapped.minY >= 10 - 1e-9)
        #expect(mapped.maxY <= 110 + 1e-9)
    }

    @Test func fitRejectsEmptyScenesAndTinyMinimaps() {
        #expect(
            MinimapProjection.fit(
                sceneBounds: .null, in: CGSize(width: 200, height: 120), padding: 10) == nil)
        #expect(
            MinimapProjection.fit(
                sceneBounds: CGRect(x: 0, y: 0, width: 10, height: 10),
                in: CGSize(width: 15, height: 120),
                padding: 10) == nil)
    }

    @Test func projectionRoundTripsModelPoints() throws {
        let projection = try #require(
            MinimapProjection.fit(
                sceneBounds: CGRect(x: 0, y: 0, width: 1000, height: 500),
                in: CGSize(width: 180, height: 128),
                padding: 8))
        for x in stride(from: CGFloat(0), through: 1000, by: 250) {
            for y in stride(from: CGFloat(0), through: 500, by: 125) {
                let model = CGPoint(x: x, y: y)
                let roundTrip = projection.modelPoint(for: projection.point(for: model))
                #expect(abs(roundTrip.x - model.x) < 1e-6)
                #expect(abs(roundTrip.y - model.y) < 1e-6)
            }
        }
    }

    @Test func viewportRectMapsThroughTheProjection() throws {
        let camera = Camera(origin: CGPoint(x: 10, y: 5), scale: 2)
        let viewport = CGSize(width: 50, height: 40)
        let visible = camera.visibleRect(viewportSize: viewport)
        #expect(visible == CGRect(x: 10, y: 5, width: 25, height: 20))

        let projection = try #require(
            MinimapProjection.fit(
                sceneBounds: CGRect(x: 0, y: 0, width: 100, height: 80),
                in: CGSize(width: 180, height: 128),
                padding: 8))
        let rect = projection.rect(for: visible)
        #expect(rect.origin == projection.point(for: visible.origin))
        #expect(rect.size == CGSize(width: 25 * projection.scale, height: 20 * projection.scale))
    }
}

struct MinimapGeometryTests {
    @Test func clickPointBecomesTheCameraCentre() throws {
        let projection = try #require(
            MinimapProjection.fit(
                sceneBounds: CGRect(x: 0, y: 0, width: 1000, height: 500),
                in: CGSize(width: 180, height: 128),
                padding: 8))
        // A click at the minimap's (60, 70) pans so that point's model
        // position sits at the viewport centre, zoom untouched.
        let clicked = projection.modelPoint(for: CGPoint(x: 60, y: 70))
        let viewport = CGSize(width: 800, height: 600)
        let camera = MinimapGeometry.camera(centeringOn: clicked, scale: 2, viewportSize: viewport)
        let screen = camera.screenPoint(for: clicked)
        #expect(abs(screen.x - viewport.width / 2) < 1e-9)
        #expect(abs(screen.y - viewport.height / 2) < 1e-9)
        #expect(abs(camera.scale - 2) < 1e-9)
    }

    @Test func autoHidePredicateOnlyHidesAFullyVisibleMap() {
        let sceneBounds = CGRect(x: -50, y: -25, width: 100, height: 50)
        let viewport = CGSize(width: 200, height: 120)
        // The whole scene inside the visible rect → the minimap hides.
        let fitting = Camera(origin: CGPoint(x: -60, y: -30), scale: 1)
        #expect(MinimapGeometry.mapFitsViewport(camera: fitting, viewportSize: viewport, sceneBounds: sceneBounds))
        // Only part of the scene visible → shown.
        let partial = Camera(origin: .zero, scale: 1)
        #expect(!MinimapGeometry.mapFitsViewport(camera: partial, viewportSize: viewport, sceneBounds: sceneBounds))
        // Tolerance: a map that spills under a point still counts as
        // fitting, so a just-fitted view doesn't strobe.
        let almost = Camera(origin: CGPoint(x: -49.5, y: -24.75), scale: 1)
        #expect(
            MinimapGeometry.mapFitsViewport(
                camera: almost, viewportSize: viewport, sceneBounds: sceneBounds, tolerance: 1))
        // An empty scene or viewport has nothing to show → hidden.
        #expect(MinimapGeometry.mapFitsViewport(camera: partial, viewportSize: viewport, sceneBounds: .null))
        #expect(MinimapGeometry.mapFitsViewport(camera: partial, viewportSize: .zero, sceneBounds: sceneBounds))
    }
}

/// The view shell over the pure geometry: the auto-hide wiring, the
/// click→camera path, the cheap-draw cache and the VoiceOver press.
@MainActor
struct MinimapViewTests {
    private func makeMinimap() throws -> (MinimapView, CanvasScene) {
        let scene = SceneGeometry.build(
            model: sceneModel(), variant: .light, measurer: SceneRenderer.sharedMeasurer)
        let minimap = MinimapView(
            frame: NSRect(
                x: 0, y: 0,
                width: MinimapView.defaultSize.width,
                height: MinimapView.defaultSize.height))
        minimap.viewportSize = CGSize(width: 900, height: 600)
        minimap.scene = scene
        return (minimap, scene)
    }

    @Test func minimapPointDrivesTheCamera() throws {
        let (minimap, _) = try makeMinimap()
        minimap.camera = Camera(origin: CGPoint(x: 100, y: 100), scale: 1)
        let clicked = CGPoint(x: 40, y: 30)

        let camera = try #require(minimap.camera(forMinimapPoint: clicked))
        let model = try #require(minimap.projection).modelPoint(for: clicked)
        let screen = camera.screenPoint(for: model)
        #expect(abs(screen.x - 450) < 1e-6)
        #expect(abs(screen.y - 300) < 1e-6)
        // Panning keeps the zoom (F-CAN-6: the minimap never zooms).
        #expect(abs(camera.scale - 1) < 1e-9)
    }

    @Test func autoHidesOnlyWhileTheWholeMapFits() throws {
        let (minimap, scene) = try makeMinimap()
        // Panned away: part of the map off-screen → shown.
        minimap.camera = Camera(origin: CGPoint(x: 100_000, y: 100_000), scale: 1)
        #expect(!minimap.isHidden)

        // Whole map inside the viewport → hidden (F-CAN-6).
        let bounds = scene.bounds
        minimap.camera = Camera(
            origin: CGPoint(x: bounds.minX - 50, y: bounds.minY - 50), scale: 0.25)
        #expect(minimap.isHidden)

        // The user's preference wins even when the map overflows.
        minimap.preferredVisible = false
        minimap.camera = Camera(origin: CGPoint(x: 100_000, y: 100_000), scale: 1)
        #expect(minimap.isHidden)
        minimap.preferredVisible = true
        #expect(!minimap.isHidden)
    }

    /// What is brought into view is not brought in under the minimap.
    @Test func revealingKeepsClearOfTheMinimap() {
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        view.camera = Camera(origin: .zero, scale: 1)
        let minimap = NSRect(x: 708, y: 460, width: 180, height: 128)
        let overlay = MinimapView(frame: minimap)
        view.addSubview(overlay)
        overlay.isHidden = false
        for start in [CGPoint(x: 760, y: 500), CGPoint(x: 1200, y: 900), CGPoint(x: 660, y: 575)] {
            view.camera = Camera(origin: .zero, scale: 1)
            let node = CGRect(origin: start, size: CGSize(width: 90, height: 34))
            view.reveal(node)
            let shown = node.offsetBy(dx: -view.camera.origin.x, dy: -view.camera.origin.y)
            #expect(!shown.intersects(minimap))
            #expect(view.bounds.contains(shown))
        }
        // One that is clear already stays where it is.
        view.camera = Camera(origin: .zero, scale: 1)
        view.reveal(CGRect(x: 300, y: 300, width: 90, height: 34))
        #expect(view.camera.origin == .zero)
    }

    /// A map too big to fit opens on its main topic, readable, and its
    /// speck-sized nodes still show in the minimap.
    @Test func aHugeMapOpensReadableWithAMinimap() throws {
        var model = MapModel(docID: "big")
        model.nodes["r"] = Node(id: "r", title: NodeTitle(text: "Main"))
        model.roots = ["r"]
        for index in 0..<900 {
            let id = "n\(index)"
            model.nodes[id] = Node(id: id, parent: "r", title: NodeTitle(text: "Detail"))
            model.nodes["r"]?.children.append(id)
        }
        let scene = SceneGeometry.build(model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer)
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        view.scene = scene
        view.showOpeningView(mainTopic: "r")
        let root = try #require(scene.nodes["r"]?.frame)
        let middle = view.camera.screenPoint(for: CGPoint(x: root.midX, y: root.midY))
        #expect(view.camera.scale >= 0.35)
        #expect(hypot(middle.x - 450, middle.y - 300) < 1)

        let minimap = MinimapView(frame: NSRect(origin: .zero, size: MinimapView.defaultSize))
        minimap.scene = scene
        let image = try #require(minimap.sceneImage?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: image)
        let inked = (0..<bitmap.pixelsHigh).filter { row in
            (0..<bitmap.pixelsWide).contains { (bitmap.colorAt(x: $0, y: row)?.alphaComponent ?? 0) > 0.3 }
        }
        #expect(inked.count > bitmap.pixelsHigh / 2)
    }

    @Test func snapshotRebuildsOnlyWhenTheSceneChanges() throws {
        let (minimap, _) = try makeMinimap()
        #expect(minimap.sceneImage != nil)
        let afterScene = minimap.snapshotRebuildCount

        // Camera moves only re-stroke the viewport rect — no re-render.
        minimap.camera = Camera(origin: CGPoint(x: 500, y: 500), scale: 1)
        minimap.camera = Camera(origin: CGPoint(x: 600, y: 600), scale: 2)
        #expect(minimap.snapshotRebuildCount == afterScene)

        // A scene change re-renders the downscaled image.
        let rebuilt = SceneGeometry.build(
            model: sceneModel(rootText: "A second, wider root title"),
            variant: .dark,
            measurer: SceneRenderer.sharedMeasurer)
        minimap.scene = rebuilt
        #expect(minimap.snapshotRebuildCount == afterScene + 1)
        #expect(minimap.sceneImage != nil)
    }

    @Test func voiceOverPressCentresTheCameraOnTheMap() throws {
        let (minimap, scene) = try makeMinimap()
        var received: Camera?
        minimap.onCameraChange = { received = $0 }
        #expect(minimap.accessibilityPerformPress())
        let camera = try #require(received)
        let screen = camera.screenPoint(
            for: CGPoint(x: scene.bounds.midX, y: scene.bounds.midY))
        #expect(abs(screen.x - 450) < 1e-6)
        #expect(abs(screen.y - 300) < 1e-6)
    }
}

/// Hosted pixel test for the overlay's drawing path (the pattern of
/// `CanvasRenderingTests`): the minimap paints the simplified scene and
/// the viewport rect over a deterministic solid background.
@MainActor
struct MinimapDrawingTests {
    /// What is below on the map is below in the minimap, where the
    /// viewport rect and clicks expect it.
    @Test func theMapIsTheRightWayUp() throws {
        var model = sceneModel()
        let nodes = SceneGeometry.build(model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer).bounds
        let low = DrawElement(
            id: "low", kind: .rectangle, x: nodes.midX - 100, y: nodes.maxY + 300, width: 200, height: 100,
            style: DrawStyle(fill: "blue"), seed: 1)
        model.drawings = [low]
        let scene = SceneGeometry.build(model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer)
        let minimap = MinimapView(frame: NSRect(origin: .zero, size: MinimapView.defaultSize))
        minimap.effectView.isHidden = true
        minimap.scene = scene
        minimap.camera = Camera(origin: CGPoint(x: 100_000, y: 100_000), scale: 1)
        minimap.viewportSize = CGSize(width: 400, height: 400)
        #expect(minimap.isHidden, "it would crowd a small view")
        minimap.viewportSize = CGSize(width: 900, height: 305)
        #expect(minimap.isHidden, "nor a wide, short one")
        minimap.viewportSize = CGSize(width: 800, height: 600)
        #expect(!minimap.isHidden)
        let image = try #require(minimap.bitmapImageRepForCachingDisplay(in: minimap.bounds))
        minimap.cacheDisplay(in: minimap.bounds, to: image)
        let scale = CGFloat(image.pixelsWide) / minimap.bounds.width
        let center = try #require(minimap.projection).point(for: CGPoint(x: low.x + 100, y: low.y + 50))
        #expect(center.y > minimap.bounds.midY)
        // Rows of the picture, from the top, where the box's blue is.
        let blue = (0..<image.pixelsHigh).filter { y in
            guard let color = image.colorAt(x: Int(center.x * scale), y: y)?.usingColorSpace(.sRGB) else {
                return false
            }
            return color.blueComponent > color.redComponent + 0.1
        }
        let middle = CGFloat(try #require(blue.first) + (try #require(blue.last))) / 2 / scale
        #expect(abs(middle - center.y) < 3, "drawn at \(middle), belongs at \(center.y)")
    }

    @Test func hostedMinimapDrawsSceneRectsAndViewport() throws {
        let scene = SceneGeometry.build(
            model: sceneModel(), variant: .light, measurer: SceneRenderer.sharedMeasurer)
        let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.scene = scene

        let minimap = MinimapView(
            frame: NSRect(
                x: 800 - MinimapView.defaultSize.width - MinimapView.canvasMargin,
                y: 600 - MinimapView.defaultSize.height - MinimapView.canvasMargin,
                width: MinimapView.defaultSize.width,
                height: MinimapView.defaultSize.height))
        minimap.autoresizingMask = [.minXMargin, .minYMargin]
        canvas.addSubview(minimap)
        minimap.viewportSize = CGSize(width: 800, height: 600)
        minimap.scene = scene

        // Zoomed well past the map: the auto-hide rule must keep the
        // minimap up, and the precondition makes that expectation loud.
        minimap.camera = Camera(
            origin: CGPoint(
                x: scene.bounds.midX - 100, y: scene.bounds.midY - 75),
            scale: 4)
        #expect(
            !MinimapGeometry.mapFitsViewport(
                camera: minimap.camera, viewportSize: minimap.viewportSize, sceneBounds: scene.bounds))
        #expect(!minimap.isHidden)

        // Force the Reduce Transparency fallback so the background the
        // pixels are compared against is a deterministic solid fill.
        minimap.effectView.isHidden = true
        minimap.displayIfNeeded()

        guard
            let image = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(MinimapView.defaultSize.width),
                pixelsHigh: Int(MinimapView.defaultSize.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else {
            Issue.record("no bitmap for cacheDisplay")
            return
        }
        minimap.cacheDisplay(in: minimap.bounds, to: image)

        // The padding corner is pure background; every pixel that
        // differs is scene or viewport ink.
        guard
            let background = image.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB),
            let backgroundComponents = background.cgColor.components,
            backgroundComponents.count >= 3
        else {
            Issue.record("no background pixel")
            return
        }
        var inkPixels = 0
        for x in 0..<Int(MinimapView.defaultSize.width) {
            for y in 0..<Int(MinimapView.defaultSize.height) {
                guard
                    let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                    let components = color.cgColor.components, components.count >= 3
                else { continue }
                let differs = (0..<3).contains { channel in
                    abs(components[channel] - backgroundComponents[channel]) > 0.03
                }
                if differs {
                    inkPixels += 1
                }
            }
        }
        #expect(inkPixels > 30, "expected scene + viewport ink, found \(inkPixels)")
    }
}
