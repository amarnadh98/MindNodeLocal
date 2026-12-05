import Foundation

/// One note editing session for one node (F-CNT-1, F-DOC-2): the live
/// text plus its commit policy. Every commit is a `setNote` through the
/// document's `MapStore`; the store coalesces consecutive `setNote`s on
/// the same node while the session is open, so idle commits, focus loss
/// and the final close all fold into ONE undo step. Ending the session
/// calls the host's "session ended" hook (`MapStore.closeEditSession`),
/// so the next session on the same node is a new undo step.
///
/// Typing never touches the model synchronously: `updateText` arms an
/// idle commit (~1 s), and the surface commits immediately on focus
/// loss / close. A surface transfer (popover → floating window) hands
/// the live text over without committing, keeping the whole flow one
/// session.
@MainActor
final class NoteEditingSession {
    let nodeID: String
    /// The current live text — exactly what the editor shows.
    private(set) var text: String
    /// The text last handed to the model (or the session's start text).
    private var lastCommittedText: String
    private var idleTask: Task<Void, Never>?
    private var isClosed = false
    private var isCommitting = false

    /// How long typing rests before an idle commit (spec: ~1 s).
    static let defaultIdleDelay: Duration = .seconds(1)

    private let idleDelay: Duration
    private let commit: (_ nodeID: String, _ text: String) -> Void
    private let sessionEnded: () -> Void

    init(
        nodeID: String,
        text: String,
        committedText: String? = nil,
        idleDelay: Duration = NoteEditingSession.defaultIdleDelay,
        commit: @escaping (_ nodeID: String, _ text: String) -> Void,
        sessionEnded: @escaping () -> Void
    ) {
        self.nodeID = nodeID
        self.text = text
        self.lastCommittedText = committedText ?? text
        self.idleDelay = idleDelay
        self.commit = commit
        self.sessionEnded = sessionEnded
    }

    /// A text change from the editor: coalesce into the open undo group
    /// after a short idle period.
    func updateText(_ newText: String) {
        guard !isClosed else { return }
        text = newText
        armIdleCommit()
    }

    /// Commits the current text NOW (focus loss, selection change,
    /// window close). Safe to call repeatedly: an unchanged text is a
    /// no-op, and re-entrancy from the store's change notification is
    /// ignored.
    func commitNow() {
        idleTask?.cancel()
        idleTask = nil
        guard !isClosed, !isCommitting, text != lastCommittedText else { return }
        isCommitting = true
        lastCommittedText = text
        commit(nodeID, text)
        isCommitting = false
    }

    /// Ends the session: flush the live text, then close the store's
    /// coalescing window so the next session is a new undo step.
    func end() {
        guard !isClosed else { return }
        commitNow()
        isClosed = true
        idleTask?.cancel()
        idleTask = nil
        sessionEnded()
    }

    /// Hands the live text to a different surface without committing
    /// and without closing the undo group (the popover's Detach
    /// button): the receiving surface starts its own editor on the same
    /// text and the debounced commits still fold into one undo step.
    func transferOut() -> String {
        isClosed = true
        idleTask?.cancel()
        idleTask = nil
        return text
    }

    /// Drops the session without committing (the node was deleted or
    /// undone away while its note was open). Closes the undo group so a
    /// later note on a resurrected node is a new step.
    func discard() {
        guard !isClosed else { return }
        isClosed = true
        idleTask?.cancel()
        idleTask = nil
        sessionEnded()
    }

    /// The model's note changed under an open session (undo/redo, AI,
    /// another surface): accept it as the session's new baseline
    /// without scheduling a commit.
    func syncExternally(_ newText: String) {
        guard !isClosed else { return }
        idleTask?.cancel()
        idleTask = nil
        text = newText
        lastCommittedText = newText
    }

    private func armIdleCommit() {
        idleTask?.cancel()
        let delay = idleDelay
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.commitNow()
        }
    }
}
