import AppKit
import MapCore

/// F-EDT-11's structural actions (SPEC §6.1 Move, SPEC §9): Balance Map
/// (⌥⌘B), Sort Children (⌃⌥⌘A for alphabetical, plus task-state and tag
/// variants), Reset Position (⌃⌘R) and the Pin Side radios (left /
/// right / automatic). Every action performs exactly ONE `MapStore`
/// command — a multi-selection's sort, reset or pin is a grouped step —
/// so undo is one step, and validation lives with the actions
/// (chained from the window controller's single `validateMenuItem`).
extension DocumentWindowController {
    // MARK: actions

    /// ⌥⌘B: recompute every root's free partition from scratch and
    /// persist it as side pins. Repeatable: a second run re-balances
    /// after new branches (previous auto-pins are ignored); no undo
    /// step when the partition is already identical.
    @objc func balanceMapAction(_ sender: Any?) {
        guard let store, !canvas.isEditing else { return }
        guard let command = MapCommand.balanceMap(in: store.model) else { return }
        performKeepingSelection(command)
    }

    /// Sort Children ▸ the item's tag (`ChildSortKey` order: alphabetical,
    /// task state, tag). Sorts the children of every selected node,
    /// grouped into one undo step.
    @objc func sortChildrenAction(_ sender: Any?) {
        guard let store, !canvas.isEditing, let menuItem = sender as? NSMenuItem else { return }
        let key: ChildSortKey
        switch menuItem.tag {
        case 0: key = .alphabetical
        case 1: key = .taskState
        default: key = .tag
        }
        let commands = selectedIDs.compactMap { parent in
            MapCommand.sortChildren(parent: parent, key: key, in: store.model)
        }
        guard let command = grouped("Sort Children", commands) else { return }
        performKeepingSelection(command)
    }

    /// ⌃⌘R: clear the manual offsets of the selected nodes, restoring
    /// them to the auto layout.
    @objc func resetPositionAction(_ sender: Any?) {
        guard let store, !canvas.isEditing else { return }
        guard let command = MapCommand.resetPosition(ids: selectedIDs, in: store.model)
        else { return }
        performKeepingSelection(command)
    }

    /// Pin Side ▸ Left / Right / Automatic (tag 0/1/2), over the selected
    /// root children only — a root and a deeper node never carry a pin
    /// (SPEC §9). One grouped `setSide` step.
    @objc func pinSideAction(_ sender: Any?) {
        guard let store, !canvas.isEditing, let menuItem = sender as? NSMenuItem else { return }
        let side: SidePin?
        switch menuItem.tag {
        case 0: side = .left
        case 1: side = .right
        default: side = nil
        }
        guard let command = MapCommand.pinSide(ids: selectedIDs, side: side, in: store.model)
        else { return }
        performKeepingSelection(command)
    }

    // MARK: validation (chained from the single validateMenuItem)

    /// Honest enabling for the F-EDT-11 items: Balance stays available
    /// whenever a root has two or more children (repeatable even after a
    /// pass has pinned them), Sort needs a selected node with children,
    /// Reset needs a stored offset, Pin needs a selected root child. The
    /// Pin radios carry the checkmark of the shared side.
    func validateStructureMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        guard let model = store?.model else { return nil }
        switch menuItem.action {
        case #selector(balanceMapAction(_:)):
            return !canvas.isEditing && MapCommand.canBalance(in: model)
        case #selector(sortChildrenAction(_:)):
            return !canvas.isEditing
                && selectedIDs.contains { (model.nodes[$0]?.children.count ?? 0) > 1 }
        case #selector(resetPositionAction(_:)):
            return !canvas.isEditing
                && selectedIDs.contains { model.nodes[$0]?.offset != nil }
        case #selector(pinSideAction(_:)):
            let rootChildren = selectedIDs.filter { MapCommand.isRootChild($0, in: model) }
            guard !canvas.isEditing, !rootChildren.isEmpty else { return false }
            let sides = rootChildren.map { model.nodes[$0]?.side }
            switch menuItem.tag {
            case 0: menuItem.state = sides.allSatisfy { $0 == .left } ? .on : .off
            case 1: menuItem.state = sides.allSatisfy { $0 == .right } ? .on : .off
            default: menuItem.state = sides.allSatisfy { $0 == nil } ? .on : .off
            }
            return true
        default:
            return nil
        }
    }
}
