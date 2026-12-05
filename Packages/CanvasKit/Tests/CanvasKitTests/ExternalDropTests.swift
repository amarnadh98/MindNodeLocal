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
        var textDrop: (String, CanvasDropTextFormat, String?, CGPoint)?
        var urlDrop: (String, String?, String?, CGPoint)?
        view.onDropText = { text, format, nodeID, point in
            textDrop = (text, format, nodeID, point)
        }
        view.onDropURL = { url, title, nodeID, point in
            urlDrop = (url, title, nodeID, point)
        }

        let textBoard = makePasteboard {
            $0.setString("- Plan\n    - First", forType: CanvasDropClassifier.markdownType)
        }
        let point = CGPoint(x: 12, y: 34)
        #expect(view.performDrop(textBoard, targetID: "root", modelPoint: point))
        #expect(textDrop?.0 == "- Plan\n    - First")
        #expect(textDrop?.1 == .markdown)
        #expect(textDrop?.2 == "root")
        #expect(textDrop?.3 == point)

        let urlBoard = makePasteboard {
            $0.setString("https://example.com", forType: .URL)
            $0.setString("Example", forType: .string)
        }
        #expect(view.performDrop(urlBoard, targetID: nil, modelPoint: point))
        #expect(urlDrop?.0 == "https://example.com")
        #expect(urlDrop?.1 == "Example")
        #expect(urlDrop?.2 == nil)
        #expect(urlDrop?.3 == point)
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
