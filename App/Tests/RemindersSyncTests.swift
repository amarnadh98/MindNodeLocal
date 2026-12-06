import AppKit
import CanvasKit
import Foundation
import MapCore
import Testing

@testable import Arbor

/// An in-memory `ReminderStore` (the EventKit seam), so the whole sync
/// engine runs headlessly: mapping, conflicts, deletions, the Inbox
/// import and the one-undo-step contract.
@MainActor
final class FakeReminderStore: ReminderStore {
    var permission: ReminderAuthorization = .fullAccess
    var grantAccess = true
    var listRefs = [ReminderListRef(identifier: "L1", title: "Work")]
    var items: [String: ReminderSnapshot] = [:]
    /// When set, `reminders(inList:)` answers from these ids per list, so
    /// a test can model two lists that do not share reminders.
    var itemsByList: [String: Set<String>]?
    /// Suspends the next fetch so a test can hold a pass mid-flight.
    var fetchGate: (() async -> Void)?
    /// Suspends the next list lookup, so a test can hold two entries at
    /// the same suspension point and prove they serialize.
    var listsGate: (() async -> Void)?
    /// When true a move between lists fails, exercising the fallback.
    var moveFails = false
    var listsCount = 0
    var activeFetches = 0
    var maxActiveFetches = 0
    var createCount = 0
    var updateCount = 0
    var moveCount = 0
    var deleteCount = 0
    var fetchCount = 0
    var lastCreatedDraft: ReminderDraft?
    var onStoreChanged: (@MainActor () -> Void)?
    var clock: () -> Date

    private var nextID = 1

    init(now: @escaping () -> Date = Date.init) {
        clock = now
    }

    func authorizationStatus() -> ReminderAuthorization { permission }

    func requestFullAccess() async -> Bool {
        permission = grantAccess ? .fullAccess : .denied
        return grantAccess
    }

    func lists() async throws -> [ReminderListRef] {
        listsCount += 1
        if let listsGate { await listsGate() }
        return listRefs
    }

    func createList(named title: String) async throws -> ReminderListRef {
        let list = ReminderListRef(identifier: "L\(listRefs.count + 1)", title: title)
        listRefs.append(list)
        return list
    }

    func reminders(inList listID: String) async throws -> [ReminderSnapshot] {
        fetchCount += 1
        activeFetches += 1
        maxActiveFetches = max(maxActiveFetches, activeFetches)
        defer { activeFetches -= 1 }
        if let fetchGate { await fetchGate() }
        guard let itemsByList else {
            return items.values.sorted { $0.identifier < $1.identifier }
        }
        let ids = itemsByList[listID] ?? []
        return items.values.filter { ids.contains($0.identifier) }
            .sorted { $0.identifier < $1.identifier }
    }

    func createReminder(_ draft: ReminderDraft, inList listID: String) async throws -> ReminderSnapshot {
        let snapshot = makeSnapshot(id: "R\(nextID)", draft: draft, modified: clock())
        nextID += 1
        items[snapshot.identifier] = snapshot
        if itemsByList != nil {
            itemsByList?[listID, default: []].insert(snapshot.identifier)
        }
        createCount += 1
        lastCreatedDraft = draft
        return snapshot
    }

    func updateReminder(
        identifier: String, with draft: ReminderDraft, listID: String?
    ) async throws -> ReminderSnapshot {
        if let listID {
            moveCount += 1
            guard !moveFails else { throw FakeStoreError.moveRefused }
            if var list = itemsByList {
                for key in Array(list.keys) {
                    list[key]?.remove(identifier)
                }
                list[listID, default: []].insert(identifier)
                itemsByList = list
            }
        }
        let snapshot = makeSnapshot(id: identifier, draft: draft, modified: clock())
        items[identifier] = snapshot
        updateCount += 1
        return snapshot
    }

    func deleteReminder(identifier: String) async throws {
        items[identifier] = nil
        deleteCount += 1
    }

    func insert(_ snapshot: ReminderSnapshot) {
        items[snapshot.identifier] = snapshot
        if let number = Int(snapshot.identifier.dropFirst()), number >= nextID {
            nextID = number + 1
        }
    }

    func snapshot(_ id: String) -> ReminderSnapshot? { items[id] }

    private func makeSnapshot(id: String, draft: ReminderDraft, modified: Date) -> ReminderSnapshot {
        ReminderSnapshot(
            identifier: id,
            title: draft.title,
            notes: draft.notes,
            due: draft.due,
            priority: draft.priority,
            isCompleted: draft.isCompleted,
            url: draft.url,
            lastModified: modified)
    }
}

enum FakeStoreError: Error {
    case moveRefused
}

final class TestClock {
    var date: Date

    init(_ date: Date = Date(timeIntervalSince1970: 1_000)) {
        self.date = date
    }
}

@MainActor
struct RemindersSyncTests {
    // MARK: outbound

