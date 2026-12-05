import AppKit
import Foundation
import MapCore

/// The per-document Reminders sync lifecycle (F-TSK-4): opt-in state,
/// the debounced triggers (open, task edits, `EKEventStoreChanged`), the
/// permission check and the status the menu, sheet and Settings show.
///
/// The merge itself is `ReminderSyncPlanner` + `ReminderSyncRunner`;
/// this type only wires them to a `MapDocument` and the clock.
@MainActor
final class RemindersSyncCoordinator {
    private weak var document: MapDocument?
    private lazy var backend: ReminderStore = EventKitReminderStore()
    private var scheduledTask: Task<Void, Never>?
    private var isObserving = false

    /// How long a task edit waits before a pass, so a burst of typing or
    /// a checkbox drag syncs once (F-TSK-4: debounced).
    var debounceDelay: Duration = .milliseconds(700)
    /// Deferral while a node is being edited: try again shortly instead
    /// of overwriting the text.
    var deferredRetryDelay: Duration = .milliseconds(1_500)

    /// False while the user is typing in a node; the runner withholds
    /// inbound changes rather than fighting the editor.
    var inboundBlocked: () -> Bool = { false }

    var onStatusChange: ((RemindersSyncStatus) -> Void)?

    private(set) var status: RemindersSyncStatus = .off {
        didSet {
            guard oldValue != status else { return }
            onStatusChange?(status)
        }
    }

    init(document: MapDocument) {
        self.document = document
    }

    // MARK: opt-in state

    /// The document's sidecar copy; assigning persists it as document
    /// metadata (the package's `sync/reminders.json`).
    var state: RemindersSyncState {
        get { document?.remindersSyncState ?? RemindersSyncState() }
        set { document?.remindersSyncState = newValue }
    }

    var isEnabled: Bool { state.enabled }

    /// The document's display name, used for the "New list — …" choice.
    var documentName: String {
        document?.displayName ?? "Arbor Map"
    }

    /// A read-only snapshot for the sheet's Inbox picker.
    var documentModel: MapModel {
        document?.model ?? MapModel.emptyDocument()
    }

    var statusText: String {
        switch status {
        case .off:
            "Not syncing"
        case .permissionNeeded:
            "Reminders access has not been granted"
        case .permissionDenied:
            "Reminders access is denied"
        case .listMissing:
            "The Reminders list no longer exists"
        case .ready(let lastSync):
            lastSync.map { "Ready · last synced \(Self.timeText($0))" } ?? "Ready"
        case .syncing:
            "Syncing…"
        case .synced(let date, let summary):
            "\(summary.text) · \(Self.timeText(date))"
        case .failed(let message):
            message
        }
    }

    // MARK: lifecycle

    /// Called when the document's window opens. An opted-in document
    /// syncs immediately when access is already granted; nothing touches
    /// EventKit otherwise.
    func start() {
        guard isEnabled else {
            status = .off
            return
        }
        installObservation()
        switch backend.authorizationStatus() {
        case .fullAccess:
            schedule(after: .zero)
        case .notDetermined:
            status = .permissionNeeded
        default:
            status = .permissionDenied
        }
    }

    /// The last window closed: stop observing and cancel pending work.
    func stop() {
        scheduledTask?.cancel()
        scheduledTask = nil
        if isObserving {
            backend.onStoreChanged = nil
            isObserving = false
        }
    }

    /// A debounced pass after a task edit (or undo/redo).
    func modelDidChange() {
        guard isEnabled else { return }
        schedule()
    }

    /// "Sync Now" from the menu and the sheet.
    func syncNow() {
        guard isEnabled else { return }
        schedule(after: .zero)
    }

    // MARK: permission + lists

    func authorization() -> ReminderAuthorization {
        backend.authorizationStatus()
    }

    func requestFullAccess() async -> Bool {
        let granted = await backend.requestFullAccess()
        if granted {
            status = .ready(lastSync: state.lastSyncAt)
        } else {
            status = .permissionDenied
        }
        return granted
    }

    func availableLists() async throws -> [ReminderListRef] {
        try await backend.lists()
    }

    // MARK: enable / disable

