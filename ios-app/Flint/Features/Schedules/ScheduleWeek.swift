import Foundation
import FlintCore

/// Planned windows only. This projection does not need app selections, Screen Time access,
/// or a second set of rules for weekdays, trusted clocks or daylight saving transitions.
struct ScheduleWeek {
    struct Entry: Identifiable {
        struct ID: Hashable {
            let rule: String
            let start: Date
        }
        let id: ID
        let name: String
        let time: String
        let once: Bool
        let overlaps: Bool
        let handsOffAt: String?
        let isSkipped: Bool

        init(
            id: ID,
            name: String,
            time: String,
            once: Bool,
            overlaps: Bool,
            handsOffAt: String? = nil,
            isSkipped: Bool = false
        ) {
            self.id = id
            self.name = name
            self.time = time
            self.once = once
            self.overlaps = overlaps
            self.handsOffAt = handsOffAt
            self.isSkipped = isSkipped
        }
    }

    struct Handover: Identifiable, Equatable {
        var id: Date { at }
        let at: Date
        let time: String
    }

    struct Period: Identifiable {
        var id: Date { window.start }
        let window: DateInterval
        let overlapping: Bool
    }

    struct Day: Identifiable {
        var id: Date { window.start }
        let window: DateInterval
        let title: String
        let visibleFrom: Date
        let entries: [Entry]
        let periods: [Period]
        let overlapTimes: [String]
        let handovers: [Handover]
        let ticks: [Double]

        var hasOverlap: Bool { !overlapTimes.isEmpty }
        var hasHandover: Bool { !handovers.isEmpty }
        var handoverTimes: [String] { handovers.map(\.time) }
    }

    private struct Occurrence {
        let rule: String
        let name: String
        let window: DateInterval
        let once: Bool
        let isSkipped: Bool
    }

    let days: [Day]
    let pending: [String]
    let unresolved: [String]
    let location: String
    let startingAt: String
    var scheduledDays: Int { days.filter { !$0.entries.isEmpty }.count }
    var overlapDays: Int { days.filter(\.hasOverlap).count }

