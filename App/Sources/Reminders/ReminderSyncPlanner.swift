import Foundation
import MapCore

/// The Reminders writes one pass needs (EventKit side effects).
enum ReminderWrite: Equatable, Sendable {
    case create(nodeID: String, draft: ReminderDraft)
    case update(reminderID: String, nodeID: String, draft: ReminderDraft)
    /// The list changed: move the linked reminder into the new list
    /// (EventKit can change a reminder's calendar). The runner falls back
    /// to create + delete only when the move fails.
    case move(reminderID: String, nodeID: String, draft: ReminderDraft)
    case delete(reminderID: String)
}

/// What a pass should do beyond the plain merge (ADR-0048).
struct ReminderSyncOptions: Equatable, Sendable {
    /// The pass follows a change of Reminders list: a link whose reminder
    /// is not in the new list is moved (recreated there, or re-attached to
    /// a reminder that already carries its deep link) instead of being
    /// unlinked, so switching lists never strands or duplicates a task.
    var relinkMissingReminders = false
    /// Node ids removed by an explicit delete command since the last pass.
    /// Only these mirror into Reminders (the `deleteRemindersWithTasks`
    /// opt-in); undo, revert, an import and a reload never do.
    var userDeletedNodeIDs: Set<String> = []
}

/// An inbound change the map should absorb. `expected*` is the node's
/// state at plan time; the runner refuses to apply the change when the
/// user edited the node while the pass was fetching, so an in-progress
/// edit is never overwritten.
struct ReminderInboundChange: Equatable, Sendable {
    enum Content: Equatable, Sendable {
        case merge(ReminderSnapshot)
        /// The link must go (deleted reminder, a duplicate claim, or a
        /// reminder that belongs to another document): keep the task's
        /// own fields (F-TSK-4's deletion rule).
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
/// create (or is known for an adopted or moved reminder).
struct PendingReminderLink: Equatable, Sendable {
    var nodeID: String
    var task: NodeTask
    var reminderID: String?
    /// The node already points at another reminder (a list change moved
    /// it): the link must be rewritten, not merely assigned.
    var replaceExisting = false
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

