import AppKit
import MapCore

/// ⇧⌘K's note popover (F-CNT-1): the shared Markdown editor anchored
/// to the node, plus the Detach button that hands the live text to a
/// floating window. One editing session commits ONE `setNote` (idle
/// commits coalesce, the close flushes and ends the group), so a
/// click-away can never lose text and ⌘Z restores the whole session
/// (F-DOC-2).
@MainActor
final class NotePopoverHolder: NSObject, NSPopoverDelegate {
    let nodeID: String
    /// The detach hand-off: the live text plus its session token, taken
    /// out of this surface without committing so the floating window can
    /// continue the same undo session.
    var onDetach: ((_ nodeID: String, _ handoff: NoteSessionHandoff) -> Void)?

    private let editor: NoteEditorViewController
    private let session: NoteEditingSession
    private let popover = NSPopover()
    private var didDetach = false

    init(
        nodeID: String,
        note: String?,
        commit: @escaping (_ nodeID: String, _ text: String, _ session: NoteEditSessionToken) -> Void,
        sessionEnded: @escaping () -> Void
    ) {
        self.nodeID = nodeID
        self.editor = NoteEditorViewController(chrome: .popover)
        self.session = NoteEditingSession(
            nodeID: nodeID, text: note ?? "", commit: commit, sessionEnded: sessionEnded)
        super.init()
        editor.configure(nodeTitle: nil, text: note ?? "")
        editor.onTextChange = { [weak session] text in session?.updateText(text) }
        editor.onFocusLoss = { [weak session] in session?.commitNow() }
        editor.onDetach = { [weak self] in self?.detach() }
        popover.contentViewController = editor
        popover.contentSize = NSSize(width: 360, height: 320)
        popover.behavior = .transient
        popover.delegate = self
    }

    func present(anchor: NSRect, of view: NSView) {
        popover.show(relativeTo: anchor, of: view, preferredEdge: .maxY)
        editor.focusEditor()
    }

    /// The session's live text (test seam and the detach hand-off).
    var text: String {
        get { editor.text }
        set {
            editor.text = newValue
            session.updateText(newValue)
        }
    }

    /// Ends the session — the popover's own close runs the delegate
    /// path, committing the single `setNote`.
    func close() {
        popover.close()
    }

    /// Commits pending text without ending the session: the document's
    /// save/quit flush (no live popover text is ever dropped).
    func flushPendingText() {
        session.commitNow()
    }

    /// The Detach button: take the live text out of this session
    /// without committing, close the popover and open (or hand to) the
    /// floating window on the same text and the same session token. The
    /// undo group stays open, so the detached session is still one undo
    /// step with what was typed here.
    func detach() {
        guard !didDetach else { return }
        didDetach = true
        let handoff = session.transferOut()
        popover.close()
        onDetach?(nodeID, handoff)
    }

    /// Click-away, Esc or the close button: flush the session and close
    /// its undo group.
    func popoverWillClose(_ notification: Notification) {
        session.end()
    }
}
