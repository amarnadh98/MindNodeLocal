import CoreGraphics
import Foundation
import MapCore
import MapRender
import Testing

@testable import CanvasKit

/// F-TSK-3 scene integration: the due-date chip (red when overdue) and
/// the priority badge are built into `NodeDecorations` by the one scene
/// builder, sized as layout inputs, and spoken by the accessibility
/// value. The build takes `now`, so the overdue decision is exact in
/// tests instead of clock-dependent (ADR-0038).
@MainActor
struct TaskMetadataSceneTests {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func model() -> MapModel {
        let date = Date(timeIntervalSince1970: 1)
        func node(_ id: String, parent: String?) -> Node {
            Node(id: id, parent: parent, title: NodeTitle(text: id), created: date, modified: date)
        }

        var model = MapModel.emptyDocument(docID: "tasks")
        model.nodes["root"] = node("root", parent: nil)
        model.nodes["overdue"] = node("overdue", parent: "root")
        model.nodes["upcoming"] = node("upcoming", parent: "root")
        model.nodes["plain"] = node("plain", parent: "root")
        model.nodes["root"]?.children = ["overdue", "upcoming", "plain"]
        model.roots = ["root"]
        model.nodes["overdue"]?.task = NodeTask(due: "2026-12-01", priority: 1, repeat: "daily")
        model.nodes["upcoming"]?.task = NodeTask(due: "2026-12-20", priority: 2)
        model.nodes["plain"]?.task = NodeTask()
        return model
    }

    @Test func sceneCarriesDueChipAndPriorityBadge() throws {
        let now = day(2026, 12, 15)
        let scene = SceneGeometry.build(
            model: model(), variant: .light, measurer: TextMeasurer(), now: now)

        let overdue = try #require(scene.nodes["overdue"]?.decorations)
        #expect(overdue.due?.text == "Dec 1")
        #expect(overdue.due?.isOverdue == true)
        #expect(overdue.priority == 1)

        let upcoming = try #require(scene.nodes["upcoming"]?.decorations)
        #expect(upcoming.due?.text == "Dec 20")
        #expect(upcoming.due?.isOverdue == false)
        #expect(upcoming.priority == 2)

        let plain = try #require(scene.nodes["plain"]?.decorations)
        #expect(plain.due == nil)
        #expect(plain.priority == nil)
    }

    @Test func dueChipIsALayoutInput() throws {
        let now = day(2026, 12, 15)
        let scene = SceneGeometry.build(
            model: model(), variant: .light, measurer: TextMeasurer(), now: now)
        let withChip = try #require(scene.nodes["overdue"])
        let withoutChip = try #require(scene.nodes["plain"])
        #expect(withChip.frame.width > withoutChip.frame.width, "the measured chip widens the node")
        #expect(withChip.frame.width - withoutChip.frame.width > 20)

        // The same node carries the same chip in dark mode — only the
        // theme-resolved colors change.
        let dark = SceneGeometry.build(
            model: model(), variant: .dark, measurer: TextMeasurer(), now: now)
        #expect(dark.nodes["overdue"]?.decorations?.due?.text == "Dec 1")
        #expect(dark.nodes["overdue"]?.decorations?.due?.isOverdue == true)
        #expect(
            dark.nodes["overdue"]?.decorations?.due?.width
                == withChip.decorations?.due?.width,
            "the chip's measured width is appearance-independent")
    }

    @Test func accessibilityValueMentionsDueAndPriority() throws {
        let now = day(2026, 12, 15)
        let model = model()
        let scene = SceneGeometry.build(
            model: model, variant: .light, measurer: TextMeasurer(), now: now)

        let overdue = CanvasAccessibilityElement.valueText(
            nodeID: "overdue", model: model, taskText: nil,
            decorations: try #require(scene.nodes["overdue"]?.decorations))
        #expect(overdue.contains("overdue Dec 1"))
        #expect(overdue.contains("priority 1"))

        let upcoming = CanvasAccessibilityElement.valueText(
            nodeID: "upcoming", model: model, taskText: nil,
            decorations: try #require(scene.nodes["upcoming"]?.decorations))
        #expect(upcoming.contains("due Dec 20"))
        #expect(!upcoming.contains("overdue"))
        #expect(upcoming.contains("priority 2"))
    }

    @Test func taskDetailsChangeRemeasuresTheNode() {
        var model = model()
        let now = day(2026, 12, 15)
        let cache = SceneBuildCache(variant: .light)
        _ = SceneGeometry.build(
            model: model, cache: cache, variant: .light, measurer: TextMeasurer(), now: now)
        let command = MapCommand.setTaskDetails(
            id: "plain", due: "2026-12-18", priority: 1, repeat: "weekly")
        model.nodes["plain"]?.task = NodeTask(due: "2026-12-18", priority: 1, repeat: "weekly")
        let dirty = SceneGeometry.dirtyIDs(for: command, in: model)
        #expect(dirty == ["plain"], "the chip is the node's own decoration only")
        let scene = SceneGeometry.update(
            model: model, cache: cache, variant: .light, measurer: TextMeasurer(),
            dirty: dirty ?? [], now: now)
        #expect(scene.nodes["plain"]?.decorations?.due?.text == "Dec 18")
    }
}
