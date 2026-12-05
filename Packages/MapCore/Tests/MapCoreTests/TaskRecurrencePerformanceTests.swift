import Foundation
import Testing

@testable import MapCore

/// §11.8 measurement discipline for F-TSK-3: the due-chip label is
/// computed once per due node on every scene build, so 5,000 labels
/// must stay well inside the scene-build budget. The old per-call
/// `DateFormatter` measured ~863 ms; the assertion only bites in
/// release and local runs (CI prints), like the CanvasKit/MapLayout
/// performance tests.
struct TaskRecurrencePerformanceTests {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    @Test func labelsOverFiveThousandDueNodes() {
        let calendar = utc
        let start = calendar.date(
            from: DateComponents(year: 2018, month: 1, day: 1, hour: 12))!
        let now = calendar.date(
            from: DateComponents(year: 2026, month: 12, day: 5, hour: 12))!
        let dueDates = (0..<5_000).map { index in
            TaskRecurrence.string(
                from: calendar.date(byAdding: .day, value: index, to: start)!,
                calendar: calendar)
        }
        var count = 0
        func measure() -> Double {
            let clock = DispatchTime.now()
            count = 0
            for due in dueDates where TaskRecurrence.label(due: due, now: now, calendar: calendar) != nil {
                count += 1
            }
            return Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds)
                / 1_000_000_000
        }
        _ = measure()
        var best = Double.greatestFiniteMagnitude
        for _ in 0..<10 {
            best = min(best, measure())
        }
        #expect(count == dueDates.count, "every fixture date must produce a label")
        print("perf task labels (5k, best of 10): \(String(format: "%.1f ms", best * 1000))")

        #if !DEBUG
            if ProcessInfo.processInfo.environment["CI"] == nil {
                #expect(
                    best < 0.050,
                    "5,000 due-chip labels exceed their 50 ms budget: \(String(format: "%.1f ms", best * 1000))")
            }
        #endif
    }
}