    @Test func newTaskBecomesAReminderInOneUndoStep() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let local = node(
            id: "N1", title: "Ship the release",
            task: NodeTask(due: "2026-12-01", priority: 2), parent: nil,
            modified: clock.date.addingTimeInterval(-60), note: "Cut the tag.")
        let store = MapStore(model: makeMap(children: [local]))
        let runner = runner(store: store, fake: fake, now: { clock.date })

        let result = await runner.run(state: state(), listID: "L1", reminders: [])

        #expect(result.applied)
        #expect(result.deferred == false)
        #expect(result.failure == nil)
        #expect(fake.createCount == 1)
        #expect(fake.lastCreatedDraft?.title == "Ship the release")
        #expect(fake.lastCreatedDraft?.notes == "Cut the tag.")
        #expect(fake.lastCreatedDraft?.due == ReminderDueDate(year: 2026, month: 12, day: 1))
        #expect(fake.lastCreatedDraft?.priority == 5)
        #expect(fake.lastCreatedDraft?.url == "x-arbor://open?doc=DOC1&node=N1")
        #expect(store.model.nodes["N1"]?.task?.reminderID == "R1")
        #expect(result.state.nodes["N1"]?.reminderID == "R1")
        #expect(result.command?.displayName == "Sync with Reminders")
        #expect(result.summary.createdReminders == 1)

