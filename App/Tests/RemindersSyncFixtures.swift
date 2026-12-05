import AppKit
import CanvasKit
import Foundation
import MapCore
import Testing

@testable import Arbor

/// Fixtures for the Reminders sync suites, kept in an extension file so
/// the suite's own body stays within SwiftLint's type-length budget.
@MainActor
extension RemindersSyncTests {
    static let docID = "DOC1"

    func node(
        id: String,
        title: String,
        task: NodeTask?,
        parent: String?,
        modified: Date,
        note: String? = nil
    ) -> Node {
        Node(
            id: id,
            parent: parent,
            title: NodeTitle(text: title),
            note: note,
            task: task,
            created: modified,
            modified: modified)
    }

    /// A root plus its children, structurally valid.
    func makeMap(
        rootTitle: String = "Map",
        children: [Node] = [],
        extraRoots: [Node] = []
    ) -> MapModel {
        var model = MapModel.emptyDocument(docID: Self.docID)
        let rootID = "ROOT"
        var root = Node(
            id: rootID, title: NodeTitle(text: rootTitle),
            modified: Date(timeIntervalSince1970: 10))
        root.children = children.map(\.id)
        model.nodes[rootID] = root
        model.roots = [rootID]
        for var child in children {
            child.parent = rootID
            model.nodes[child.id] = child
        }
        for extra in extraRoots {
            var copy = extra
            copy.parent = nil
            model.nodes[copy.id] = copy
            model.roots.append(copy.id)
        }
        return model
    }

    func linkedTask(
        id: String = "N1",
        title: String = "Local",
        reminderID: String = "R1",
        done: Bool = false,
        due: String? = "2026-12-01",
        priority: Int? = 2,
        modified: Date
    ) -> Node {
        node(
            id: id, title: title,
            task: NodeTask(done: done, due: due, priority: priority, reminderID: reminderID),
            parent: nil, modified: modified)
    }

    func state(
        nodes: [String: ReminderNodeRecord] = [:],
        inbox: String? = "ROOT",
        deleteReminders: Bool = false,
        tombstones: [String: Date] = [:]
    ) -> RemindersSyncState {
        RemindersSyncState(
            enabled: true, listIdentifier: "L1", listTitle: "Work",
            inboxNodeID: inbox, deleteRemindersWithTasks: deleteReminders, nodes: nodes,
            tombstones: tombstones)
    }

    func record(
        _ reminderID: String = "R1", syncedAt: Date, reminderModified: Date?,
        detached: Bool = false, reason: ReminderDetachReason? = nil
    ) -> ReminderNodeRecord {
        ReminderNodeRecord(
            reminderID: reminderID, lastSyncedAt: syncedAt,
            lastReminderModified: reminderModified, detached: detached, detachReason: reason)
    }

    func runner(
        store: MapStore,
        fake: FakeReminderStore,
        canApplyInbound: @escaping () -> Bool = { true },
        relink: Bool = false,
        userDeleted: Set<String> = [],
        now: @escaping () -> Date
    ) -> ReminderSyncRunner {
        ReminderSyncRunner(
            store: store, reminderStore: fake, docID: Self.docID,
            now: now, canApplyInbound: canApplyInbound,
            relinkMissingReminders: relink, userDeletedNodeIDs: userDeleted)
    }

    /// An untitled document whose coordinator runs against `backend`
    /// (the seam is read once, before the coordinator exists).
    func makeTestDocument(backend: FakeReminderStore) throws -> MapDocument {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        document.remindersBackendOverride = backend
        return document
    }

    /// Yields the main actor until `condition` holds (or gives up), so a
    /// test can await the coordinator's own scheduled pass.
    func waitFor(
        _ condition: @MainActor () -> Bool, iterations: Int = 5_000
    ) async {
        for _ in 0..<iterations {
            if condition() { return }
            await Task.yield()
        }
    }

    func remote(
        id: String = "R1",
        title: String = "Remote",
        note: String? = nil,
        due: ReminderDueDate? = nil,
        priority: Int = 0,
        done: Bool = false,
        url: String? = nil,
        modified: Date
    ) -> ReminderSnapshot {
        ReminderSnapshot(
            identifier: id, title: title, notes: note, due: due, priority: priority,
            isCompleted: done, url: url, lastModified: modified)
    }
}
