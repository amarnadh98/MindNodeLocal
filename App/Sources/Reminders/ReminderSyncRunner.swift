import CanvasKit
import Foundation
import MapCore

/// The outcome of one sync pass. The model change is a single grouped
/// command (one undo step named "Sync with Reminders"); the reminder
/// writes are external side effects that undo cannot rewind.
struct ReminderSyncPassResult: Equatable {
    var state: RemindersSyncState
    var summary: ReminderSyncSummary
    /// The one grouped command that was performed, if any (for tests and
    /// the status line).
    var command: MapCommand?
    var applied: Bool
    /// True when an inbound change was withheld because the user was
    /// mid-edit; the caller retries shortly.
    var deferred: Bool
    /// A non-fatal failure (one Reminders operation or the apply failed).
    var failure: String?
    /// How many EventKit writes this pass performed. The coordinator uses
    /// it to ignore the `EKEventStoreChanged` notification our own commit
    /// causes (ADR-0048).
    var storeWrites = 0
    /// True when the pass changed the map or the reminder store. A false
    /// value leaves the document's sidecar untouched (no dirtying, no
    /// `lastSyncAt` bump).
    var changed = false
}

/// Applies a `ReminderSyncPlan` to a `MapStore` and a `ReminderStore`.
/// It owns the one-undo-step contract: every inbound change, every new
/// node and every link assignment goes into ONE
/// `group(name: "Sync with Reminders")`, so ⌘Z reverts the whole pass.
@MainActor
struct ReminderSyncRunner {
    var store: MapStore
    var reminderStore: ReminderStore
    var docID: String
    /// Injectable clock for deterministic tests.
    var now: () -> Date = Date.init
    /// False while the canvas is editing; the pass is deferred rather
    /// than overwriting the text being typed.
    var canApplyInbound: () -> Bool = { true }
    /// The list changed (or the caller wants stale links moved).
    var relinkMissingReminders = false
    /// Node ids deleted by an explicit user command since the last pass.
    var userDeletedNodeIDs: Set<String> = []

    func run(
        state: RemindersSyncState, listID: String, reminders: [ReminderSnapshot]
    ) async -> ReminderSyncPassResult {
        let options = ReminderSyncOptions(
            relinkMissingReminders: relinkMissingReminders,
            userDeletedNodeIDs: userDeletedNodeIDs)
        let plan = ReminderSyncPlanner.plan(
            model: store.model, docID: docID, state: state, reminders: reminders,
            options: options, now: now())

        guard !plan.hasMapChanges || canApplyInbound() else {
            return ReminderSyncPassResult(
                state: state, summary: ReminderSyncSummary(), command: nil, applied: false,
                deferred: true, failure: nil)
        }

        var newState = plan.state
        var summary = plan.summary
        var created: [String: ReminderSnapshot] = [:]
        var storeWrites = 0
        let writeFailure = await applyWrites(
            plan.writes, listID: listID, state: &newState, summary: &summary,
            created: &created, storeWrites: &storeWrites)

        var appliedNodeIDs: Set<String> = []
        var mergedNodeIDs: Set<String> = []
        var inboundRecords: [String: ReminderNodeRecord] = [:]
        var commands = inboundCommands(
            plan, summary: &summary, records: &inboundRecords,
            mergedNodeIDs: &mergedNodeIDs, appliedNodeIDs: &appliedNodeIDs)
        commands.append(contentsOf: newNodeCommands(plan))
        commands.append(
            contentsOf: linkCommands(
                plan, created: created, mergedNodeIDs: mergedNodeIDs,
                state: &newState, appliedNodeIDs: &appliedNodeIDs))

        let apply = perform(
            commands, state: &newState, appliedNodeIDs: appliedNodeIDs,
            records: inboundRecords)
        // Only what actually happened counts: a plan whose changes were
        // all withheld (the user edited the node mid-pass) or whose writes
        // failed must not dirty the document or bump `lastSyncAt`. A
        // sidecar-only change (pruned tombstones, a fresh record) is real
        // and must be persisted, so `newState != state` counts too.
        let changed = apply.applied || storeWrites > 0 || newState != state
        // Only a pass that did something stamps the sidecar: an idle pass
        // must not dirty the document or bump `lastSyncAt` (ADR-0048), or
        // every debounce tick would mark an untouched map edited.
        if changed {
            newState.lastSyncAt = now()
        }
        return ReminderSyncPassResult(
            state: newState, summary: summary, command: apply.command, applied: apply.applied,
            deferred: false, failure: writeFailure ?? apply.failure, storeWrites: storeWrites,
            changed: changed)
    }

