import Foundation
import MapCore
import Testing

@testable import Arbor

/// Reminders ↔ node mapping (F-TSK-4), pure and headless: titles, notes,
/// due dates, priority, completion and the deep link in both directions.
@MainActor
struct RemindersMappingTests {
    private func node(
        id: String = "N1",
        title: String = "Write the report",
        note: String? = "  Draft first.  ",
        task: NodeTask? = NodeTask(done: true, due: "2026-12-01", priority: 2)
    ) -> Node {
        Node(id: id, title: NodeTitle(text: title), note: note, task: task)
    }

    @Test func nodeDraftCarriesEveryMappedField() {
        let draft = ReminderMapping.draft(for: node(), docID: "DOC1")
        #expect(draft.title == "Write the report")
        #expect(draft.notes == "Draft first.")
        #expect(draft.due == ReminderDueDate(year: 2026, month: 12, day: 1))
        #expect(draft.priority == 5, "Arbor's medium priority maps to EventKit's 5")
        #expect(draft.isCompleted)
        #expect(draft.url == "x-arbor://open?doc=DOC1&node=N1")
    }

    @Test func reminderTaskMapsBackPreservingTheLocalRepeatRule() {
        let reminder = ReminderSnapshot(
            identifier: "R1",
            title: "Write the report",
            notes: "Draft first.",
            due: ReminderDueDate(year: 2026, month: 12, day: 1),
            priority: 5,
            isCompleted: true,
            url: "x-arbor://open?doc=DOC1&node=N1",
            lastModified: Date(timeIntervalSince1970: 100))
        let task = ReminderMapping.task(
            from: reminder,
            existing: NodeTask(done: false, due: "2026-01-01", priority: 1, repeat: "weekly"),
            reminderID: "R1")
        #expect(task.done)
        #expect(task.due == "2026-12-01")
        #expect(task.priority == 2)
        #expect(task.repeat == "weekly", "Arbor's repeat rule is local-only")
        #expect(task.reminderID == "R1")
    }

    @Test func priorityAndDueMappingRoundTrip() {
        #expect(ReminderMapping.ekPriority(from: nil) == 0)
        #expect(ReminderMapping.ekPriority(from: 1) == 1)
        #expect(ReminderMapping.ekPriority(from: 2) == 5)
        #expect(ReminderMapping.ekPriority(from: 3) == 9)

        #expect(ReminderMapping.priority(fromEK: 0) == nil)
        #expect(ReminderMapping.priority(fromEK: 1) == 1)
        #expect(ReminderMapping.priority(fromEK: 4) == 1)
        #expect(ReminderMapping.priority(fromEK: 5) == 2)
        #expect(ReminderMapping.priority(fromEK: 9) == 3)

        for raw in ["2026-12-01", "2024-02-29", "1999-01-31"] {
            #expect(ReminderMapping.storage(from: ReminderMapping.dueDate(from: raw)) == raw)
        }
        #expect(ReminderMapping.dueDate(from: "2026-02-30") == nil, "not a real day")
        #expect(ReminderMapping.dueDate(from: "2026-13-01") == nil)
        #expect(ReminderMapping.dueDate(from: "12-01-2026") == nil)
        #expect(ReminderMapping.dueDate(from: nil) == nil)
    }

    @Test func deepLinkParsesBackToItsNode() throws {
        let link = ReminderMapping.deepLink(docID: "DOC1", nodeID: "N1")
        let target = try #require(ReminderMapping.linkTarget(of: link))
        #expect(target.docID == "DOC1")
        #expect(target.nodeID == "N1")
        #expect(ReminderMapping.linkTarget(of: "https://example.com") == nil)
        #expect(ReminderMapping.linkTarget(of: nil) == nil)
    }

    @Test func emptyNotesNormalizeToNil() {
        #expect(ReminderMapping.normalizedNote("  \n ") == nil)
        #expect(ReminderMapping.normalizedNote(nil) == nil)
        #expect(ReminderMapping.normalizedNote(" hi ") == "hi")
    }

    @Test func sidecarRoundTripsAndBadDataReadsAsAbsent() throws {
        let state = RemindersSyncState(
            enabled: true,
            listIdentifier: "L1",
            listTitle: "Work",
            inboxNodeID: "N0",
            deleteRemindersWithTasks: true,
            nodes: [
                "N1": ReminderNodeRecord(
                    reminderID: "R1", lastSyncedAt: Date(timeIntervalSince1970: 1_000),
                    lastReminderModified: Date(timeIntervalSince1970: 990), detached: false)
            ],
            tombstones: ["R2": Date(timeIntervalSince1970: 1_100)],
            lastSyncAt: Date(timeIntervalSince1970: 1_200))
        let data = try #require(RemindersSyncCodec.encode(state))
        #expect(RemindersSyncCodec.decode(data) == state)
        #expect(RemindersSyncCodec.decode(Data("not json".utf8)) == nil)
        #expect(RemindersSyncCodec.decode(nil) == nil)
    }
}
