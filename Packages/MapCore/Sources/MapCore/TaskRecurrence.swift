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
    ///
    /// Month and year steps step **from the original due day** rather
    /// than from the last clamped occurrence, so an overdue catch-up
    /// keeps the anchor: 31 Jan catches up to 31 Mar, not 28 Mar. A
    /// due day that is its month's last day keeps month-end semantics
    /// ("last day stays last day"); every other day keeps its
    /// day-of-month and clamps to the target month's length (ADR-0038).
    public static func advance(
        due: String?, rule: String?, now: Date, calendar: Calendar = .taskDefault
    ) -> String? {
        guard let step = self.rule(rule) else { return nil }
        let today = calendar.startOfDay(for: now)
        let origin = (due.flatMap { date(from: $0, calendar: calendar) }) ?? today
        var next = origin
        var occurrence = 0
        repeat {
            occurrence += 1
            guard
                let stepped = steppedDate(
                    from: origin, occurrences: occurrence, by: step, calendar: calendar)
            else { return nil }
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
        // The en_US_POSIX "MMM d" fields, spelled from a fixed table.
        // §11.8: a `DateFormatter` per due node cost ~863 ms over a
        // 5,000-node scene build; components plus this table are pure
        // value work, so the labels stay identical and the scene build
        // stays inside its budget (ADR-0038).
        let parts = calendar.dateComponents([.year, .month, .day], from: value)
        guard let dueYear = parts.year, let month = parts.month,
            let dayOfMonth = parts.day, (1...12).contains(month)
        else { return nil }
        let label = "\(shortMonthNames[month - 1]) \(dayOfMonth)"
        let currentYear = calendar.component(.year, from: today)
        return dueYear == currentYear ? label : "\(label), \(dueYear)"
    }

    /// The en_US_POSIX short month names ("Jan"…"Dec"), the same forms
    /// `DateFormatter` produced before the label path became formatter-free.
    private static let shortMonthNames = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    // MARK: stepping

    /// The `occurrences`-th step from the original due day. Keeping the
    /// origin as the anchor is what stops a short month from dragging a
    /// month-end due date backwards for the rest of the series.
    private static func steppedDate(
        from origin: Date, occurrences: Int, by rule: Rule, calendar: Calendar
    ) -> Date? {
        switch rule.unit {
        case .day:
            return step(origin, .day, rule.interval * occurrences, calendar)
        case .week:
            return step(origin, .weekOfYear, rule.interval * occurrences, calendar)
        case .month:
            return monthStep(from: origin, months: rule.interval * occurrences, calendar: calendar)
        case .year:
            return yearStep(from: origin, years: rule.interval * occurrences, calendar: calendar)
        }
    }

    private static func step(
        _ origin: Date, _ component: Calendar.Component, _ value: Int, _ calendar: Calendar
    ) -> Date? {
        guard let stepped = calendar.date(byAdding: component, value: value, to: origin)
        else { return nil }
        return calendar.startOfDay(for: stepped)
    }

    /// Adds whole months to `origin`'s month and resolves the day from
    /// `origin`'s anchor: its month's last day stays the target month's
    /// last day, every other day clamps to the target month's length.
    private static func monthStep(
        from origin: Date, months: Int, calendar: Calendar
    ) -> Date? {
        let parts = calendar.dateComponents([.year, .month, .day], from: origin)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
            let monthStart = calendar.date(from: DateComponents(year: year, month: month)),
            let targetMonthStart = calendar.date(byAdding: .month, value: months, to: monthStart)
        else { return nil }
        let targetDay = anchoredDay(
            day, of: origin, inTargetMonthStarting: targetMonthStart, calendar: calendar)
        var target = calendar.dateComponents([.year, .month], from: targetMonthStart)
        target.day = targetDay
        guard let value = calendar.date(from: target) else { return nil }
        return calendar.startOfDay(for: value)
    }

    /// The yearly counterpart of `monthStep`: same month, target year,
    /// day anchored to the origin's month length. 29 February therefore
    /// stays the last day of February in common years and returns to the
    /// 29th in the next leap year.
    private static func yearStep(
        from origin: Date, years: Int, calendar: Calendar
    ) -> Date? {
        let parts = calendar.dateComponents([.year, .month, .day], from: origin)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
            let targetMonthStart = calendar.date(
                from: DateComponents(year: year + years, month: month))
        else { return nil }
        let targetDay = anchoredDay(
            day, of: origin, inTargetMonthStarting: targetMonthStart, calendar: calendar)
        let target = DateComponents(year: year + years, month: month, day: targetDay)
        guard let value = calendar.date(from: target) else { return nil }
        return calendar.startOfDay(for: value)
    }

    /// The day `origin`'s anchor lands on in the target month: the
    /// origin's last day of month maps to the target's last day,
    /// anything else clamps the stored day-of-month.
    private static func anchoredDay(
        _ day: Int, of origin: Date, inTargetMonthStarting target: Date, calendar: Calendar
    ) -> Int {
        let originDays = calendar.range(of: .day, in: .month, for: origin)?.count ?? day
        let targetDays = calendar.range(of: .day, in: .month, for: target)?.count ?? day
        return day == originDays ? targetDays : min(day, targetDays)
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