    private struct ApplyOutcome {
        var command: MapCommand?
        var applied: Bool
        var failure: String?
    }

    // MARK: EventKit writes

    private func applyWrites(
        _ writes: [ReminderWrite], listID: String,
        state: inout RemindersSyncState, summary: inout ReminderSyncSummary,
        created: inout [String: ReminderSnapshot], storeWrites: inout Int
    ) async -> String? {
        var failure: String?
        for write in writes {
            do {
                try await apply(write, listID: listID, state: &state, created: &created)
                storeWrites += 1
            } catch {
                failure = failure ?? "Reminders: \(error.localizedDescription)"
                discount(write, summary: &summary, state: &state)
            }
        }
        return failure
    }

    private func apply(
        _ write: ReminderWrite, listID: String,
        state: inout RemindersSyncState, created: inout [String: ReminderSnapshot]
    ) async throws {
        switch write {
        case .create(let nodeID, let draft):
            let snapshot = try await reminderStore.createReminder(draft, inList: listID)
            created[nodeID] = snapshot
            state.nodes[nodeID] = ReminderNodeRecord(
                reminderID: snapshot.identifier, lastSyncedAt: now(),
                lastReminderModified: snapshot.lastModified, detached: false)
        case .update(let reminderID, let nodeID, let draft):
            let snapshot = try await reminderStore.updateReminder(
                identifier: reminderID, with: draft, listID: nil)
            created[nodeID] = snapshot
            state.nodes[nodeID] = ReminderNodeRecord(
                reminderID: snapshot.identifier, lastSyncedAt: now(),
                lastReminderModified: snapshot.lastModified, detached: false)
        case .move(let reminderID, let nodeID, let draft):
            let snapshot = try await movedReminder(
                identifier: reminderID, draft: draft, listID: listID)
            created[nodeID] = snapshot
            state.nodes[nodeID] = ReminderNodeRecord(
                reminderID: snapshot.identifier, lastSyncedAt: now(),
                lastReminderModified: snapshot.lastModified, detached: false)
        case .delete(let reminderID):
            try await reminderStore.deleteReminder(identifier: reminderID)
        }
    }

    /// Moving a reminder into the new list keeps its identity. When the
    /// move fails (the reminder is gone, or EventKit refuses it), the
    /// reminder is recreated in the new list and the old one is removed —
    /// recreating without deleting would leave a duplicate behind.
    private func movedReminder(
        identifier: String, draft: ReminderDraft, listID: String
    ) async throws -> ReminderSnapshot {
        do {
            return try await reminderStore.updateReminder(
                identifier: identifier, with: draft, listID: listID)
        } catch {
            let fresh = try await reminderStore.createReminder(draft, inList: listID)
            try? await reminderStore.deleteReminder(identifier: identifier)
            return fresh
        }
    }

    /// A failed operation leaves that pair's record untouched so the
    /// next pass retries. A failed delete tombstones the reminder so it
    /// is never imported as a duplicate.
    private func discount(
        _ write: ReminderWrite, summary: inout ReminderSyncSummary,
        state: inout RemindersSyncState
    ) {
        switch write {
        case .create:
            summary.createdReminders = max(0, summary.createdReminders - 1)
        case .update, .move:
            summary.updatedReminders = max(0, summary.updatedReminders - 1)
        case .delete(let reminderID):
            state.tombstones[reminderID] = now()
            summary.deletedReminders = max(0, summary.deletedReminders - 1)
        }
    }

    // MARK: inbound commands

    private func inboundCommands(
        _ plan: ReminderSyncPlan,
        summary: inout ReminderSyncSummary, records: inout [String: ReminderNodeRecord],
        mergedNodeIDs: inout Set<String>, appliedNodeIDs: inout Set<String>
    ) -> [MapCommand] {
        var commands: [MapCommand] = []
        for change in plan.inbound.sorted(by: { $0.nodeID < $1.nodeID }) {
            guard let node = store.model.nodes[change.nodeID],
                node.title == change.expectedTitle,
                node.note == change.expectedNote,
                node.task == change.expectedTask
            else {
                // The user changed this node while the pass was running:
                // leave it for the next pass instead of clobbering them.
                summary.skipped += 1
                continue
            }
            switch change.content {
            case .unlink:
                var task = change.expectedTask
                task?.reminderID = nil
                commands.append(.setTaskValue(id: change.nodeID, task: task))
                appliedNodeIDs.insert(change.nodeID)
            case .merge(let reminder):
                mergedNodeIDs.insert(change.nodeID)
                commands.append(
                    contentsOf: mergeCommands(
                        node: node, reminder: reminder, on: change.nodeID))
                appliedNodeIDs.insert(change.nodeID)
                records[change.nodeID] = ReminderNodeRecord(
                    reminderID: reminder.identifier, lastSyncedAt: now(),
                    lastReminderModified: reminder.lastModified, detached: false)
            }
        }
        return commands
    }

