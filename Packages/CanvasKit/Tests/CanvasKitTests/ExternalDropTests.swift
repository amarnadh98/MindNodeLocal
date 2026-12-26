import AppKit
import CoreGraphics
import Foundation
import MapCore
import Testing

@testable import CanvasKit

/// External-drop routing (SPEC §6.2, F-OUT-4): the canvas registers the
/// text/Markdown/OPML/URL flavours, classifies a pasteboard correctly,
/// resolves the node under the pointer, and rings it as a drop target
/// without moving the selection.
@MainActor
struct ExternalDropTests {
    private func dropModel() -> MapModel {
        var model = MapModel.emptyDocument(docID: "drop")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        model.nodes["root"] = Node(
            id: "root", title: NodeTitle(text: "Root"), created: date, modified: date)
        model.roots = ["root"]
        return model
    }

    private func makePasteboard(_ configure: (NSPasteboardItem) -> Void) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("arbor-drop-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        configure(item)
        pasteboard.writeObjects([item])
        return pasteboard
    }

    @Test func registersEveryExternalDropFlavour() {
        let types = Set(CanvasView.dropTypes)
        #expect(types.contains(.fileURL))
        #expect(types.contains(.png))
        #expect(types.contains(.tiff))
        #expect(types.contains(.string))
        #expect(types.contains(.URL))
        #expect(types.contains(CanvasDropClassifier.markdownType))
        #expect(types.contains(CanvasDropClassifier.opmlType))
    }

    @Test func classifiesTextMarkdownAndOPML() throws {
        let plain = makePasteboard { $0.setString("Root\n\tChild", forType: .string) }
        let plainText = try #require(CanvasDropClassifier.text(from: plain))
        #expect(plainText.format == .auto)
        #expect(plainText.text == "Root\n\tChild")

        let markdown = makePasteboard {
            $0.setString("- Plan\n    - First", forType: CanvasDropClassifier.markdownType)
        }
        let markdownText = try #require(CanvasDropClassifier.text(from: markdown))
        #expect(markdownText.format == .markdown)

        let opml = makePasteboard {
            $0.setString("<opml><body></body></opml>", forType: CanvasDropClassifier.opmlType)
        }
        let opmlText = try #require(CanvasDropClassifier.text(from: opml))
        #expect(opmlText.format == .opml)
    }

    @Test func classifiesURLWithPageTitleButNotItsOwnString() throws {
        let pasteboard = makePasteboard {
            $0.setString("https://example.com/page", forType: .URL)
            $0.setString("Example Page", forType: .string)
        }
        let dropped = try #require(CanvasDropClassifier.url(from: pasteboard))
        #expect(dropped.url == "https://example.com/page")
        #expect(dropped.title == "Example Page")
        #expect(CanvasDropClassifier.text(from: pasteboard) == nil)
    }

    @Test func bareURLStringIsAURLDrop() throws {
        let pasteboard = makePasteboard {
            $0.setString("https://example.com/page", forType: .string)
        }
        let dropped = try #require(CanvasDropClassifier.url(from: pasteboard))
        #expect(dropped.url == "https://example.com/page")
        #expect(dropped.title == nil)
    }

    @Test func onlyWebMailAndFileSchemesBecomeLinkNodes() throws {
        for url in [
            "https://example.com/page",
            "http://example.com/page",
            "mailto:hi@example.com",
            "file:///tmp/notes.md",
        ] {
            let pasteboard = makePasteboard { $0.setString(url, forType: .string) }
            #expect(CanvasDropClassifier.url(from: pasteboard)?.url == url)
        }

        // Any other scheme is outline text, not a link (ADR-0042).
        let todo = makePasteboard { $0.setString("todo:call", forType: .string) }
        #expect(CanvasDropClassifier.url(from: todo) == nil)
        let text = try #require(CanvasDropClassifier.text(from: todo))
        #expect(text.text == "todo:call")
        #expect(text.format == .auto)

        let declared = makePasteboard { $0.setString("todo:call", forType: .URL) }
        #expect(CanvasDropClassifier.url(from: declared) == nil)
    }

