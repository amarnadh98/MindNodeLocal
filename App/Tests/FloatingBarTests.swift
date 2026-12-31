import AppKit
import CanvasKit
import MapCore
import SwiftUI
import Testing

@testable import Arbor

/// The find and filter bars float over the view that is showing, in every
/// layout: they are never a pane of a split view and never left behind.
@MainActor
struct FloatingBarTests {
    private func open() throws -> (MapDocument, DocumentWindowController) {
        let document = MapDocument()
        document.adoptImportedModel(FocusFindFixtures.model())
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        return (document, controller)
    }

    @Test func barsFollowTheVisibleViewAndNeverBecomeAPane() throws {
        let (document, controller) = try open()
        defer { document.close() }
        controller.applyViewMode(.sideBySide)
        controller.focusFind.showFindBar(replace: false)
        let bar = try #require(controller.focusFind.findBarForTesting)
        #expect(
            controller.documentSplitView.arrangedSubviews == [controller.outlineController.view, controller.canvas])
        #expect(bar.superview === controller.canvas)

        controller.applyViewMode(.outline)
        #expect(bar.window != nil && bar.superview === controller.outlineController.view)
        controller.mediaCoordinator.toggleFilterBar()
        let filter = try #require(controller.mediaCoordinator.filterBarForTesting)
        controller.applyViewMode(.map)
        for view in [bar, filter] {
            #expect(view.superview === controller.canvas)
            #expect(view.frame.width > 200 && controller.canvas.bounds.contains(view.frame))
        }
        #expect(!bar.frame.intersects(filter.frame))
    }

    /// Side by side with the inspector open used to lay out forever.
    @Test func everyLayoutWorksBesideTheInspector() throws {
        let wasVisible = DocumentPreferences.inspectorVisible
        DocumentPreferences.inspectorVisible = false
        defer { DocumentPreferences.inspectorVisible = wasVisible }
        let (document, controller) = try open()
        defer { document.close() }
        controller.toggleInspectorAction(nil)
        for mode in [ViewMode.sideBySide, .outline, .sideBySide, .map] {
            controller.applyViewMode(mode)
            controller.window?.layoutIfNeeded()
            let shown = mode == .outline ? controller.outlineController.view : controller.canvas
            #expect(shown.window === controller.window && shown.frame.width > 200, "\(mode)")
        }
        controller.applyViewMode(.sideBySide)
        controller.toggleInspectorAction(nil)
        #expect(controller.window?.contentView === controller.documentSplitView)
        controller.toggleInspectorAction(nil)
        controller.window?.layoutIfNeeded()
        #expect(controller.canvas.window === controller.window)
        controller.toggleInspectorAction(nil)
    }

    @Test func openBarsNeitherSqueezeTheOutlineNorCoverTheMinimap() throws {
        let (document, controller) = try open()
        defer { document.close() }
        controller.window?.setContentSize(NSSize(width: 900, height: 700))
        controller.applyViewMode(.sideBySide)
        controller.focusFind.showFindBar(replace: true)
        controller.mediaCoordinator.toggleFilterBar()
        controller.window?.layoutIfNeeded()
        #expect(controller.outlineController.view.frame.width >= DocumentWindowController.narrowestOutline)
        let filter = try #require(controller.mediaCoordinator.filterBarForTesting)
        let minimap = try #require(controller.minimap)
        #expect(minimap.frame.maxY <= filter.frame.minY)
        controller.mediaCoordinator.toggleFilterBar()
        controller.focusFind.hideFindBar()
        #expect(minimap.frame.maxY > controller.canvas.bounds.maxY - 60, "back in its corner")
    }

    @Test func theFindBarFitsTheSmallestWindow() throws {
        let bar = FindBarView()
        bar.setReplaceVisible(true)
        bar.frame = NSRect(x: 0, y: 0, width: 480, height: 72)
        bar.layoutSubtreeIfNeeded()
        let row = bar.subviews.filter { $0 is NSControl }.map(\.frame).sorted { $0.minX < $1.minX }
        for (left, right) in zip(row, row.dropFirst()) { #expect(left.maxX <= right.minX) }
        #expect(row.last.map { $0.maxX <= 480 } == true)
    }

    @Test func everyInspectorTabFitsItsNarrowestPane() throws {
        let (document, controller) = try open()
        defer { document.close() }
        controller.canvas.setSelection(["b"])
        controller.inspector.refresh()
        let model = controller.inspector.model
        let pane = NSSize(width: 260, height: 900)
        for tab in InspectorModel.Tab.allCases {
            model.tab = tab
            let host = NSHostingView(rootView: InspectorView(model: model))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: pane), styleMask: [.borderless], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            host.sizingOptions = []
            window.contentView = host
            window.setContentSize(pane)
            host.layoutSubtreeIfNeeded()
            // Controls of the form are real views: none may stick out.
            func check(_ view: NSView) {
                if view is NSControl, !view.isHiddenOrHasHiddenAncestor {
                    let frame = view.convert(view.bounds, to: host)
                    #expect(frame.minX >= 0 && frame.maxX <= pane.width, "\(tab): \(type(of: view)) \(frame)")
                }
                view.subviews.forEach(check)
            }
            check(host)
            window.close()
        }
    }

    @Test func theNodeBarKeepsOffTheNeighbours() {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 600)
        let node = CGRect(x: 600, y: 400, width: 200, height: 60)
        let sibling = CGRect(x: 600, y: 300, width: 140, height: 60)
        func top(_ others: [CGRect], node: CGRect = node) -> CGFloat {
            ContextualBarController.top(
                size: CGSize(width: 400, height: 30), x: 490, selection: node, others: others, in: bounds)
        }
        #expect(top([]) < node.minY, "above, with nothing in the way")
        #expect(top([sibling]) > node.maxY, "below, off the sibling")
        #expect(top([sibling, sibling.offsetBy(dx: 0, dy: 180)]) < node.minY, "no better below: above")
        let low = node.offsetBy(dx: 0, dy: 110)
        #expect(top([sibling.offsetBy(dx: 0, dy: 110)], node: low) < low.minY, "never off the canvas")
    }

    /// Hidden is not enough: VoiceOver still presses SwiftUI buttons there.
    @Test func hiddenToolsLeaveTheCanvas() throws {
        let (document, controller) = try open()
        defer { document.close() }
        let (canvas, chrome) = (controller.canvas, controller.drawingChrome)
        #expect(chrome.palette?.superview === canvas)
        #expect(chrome.starters?.superview == nil, "only a blank page offers starters")
        #expect(chrome.stylePanel?.superview == nil)
        controller.insertDrawings(
            [DrawElement(id: "box", kind: .rectangle, x: 0, y: 0, width: 90, height: 60)], name: "Box")
        canvas.board.select(Set(document.model.drawings?.map(\.id) ?? []))
        #expect(chrome.stylePanel?.superview === canvas)
        #expect((chrome.stylePanel?.frame.height ?? 0) > 100)
        chrome.isSuppressed = true
        #expect(chrome.palette?.superview == nil && chrome.stylePanel?.superview == nil)
        chrome.isSuppressed = false
        #expect(chrome.palette?.superview === canvas && chrome.stylePanel?.superview === canvas)
    }

    @Test func theStylePanelKeepsOffTheDrawing() {
        let left = CGRect(x: 10, y: 100, width: 196, height: 500)
        let right = CGRect(x: 694, y: 100, width: 196, height: 500)
        let box = CGRect(x: 80, y: 250, width: 160, height: 90)
        let arrow = CGRect(x: 246, y: 295, width: 208, height: 9)
        let far = CGRect(x: 700, y: 250, width: 160, height: 90)
        func onRight(_ now: Bool, _ selected: CGRect, _ others: [CGRect]) -> Bool {
            DrawingChromeController.belongsOnRight(
                now: now, left: left, right: right, selected: selected, others: others)
        }
        #expect(onRight(false, box, [box]), "never over the selection")
        #expect(onRight(true, arrow, [box, arrow]), "nor over its neighbour")
        #expect(onRight(false, arrow, [box, arrow]))
        #expect(!onRight(true, far, [box, far]))
        #expect(onRight(true, arrow, [box, arrow, far]), "no better side: it stays")
        #expect(!onRight(false, arrow, [box, arrow, far]))
    }

    @Test func theZoomButtonShowsTheZoom() throws {
        let (document, controller) = try open()
        defer { document.close() }
        controller.canvas.zoomToScale(1.5)
        controller.syncZoomPercentage()
        let button = try #require(controller.zoomPopupButton as? NSPopUpButton)
        // A pull-down draws its first item, unless told otherwise.
        #expect((button.cell as? NSPopUpButtonCell)?.usesItemFromMenu == true)
        #expect(
            button.itemTitle(at: 0) == "\(DocumentWindowController.zoomPercent(of: controller.canvas.camera.scale))%")
    }

    @Test func theToolStripFitsTheCanvas() throws {
        let (document, controller) = try open()
        defer { document.close() }
        for (width, mode) in [(1000.0, ViewMode.map), (480, .map), (480, .sideBySide), (1000, .map)] {
            controller.window?.setContentSize(NSSize(width: width, height: 600))
            controller.applyViewMode(mode)
            controller.window?.layoutIfNeeded()
            controller.drawingChrome.layout()
            let strip = try #require(controller.drawingChrome.palette?.frame)
            #expect(strip.minX >= 0 && strip.maxX <= controller.canvas.bounds.width, "\(width), \(mode)")
        }
    }

    @Test func shortcutsAreWrittenAsOnTheKeyboard() {
        func text(_ key: String, _ mask: NSEvent.ModifierFlags) -> String {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: key)
            item.keyEquivalentModifierMask = mask
            return ShortcutsSheet.shortcutText(of: item)
        }
        #expect(text("n", .command) == "⌘N")
        #expect(text("S", .command) == "⇧⌘S")
        #expect(text("\r", [.option, .command]) == "⌥⌘⏎")
        #expect(text(" ", [.control, .option]) == "⌃⌥Space")
        #expect(text("\u{f700}", .command) == "⌘↑" && text("\u{f708}", []) == "F5")
    }

    @Test func theInspectorShowsTheThemesValues() throws {
        let (document, controller) = try open()
        defer { document.close() }
        controller.canvas.setSelection(["b"])
        controller.inspector.refresh()
        let model = controller.inspector.model
        let shown = try #require(controller.canvas.scene?.nodes["b"]?.style)
        #expect(model.value(.fontSize) { $0.fontSize } == Double(shown.font.size))
        #expect(!model.isOverridden(.fontSize))
        model.onStylePatch?(NodeStylePatch(fontSize: 30))
        #expect(model.value(.fontSize) { $0.fontSize } == 30 && model.isOverridden(.fontSize))
        model.onResetKeys?([.fontSize])
        #expect(model.value(.fontSize) { $0.fontSize } == Double(shown.font.size))
        controller.canvas.setSelection(["root", "b"])
        controller.inspector.refresh()
        #expect(model.value(.fontSize) { $0.fontSize } == nil, "they differ")
    }

    @Test func theReplaceRowIsBelowTheFindRow() throws {
        let bar = FindBarView()
        bar.setReplaceVisible(true)
        bar.frame = NSRect(x: 0, y: 0, width: 900, height: 72)
        bar.layoutSubtreeIfNeeded()
        let fields = bar.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? NSTextField }
            .filter(\.isEditable).map { $0.convert($0.bounds, to: bar) }
        #expect(fields.count == 2 && fields.allSatisfy(bar.bounds.contains))
        let editable = bar.subviews.compactMap { $0 as? NSTextField }.filter { $0.isEditable }
        let find = try #require(editable.first)
        #expect(fields.allSatisfy { $0 == find.frame || $0.maxY < find.frame.minY })
    }

    @Test func theOutlineScrollsClearOfOpenBarsAndTheZenTimerFollowsTheView() throws {
        let (document, controller) = try open()
        defer { document.close() }
        controller.applyViewMode(.outline)
        let scroll = try #require(controller.outlineController.view as? NSScrollView)
        let before = scroll.contentInsets.bottom
        controller.focusFind.showFindBar(replace: false)
        let bar = try #require(controller.focusFind.findBarFrame)
        #expect(scroll.contentInsets.bottom == before + bar.height)
        controller.focusFind.hideFindBar()
        #expect(scroll.contentInsets.bottom == before)

        controller.applyViewMode(.map)
        controller.focusFind.zenUsesFullScreen = false
        controller.focusFind.enterZenMode()
        defer { controller.focusFind.exitZenMode() }
        func timer(in view: NSView) -> NSView? { view.subviews.first { $0 is ZenTimerOverlay } }
        #expect(timer(in: controller.canvas) != nil)
        controller.applyViewMode(.outline)
        #expect(timer(in: controller.outlineController.view) != nil)
    }
}
