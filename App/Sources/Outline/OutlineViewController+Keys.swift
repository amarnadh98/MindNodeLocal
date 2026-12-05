import AppKit
import CanvasKit
import MapCore

/// The outline's keyboard routing (F-OUT-3), split out of
/// `OutlineViewController` to keep that class body under the lint
/// budget. `OutlineView` calls these before AppKit's own key handling,
/// so the menu's canvas equivalents (⇥ "Add Child", ⏎ "Add Sibling
/// Below", ⌫ "Delete"…) never fire while a row is selected.
extension OutlineViewController {
    // MARK: structural key routing (F-OUT-3) — reached from OutlineView

    /// The keys the menu must not steal while a row is selected.
    func performStructuralKey(with event: NSEvent) -> Bool {
        guard !isEditing,
            let key = event.charactersIgnoringModifiers, key.count == 1
        else { return false }
        let flags = event.modifierFlags
        let hasCommand = flags.contains(.command)
        let hasOption = flags.contains(.option)
        let hasShift = flags.contains(.shift)
        switch (key, hasCommand, hasOption, hasShift) {
        case ("\r", false, false, false):
            newRowBelowSelection()
            return true
        case ("\t", false, false, false):
            indentSelection()
            return true
        case ("\t", false, false, true):
            outdentSelection()
            return true
        case ("\u{7f}", false, false, _):
            mergeSelection()
            return true
        case ("\u{1b}", false, false, false):
            beginEditingSelection()
            return true
        case ("\u{f700}", true, false, _):
            moveSelection(downward: false)
            return true
        case ("\u{f701}", true, false, _):
            moveSelection(downward: true)
            return true
        case ("\u{f702}", true, true, _):
            foldSelection(folded: true)
            return true
        case ("\u{f703}", true, true, _):
            foldSelection(folded: false)
            return true
        case ("\u{f705}", false, false, _):
            beginEditingSelection()
            return true
        default:
            return false
        }
    }

    /// Plain ←/→ in row-selection mode: ← folds (or climbs to the
    /// parent on a leaf/expanded row), → unfolds (or dives into the
    /// first child). KeyDown-only, like the canvas's arrow moves.
    func performArrowNavigation(with event: NSEvent) -> Bool {
        guard !isEditing,
            let key = event.charactersIgnoringModifiers, key.count == 1
        else { return false }
        let flags = event.modifierFlags
        guard !flags.contains(.command), !flags.contains(.option) else { return false }
        guard let model, let id = primarySelectedRowID(), let node = model.nodes[id] else { return false }
        switch key {
        case "\u{f702}":
            if !node.children.isEmpty, !node.folded, outlineView.isItemExpanded(id) {
                perform(OutlineCommands.foldCommand(id: id, folded: true, in: model))
            } else if let parent = node.parent {
                selectRows(ids: [parent])
            }
            return true
        case "\u{f703}":
            if !node.children.isEmpty {
                if node.folded {
                    perform(OutlineCommands.foldCommand(id: id, folded: false, in: model))
                } else if let first = displayedChildren(of: id).first {
                    selectRows(ids: [first])
                }
            }
            return true
        default:
            return false
        }
    }
}
