import Foundation
import Testing

@testable import MapCore

struct DrawingTests {
    private func box(_ id: String, x: Double = 0, group: String? = nil) -> DrawElement {
        DrawElement(id: id, kind: .rectangle, x: x, width: 10, height: 10, seed: 1, group: group)
    }

    @Test func setDrawingsUndoesExactlyAndRoundTrips() throws {
        var model = MapModel.emptyDocument()
        let before = model
        let arrow = DrawElement(
            id: "a", kind: .arrow, points: [ModelOffset(), ModelOffset(x: 5, y: 5)], seed: 2,
            start: DrawBinding(target: "one"))
        let command = MapCommand.setDrawings([box("one"), arrow], name: "Draw Arrow")
        let inverse = try command.inverse(in: model)
        try command.apply(to: &model)
        #expect(command.displayName == "Draw Arrow")
        #expect(try MapDocumentCoder.roundTrip(model) == model)
        try inverse.apply(to: &model)
        #expect(model == before)
    }

    @Test func emptyingTheCanvasStoresNoDrawings() throws {
        var model = MapModel.emptyDocument()
        try MapCommand.setDrawings([], name: "Delete").apply(to: &model)
        #expect(model.drawings == nil)
    }

    @Test func groupsExpandAndReorderKeepsRelativeOrder() {
        let all = [box("a", group: "g"), box("b"), box("c", group: "g"), box("d")]
        #expect(all.expandingGroups(["a"]) == ["a", "c"])
        #expect(all.reordered(["a", "b"], .front).map(\.id) == ["c", "d", "a", "b"])
        #expect(all.reordered(["d"], .back).map(\.id) == ["d", "a", "b", "c"])
        #expect(all.reordered(["b"], .forward).map(\.id) == ["a", "c", "b", "d"])
        #expect(all.reordered(["c"], .backward).map(\.id) == ["a", "c", "b", "d"])
        #expect(all.reordered(["d"], .forward).map(\.id) == ["a", "b", "c", "d"])
        #expect(all.reordered(["a"], .backward).map(\.id) == ["a", "b", "c", "d"])
    }

    @Test func copiesRepointInternalBindingsAndDropExternalOnes() throws {
        var arrow = DrawElement(id: "arrow", kind: .arrow, seed: 3)
        arrow.setPoints([ModelOffset(), ModelOffset(x: 100, y: 0)])
        arrow.start = DrawBinding(target: "a")
        arrow.end = DrawBinding(target: "elsewhere")
        let copies = [box("a"), arrow].copies(of: ["a", "arrow"], x: 20, y: 0)
        #expect(copies[1].start?.target == copies[0].id)
        #expect(copies[1].end == nil)
        #expect(copies[1].points?.last == ModelOffset(x: 120, y: 0))
        #expect(Set(copies.map(\.id)).isDisjoint(with: ["a", "arrow"]))
    }

    @Test func remapScalesPointsAndTextFont() {
        var pen = DrawElement(kind: .pen)
        pen.setPoints([ModelOffset(), ModelOffset(x: 10, y: 20)])
        pen.remap(
            fromX: 0, fromY: 0, fromWidth: 10, fromHeight: 20, toX: 5, toY: 5, toWidth: 20, toHeight: 10)
        #expect(pen.points == [ModelOffset(x: 5, y: 5), ModelOffset(x: 25, y: 15)])
        var text = DrawElement(kind: .text, width: 40, height: 20)
        text.remap(
            fromX: 0, fromY: 0, fromWidth: 40, fromHeight: 20, toX: 0, toY: 0, toWidth: 80, toHeight: 40)
        #expect(text.style.fontSize == 40)
    }

    @Test func v6FixtureMigrates() throws {
        let url = try #require(
            Bundle.module.url(forResource: "map-v6", withExtension: "json", subdirectory: "Fixtures")
                ?? Bundle.module.url(forResource: "map-v6", withExtension: "json"))
        let old = try MapDocumentCoder.decode(Data(contentsOf: url))
        #expect(old.formatVersion == 6)
        let migrated = try Migrations.migrate(old, from: 6)
        #expect(migrated.formatVersion == 7)
        #expect(migrated.drawings == nil)
        #expect(migrated.nodes == old.nodes)
    }
}
