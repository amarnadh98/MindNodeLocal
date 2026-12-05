import AppKit
import CanvasKit
import Foundation
import MapCore
import Testing

@testable import Arbor

/// F-EDT-11 hosted tests (SPEC §6.1 Move, SPEC §9): the real menu
/// actions through the shown document and its `MapStore` — each action
/// is ONE undo step — plus the menu items, their key equivalents and
/// the cheat-sheet walk that lists them.
@MainActor
struct StructuralCommandTests {
    // MARK: Balance Map (⌥⌘B)

    @Test func balanceMapActionIsOneUndoStep() throws {
        let (document, controller) = try makeDocument()
        defer { document.close() }
        let rootID = try #require(document.model.roots.first)

        // Extents: A=3, B=1, C=2, D=1.
        var childIDs: [String] = []
        for (title, leaves) in [("A", 3), ("B", 0), ("C", 2), ("D", 0)] {
            let childID = try addNode(title, parent: rootID, in: document)
            childIDs.append(childID)
            for leaf in 0..<leaves {
                _ = try addNode("\(title)\(leaf)", parent: childID, in: document)
            }
        }
        document.undoManager?.removeAllActions()

        controller.balanceMapAction(nil)

        #expect(document.model.nodes[childIDs[0]]?.side == .left)
        #expect(document.model.nodes[childIDs[1]]?.side == .right)
        #expect(document.model.nodes[childIDs[2]]?.side == .right)
        #expect(document.model.nodes[childIDs[3]]?.side == .left)
        #expect(document.model.nodes[rootID]?.children == childIDs, "order is preserved")

        document.undoManager?.undo()
        for id in childIDs {
            #expect(document.model.nodes[id]?.side == nil, "one undo restores every side")
        }
    }

    @Test func balanceStaysAvailableOnlyWhileItWouldChangeSomething() throws {
        let (document, controller) = try makeDocument()
        defer { document.close() }
        let rootID = try #require(document.model.roots.first)
        var childIDs: [String] = []
        for (title, leaves) in [("A", 3), ("B", 0), ("C", 2)] {
            let childID = try addNode(title, parent: rootID, in: document)
            childIDs.append(childID)
            for leaf in 0..<leaves {
                _ = try addNode("\(title)\(leaf)", parent: childID, in: document)
            }
        }
        document.undoManager?.removeAllActions()
        let item = NSMenuItem(
            title: "Balance Map",
            action: #selector(DocumentWindowController.balanceMapAction(_:)),
            keyEquivalent: "")
        #expect(controller.validateMenuItem(item), "available before the first pass")

        controller.balanceMapAction(nil)
        #expect(
            !controller.validateMenuItem(item),
            "after the pass the partition already matches, so it disables honestly")

        // An identical second pass registers no undo step.
        document.undoManager?.removeAllActions()
        controller.balanceMapAction(nil)
        #expect(document.undoManager?.canUndo == false, "nothing moved, no empty step")

