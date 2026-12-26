import AppKit
import CanvasKit
import Foundation
import MapCore
import Testing

@testable import Arbor

/// Hosted tests for SPEC §4.1's status strip: node/task counts, the
/// active filter (tag ids resolved to names), the click-to-reset zoom,
/// and the View ▸ Show Status Bar / Settings persistence.
@Suite(.serialized)
@MainActor
struct StatusBarTests {
    private static func makeShownDocument() throws -> (MapDocument, DocumentWindowController) {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        var model = document.model
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for id in ["root", "done-task", "open-task"] {
            model.nodes[id] = Node(id: id, title: NodeTitle(text: id), created: date, modified: date)
        }
        model.roots = ["root"]
        model.nodes["root"]?.children = ["done-task", "open-task"]
        model.nodes["done-task"]?.parent = "root"
        model.nodes["open-task"]?.parent = "root"
        model.nodes["root"]?.task = NodeTask(done: false)
        model.nodes["done-task"]?.task = NodeTask(done: true)
        model.nodes["open-task"]?.task = NodeTask(done: false)
        model.nodes["open-task"]?.tags = ["exam"]
        model.tags = [Tag(id: "exam", name: "exam", color: "#12A594")]
        document.store.replaceModel(model)
        document.undoManager?.removeAllActions()
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.viewStateStore = ViewStateStore(
            baseURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("status-bar-tests-\(UUID().uuidString)"))
        controller.showWindow(nil)
        controller.canvas.commitEditing()
        return (document, controller)
    }

    @Test func statusBarShowsCountsTasksAndTheActiveFilter() throws {
        DocumentPreferences.statusBarVisible = true
        defer {
            UserDefaults.standard.removeObject(forKey: AppSettings.showsStatusBarKey)
        }
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }

        let bar = try #require(controller.statusBar)
        #expect(!bar.isHidden)
        #expect(bar.superview === controller.canvas, "the strip lives under the map")

        var snapshot = controller.makeStatusBarSnapshot()
        #expect(snapshot.nodeCount == 3)
        #expect(snapshot.tasksTotal == 3)
        #expect(snapshot.tasksDone == 1)
        #expect(snapshot.nodesText == "3 nodes")
        #expect(snapshot.tasksText == "1/3 tasks")
        #expect(snapshot.filterSummary == nil)
        #expect(bar.snapshot == snapshot)
        #expect(bar.summaryText == "3 nodes · 1/3 tasks")

        // A filter change updates the strip in place; tag ids resolve
        // to their names, never a UUID.
        controller.mediaCoordinator.apply(filter: NodeFilter(tagIDs: ["exam"]), hide: false)
        snapshot = controller.makeStatusBarSnapshot()
        #expect(snapshot.filterSummary == "filter: #exam")
        #expect(bar.snapshot.filterSummary == "filter: #exam")
        #expect(bar.summaryText == "3 nodes · 1/3 tasks · filter: #exam")

        controller.mediaCoordinator.apply(filter: NodeFilter(), hide: false)
        #expect(bar.snapshot.filterSummary == nil)

        // Camera moves only rewrite the zoom face, and the click resets
        // to 100%.
        controller.canvas.camera = Camera(
            origin: controller.canvas.camera.origin, scale: 2)
        #expect(bar.snapshot.zoomPercent == 200)
        controller.resetZoomFromStatusBar()
        // The zoom glides there; the bar follows the camera's own frames.
        let target = controller.canvas.cameraDestination
        #expect(DocumentWindowController.zoomPercent(of: target.scale) == 100)
        controller.canvas.moveCamera(to: target, duration: 0)
        #expect(bar.snapshot.zoomPercent == 100)