    private func mergeCommands(node: Node, reminder: ReminderSnapshot, on nodeID: String) -> [MapCommand] {
        var commands: [MapCommand] = []
        let title = NodeTitle(text: reminder.title)
        if node.title != title {
            commands.append(.editText(id: nodeID, title: title))
        }
        let note = ReminderMapping.normalizedNote(reminder.notes)
        if ReminderMapping.normalizedNote(node.note) != note {
            commands.append(.setNote(id: nodeID, note: note))
        }
        let task = ReminderMapping.task(
            from: reminder, existing: node.task, reminderID: reminder.identifier)
        if task != node.task {
            commands.append(.setTaskValue(id: nodeID, task: task))
        }
        return commands
    }

    private func newNodeCommands(_ plan: ReminderSyncPlan) -> [MapCommand] {
        plan.newNodes.map { newNode in
            if let parentID = newNode.parentID, store.model.nodes[parentID] != nil {
                return .addChild(parent: parentID, index: nil, node: newNode.node)
            }
            return .addRoot(index: nil, node: newNode.node)
        }
    }

    private func linkCommands(
        _ plan: ReminderSyncPlan, created: [String: ReminderSnapshot],
        mergedNodeIDs: Set<String>, state: inout RemindersSyncState,
        appliedNodeIDs: inout Set<String>
    ) -> [MapCommand] {
        var commands: [MapCommand] = []
        for link in plan.links.sorted(by: { $0.nodeID < $1.nodeID }) {
            guard !mergedNodeIDs.contains(link.nodeID) else { continue }
            guard let reminderID = link.reminderID ?? created[link.nodeID]?.identifier,
                var task = store.model.nodes[link.nodeID]?.task
            else { continue }
            // A created reminder (or a list move) rewrites an existing,
            // now-stale identifier; a plain assignment only fills a gap.
            guard task.reminderID == nil || link.replaceExisting || created[link.nodeID] != nil
            else { continue }
            // The link already points at the reminder (a move that kept
            // its identity): nothing to apply, and no undo step for it.
            guard task.reminderID?.caseInsensitiveCompare(reminderID) != .orderedSame else {
                continue
            }
            task.reminderID = reminderID
            commands.append(.setTaskValue(id: link.nodeID, task: task))
            appliedNodeIDs.insert(link.nodeID)
            linkRecord(
                for: link.nodeID, reminderID: reminderID, snapshot: created[link.nodeID],
                state: &state)
        }
        return commands
    }

    private func linkRecord(
        for nodeID: String, reminderID: String, snapshot: ReminderSnapshot?,
        state: inout RemindersSyncState
    ) {
        guard var record = state.nodes[nodeID] else { return }
        record.reminderID = reminderID
        record.detached = false
        record.detachReason = nil
        if let snapshot { record.lastReminderModified = snapshot.lastModified }
        state.nodes[nodeID] = record
    }

    // MARK: the grouped apply

    private func perform(
        _ commands: [MapCommand], state: inout RemindersSyncState,
        appliedNodeIDs: Set<String>, records: [String: ReminderNodeRecord]
    ) -> ApplyOutcome {
        guard !commands.isEmpty else { return ApplyOutcome(command: nil, applied: false, failure: nil) }
        let command = MapCommand.group(
            name: ReminderSyncPlanner.undoActionName, commands: commands)
        do {
            try store.perform(command)
        } catch {
            return ApplyOutcome(command: nil, applied: false, failure: "Map: \(error.localizedDescription)")
        }
        // Only a pass that actually applied records the absorbed
        // reminder timestamps.
        for (nodeID, record) in records {
            state.nodes[nodeID] = record
        }
        // The store stamps `modified` when it applies; base the records
        // on a time after that so the same content is not re-read as a
        // fresh local edit next pass.
        let stamp = now()
        for nodeID in appliedNodeIDs {
            state.nodes[nodeID]?.lastSyncedAt = stamp
        }
        return ApplyOutcome(command: command, applied: true, failure: nil)
    }
}