        store.undoManager.undo()
        #expect(store.model.nodes["N1"]?.task?.reminderID == nil)
        #expect(store.undoManager.canUndo == false, "the whole pass was one undo step")
    }

    @Test func localChangeUpdatesTheReminder() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = linkedTask(title: "New local title", modified: base.addingTimeInterval(50))
        fake.insert(remote(title: "Old remote", modified: base.addingTimeInterval(-10)))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(fake.updateCount == 1)
        #expect(fake.snapshot("R1")?.title == "New local title")
        #expect(fake.snapshot("R1")?.url == "x-arbor://open?doc=DOC1&node=N1")
        #expect(store.model.nodes["N1"]?.title.text == "New local title")
        #expect(result.command == nil, "an outbound-only pass has no model change")
        #expect(result.summary.updatedReminders == 1)
    }

    // MARK: inbound

    @Test func remoteChangeAppliesAsOneUndoStep() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = node(
            id: "N1", title: "Old title",
            task: NodeTask(done: false, due: "2026-01-01", priority: 1, reminderID: "R1"),
            parent: nil, modified: base.addingTimeInterval(-100), note: "Old note")
        fake.insert(
            remote(
                title: "New title", note: "New note",
                due: ReminderDueDate(year: 2026, month: 12, day: 24), priority: 5,
                done: true, url: "x-arbor://open?doc=DOC1&node=N1",
                modified: base.addingTimeInterval(100)))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(fake.updateCount == 0)
        #expect(store.model.nodes["N1"]?.title.text == "New title")
        #expect(store.model.nodes["N1"]?.note == "New note")
        #expect(store.model.nodes["N1"]?.task?.done == true)
        #expect(store.model.nodes["N1"]?.task?.due == "2026-12-24")
        #expect(store.model.nodes["N1"]?.task?.priority == 2)
        #expect(result.command?.displayName == "Sync with Reminders")
        #expect(result.summary.appliedInbound == 1)

        store.undoManager.undo()
        #expect(store.model.nodes["N1"]?.title.text == "Old title")
        #expect(store.model.nodes["N1"]?.note == "Old note")
        #expect(store.model.nodes["N1"]?.task?.done == false)
        #expect(store.model.nodes["N1"]?.task?.due == "2026-01-01")
        #expect(store.undoManager.canUndo == false)
    }

    @Test func conflictUsesTheLaterModificationDate() async {
        let clock = TestClock()
        let base = clock.date

        func resolve(localOffset: TimeInterval, remoteOffset: TimeInterval) async -> (
            nodeTitle: String, remoteTitle: String
        ) {
            let fake = FakeReminderStore(now: { clock.date })
            let local = linkedTask(
                title: "Local", modified: base.addingTimeInterval(localOffset))
            fake.insert(
                remote(
                    title: "Remote", url: "x-arbor://open?doc=DOC1&node=N1",
                    modified: base.addingTimeInterval(remoteOffset)))
            let store = MapStore(model: makeMap(children: [local]))
            let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])
            _ = await runner(store: store, fake: fake, now: { clock.date })
                .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])
            return (store.model.nodes["N1"]?.title.text ?? "", fake.snapshot("R1")?.title ?? "")
        }

        let reminderNewer = await resolve(localOffset: 10, remoteOffset: 20)
        #expect(reminderNewer.nodeTitle == "Remote", "Reminders changed later")
        #expect(reminderNewer.remoteTitle == "Remote")

        let mapNewer = await resolve(localOffset: 30, remoteOffset: 20)
        #expect(mapNewer.nodeTitle == "Local", "the map changed later")
        #expect(mapNewer.remoteTitle == "Local")
    }

    // MARK: deletions

    @Test func deletedReminderUnlinksAndIsNotRecreated() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = linkedTask(modified: base.addingTimeInterval(-10))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let first = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [])
        #expect(store.model.nodes["N1"]?.task?.reminderID == nil)
        #expect(store.model.nodes["N1"]?.task != nil, "the task itself survives")
        #expect(first.state.nodes["N1"]?.detached == true)
        #expect(fake.createCount == 0, "a deleted reminder is not resurrected")

        // The next pass must not recreate it either (the detached record
        // suppresses the unlinked task).
        let second = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: first.state, listID: "L1", reminders: [])
        #expect(fake.createCount == 0)
        #expect(second.command == nil)
        #expect(store.model.nodes["N1"]?.task?.reminderID == nil)
    }

    @Test func deletedTaskLeavesTheReminderByDefault() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        fake.insert(
            remote(
                title: "Orphan", url: "x-arbor://open?doc=DOC1&node=GONE",
                modified: base))
        let store = MapStore(model: makeMap())
        let syncState = state(
            nodes: ["GONE": record(syncedAt: base, reminderModified: base)],
            deleteReminders: false)

        let result = await runner(
            store: store, fake: fake, userDeleted: ["GONE"], now: { clock.date }
        ).run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(fake.deleteCount == 0)
        #expect(fake.snapshot("R1") != nil, "the reminder is the user's, not ours to delete")
        #expect(result.state.tombstones["R1"] != nil, "and it is not re-imported")
        #expect(store.model.nodes.count == 1, "no new node from the tombstoned reminder")
    }

    @Test func deletedTaskDeletesTheReminderWhenOptedIn() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        fake.insert(
            remote(
                title: "Orphan", url: "x-arbor://open?doc=DOC1&node=GONE",
                modified: base))
        let store = MapStore(model: makeMap())
        let syncState = state(
            nodes: ["GONE": record(syncedAt: base, reminderModified: base)],
            deleteReminders: true)

        let result = await runner(
            store: store, fake: fake, userDeleted: ["GONE"], now: { clock.date }
        ).run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(fake.deleteCount == 1)
        #expect(fake.snapshot("R1") == nil)
        #expect(result.summary.deletedReminders == 1)
    }

    @Test func turningTheTaskOffDetachesWithoutTouchingTheReminder() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let plain = node(
            id: "N1", title: "Not a task", task: nil, parent: nil,
            modified: base.addingTimeInterval(-5))
        fake.insert(
            remote(
                title: "Not a task", url: "x-arbor://open?doc=DOC1&node=N1",
                modified: base))
        let store = MapStore(model: makeMap(children: [plain]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(result.state.nodes["N1"]?.detached == true)
        #expect(fake.deleteCount == 0)
        #expect(store.model.nodes.count == 2, "the reminder does not become a duplicate node")
    }

    // MARK: inbox import + adoption

    @Test func newReminderBecomesAChildOfTheInboxInOneUndoStep() async throws {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let inbox = node(id: "INBOX", title: "Inbox", task: nil, parent: nil, modified: base)
        let store = MapStore(model: makeMap(children: [inbox]))
        fake.insert(
            remote(
                id: "R9", title: "Buy milk", note: "Oat", due: ReminderDueDate(year: 2026, month: 12, day: 2),
                priority: 5, modified: base))
        let syncState = state(inbox: "INBOX")

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R9")!])

        let imported = store.model.nodes.values.first { $0.title.text == "Buy milk" }
        let importedID = try #require(imported?.id)
        #expect(imported?.parent == "INBOX")
        #expect(imported?.task?.reminderID == "R9")
        #expect(imported?.task?.due == "2026-12-02")
        #expect(imported?.task?.priority == 2)
        #expect(imported?.note == "Oat")
        #expect(fake.snapshot("R9")?.url == "x-arbor://open?doc=DOC1&node=\(importedID)")
        #expect(result.summary.createdNodes == 1)
        #expect(result.command?.displayName == "Sync with Reminders")

        store.undoManager.undo()
        #expect(store.model.nodes[importedID] == nil)
        #expect(store.undoManager.canUndo == false)
    }

    @Test func reminderDeepLinkReattachesToItsNode() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = node(
            id: "N1", title: "Milk", task: NodeTask(), parent: nil,
            modified: base.addingTimeInterval(-10))
        let store = MapStore(model: makeMap(children: [local]))
        fake.insert(
            remote(
                title: "Milk", url: "x-arbor://open?doc=DOC1&node=N1", modified: base))

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: state(), listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(store.model.nodes["N1"]?.task?.reminderID == "R1")
        #expect(result.state.nodes["N1"]?.reminderID == "R1")
        #expect(store.model.nodes.count == 2, "no duplicate node was created")
        #expect(fake.createCount == 0)
    }
}
