import Foundation
import Testing

@testable import MapCore

/// F-EDT-11 (SPEC §6.1 Move, SPEC §9): the structural commands behind
/// Balance Map (⌥⌘B), Sort Children (⌃⌥⌘A and its task-state/tag
/// variants), Reset Position (⌃⌘R) and Pin Side. Every command's
/// inverse must restore the exact pre-state — those pairs are what the
/// document registers with its `UndoManager`.
struct StructuralCommandTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    /// root ─ a ─ a1, a2, a3
    ///      ─ b
    ///      ─ c ─ c1, c2
    ///      ─ d
    private func balanceModel() -> MapModel {
        var model = MapModel.emptyDocument(docID: "balance")
        add(&model, id: "root", parent: nil, title: "root")
        model.roots = ["root"]
        for id in ["a", "b", "c", "d"] {
            add(&model, id: id, parent: "root", title: id)
        }
        for id in ["a1", "a2", "a3"] {
            add(&model, id: id, parent: "a", title: id)
        }
        for id in ["c1", "c2"] {
            add(&model, id: id, parent: "c", title: id)
        }
        return model
    }

    private func sortModel() -> MapModel {
        var model = MapModel.emptyDocument(docID: "sort")
        add(&model, id: "p", parent: nil, title: "parent")
        model.roots = ["p"]
        add(&model, id: "banana", parent: "p", title: "banana")
        add(&model, id: "Apple", parent: "p", title: "Apple")
        add(&model, id: "apple", parent: "p", title: "apple")
        add(&model, id: "Cherry", parent: "p", title: "Cherry")
        return model
    }

    private func add(
        _ model: inout MapModel, id: String, parent: String?, title: String
    ) {
        model.nodes[id] = Node(
            id: id, parent: parent, title: NodeTitle(text: title),
            created: date, modified: date)
        if let parent {
            model.nodes[parent]?.children.append(id)
        }
    }

    // MARK: Balance Map

    @Test func balancePartitionsFreeChildrenGreedilyByExtent() throws {
        var model = balanceModel()
        try MapCommand.balanceRoots(roots: ["root"]).apply(to: &model)

        // extents: a=3, b=1, c=2, d=1; the lighter side wins each time.
        #expect(model.nodes["a"]?.side == .left)
        #expect(model.nodes["b"]?.side == .right)
        #expect(model.nodes["c"]?.side == .right)
        #expect(model.nodes["d"]?.side == .left)
        // Order is preserved in the model.
        #expect(model.nodes["root"]?.children == ["a", "b", "c", "d"])
    }

    @Test func balanceRespectsExplicitUserPins() throws {
        var model = balanceModel()
        // The user pinned c to the left (Pin Side). Its extent counts
        // toward that side and Balance may not move it.
        model.nodes["c"]?.side = .left
        model.nodes["c"]?.sidePinned = true
        try MapCommand.balanceRoots(roots: ["root"]).apply(to: &model)

        #expect(model.nodes["c"]?.side == .left, "an explicit pin keeps its side")
        #expect(model.nodes["c"]?.sidePinned == true, "and keeps the pin")
        // a=3, b=1, c=2(pinned left), d=1: right starts empty, so a goes
        // right; b joins the lighter left; d joins left on the tie.
        #expect(model.nodes["a"]?.side == .right)
        #expect(model.nodes["b"]?.side == .left)
        #expect(model.nodes["d"]?.side == .left)
        #expect(model.nodes["a"]?.sidePinned == nil, "a balance assignment is not a pin")
    }

    @Test func balanceIsRepeatableAfterANewBranchAndKeepsPins() throws {
        var model = balanceModel()
        model.nodes["a"]?.side = .right
        model.nodes["a"]?.sidePinned = true
        let first = try #require(MapCommand.balanceMap(in: model))
        try first.apply(to: &model)
        // Every free child now has a balance-assigned side, so the same
        // partition is a no-op and Balance honestly disables.
        #expect(!MapCommand.canBalance(in: model))
        #expect(MapCommand.balanceMap(in: model) == nil)

        // A new branch is free, so Balance becomes available again and
        // only the new branch (plus other free children) may move.
        add(&model, id: "e", parent: "root", title: "e")
        #expect(MapCommand.canBalance(in: model))
        let second = try #require(MapCommand.balanceMap(in: model))
        try second.apply(to: &model)
        #expect(model.nodes["e"]?.side != nil)
        #expect(model.nodes["a"]?.side == .right)
        #expect(model.nodes["a"]?.sidePinned == true)
    }

    @Test func balanceInverseRestoresEverySideAndPinExactly() throws {
        var model = balanceModel()
        model.nodes["c"]?.side = .left
        model.nodes["c"]?.sidePinned = true
        model.nodes["d"]?.side = .right
        let command = MapCommand.balanceRoots(roots: ["root"])
        let inverse = try command.inverse(in: model)
        try command.apply(to: &model)
        try inverse.apply(to: &model)

        #expect(model.nodes["a"]?.side == nil)
        #expect(model.nodes["b"]?.side == nil)
        #expect(model.nodes["c"]?.side == .left)
        #expect(model.nodes["c"]?.sidePinned == true)
        #expect(model.nodes["d"]?.side == .right)
        #expect(model.nodes["d"]?.sidePinned == nil)
    }

    @Test func balanceBuilderOnlyReturnsACommandWhenSomethingWouldMove() throws {
        var model = balanceModel()
        #expect(MapCommand.balanceMap(in: model) != nil)
        try MapCommand.balanceRoots(roots: ["root"]).apply(to: &model)
        #expect(
            MapCommand.balanceMap(in: model) == nil,
            "an identical partition must not register an empty undo step")
        #expect(!MapCommand.canBalance(in: model))
    }

    @Test func balanceNeedsARootWithTwoChildren() throws {
        var model = MapModel.emptyDocument(docID: "single")
        add(&model, id: "root", parent: nil, title: "root")
        model.roots = ["root"]
        add(&model, id: "only", parent: "root", title: "only")

        #expect(!MapCommand.canBalance(in: model))
        #expect(MapCommand.balanceMap(in: model) == nil)

        add(&model, id: "second", parent: "root", title: "second")
        #expect(MapCommand.canBalance(in: model))
        #expect(MapCommand.balanceMap(in: model) != nil)
    }

    // MARK: Sort Children

    @Test func sortAlphabeticallyIsCaseInsensitiveAndStable() throws {
        var model = sortModel()
        let command = try #require(
            MapCommand.sortChildren(parent: "p", key: .alphabetical, in: model))
        try command.apply(to: &model)
        // "Apple" and "apple" fold equal, so document order is kept.
        #expect(model.nodes["p"]?.children == ["Apple", "apple", "banana", "Cherry"])
    }

    @Test func sortByTaskStatePutsOpenTasksFirstAndDoneLast() throws {
        var model = MapModel.emptyDocument(docID: "tasks")
        add(&model, id: "p", parent: nil, title: "parent")
        model.roots = ["p"]
        add(&model, id: "done", parent: "p", title: "done")
        add(&model, id: "open1", parent: "p", title: "open1")
        add(&model, id: "plain", parent: "p", title: "plain")
        add(&model, id: "open2", parent: "p", title: "open2")
        model.nodes["done"]?.task = NodeTask(done: true)
        model.nodes["open1"]?.task = NodeTask(done: false)
        model.nodes["open2"]?.task = NodeTask(done: false)

        let command = try #require(
            MapCommand.sortChildren(parent: "p", key: .taskState, in: model))
        try command.apply(to: &model)
        #expect(model.nodes["p"]?.children == ["open1", "open2", "plain", "done"])
    }

    @Test func sortByTagUsesTheFirstTagNameAndPutsUntaggedLast() throws {
        var model = MapModel.emptyDocument(docID: "tags")
        model.tags = [
            Tag(id: "t_alpha", name: "Alpha", color: "#46A758"),
            Tag(id: "t_work", name: "Work", color: "#E5484D"),
        ]
        add(&model, id: "p", parent: nil, title: "parent")
        model.roots = ["p"]
        add(&model, id: "work", parent: "p", title: "work")
        add(&model, id: "untagged", parent: "p", title: "untagged")
        add(&model, id: "alpha1", parent: "p", title: "alpha1")
        add(&model, id: "alpha2", parent: "p", title: "alpha2")
        model.nodes["work"]?.tags = ["t_work"]
        model.nodes["alpha1"]?.tags = ["t_alpha"]
        model.nodes["alpha2"]?.tags = ["t_alpha", "t_work"]

        let command = try #require(
            MapCommand.sortChildren(parent: "p", key: .tag, in: model))
        try command.apply(to: &model)
        #expect(model.nodes["p"]?.children == ["alpha1", "alpha2", "work", "untagged"])
    }

    @Test func sortInverseRestoresTheOriginalOrder() throws {
        var model = sortModel()
        let original = model.nodes["p"]?.children
        let command = try #require(
            MapCommand.sortChildren(parent: "p", key: .alphabetical, in: model))
        let inverse = try command.inverse(in: model)
        try command.apply(to: &model)
        try inverse.apply(to: &model)
        #expect(model.nodes["p"]?.children == original)
    }

    @Test func sortRejectsANonPermutationAndLeavesTheModelUntouched() throws {
        var model = sortModel()
        let before = model
        #expect(throws: ArborError.self) {
            try MapCommand.sortChildren(parent: "p", order: ["Apple", "Apple", "banana", "Cherry"])
                .apply(to: &model)
        }
        #expect(model == before)
    }

    @Test func sortBuilderReturnsNilWhenTheOrderAlreadyMatches() throws {
        var model = sortModel()
        try MapCommand.sortChildren(parent: "p", key: .alphabetical, in: model)?.apply(to: &model)
        #expect(
            MapCommand.sortChildren(parent: "p", key: .alphabetical, in: model) == nil,
            "sorting an already-sorted list must not register an undo step")
    }

    // MARK: Reset Position

    @Test func resetPositionClearsOnlyTheStoredOffsets() throws {
        var model = balanceModel()
        model.nodes["a"]?.offset = ModelOffset(x: 12, y: -8)
        model.nodes["c"]?.offset = ModelOffset(x: -3, y: 4)

        let command = try #require(MapCommand.resetPosition(ids: ["a", "b", "c"], in: model))
        let inverse = try command.inverse(in: model)
        try command.apply(to: &model)
        #expect(model.nodes["a"]?.offset == nil)
        #expect(model.nodes["b"]?.offset == nil)
        #expect(model.nodes["c"]?.offset == nil)
        #expect(model.nodes["a"]?.title.text == "a", "only offsets are touched")

        try inverse.apply(to: &model)
        #expect(model.nodes["a"]?.offset == ModelOffset(x: 12, y: -8))
        #expect(model.nodes["c"]?.offset == ModelOffset(x: -3, y: 4))
    }

    @Test func resetPositionBuilderReturnsNilWithNoOffsets() throws {
        let model = balanceModel()
        #expect(MapCommand.resetPosition(ids: ["a", "b"], in: model) == nil)
    }

    // MARK: Pin Side

    @Test func pinSideTargetsOnlyRootChildren() throws {
        var model = balanceModel()
        let command = try #require(
            MapCommand.pinSide(ids: ["root", "a", "a1"], side: .left, in: model))
        let inverse = try command.inverse(in: model)
        try command.apply(to: &model)

        #expect(model.nodes["a"]?.side == .left)
        #expect(model.nodes["a1"]?.side == nil, "a non-root child carries no pin")
        #expect(model.nodes["root"]?.side == nil, "a root carries no pin")

        try inverse.apply(to: &model)
        #expect(model.nodes["a"]?.side == nil)
    }

    @Test func pinSideAutomaticClearsThePin() throws {
        var model = balanceModel()
        model.nodes["a"]?.side = .right
        let command = try #require(
            MapCommand.pinSide(ids: ["a"], side: nil, in: model))
        try command.apply(to: &model)
        #expect(model.nodes["a"]?.side == nil)
    }

    @Test func rootChildDetection() {
        let model = balanceModel()
        #expect(MapCommand.isRootChild("a", in: model))
        #expect(!MapCommand.isRootChild("a1", in: model))
        #expect(!MapCommand.isRootChild("root", in: model))
    }

    // MARK: display names

    @Test func structuralCommandsCarryUserFacingUndoNames() {
        #expect(MapCommand.balanceRoots(roots: []).displayName == "Balance Map")
        #expect(MapCommand.sortChildren(parent: "p", order: []).displayName == "Sort Children")
        #expect(MapCommand.resetOffsets(ids: []).displayName == "Reset Position")
    }
}
