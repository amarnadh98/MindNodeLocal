import Foundation
import MapCore

/// Reminders access as the UI needs it (F-TSK-4, SPEC §12). The sync
/// needs to *read* a list, so only `.fullAccess` is sufficient; a
/// write-only grant cannot merge.
enum ReminderAuthorization: Equatable, Sendable {
    case notDetermined
    case denied
    case restricted
    case fullAccess
    case writeOnly

    var canSync: Bool { self == .fullAccess }
}

/// One Reminders list the document can sync with. The identifier is
/// EventKit's `calendarIdentifier`, stable for the life of the list.
struct ReminderListRef: Hashable, Sendable, Identifiable {
    var identifier: String
    var title: String

    var id: String { identifier }
}

/// A date-only due value, matching the document's `YYYY-MM-DD` storage
/// (SPEC §8.2). Reminders due *times* are deliberately not mapped:
/// Arbor's due date is a day.
struct ReminderDueDate: Hashable, Sendable {
    var year: Int
    var month: Int
    var day: Int
}

/// The portable value the sync engine sees for one reminder. The
/// EventKit backend maps `EKReminder` to this at the boundary, so the
/// planner and its tests never touch EventKit.
struct ReminderSnapshot: Hashable, Sendable {
    var identifier: String
    var title: String
    var notes: String?
    var due: ReminderDueDate?
    /// EventKit's 0–9 priority scale (0 = none, 1 = high, 5 = medium,
    /// 9 = low).
    var priority: Int
    var isCompleted: Bool
    var url: String?
    var lastModified: Date?
}

/// What Arbor writes to a reminder. Same shape as a snapshot minus the
/// identifier and modification time, which EventKit owns.
struct ReminderDraft: Equatable, Sendable {
    var title: String
    var notes: String?
    var due: ReminderDueDate?
    var priority: Int
    var isCompleted: Bool
    var url: String?
}

/// The EventKit seam (SPEC §11.2: the app wires the platform API; the
/// merge logic is pure). A fake implements this in tests, so mapping,
/// conflicts, deletion handling and the one-undo-step pass are all
/// exercised without Reminders access.
@MainActor
protocol ReminderStore: AnyObject {
    func authorizationStatus() -> ReminderAuthorization
    /// Requests full access. Only the explicit opt-in path calls this.
    func requestFullAccess() async -> Bool
    func lists() async throws -> [ReminderListRef]
    func createList(named title: String) async throws -> ReminderListRef
    func reminders(inList listID: String) async throws -> [ReminderSnapshot]
    func createReminder(_ draft: ReminderDraft, inList listID: String) async throws -> ReminderSnapshot
    /// Applies `draft` and, when `listID` is not nil and names another
    /// list, moves the reminder there (EventKit allows changing an
    /// `EKReminder`'s calendar). A move keeps the reminder's identity, so
    /// switching lists never leaves a duplicate in the old one.
    func updateReminder(
        identifier: String, with draft: ReminderDraft, listID: String?
    ) async throws -> ReminderSnapshot
    func deleteReminder(identifier: String) async throws
    /// EventKit's store-changed notification, delivered on the main
    /// actor. The coordinator debounces it like a task edit.
    var onStoreChanged: (@MainActor () -> Void)? { get set }
}

/// Mapping between one node and one reminder (F-TSK-4), pure and
/// headless. The deep link is the durable half of the mapping: if the
/// sync sidecar is lost, a reminder's URL still points back at its node.
enum ReminderMapping {
    /// `x-arbor://open?doc=<docID>&node=<nodeID>` — the same form
    /// F-REL-5's Copy Node Link and the URL router use.
    static func deepLink(docID: String, nodeID: String) -> String {
        "x-arbor://open?doc=\(docID)&node=\(nodeID)"
    }

    /// The document and node a reminder URL points at, when it is one of
    /// Arbor's own deep links. Foreign or malformed URLs read as nil.
    static func linkTarget(of url: String?) -> (docID: String?, nodeID: String?)? {
        guard let url, case .arbor(let docID, let nodeID) = ArborLink.parse(url) else { return nil }
        return (docID, nodeID)
    }

    /// Do two document ids name the same document? Document ids are
    /// compared case-insensitively: a deep link pasted, retyped or
    /// normalized by another app may differ in case, and treating that
    /// as "another document" would strand the pair (ADR-0048). Either
    /// side being nil means "unspecified", which belongs to everybody.
    static func sameDocument(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (.none, _), (_, .none): return true
        case (let left?, let right?): return left.caseInsensitiveCompare(right) == .orderedSame
        }
    }

    /// True when `docID` names a document other than `ours` — the deep
    /// link's owner is somebody else, so the pair is not ours to drive.
    static func belongsToAnotherDocument(_ docID: String?, ours: String) -> Bool {
        guard let docID else { return false }
        return docID.caseInsensitiveCompare(ours) != .orderedSame
    }

    /// The reminder fields a node owns. Title, note, due, priority,
    /// completion and the deep link map 1:1; `repeat` stays local (it is
    /// an Arbor recurrence rule, not an EventKit one).
    static func draft(for node: Node, docID: String) -> ReminderDraft {
        ReminderDraft(
            title: node.title.text,
            notes: normalizedNote(node.note),
            due: dueDate(from: node.task?.due),
            priority: ekPriority(from: node.task?.priority),
            isCompleted: node.task?.done ?? false,
            url: deepLink(docID: docID, nodeID: node.id))
    }

    static func draft(for reminder: ReminderSnapshot) -> ReminderDraft {
        ReminderDraft(
            title: reminder.title,
            notes: normalizedNote(reminder.notes),
            due: reminder.due,
            priority: reminder.priority,
            isCompleted: reminder.isCompleted,
            url: reminder.url)
    }

    /// An empty note is no note, the same normalization `setNote` applies.
    static func normalizedNote(_ note: String?) -> String? {
        guard let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    // MARK: due dates

    /// Parses the document's `YYYY-MM-DD` shape into calendar
    /// components. Values that do not name a real day (2026-02-30) read
    /// as nil rather than silently normalizing.
    static func dueDate(from storage: String?) -> ReminderDueDate? {
        guard let storage else { return nil }
        let parts = storage.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
            parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
            year > 0, (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return ReminderDueDate(year: year, month: month, day: day)
    }

    /// The document's storage shape (`YYYY-MM-DD`).
    static func storage(from due: ReminderDueDate?) -> String? {
        guard let due else { return nil }
        return String(format: "%04d-%02d-%02d", due.year, due.month, due.day)
    }

    // MARK: priority

    /// Arbor's 1 (high), 2 (medium), 3 (low) onto EventKit's scale.
    static func ekPriority(from priority: Int?) -> Int {
        switch priority {
        case 1: 1
        case 2: 5
        case 3: 9
        default: 0
        }
    }

    /// EventKit's 0–9 scale back onto Arbor's 1–3 (1–4 high, 5–8 medium,
    /// 9 low). 0 means "no priority".
    static func priority(fromEK ekPriority: Int) -> Int? {
        switch ekPriority {
        case 0: nil
        case 1...4: 1
        case 5...8: 2
        default: 3
        }
    }

    /// The task value a reminder implies, preserving the node's local
    /// repeat rule and the link being assigned.
    static func task(
        from reminder: ReminderSnapshot, existing: NodeTask?, reminderID: String
    ) -> NodeTask {
        NodeTask(
            done: reminder.isCompleted,
            due: storage(from: reminder.due),
            priority: priority(fromEK: reminder.priority),
            repeat: existing?.repeat,
            reminderID: reminderID)
    }
}
