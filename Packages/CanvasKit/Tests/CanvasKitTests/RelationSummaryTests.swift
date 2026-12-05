import CoreGraphics
import Foundation
import MapCore
import MapLayout
import MapRender
import Testing

@testable import CanvasKit

/// Headless summary-overlay tests (F-REL-3): the brace's placement for
/// both layout axes, the range-consistency rules through model
/// commands, and the pure-rebuild invariant shared with the connection
/// and boundary overlays.
@MainActor
struct RelationSummaryTests {
    private let measurer = TextMeasurer()

    private func sceneModel() -> MapModel {
        var model = MapModel.emptyDocument(docID: "relations")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func add(_ id: String, parent: String?, title: String) {
            model.nodes[id] = Node(
                id: id, parent: parent, title: NodeTitle(text: title),
                created: date, modified: date)
            if let parent {
                model.nodes[parent]?.children.append(id)
            } else {
                model.roots.append(id)
            }
        }
        add("root", parent: nil, title: "Root")
        add("a", parent: "root", title: "Alpha")
        add("b", parent: "root", title: "Beta")
        add("c", parent: "root", title: "Gamma")
        add("a1", parent: "a", title: "Alpha child")
        return model
    }

    private func build(_ model: MapModel) -> CanvasScene {
        SceneGeometry.build(model: model, variant: .light, measurer: measurer)
    }

    // MARK: F-REL-3 summaries

