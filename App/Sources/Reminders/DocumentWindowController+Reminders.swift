import AppKit
import MapCore

/// Format ▸ Sync Tasks with Reminders… and Sync Now (F-TSK-4). The
/// coordinator belongs to the document; this extension is only the
/// window's menu/responder surface.
@MainActor
extension DocumentWindowController {
    var remindersSync: RemindersSyncCoordinator? {
        (document as? MapDocument)?.remindersSync
    }

    /// Called once from `init`: the coordinator must not overwrite a
    /// node while one of its text surfaces is being edited.
    func setupReminders() {
        guard let mapDocument = document as? MapDocument else { return }
        mapDocument.remindersSync.inboundBlocked = { [weak self] in
            guard let self else { return false }
            if self.canvas.isEditing || self.outlineController.isEditing { return true }
            if self.notesSidebar.isVisible, self.notesSidebar.editor.isEditing { return true }
            // The popover holds a live session until it closes; a sync
            // must not rewrite the note under it.
            return self.notePopoverHolder != nil
        }
    }

    /// Opens the per-document opt-in sheet.
    @objc func remindersSyncAction(_ sender: Any?) {
        guard let remindersSync, let window else { return }
        remindersSync.presentSheet(over: window)
    }

    /// A manual pass (F-TSK-4 "sync status" + an obvious retry).
    @objc func remindersSyncNowAction(_ sender: Any?) {
        remindersSync?.syncNow()
    }

    /// The one `validateMenuItem` chain's Reminders branch; nil means
    /// "not a Reminders item".
    func validateRemindersMenuItem(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(remindersSyncAction(_:)):
            return true
        case #selector(remindersSyncNowAction(_:)):
            // A paused copy cannot run a pass; the sheet explains why.
            return remindersSync?.canSyncNow == true
        default:
            return nil
        }
    }
}