        // Counts are not re-walked by camera frames: a pan keeps the
        // model-derived values exactly as the last model change left them.
        controller.canvas.camera = Camera(
            origin: CGPoint(x: 10_000, y: 10_000), scale: 1.5)
        #expect(bar.snapshot.nodeCount == 3)
        #expect(bar.snapshot.tasksTotal == 3)
        #expect(bar.snapshot.zoomPercent == 150)
    }

    @Test func statusBarTogglePersistsThroughTheViewMenuAndSettingsKey() throws {
        DocumentPreferences.statusBarVisible = true
        defer {
            UserDefaults.standard.removeObject(forKey: AppSettings.showsStatusBarKey)
        }
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        let bar = try #require(controller.statusBar)
        #expect(DocumentWindowController.statusBarDefaultsKey == AppSettings.showsStatusBarKey)
        #expect(AppSettings.showsStatusBarKey == "arbor.showsStatusBar")
        #expect(!bar.isHidden)

        // View ▸ Show Status Bar flips the preference and the checkmark.
        let menuItem = NSMenuItem(
            title: "Show Status Bar",
            action: #selector(DocumentWindowController.toggleStatusBarAction(_:)),
            keyEquivalent: "")
        #expect(controller.validateMenuItem(menuItem))
        #expect(menuItem.state == .on)
        #expect(menuItem.keyEquivalent.isEmpty, "no key equivalent, so nothing can collide")

        controller.toggleStatusBarAction(nil)
        #expect(bar.isHidden)
        #expect(!DocumentPreferences.statusBarVisible)
        #expect(
            (UserDefaults.standard.object(forKey: AppSettings.showsStatusBarKey) as? Bool) == false)
        #expect(controller.validateMenuItem(menuItem))
        #expect(menuItem.state == .off)

        // The Settings row writes the same key: a fresh window opened
        // with the preference off starts hidden.
        controller.toggleStatusBarAction(nil)
        #expect(!bar.isHidden)
        #expect(DocumentPreferences.statusBarVisible)

        // The strip follows ⌘2 / ⌘3 and comes back to the canvas.
        controller.showOutlineViewAction(nil)
        #expect(bar.superview === controller.outlineController.view)
        controller.showSideBySideViewAction(nil)
        #expect(bar.superview === controller.canvas, "Side-by-side rides under the map pane")
        #expect(controller.documentSplitView.arrangedSubviews.last === controller.canvas)
        controller.showMapViewAction(nil)
        #expect(bar.superview === controller.canvas)
    }

    @Test func settingStatusBarHiddenMovesTheMinimapClearOfIt() throws {
        DocumentPreferences.statusBarVisible = true
        defer {
            UserDefaults.standard.removeObject(forKey: AppSettings.showsStatusBarKey)
        }
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        let bar = try #require(controller.statusBar)
        let minimap = try #require(controller.minimap)
        #expect(!bar.isHidden)

        controller.setStatusBarVisible(false)
        #expect(bar.isHidden)
        let hiddenY = minimap.frame.minY
        controller.setStatusBarVisible(true)
        #expect(!bar.isHidden)
        #expect(minimap.frame.minY < hiddenY, "the minimap keeps clear of the strip")
        controller.setStatusBarVisible(false)
        #expect(minimap.frame.minY == hiddenY, "and reclaims the space when hidden")
    }

    @Test func viewMenuStatusBarToggleAppliesToEveryDocumentWindow() throws {
        DocumentPreferences.statusBarVisible = true
        defer {
            UserDefaults.standard.removeObject(forKey: AppSettings.showsStatusBarKey)
        }
        let (firstDocument, first) = try Self.makeShownDocument()
        defer { firstDocument.close() }
        let (secondDocument, second) = try Self.makeShownDocument()
        defer { secondDocument.close() }
        let firstBar = try #require(first.statusBar)
        let secondBar = try #require(second.statusBar)
        #expect(!firstBar.isHidden)
        #expect(!secondBar.isHidden)

        // The key window's View ▸ Show Status Bar hides BOTH windows,
        // the same path Settings takes.
        first.toggleStatusBarAction(nil)
        #expect(firstBar.isHidden)
        #expect(secondBar.isHidden, "menus/checkmarks and every window agree")
        #expect(!DocumentPreferences.statusBarVisible)

        // Settings' path shows them both again.
        DocumentPreferences.statusBarVisible = true
        DocumentWindowController.applyStatusBarPreference(true)
        #expect(!firstBar.isHidden)
        #expect(!secondBar.isHidden)
    }

    @Test func findBarDocksAboveTheStatusBarAndStaysClickableAcrossViewSwitches() throws {
        DocumentPreferences.statusBarVisible = true
        defer {
            UserDefaults.standard.removeObject(forKey: AppSettings.showsStatusBarKey)
        }
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        let canvas = controller.canvas
        let bar = try #require(controller.statusBar)

        // ⌘F opens the find bar on the canvas, directly above the strip.
        controller.findAction(nil)
        let findBar = try #require(controller.focusFind.findBarForTesting)
        #expect(findBar.superview === canvas)
        controller.window?.layoutIfNeeded()
        canvas.layoutSubtreeIfNeeded()
        var findFrame = try #require(controller.focusFind.findBarFrame)
        #expect(findFrame.maxY <= bar.frame.minY + 0.5, "no overlap with the strip")
        #expect(!findFrame.isEmpty)
        #expect(!findFrame.intersects(bar.frame))
        #expect(canvas.bounds.contains(findFrame), "the field is fully inside the window")

        // ⌘2 moves the strip to the outline; ⌘1 brings it back. The
        // find bar is never covered by the strip or moved under it.
        controller.showOutlineViewAction(nil)
        #expect(bar.superview === controller.outlineController.view)
        controller.showMapViewAction(nil)
        #expect(bar.superview === canvas)
        controller.window?.layoutIfNeeded()
        canvas.layoutSubtreeIfNeeded()
        findFrame = try #require(controller.focusFind.findBarFrame)
        #expect(findFrame.maxY <= bar.frame.minY + 0.5)
        #expect(!findFrame.intersects(bar.frame))
        #expect(canvas.bounds.contains(findFrame))

        // Hiding the strip reclaims the bottom edge for the find bar.
        controller.setStatusBarVisible(false)
        controller.window?.layoutIfNeeded()
        let reclaimed = try #require(controller.focusFind.findBarFrame)
        #expect(reclaimed.maxY > findFrame.maxY)
    }

    @Test func filterBarDocksAboveTheStatusBarAndFollowsItsToggle() throws {
        DocumentPreferences.statusBarVisible = true
        defer {
            UserDefaults.standard.removeObject(forKey: AppSettings.showsStatusBarKey)
        }
        let (document, controller) = try Self.makeShownDocument()
        defer { document.close() }
        let canvas = controller.canvas
        let bar = try #require(controller.statusBar)

        controller.filterBarAction(nil)
        let filterBar = try #require(controller.mediaCoordinator.filterBarForTesting)
        #expect(filterBar.superview === canvas)
        controller.window?.layoutIfNeeded()
        canvas.layoutSubtreeIfNeeded()
        var frame = try #require(controller.mediaCoordinator.filterBarFrame)
        #expect(!frame.intersects(bar.frame))
        #expect(frame.maxY <= bar.frame.minY + 0.5)
        #expect(canvas.bounds.contains(frame))

        // The strip's own toggle re-lays the bar out above it.
        controller.setStatusBarVisible(false)
        controller.window?.layoutIfNeeded()
        let reclaimed = try #require(controller.mediaCoordinator.filterBarFrame)
        #expect(reclaimed.maxY > frame.maxY)
        controller.setStatusBarVisible(true)
        controller.window?.layoutIfNeeded()
        frame = try #require(controller.mediaCoordinator.filterBarFrame)
        #expect(!frame.intersects(bar.frame))
    }
}
