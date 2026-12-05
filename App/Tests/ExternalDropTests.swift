import AppKit
import CanvasKit
import Foundation
import MapCore
import MapIO
import Testing

@testable import Arbor

/// Hosted external-drop tests (SPEC §6.2, F-OUT-4), mirroring
/// `ClipboardTests`: a dropped hierarchy is one undo step with fresh
/// ids, a URL drop carries its link, and an outline drop parents the
/// parsed rows on the target.
@MainActor
struct ExternalDropTests {
    /// root ─ a (leaf), b (leaf).
    private static func dropModel(folded: Set<String> = []) -> MapModel {
        var model = MapModel.emptyDocument(docID: "drops")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for (id, parent) in [("root", nil as String?), ("a", "root"), ("b", "root")] {
            model.nodes[id] = Node(
                id: id, parent: parent, title: NodeTitle(text: "node \(id)"),
                folded: folded.contains(id), created: date, modified: date)
            if let parent {
                model.nodes[parent]?.children.append(id)
            } else {
                model.roots.append(id)
            }
        }
        return model
    }

    @Test func textDropOntoNodeBuildsHierarchyInOneUndoStep() throws {
        let (document, controller) = try makeShownDropDocument()
        document.undoManager?.groupsByEvent = false

        controller.performTextDrop(
            "- Plan\n    - First\n    - Second", format: .auto, onto: "a", at: .zero)

        let planID = try #require(document.model.nodes["a"]?.children.last)
        let plan = try #require(document.model.nodes[planID])
        #expect(plan.title.text == "Plan")
        #expect(
            plan.children.map { document.model.nodes[$0]?.title.text ?? "" }
                == ["First", "Second"])
        #expect(controller.canvas.selection == [planID])

        document.undoManager?.undo()
        #expect(document.model.nodes[planID] == nil)
        #expect(document.model.nodes["a"]?.children.isEmpty == true)

