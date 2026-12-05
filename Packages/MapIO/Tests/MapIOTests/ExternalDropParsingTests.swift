import Foundation
import MapCore
import Testing

@testable import MapIO

/// External-drop parsing (SPEC §6.2): a declared Markdown/OPML format
/// overrides auto-detection, and a dropped URL becomes one link node
/// with the page title when the pasteboard supplied one.
@Suite
struct ExternalDropParsingTests {
    private func targetModel() -> MapModel {
        var model = MapModel.emptyDocument(docID: "drops")
        model.nodes["T"] = Node(id: "T", title: NodeTitle(text: "Target"))
        model.roots = ["T"]
        return model
    }

    @Test func declaredMarkdownFormatWinsOverAutoDetection() throws {
        // Plain text with indentation auto-detects as a tree; the same
        // bytes forced through Markdown become two paragraph roots.
        let text = "Root\n\tChild"

        let auto = try #require(
            try PasteboardParser.pasteCommand(
                fromText: text, parent: "T", index: 0, in: targetModel()))
        let forced = try #require(
            try PasteboardParser.pasteCommand(
                fromText: text, parent: "T", index: 0, format: .markdown, in: targetModel()))

        #expect(anchorCount(auto) == 1)
        #expect(anchorCount(forced) == 2)
    }

    @Test func urlBecomesOneLinkNodeTitledFromThePageTitle() throws {
        let url = "example.com/notes"
        let subtree = try #require(PasteboardParser.urlSubtree(url: url, title: "Example Notes"))
        #expect(subtree.snapshot.title.text == "Example Notes")
        #expect(subtree.snapshot.link == "https://example.com/notes")

        let command = try #require(
            try PasteboardParser.urlCommand(
                url: url, title: "Example Notes", parent: "T", index: 0, in: targetModel()))
        let mapping = try #require(nodeMapping(command))
        let node = try #require(mapping.values.first)
        #expect(node.title.text == "Example Notes")
        #expect(node.link == "https://example.com/notes")
    }

    @Test func urlWithoutTitleOrSchemeUsesItselfAndHttps() throws {
        let subtree = try #require(PasteboardParser.urlSubtree(url: "https://arbor.example/a"))
        #expect(subtree.snapshot.title.text == "https://arbor.example/a")
        #expect(subtree.snapshot.link == "https://arbor.example/a")

        let blankTitle = try #require(
            PasteboardParser.urlSubtree(url: "arbor.example", title: "   "))
        #expect(blankTitle.snapshot.title.text == "arbor.example")
        #expect(blankTitle.snapshot.link == "https://arbor.example")
    }

    @Test func emptyURLParsesNothing() throws {
        #expect(PasteboardParser.urlSubtree(url: "   ") == nil)
        #expect(try PasteboardParser.urlCommand(url: "", parent: nil, index: 0, in: targetModel()) == nil)
    }

    // MARK: helpers

    private func anchorCount(_ command: MapCommand) -> Int {
        if case .insertSubtrees(_, let anchors) = command { return anchors.count }
        return 0
    }

    private func nodeMapping(_ command: MapCommand) -> [String: Node]? {
        if case .insertSubtrees(let mapping, _) = command { return mapping }
        return nil
    }
}
