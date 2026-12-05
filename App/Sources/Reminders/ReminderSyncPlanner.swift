import Foundation
import MapCore

/// The Reminders writes one pass needs (EventKit side effects).
enum ReminderWrite: Equatable, Sendable {
    case create(nodeID: String, draft: ReminderDraft)
    case update(reminderID: String, nodeID: String, draft: ReminderDraft)
    case delete(reminderID: String)
}

/// An inbound change the map should absorb. `expected*` is the node's
/// state at plan time; the runner refuses to apply the change when the
/// user edited the node while the pass was fetching, so an in-progress
/// edit is never overwritten.
struct ReminderInboundChange: Equatable, Sendable {
    enum Content: Equatable, Sendable {
        case merge(ReminderSnapshot)
        /// The reminder was deleted in Reminders: drop the link, keep
        /// the task's own fields (F-TSK-4's deletion rule).
        case unlink
    }

    var nodeID: String
    var expectedTask: NodeTask?
    var expectedTitle: NodeTitle
    var expectedNote: String?
    var content: Content
    /// The reminder's identifier (for the sync record).
    var reminderID: String
}

/// A reminder created in the list that becomes a new node under the
/// document's Inbox node. The node already carries the link: the
/// reminder's identifier is known.
struct ReminderNewNode: Equatable, Sendable {
    var node: Node
    var parentID: String?
    var reminderID: String
}

/// A link assignment whose reminder identifier is only known after a
/// create (or is known for an adopted reminder).
struct PendingReminderLink: Equatable, Sendable {
    var nodeID: String
    var task: NodeTask
    var reminderID: String?
}

/// One sync pass's decisions. The planner is pure: it reads the model,
/// the sidecar and the reminder snapshots and never touches EventKit,
/// the store or the undo manager.
struct ReminderSyncPlan: Equatable, Sendable {
    var inbound: [ReminderInboundChange]
    var newNodes: [ReminderNewNode]
    var writes: [ReminderWrite]
    var links: [PendingReminderLink]
    var state: RemindersSyncState
    var summary: ReminderSyncSummary

    var hasMapChanges: Bool {
        !inbound.isEmpty || !newNodes.isEmpty || !links.isEmpty
    }
}

/// The pure merge engine for F-TSK-4. Rules, in one place:
///
/// - **Mapping.** Title, note, due date, priority, completion and the
///   deep-link URL map both ways. `repeat` is Arbor-local.
/// - **Conflict.** When both sides changed since the last pass, the
///   later timestamp wins (`node.modified` vs `reminder.lastModified`).
///   An exact tie goes to the map. When only one side changed, that side
///   wins; equal content is a no-op.
/// - **Deletions.** A task deleted locally removes its link (and its
///   node's record) and, by default, leaves the reminder in place with a
///   tombstone so it is not re-imported. Opting into
///   `deleteRemindersWithTasks` deletes it instead. A reminder deleted
///   in Reminders removes the link and keeps the task and its fields;
///   the link stays detached so the next pass does not recreate it.
/// - **New items.** An unlinked task gets a reminder; an unclaimed
///   reminder becomes a child of the Inbox node. A reminder whose deep
///   link names a still-unlinked task in this document re-attaches to
///   that node instead.
enum ReminderSyncPlanner {
    /// The single undo step's menu name (F-TSK-4).
    static let undoActionName = "Sync with Reminders"
    /// Deleted-node tombstones keep a reminder from being re-imported for
    /// this long; after that the reminder is fair game again.
    static let tombstoneLifetime: TimeInterval = 60 * 24 * 60 * 60

    static func plan(
        model: MapModel,
        docID: String,
        state: RemindersSyncState,
        reminders: [ReminderSnapshot],
        now: Date = Date()
    ) -> ReminderSyncPlan {
        var pass = ReminderSyncPass(
            model: model, docID: docID, state: state, reminders: reminders, now: now)
        return pass.run()
    }

    /// New reminders land under the configured Inbox node, else the
    /// map's first root (a root-level node when the map is empty).
    static func inboxParentID(model: MapModel, state: RemindersSyncState) -> String? {
        if let inbox = state.inboxNodeID, model.nodes[inbox] != nil { return inbox }
        return model.roots.first
    }
}

/// One pass's mutable accumulator. Each step is small enough to read
/// (and to keep SwiftLint's complexity budget); `run` is just the
/// sequence.
private struct ReminderSyncPass {
    let model: MapModel
    let docID: String
    let reminders: [ReminderSnapshot]
    let now: Date
    let byID: [String: ReminderSnapshot]

    var state: RemindersSyncState
    var summary = ReminderSyncSummary()
    var inbound: [ReminderInboundChange] = []
    var newNodes: [ReminderNewNode] = []
    var writes: [ReminderWrite] = []
    var links: [PendingReminderLink] = []
    /// Reminders deleted by this pass (the opt-in mirror); they must
    /// not also be imported as new nodes before the deletion runs.
    var deleting: Set<String> = []

