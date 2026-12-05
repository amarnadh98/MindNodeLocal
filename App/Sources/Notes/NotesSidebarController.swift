import AppKit
import MapCore

/// The persistent Notes sidebar (F-CNT-1, SPEC §4.1): a trailing split
/// item like the inspector that follows the canvas selection and hosts
/// the shared Markdown note editor. Visibility persists per user in
/// `DocumentPreferences.notesSidebarVisible`; the pane is installed
/// lazily so a document without it keeps its plain content view.
///
/// The sidebar is one editing surface: changing the selected node
/// flushes the session (one coalesced `setNote`, one undo step) before
/// loading the next node's note. A deleted node clears the editor to
/// the empty state; undo that restores the node brings its note back
/// through the next selection refresh.
@MainActor
final class NotesSidebarController {
    weak var host: DocumentWindowController?

    private(set) var editor: NoteEditorViewController
    private(set) var session: NoteEditingSession?
    private(set) var currentNodeID: String?

    var isVisible: Bool {
        guard let host, host.inspector.hasSplit else { return false }
        return host.inspector.isNotesPaneVisible
    }

    var text: String {
        get { editor.text }
        set {
            editor.text = newValue
            session?.updateText(newValue)
        }
    }

    /// Test/accessibility seam: the sidebar is showing a placeholder
    /// instead of an editor (no selection, or the node was deleted).
    var isEmptyStateVisible: Bool { editor.showsEmptyState }

    init() {
        editor = NoteEditorViewController(chrome: .sidebar)
    }

    /// Wires the editor once the host exists (it owns the commit path).
    func attach(_ host: DocumentWindowController) {
        self.host = host
        editor.onTextChange = { [weak self] text in self?.session?.updateText(text) }
        editor.onFocusLoss = { [weak self] in self?.session?.commitNow() }
        editor.showEmptyState(true)
    }

    // MARK: visibility

    /// View ▸ Toggle Notes Sidebar: show/hide, persisting the choice.
    func toggleVisibility() {
        guard let host = host, host.window != nil else { return }
        if isVisible {
            endSession()
            // Forget the binding: the pane is gone, and a later show
            // must bind a fresh session for whatever is selected then.
            currentNodeID = nil
            host.inspector.removeNotesPane()
            DocumentPreferences.notesSidebarVisible = false
        } else {
            host.inspector.installNotesPane(editor, collapsed: false)
            DocumentPreferences.notesSidebarVisible = true
            // Always (re)bind the current selection: the session was
            // ended when the pane was last hidden.
            selectionDidChange()
        }
        host.documentToolbar?.validateVisibleItems()
    }

    /// First-show path for a window opened with the persisted
    /// preference on.
    func installIfNeeded() {
        guard let host, host.window != nil, !host.inspector.hasNotesPane else { return }
        guard DocumentPreferences.notesSidebarVisible else { return }
        host.inspector.installNotesPane(editor, collapsed: false)
        selectionDidChange()
    }

    // MARK: selection / model following

    /// The canvas selection changed (or the pane just appeared): flush
    /// the previous node's session and load the new selection's note.
    /// A missing session for the current node (hide → show, install
    /// path) always rebinds, so keystrokes never land on a dead session.
    func selectionDidChange() {
        guard isVisible, let host, let store = host.store else { return }
        let selected = host.canvas.selection.sorted().first
        if selected != currentNodeID || (selected != nil && session == nil) {
            session?.end()
            session = nil
            currentNodeID = selected
            loadCurrentNode()
            return
        }
        guard let id = currentNodeID, let node = store.model.nodes[id] else {
            showEmptyState()
            return
        }
        editor.setNodeSubtitle(node.title.text)
    }

    /// A store change (perform, undo, redo): the open node may have been
    /// deleted, restored or edited elsewhere.
    func modelDidChange() {
        guard isVisible, let host, let store = host.store else { return }
        guard let id = currentNodeID else { return }
        guard let node = store.model.nodes[id] else {
            session?.discard()
            session = nil
            currentNodeID = nil
            showEmptyState(message: "This node was deleted.")
            return
        }
        editor.setNodeSubtitle(node.title.text)
        // Keep the session baseline in step with the model even while
        // this editor has focus: a no-pending-edit surface adopts an
        // external change (AI, undo, another surface); a surface with
        // pending local text keeps it as the deliberate last write.
        let note = node.note ?? ""
        let shouldAdopt = session?.reconcileExternalChange(note) ?? true
        if shouldAdopt {
            editor.refreshText(note)
        }
    }

    /// Window close / document close: flush and end the session.
    func close() {
        endSession()
    }

    /// Commit pending text without ending the session — the document's
    /// save / quit flush (F-DOC-2: a save must never drop uncommitted
    /// note text, and the commit dirties the document so AppKit prompts).
    func flushPendingText() {
        session?.commitNow()
    }

    private func loadCurrentNode() {
        guard let host, let store = host.store, let id = currentNodeID,
            let node = store.model.nodes[id]
        else {
            showEmptyState()
            return
        }
        editor.configure(nodeTitle: node.title.text, text: node.note ?? "")
        session = NoteEditingSession(
            nodeID: id,
            text: node.note ?? "",
            commit: { [weak host] nodeID, text, token in
                host?.commitNote(id: nodeID, text: text, session: token)
            },
            sessionEnded: { [weak host] in host?.endNoteSession() }
        )
    }

    private func endSession() {
        session?.end()
        session = nil
    }

    private func showEmptyState(message: String = "Select a node to see its note.") {
        editor.showEmptyState(true, message: message)
    }
}
