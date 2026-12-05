import CoreGraphics
import Foundation
import MapCore
import MapLayout
import Testing

@testable import CanvasKit

/// Drop slots in the four new structures (F-LAY-5…8): the order comes
/// from where the children actually sit — tree/list rows, the timeline/
/// fishbone spine, radial angles — never from the branch axis, so a
/// middle slot is reachable in each.
struct NewStructureDropTests {
    private func model(_ structure: LayoutStructure) -> MapModel {
        var model = sceneModel()
        model.nodes["root"]?.structure = structure.rawValue
        return model
    }

    @Test func stackingIsDerivedFromTheChildrenPerStructure() {
        let expectations: [(LayoutStructure, SiblingStack)] = [
            (.treeList, .vertical),
            (.timeline, .horizontal),
            (.fishbone, .horizontal),
            (.radial, .radial),
        ]
        for (structure, expected) in expectations {
            let model = self.model(structure)
            let scene = buildScene(model)
            #expect(
                DropTargetResolver.siblingStacking(of: "root", in: scene, model: model)
                    == expected,
                "\(structure.rawValue)")
        }
    }

    @Test func aMiddleSlotIsReachableInTreeList() throws {
        let model = self.model(.treeList)
        let scene = buildScene(model)
        let second = try #require(scene.nodes["branch-1"]?.frame)
        // Just above branch-1's row: insert before it (index 1) in the
        // pre-drop children array, after the dragged branch-0.
        let slot = DropTargetResolver.slotIndex(
            model: model, scene: scene, parent: "root",
            point: CGPoint(x: second.midX, y: second.midY - 1),
            excluded: ["branch-0"])
        #expect(slot == 1)
    }

    @Test func aMiddleSlotIsReachableOnTheTimelineAndFishboneSpine() throws {
        for structure in [LayoutStructure.timeline, .fishbone] {
            let model = self.model(structure)
            let scene = buildScene(model)
            let second = try #require(scene.nodes["branch-1"]?.frame)
            let slot = DropTargetResolver.slotIndex(
                model: model, scene: scene, parent: "root",
                point: CGPoint(x: second.midX - 1, y: second.midY),
                excluded: ["branch-0"])
            #expect(slot == 1, "\(structure.rawValue)")
        }
    }

    @Test func aMiddleSlotIsReachableByAngleInRadial() throws {
        let model = self.model(.radial)
        let scene = buildScene(model)
        let root = try #require(scene.nodes["root"]?.frame)
        let center = CGPoint(x: root.midX, y: root.midY)
        let first = try #require(scene.nodes["branch-0"]?.frame)
        let second = try #require(scene.nodes["branch-1"]?.frame)
        let firstAngle = DropTargetResolver.radialAngle(
            of: CGPoint(x: first.midX, y: first.midY), around: center)
        let secondAngle = DropTargetResolver.radialAngle(
            of: CGPoint(x: second.midX, y: second.midY), around: center)
        let mid =
            firstAngle
            + DropTargetResolver.clockwiseAngle(from: firstAngle, to: secondAngle) / 2
        let radius =
            max(
                hypot(first.midX - center.x, first.midY - center.y),
                hypot(second.midX - center.x, second.midY - center.y)) + 40
        let point = CGPoint(
            x: center.x + cos(mid) * radius, y: center.y + sin(mid) * radius)
        let slot = DropTargetResolver.slotIndex(
            model: model, scene: scene, parent: "root", point: point,
            excluded: ["branch-2"])
        #expect(slot == 1)
    }
}