    init(
        rules: [FlintScheduleRule],
        timeline: ScheduleTimeline,
        locale: Locale = .autoupdatingCurrent,
        isOccurrenceSkipped: (_ rule: FlintScheduleRule, _ window: DateInterval) -> Bool = { _, _ in false }
    ) {
        let calendar = timeline.calendar
        let now = timeline.now
        let timeFormatter = Self.makeTimeFormatter(for: locale, calendar: calendar)
        location = (calendar.timeZone.identifier.split(separator: "/").last.map(String.init)
            ?? calendar.timeZone.identifier).replacingOccurrences(of: "_", with: " ")
        startingAt = Self.time(now, calendar: calendar, formatter: timeFormatter)
        var planned: [Occurrence] = []
        var deferred: [String] = []
        var unknown: [String] = []
        let counts = Dictionary(grouping: rules, by: \.id).mapValues(\.count)
        for rule in rules {
            let name = FlintDisplayText.trimmedName(rule.name, fallback: "Schedule")
            let zoneKnown = !rule.enabled || (rule.protection.map { TimeZone(identifier: $0.timeZoneID) != nil } ?? true)
            guard counts[rule.id] == 1, zoneKnown, let projection = timeline[rule], !projection.unresolved else {
                if !unknown.contains(name) { unknown.append(name) }
                continue
            }
            if rule.protection?.queuedChange != nil { deferred.append(name) }
            let windows = [projection.current].compactMap { $0 }
                + [projection.skipped].compactMap { $0 }
                + projection.upcoming
            for window in windows where window.end > now {
                let skipped = (projection.skipped == window) || isOccurrenceSkipped(rule, window)
                planned.append(.init(
                    rule: rule.id,
                    name: name,
                    window: window,
                    once: rule.oneShot != nil,
                    isSkipped: skipped
                ))
            }
        }
        pending = deferred
        unresolved = unknown
        planned.sort { lhs, rhs in
            if lhs.window.start != rhs.window.start { return lhs.window.start < rhs.window.start }
            if lhs.window.end != rhs.window.end { return lhs.window.end < rhs.window.end }
            return lhs.rule < rhs.rule
        }
        let enforcingPlanned = planned.filter { !$0.isSkipped }

        var result: [Day] = []
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
        var cursor = now
        for index in 0..<7 {
            guard let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor else { break }
            let from = max(now, day.start)
            let visible = planned.filter { $0.window.start < day.end && $0.window.end > from }
            let visibleEnforcing = visible.filter { !$0.isSkipped }
            let periods = Self.periods(for: visibleEnforcing, from: from, to: day.end)
            let overlaps = periods.filter(\.overlapping).map(\.window)
            let handovers = Self.handovers(
                in: enforcingPlanned,
                day: day,
                from: from,
                overlaps: overlaps,
                calendar: calendar,
                formatter: timeFormatter
            )
            let entries = visible.map { item in
                let crosses = !item.isSkipped
                    && overlaps.contains { item.window.start < $0.end && item.window.end > $0.start }
                let handsOffAt: String?
                if !item.isSkipped && !crosses
                    && item.window.end > from
                    && item.window.end <= day.end
                    && Self.isHandoverInstant(item.window.end, in: enforcingPlanned, overlaps: overlaps) {
                    handsOffAt = item.window.end == day.end
                        ? "midnight"
                        : Self.time(item.window.end, calendar: calendar, formatter: timeFormatter)
                } else {
                    handsOffAt = nil
                }
                return Entry(
                    id: .init(rule: item.rule, start: item.window.start),
                    name: item.name,
                    time: Self.label(for: item.window, on: day, calendar: calendar, formatter: timeFormatter),
                    once: item.once,
                    overlaps: crosses,
                    handsOffAt: handsOffAt,
                    isSkipped: item.isSkipped
                )
            }
            let title = (index == 0 ? "Today · " : "") + formatter.string(from: day.start)
            let ticks = [6, 12, 18].compactMap { hour -> Double? in
                guard let tick = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day.start),
                      tick > day.start, tick < day.end else { return nil }
                return tick.timeIntervalSince(day.start) / day.duration
            }
            result.append(Day(window: day, title: title, visibleFrom: from, entries: entries, periods: periods,
                              overlapTimes: overlaps.map {
                                  Self.range($0, calendar: calendar, midnight: day.end, formatter: timeFormatter)
                              },
                              handovers: handovers,
                              ticks: ticks))
            cursor = day.end
        }
        days = result
    }

    /// Detects deterministic, non-overlapping back-to-back handovers on `day` (`[from, day.end)`).
    /// Midnight handovers (`t == day.start`) appear once on the day the incoming schedule begins.
    private static func handovers(
        in enforcing: [Occurrence],
        day: DateInterval,
        from: Date,
        overlaps: [DateInterval],
        calendar: Calendar,
        formatter: DateFormatter?
    ) -> [Handover] {
        let candidates = Set(
            enforcing.compactMap { item -> Date? in
                let t = item.window.start
                return (t >= from && t < day.end) ? t : nil
            }
        )
        return candidates
            .filter { isHandoverInstant($0, in: enforcing, overlaps: overlaps) }
            .sorted()
            .map { instant in
                let label = instant == day.start
                    ? "midnight"
                    : Self.time(instant, calendar: calendar, formatter: formatter)
                return Handover(at: instant, time: label)
            }
    }

    /// True iff at least one enforcing schedule ends at `instant`, a distinct enforcing schedule
    /// starts at `instant`, and no enforcing schedule (or overlap period) spans strictly across it.
    private static func isHandoverInstant(
        _ instant: Date,
        in enforcing: [Occurrence],
        overlaps: [DateInterval]
    ) -> Bool {
        guard !overlaps.contains(where: { $0.start < instant && instant < $0.end }),
              !enforcing.contains(where: { $0.window.start < instant && instant < $0.window.end }) else {
            return false
        }
        let endingRules = Set(enforcing.lazy.filter { $0.window.end == instant }.map(\.rule))
        guard !endingRules.isEmpty else { return false }
        let startingRules = Set(enforcing.lazy.filter { $0.window.start == instant }.map(\.rule))
        guard !startingRules.isEmpty else { return false }
        return endingRules.contains { endRule in
            startingRules.contains { startRule in startRule != endRule }
        }
    }

    /// Split at real endpoints and count distinct schedules. A half-open end is never an
    /// overlap with a start at the same instant. Merge touching segments of equal intensity.
    private static func periods(for items: [Occurrence], from start: Date, to end: Date) -> [Period] {
        let boundaries = Set(items.flatMap { [max(start, $0.window.start), min(end, $0.window.end)] }).sorted()
        var result: [Period] = []
        for (a, b) in zip(boundaries, boundaries.dropFirst()) where b > a {
            let count = Set(items.lazy.filter { $0.window.start < b && $0.window.end > a }.map(\.rule)).count
            guard count > 0 else { continue }
            var first = a
            if let last = result.last, last.window.end == a, last.overlapping == (count > 1) {
                first = last.window.start
                result.removeLast()
            }
            result.append(.init(window: .init(start: first, end: b), overlapping: count > 1))
        }
        return result
    }

    private static func makeTimeFormatter(for locale: Locale, calendar: Calendar) -> DateFormatter? {
        guard !ScheduleDayBarMetrics.uses24HourClock(for: locale) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("jm")
        return formatter
    }

    private static func time(
        _ date: Date,
        calendar: Calendar,
        formatter: DateFormatter?,
        showZone: Bool = false
    ) -> String {
        let value: String
        if let formatter {
            value = formatter.string(from: date)
                .replacingOccurrences(of: "\u{202F}", with: " ")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
        } else {
            value = String(format: "%02d:%02d", calendar.component(.hour, from: date),
                           calendar.component(.minute, from: date))
        }
        guard showZone || isRepeatedHour(date, calendar: calendar) else { return value }
        let zone = calendar.timeZone.abbreviation(for: date) ?? calendar.timeZone.identifier
        return "\(value) \(zone)"
    }

    private static func isRepeatedHour(_ date: Date, calendar: Calendar) -> Bool {
        guard let day = calendar.dateInterval(of: .day, for: date), day.duration > 86_400 else { return false }
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let reference = day.start.addingTimeInterval(-1)
        let first = calendar.nextDate(after: reference, matching: components, matchingPolicy: .strict,
                                      repeatedTimePolicy: .first)
        let last = calendar.nextDate(after: reference, matching: components, matchingPolicy: .strict,
                                     repeatedTimePolicy: .last)
        return first != last
    }

    private static func range(
        _ window: DateInterval,
        calendar: Calendar,
        midnight: Date,
        formatter: DateFormatter?
    ) -> String {
        let zone = calendar.timeZone
        let change = zone.secondsFromGMT(for: window.start) != zone.secondsFromGMT(for: window.end)
        let start = time(window.start, calendar: calendar, formatter: formatter, showZone: change)
        let end = window.end == midnight ? "midnight" : time(window.end, calendar: calendar, formatter: formatter, showZone: change)
        return "\(start) – \(end)"
    }

    private static func label(
        for window: DateInterval,
        on day: DateInterval,
        calendar: Calendar,
        formatter: DateFormatter?
    ) -> String {
        if window.start < day.start {
            if window.end > day.end { return "All day · from yesterday" }
            let change = calendar.timeZone.secondsFromGMT(for: day.start) != calendar.timeZone.secondsFromGMT(for: window.end)
            let end = window.end == day.end ? "midnight" : time(window.end, calendar: calendar, formatter: formatter, showZone: change)
            return "Until \(end) · from yesterday"
        }
        let timing = range(window, calendar: calendar, midnight: day.end, formatter: formatter)
        return window.end > day.end ? "\(timing) next day" : timing
    }
}
