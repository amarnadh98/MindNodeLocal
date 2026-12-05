import Foundation
import Testing

@testable import MapCore

/// F-REL-1/2/F-STY-2: the connection and boundary style fields
/// (`ConnectionStyle`, including the formatVersion 5 boundary
/// `fillColor`/`padding`) survive an encode/decode round trip, and
/// `editConnection`/`editBoundary` snapshot the exact pre-state so the
/// inverse restores a styled record byte for byte.
struct RelationStyleTests {
    private func relationModel() -> MapModel {
        var model = MapModel.emptyDocument(docID: "relations")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func add(_ id: String, parent: String?) {
            model.nodes[id] = Node(
                id: id, parent: parent, title: NodeTitle(text: id),
                created: date, modified: date)
            if let parent {
                model.nodes[parent]?.children.append(id)
            } else {
                model.roots.append(id)
            }
        }
        add("root", parent: nil)
        add("a", parent: "root")
        add("b", parent: "root")
        model.connections = [Connection(id: "conn", from: "a", to: "b", label: "old")]
        model.boundaries = [Boundary(id: "b1", nodes: ["a"], title: "Old")]
        return model
    }

    @Test func connectionStyleEditsInvertExactly() throws {
        var model = relationModel()
        let before = model
        var edited = try #require(model.connections?.first)
        edited.label = "new"
        edited.style = ConnectionStyle(
            color: "#E5484D", width: 2.5, dash: true, arrowheads: .both,
            lineStyle: .straight)
        let command = MapCommand.editConnection(id: "conn", connection: edited)
        let inverse = try command.inverse(in: model)
        try command.apply(to: &model)
        #expect(model.connections?.first?.style == edited.style)
        try inverse.apply(to: &model)
        #expect(model == before)
    }

    @Test func boundaryStyleAndTitleEditsInvertExactly() throws {
        var model = relationModel()
        // A styled pre-state proves the inverse restores the old style
        // too, not just the new one's fields.
        model.boundaries?[0].style = ConnectionStyle(
            color: "#8E8E93", width: 1, dash: false, fillColor: "#0090FF", padding: 10)
        let before = model
        var edited = try #require(model.boundaries?.first)
        edited.title = "New"
        edited.style = ConnectionStyle(
            color: "#46A758", width: 3, dash: true, lineStyle: .curve,
            fillColor: "#FFC53D", padding: 24)
        let command = MapCommand.editBoundary(id: "b1", boundary: edited)
        let inverse = try command.inverse(in: model)
        try command.apply(to: &model)
        #expect(model.boundaries?.first?.style == edited.style)
        try inverse.apply(to: &model)
        #expect(model == before)
    }

    @Test func editingAMissingRelationThrowsAndLeavesTheModelUntouched() throws {
        var model = relationModel()
        let before = model
        #expect(throws: ArborError.self) {
            try MapCommand.editConnection(
                id: "missing",
                connection: Connection(id: "missing", from: "a", to: "b")
            ).apply(to: &model)
        }
        #expect(throws: ArborError.self) {
            try MapCommand.editBoundary(
                id: "missing", boundary: Boundary(id: "missing", nodes: ["a"])
            ).apply(to: &model)
        }
        #expect(model == before)
    }

    @Test func v5BoundaryStyleFieldsRoundTrip() throws {
        var model = relationModel()
        let style = ConnectionStyle(
            color: "#46A758", width: 3, dash: true, lineStyle: .curve,
            fillColor: "#FFC53D", padding: 24)
        model.boundaries?[0].style = style
        model.formatVersion = ArborFormat.formatVersion

        let decoded = try MapDocumentCoder.roundTrip(model)
        #expect(decoded.boundaries?.first?.style == style)
        #expect(decoded.boundaries?.first?.style?.fillColor == "#FFC53D")
        #expect(decoded.boundaries?.first?.style?.padding == 24)
    }
}
