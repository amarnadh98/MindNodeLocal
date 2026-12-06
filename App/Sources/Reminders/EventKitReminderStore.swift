import EventKit
import Foundation

/// EventKit's implementation of the sync seam (F-TSK-4). Everything
/// platform-specific lives here: the pure planner and runner above never
/// import EventKit.
///
/// Sandbox: the app declares
/// `com.apple.security.personal-information.calendars` and
/// `NSRemindersFullAccessUsageDescription`; access is requested only
/// when the user opts a document in (SPEC §12).
@MainActor
final class EventKitReminderStore: ReminderStore {
    enum StoreError: LocalizedError {
        case listMissing
        case reminderMissing
        case noWritableSource

        var errorDescription: String? {
            switch self {
            case .listMissing:
                "The Reminders list could not be found. Choose another list in the sync sheet."
            case .reminderMissing:
                "The reminder no longer exists."
            case .noWritableSource:
                "No Reminders account is available to create a list."
            }
        }
    }

    private let eventStore = EKEventStore()
    /// Notification tokens are immutable after `init`; `nonisolated(unsafe)`
    /// lets `deinit` unregister it without a main-actor hop (a deinit
    /// cannot `await`).
    nonisolated(unsafe) private var observer: NSObjectProtocol?
    var onStoreChanged: (@MainActor () -> Void)?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: eventStore, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onStoreChanged?()
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// The current authorization without an instance, for Settings and
    /// the sync sheet's status row.
    static func currentAuthorization() -> ReminderAuthorization {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted: .restricted
        case .fullAccess: .fullAccess
        case .writeOnly: .writeOnly
        @unknown default: .denied
        }
    }

    func authorizationStatus() -> ReminderAuthorization {
        Self.currentAuthorization()
    }

    func requestFullAccess() async -> Bool {
        do {
            return try await eventStore.requestFullAccessToReminders()
        } catch {
            return false
        }
    }

    func lists() async throws -> [ReminderListRef] {
        eventStore.calendars(for: .reminder)
            .map { ReminderListRef(identifier: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func createList(named title: String) async throws -> ReminderListRef {
        let calendar = EKCalendar(for: .reminder, eventStore: eventStore)
        calendar.title = title
        guard let source = preferredSource() else { throw StoreError.noWritableSource }
        calendar.source = source
        try eventStore.saveCalendar(calendar, commit: true)
        return ReminderListRef(identifier: calendar.calendarIdentifier, title: calendar.title)
    }

    func reminders(inList listID: String) async throws -> [ReminderSnapshot] {
        guard let calendar = calendar(withIdentifier: listID) else { throw StoreError.listMissing }
        let predicate = eventStore.predicateForReminders(in: [calendar])
        let snapshots: [ReminderSnapshot] = await withCheckedContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: (reminders ?? []).map(Self.snapshot))
            }
        }
        return snapshots
    }

    func createReminder(_ draft: ReminderDraft, inList listID: String) async throws -> ReminderSnapshot {
        guard let calendar = calendar(withIdentifier: listID) else { throw StoreError.listMissing }
        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = calendar
        Self.apply(draft, to: reminder)
        try eventStore.save(reminder, commit: true)
        return Self.snapshot(reminder)
    }

    func updateReminder(
        identifier: String, with draft: ReminderDraft, listID: String?
    ) async throws -> ReminderSnapshot {
        guard let reminder = eventStore.calendarItem(withIdentifier: identifier) as? EKReminder
        else { throw StoreError.reminderMissing }
        // Switching lists is a move, not a recreate: EventKit lets a
        // reminder change calendars, and its identifier survives.
        if let listID, reminder.calendar?.calendarIdentifier != listID {
            guard let calendar = calendar(withIdentifier: listID) else {
                throw StoreError.listMissing
            }
            reminder.calendar = calendar
        }
        Self.apply(draft, to: reminder)
        try eventStore.save(reminder, commit: true)
        return Self.snapshot(reminder)
    }

    func deleteReminder(identifier: String) async throws {
        guard let reminder = eventStore.calendarItem(withIdentifier: identifier) as? EKReminder
        else { return }
        try eventStore.remove(reminder, commit: true)
    }

    // MARK: mapping

    private func calendar(withIdentifier identifier: String) -> EKCalendar? {
        eventStore.calendar(withIdentifier: identifier)
    }

    /// A writable source for a brand-new list: the default reminders
    /// calendar's source first, else a local/CalDAV/Exchange account
    /// that accepts reminders.
    private func preferredSource() -> EKSource? {
        if let source = eventStore.defaultCalendarForNewReminders()?.source {
            return source
        }
        let writable: Set<EKSourceType> = [.local, .calDAV, .exchange]
        return eventStore.sources.first { writable.contains($0.sourceType) }
    }

    private static func apply(_ draft: ReminderDraft, to reminder: EKReminder) {
        reminder.title = draft.title
        reminder.notes = draft.notes
        reminder.priority = draft.priority
        reminder.isCompleted = draft.isCompleted
        if draft.isCompleted {
            if reminder.completionDate == nil { reminder.completionDate = Date() }
        } else {
            reminder.completionDate = nil
        }
        reminder.url = draft.url.flatMap(URL.init(string:))
        if let due = draft.due {
            var components = DateComponents()
            components.year = due.year
            components.month = due.month
            components.day = due.day
            reminder.dueDateComponents = components
        } else {
            reminder.dueDateComponents = nil
        }
    }

    private static func snapshot(_ reminder: EKReminder) -> ReminderSnapshot {
        ReminderSnapshot(
            identifier: reminder.calendarItemIdentifier,
            title: reminder.title ?? "",
            notes: reminder.notes,
            due: dueDate(from: reminder.dueDateComponents),
            priority: reminder.priority,
            isCompleted: reminder.isCompleted,
            url: reminder.url?.absoluteString,
            lastModified: reminder.lastModifiedDate)
    }

    /// Only the day is mapped; a due time in Reminders is normalized to
    /// Arbor's date-only task model.
    private static func dueDate(from components: DateComponents?) -> ReminderDueDate? {
        guard let components,
            let year = components.year, let month = components.month, let day = components.day
        else { return nil }
        return ReminderDueDate(year: year, month: month, day: day)
    }
}
