import Foundation
import MapCore

/// A copied package (File ▸ Duplicate, Library ▸ Duplicate, Save As of an
/// open map) carries the original's docID, its `task.reminderID` links and
/// its sidecar. Two documents driving one reminder would rewrite each
/// other on every pass — each write echoes `EKEventStoreChanged`, which
/// schedules the other's next pass — so a copy opens as its own document:
/// a fresh docID, no links and sync switched off (ADR-0048).
enum RemindersSyncCopy {
    /// The model a copied document opens with: a fresh document identity
    /// and no Reminders links (the tasks themselves are untouched).
    static func detachedModel(_ model: MapModel) -> MapModel {
        var copy = model
        copy.docID = UUID().uuidString
        for (id, node) in copy.nodes where node.task?.reminderID != nil {
            copy.nodes[id]?.task?.reminderID = nil
        }
        return copy
    }

    /// The sidecar a copied document opens with: sync off, no per-node
    /// records and no tombstones, so the copy never claims the original's
    /// reminders and never suppresses the original's re-imports.
    static func detachedState(_ state: RemindersSyncState?) -> RemindersSyncState? {
        guard let state else { return nil }
        return RemindersSyncState(
            enabled: false, deleteRemindersWithTasks: state.deleteRemindersWithTasks)
    }

    /// Rewrites a package on disk as a detached copy (Library ▸
    /// Duplicate copies the package, then this gives the copy its own
    /// identity). The wrapper is reused, so assets, review logs and Quick
    /// Look previews are preserved; only `map.json`, `meta.json` and the
    /// sync sidecar change.
    static func detachPackage(at url: URL) throws {
        let root = try FileWrapper(url: url, options: [])
        let contents: PackageContents
        do {
            contents = try ArborPackage.read(from: root)
        } catch ArborError.unsupportedFormatVersion {
            // A package from a newer app version cannot be re-encoded
            // safely. Leave its bytes alone: the open path detaches a copy
            // whose identity collides with a live document.
            return
        }
        let model = detachedModel(contents.model)
        let meta = PackageMeta(
            formatVersion: contents.meta.formatVersion,
            appVersion: contents.meta.appVersion,
            created: contents.meta.created,
            modified: contents.meta.modified,
            docID: model.docID,
            lastModifiedBy: contents.meta.lastModifiedBy)
        try ArborPackage.updateFileWrapper(root, model: model, meta: meta)
        ArborPackage.setRemindersSyncData(nil, in: root)
        root.preferredFilename = url.lastPathComponent
        try root.write(to: url, options: .atomic, originalContentsURL: url)
    }
}
