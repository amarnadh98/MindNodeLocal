import Foundation

/// Repeating-task arithmetic (F-TSK-3): the due date is a calendar day
/// (`YYYY-MM-DD`, SPEC §8.2) and a repeat rule is a step size. Both
/// conversion and stepping are pure — `now` and the calendar are
/// arguments, never read from the clock inside — so the recurrence table
/// is testable and the command path is deterministic (ADR-0038).
///
/// Rules accepted (case-insensitive, trimmed):
/// - `daily`, `weekly`, `monthly`, `yearly`
/// - `every:<n>:<day|week|month|year>`, the custom interval F-TSK-3
///   names ("custom"): `every:2:week` is a fortnight.
///
/// `custom` on its own carries no interval and cannot advance; the
/// advance call returns `nil`, and the completion path falls back to
/// plain completion (ADR-0038).
public enum TaskRecurrence {
    /// A parsed repeat rule: `interval` units per occurrence.
    public struct Rule: Sendable, Hashable {
        public enum Unit: String, Sendable, Hashable {
            case day
            case week
            case month
            case year
        }

        public let interval: Int
        public let unit: Unit

        public init(interval: Int, unit: Unit) {
            self.interval = interval
            self.unit = unit
        }
    }

    /// The `YYYY-MM-DD` day, at the calendar's start of day. Nil when the
    /// string is not a valid calendar day.
    public static func date(
        from raw: String, calendar: Calendar = .taskDefault
    ) -> Date? {
        let parts = raw.split(separator: "-")
        guard parts.count == 3,
            parts[0].count == 4,
            parts[1].count == 2,
            parts[2].count == 2,
            let year = Int(parts[0]),
            let month = Int(parts[1]),
            let day = Int(parts[2]),
            (1...12).contains(month),
            (1...31).contains(day),
            year > 0,
            let value = calendar.date(
                from: DateComponents(year: year, month: month, day: day))
        else { return nil }
        // Reject calendar rollovers such as 2026-02-31.
        let check = calendar.dateComponents([.year, .month, .day], from: value)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return calendar.startOfDay(for: value)
    }

    /// The storage shape: `YYYY-MM-DD` in `calendar`'s time zone.
    public static func string(from date: Date, calendar: Calendar = .taskDefault) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Parses a stored repeat rule. Nil for "none", an empty string, or
    /// anything unrecognised.
    public static func rule(_ raw: String?) -> Rule? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "daily", "day": return Rule(interval: 1, unit: .day)
        case "weekly", "week": return Rule(interval: 1, unit: .week)
        case "monthly", "month": return Rule(interval: 1, unit: .month)
        case "yearly", "annual", "year": return Rule(interval: 1, unit: .year)
        default: break
        }
        // `every:<n>:<unit>` — the custom interval.
        let parts = value.split(separator: ":")
        guard parts.count == 3, parts[0] == "every",
            let interval = Int(parts[1]), interval > 0
        else { return nil }
        let unit: Rule.Unit
        switch parts[2] {
        case "day", "days": unit = .day
        case "week", "weeks": unit = .week
        case "month", "months": unit = .month
        case "year", "years": unit = .year
        default: return nil
        }
        return Rule(interval: interval, unit: unit)
    }

    /// The next due day for a completed task: `due` stepped by `rule`
    /// until the result is strictly after `now`'s calendar day. A missing
    /// or unparsable `due` starts from today, so the first completion of
    /// a repeating task still schedules its next occurrence. Nil when the
    /// rule cannot advance (`nil`, "none", "custom" without an interval).
    public static func advance(
        due: String?, rule: String?, now: Date, calendar: Calendar = .taskDefault
    ) -> String? {
        guard let step = self.rule(rule) else { return nil }
        let today = calendar.startOfDay(for: now)
        var next = (due.flatMap { date(from: $0, calendar: calendar) }) ?? today
        repeat {
            guard let stepped = stepDate(next, by: step, calendar: calendar) else { return nil }
            next = stepped
        } while next <= today
        return string(from: next, calendar: calendar)
    }

    /// True when `due` is a valid day strictly before `now`'s day.
    public static func isOverdue(
        due: String, now: Date, calendar: Calendar = .taskDefault
    ) -> Bool {
        guard let value = date(from: due, calendar: calendar) else { return false }
        return value < calendar.startOfDay(for: now)
    }

    /// The node chip's label (F-TSK-3): "Yesterday"/"Today"/"Tomorrow",
    /// else a short month/day ("Dec 1"), with the year appended when it
    /// differs from `now`'s. Nil for an unparsable due date.
    public static func label(
        due: String, now: Date, calendar: Calendar = .taskDefault
    ) -> String? {
        guard let value = date(from: due, calendar: calendar) else { return nil }
        let today = calendar.startOfDay(for: now)
        let day = calendar.dateComponents([.day], from: today, to: value).day ?? 0
        switch day {
        case -1: return "Yesterday"
        case 0: return "Today"
        case 1: return "Tomorrow"
        default: break
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let currentYear = calendar.component(.year, from: today)
        let dueYear = calendar.component(.year, from: value)
        formatter.dateFormat = dueYear == currentYear ? "MMM d" : "MMM d, yyyy"
        return formatter.string(from: value)
    }

    // MARK: stepping

    private static func stepDate(
        _ date: Date, by rule: Rule, calendar: Calendar
    ) -> Date? {
        let component: Calendar.Component
        switch rule.unit {
        case .day: component = .day
        case .week: component = .weekOfYear
        case .month: component = .month
        case .year: component = .year
        }
        guard let stepped = calendar.date(byAdding: component, value: rule.interval, to: date)
        else { return nil }
        return calendar.startOfDay(for: stepped)
    }
}

extension Calendar {
    /// The calendar the task paths use by default: Gregorian days in the
    /// user's time zone (a due date is a calendar day, not an instant).
    /// Tests inject a UTC copy so the recurrence table is deterministic.
    public static var taskDefault: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        return calendar
    }
}