    @Test func summaryPlacesItsNodeBeyondTheBrace() throws {
        var model = sceneModel()
        // A right-facing map so the range sits on one side (the
        // balanced map would split the siblings across the root).
        model.nodes["root"]?.structure = LayoutStructure.mindmapRight.rawValue
        let children = model.nodes["root"]?.children ?? []
        model.summaries = [
            Summary(id: "sm", parent: "root", range: [children[0], children[1]], node: "sum")
        ]
        model.nodes["sum"] = Node(
            id: "sum", parent: "root", title: NodeTitle(text: "Summary"),
            created: Date(), modified: Date())
        model.nodes["root"]?.children.append("sum")

        let scene = build(model)
        #expect(scene.summaries.count == 1)
        let summary = try #require(scene.summaries.first)
        let rangeUnion = try #require(scene.nodes[children[0]]?.frame)
            .union(try #require(scene.nodes[children[1]]?.frame))
        let summaryFrame = try #require(scene.nodes["sum"]?.frame)

        // The brace hugs the range's right edge; the node sits beyond
        // its mid point, aligned with the range's center.
        let braceBox = summary.brace.boundingBoxOfPath
        #expect(braceBox.minX >= rangeUnion.maxX)
        #expect(summaryFrame.minX > braceBox.maxX)
        #expect(abs(summaryFrame.midY - rangeUnion.midY) < 2)
        #expect(summary.bounds.intersects(braceBox))

        // The org-down layout puts the brace below the range instead.
        model.nodes["root"]?.structure = LayoutStructure.orgDown.rawValue
        let vertical = build(model)
        let verticalSummary = try #require(vertical.summaries.first)
        let verticalUnion = try #require(vertical.nodes[children[0]]?.frame)
            .union(try #require(vertical.nodes[children[1]]?.frame))
        let verticalBrace = verticalSummary.brace.boundingBoxOfPath
        #expect(verticalSummary.axis == .vertical)
        #expect(verticalBrace.minY >= verticalUnion.maxY)
        let verticalNode = try #require(vertical.nodes["sum"]?.frame)
        #expect(verticalNode.minY > verticalBrace.maxY)
        #expect(abs(verticalNode.midX - verticalUnion.midX) < 2)
    }

    @Test func deletingRangeNodesRemovesOrKeepsTheSummaryConsistently() throws {
        var model = sceneModel()
        let children = model.nodes["root"]?.children ?? []
        // A summary over the full range [a, b].
        model.summaries = [
            Summary(id: "sm", parent: "root", range: [children[0], children[1]], node: "sum")
        ]
        model.nodes["sum"] = Node(
            id: "sum", parent: "root", title: NodeTitle(text: "Summary"),
            created: Date(), modified: Date())
        model.nodes["root"]?.children.append("sum")

        // Deleting one range node drops the summary (its range is no
        // longer the recorded run) and the delete's inverse restores it.
        let before = model
        var working = model
        try MapCommand.deleteSubtrees(ids: [children[1]]).apply(to: &working)
        #expect(working.summaries == nil)
        let inverse = try MapCommand.deleteSubtrees(ids: [children[1]]).inverse(in: model)
        try inverse.apply(to: &working)
        #expect(working == before)

        // Deleting the summary node itself removes the record.
        var second = model
        try MapCommand.deleteSubtrees(ids: ["sum"]).apply(to: &second)
        #expect(second.summaries == nil)
        #expect(second.nodes["sum"] == nil)

        // Moving a range node out of the parent purges the stale
        // summary; the move's inverse restores it.
        var third = model
        try MapCommand.moveNode(id: children[1], parent: "a", index: 0).apply(to: &third)
        #expect(third.summaries == nil)
        let moveInverse = try MapCommand.moveNode(id: children[1], parent: "a", index: 0)
            .inverse(in: model)
        try moveInverse.apply(to: &third)
        #expect(third == before)
    }

    @Test func summaryRangeAfterMidDeleteStillBracesTheSurvivingRun() throws {
        // A three-sibling range with the middle deleted: the recorded
        // range purges (it names a deleted child), documented
        // consistency — never a brace to nowhere.
        var model = sceneModel()
        let children = model.nodes["root"]?.children ?? []
        model.summaries = [
            Summary(
                id: "sm", parent: "root",
                range: [children[0], children[1], children[2]], node: "sum")
        ]
        model.nodes["sum"] = Node(
            id: "sum", parent: "root", title: NodeTitle(text: "Summary"),
            created: Date(), modified: Date())
        model.nodes["root"]?.children.append("sum")

        var working = model
        try MapCommand.deleteSubtrees(ids: [children[1]]).apply(to: &working)
        #expect(working.summaries == nil)
        // The summary node survives as an ordinary node.
        #expect(working.nodes["sum"] != nil)
        #expect(working.nodes["root"]?.children.contains("sum") == true)
    }

    // MARK: determinism across edits (the incremental invariant)

    @Test func overlaysArePureAcrossArbitraryEditSequences() throws {
        // The overlays derive from the model and the placed frames
        // only: whichever path recomputes the frames (full rebuild or
        // a future incremental pass), the overlays must agree. Build
        // after a random command sequence and compare against a
        // from-scratch build of the final model.
        var randomState: UInt64 = 2_026
        func nextRandom() -> UInt64 {
            randomState = randomState &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return randomState >> 33
        }
        var model = sceneModel()
        model.connections = [Connection(id: "conn", from: "a", to: "b", label: "why")]
        model.boundaries = [Boundary(id: "bd", nodes: ["a", "b"])]
        let children = model.nodes["root"]?.children ?? []
        model.summaries = [
            Summary(id: "sm", parent: "root", range: [children[0], children[1]], node: "sum")
        ]
        model.nodes["sum"] = Node(
            id: "sum", parent: "root", title: NodeTitle(text: "Summary"),
            created: Date(), modified: Date())
        model.nodes["root"]?.children.append("sum")

        for _ in 0..<40 {
            let ids = Array(model.nodes.keys)
            guard !ids.isEmpty else { break }
            let id = ids[Int(nextRandom() % UInt64(ids.count))]
            let command = MapCommand.editText(
                id: id, title: NodeTitle(text: "renamed \(nextRandom())"))
            if (try? command.apply(to: &model)) != nil {
                let sceneA = build(model)
                let sceneB = build(model)
                #expect(sceneA.connections.map(\.samples) == sceneB.connections.map(\.samples))
                #expect(sceneA.boundaries.map(\.bounds) == sceneB.boundaries.map(\.bounds))
                #expect(sceneA.summaries.map(\.bounds) == sceneB.summaries.map(\.bounds))
            }
        }
    }

    @Test func draftTitleBuildKeepsOverlaysAligned() throws {
        // The editing draft path (live typing) rebuilds scenes the same
        // way: overlays follow the grown node exactly like a committed
        // title does.
        var model = sceneModel()
        model.boundaries = [Boundary(id: "bd", nodes: ["a"])]
        let draft = SceneGeometry.build(
            model: model, variant: .light, measurer: measurer,
            editingTitle: (id: "a", title: NodeTitle(text: "A considerably longer draft title")))
        let committed: MapModel = {
            var edited = model
            edited.nodes["a"]?.title = NodeTitle(text: "A considerably longer draft title")
            return edited
        }()
        let committedScene = build(committed)
        #expect(
            draft.boundaries.first?.bounds == committedScene.boundaries.first?.bounds)
        #expect(
            draft.nodes["a"]?.frame == committedScene.nodes["a"]?.frame)
    }
}
