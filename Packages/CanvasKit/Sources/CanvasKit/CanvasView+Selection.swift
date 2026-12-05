import MapCore

/// Selection maintenance for the editing loop (F-CAN-4: the selection
/// stays valid after every model change). The three selections are
/// exclusive (F-REL-1/2): setting a non-empty node selection clears the
/// connection and boundary selections, so the inspector, ⌫ and the
/// menus always act on the visible context.
extension CanvasView {
    /// F-STD-6: replaces the mastery overlay's marks (nil hides it).
    /// Pure view state — never touches the model or the change count —
    /// and cheap: the layer tree draws marks over the existing scene.
    public func setMasteryMarks(_ marks: [String: MasteryMark]?) {
        layerTree.masteryMarks = marks
        guard let scene else { return }
        layerTree.mastery.update(marks, scene: scene, camera: camera)
    }

    /// Sets the selection, dropping ids that no longer exist in the
    /// scene (deleted nodes, descendants of newly folded nodes). A
    /// non-empty node selection clears the connection and boundary
    /// selections (F-REL-1/2's exclusivity) — the outline pane and the
    /// arrow keys both land here, and without this the inspector and ⌫
    /// would keep acting on the relation selected before them.
    public func setSelection(_ ids: Set<String>) {
        selection = ids.filter { scene?.nodes[$0] != nil }
        if !selection.isEmpty {
            clearRelationSelection()
        }
        syncSelectionRings()
        needsDisplay = true
        onSelectionChange?(selection)
    }

    /// Drops selection ids that fell out of the scene in a rebuild.
    public func pruneSelection() {
        let valid = selection.filter { scene?.nodes[$0] != nil }
        guard valid != selection else { return }
        selection = valid
        syncSelectionRings()
        needsDisplay = true
        onSelectionChange?(selection)
    }

    /// True when `id` renders left of its root — its incoming branch
    /// heads left — so promote/demote mirror there (F-EDT-6).
    public func isOnLeftSide(_ id: String) -> Bool {
        scene?.branches.contains { $0.childID == id && $0.direction == .left } ?? false
    }
}