        // A new branch re-partitions; one undo restores the previous
        // sides exactly.
        let newBranch = try addNode("D", parent: rootID, in: document)
        let before = childIDs.map { document.model.nodes[$0]?.side }
        document.undoManager?.removeAllActions()
        controller.balanceMapAction(nil)
        #expect(document.model.nodes[newBranch]?.side != nil)
        document.undoManager?.undo()
        #expect(childIDs.map { document.model.nodes[$0]?.side } == before)
        #expect(document.model.nodes[newBranch]?.side == nil)
    }

    @Test func anExplicitPinSurvivesBalanceAndStaysPinned() throws {
        let (document, controller) = try makeDocument()
        defer { document.close() }
        let rootID = try #require(document.model.roots.first)
        var childIDs: [String] = []
        for title in ["A", "B", "C"] {
            childIDs.append(try addNode(title, parent: rootID, in: document))
        }
        // Pin C to the left through the real menu action.
        controller.canvas.setSelection([childIDs[2]])
        let pinLeft = NSMenuItem(
            title: "Left", action: #selector(DocumentWindowController.pinSideAction(_:)),
            keyEquivalent: "")
        pinLeft.tag = 0
        controller.pinSideAction(pinLeft)
        document.undoManager?.removeAllActions()

        controller.balanceMapAction(nil)
        #expect(document.model.nodes[childIDs[2]]?.side == .left, "the user's pin wins")
        #expect(document.model.nodes[childIDs[2]]?.sidePinned == true)
        #expect(document.model.nodes[childIDs[0]]?.sidePinned == nil, "balance assignments are free")

        // Pin Side ▸ Automatic clears it again.
        controller.canvas.setSelection([childIDs[2]])
        let automatic = NSMenuItem(
            title: "Automatic", action: #selector(DocumentWindowController.pinSideAction(_:)),
            keyEquivalent: "")
        automatic.tag = 2
        controller.pinSideAction(automatic)
        #expect(document.model.nodes[childIDs[2]]?.side == nil)
        #expect(document.model.nodes[childIDs[2]]?.sidePinned == nil)
    }

    // MARK: Sort Children (⌃⌥⌘A)

    @Test func sortChildrenAlphabeticallyIsOneUndoStep() throws {
        let (document, controller) = try makeDocument()
        defer { document.close() }
        let rootID = try #require(document.model.roots.first)
        let beta = try addNode("Beta", parent: rootID, in: document)
        let alpha = try addNode("Alpha", parent: rootID, in: document)
        let gamma = try addNode("Gamma", parent: rootID, in: document)
        document.undoManager?.removeAllActions()
        controller.canvas.setSelection([rootID])

        let item = NSMenuItem(
            title: "Alphabetically",
            action: #selector(DocumentWindowController.sortChildrenAction(_:)),
            keyEquivalent: "")
        item.tag = 0
        controller.sortChildrenAction(item)

        #expect(document.model.nodes[rootID]?.children == [alpha, beta, gamma])

        document.undoManager?.undo()
        #expect(document.model.nodes[rootID]?.children == [beta, alpha, gamma])
    }

    @Test func sortChildrenSortsEverySelectedParentAsOneStep() throws {
        let (document, controller) = try makeDocument()
        defer { document.close() }
        let rootID = try #require(document.model.roots.first)
        let first = try addNode("z", parent: rootID, in: document)
        let second = try addNode("a", parent: rootID, in: document)
        let firstChild = try addNode("y", parent: first, in: document)
        let siblingChild = try addNode("b", parent: first, in: document)
        document.undoManager?.removeAllActions()
        controller.canvas.setSelection([rootID, first])

        let item = NSMenuItem(
            title: "Alphabetically",
            action: #selector(DocumentWindowController.sortChildrenAction(_:)),
            keyEquivalent: "")
        item.tag = 0
        controller.sortChildrenAction(item)

        #expect(document.model.nodes[rootID]?.children == [second, first])
        #expect(document.model.nodes[first]?.children == [siblingChild, firstChild])

        // ONE undo restores both parents' orders.
        document.undoManager?.undo()
        #expect(document.model.nodes[rootID]?.children == [first, second])
        #expect(document.model.nodes[first]?.children == [firstChild, siblingChild])
    }

    // MARK: Reset Position (⌃⌘R)

    @Test func resetPositionIsOneUndoStep() throws {
        let (document, controller) = try makeDocument()
        defer { document.close() }
        let rootID = try #require(document.model.roots.first)
        let nodeA = try addNode("A", parent: rootID, in: document)
        let nodeB = try addNode("B", parent: rootID, in: document)
        try document.store.perform(.setOffset(id: nodeA, offset: ModelOffset(x: 10, y: -4)))
        try document.store.perform(.setOffset(id: nodeB, offset: ModelOffset(x: -2, y: 6)))
        document.undoManager?.removeAllActions()
        controller.canvas.setSelection([nodeA, nodeB])

        controller.resetPositionAction(nil)

        #expect(document.model.nodes[nodeA]?.offset == nil)
        #expect(document.model.nodes[nodeB]?.offset == nil)

        document.undoManager?.undo()
        #expect(document.model.nodes[nodeA]?.offset == ModelOffset(x: 10, y: -4))
        #expect(document.model.nodes[nodeB]?.offset == ModelOffset(x: -2, y: 6))
    }

    // MARK: Pin Side

    @Test func pinSideIsOneUndoStepAndValidatesItsCheckmark() throws {
        let (document, controller) = try makeDocument()
        defer { document.close() }
        let rootID = try #require(document.model.roots.first)
        let nodeA = try addNode("A", parent: rootID, in: document)
        let nodeB = try addNode("B", parent: rootID, in: document)
        document.undoManager?.removeAllActions()
        controller.canvas.setSelection([nodeA, nodeB])

        let left = NSMenuItem(
            title: "Left", action: #selector(DocumentWindowController.pinSideAction(_:)),
            keyEquivalent: "")
        left.tag = 0
        controller.pinSideAction(left)
        #expect(document.model.nodes[nodeA]?.side == .left)
        #expect(document.model.nodes[nodeB]?.side == .left)

        // The radio shows the selection's shared side.
        #expect(controller.validateMenuItem(left))
        #expect(left.state == .on)

        document.undoManager?.undo()
        #expect(document.model.nodes[nodeA]?.side == nil)
        #expect(document.model.nodes[nodeB]?.side == nil)
    }

    @Test func pinSideIgnoresNodesThatAreNotRootChildren() throws {
        let (document, controller) = try makeDocument()
        defer { document.close() }
        let rootID = try #require(document.model.roots.first)
        let child = try addNode("A", parent: rootID, in: document)
        let grandchild = try addNode("A1", parent: child, in: document)
        document.undoManager?.removeAllActions()
        controller.canvas.setSelection([rootID, child, grandchild])

        let right = NSMenuItem(
            title: "Right", action: #selector(DocumentWindowController.pinSideAction(_:)),
            keyEquivalent: "")
        right.tag = 1
        controller.pinSideAction(right)

        #expect(document.model.nodes[child]?.side == .right)
        #expect(document.model.nodes[rootID]?.side == nil)
        #expect(document.model.nodes[grandchild]?.side == nil)
    }

    // MARK: menus and the cheat sheet

    @Test func menusCarryTheStructuralCommandsAndTheirShortcuts() throws {
        let menu = AppDelegate.shared.buildMenu()
        let edit = try #require(menu.items.first { $0.title == "Edit" }?.submenu)

        let balance = try #require(edit.items.first { $0.title == "Balance Map" })
        #expect(balance.action == #selector(DocumentWindowController.balanceMapAction(_:)))
        #expect(balance.keyEquivalent == "b")
        #expect(balance.keyEquivalentModifierMask == [.command, .option])

        let reset = try #require(edit.items.first { $0.title == "Reset Position" })
        #expect(reset.action == #selector(DocumentWindowController.resetPositionAction(_:)))
        #expect(reset.keyEquivalent == "r")
        #expect(reset.keyEquivalentModifierMask == [.control, .command])

        let sort = try #require(edit.items.first { $0.title == "Sort Children" }?.submenu)
        let alphabetical = try #require(sort.items.first { $0.title == "Alphabetically" })
        #expect(alphabetical.keyEquivalent == "a")
        #expect(alphabetical.keyEquivalentModifierMask == [.command, .control, .option])
        #expect(sort.items.map(\.title) == ["Alphabetically", "by Task State", "by Tag"])

        let pin = try #require(edit.items.first { $0.title == "Pin Side" }?.submenu)
        #expect(pin.items.map(\.title) == ["Left", "Right", "Automatic"])

        // Help ▸ Keyboard Shortcuts walks the live menu, so the new
        // bindings appear with no curated duplicate.
        let entries = ShortcutsSheet.menuEntries(from: menu)
        #expect(entries.contains { $0.action == "Balance Map" && $0.shortcut == "⌥⌘b" })
        #expect(entries.contains { $0.action == "Reset Position" && $0.shortcut == "⌃⌘r" })
        #expect(entries.contains { $0.action == "Alphabetically" && $0.shortcut == "⌃⌥⌘a" })
    }

    // MARK: helpers

    private func addNode(
        _ title: String, parent: String, in document: MapDocument
    ) throws -> String {
        let node = Node(id: UUID().uuidString, title: NodeTitle(text: title))
        try document.store.perform(.addChild(parent: parent, index: nil, node: node))
        return node.id
    }

    private func makeDocument() throws -> (MapDocument, DocumentWindowController) {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        document.makeWindowControllers()
        let controller = try #require(
            document.windowControllers.first as? DocumentWindowController)
        controller.showWindow(nil)
        document.undoManager?.groupsByEvent = false
        controller.canvas.commitEditing()
        return (document, controller)
    }
}