    @Test func hoverValidationReadsOnlyDeclaredTypes() {
        let provider = CountingStringProvider()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("arbor-drop-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        pasteboard.writeObjects([item])
        provider.requested = false

        #expect(CanvasDropClassifier.declares(CanvasView.dropTypes, on: pasteboard))
        #expect(provider.requested == false)
    }

    @Test func ignoresDragsFromTheCanvasOwnTextEditors() {
        #expect(CanvasView.isInternalDragSource(FakeEditorView()))
        #expect(CanvasView.isInternalDragSource(nil) == false)
        #expect(CanvasView.isInternalDragSource(NSView()) == false)
    }

    @Test func markdownFileURLsAreReadAsText() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("arbor-drop-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try "- Plan\n    - First".write(to: url, atomically: true, encoding: .utf8)

        let pasteboard = makePasteboard { item in
            item.setData(url.dataRepresentation, forType: .fileURL)
        }
        let files = CanvasDropClassifier.fileURLs(from: pasteboard)
        #expect(files == [url])
        let text = try #require(CanvasDropClassifier.text(fromFileURLs: files))
        #expect(text.format == .markdown)
        #expect(text.text.contains("- Plan"))
    }

    @Test func resolvesTheDropTargetUnderThePointer() throws {
        let model = dropModel()
        let scene = SceneGeometry.build(
            model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer)
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.scene = scene

        let frame = try #require(scene.nodes["root"]?.frame)
        let centre = view.camera.screenPoint(for: CGPoint(x: frame.midX, y: frame.midY))
        #expect(view.dropTargetID(at: centre) == "root")

        let empty = view.camera.screenPoint(for: CGPoint(x: -4000, y: -4000))
        #expect(view.dropTargetID(at: empty) == nil)
    }

    @Test func dropHighlightRingsTheTargetWithoutChangingSelection() throws {
        let model = dropModel()
        let scene = SceneGeometry.build(
            model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer)
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.scene = scene
        view.setSelection([])

        view.overlays.showDropHighlight(view, id: "root")
        #expect(view.overlays.dropHighlightID == "root")
        #expect(view.selection.isEmpty)

        view.scene = scene
        #expect(view.overlays.dropHighlightID == "root")

        view.overlays.clearDropHighlight()
        #expect(view.overlays.dropHighlightID == nil)
    }

    @Test func routesTextAndURLDropsToTheHostClosures() throws {
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        var droppedText: String?
        var droppedFormat: CanvasDropTextFormat?
        var droppedTextTarget: String?
        var droppedTextPoint: CGPoint?
        var droppedURL: String?
        var droppedTitle: String?
        var droppedURLTarget: String?
        var droppedURLPoint: CGPoint?
        view.onDropText = { text, format, nodeID, point in
            droppedText = text
            droppedFormat = format
            droppedTextTarget = nodeID
            droppedTextPoint = point
        }
        view.onDropURL = { url, title, nodeID, point in
            droppedURL = url
            droppedTitle = title
            droppedURLTarget = nodeID
            droppedURLPoint = point
        }

        let textBoard = makePasteboard {
            $0.setString("- Plan\n    - First", forType: CanvasDropClassifier.markdownType)
        }
        let point = CGPoint(x: 12, y: 34)
        #expect(view.performDrop(textBoard, targetID: "root", modelPoint: point))
        #expect(droppedText == "- Plan\n    - First")
        #expect(droppedFormat == .markdown)
        #expect(droppedTextTarget == "root")
        #expect(droppedTextPoint == point)

        let urlBoard = makePasteboard {
            $0.setString("https://example.com", forType: .URL)
            $0.setString("Example", forType: .string)
        }
        #expect(view.performDrop(urlBoard, targetID: nil, modelPoint: point))
        #expect(droppedURL == "https://example.com")
        #expect(droppedTitle == "Example")
        #expect(droppedURLTarget == nil)
        #expect(droppedURLPoint == point)
    }

    @Test func fileURLDropsStayOnTheFileAttachmentPath() throws {
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        var droppedFiles: [URL]?
        var droppedText = false
        var droppedURL = false
        view.onDropFiles = { urls, _, _ in droppedFiles = urls }
        view.onDropText = { _, _, _, _ in droppedText = true }
        view.onDropURL = { _, _, _, _ in droppedURL = true }

        for ext in ["png", "pdf"] {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("arbor-drop-\(UUID().uuidString).\(ext)")
            defer { try? FileManager.default.removeItem(at: url) }
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: url)

            // A file drag also carries a filename string; the file URL
            // must win (ADR-0042), never a one-row text or link node.
            let board = makePasteboard { item in
                item.setData(url.dataRepresentation, forType: .fileURL)
                item.setString(url.lastPathComponent, forType: .string)
            }
            droppedFiles = nil
            droppedText = false
            droppedURL = false

            #expect(view.performDrop(board, targetID: "root", modelPoint: .zero))
            #expect(droppedFiles == [url])
            #expect(droppedText == false)
            #expect(droppedURL == false)
        }
    }

    @Test func oversizedTextDropsAreConsumedWithoutInserting() throws {
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        var dropped = false
        view.onDropText = { _, _, _, _ in dropped = true }
        let huge = String(repeating: "x", count: CanvasDropClassifier.maximumTextBytes + 1)
        let board = makePasteboard { $0.setString(huge, forType: .string) }

        #expect(view.performDrop(board, targetID: nil, modelPoint: .zero))
        #expect(dropped == false)
    }

    @Test func insertIndexLandsAfterTheTargetInDisplayedOrder() throws {
        var model = MapModel.emptyDocument(docID: "outline")
        model.nodes["root"] = Node(id: "root", title: NodeTitle(text: "Root"))
        model.roots = ["root"]
        model.nodes["right"] = Node(
            id: "right", parent: "root", title: NodeTitle(text: "Right"), side: .right)
        model.nodes["left"] = Node(
            id: "left", parent: "root", title: NodeTitle(text: "Left"), side: .left)
        model.nodes["root"]?.children = ["right", "left"]
        let sides: (String) -> SidePin? = { model.nodes[$0]?.side }

        let right = try #require(
            OutlineCommands.insertIndex(below: "right", in: model, sideOf: sides))
        #expect(right.parent == "root")
        #expect(right.index == 1)

        // On the left side "below" in display order is a lower model
        // index: inserting before the target in the array displays after
        // it once the left column is reversed.
        let left = try #require(
            OutlineCommands.insertIndex(below: "left", in: model, sideOf: sides))
        #expect(left.parent == "root")
        #expect(left.index == 1)
    }
}

@MainActor
private final class FakeEditorView: NSView, CanvasInternalDragSource {}

/// Proves hover validation never asks for the payload: the flag flips
/// only when the pasteboard actually materialises the string.
private final class CountingStringProvider: NSObject, NSPasteboardItemDataProvider {
    nonisolated(unsafe) var requested = false

    func pasteboard(
        _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
        provideDataForType type: NSPasteboard.PasteboardType
    ) {
        requested = true
        item.setString("- Late", forType: .string)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}
}
