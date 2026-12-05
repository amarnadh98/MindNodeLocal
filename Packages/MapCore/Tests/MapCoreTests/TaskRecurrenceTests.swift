import Foundation
import Testing

@testable import MapCore

/// F-TSK-3 recurrence: a pure advance table over every named rule and a
/// custom interval (including month-end and leap-day clamping, overdue
/// catch-up and a missing due date), the chip labels, the overdue
/// predicate, and the grouped completion command the app performs.
struct TaskRecurrenceTests {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func advance(
        _ due: String?, _ rule: String?, now: Date
    ) -> String? {
        TaskRecurrence.advance(due: due, rule: rule, now: now, calendar: utc)
    }

    // MARK: the advance table

    @Test func namedRulesAdvanceByCalendarStep() {
        let now = day(2026, 12, 5)
        #expect(advance("2026-12-05", "daily", now: now) == "2026-12-06")
        #expect(advance("2026-12-05", "weekly", now: now) == "2026-12-12")
        #expect(advance("2026-12-05", "monthly", now: now) == "2027-01-05")
        #expect(advance("2026-12-05", "yearly", now: now) == "2027-12-05")
    }

    @Test func monthEndAndLeapDayClamp() {
        let now = day(2026, 1, 31)
        #expect(advance("2026-01-31", "monthly", now: now) == "2026-02-28")
        #expect(
            advance("2028-01-31", "monthly", now: day(2028, 1, 31)) == "2028-02-29",
            "a leap February keeps its 29th")
        #expect(
            advance("2028-02-29", "yearly", now: day(2028, 2, 29)) == "2029-02-28",
            "29 February clamps in a common year")
    }

    @Test func overdueTaskCatchesUpPastToday() {
        let now = day(2026, 12, 5)
        // Stepping once would land on 2026-11-29 … still overdue; the
        // next occurrence strictly after today is 2026-12-06.
        #expect(advance("2026-11-28", "daily", now: now) == "2026-12-06")
        #expect(advance("2026-10-05", "monthly", now: now) == "2027-01-05")
        // Due today still moves one step: the task recurs, it does not
        // stay on today.
        #expect(advance("2026-12-05", "daily", now: now) == "2026-12-06")
    }

    @Test func futureDueAdvancesFromItsOwnDay() {
        let now = day(2026, 12, 5)
        #expect(
            advance("2026-12-20", "weekly", now: now) == "2026-12-27",
            "completing early keeps the weekday alignment")
    }

    @Test func customIntervalRule() {
        let now = day(2026, 12, 5)
        #expect(advance("2026-12-05", "every:2:week", now: now) == "2026-12-19")
        #expect(advance("2026-12-05", "every:3:day", now: now) == "2026-12-08")
        #expect(advance("2026-11-28", "every:2:week", now: now) == "2026-12-12")
    }

    @Test func missingDueStartsFromToday() {
        let now = day(2026, 12, 5)
        #expect(advance(nil, "daily", now: now) == "2026-12-06")
        #expect(advance(nil, "weekly", now: now) == "2026-12-12")
    }

    @Test func nonAdvancingRulesReturnNil() {
        let now = day(2026, 12, 5)
        #expect(advance("2026-12-05", nil, now: now) == nil)
        #expect(advance("2026-12-05", "none", now: now) == nil)
        #expect(advance("2026-12-05", "custom", now: now) == nil, "custom without an interval cannot step")
        #expect(advance("2026-12-05", "every:0:day", now: now) == nil)
        #expect(advance("2026-12-05", "fortnightly", now: now) == nil)
    }

    @Test func invalidDueReadsAsNoDue() {
        let now = day(2026, 12, 5)
        #expect(advance("2026-02-31", "daily", now: now) == "2026-12-06")
        #expect(advance("not-a-date", "weekly", now: now) == "2026-12-12")
    }

    // MARK: labels and overdue

    @Test func chipLabelsReadAsDaysAroundNow() {
        let now = day(2026, 12, 5)
        #expect(TaskRecurrence.label(due: "2026-12-05", now: now, calendar: utc) == "Today")
        #expect(TaskRecurrence.label(due: "2026-12-06", now: now, calendar: utc) == "Tomorrow")
        #expect(TaskRecurrence.label(due: "2026-12-04", now: now, calendar: utc) == "Yesterday")
        #expect(TaskRecurrence.label(due: "2026-12-20", now: now, calendar: utc) == "Dec 20")
        #expect(
            TaskRecurrence.label(due: "2027-03-04", now: now, calendar: utc) == "Mar 4, 2027",
            "a different year is spelled out")
        #expect(TaskRecurrence.label(due: "2026-02-31", now: now, calendar: utc) == nil)
    }

    @Test func overdueIsStrictlyBeforeToday() {
        let now = day(2026, 12, 5)
        #expect(TaskRecurrence.isOverdue(due: "2026-12-04", now: now, calendar: utc))
        #expect(!TaskRecurrence.isOverdue(due: "2026-12-05", now: now, calendar: utc))
        #expect(!TaskRecurrence.isOverdue(due: "2026-12-06", now: now, calendar: utc))
        #expect(!TaskRecurrence.isOverdue(due: "nope", now: now, calendar: utc))
    }

    @Test func storageRoundTripsThroughTheDayString() {
        for raw in ["2026-01-01", "2028-02-29", "1999-12-31"] {
            let parsed = TaskRecurrence.date(from: raw, calendar: utc)
            #expect(parsed != nil)
            #expect(parsed.map { TaskRecurrence.string(from: $0, calendar: utc) } == raw)
        }
        #expect(TaskRecurrence.date(from: "2026-13-01", calendar: utc) == nil)
        #expect(TaskRecurrence.date(from: "26-1-1", calendar: utc) == nil)
    }

    // MARK: the completion command

    private func makeTaskModel() -> MapModel {
        var model = MapModel.emptyDocument(docID: "recurrence")
        for id in ["root", "daily", "plain", "weekly", "parent", "leaf"] {
            model.nodes[id] = Node(id: id, title: NodeTitle(text: id))
        }
        model.roots = ["root"]
        model.nodes["root"]?.children = ["daily", "plain", "weekly", "parent"]
        for id in ["daily", "plain", "weekly", "parent"] {
            model.nodes[id]?.parent = "root"
        }
        model.nodes["parent"]?.children = ["leaf"]
        model.nodes["leaf"]?.parent = "parent"
        model.nodes["daily"]?.task = NodeTask(due: "2026-12-05", priority: 1, repeat: "daily")
        model.nodes["weekly"]?.task = NodeTask(due: "2026-11-28", repeat: "weekly")
        model.nodes["plain"]?.task = NodeTask(due: "2026-12-01")
        model.nodes["leaf"]?.task = NodeTask(due: "2026-12-05", repeat: "daily")
        return model
    }

    @Test func completingARepeatingTaskAdvancesAndLeavesItOpen() throws {
        var model = makeTaskModel()
        let now = day(2026, 12, 5)
        let command = try #require(
            MapCommand.completeOrReopen(ids: ["daily"], done: true, now: now, in: model))
        #expect(command.displayName == "Complete Task")
        try command.apply(to: &model)
        #expect(model.nodes["daily"]?.task?.done == false)
        #expect(model.nodes["daily"]?.task?.due == "2026-12-06")
        #expect(model.nodes["daily"]?.task?.priority == 1, "details survive the advance")
        #expect(model.nodes["daily"]?.task?.`repeat` == "daily")
    }

    @Test func completingANonRepeatingTaskStillFinishesIt() throws {
        var model = makeTaskModel()
        let now = day(2026, 12, 5)
        let command = try #require(
            MapCommand.completeOrReopen(ids: ["plain"], done: true, now: now, in: model))
        try command.apply(to: &model)
        #expect(model.nodes["plain"]?.task?.done == true)
        #expect(model.nodes["plain"]?.task?.due == "2026-12-01", "a plain task's due date is untouched")
    }

    @Test func reopeningNeverAdvancesARepeatingTask() throws {
        var model = makeTaskModel()
        model.nodes["daily"]?.task?.done = true
        let now = day(2026, 12, 5)
        let command = try #require(
            MapCommand.completeOrReopen(ids: ["daily"], done: false, now: now, in: model))
        try command.apply(to: &model)
        #expect(model.nodes["daily"]?.task?.done == false)
        #expect(model.nodes["daily"]?.task?.due == "2026-12-05")
    }

    @Test func mixedSelectionGroupsIntoOneCommandAndInvertsExactly() throws {
        var model = makeTaskModel()
        let now = day(2026, 12, 5)
        let command = try #require(
            MapCommand.completeOrReopen(ids: ["plain", "daily", "weekly"], done: true, now: now, in: model))
        guard case .group(let name, let commands) = command else {
            Issue.record("a mixed selection must group")
            return
        }
        #expect(name == "Complete Task")
        #expect(commands.count == 3)

        let inverse = try command.inverse(in: model)
        let original = model
        try command.apply(to: &model)
        #expect(model.nodes["plain"]?.task?.done == true)
        #expect(model.nodes["daily"]?.task?.due == "2026-12-06")
        #expect(model.nodes["weekly"]?.task?.due == "2026-12-12")
        try inverse.apply(to: &model)
        #expect(model == original, "undo of one grouped completion restores every task exactly")
    }

    @Test func ringCompletionHonoursRecurrence() throws {
        var model = makeTaskModel()
        model.nodes["parent"]?.task = NodeTask(done: true)
        let now = day(2026, 12, 5)
        let command = try #require(
            MapCommand.setLeafTasksDone(parent: "parent", done: true, now: now, in: model))
        try command.apply(to: &model)
        #expect(model.nodes["leaf"]?.task?.due == "2026-12-06", "a repeating leaf advances")
        #expect(model.nodes["leaf"]?.task?.done == false)
        #expect(model.nodes["parent"]?.task?.done == true, "the parent itself is untouched")
    }

    @Test func noOpSelectionsReturnNil() {
        let model = makeTaskModel()
        let now = day(2026, 12, 5)
        #expect(
            MapCommand.completeOrReopen(ids: ["root"], done: true, now: now, in: model) == nil,
            "a non-task is not a command")
        var done = model
        done.nodes["plain"]?.task?.done = true
        #expect(
            MapCommand.completeOrReopen(ids: ["plain"], done: true, now: now, in: done) == nil,
            "already done: no phantom undo step")
    }
}
