import AppKit
import Foundation
import MapCore

/// The per-document Reminders sync lifecycle (F-TSK-4): opt-in state,
/// the debounced triggers (open, task edits, `EKEventStoreChanged`), the
/// permission check and the status the menu, sheet and Settings show.
///
/// The merge itself is `ReminderSyncPlanner` + `ReminderSyncRunner`;
/// this type only wires them to a `MapDocument` and the clock. Passes are
/// serialized (one in flight, one queued follow-up), the list lookup is
/// cached, and EventKit's own change notification is ignored for a short
/// window after our commit — all ADR-0048.
@MainActor
final class RemindersSyncCoordinator {
    private weak var document: MapDocument?
    /// The EventKit seam. Injected by the tests; a document that never
    /// opts in never constructs the real one.
    private let injectedBackend: ReminderStore?
    private lazy var defaultBackend: ReminderStore = EventKitReminderStore()
    private var backend: ReminderStore { injectedBackend ?? defaultBackend }
    private var scheduledTask: Task<Void, Never>?
    private var isObserving = false
    /// One pass at a time: a trigger that arrives while a pass is
    /// running queues exactly one follow-up instead of racing it.
    private var isRunningPass = false
    private var pendingFollowUp = false
    /// The next pass follows a Reminders-list change and must move the
    /// existing links into the new list instead of unlinking them.
    private var pendingRelink = false
    /// Nodes removed by an explicit delete command since the last pass:
    /// the only deletions that mirror into Reminders.
    private var pendingUserDeletes: Set<String> = []
    /// When our own EventKit commit happened, so its
    /// `EKEventStoreChanged` echo is ignored.
    var lastOwnWriteAt: Date?

    /// How long a task edit waits before a pass, so a burst of typing or
    /// a checkbox drag syncs once (F-TSK-4: debounced).
    var debounceDelay: Duration = .milliseconds(700)
    /// Deferral while a node is being edited: try again shortly instead
    /// of overwriting the text.
    var deferredRetryDelay: Duration = .milliseconds(1_500)
    /// `EKEventStoreChanged` arriving this soon after our own commit is
    /// our echo, not another app's edit (ADR-0048).
    var selfChangeWindow: TimeInterval = 2
    /// How long a `lists()` lookup is reused (the list picker is not a
    /// per-pass EventKit read on the main actor).
    var listCacheLifetime: TimeInterval = 60

    private var cachedLists: (lists: [ReminderListRef], at: Date)?
    /// Injectable clock for the cache window and the self-change guard.
    var now: () -> Date = Date.init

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

    init(document: MapDocument, backend: ReminderStore? = nil) {
        self.document = document
        self.injectedBackend = backend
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
        case .suspended(let message):
            message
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
        pruneTombstones()
        guard !isSuspendedForCopy else {
            status = .suspended(RemindersSyncStatus.copySuspensionText)
            return
        }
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
        pendingFollowUp = false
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

    /// Records the node ids an explicit delete command removed. Only
    /// these deletions mirror into Reminders (`deleteRemindersWithTasks`);
    /// undo, revert, an import undo and a reload never do (ADR-0048).
    func recordUserDelete(_ command: MapCommand) {
        let ids = Self.deletedNodeIDs(in: command)
        guard !ids.isEmpty else { return }
        pendingUserDeletes.formUnion(ids)
    }

    /// The node ids a delete command removes, groups included. Pure, so
    /// the rule is testable without a document.
    static func deletedNodeIDs(in command: MapCommand) -> [String] {
        switch command {
        case .deleteSubtrees(let ids):
            ids
        case .deleteNodePromotingChildren(let id):
            [id]
        case .group(_, let commands):
            commands.flatMap(deletedNodeIDs(in:))
        default:
            []
        }
    }

    // MARK: permission + lists

    func authorization() -> ReminderAuthorization {
        backend.authorizationStatus()
    }

    func requestFullAccess() async -> Bool {
        let granted = await backend.requestFullAccess()
        invalidateListCache()
        if granted {
            status = .ready(lastSync: state.lastSyncAt)
        } else {
            status = .permissionDenied
        }
        return granted
    }

    func availableLists() async throws -> [ReminderListRef] {
        try await lists(refresh: false)
    }

    /// The list lookup, reused for `listCacheLifetime` so a sync pass does
    /// not read every calendar on the main actor (ADR-0048).
    private func lists(refresh: Bool) async throws -> [ReminderListRef] {
        if !refresh, let cachedLists,
            now().timeIntervalSince(cachedLists.at) < listCacheLifetime
        {
            return cachedLists.lists
        }
        let lists = try await backend.lists()
        cachedLists = (lists, now())
        return lists
    }

    private func invalidateListCache() {
        cachedLists = nil
    }

    // MARK: enable / disable

    /// Starts syncing with an existing list or a freshly created one.
    /// Access is requested here and only here — the explicit opt-in.
    /// Switching lists keeps the links: the first pass moves each one
    /// into the new list. The Inbox node is created only after every
    /// earlier step succeeded, so a failure creates nothing.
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
        guard !isSuspendedForCopy else {
            status = .suspended(RemindersSyncStatus.copySuspensionText)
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
            invalidateListCache()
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
                invalidateListCache()
            }
        } catch {
            status = .failed(error.localizedDescription)
            return false
        }

