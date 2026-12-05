import MapCore
import Testing

@testable import CanvasKit

/// Headless tests for the open-tasks filter's "recently inserted"
/// allowance (F-OUT-5, ADR-0047): which node ids a command creates.
struct OutlineFilterAllowanceTests {
    @Test func insertedNodeIDsReportCreatedNodesOnly() {
        let leaf = Node(id: "new-leaf", title: NodeTitle(text: "Leaf"))
        #expect(
            OutlineCommands.insertedNodeIDs(in: .addChild(parent: "a", index: nil, node: leaf))
                == ["new-leaf"])
        #expect(OutlineCommands.insertedNodeIDs(in: .addRoot(index: nil, node: leaf)) == ["new-leaf"])
        // An edit or a reorder within one parent creates nothing.
        #expect(
            OutlineCommands.insertedNodeIDs(
                in: .editText(id: "a", title: NodeTitle(text: "x"))
            ).isEmpty)
        #expect(
            OutlineCommands.insertedNodeIDs(in: .reorderSibling(id: "a", delta: 1)).isEmpty)
        // A moved node is what the user just dropped, so it counts too.
        #expect(
            OutlineCommands.insertedNodeIDs(in: .moveNode(id: "a", parent: "b", index: 0))
                == ["a"])
    }

    @Test func insertedNodeIDsCoverWholeSubtreesAndGroups() {
        let grand = Node(id: "grand", title: NodeTitle(text: "Grand"))
        let great = Node(id: "great", title: NodeTitle(text: "Great"))
        let kid = Node(id: "kid", children: ["grand"], title: NodeTitle(text: "Kid"))
        var grandWithChild = grand
        grandWithChild.children = ["great"]
        let mapping: [String: Node] = ["kid": kid, "grand": grandWithChild, "great": great]
        let anchors = [InsertionAnchor(id: "kid", parent: "a", index: 0)]

        // Either order is a valid walk of the inserted subtree.
        let inserted = OutlineCommands.insertedNodeIDs(
            in: .insertSubtrees(mapping: mapping, anchors: anchors))
        #expect(Set(inserted) == Set(["kid", "grand", "great"]))
        #expect(Set(inserted).count == inserted.count)

        // A drop that also unfolds is grouped; the ids still surface.
        let grouped = OutlineCommands.insertedNodeIDs(
            in: .group(
                name: "Drop",
                commands: [
                    .insertSubtrees(mapping: mapping, anchors: anchors),
                    .setFolded(id: "a", folded: false),
                ]))
        #expect(Set(grouped) == Set(["kid", "grand", "great"]))
    }
}
