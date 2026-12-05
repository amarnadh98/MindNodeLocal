import AppKit
import CanvasKit
import Foundation
import MapCore
import Testing

@testable import Arbor

/// The rest of the F-TSK-4 suite (one-pass/one-undo, sidecar
/// persistence and the permission-status rows), split into an extension
/// file so each type body stays readable.
extension RemindersSyncTests {
    // MARK: one pass, one step

    @Test func multipleInboundChangesAreOneUndoStep() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let first = linkedTask(id: "N1", title: "One", reminderID: "R1", modified: base.addingTimeInterval(-10))
        let second = linkedTask(id: "N2", title: "Two", reminderID: "R2", modified: base.addingTimeInterval(-10))
        fake.insert(
            remote(
                id: "R1", title: "One remote", url: "x-arbor://open?doc=DOC1&node=N1",
                modified: base.addingTimeInterval(10)))
        fake.insert(
            remote(
                id: "R2", title: "Two remote", url: "x-arbor://open?doc=DOC1&node=N2",
                modified: base.addingTimeInterval(20)))
        let store = MapStore(model: makeMap(children: [first, second]))
        let syncState = state(nodes: [
            "N1": record("R1", syncedAt: base, reminderModified: base),
            "N2": record("R2", syncedAt: base, reminderModified: base),
        ])

        let result = await runner(store: store, fake: fake, now: { clock.date })
            .run(state: syncState, listID: "L1", reminders: Array(fake.items.values))

        #expect(store.model.nodes["N1"]?.title.text == "One remote")
        #expect(store.model.nodes["N2"]?.title.text == "Two remote")
        #expect(result.summary.appliedInbound == 2)

        store.undoManager.undo()
        #expect(store.model.nodes["N1"]?.title.text == "One")
        #expect(store.model.nodes["N2"]?.title.text == "Two")
        #expect(store.undoManager.canUndo == false, "both nodes reverted in one step")
    }

    @Test func anInProgressEditDefersTheWholePass() async {
        let clock = TestClock()
        let fake = FakeReminderStore(now: { clock.date })
        let base = clock.date
        let local = linkedTask(title: "Typing", modified: base.addingTimeInterval(-10))
        fake.insert(
            remote(
                title: "Remote", url: "x-arbor://open?doc=DOC1&node=N1",
                modified: base.addingTimeInterval(10)))
        let store = MapStore(model: makeMap(children: [local]))
        let syncState = state(nodes: ["N1": record(syncedAt: base, reminderModified: base)])

        let result = await runner(
            store: store, fake: fake, canApplyInbound: { false }, now: { clock.date }
        ).run(state: syncState, listID: "L1", reminders: [fake.snapshot("R1")!])

        #expect(result.deferred)
        #expect(result.applied == false)
        #expect(store.model.nodes["N1"]?.title.text == "Typing")
        #expect(fake.updateCount == 0)
    }

    // MARK: persistence

    @Test func documentRoundTripsTheSyncSidecar() throws {
        let document = try #require(
            try NSDocumentController.shared.makeUntitledDocument(ofType: AppIdentity.documentUTI)
                as? MapDocument)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("reminders-sidecar-\(UUID().uuidString).arbor")
        defer { try? FileManager.default.removeItem(at: url) }

        let state = RemindersSyncState(
            enabled: true, listIdentifier: "L1", listTitle: "Work", inboxNodeID: "ROOT",
            deleteRemindersWithTasks: true,
            nodes: [
                "N1": ReminderNodeRecord(
                    reminderID: "R1", lastSyncedAt: Date(timeIntervalSince1970: 500),
                    lastReminderModified: Date(timeIntervalSince1970: 400), detached: false)
            ],
            tombstones: ["R2": Date(timeIntervalSince1970: 600)],
            lastSyncAt: Date(timeIntervalSince1970: 700))
        document.remindersSyncState = state
        try document.write(to: url, ofType: AppIdentity.documentUTI)

        #expect(
            FileManager.default.fileExists(atPath: url.appendingPathComponent("sync/reminders.json").path))

        let reopened = try #require(
            try NSDocumentController.shared.makeDocument(
                withContentsOf: url, ofType: AppIdentity.documentUTI) as? MapDocument)
        #expect(reopened.remindersSyncState == state)
        #expect(reopened.remindersSyncState?.enabled == true)
    }

    // MARK: status UI

    @Test func deniedPermissionShowsARecoveryRow() {
        let model = RemindersIntegrationModel(
            permissionProvider: { .denied }, requester: { false })
        #expect(model.statusText == "Denied")
        #expect(model.showsOpenSystemSettings)
        #expect(!model.canRequestAccess)
        #expect(!model.guidanceText.isEmpty)
        #expect(model.guidanceText.contains("System Settings"))
        #expect(model.symbolName == "exclamationmark.triangle")
    }

    @Test func notRequestedPermissionOffersAccess() {
        let model = RemindersIntegrationModel(
            permissionProvider: { .notDetermined }, requester: { true })
        #expect(model.statusText == "Not requested")
        #expect(model.canRequestAccess)
        #expect(!model.showsOpenSystemSettings)
    }
}
