import Foundation
import MapCore

/// Why a link was detached (ADR-0048). Only `.taskOff` is reversible: the
/// other two mean "the user's reminder is gone or belongs to another
/// document", which must never resurrect it.
enum ReminderDetachReason: String, Codable, Equatable, Sendable {
    /// The node stopped being a task. Turning it back on re-links (or, if
    /// the reminder is gone, mints a fresh one).
    case taskOff
    /// The reminder was deleted in Reminders: keep the task, never
    /// recreate the reminder.
    case reminderGone
    /// The reminder's deep link names another document or another node:
    /// the pair is not ours to drive.
    case foreign
}

/// One node's link bookkeeping (F-TSK-4). The durable link itself lives
/// in `map.json` (`task.reminderID`, part of the v1 schema); this record
/// holds only the timestamps conflict resolution needs and a `detached`
/// flag for a link the user removed locally.
struct ReminderNodeRecord: Codable, Equatable, Sendable {
    /// The reminder this node was last linked to.
    var reminderID: String
    /// When Arbor last synchronized this pair. A node whose
    /// `modified` is newer changed on the map side.
    var lastSyncedAt: Date
    /// The reminder's `lastModifiedDate` observed at that sync. A
    /// reminder newer than this changed on the Reminders side.
    var lastReminderModified: Date?
    /// The user removed the link locally (unticked the task, undid a
    /// sync, or deleted the reminder remotely). The reminder is left
    /// alone and is not re-imported automatically.
    var detached: Bool
    /// Why it was detached; nil on a record written before ADR-0048's
    /// review (a legacy `detached` record is treated as permanent).
    var detachReason: ReminderDetachReason?

    init(
        reminderID: String, lastSyncedAt: Date, lastReminderModified: Date?, detached: Bool,
        detachReason: ReminderDetachReason? = nil
    ) {
        self.reminderID = reminderID
        self.lastSyncedAt = lastSyncedAt
        self.lastReminderModified = lastReminderModified
        self.detached = detached
        self.detachReason = detachReason
    }
}

/// The per-document Reminders sync sidecar (`sync/reminders.json`
/// inside the `.arbor` package). It is document metadata, not a schema
/// change: `task.reminderID` already existed in formatVersion 1, and
/// the bookkeeping stays out of `map.json` so a sync pass never rewrites
/// the model's canonical JSON (ADR-0048).
struct RemindersSyncState: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    /// Off until the user opts in. Turning sync off keeps the mapping
    /// and tombstones so turning it back on never resurrects deleted
    /// items.
    var enabled: Bool
    var listIdentifier: String?
    var listTitle: String?
    /// Where reminders created in the list land as new nodes. Configurable
    /// in the sync sheet; nil falls back to the map's first root.
    var inboxNodeID: String?
    /// Opt-in: deleting a task also deletes its reminder. Off by default
    /// (SPEC F-TSK-4: deletions remove the link, not the other side).
    var deleteRemindersWithTasks: Bool
    /// nodeID → link record.
    var nodes: [String: ReminderNodeRecord]
    /// reminderID → when its node was deleted locally. Suppresses the
    /// reminder from being re-imported as a new node.
    var tombstones: [String: Date]
    var lastSyncAt: Date?

    init(
        version: Int = RemindersSyncState.currentVersion,
        enabled: Bool = false,
        listIdentifier: String? = nil,
        listTitle: String? = nil,
        inboxNodeID: String? = nil,
        deleteRemindersWithTasks: Bool = false,
        nodes: [String: ReminderNodeRecord] = [:],
        tombstones: [String: Date] = [:],
        lastSyncAt: Date? = nil
    ) {
        self.version = version
        self.enabled = enabled
        self.listIdentifier = listIdentifier
        self.listTitle = listTitle
        self.inboxNodeID = inboxNodeID
        self.deleteRemindersWithTasks = deleteRemindersWithTasks
        self.nodes = nodes
        self.tombstones = tombstones
        self.lastSyncAt = lastSyncAt
    }
}

/// `sync/reminders.json` (de)serialization. Pretty-printed with sorted
/// keys, like the rest of the package, so the sidecar is Git-diffable.
enum RemindersSyncCodec {
    static func decode(_ data: Data?) -> RemindersSyncState? {
        guard let data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = parseDate(raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Invalid ISO-8601 date: \(raw)")
        }
        return try? decoder.decode(RemindersSyncState.self, from: data)
    }

    static func encode(_ state: RemindersSyncState?) -> Data? {
        guard let state else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(dateString(date))
        }
        return try? encoder.encode(state)
    }

    private static func dateString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func parseDate(_ raw: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}

/// A short, stable description of the watchable sync status (F-TSK-4
/// "Shows sync status"). The coordinator publishes it; the sync sheet
/// and Settings ▸ Integrations render it, so both surfaces agree.
enum RemindersSyncStatus: Equatable, Sendable {
    /// No document opts in, or this document's sync is off.
    case off
    /// Opted in, but Reminders access has not been granted yet.
    case permissionNeeded
    case permissionDenied
    /// Opted in, but the chosen list is gone.
    case listMissing
    /// This package is a copy of another open map (same docID): sync is
    /// paused until the user makes it independent (ADR-0048).
    case suspended(String)
    case ready(lastSync: Date?)
    case syncing
    case synced(at: Date, summary: ReminderSyncSummary)
    case failed(String)

    /// The one wording the banner and the status row share.
    static let copySuspensionText =
        "This map is a copy of another open map — Reminders sync is paused."
}

/// What one pass changed, for the status line and tests.
struct ReminderSyncSummary: Equatable, Sendable {
    var createdReminders = 0
    var updatedReminders = 0
    var appliedInbound = 0
    var linked = 0
    var unlinked = 0
    var createdNodes = 0
    var deletedReminders = 0
    var skipped = 0

    var hasChanges: Bool {
        createdReminders + updatedReminders + appliedInbound + linked + unlinked + createdNodes
            + deletedReminders > 0
    }

    /// "2 updates · 1 new task" — the compact status row text.
    var text: String {
        var parts: [String] = []
        if createdReminders > 0 { parts.append("\(createdReminders) sent") }
        if updatedReminders > 0 { parts.append("\(updatedReminders) sent") }
        if appliedInbound > 0 { parts.append("\(appliedInbound) received") }
        if createdNodes > 0 { parts.append("\(createdNodes) new task\(createdNodes == 1 ? "" : "s")") }
        if linked > 0 { parts.append("\(linked) linked") }
        if unlinked > 0 { parts.append("\(unlinked) unlinked") }
        if deletedReminders > 0 { parts.append("\(deletedReminders) deleted") }
        return parts.isEmpty ? "Up to date" : parts.joined(separator: " · ")
    }
}