    /// True when the pass asked EventKit for anything. A pass with no
    /// writes and no map changes must leave the document untouched.
    var hasChanges: Bool { hasMapChanges || !writes.isEmpty }
}

/// The pure merge engine for F-TSK-4. Rules, in one place:
///
/// - **Mapping.** Title, note, due date, priority, completion and the
///   deep-link URL map both ways. `repeat` is Arbor-local.
/// - **Conflict.** When both sides changed since the last pass, the
///   later timestamp wins (`node.modified` vs `reminder.lastModified`).
///   An exact tie goes to the map. When only one side changed, that side
///   wins; equal content is a no-op.
/// - **Ownership.** A reminder is one node's. Two nodes claiming one
///   reminder id are deduped — the record owner (else the oldest node)
///   keeps it and the others are unlinked — and a reminder whose deep
///   link names another document or another node is never merged or
///   driven, so two copies of a map cannot fight over it.
/// - **Deletions.** A task deleted by an explicit user command removes
///   its link (and its node's record) and, by default, leaves the
///   reminder in place with a tombstone so it is not re-imported. Opting
///   into `deleteRemindersWithTasks` deletes it instead. Undo, revert and
///   document reload never delete a reminder. A reminder deleted in
///   Reminders removes the link and keeps the task and its fields; the
///   link stays detached so the next pass does not recreate it.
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
        options: ReminderSyncOptions = ReminderSyncOptions(),
        now: Date = Date()
    ) -> ReminderSyncPlan {
        var pass = ReminderSyncPass(
            model: model, docID: docID, state: state, reminders: reminders,
            options: options, now: now)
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
    let options: ReminderSyncOptions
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
    /// Reminders this pass re-attached (list change): never adopt or
    /// import one of them twice.
    var relinked: Set<String> = []

    init(
        model: MapModel, docID: String, state: RemindersSyncState,
        reminders: [ReminderSnapshot], options: ReminderSyncOptions, now: Date
    ) {
        self.model = model
        self.docID = docID
        self.state = state
        self.reminders = reminders
        self.options = options
        self.now = now
        byID = Dictionary(
            reminders.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var nodes: [String: Node] { model.nodes }

    mutating func run() -> ReminderSyncPlan {
        // Expired tombstones are dropped even while sync is off, so a
        // document that was synced once does not carry them forever.
        pruneTombstones()
        guard state.enabled else { return plan() }
        state.version = RemindersSyncState.currentVersion
        reconcileRecords()
        mergeLinkedTasks()
        createMissingReminders()
        return plan()
    }

    private func plan() -> ReminderSyncPlan {
        ReminderSyncPlan(
            inbound: inbound, newNodes: newNodes, writes: writes, links: links,
            state: state, summary: summary)
    }

    // MARK: step 2 — linked pairs merge

    /// One node's claim on one reminder.
    private struct LinkedCandidate {
        var node: Node
        var task: NodeTask
        var reminderID: String
    }

    /// Every linked node, the reminder's owner first: the node with a
    /// record, else the oldest (then lowest id) — so a duplicated node
    /// that copied a link never outranks the original.
    private func linkedCandidates() -> [LinkedCandidate] {
        nodes.values.compactMap { node -> LinkedCandidate? in
            guard let task = node.task, let reminderID = task.reminderID else { return nil }
            return LinkedCandidate(node: node, task: task, reminderID: reminderID)
        }.sorted { lhs, rhs in
            let lhsOwned = state.nodes[lhs.node.id] != nil
            let rhsOwned = state.nodes[rhs.node.id] != nil
            if lhsOwned != rhsOwned { return lhsOwned }
            if lhs.node.created != rhs.node.created { return lhs.node.created < rhs.node.created }
            return lhs.node.id < rhs.node.id
        }
    }

    private mutating func mergeLinkedTasks() {
        var keepers: Set<String> = []
        for candidate in linkedCandidates() {
            guard keepers.insert(candidate.reminderID).inserted else {
                duplicateLink(candidate)
                continue
            }
            guard let reminder = byID[candidate.reminderID] else {
                unlinkDeletedReminder(
                    node: candidate.node, task: candidate.task,
                    reminderID: candidate.reminderID)
                continue
            }
            guard owns(reminder, nodeID: candidate.node.id) else {
                unlinkForeignReminder(
                    node: candidate.node, task: candidate.task,
                    reminderID: candidate.reminderID)
                continue
            }
            queueMerge(
                node: candidate.node, task: candidate.task, reminder: reminder,
                record: state.nodes[candidate.node.id])
        }
    }

    /// A reminder belongs to this document when its deep link names this
    /// document (or none) and this node (or none). A link naming another
    /// document or node came from a copied package or a paste.
    private func owns(_ reminder: ReminderSnapshot, nodeID: String) -> Bool {
        guard let target = ReminderMapping.linkTarget(of: reminder.url) else { return true }
        if let doc = target.docID, !ReminderMapping.sameDocument(doc, docID) { return false }
        if let node = target.nodeID, node.caseInsensitiveCompare(nodeID) != .orderedSame {
            return false
        }
        return true
    }

    /// A second node claims a reminder this pass already gave its owner:
    /// unlink the copy so the two cannot rewrite each other. It keeps its
    /// own fields and earns its own reminder on the next pass.
    private mutating func duplicateLink(_ candidate: LinkedCandidate) {
        inbound.append(
            ReminderInboundChange(
                nodeID: candidate.node.id, expectedTask: candidate.task,
                expectedTitle: candidate.node.title, expectedNote: candidate.node.note,
                content: .unlink, reminderID: candidate.reminderID))
        // No detached record: the duplicate is a task of its own.
        state.nodes[candidate.node.id] = nil
        summary.unlinked += 1
    }

    private mutating func unlinkDeletedReminder(
        node: Node, task: NodeTask, reminderID: String
    ) {
        if options.relinkMissingReminders {
            relink(node: node, task: task)
            return
        }
        // Deleted in Reminders. Unlink and keep the task's own
        // values; the detached record suppresses recreation.
        inbound.append(
            ReminderInboundChange(
                nodeID: node.id, expectedTask: task, expectedTitle: node.title,
                expectedNote: node.note, content: .unlink, reminderID: reminderID))
        summary.unlinked += 1
        state.nodes[node.id] = ReminderNodeRecord(
            reminderID: reminderID, lastSyncedAt: now, lastReminderModified: nil,
            detached: true, detachReason: .reminderGone)
    }

    /// The reminder's deep link names another document or node. The pair
    /// is not ours: drop this node's link without touching the reminder,
    /// and remember it so the node does not mint a same-titled duplicate.
    private mutating func unlinkForeignReminder(
        node: Node, task: NodeTask, reminderID: String
    ) {
        inbound.append(
            ReminderInboundChange(
                nodeID: node.id, expectedTask: task, expectedTitle: node.title,
                expectedNote: node.note, content: .unlink, reminderID: reminderID))
        summary.unlinked += 1
        state.nodes[node.id] = ReminderNodeRecord(
            reminderID: reminderID, lastSyncedAt: now, lastReminderModified: nil,
            detached: true, detachReason: .foreign)
    }

    /// The list changed: keep the link by moving the reminder into the new
    /// list — re-attach to a reminder that already carries this node's
    /// deep link (or the stored reminder id), else ask the store to move
    /// the linked reminder. A reminder is never adopted by title alone: a
    /// URL-less reminder with the same title is somebody else's.
    private mutating func relink(node: Node, task: NodeTask) {
        if let existing = replacementReminder(for: node) {
            relinked.insert(existing.identifier)
            links.append(
                PendingReminderLink(
                    nodeID: node.id, task: task, reminderID: existing.identifier,
                    replaceExisting: true))
            summary.linked += 1
            state.nodes[node.id] = ReminderNodeRecord(
                reminderID: existing.identifier, lastSyncedAt: now,
                lastReminderModified: existing.lastModified, detached: false)
            return
        }
        let draft = ReminderMapping.draft(for: node, docID: docID)
        if let reminderID = task.reminderID {
            // EventKit can move a reminder between lists, so the link (and
            // the reminder) survives the switch; the runner falls back to
            // create + delete only when the move fails.
            writes.append(.move(reminderID: reminderID, nodeID: node.id, draft: draft))
            links.append(
                PendingReminderLink(
                    nodeID: node.id, task: task, reminderID: nil, replaceExisting: true))
            summary.updatedReminders += 1
            return
        }
        writes.append(.create(nodeID: node.id, draft: draft))
        links.append(PendingReminderLink(nodeID: node.id, task: task, reminderID: nil))
        summary.createdReminders += 1
    }

    /// An unclaimed reminder in the new list that is this node's: one
    /// carrying the node's deep link, or one whose identifier is the
    /// node's stored link. Never another document's reminder, and never
    /// one matched by title alone.
    private mutating func replacementReminder(for node: Node) -> ReminderSnapshot? {
        let claimed = Set(state.nodes.values.map(\.reminderID)).union(relinked)
        for reminder in reminders.sorted(by: { $0.identifier < $1.identifier }) {
            guard !claimed.contains(reminder.identifier),
                !deleting.contains(reminder.identifier),
                state.tombstones[reminder.identifier] == nil
            else { continue }
            if let target = ReminderMapping.linkTarget(of: reminder.url) {
                guard !ReminderMapping.belongsToAnotherDocument(target.docID, ours: docID)
                else { continue }
                if let nodeID = target.nodeID,
                    nodeID.caseInsensitiveCompare(node.id) == .orderedSame
                {
                    return reminder
                }
                continue
            }
            // A URL-less reminder is only this node's when it still is
            // the reminder the node was linked to (a leftover copy).
            if reminder.identifier == node.task?.reminderID { return reminder }
        }
        return nil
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

    /// Remember what Reminders reported — without churning the sidecar:
    /// an equal-content pair leaves the record byte-identical, so a pass
    /// that changes nothing does not dirty the document (ADR-0048).
    private mutating func refreshRecord(
        for nodeID: String, reminder: ReminderSnapshot, record: ReminderNodeRecord?
    ) {
        guard var updated = record else {
            state.nodes[nodeID] = ReminderNodeRecord(
                reminderID: reminder.identifier, lastSyncedAt: now,
                lastReminderModified: reminder.lastModified, detached: false)
            return
        }
        updated.lastReminderModified = reminder.lastModified
        updated.detached = false
        updated.detachReason = nil
        if updated != record { state.nodes[nodeID] = updated }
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
}

// MARK: — records, adoption, creation, import, housekeeping

/// Split from the type body so each stays within SwiftLint's budget; the
/// pass is still one private value type in this file.
extension ReminderSyncPass {
    // MARK: step 1 — records for vanished / unlinked pairs, unlink rules

    private mutating func reconcileRecords() {
        for nodeID in state.nodes.keys.sorted() {
            guard let record = state.nodes[nodeID] else { continue }
            guard let node = nodes[nodeID] else {
                // A vanished node mirrors into Reminders only when an
                // explicit delete command removed it. Undo, revert, an
                // import undo and a reload all leave the reminder alone
                // (and keep the record, so a redo can still relink).
                if options.userDeletedNodeIDs.contains(nodeID) {
                    forgetDeletedNode(nodeID, record: record)
                }
                continue
            }
            guard let task = node.task else {
                // The user turned the task off: keep the reminder, forget
                // the link, and suppress re-import. Reversible — turning
                // the task back on relinks (see `relinkIfPossible`).
                if !record.detached {
                    state.nodes[nodeID]?.detached = true
                    state.nodes[nodeID]?.detachReason = .taskOff
                } else if record.detachReason == nil {
                    state.nodes[nodeID]?.detachReason = .taskOff
                }
                continue
            }
            if task.reminderID == record.reminderID {
                if record.detached || record.detachReason != nil {
                    state.nodes[nodeID]?.detached = false
                    state.nodes[nodeID]?.detachReason = nil
                }
            } else if task.reminderID == nil {
                // The link disappeared locally: the task was turned off
                // and on again, or the link assignment was undone. Both
                // heal; a deliberate detach (deleted/foreign reminder)
                // stays.
                relinkIfPossible(nodeID, node: node, task: task, record: record)
            } else {
                // The node points at a different reminder now.
                state.nodes[nodeID] = nil
                state.tombstones[record.reminderID] = now
            }
        }
    }

    /// A record whose task is on but unlinked again: re-attach it when the
    /// reminder still exists, otherwise drop the record so the task mints
    /// a fresh reminder in the same pass.
    private mutating func relinkIfPossible(
        _ nodeID: String, node: Node, task: NodeTask, record: ReminderNodeRecord
    ) {
        if record.detached, record.detachReason != .taskOff { return }
        guard let reminder = byID[record.reminderID] else {
            state.nodes[nodeID] = nil
            return
        }
        links.append(
            PendingReminderLink(nodeID: nodeID, task: task, reminderID: reminder.identifier))
        summary.linked += 1
        state.nodes[nodeID] = ReminderNodeRecord(
            reminderID: reminder.identifier, lastSyncedAt: now,
            lastReminderModified: reminder.lastModified, detached: false)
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
        let claimed = Set(state.nodes.values.map(\.reminderID)).union(relinked)
        var adoptions: [(nodeID: String, reminder: ReminderSnapshot)] = []
        for reminder in reminders.sorted(by: { $0.identifier < $1.identifier }) {
            guard !claimed.contains(reminder.identifier),
                !deleting.contains(reminder.identifier),
                state.tombstones[reminder.identifier] == nil,
                let target = ReminderMapping.linkTarget(of: reminder.url),
                ReminderMapping.sameDocument(target.docID, docID),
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
        let claimed = Set(state.nodes.values.map(\.reminderID)).union(relinked)
        let adoptedReminderIDs = Set(adoptions.map(\.reminder.identifier))
        let parentID = ReminderSyncPlanner.inboxParentID(model: model, state: state)
        for reminder in reminders.sorted(by: { $0.identifier < $1.identifier }) {
            guard !claimed.contains(reminder.identifier),
                !adoptedReminderIDs.contains(reminder.identifier),
                !deleting.contains(reminder.identifier),
                state.tombstones[reminder.identifier] == nil,
                !belongsToAnotherDocument(reminder),
                !namesOneOfOurNodes(reminder)
            else { continue }
            addReminderNode(reminder, parentID: parentID)
        }
    }

    /// The reminder's deep link names a different document: it is another
    /// map's item. It must never be imported (or re-tagged): doing so
    /// would steal the link from its owner, which would then mark its own
    /// node `.foreign` forever (ADR-0048).
    private func belongsToAnotherDocument(_ reminder: ReminderSnapshot) -> Bool {
        guard let target = ReminderMapping.linkTarget(of: reminder.url) else { return false }
        return ReminderMapping.belongsToAnotherDocument(target.docID, ours: docID)
    }

    /// The reminder's deep link points at a node this document has: it is
    /// (or was) ours, so importing it would duplicate a task. Adoption
    /// already covers the legitimate re-attach case.
    private func namesOneOfOurNodes(_ reminder: ReminderSnapshot) -> Bool {
        guard let target = ReminderMapping.linkTarget(of: reminder.url),
            ReminderMapping.sameDocument(target.docID, docID),
            let nodeID = target.nodeID
        else { return false }
        return nodes[nodeID] != nil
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