        var next = state
        let listChanged =
            next.enabled && next.listIdentifier != nil
            && next.listIdentifier != list.identifier
        next.enabled = true
        next.listIdentifier = list.identifier
        next.listTitle = list.title
        next.deleteRemindersWithTasks = deleteRemindersWithTasks
        if let inboxNodeID {
            next.inboxNodeID = inboxNodeID
        } else if next.inboxNodeID == nil {
            do {
                next.inboxNodeID = try createInboxNode()
            } catch {
                status = .failed("Could not create the Inbox node: \(error.localizedDescription)")
                return false
            }
        }
        state = next
        pendingRelink = listChanged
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
        // Deletions recorded while sync was on belong to that era; a
        // later opt-in must not mirror them into Reminders.
        pendingUserDeletes.removeAll()
        pendingRelink = false
        pendingFollowUp = false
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
        guard !isSuspendedForCopy else {
            // The document is a copy of another open map: no pass may
            // touch this map's or the original's reminders.
            status = .suspended(RemindersSyncStatus.copySuspensionText)
            return
        }
        guard !document.store.isReadOnly else {
            status = .failed("This document is read-only, so it cannot sync.")
            return
        }
        // Serialize BEFORE the first await: `readyListID` suspends, and a
        // second entry (enable, Sync Now, a task edit, EventKit's own
        // notification) that slipped in past the flag would fetch, create
        // and write the same reminder twice.
        guard !isRunningPass else {
            // A running pass must finish (it writes the model and the
            // sidecar) before another one starts. One queued follow-up
            // covers any number of triggers.
            pendingFollowUp = true
            return
        }
        isRunningPass = true
        defer {
            isRunningPass = false
            if pendingFollowUp, isEnabled, !isSuspendedForCopy {
                pendingFollowUp = false
                schedule(after: .zero)
            }
        }
        guard let listID = await readyListID() else { return }