    /// Starts syncing with an existing list or a freshly created one.
    /// Access is requested here and only here — the explicit opt-in.
    @discardableResult
    func enable(
        listChoice: ReminderListChoice,
        inboxNodeID: String?,
        deleteRemindersWithTasks: Bool,
        listTitle: String
    ) async -> Bool {
        guard let document, !document.store.isReadOnly else {
            status = .failed("This document is read-only, so it cannot sync.")
            return false
        }
        switch backend.authorizationStatus() {
        case .fullAccess:
            break
        case .notDetermined:
            guard await backend.requestFullAccess() else {
                status = .permissionDenied
                return false
            }
        default:
            status = .permissionDenied
            return false
        }

        let list: ReminderListRef
        do {
            switch listChoice {
            case .existing(let existing):
                list = existing
            case .new:
                list = try await backend.createList(named: listTitle)
            }
        } catch {
            status = .failed(error.localizedDescription)
            return false
        }

        var next = state
        next.enabled = true
        next.listIdentifier = list.identifier
        next.listTitle = list.title
        next.inboxNodeID = inboxNodeID
        next.deleteRemindersWithTasks = deleteRemindersWithTasks
        state = next
        installObservation()
        status = .ready(lastSync: next.lastSyncAt)
        await runPass()
        return true
    }

    /// Turns this document's sync off. The mapping and tombstones stay,
    /// so turning it back on never resurrects deleted items and never
    /// duplicates the reminders already in the list.
    func disable() {
        guard var next = document?.remindersSyncState else { return }
        next.enabled = false
        state = next
        stop()
        status = .off
    }

    // MARK: the pass

    private func schedule(after delay: Duration? = nil) {
        guard isEnabled else { return }
        scheduledTask?.cancel()
        let wait = delay ?? debounceDelay
        scheduledTask = Task { [weak self] in
            if wait > .zero {
                try? await Task.sleep(for: wait)
            }
            guard !Task.isCancelled else { return }
            await self?.runPass()
        }
    }

    private func runPass() async {
        guard let document, isEnabled else { return }
        guard !document.store.isReadOnly else {
            status = .failed("This document is read-only, so it cannot sync.")
            return
        }
        switch backend.authorizationStatus() {
        case .fullAccess:
            break
        case .notDetermined:
            status = .permissionNeeded
            return
        default:
            status = .permissionDenied
            return
        }
        guard let listID = state.listIdentifier else {
            status = .listMissing
            return
        }

        status = .syncing
        do {
            let lists = try await backend.lists()
            guard lists.contains(where: { $0.identifier == listID }) else {
                status = .listMissing
                return
            }
            let reminders = try await backend.reminders(inList: listID)
            let runner = ReminderSyncRunner(
                store: document.store,
                reminderStore: backend,
                docID: document.model.docID,
                canApplyInbound: { [weak self] in !(self?.inboundBlocked() ?? false) })
            let result = await runner.run(state: state, listID: listID, reminders: reminders)
            if result.deferred {
                status = .ready(lastSync: state.lastSyncAt)
                schedule(after: deferredRetryDelay)
                return
            }
            state = result.state
            if let failure = result.failure {
                status = .failed(failure)
            } else {
                status = .synced(at: state.lastSyncAt ?? Date(), summary: result.summary)
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    // MARK: observation

    private func installObservation() {
        guard !isObserving else { return }
        isObserving = true
        backend.onStoreChanged = { [weak self] in
            // EventKit changed outside Arbor (another app, iCloud):
            // debounce exactly like a local edit.
            self?.schedule()
        }
    }
}

// MARK: the sheet + Inbox setup (kept in an extension so the
// coordinator's main body stays within the lint budget)

@MainActor
extension RemindersSyncCoordinator {
    /// Creates the configured Inbox node as ONE undoable command (the
    /// sheet's default choice). A level-1 child of the first root, or a
    /// root when the map has none.
    @discardableResult
    func createInboxNode(named title: String = "Inbox") throws -> String {
        guard let document else {
            throw ArborError.commandFailure("no document")
        }
        let model = document.model
        let node = Node(id: UUID().uuidString, title: NodeTitle(text: title))
        let command: MapCommand
        if let root = model.roots.first, model.nodes[root] != nil {
            command = .addChild(parent: root, index: nil, node: node)
        } else {
            command = .addRoot(index: nil, node: node)
        }
        try document.store.perform(command)
        return node.id
    }

    func presentSheet(over window: NSWindow) {
        let controller = RemindersSyncSheetController(coordinator: self)
        controller.present(over: window)
    }

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// What the sheet selected as the document's list.
enum ReminderListChoice: Equatable, Sendable {
    case existing(ReminderListRef)
    case new
}
