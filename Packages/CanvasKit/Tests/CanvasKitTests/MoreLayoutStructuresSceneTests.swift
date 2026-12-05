import CoreGraphics
import Foundation
import MapCore
import MapLayout
import MapRender
import Testing

@testable import CanvasKit

/// F-LAY-5…8 in the scene: every structure builds the whole tree, the
/// connector anchors follow that structure's geometry, and the
/// incremental scene path stays identical to a full rebuild.
struct MoreLayoutStructuresSceneTests {
    private let structures: [LayoutStructure] = [.radial, .treeList, .timeline, .fishbone]

    private func scene(
        _ structure: LayoutStructure, model: MapModel? = nil
    ) -> CanvasScene {
        var model = model ?? sceneModel()
        model.nodes["root"]?.structure = structure.rawValue
        return SceneGeometry.build(
            model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer)
    }

    @Test func everyNewStructureBuildsEveryNodeAndBranch() {
        for structure in structures {
            let scene = scene(structure)
            #expect(scene.nodes.count == 7, "\(structure)")
            #expect(scene.branches.count == 6, "\(structure)")
            #expect(scene.nodes["root"] != nil, "\(structure)")
        }
    }

    @Test func treeListConnectorsUseTheOutlineRail() throws {
        let scene = scene(.treeList)
        let root = try #require(scene.nodes["root"])
        let branch = try #require(scene.branches.first { $0.childID == "branch-0" })
        let child = try #require(scene.nodes["branch-0"])
        #expect(branch.axis == .vertical)
        #expect(branch.direction == .down)
        #expect(abs(branch.from.y - root.frame.maxY) < 0.001)
        // The rail runs between the parent and child columns, left of
        // every sibling row, and enters the child at its left mid-edge.
        #expect(branch.from.x < child.frame.minX)
        #expect(abs(branch.to.x - child.frame.minX) < 0.001)
        #expect(abs(branch.to.y - child.frame.midY) < 0.001)
    }

