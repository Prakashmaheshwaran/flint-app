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
        let ticks: [Double]

        var hasOverlap: Bool { !overlapTimes.isEmpty }
    }

    private struct Occurrence {
        let rule: String
        let name: String
        let window: DateInterval
        let once: Bool
    }

    let days: [Day]
    let pending: [String]
    let unresolved: [String]
    let location: String
    let startingAt: String
    var scheduledDays: Int { days.filter { !$0.entries.isEmpty }.count }
    var overlapDays: Int { days.filter(\.hasOverlap).count }

    init(rules: [FlintScheduleRule], timeline: ScheduleTimeline, locale: Locale = .autoupdatingCurrent) {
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
            let windows = [projection.current].compactMap { $0 } + projection.upcoming
            for window in windows where window.end > now {
                planned.append(.init(rule: rule.id, name: name, window: window, once: rule.oneShot != nil))
            }
        }
        pending = deferred
        unresolved = unknown
        planned.sort { lhs, rhs in
            if lhs.window.start != rhs.window.start { return lhs.window.start < rhs.window.start }
            if lhs.window.end != rhs.window.end { return lhs.window.end < rhs.window.end }
            return lhs.rule < rhs.rule
        }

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
            let periods = Self.periods(for: visible, from: from, to: day.end)
            let overlaps = periods.filter(\.overlapping).map(\.window)
            let entries = visible.map { item in
                let crosses = overlaps.contains { item.window.start < $0.end && item.window.end > $0.start }
                return Entry(id: .init(rule: item.rule, start: item.window.start), name: item.name,
                    time: Self.label(for: item.window, on: day, calendar: calendar, formatter: timeFormatter),
                    once: item.once, overlaps: crosses)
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
                              ticks: ticks))
            cursor = day.end
        }
        days = result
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
