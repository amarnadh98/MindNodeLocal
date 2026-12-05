import AppKit
import CanvasKit
import CoreGraphics
import Foundation
import MapCore
import MapRender
import Testing

@testable import Arbor

/// Hosted tests for the deepened M4 outline (F-OUT-2/5/6): variable
/// row heights with note previews, re-wrap on a width change, the
/// open-tasks-only filter (including the recently-inserted allowance),
/// type-select, tag/value indicators, decoded thumbnails and the
/// persisted options behind View ▸ Outline Options.
@MainActor
struct OutlineDepthTests {
    @Test func notePreviewGrowsTheRowAndMultiLineTitlesWrap() throws {
        try withTestPreferences {
            let (document, controller) = try Self.makeShownDocument()
            defer { document.close() }
            let outline = controller.outlineController
            let rootID = try #require(document.model.roots.first)
            let longTitle = "A deliberately long outline title that has to wrap onto a second line in a narrow pane"
            let node = Node(
                id: "note-row", title: NodeTitle(text: longTitle),
                note: "First note line\nSecond note line\nThird line stays hidden")
            try document.store.perform(.addChild(parent: rootID, index: nil, node: node))

            controller.showOutlineViewAction(nil)
            OutlinePreferences.set(.notes, value: false)
            outline.reloadOptions()
            let withoutNotes = outline.height(ofRow: "note-row")

            let content = try #require(outline.content(for: "note-row"))
            #expect(content.notePreview == nil)

            OutlinePreferences.set(.notes, value: true)
            outline.reloadOptions()
            let withNotes = outline.height(ofRow: "note-row")

            #expect(withoutNotes > OutlineViewController.rowHeight)
            #expect(withNotes > withoutNotes)
            // The preview keeps only the first two lines.
            #expect(
                try #require(outline.content(for: "note-row")).notePreview
                    == "First note line\nSecond note line")
        }
    }

    /// F-OUT-5: the row height is a function of the width it is drawn
    /// at. Resizing the column must re-wrap the same title, and the
    /// memo must not hand back the stale (wider) measurement.
    @Test func resizingTheColumnRewrapsRowHeights() throws {
        try withTestPreferences {
            let (document, controller) = try Self.makeShownDocument()
            defer { document.close() }
            let outline = controller.outlineController
            let rootID = try #require(document.model.roots.first)
            let longTitle =
                "A long title that comfortably fits on one line in a wide outline "
                + "but needs three when the pane narrows"
            try document.store.perform(
                .addChild(
                    parent: rootID, index: nil,
                    node: Node(id: "wrap", title: NodeTitle(text: longTitle))))
            controller.showOutlineViewAction(nil)
            outline.outlineView.setFrameSize(NSSize(width: 900, height: 600))
            let column = try #require(outline.outlineView.tableColumns.first)

            column.width = 600
            outline.recalculateRowHeightsForWidthChange()
            let wide = outline.height(ofRow: "wrap")

            column.width = 180
            outline.recalculateRowHeightsForWidthChange()
            let narrow = outline.height(ofRow: "wrap")

            #expect(wide > OutlineViewController.rowHeight)
            #expect(narrow > wide)
        }
    }

    /// First show: the window hands the outline a zero width before it
    /// lays out, so heights must be DEFERRED, never measured against a
    /// fallback; the real width then re-measures every row.
    @Test func rowHeightsDeferUntilTheViewHasARealWidth() throws {
        try withTestPreferences {
            // No window yet: this is exactly the moment `showWindow`
            // asks for the first row heights.
            let (document, controller) = try Self.makeDocument(shown: false)
            defer { document.close() }
            let outline = controller.outlineController
            try document.store.perform(
                .addRoot(index: nil, node: Node(id: "root", title: NodeTitle(text: "Root"))))
            try document.store.perform(
                .addChild(
                    parent: "root", index: nil,
                    node: Node(
                        id: "deferred",
                        title: NodeTitle(
                            text:
                                "A title long enough that its wrapped height is clearly taller than the minimum row"
                        ))))

            // Zero-width view: no measurement, no memoized guess.
            outline.outlineView.setFrameSize(.zero)
            outline.heightCache.removeAll()
            #expect(outline.rowContentWidth(depth: 0) == nil)
            #expect(outline.height(ofRow: "deferred") == OutlineViewController.rowHeight)
            #expect(outline.heightCache["deferred"] == nil)

            // The view reaches its real width: the same row is measured.
            let column = try #require(outline.outlineView.tableColumns.first)
            column.width = 240
            outline.outlineView.setFrameSize(NSSize(width: 240, height: 600))
            outline.recalculateRowHeightsForWidthChange()
            #expect(outline.height(ofRow: "deferred") > OutlineViewController.rowHeight)
        }
    }

    /// F-OUT-2: hiding the tag pills must keep the tag DATA, so the
    /// trailing tag glyph (the indicator) replaces the pills instead of
    /// both disappearing.
    @Test func hidingTagPillsSwapsThemForTheTrailingTagGlyph() throws {
        try withTestPreferences {
            let (document, controller) = try Self.makeShownDocument()
            defer { document.close() }
            let outline = controller.outlineController
            let rootID = try #require(document.model.roots.first)
            try document.store.perform(
                .setTags([Tag(id: "t1", name: "Research", color: "#3366CC")]))
            try document.store.perform(
                .addChild(
                    parent: rootID, index: nil,
                    node: Node(
                        id: "tagged", title: NodeTitle(text: "Tagged"), tags: ["t1"])))

            controller.showOutlineViewAction(nil)
            OutlinePreferences.set(.tags, value: false)
            outline.reloadOptions()

            let content = try #require(outline.content(for: "tagged"))
            // The decoration still carries the pill value…
            #expect(content.tags.map(\.name) == ["Research"])
            // …the pills are hidden, but the trailing glyph is drawn.
            let frames = OutlineRowMetrics.layout(
                node: content.node, decorations: content.decorations,
                options: content.options, width: 400)
            #expect(frames.tagsRect == nil)
            #expect(frames.indicatorsRect != nil)

            OutlinePreferences.set(.tags, value: true)
            outline.reloadOptions()
            let withPills = try #require(outline.content(for: "tagged"))
            let pillFrames = OutlineRowMetrics.layout(
                node: withPills.node, decorations: withPills.decorations,
                options: withPills.options, width: 400)
            #expect(pillFrames.tagsRect != nil)
        }
    }

    /// F-CNT-2: a thumbnail decoded after the pane opened must reach
    /// the already-built row (the async completion used to refresh only
    /// the canvas).
    @Test func aDecodedThumbnailReloadsTheImageRow() throws {
        try withTestPreferences {
            let (document, controller) = try Self.makeShownDocument()
            defer { document.close() }
            let outline = controller.outlineController
            let rootID = try #require(document.model.roots.first)
            var decoded = false
            outline.thumbnailProvider = { _ in decoded ? Self.stampImage : nil }
            try document.store.perform(
                .addChild(
                    parent: rootID, index: nil,
                    node: Node(
                        id: "picture", title: NodeTitle(text: "Picture"),
                        image: NodeImage(asset: "photo.png", size: [200, 120]))))

            controller.showOutlineViewAction(nil)
            let row = outline.outlineView.row(forItem: "picture")
            #expect(row >= 0)
            #expect(Self.thumbnailVisible(outline, row: row) == false)

            // The decode lands: the same path MediaCoordinator takes.
            decoded = true
            outline.refreshMedia()
            #expect(Self.thumbnailVisible(outline, row: row) == true)
        }
    }

    @Test func openTasksOnlyShowsOpenTasksAndTheirAncestors() throws {
        try withTestPreferences {
            let (document, controller) = try Self.makeShownDocument()
            defer { document.close() }
            let outline = controller.outlineController
            let rootID = try #require(document.model.roots.first)

            try document.store.perform(
                .addChild(
                    parent: rootID, index: nil,
                    node: Node(id: "branch", title: NodeTitle(text: "Branch"))))
            try document.store.perform(
                .addChild(
                    parent: "branch", index: nil,
                    node: Node(
                        id: "open", title: NodeTitle(text: "Open"),
                        task: NodeTask(done: false))))
            try document.store.perform(
                .addChild(
                    parent: rootID, index: nil,
                    node: Node(
                        id: "done", title: NodeTitle(text: "Done"),
                        task: NodeTask(done: true))))
            try document.store.perform(
                .addChild(
                    parent: rootID, index: nil,
                    node: Node(id: "plain", title: NodeTitle(text: "Plain"))))

            controller.showOutlineViewAction(nil)
            OutlinePreferences.set(.openTasksOnly, value: true)
            outline.reloadOptions()
            var displayed = Self.displayedIDs(outline)
            #expect(displayed.contains(rootID))
            #expect(displayed.contains("branch"))
            #expect(displayed.contains("open"))
            #expect(!displayed.contains("done"))
            #expect(!displayed.contains("plain"))

            OutlinePreferences.set(.openTasksOnly, value: false)
            outline.reloadOptions()
            displayed = Self.displayedIDs(outline)
            #expect(displayed.contains("done"))
            #expect(displayed.contains("plain"))
        }
    }

    /// ADR-0047: a drop into the open-tasks view is accepted, so the
    /// dropped rows must stay visible (the allowance) instead of being
    /// filtered away in the same breath. Toggling the filter ends it.
    @Test func droppingANonTaskIntoTheFilterStaysVisibleUntilItToggles() throws {
        try withTestPreferences {
            let (document, controller) = try Self.makeShownDocument()
            defer { document.close() }
            let outline = controller.outlineController
            let rootID = try #require(document.model.roots.first)
            try document.store.perform(
                .addChild(
                    parent: rootID, index: nil,
                    node: Node(
                        id: "open", title: NodeTitle(text: "Open"),
                        task: NodeTask(done: false))))

            controller.showOutlineViewAction(nil)
            OutlinePreferences.set(.openTasksOnly, value: true)
            outline.reloadOptions()

            let action = try #require(
                outline.dataSource.externalDropAction(
                    .text("- Fresh\n    - Deeper", nil), parent: "open", index: 0, unfold: nil))
            outline.perform(action)

            let freshID = try #require(document.model.nodes["open"]?.children.first)
            let fresh = try #require(document.model.nodes[freshID])
            #expect(fresh.task == nil)
            var displayed = Self.displayedIDs(outline)
            #expect(displayed.contains(freshID))
            // The whole dropped subtree survives the filter too.
            let deeperID = try #require(fresh.children.first)
            #expect(displayed.contains(deeperID))

            // Toggling the filter clears the allowance.
            OutlinePreferences.set(.openTasksOnly, value: false)
            outline.reloadOptions()
            OutlinePreferences.set(.openTasksOnly, value: true)
            outline.reloadOptions()
            displayed = Self.displayedIDs(outline)
            #expect(!displayed.contains(freshID))
            #expect(!displayed.contains(deeperID))
        }
    }

    /// VoiceOver (F-OUT-2, SPEC §14.1): the row's value views must read
    /// their content, and the progress ring must not present as a
    /// disabled checkbox.
    @Test func accessoryViewsExposeTheirValuesToVoiceOver() {
        let due = OutlineDueChip(frame: .zero)
        due.badge = DueDateBadge(text: "Today", width: 40, isOverdue: false)
        #expect(due.accessibilityRole() == .staticText)
        #expect(due.accessibilityLabel() == "Due")
        #expect(due.accessibilityValue() as? String == "Today")

        let pills = OutlineTagPillsView(frame: .zero)
        pills.pills = [
            TagPill(name: "Research", colorHex: "#3366CC"),
            TagPill(name: "Work", colorHex: "#AA3333"),
        ]
        #expect(pills.accessibilityRole() == .staticText)
        #expect(pills.accessibilityValue() as? String == "Research, Work")

        let mark = OutlineTaskButton()
        mark.mark = .progress(completed: 3, total: 5)
        #expect(mark.accessibilityRole() == .progressIndicator)
        #expect(mark.accessibilityValue() as? String == "3 of 5 tasks completed")

        mark.mark = .checkbox(done: true)
        #expect(mark.accessibilityRole() == .checkBox)
        #expect(mark.accessibilityValue() as? String == "Completed")
    }

    @Test func typingLettersJumpsToTheNextMatchingRow() throws {
        try withTestPreferences {
            let (document, controller) = try Self.makeShownDocument()
            defer { document.close() }
            let outline = controller.outlineController
            let rootID = try #require(document.model.roots.first)
            for title in ["Alpha", "Beta", "Bravo"] {
                try document.store.perform(
                    .addChild(
                        parent: rootID, index: nil,
                        node: Node(id: title, title: NodeTitle(text: title))))
            }

            controller.showOutlineViewAction(nil)
            outline.selectRows(ids: ["Alpha"])

            // "b" jumps to Beta; "r" continues the prefix to Bravo.
            outline.outlineView.keyDown(with: Self.keyEvent("b"))
            #expect(outline.primarySelectedRowID() == "Beta")
            outline.outlineView.keyDown(with: Self.keyEvent("r"))
            #expect(outline.primarySelectedRowID() == "Bravo")
        }
    }

    @Test func outlineOptionsPersistInUserDefaults() throws {
        try withTestPreferencesSuite { suite in
            #expect(OutlinePreferences.options == OutlineOptions())
            OutlinePreferences.set(.notes, value: true)
            OutlinePreferences.set(.openTasksOnly, value: true)
            #expect(suite.bool(forKey: OutlinePreferences.key(for: .notes)))
            #expect(suite.bool(forKey: OutlinePreferences.key(for: .openTasksOnly)))
            #expect(OutlinePreferences.options.showsNotes)
            #expect(OutlinePreferences.options.showsOpenTasksOnly)

            // Toggling flips the persisted value (tags default on → off).
            #expect(OutlinePreferences.toggle(.tags) == false)
            #expect(
                suite.object(forKey: OutlinePreferences.key(for: .tags)) as? Bool == false)
        }
    }
}