        document.close()
    }

    @Test func opmlDropUsesTheDeclaredFormat() throws {
        let (document, controller) = try makeShownDropDocument()
        document.undoManager?.groupsByEvent = false
        let opml = """
            <opml version="2.0"><body>
            <outline text="Outline Root"><outline text="Child"/></outline>
            </body></opml>
            """

        controller.performTextDrop(opml, format: .opml, onto: "a", at: .zero)

        let rootID = try #require(document.model.nodes["a"]?.children.last)
        #expect(document.model.nodes[rootID]?.title.text == "Outline Root")
        let childID = try #require(document.model.nodes[rootID]?.children.last)
        #expect(document.model.nodes[childID]?.title.text == "Child")

        document.undoManager?.undo()
        #expect(document.model.nodes[rootID] == nil)

        document.close()
    }

    @Test func urlDropCreatesOneLinkedNode() throws {
        let (document, controller) = try makeShownDropDocument()
        document.undoManager?.groupsByEvent = false

        controller.performURLDrop(
            "https://example.com/page", title: "Example Page", onto: "a", at: .zero)

        let id = try #require(document.model.nodes["a"]?.children.last)
        let node = try #require(document.model.nodes[id])
        #expect(node.title.text == "Example Page")
        #expect(node.link == "https://example.com/page")

        controller.performURLDrop("https://example.com/raw", title: nil, onto: "a", at: .zero)
        let rawID = try #require(document.model.nodes["a"]?.children.last)
        #expect(document.model.nodes[rawID]?.title.text == "https://example.com/raw")
        #expect(document.model.nodes[rawID]?.link == "https://example.com/raw")

        document.undoManager?.undo()
        #expect(document.model.nodes[rawID] == nil)
        #expect(document.model.nodes[id] != nil)

        document.close()
    }

    @Test func emptyCanvasTextDropCreatesAFloatingRoot() throws {
        let (document, controller) = try makeShownDropDocument()
        document.undoManager?.groupsByEvent = false
        controller.canvas.setSelection([])
        let rootsBefore = document.model.roots.count

        controller.performTextDrop(
            "Dropped\n\tChild", format: .auto, onto: nil, at: CGPoint(x: 320, y: 240))

        #expect(document.model.roots.count == rootsBefore + 1)
        let rootID = try #require(document.model.roots.last)
        let root = try #require(document.model.nodes[rootID])
        #expect(root.title.text == "Dropped")
        #expect(root.offset != nil)
        let childID = try #require(root.children.last)
        #expect(document.model.nodes[childID]?.title.text == "Child")

        document.undoManager?.undo()
        #expect(document.model.roots.count == rootsBefore)

        document.close()
    }

    @Test func textDropOntoFoldedNodeUnfoldsInTheSameUndoStep() throws {
        let (document, controller) = try makeShownDropDocument(folded: ["a"])
        document.undoManager?.groupsByEvent = false
        #expect(document.model.nodes["a"]?.folded == true)

        controller.performTextDrop("Kid", format: .auto, onto: "a", at: .zero)

        let kidID = try #require(document.model.nodes["a"]?.children.last)
        #expect(document.model.nodes["a"]?.folded == false)
        #expect(controller.canvas.selection == [kidID])

        document.undoManager?.undo()
        #expect(document.model.nodes["a"]?.folded == true)
        #expect(document.model.nodes[kidID] == nil)

        document.close()
    }

    @Test func outlineDropOnARowParentsTheHierarchyThere() throws {
        let (document, controller) = try makeShownDropDocument()
        document.undoManager?.groupsByEvent = false
        let outline = controller.outlineController

        let action = try #require(
            outline.dataSource.externalDropAction(
                .text("- Kid\n    - Grand", nil), parent: "a", index: 0, unfold: nil))
        outline.perform(action)

        let kidID = try #require(document.model.nodes["a"]?.children.first)
        #expect(document.model.nodes[kidID]?.title.text == "Kid")
        let grandID = try #require(document.model.nodes[kidID]?.children.last)
        #expect(document.model.nodes[grandID]?.title.text == "Grand")

        document.undoManager?.undo()
        #expect(document.model.nodes[kidID] == nil)

        document.close()
    }

    @Test func outlineDropTargetResolutionParentsRowsAndSplitsGaps() throws {
        let (document, controller) = try makeShownDropDocument()
        let source = controller.outlineController.dataSource

        let onRow = try #require(
            source.externalInsertion(item: "a", index: NSOutlineViewDropOnItemIndex))
        #expect(onRow.parent == "a")
        #expect(onRow.index == 0)

        // A gap below the first root section appends the next root.
        let gap = try #require(source.externalInsertion(item: nil, index: 1))
        #expect(gap.parent == nil)
        #expect(gap.index == 1)

        document.close()
    }

    @Test func outlineHoverChecksTypesOnlyAndAcceptRejectsNonOutlineFiles() throws {
        let (document, controller) = try makeShownDropDocument()
        let source = controller.outlineController.dataSource

        let textBoard = NSPasteboard(name: NSPasteboard.Name("arbor-drop-\(UUID().uuidString)"))
        textBoard.clearContents()
        let textItem = NSPasteboardItem()
        textItem.setString("- Kid", forType: CanvasDropClassifier.markdownType)
        textBoard.writeObjects([textItem])
        #expect(source.hasExternalPayload(from: textBoard))

        // Hover checks declared types only (ADR-0042), so a file passes
        // validation; the accept path reads its extension and rejects it.
        let fileBoard = NSPasteboard(name: NSPasteboard.Name("arbor-drop-\(UUID().uuidString)"))
        fileBoard.clearContents()
        let fileItem = NSPasteboardItem()
        let pdf = URL(fileURLWithPath: "/tmp/arbor-drop.pdf")
        fileItem.setData(pdf.dataRepresentation, forType: .fileURL)
        fileBoard.writeObjects([fileItem])
        #expect(source.hasExternalPayload(from: fileBoard))
        #expect(source.externalPayload(from: fileBoard) == nil)

        document.close()
    }

    // MARK: helpers

    private func makeShownDropDocument(folded: Set<String> = []) throws
        -> (MapDocument, DocumentWindowController)
    {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("drops-\(UUID().uuidString).arbor")
        defer { try? FileManager.default.removeItem(at: url) }
        try ArborPackage.write(
            Self.dropModel(folded: folded), meta: PackageMeta(docID: "drops"), to: url)

        let document = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: url, ofType: AppIdentity.documentUTI) as? MapDocument)
        document.makeWindowControllers()
        let controller = try #require(
            document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        return (document, controller)
    }
}