    init(
        model: MapModel, docID: String, state: RemindersSyncState,
        reminders: [ReminderSnapshot], now: Date
    ) {
        self.model = model
        self.docID = docID
        self.state = state
        self.reminders = reminders
        self.now = now
        byID = Dictionary(
            reminders.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var nodes: [String: Node] { model.nodes }

    mutating func run() -> ReminderSyncPlan {
        guard state.enabled else { return plan() }
        state.version = RemindersSyncState.currentVersion
        reconcileRecords()
        mergeLinkedTasks()
        createMissingReminders()
        pruneTombstones()
        return plan()
    }

    private func plan() -> ReminderSyncPlan {
        ReminderSyncPlan(
            inbound: inbound, newNodes: newNodes, writes: writes, links: links,
            state: state, summary: summary)
    }

    // MARK: step 1 — records for vanished / unlinked pairs

    private mutating func reconcileRecords() {
        for nodeID in state.nodes.keys.sorted() {
            guard let record = state.nodes[nodeID] else { continue }
            guard let node = nodes[nodeID] else {
                forgetDeletedNode(nodeID, record: record)
                continue
            }
            guard let task = node.task else {
                // The user turned the task off: keep the reminder,
                // forget the link, and suppress re-import.
                state.nodes[nodeID]?.detached = true
                continue
            }
            if task.reminderID == record.reminderID {
                state.nodes[nodeID]?.detached = false
            } else if task.reminderID == nil {
                // Untied locally. Keep the reminder; never re-import.
                state.nodes[nodeID]?.detached = true
            } else {
                // The node points at a different reminder now.
                state.nodes[nodeID] = nil
                state.tombstones[record.reminderID] = now
            }
        }
    }

    private mutating func forgetDeletedNode(_ nodeID: String, record: ReminderNodeRecord) {
        state.nodes[nodeID] = nil
        if state.deleteRemindersWithTasks, byID[record.reminderID] != nil {
            writes.append(.delete(reminderID: record.reminderID))
            deleting.insert(record.reminderID)
            summary.deletedReminders += 1
        } else {
            state.tombstones[record.reminderID] = now
        }
    }

    // MARK: step 2 — linked pairs merge

    private mutating func mergeLinkedTasks() {
        for nodeID in nodes.keys.sorted() {
            guard let node = nodes[nodeID], let task = node.task,
                let reminderID = task.reminderID
            else { continue }
            guard let reminder = byID[reminderID] else {
                unlinkDeletedReminder(node: node, task: task, reminderID: reminderID)
                continue
            }
            queueMerge(
                node: node, task: task, reminder: reminder,
                record: state.nodes[nodeID])
        }
    }

    private mutating func unlinkDeletedReminder(
        node: Node, task: NodeTask, reminderID: String
    ) {
        // Deleted in Reminders. Unlink and keep the task's own
        // values; the detached record suppresses recreation.
        inbound.append(
            ReminderInboundChange(
                nodeID: node.id, expectedTask: task, expectedTitle: node.title,
                expectedNote: node.note, content: .unlink, reminderID: reminderID))
        summary.unlinked += 1
        state.nodes[node.id] = ReminderNodeRecord(
            reminderID: reminderID, lastSyncedAt: now, lastReminderModified: nil,
            detached: true)
    }

    private mutating func queueMerge(
        node: Node, task: NodeTask, reminder: ReminderSnapshot,
        record: ReminderNodeRecord?
    ) {
        let local = ReminderMapping.draft(for: node, docID: docID)
        let remote = ReminderMapping.draft(for: reminder)
        if local == remote {
            refreshRecord(for: node.id, reminder: reminder, record: record)
            return
        }
        if remoteWins(node: node, reminder: reminder, record: record) {
            inbound.append(
                ReminderInboundChange(
                    nodeID: node.id, expectedTask: task, expectedTitle: node.title,
                    expectedNote: node.note, content: .merge(reminder),
                    reminderID: reminder.identifier))
            summary.appliedInbound += 1
        } else {
            writes.append(
                .update(reminderID: reminder.identifier, nodeID: node.id, draft: local))
            summary.updatedReminders += 1
        }
    }

    private mutating func refreshRecord(
        for nodeID: String, reminder: ReminderSnapshot, record: ReminderNodeRecord?
    ) {
        if var record {
            record.lastReminderModified = reminder.lastModified
            record.detached = false
            state.nodes[nodeID] = record
        } else {
            state.nodes[nodeID] = ReminderNodeRecord(
                reminderID: reminder.identifier, lastSyncedAt: now,
                lastReminderModified: reminder.lastModified, detached: false)
        }
    }

    private func remoteWins(
        node: Node, reminder: ReminderSnapshot, record: ReminderNodeRecord?
    ) -> Bool {
        guard let record else { return true }
        let localChanged = node.modified > record.lastSyncedAt
        let remoteChanged =
            (reminder.lastModified ?? .distantPast)
            > (record.lastReminderModified ?? record.lastSyncedAt)
        if localChanged && remoteChanged {
            return (reminder.lastModified ?? .distantPast) > node.modified
        }
        return remoteChanged
    }

    // MARK: steps 3–6 — adoption, creation, import

    private mutating func createMissingReminders() {
        let adoptions = adoptionCandidates()
        let adoptedNodeIDs = Set(adoptions.map(\.nodeID))
        for nodeID in nodes.keys.sorted() {
            guard let node = nodes[nodeID], let task = node.task, task.reminderID == nil
            else { continue }
            guard state.nodes[nodeID] == nil, !adoptedNodeIDs.contains(nodeID) else { continue }
            writes.append(
                .create(nodeID: nodeID, draft: ReminderMapping.draft(for: node, docID: docID)))
            links.append(PendingReminderLink(nodeID: nodeID, task: task, reminderID: nil))
            summary.createdReminders += 1
        }
        adopt(adoptions)
        importUnclaimedReminders(adoptions: adoptions)
    }

    /// A reminder whose deep link names a node with no link (the
    /// sidecar was lost, or this is the first pass). The link is
    /// authoritative, so that node must not also create a reminder.
    private func adoptionCandidates() -> [(nodeID: String, reminder: ReminderSnapshot)] {
        let claimed = Set(state.nodes.values.map(\.reminderID))
        var adoptions: [(nodeID: String, reminder: ReminderSnapshot)] = []
        for reminder in reminders.sorted(by: { $0.identifier < $1.identifier }) {
            guard !claimed.contains(reminder.identifier),
                !deleting.contains(reminder.identifier),
                state.tombstones[reminder.identifier] == nil,
                let target = ReminderMapping.linkTarget(of: reminder.url),
                target.docID == docID || target.docID == nil,
                let nodeID = target.nodeID,
                let node = nodes[nodeID],
                let task = node.task,
                task.reminderID == nil,
                state.nodes[nodeID] == nil
            else { continue }
            adoptions.append((nodeID, reminder))
        }
        return adoptions
    }

    private mutating func adopt(_ adoptions: [(nodeID: String, reminder: ReminderSnapshot)]) {
        for adoption in adoptions {
            guard let node = nodes[adoption.nodeID], let task = node.task else { continue }
            links.append(
                PendingReminderLink(
                    nodeID: adoption.nodeID, task: task,
                    reminderID: adoption.reminder.identifier))
            summary.linked += 1
            queueMerge(
                node: node, task: task, reminder: adoption.reminder, record: nil)
        }
    }

    private mutating func importUnclaimedReminders(
        adoptions: [(nodeID: String, reminder: ReminderSnapshot)]
    ) {
        let claimed = Set(state.nodes.values.map(\.reminderID))
        let adoptedReminderIDs = Set(adoptions.map(\.reminder.identifier))
        let parentID = ReminderSyncPlanner.inboxParentID(model: model, state: state)
        for reminder in reminders.sorted(by: { $0.identifier < $1.identifier }) {
            guard !claimed.contains(reminder.identifier),
                !adoptedReminderIDs.contains(reminder.identifier),
                !deleting.contains(reminder.identifier),
                state.tombstones[reminder.identifier] == nil
            else { continue }
            addReminderNode(reminder, parentID: parentID)
        }
    }

    private mutating func addReminderNode(_ reminder: ReminderSnapshot, parentID: String?) {
        let task = ReminderMapping.task(
            from: reminder, existing: nil, reminderID: reminder.identifier)
        let node = Node(
            id: UUID().uuidString,
            parent: parentID,
            title: NodeTitle(text: reminder.title.isEmpty ? "Untitled Reminder" : reminder.title),
            note: ReminderMapping.normalizedNote(reminder.notes),
            task: task,
            created: now,
            modified: now,
            modifiedBy: .sync)
        newNodes.append(
            ReminderNewNode(node: node, parentID: parentID, reminderID: reminder.identifier))
        state.nodes[node.id] = ReminderNodeRecord(
            reminderID: reminder.identifier, lastSyncedAt: now,
            lastReminderModified: reminder.lastModified, detached: false)
        summary.createdNodes += 1
        let expected = ReminderMapping.deepLink(docID: docID, nodeID: node.id)
        if reminder.url != expected {
            writes.append(
                .update(
                    reminderID: reminder.identifier, nodeID: node.id,
                    draft: ReminderMapping.draft(for: node, docID: docID)))
            summary.updatedReminders += 1
        }
    }

    // MARK: step 7 — housekeeping

    private mutating func pruneTombstones() {
        let cutoff = now.addingTimeInterval(-ReminderSyncPlanner.tombstoneLifetime)
        for (reminderID, date) in state.tombstones where date < cutoff {
            state.tombstones[reminderID] = nil
        }
    }
}