    /// A wide parent must not drag its connector across the earlier
    /// sibling rows below it. The old bottom-centre → top-centre
    /// anchor pair curved through the first child to reach the second;
    /// the outline rail stays in the column gap instead.
    @Test func treeListWideParentConnectorsNeverCrossASiblingRow() throws {
        let model = sceneModel(
            rootText: "A central idea whose title is far wider than one indent step")
        let scene = scene(.treeList, model: model)
        let root = try #require(scene.nodes["root"])
        let children = model.nodes["root"]?.children ?? []
        let columnX = try #require(children.first.flatMap { scene.nodes[$0]?.frame.minX })
        #expect(root.frame.width > columnX - root.frame.minX, "the wide parent spans past the child column")
        for childID in children {
            let branch = try #require(
                scene.branches.first { $0.parentID == "root" && $0.childID == childID })
            let child = try #require(scene.nodes[childID])
            #expect(abs(branch.to.x - child.frame.minX) < 0.001)
            #expect(branch.from.x <= child.frame.minX)
            for step in 0...99 {
                let point = cubicPoint(
                    from: branch.from, to: branch.to, axis: branch.axis,
                    fraction: CGFloat(step) / 100)
                for siblingID in children where siblingID != childID {
                    let sibling = try #require(scene.nodes[siblingID]?.frame)
                    #expect(
                        !sibling.contains(point),
                        "edge to \(childID) crosses \(siblingID) at t=\(step)/100")
                }
            }
        }
    }

    @Test func timelineStartsWithARightwardSpineThenVerticalMilestones() throws {
        let scene = scene(.timeline)
        let root = try #require(scene.nodes["root"])
        let levelOne = try #require(scene.branches.first { $0.childID == "branch-0" })
        let deeper = try #require(scene.branches.first { $0.childID == "leaf-0-0" })
        #expect(levelOne.axis == .horizontal)
        #expect(levelOne.direction == .right)
        #expect(abs(levelOne.from.x - root.frame.maxX) < 0.001)
        #expect(deeper.axis == .vertical)
        #expect(deeper.direction == .up || deeper.direction == .down)
    }

    @Test func fishboneRibsAreSixtyDegreesFromTheHead() throws {
        let scene = scene(.fishbone)
        for (index, childID) in ["branch-0", "branch-1", "branch-2"].enumerated() {
            let branch = try #require(scene.branches.first { $0.childID == childID })
            let angle = atan2(branch.to.y - branch.from.y, branch.to.x - branch.from.x)
            #expect(abs(abs(angle) - CGFloat.pi / 3) < 0.001, "\(childID)")
            #expect((angle < 0) == index.isMultiple(of: 2), "\(childID) alternates")
            #expect(branch.axis == .horizontal)
        }
    }

    @Test func radialBranchesPickTheNearestAxis() {
        let scene = scene(.radial)
        let root = scene.nodes["root"]!
        for branch in scene.branches where branch.parentID == "root" {
            let child = scene.nodes[branch.childID]!
            let dx = child.frame.midX - root.frame.midX
            let dy = child.frame.midY - root.frame.midY
            if abs(dx) >= abs(dy) {
                #expect(branch.axis == .horizontal)
                #expect(branch.direction == (dx >= 0 ? .right : .left))
            } else {
                #expect(branch.axis == .vertical)
                #expect(branch.direction == (dy >= 0 ? .down : .up))
            }
        }
    }

    @Test func rootAddHandlesFollowTheNewStructures() {
        #expect(AddHandleResolver.rootSides(structure: .radial) == [.right])
        #expect(AddHandleResolver.rootSides(structure: .treeList) == [.below])
        #expect(AddHandleResolver.rootSides(structure: .timeline) == [.right])
        #expect(AddHandleResolver.rootSides(structure: .fishbone) == [.right])

        let radial = scene(.radial)
        #expect(
            AddHandleResolver.handles(for: "root", in: radial, rootStructure: .radial)
                .map(\.side) == [.right],
            "a radial root offers one plus, not four")
    }

    /// A timeline milestone's children grow away from the spine, not away
    /// from the head: the above-spine milestone's "+" must sit above it
    /// even though its incoming spine branch runs horizontally.
    @Test func timelineMilestoneHandlesPointWhereChildrenGrow() throws {
        let scene = scene(.timeline)
        let root = try #require(scene.nodes["root"])
        let above = try #require(scene.nodes["branch-0"])
        let below = try #require(scene.nodes["branch-1"])
        #expect(above.frame.midY < root.frame.midY)
        #expect(below.frame.midY > root.frame.midY)
        #expect(
            AddHandleResolver.handles(
                for: "branch-0", in: scene, rootStructure: .timeline
            ).map(\.side) == [.above])
        #expect(
            AddHandleResolver.handles(
                for: "branch-1", in: scene, rootStructure: .timeline
            ).map(\.side) == [.below])
    }

    @Test func treeListParentsOfferTheBelowPlus() {
        let scene = scene(.treeList)
        #expect(
            AddHandleResolver.handles(
                for: "branch-0", in: scene, rootStructure: .treeList
            ).map(\.side) == [.below])
    }

    @Test func incrementalSceneEqualsFullForTheNewStructures() {
        for structure in structures {
            var model = sceneModel()
            model.nodes["root"]?.structure = structure.rawValue
            let cache = SceneBuildCache(variant: .light, spacing: .default)
            let first = SceneGeometry.build(
                model: model, cache: cache, variant: .light,
                measurer: SceneRenderer.sharedMeasurer)
            #expect(first.nodes.count == 7, "\(structure) bootstrap")

            model.nodes["branch-1"]?.title = NodeTitle(text: "a much longer milestone")
            let updated = SceneGeometry.update(
                model: model, cache: cache, variant: .light,
                measurer: SceneRenderer.sharedMeasurer, dirty: ["branch-1"])
            let fresh = SceneGeometry.build(
                model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer)
            #expect(
                updated.nodes.mapValues(\.frame) == fresh.nodes.mapValues(\.frame),
                "\(structure) incremental == full")
            #expect(updated.branches.count == fresh.branches.count, "\(structure)")
        }
    }

    @Test func unknownStructureFallsBackToTheBalancedMap() {
        var model = sceneModel()
        model.nodes["root"]?.structure = "future.unknown.structure"
        let unknown = SceneGeometry.build(
            model: model, variant: .light, measurer: SceneRenderer.sharedMeasurer)
        let balanced = SceneGeometry.build(
            model: sceneModel(), variant: .light, measurer: SceneRenderer.sharedMeasurer)
        #expect(unknown.nodes.mapValues(\.frame) == balanced.nodes.mapValues(\.frame))
    }
}

/// A point on the canvas's branch cubic (`MapRender.BranchPath`), so the
/// wide-parent test can sample the actual connector between siblings.
private func cubicPoint(
    from: CGPoint, to: CGPoint, axis: LayoutAxis, fraction: CGFloat
) -> CGPoint {
    let control1: CGPoint
    let control2: CGPoint
    if axis == .horizontal {
        let dx = to.x - from.x
        control1 = CGPoint(x: from.x + dx / 2, y: from.y)
        control2 = CGPoint(x: to.x - dx / 2, y: to.y)
    } else {
        let dy = to.y - from.y
        control1 = CGPoint(x: from.x, y: from.y + dy / 2)
        control2 = CGPoint(x: to.x, y: to.y - dy / 2)
    }
    let inverse = 1 - fraction
    return CGPoint(
        x: inverse * inverse * inverse * from.x + 3 * inverse * inverse * fraction * control1.x
            + 3 * inverse * fraction * fraction * control2.x + fraction * fraction * fraction * to.x,
        y: inverse * inverse * inverse * from.y + 3 * inverse * inverse * fraction * control1.y
            + 3 * inverse * fraction * fraction * control2.y + fraction * fraction * fraction * to.y)
}
