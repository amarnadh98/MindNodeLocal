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

    @Test func treeListConnectorsLeaveBelowAndEnterAbove() throws {
        let scene = scene(.treeList)
        let root = try #require(scene.nodes["root"])
        let branch = try #require(scene.branches.first { $0.childID == "branch-0" })
        let child = try #require(scene.nodes["branch-0"])
        #expect(branch.axis == .vertical)
        #expect(branch.direction == .down)
        #expect(abs(branch.from.y - root.frame.maxY) < 0.001)
        #expect(abs(branch.to.y - child.frame.minY) < 0.001)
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
        #expect(AddHandleResolver.rootSides(structure: .radial) == [.left, .right, .above, .below])
        #expect(AddHandleResolver.rootSides(structure: .treeList) == [.below])
        #expect(AddHandleResolver.rootSides(structure: .timeline) == [.right])
        #expect(AddHandleResolver.rootSides(structure: .fishbone) == [.right])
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