        status = .syncing
        do {
            let reminders = try await backend.reminders(inList: listID)
            let result = await applyPass(document: document, listID: listID, reminders: reminders)
            if result.deferred {
                status = .ready(lastSync: state.lastSyncAt)
                schedule(after: deferredRetryDelay)
                return
            }
            recordPassResult(result)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// The authorization check and the chosen list, with the status row
    /// set when the pass cannot run. The cached lookup answers the common
    /// case; a miss refreshes once so a deleted list is noticed.
    private func readyListID() async -> String? {
        switch backend.authorizationStatus() {
        case .fullAccess:
            break
        case .notDetermined:
            status = .permissionNeeded
            return nil
        default:
            status = .permissionDenied
            return nil
        }
        guard let listID = state.listIdentifier else {
            status = .listMissing
            return nil
        }
        do {
            var knownLists = try await lists(refresh: false)
            if !knownLists.contains(where: { $0.identifier == listID }) {
                knownLists = try await lists(refresh: true)
            }
            guard knownLists.contains(where: { $0.identifier == listID }) else {
                status = .listMissing
                return nil
            }
            return listID
        } catch {
            status = .failed(error.localizedDescription)
            return nil
        }
    }

    private func applyPass(
        document: MapDocument, listID: String, reminders: [ReminderSnapshot]
    ) async -> ReminderSyncPassResult {
        let deleted = pendingUserDeletes
        var runner = ReminderSyncRunner(
            store: document.store,
            reminderStore: backend,
            docID: document.model.docID,
            canApplyInbound: { [weak self] in !(self?.inboundBlocked() ?? false) })
        runner.relinkMissingReminders = pendingRelink
        runner.userDeletedNodeIDs = deleted
        let result = await runner.run(state: state, listID: listID, reminders: reminders)
        if !result.deferred {
            pendingRelink = false
            pendingUserDeletes.subtract(deleted)
        }
        return result
    }

    private func recordPassResult(_ result: ReminderSyncPassResult) {
        if result.storeWrites > 0 {
            // Our own commit will echo `EKEventStoreChanged`.
            lastOwnWriteAt = now()
        }
        if result.changed {
            state = result.state
        }
        if let failure = result.failure {
            status = .failed(failure)
        } else {
            status = .synced(at: state.lastSyncAt ?? Date(), summary: result.summary)
        }
    }

    // MARK: observation

    private func installObservation() {
        guard !isObserving else { return }
        isObserving = true
        backend.onStoreChanged = { [weak self] in
            // EventKit changed outside Arbor (another app, iCloud):
            // debounce exactly like a local edit. Our own writes echo
            // here too.
            guard let self else { return }
            if let written = self.lastOwnWriteAt {
                let elapsed = self.now().timeIntervalSince(written)
                if elapsed < self.selfChangeWindow {
                    // This may be our echo — or a real edit that landed
                    // inside the window. Never drop it: run one pass when
                    // the window ends. An echo-only pass finds nothing to
                    // do and writes nothing, so it cannot re-arm itself.
                    let remaining = max(0.05, self.selfChangeWindow - elapsed)
                    self.schedule(after: .milliseconds(Int(remaining * 1_000)))
                    return
                }
            }
            self.schedule()
        }
    }
}

// MARK: the sheet + Inbox setup (kept in an extension so the
// coordinator's main body stays within the lint budget)

@MainActor
extension RemindersSyncCoordinator {
    /// True when this package is a copy of another open map (same docID):
    /// its Reminders sync is paused until the user makes it independent
    /// (ADR-0048). Nothing is rewritten on open.
    var isSuspendedForCopy: Bool { document?.isRemindersCopySuspended == true }

    /// Manual Sync Now and its menu validation are off while suspended.
    var canSyncNow: Bool { isEnabled && !isSuspendedForCopy }

    /// Other open maps that already sync to `listID`, by display name.
    /// Best effort: an open document's sidecar is the only up-to-date
    /// source (a closed map's list id would require reading every
    /// package); two documents writing one list can overwrite each
    /// other's reminders, so the sheet warns.
    func otherSyncingDocuments(usingList listID: String) -> [String] {
        NSDocumentController.shared.documents
            .compactMap { $0 as? MapDocument }
            .filter { other in
                guard other !== document, let state = other.remindersSyncState,
                    state.enabled, let otherList = state.listIdentifier
                else { return false }
                return otherList.caseInsensitiveCompare(listID) == .orderedSame
            }
            .map { $0.displayName ?? "Untitled" }
    }

    /// Drops tombstones older than the lifetime, persisting the pruned
    /// sidecar. Runs on every open — an idle (or turned-off) document
    /// must not carry expired tombstones forever (ADR-0048).
    func pruneTombstones() {
        guard var next = document?.remindersSyncState, !next.tombstones.isEmpty else { return }
        let cutoff = now().addingTimeInterval(-ReminderSyncPlanner.tombstoneLifetime)
        let pruned = next.tombstones.filter { $0.value >= cutoff }
        guard pruned.count != next.tombstones.count else { return }
        next.tombstones = pruned
        state = next
    }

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

    /// The copy was made independent (or the collision went away): run
    /// the normal lifecycle again with the now-separate identity and a
    /// detached sidecar (sync stays off until the user opts in again).
    func resumeAfterCopyResolved() {
        status = .off
        start()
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
