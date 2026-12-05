import Foundation
import MapCore

/// One note editing session for one node (F-CNT-1, F-DOC-2): the live
/// text plus its commit policy. Every commit is a `setNote` through the
/// document's `MapStore`; the store coalesces consecutive `setNote`s that
/// carry the SAME session token, so idle commits, focus loss and the
/// final close all fold into ONE undo step. The explicit token keeps an
/// unrelated `setNote` (Find & Replace, AI, automation) from merging into
/// the open session. Ending the session calls the host's "session ended"
/// hook (`MapStore.closeEditSession`), so the next session is a fresh
/// undo step.
///
/// Typing never touches the model synchronously: `updateText` arms an
/// idle commit (~1 s), and the surface commits immediately on focus
/// loss / close. A surface transfer (popover → floating window) hands the
/// live text AND the token over without committing, keeping the whole
/// flow one session.
@MainActor
final class NoteEditingSession {
    let nodeID: String
    /// The explicit coalescing token for this session (shared with any
    /// surface that receives the hand-off).
    private(set) var sessionToken = NoteEditSessionToken()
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
    private let commit: (_ nodeID: String, _ text: String, _ session: NoteEditSessionToken) -> Void
    private let sessionEnded: () -> Void

    init(
        nodeID: String,
        text: String,
        committedText: String? = nil,
        sessionToken: NoteEditSessionToken = NoteEditSessionToken(),
        idleDelay: Duration = NoteEditingSession.defaultIdleDelay,
        commit: @escaping (_ nodeID: String, _ text: String, _ session: NoteEditSessionToken) -> Void,
        sessionEnded: @escaping () -> Void
    ) {
        self.nodeID = nodeID
        self.text = text
        self.lastCommittedText = committedText ?? text
        self.sessionToken = sessionToken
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
        commit(nodeID, text, sessionToken)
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

    /// Hands the live text AND the coalescing token to a different
    /// surface without committing and without closing the undo group
    /// (the popover's Detach button): the receiving surface continues
    /// the same session, so the debounced commits still fold into one
    /// undo step.
    func transferOut() -> NoteSessionHandoff {
        isClosed = true
        idleTask?.cancel()
        idleTask = nil
        return NoteSessionHandoff(text: text, token: sessionToken)
    }

    /// Adopts the hand-off token (the existing-window Detach path), so
    /// the receiving surface's next commit continues the sender's undo
    /// group instead of opening a second one.
    func adopt(sessionToken token: NoteEditSessionToken) {
        guard !isClosed else { return }
        sessionToken = token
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

    /// The model's note changed under this session (undo/redo, AI,
    /// another surface). Returns true when the surface should adopt
    /// `newText`; the session's baseline always follows the model, so an
    /// open surface can never stay stale.
    ///
    /// When the local surface has no pending edits (its text equals the
    /// last committed baseline) it adopts the external text. When both
    /// changed, the local pending text is kept — the user is actively
    /// typing here — and becomes the next writer; the external text is
    /// never silently applied over a live edit, and the local surface
    /// never commits against a stale baseline.
    func reconcileExternalChange(_ newText: String) -> Bool {
        guard !isClosed else { return false }
        guard newText != text else {
            lastCommittedText = newText
            return false
        }
        if text == lastCommittedText {
            // No local edits: adopt the model's text and baseline.
            idleTask?.cancel()
            idleTask = nil
            text = newText
            lastCommittedText = newText
            return true
        }
        // Both changed: keep the live local text, but move the baseline
        // to the model so the next commit is a deliberate last write,
        // not a stale overwrite of the session's start text.
        lastCommittedText = newText
        return false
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

/// The Detach hand-off: the live text plus the session token it belongs
/// to, so the receiving surface continues the same undo group.
struct NoteSessionHandoff {
    let text: String
    let token: NoteEditSessionToken
}
