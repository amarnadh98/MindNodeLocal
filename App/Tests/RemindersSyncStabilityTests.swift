import AppKit
import CanvasKit
import Foundation
import MapCore
import Testing

@testable import Arbor

/// The ADR-0048 review's stability rules, each against the fake store:
/// one reminder belongs to one node and one document (no ping-pong), a
/// list change moves links instead of stranding them, off→on relinks,
/// and nothing leaves the reminder store or the document dirty on a pass
/// that changed nothing.
extension RemindersSyncTests {
    // MARK: one reminder, one node

    @Test func duplicatedNodeIsUnlinkedThenEarnsItsOwnReminder() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        // ⌘D on a synced task before the copy-path fix: two nodes share R1.
        let original = linkedTask(id: "N1", title: "Ship", reminderID: "R1", modified: base)
        let copy = linkedTask(id: "N2", title: "Ship", reminderID: "R1", modified: base)
        fake.insert(
            remote(
                title: "Ship", due: ReminderDueDate(year: 2026, month: 12, day: 1), priority: 5,
                url: "x-arbor://open?doc=DOC1&node=N1", modified: base))
        let store = MapStore(model: makeMap(children: [original, copy]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let first = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(first.summary.unlinked == 1)
        #expect(store.model.nodes["N1"]?.task?.reminderID == "R1", "the original keeps its link")
        #expect(store.model.nodes["N2"]?.task?.reminderID == nil, "the copy is unlinked")
        #expect(fake.updateCount == 0, "no EventKit write for the shared reminder")
        #expect(fake.snapshot("R1")?.title == "Ship")

        // The copy earns its own reminder on the next pass.
        let second = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: first.state, listID: "L1", reminders: Array(fake.items.values))
        #expect(fake.createCount == 1)
        #expect(store.model.nodes["N2"]?.task?.reminderID == "R2")

        // …and the map then settles: a third pass writes nothing and
        // does not dirty the document.
        let third = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: second.state, listID: "L1", reminders: Array(fake.items.values))
        #expect(third.changed == false)
        #expect(third.command == nil)
        #expect(fake.createCount == 1)
        #expect(fake.updateCount == 0)
    }

    @Test func reminderLinkedToAnotherDocumentIsNeverDriven() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        // A copied package's node: same reminder, but the deep link names
        // the ORIGINAL document.
        let local = linkedTask(title: "Copied task", reminderID: "R1", modified: base)
        fake.insert(
            remote(
                title: "Original task", url: "x-arbor://open?doc=OTHER&node=N9",
                modified: base.addingTimeInterval(10)))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let first = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(store.model.nodes["N1"]?.task?.reminderID == nil, "the copy drops the link")
        #expect(store.model.nodes["N1"]?.title.text == "Copied task", "and keeps its own content")
        #expect(first.state.nodes["N1"]?.detachReason == .foreign)
        #expect(fake.updateCount == 0)
        #expect(fake.snapshot("R1")?.title == "Original task", "the other document's reminder")

        let second = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: first.state, listID: "L1", reminders: [fake.snapshot("R1")!])
        #expect(second.changed == false, "no recreation, no ping-pong")
        #expect(fake.createCount == 0)
    }

    @Test func aPassThatChangesNothingLeavesTheSidecarAlone() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = linkedTask(title: "Same", reminderID: "R1", modified: base)
        fake.insert(
            remote(
                title: "Same", due: ReminderDueDate(year: 2026, month: 12, day: 1), priority: 5,
                url: "x-arbor://open?doc=DOC1&node=N1", modified: base))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(result.changed == false)
        #expect(result.state == syncState, "byte-identical: no lastSyncAt bump, no dirtying")
        #expect(result.command == nil)
        #expect(result.storeWrites == 0)
        #expect(fake.updateCount == 0)
    }

    // MARK: one reminder, one document

    /// A reminder whose deep link names another document belongs to that
    /// map. Importing it would re-tag its URL to this document, and the
    /// owner would then mark its own node `.foreign` forever (ADR-0048).
    @Test func aReminderLinkedToAnotherDocumentIsNeverImportedOrRetagged() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        fake.insert(
            remote(
                id: "R9", title: "Their task", url: "x-arbor://open?doc=OTHER&node=N9",
                modified: base))
        let store = MapStore(model: makeMap())
        let syncState = state()

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R9")!])

        #expect(result.summary.createdNodes == 0)
        #expect(store.model.nodes.count == 1, "no imported node")
        #expect(fake.updateCount == 0, "never retagged")
        #expect(fake.snapshot("R9")?.url == "x-arbor://open?doc=OTHER&node=N9")
        #expect(fake.snapshot("R9")?.title == "Their task")
        #expect(result.changed == false)
    }

    /// Two maps synced to one list: the copy must not steal the original's
    /// reminder, and the original must not go `.foreign` because of it.
    @Test func aCopyCannotStealTheOriginalsReminder() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        fake.insert(
            remote(
                title: "Ship", url: "x-arbor://open?doc=DOC1&node=N1", modified: base))
        let original = MapStore(
            model: makeMap(children: [
                linkedTask(id: "N1", title: "Ship", reminderID: "R1", modified: base)
            ]))
        let originalState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])
        let copy = MapStore(
            model: makeMap(children: [
                node(id: "M1", title: "Ship", task: NodeTask(), parent: nil, modified: base)
            ]))
        let copyState = state()

        let copyResult = await ReminderSyncRunner(
            store: copy, reminderStore: fake, docID: "DOC2", now: { clock.date }
        ).run(state: copyState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(copyResult.summary.createdNodes == 0, "the copy imports nothing of the original's")
        #expect(fake.updateCount == 0, "and never re-tags it")
        #expect(fake.snapshot("R1")?.url == "x-arbor://open?doc=DOC1&node=N1")
        #expect(copy.model.nodes["M1"]?.task?.reminderID == "R2", "its own task earns its own")

        let originalResult = await runner(store: original, fake: fake, now: { clock.date })
            .run(state: originalState, listID: "L1", reminders: Array(fake.items.values))
        #expect(original.model.nodes["N1"]?.task?.reminderID == "R1", "the owner keeps its pair")
        #expect(originalResult.state.nodes["N1"]?.detachReason != .foreign)
        #expect(originalResult.summary.unlinked == 0)
    }

    /// Ownership and identity comparisons ignore case: a link that another
    /// app or a paste lower-cased still names the same document and node.
    @Test func ownershipComparisonsIgnoreCase() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = linkedTask(id: "N1", title: "Ship", reminderID: "R1", modified: base)
        fake.insert(
            remote(
                title: "Ship", url: "x-arbor://open?doc=doc1&node=n1",
                modified: base.addingTimeInterval(20)))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(result.summary.unlinked == 0, "not treated as another document's")
        #expect(store.model.nodes["N1"]?.task?.reminderID == "R1")
        #expect(result.state.nodes["N1"]?.detachReason == nil)
    }

    // MARK: a different list keeps the links

    @Test func listChangeMovesTheReminderAndKeepsTheLink() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = linkedTask(title: "Ship", reminderID: "R1", modified: base)
        // The reminder still lives in the old list.
        fake.insert(
            remote(
                title: "Ship", due: ReminderDueDate(year: 2026, month: 12, day: 1), priority: 5,
                url: "x-arbor://open?doc=DOC1&node=N1", modified: base))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        // The new list is empty: EventKit moves the reminder, so the link
        // keeps its identifier and no duplicate is left behind.
        let first = await runner(store: store, fake: fake, relink: true, now: { clock.date })
            .run(state: syncState, listID: "L2", reminders: [])

        #expect(fake.moveCount == 1)
        #expect(fake.createCount == 0, "moved, not recreated")
        #expect(fake.deleteCount == 0, "and nothing is deleted")
        #expect(store.model.nodes["N1"]?.task?.reminderID == "R1")
        #expect(first.summary.unlinked == 0, "nothing is stranded")
        #expect(first.state.nodes["N1"]?.reminderID == "R1")
        #expect(first.summary.updatedReminders == 1)

        let second = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: first.state, listID: "L2", reminders: Array(fake.items.values))
        #expect(second.changed == false)
        #expect(fake.moveCount == 1)
    }

    @Test func aFailedMoveFallsBackToCreatingInTheNewList() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        fake.moveFails = true
        let base = clock.date
        let local = linkedTask(title: "Ship", reminderID: "R1", modified: base)
        fake.insert(
            remote(
                title: "Ship", due: ReminderDueDate(year: 2026, month: 12, day: 1), priority: 5,
                url: "x-arbor://open?doc=DOC1&node=N1", modified: base))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let result = await runner(store: store, fake: fake, relink: true, now: { clock.date })
            .run(state: syncState, listID: "L2", reminders: [])

        #expect(fake.moveCount == 1, "the move was attempted")
        #expect(fake.createCount == 1, "and the reminder was recreated")
        #expect(fake.deleteCount == 1, "with the old copy removed, never duplicated")
        #expect(fake.snapshot("R1") == nil)
        #expect(store.model.nodes["N1"]?.task?.reminderID == "R2")
        #expect(result.summary.unlinked == 0)
    }

    @Test func listChangeReattachesToAReminderThatAlreadyNamesTheNode() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = linkedTask(title: "Ship", reminderID: "R1", modified: base)
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])
        let moved = remote(
            id: "R9", title: "Ship", url: "x-arbor://open?doc=DOC1&node=N1", modified: base)

        let result = await runner(store: store, fake: fake, relink: true, now: { clock.date })
            .run(state: syncState, listID: "L2", reminders: [moved])

        #expect(fake.createCount == 0, "adopted, not duplicated")
        #expect(fake.moveCount == 0, "re-attached by deep link, no move needed")
        #expect(store.model.nodes["N1"]?.task?.reminderID == "R9")
        #expect(result.summary.createdNodes == 0)
        #expect(store.model.nodes.count == 2)
    }

    @Test func listChangeNeverAdoptsAMerelySameTitledReminder() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = linkedTask(title: "Ship", reminderID: "R1", modified: base)
        fake.insert(
            remote(
                title: "Ship", url: "x-arbor://open?doc=DOC1&node=N1", modified: base))
        // Somebody's URL-less "Ship" already sits in the new list.
        fake.insert(remote(id: "R9", title: "Ship", modified: base))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let result = await runner(store: store, fake: fake, relink: true, now: { clock.date })
            .run(state: syncState, listID: "L2", reminders: [fake.snapshot("R9")!])

        #expect(store.model.nodes["N1"]?.task?.reminderID == "R1", "moved, not re-bound")
        #expect(fake.moveCount == 1)
        #expect(result.summary.linked == 0)
        // The URL-less reminder is somebody else's task, not this node's
        // pair: it is imported on its own instead of being joined to N1.
        let imported = store.model.nodes.values.first {
            $0.id != "N1" && $0.task?.reminderID == "R9"
        }
        #expect(imported != nil, "it becomes a task of its own")
        #expect(imported?.title.text == "Ship")
    }

    // MARK: task off → on, undo of a link

    @Test func turningATaskBackOnRelinksItsReminder() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let plain = node(
            id: "N1", title: "Ship", task: nil, parent: nil, modified: base.addingTimeInterval(-5))
        fake.insert(
            remote(
                title: "Ship", url: "x-arbor://open?doc=DOC1&node=N1", modified: base))
        let store = MapStore(model: makeMap(children: [plain]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let off = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])
        #expect(off.state.nodes["N1"]?.detachReason == .taskOff)
        #expect(store.model.nodes["N1"]?.task == nil)

        // ⇧⌘T turns it back on: the task is new, the reminder still there.
        try? store.perform(.setTask(ids: ["N1"], isTask: true))
        let on = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: off.state, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(store.model.nodes["N1"]?.task?.reminderID == "R1", "relinked")
        #expect(fake.createCount == 0, "the existing reminder is reused")
        #expect(on.state.nodes["N1"]?.detached == false)
        #expect(on.summary.linked == 1)
    }

    @Test func undoingALinkAssignmentRelinksOnTheNextPass() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        // The record says linked; the model says not — exactly the state
        // ⌘Z leaves behind after a link assignment.
        let local = linkedTask(title: "Ship", reminderID: "R1", modified: base)
        fake.insert(
            remote(
                title: "Ship", url: "x-arbor://open?doc=DOC1&node=N1", modified: base))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        var task = store.model.nodes["N1"]!.task!
        task.reminderID = nil
        try? store.perform(.setTaskValue(id: "N1", task: task))

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(store.model.nodes["N1"]?.task?.reminderID == "R1")
        #expect(result.state.nodes["N1"]?.detached == false, "no dead record")
        #expect(fake.createCount == 0)
    }

    // MARK: only explicit deletes mirror into Reminders

    @Test func undoOfAPasteLeavesTheReminderAlone() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        // The pasted node is gone again (its insertion was undone) and no
        // delete command ever named it.
        fake.insert(
            remote(
                title: "Pasted", url: "x-arbor://open?doc=DOC1&node=PASTED", modified: base))
        let store = MapStore(model: makeMap())
        let syncState = state(
            nodes: ["PASTED": record(syncedAt: base, reminderModified: base)],
            deleteReminders: true)

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(fake.deleteCount == 0, "undo never deletes a reminder")
        #expect(fake.snapshot("R1") != nil)
        #expect(result.state.nodes["PASTED"] != nil, "the record survives for a redo")
        #expect(store.model.nodes.count == 1)
    }

    @Test func onlyDeleteCommandsNameNodesToForget() {
        #expect(
            RemindersSyncCoordinator.deletedNodeIDs(in: .deleteSubtrees(ids: ["a", "b"]))
                == ["a", "b"])
        #expect(
            RemindersSyncCoordinator.deletedNodeIDs(in: .deleteNodePromotingChildren(id: "c"))
                == ["c"])
        let grouped = MapCommand.group(
            name: "Cut",
            commands: [
                .deleteSubtrees(ids: ["d"]),
                .editText(id: "e", title: NodeTitle(text: "kept")),
            ])
        #expect(RemindersSyncCoordinator.deletedNodeIDs(in: grouped) == ["d"])
        #expect(
            RemindersSyncCoordinator.deletedNodeIDs(
                in: .editText(id: "e", title: NodeTitle(text: "kept"))
            ).isEmpty)
    }

    // MARK: duplicated documents

    @Test func aDuplicatedDocumentDropsItsLinksAndSyncState() {
        var model = makeMap(children: [
            linkedTask(id: "N1", title: "Ship", reminderID: "R1", modified: Date())
        ])
        model.docID = "DOC1"
        let sidecar = state(nodes: ["N1": record(syncedAt: Date(), reminderModified: Date())])

        let copy = RemindersSyncCopy.detachedModel(model)
        #expect(copy.docID != "DOC1")
        #expect(copy.nodes["N1"]?.task?.reminderID == nil)
        #expect(copy.nodes["N1"]?.task?.due == "2026-12-01", "the task's own fields survive")

        let copiedState = RemindersSyncCopy.detachedState(sidecar)
        #expect(copiedState?.enabled == false)
        #expect(copiedState?.nodes.isEmpty == true)
        #expect(copiedState?.listIdentifier == nil)
    }

    /// Library ▸ Duplicate copies the package, then gives the copy its own
    /// identity on disk — without dropping its assets.
    @Test func aDuplicatedPackageOnDiskGetsItsOwnIdentity() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "arbor-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "Original.arbor")

        var model = MapModel.emptyDocument(docID: "DOC1")
        model.nodes["N1"] = Node(
            id: "N1", title: NodeTitle(text: "Ship"), task: NodeTask(reminderID: "R1"))
        model.roots = ["N1"]
        try ArborPackage.write(model, meta: PackageMeta(docID: "DOC1"), to: url)
        let root = try FileWrapper(url: url, options: [])
        ArborPackage.setRemindersSyncData(
            RemindersSyncCodec.encode(
                state(nodes: ["N1": record(syncedAt: Date(), reminderModified: Date())])),
            in: root)
        _ = ArborPackage.addAsset(Data("hello".utf8), ext: "txt", in: root)
        try root.write(to: url, options: .atomic, originalContentsURL: url)

        try RemindersSyncCopy.detachPackage(at: url)

        let copy = try ArborPackage.read(at: url)
        #expect(copy.model.docID != "DOC1")
        #expect(copy.model.nodes["N1"]?.task?.reminderID == nil)
        #expect(copy.model.nodes["N1"]?.task != nil)
        #expect(copy.remindersSyncData == nil, "the copy starts with sync off")
        let copiedRoot = try FileWrapper(url: url, options: [])
        #expect(ArborPackage.assetNames(in: copiedRoot).count == 1, "assets survive the rewrite")
    }

    // MARK: the coordinator's own rules

    @Test func switchingListsKeepsEveryLinkAndMakesOnePass() async throws {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        fake.listRefs = [
            ReminderListRef(identifier: "L1", title: "Work"),
            ReminderListRef(identifier: "L2", title: "Home"),
        ]
        fake.itemsByList = ["L1": ["R1"], "L2": []]
        let document = try makeTestDocument(backend: fake)
        let node = Node(
            id: "N1", title: NodeTitle(text: "Ship"),
            task: NodeTask(due: "2026-12-01", priority: 2))
        try document.store.perform(.addRoot(index: nil, node: node))
        let coordinator = document.remindersSync
        coordinator.now = { clock.date }
        fake.insert(
            remote(
                title: "Ship", due: ReminderDueDate(year: 2026, month: 12, day: 1), priority: 5,
                url: "x-arbor://open?doc=\(document.model.docID)&node=N1", modified: clock.date))

        let started = await coordinator.enable(
            listChoice: .existing(ReminderListRef(identifier: "L1", title: "Work")),
            inboxNodeID: "N1", deleteRemindersWithTasks: false, listTitle: "Work")
        #expect(started)
        #expect(document.model.nodes["N1"]?.task?.reminderID == "R1")

        let switched = await coordinator.enable(
            listChoice: .existing(ReminderListRef(identifier: "L2", title: "Home")),
            inboxNodeID: "N1", deleteRemindersWithTasks: false, listTitle: "Home")
        #expect(switched)
        #expect(coordinator.state.listIdentifier == "L2")
        #expect(fake.moveCount == 1, "the reminder is moved into the new list")
        #expect(fake.createCount == 0, "never duplicated")
        #expect(document.model.nodes["N1"]?.task?.reminderID == "R1", "the link survives")
        #expect(fake.deleteCount == 0, "the old list's reminder is not deleted")
        #expect(fake.itemsByList?["L1"]?.contains("R1") == false, "no duplicate left behind")
        #expect(fake.itemsByList?["L2"]?.contains("R1") == true)
        #expect(document.model.nodes["N1"]?.task?.due == "2026-12-01", "the task is kept")
        #expect(coordinator.state.tombstones.isEmpty, "nothing is tombstoned")
    }

    @Test func enablingCreatesTheInboxOnlyAfterSuccess() async throws {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        fake.permission = .denied
        let document = try makeTestDocument(backend: fake)
        let root = Node(id: "ROOT", title: NodeTitle(text: "Map"))
        try document.store.perform(.addRoot(index: nil, node: root))
        let coordinator = document.remindersSync
        coordinator.now = { clock.date }

        let ok = await coordinator.enable(
            listChoice: .new, inboxNodeID: nil, deleteRemindersWithTasks: false,
            listTitle: "Map")
        #expect(ok == false)
        #expect(document.model.nodes.values.contains { $0.title.text == "Inbox" } == false)
        #expect(document.remindersSyncState?.enabled != true)
    }

    @Test func aRunningPassQueuesOneFollowUpInsteadOfRacing() async throws {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        var gateOpen = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        fake.fetchGate = {
            guard !gateOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        let document = try makeTestDocument(backend: fake)
        let node = Node(id: "N1", title: NodeTitle(text: "Ship"), task: NodeTask())
        try document.store.perform(.addRoot(index: nil, node: node))
        document.remindersSyncState = state(inbox: "N1")
        let coordinator = document.remindersSync
        coordinator.now = { clock.date }
        coordinator.debounceDelay = .milliseconds(50)
        coordinator.start()
        await waitFor { fake.fetchCount == 1 }
        #expect(fake.createCount == 0, "the pass is still fetching")

        // A manual sync (or a model edit, or EKEventStoreChanged) while
        // the pass is running must queue, never overlap.
        coordinator.syncNow()
        coordinator.syncNow()
        await Task.yield()
        await Task.yield()
        #expect(fake.fetchCount == 1, "one pass at a time")

        gateOpen = true
        for waiter in waiters { waiter.resume() }
        await waitFor { fake.fetchCount >= 2 }
        await waitFor { fake.createCount == 1 }
        #expect(fake.maxActiveFetches == 1, "no overlapping passes")
        #expect(fake.fetchCount == 2, "two sync-nows queue exactly one follow-up")
    }

    /// The serialization flag is set before the first suspension point, so
    /// two entries that race at the list lookup create one reminder, not
    /// two (ADR-0048).
    @Test func concurrentEntriesCreateTheReminderOnce() async throws {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        var gateOpen = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        fake.listsGate = {
            guard !gateOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        let document = try makeTestDocument(backend: fake)
        let node = Node(id: "N1", title: NodeTitle(text: "Ship"), task: NodeTask())
        try document.store.perform(.addRoot(index: nil, node: node))
        document.remindersSyncState = state(inbox: "N1")
        let coordinator = document.remindersSync
        coordinator.now = { clock.date }
        coordinator.debounceDelay = .zero

        // The explicit opt-in and a Sync Now land together, both
        // suspended inside the same list lookup.
        async let enabling = coordinator.enable(
            listChoice: .existing(ReminderListRef(identifier: "L1", title: "Work")),
            inboxNodeID: "N1", deleteRemindersWithTasks: false, listTitle: "Work")
        coordinator.syncNow()
        await waitFor { !waiters.isEmpty }
        #expect(waiters.count == 1, "the second entry queued instead of fetching")
        gateOpen = true
        for waiter in waiters { waiter.resume() }
        _ = await enabling

        await waitFor { fake.createCount == 1 && fake.fetchCount >= 2 }
        #expect(fake.createCount == 1, "one reminder, not two")
        #expect(fake.maxActiveFetches == 1, "one pass at a time")
        #expect(document.model.nodes["N1"]?.task?.reminderID == "R1")
    }

    /// A real edit that lands inside the 2 s window after our own commit
    /// must not be dropped: the pass runs when the window ends.
    @Test func aRealEditInsideTheEchoWindowRunsAtWindowEnd() async throws {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let document = try makeTestDocument(backend: fake)
        let node = Node(id: "N1", title: NodeTitle(text: "Ship"), task: NodeTask())
        try document.store.perform(.addRoot(index: nil, node: node))
        document.remindersSyncState = state(inbox: "N1")
        let coordinator = document.remindersSync
        coordinator.now = { clock.date }
        coordinator.debounceDelay = .zero
        coordinator.selfChangeWindow = 0.1
        coordinator.start()
        await waitFor { fake.createCount == 1 && coordinator.status.isSynced }
        let fetchesAfterPass = fake.fetchCount

        // Another app adds a reminder right after our commit — inside the
        // window that used to swallow the notification.
        fake.insert(remote(id: "R9", title: "From Reminders", modified: clock.date))
        fake.onStoreChanged?()
        await Task.yield()
        #expect(fake.fetchCount == fetchesAfterPass, "not fetched immediately")

        try? await Task.sleep(for: .milliseconds(300))
        await waitFor { document.model.nodes.values.contains { $0.title.text == "From Reminders" } }
        #expect(
            document.model.nodes.values.contains { $0.title.text == "From Reminders" },
            "the edit was applied when the echo window ended")
    }

    /// Expired tombstones are dropped (and persisted) even while a
    /// document's sync is off, so they do not live in the package forever.
    @Test func expiredTombstonesArePrunedAndPersisted() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let store = MapStore(model: makeMap())
        let expired = clock.date.addingTimeInterval(-ReminderSyncPlanner.tombstoneLifetime - 60)
        let fresh = clock.date.addingTimeInterval(-60)
        let syncState = RemindersSyncState(
            enabled: false, listIdentifier: "L1",
            tombstones: ["Old": expired, "Fresh": fresh])

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: [])

        #expect(result.state.tombstones["Old"] == nil)
        #expect(result.state.tombstones["Fresh"] != nil)
        #expect(result.changed, "the pruned sidecar is persisted")
    }

    /// The sheet warns when the chosen list is already synced by another
    /// open map: two maps writing one list overwrite each other.
    @Test func anotherOpenMapSyncingTheSameListIsReported() async throws {
        let fake = FakeReminderStore()
        let first = try makeTestDocument(backend: fake)
        try first.store.perform(
            .addRoot(index: nil, node: Node(id: "N1", title: NodeTitle(text: "First Map"))))
        first.remindersSyncState = state(inbox: "N1")
        let second = try makeTestDocument(backend: fake)
        NSDocumentController.shared.addDocument(first)
        NSDocumentController.shared.addDocument(second)
        defer {
            NSDocumentController.shared.removeDocument(first)
            NSDocumentController.shared.removeDocument(second)
        }

        let others = second.remindersSync.otherSyncingDocuments(usingList: "L1")
        #expect(others == [first.displayName ?? "Untitled"])
        #expect(second.remindersSync.otherSyncingDocuments(usingList: "L2").isEmpty)
    }

    @Test func aPassReusesTheCachedListLookup() async throws {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let document = try makeTestDocument(backend: fake)
        let node = Node(id: "N1", title: NodeTitle(text: "Ship"), task: NodeTask())
        try document.store.perform(.addRoot(index: nil, node: node))
        document.remindersSyncState = state(inbox: "N1")
        let coordinator = document.remindersSync
        coordinator.now = { clock.date }
        coordinator.listCacheLifetime = 60

        coordinator.syncNow()
        await waitFor { fake.fetchCount == 1 }
        let lookups = fake.listsCount
        coordinator.syncNow()
        await waitFor { fake.fetchCount == 2 }
        #expect(fake.listsCount == lookups, "the list lookup is cached between passes")
        #expect(lookups >= 1)
    }

    @Test func ourOwnWriteDoesNotEchoIntoAnotherPass() async throws {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let document = try makeTestDocument(backend: fake)
        let node = Node(id: "N1", title: NodeTitle(text: "Ship"), task: NodeTask())
        try document.store.perform(.addRoot(index: nil, node: node))
        document.remindersSyncState = state(inbox: "N1")
        let coordinator = document.remindersSync
        coordinator.now = { clock.date }
        coordinator.debounceDelay = .zero
        coordinator.start()
        await waitFor { fake.createCount == 1 && coordinator.status.isSynced }
        let fetchesAfterPass = fake.fetchCount

        // EventKit echoes our commit…
        fake.onStoreChanged?()
        await Task.yield()
        await Task.yield()
        #expect(fake.fetchCount == fetchesAfterPass, "our own echo is ignored")

        // …but a change after the window is another app's edit.
        clock.date = clock.date.addingTimeInterval(5)
        fake.onStoreChanged?()
        await waitFor { fake.fetchCount > fetchesAfterPass }
        #expect(fake.fetchCount > fetchesAfterPass)
    }
}

extension RemindersSyncStatus {
    var isSynced: Bool {
        if case .synced = self { return true }
        return false
    }
}
