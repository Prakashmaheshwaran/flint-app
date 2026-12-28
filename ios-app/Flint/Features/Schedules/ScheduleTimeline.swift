import Foundation
import FlintCore

/// Sample each rule once per refresh, shared by the cards, summaries and the next wake-up.
/// The device calendar decides which dates are today. Each rule owns its saved time zone.
struct ScheduleTimeline {
    private let byID: [String: FlintScheduleProjection]
    let now: Date
    let calendar: Calendar

    init(rules: [FlintScheduleRule] = [], at now: Date = Date(), calendar: Calendar = .current,
         clock: FlintClock = .system) {
        self.now = now
        self.calendar = calendar
        var projections: [String: FlintScheduleProjection] = [:]
        for rule in rules {
            projections[rule.id] = rule.displaySchedule(at: now, clock: clock)
        }
        byID = projections
    }

    subscript(_ rule: FlintScheduleRule) -> FlintScheduleProjection? { byID[rule.id] }

    func current(in rules: [FlintScheduleRule]) -> FlintScheduleRule? {
        rules.first { self[$0]?.current != nil }
    }

    func upcomingToday(in rules: [FlintScheduleRule]) -> [FlintScheduleRule] {
        rules.compactMap { rule -> (FlintScheduleRule, Date)? in
            guard let start = self[rule]?.next?.start, start > now,
                  calendar.isDate(start, inSameDayAs: now) else { return nil }
            return (rule, start)
        }
        .sorted { left, right in
            left.1 == right.1 ? left.0.id < right.0.id : left.1 < right.1
        }
        .map(\.0)
    }

    var deadlines: [Date] {
        byID.values.compactMap(\.nextBoundary).filter { $0 > now }.sorted()
    }

    func needsRefresh(at date: Date) -> Bool {
        date < now || !calendar.isDate(now, inSameDayAs: date) || deadlines.contains { $0 <= date }
    }

    func progress(for rule: FlintScheduleRule, at date: Date) -> Double {
        guard let window = self[rule]?.current, window.duration > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(window.start) / window.duration))
    }
}

enum FlintTodaySchedule {
    static func current(in rules: [FlintScheduleRule], at date: Date,
                        clock: FlintClock = .system) -> FlintScheduleRule? {
        rules.first { $0.currentOccurrence(at: date, clock: clock) != nil }
    }

    static func next(in rules: [FlintScheduleRule], at date: Date,
                     clock: FlintClock = .system) -> FlintScheduleRule? {
        ScheduleTimeline(rules: rules, at: date, calendar: clock.calendar(), clock: clock)
            .upcomingToday(in: rules).first
    }

    static func clock(_ hour: Int, _ minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }
}

extension FlintScheduleRule {
    func endsAtToday(now: Date = Date(), clock: FlintClock = .system) -> Date? {
        currentOccurrence(at: now, clock: clock)?.end
    }
}
