import AppKit
import CanvasKit
import MapCore

/// The note surfaces (F-CNT-1): the ⇧⌘K popover, the Detach button's
/// floating window and the persistent Notes sidebar. All three host
/// the same Markdown editor; every commit is ONE `setNote` command in
/// one coalesced undo step per editing session, and a deleted node
/// clears its surface instead of writing into a void.
@MainActor
extension DocumentWindowController {
    /// View ▸ Notes Sidebar (⌥⌘N): shows/hides the persistent trailing
    /// pane; visibility persists per user, like the inspector.
    @objc func toggleNotesSidebarAction(_ sender: Any?) {
        notesSidebar.toggleVisibility()
    }

    /// The first-show hook for windows opened with the persisted
    /// Notes-sidebar preference on.
    func notesSidebarWindowDidShow() {
        notesSidebar.installIfNeeded()
    }

    /// ⇧⌘K: the note popover anchored to the node. One editing session
    /// commits ONE `setNote` (idle commits coalesce, close flushes).
    func openNotePopover(id: String) {
        guard let store = contentStore, let node = store.model.nodes[id] else { return }
        notePopoverHolder?.close()
        let holder = NotePopoverHolder(
            nodeID: id,
            note: node.note,
            commit: { [weak self] nodeID, text in self?.commitNote(id: nodeID, text: text) },
            sessionEnded: { [weak self] in self?.endNoteSession() }
        )
        holder.onDetach = { [weak self] nodeID, text in
            guard let self else { return }
            self.notePopoverHolder = nil
            self.openDetachedNote(nodeID: nodeID, text: text)
        }
        notePopoverHolder = holder
        holder.present(anchor: canvas.viewRect(of: id) ?? canvas.bounds, of: canvas)
    }

    /// The Detach destination (and the window's own door): a floating
    /// note window bound to `nodeID`, titled with the node text.
    func openDetachedNote(nodeID: String, text: String? = nil) {
        guard let store = contentStore, let node = store.model.nodes[nodeID] else { return }
        if let existing = detachedNoteWindows[nodeID] {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = DetachedNoteWindowController(
            nodeID: nodeID,
            nodeTitle: node.title.text,
            note: text ?? node.note,
            committedText: node.note ?? "",
            commit: { [weak self] nodeID, text in self?.commitNote(id: nodeID, text: text) },
            sessionEnded: { [weak self] in self?.endNoteSession() }
        )
        controller.onClose = { [weak self] in
            self?.detachedNoteWindows[nodeID] = nil
        }
        detachedNoteWindows[nodeID] = controller
        controller.showWindow(nil)
        controller.window?.center()
        controller.window?.makeKeyAndOrderFront(nil)
    }

    /// One `setNote` (the command validates the node, so a stale
    /// surface can never write into a deleted node). Consecutive notes
    /// in an open session coalesce in the store into one undo step.
    func commitNote(id: String, text: String) {
        guard let store = contentStore, store.model.nodes[id] != nil else { return }
        let normalized = text.isEmpty ? nil : text
        guard store.model.nodes[id]?.note != normalized else { return }
        try? store.perform(.setNote(id: id, note: normalized))
    }

    /// Closes the store's coalescing window: the next editing session
    /// is a new undo step (called by every surface's session end).
    func endNoteSession() {
        contentStore?.closeEditSession()
    }

    /// Every store change: the sidebar follows the model (deleted/
    /// restored nodes, undo) and detached windows retitle or close.
    func refreshNoteSurfaces() {
        notesSidebar.modelDidChange()
        if let holder = notePopoverHolder, contentStore?.model.nodes[holder.nodeID] == nil {
            holder.close()
            notePopoverHolder = nil
        }
        for (nodeID, controller) in Array(detachedNoteWindows) {
            guard let node = contentStore?.model.nodes[nodeID] else {
                controller.closeForDeletedNode()
                continue
            }
            controller.updateNodeTitle(node.title.text)
            controller.updateExternalText(node.note)
        }
    }

    /// Window/document close: flush every open surface before teardown.
    func closeNoteSurfaces() {
        notePopoverHolder?.close()
        notePopoverHolder = nil
        notesSidebar.close()
        for controller in Array(detachedNoteWindows.values) {
            controller.close()
        }
        detachedNoteWindows.removeAll()
    }

    /// The Notes-sidebar item's checkmark and the notes actions' state.
    func validateNotesMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(toggleNotesSidebarAction(_:)):
            menuItem.state = notesSidebar.isVisible ? .on : .off
            return true
        case #selector(noteAction(_:)):
            return !canvas.isEditing && !canvas.selection.isEmpty
        default:
            return nil
        }
    }
}
