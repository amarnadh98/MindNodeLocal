import AppKit
import MapCore

/// The detachable floating note window (F-CNT-1): the popover's Detach
/// button (or View ▸ for a node with a note) opens this window, which
/// stays bound to the node it was opened for, takes the node's text as
/// its title, and follows that node's title as it changes. Closing the
/// window flushes the live text; deleting/undoing the node away closes
/// it without a lost-text commit (there is nowhere to write).
@MainActor
final class DetachedNoteWindowController: NSWindowController, NSWindowDelegate {
    let nodeID: String
    /// Called after the window closes, so the host drops its reference
    /// (a later Detach reopens a fresh window).
    var onClose: (() -> Void)?
    private let editor: NoteEditorViewController
    private let session: NoteEditingSession
    private var suppressCommitOnClose = false
    private var isClosing = false

    init(
        nodeID: String,
        nodeTitle: String,
        note: String?,
        committedText: String,
        sessionToken: NoteEditSessionToken = NoteEditSessionToken(),
        commit: @escaping (_ nodeID: String, _ text: String, _ session: NoteEditSessionToken) -> Void,
        sessionEnded: @escaping () -> Void
    ) {
        self.nodeID = nodeID
        self.editor = NoteEditorViewController(chrome: .window)
        self.session = NoteEditingSession(
            nodeID: nodeID, text: note ?? "", committedText: committedText,
            sessionToken: sessionToken, commit: commit, sessionEnded: sessionEnded)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 340),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = nodeTitle.isEmpty ? "Note" : nodeTitle
        window.minSize = NSSize(width: 280, height: 220)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = false
        window.contentViewController = editor
        super.init(window: window)
        window.delegate = self
        editor.configure(nodeTitle: nodeTitle, text: note ?? "")
        editor.onTextChange = { [weak session] text in session?.updateText(text) }
        editor.onFocusLoss = { [weak session] in session?.commitNow() }
    }

    required init?(coder: NSCoder) {
        nil
    }

    var text: String {
        get { editor.text }
        set {
            editor.text = newValue
            session.updateText(newValue)
        }
    }

    /// The node's title changed: the floating window follows it.
    func updateNodeTitle(_ title: String) {
        window?.title = title.isEmpty ? "Note" : title
        editor.refreshNodeTitle(title)
    }

    /// An external model change (undo/redo, AI, another surface): adopt
    /// it when this surface has no pending text; keep the live local
    /// text (and move the baseline) when both changed.
    func updateExternalText(_ note: String?) {
        let text = note ?? ""
        if session.reconcileExternalChange(text) {
            editor.refreshText(text)
        }
    }

    /// Commits pending text without ending the session (the document's
    /// save/quit flush).
    func flushPendingText() {
        session.commitNow()
    }

    /// Receives another surface's Detach hand-off: continue the sender's
    /// session token, show its live text and focus the window. Never
    /// drops text when a window for this node is already open.
    func adoptTransferredText(_ text: String, token: NoteEditSessionToken) {
        session.adopt(sessionToken: token)
        editor.text = text
        session.updateText(text)
        window?.makeKeyAndOrderFront(nil)
        editor.focusEditor()
    }

    /// The node is gone: close without writing a note to nowhere.
    func closeForDeletedNode() {
        suppressCommitOnClose = true
        session.discard()
        close()
    }

    /// Window close: flush the live text and end the undo group.
    func windowWillClose(_ notification: Notification) {
        guard !isClosing else { return }
        isClosing = true
        if suppressCommitOnClose {
            session.discard()
        } else {
            session.end()
        }
        onClose?()
    }
}

extension NoteEditorViewController {
    /// The floating window's title follows the node; the in-editor
    /// subtitle does too.
    func refreshNodeTitle(_ title: String) {
        setNodeSubtitle(title)
    }
}
