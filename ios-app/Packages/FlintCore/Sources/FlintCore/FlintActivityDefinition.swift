import Foundation
#if canImport(DeviceActivity) && canImport(ManagedSettings)
import DeviceActivity
import ManagedSettings

/// Compare only fields Flint sets. OS round-trips may add calendars/time zones, explicit zero
/// seconds, or normalize a minute threshold into hours. No opaque framework equality required.
struct FlintActivityDefinition: Codable, Equatable {
    struct Endpoint: Codable, Equatable {
        var era: Int?
        var year: Int?
        var month: Int?
        var day: Int?
        var weekOfYear: Int?
        var weekOfMonth: Int?
        var weekday: Int?
        var weekdayOrdinal: Int?
        var quarter: Int?
        var yearForWeekOfYear: Int?
        var timeOfDaySeconds: Int
        var timeZoneID: String?

        init(_ components: DateComponents) {
            era = (components.era == 1) ? nil : components.era
            year = components.year
            month = components.month
            day = components.day
            weekOfYear = components.weekOfYear
            weekOfMonth = components.weekOfMonth
            weekday = components.weekday
            weekdayOrdinal = components.weekdayOrdinal
            quarter = components.quarter
            yearForWeekOfYear = components.yearForWeekOfYear
            timeOfDaySeconds = FlintActivityDefinition.timeOfDaySeconds(components) ?? -1
            timeZoneID = components.timeZone?.identifier
        }

        func matchesNative(_ actual: DateComponents) -> Bool {
            let actualEra = (actual.era == 1) ? nil : actual.era
            guard era == actualEra,
                  year == actual.year,
                  month == actual.month,
                  day == actual.day,
                  weekOfYear == actual.weekOfYear,
                  weekOfMonth == actual.weekOfMonth,
                  weekday == actual.weekday,
                  weekdayOrdinal == actual.weekdayOrdinal,
                  quarter == actual.quarter,
                  yearForWeekOfYear == actual.yearForWeekOfYear,
                  (actual.nanosecond ?? 0) == 0,
                  timeOfDaySeconds >= 0,
                  let actualTime = FlintActivityDefinition.timeOfDaySeconds(actual),
                  actualTime == timeOfDaySeconds else {
                return false
            }
            if let timeZoneID, let actualTimeZoneID = actual.timeZone?.identifier {
                return actualTimeZoneID == timeZoneID
            }
            return true
        }
    }

    struct Event: Codable, Equatable {
        var applications: Set<ApplicationToken>
        var categories: Set<ActivityCategoryToken>
        var webDomains: Set<WebDomainToken>
        var seconds: Int
        var includesPastActivity: Bool?
    }
    var start: Endpoint
    var end: Endpoint
    var repeats: Bool
    var warning: Int
    var events: [String: Event]

    init(schedule: DeviceActivitySchedule, events: [DeviceActivityEvent.Name: DeviceActivityEvent]) {
        start = Endpoint(schedule.intervalStart)
        end = Endpoint(schedule.intervalEnd)
        repeats = schedule.repeats
        warning = Self.durationSeconds(schedule.warningTime ?? DateComponents()) ?? -1
        self.events = Self.normalizedEvents(events)
    }

    /// Compares a live OS `DeviceActivitySchedule` and events against this expected definition,
    /// preserving full calendar date fields (`year`, `month`, `day`, `weekday`, time-of-day) and
    /// explicit `timeZone?.identifier` while tolerating OS-added metadata when unspecified.
    func matchesNative(schedule: DeviceActivitySchedule,
                       events liveEvents: [DeviceActivityEvent.Name: DeviceActivityEvent]) -> Bool {
        guard repeats == schedule.repeats,
              start.matchesNative(schedule.intervalStart),
              end.matchesNative(schedule.intervalEnd),
              warning >= 0,
              let liveWarning = Self.durationSeconds(schedule.warningTime ?? DateComponents()),
              liveWarning == warning else {
            return false
        }
        return matchesLiveEvents(liveEvents)
    }

    static func normalizedEvents(_ events: [DeviceActivityEvent.Name: DeviceActivityEvent]) -> [String: Event] {
        Dictionary(uniqueKeysWithValues: events.map { name, event in
            let includesPastActivity: Bool?
            if #available(iOS 17.4, *) {
                includesPastActivity = event.includesPastActivity
            } else {
                includesPastActivity = nil
            }
            return (name.rawValue, Event(
                applications: event.applications,
                categories: event.categories,
                webDomains: event.webDomains,
                seconds: Self.eventSeconds(event.threshold) ?? -1,
                includesPastActivity: includesPastActivity
            ))
        })
    }

    /// Verifies live `DeviceActivityCenter.events(for:)` identity against this definition,
    /// tolerating benign OS threshold normalization (e.g. 1h vs 60m) while rejecting missing,
    /// substituted, wrong-budget, wrong-selection, invalid-component, or `includesPastActivity`
    /// mismatches.
    func matchesLiveEvents(_ liveEvents: [DeviceActivityEvent.Name: DeviceActivityEvent]) -> Bool {
        let live = Self.normalizedEvents(liveEvents)
        guard events.values.allSatisfy({ $0.seconds >= 0 }),
              live.values.allSatisfy({ $0.seconds >= 0 }) else {
            return false
        }
        return live == events
    }

    /// Compares two `DeviceActivitySchedule` values with iOS round-trip normalization.
    /// Tolerates OS-added `calendar`, `timeZone`, `isLeapMonth`, Gregorian `era` nil-vs-1,
    /// explicit `second: 0`, and normalized `warningTime` durations, while strictly preserving
    /// `repeats`, date fields (`year`, `month`, `day`, `weekOfYear`, `weekOfMonth`, `weekday`),
    /// and rejecting negative component cancellation or integer overflow.
    static func schedulesMatch(_ actual: DeviceActivitySchedule, _ expected: DeviceActivitySchedule) -> Bool {
        guard actual.repeats == expected.repeats,
              scheduleComponentsMatch(actual.intervalStart, expected.intervalStart),
              scheduleComponentsMatch(actual.intervalEnd, expected.intervalEnd) else {
            return false
        }
        switch (actual.warningTime, expected.warningTime) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            guard let lhsSeconds = durationSeconds(lhs), let rhsSeconds = durationSeconds(rhs) else {
                return false
            }
            return lhsSeconds == rhsSeconds
        default:
            return false
        }
    }

    static func thresholdsMatch(_ actual: DateComponents, _ expected: DateComponents) -> Bool {
        guard let lhs = durationSeconds(actual), let rhs = durationSeconds(expected) else { return false }
        return lhs == rhs
    }

    private static func scheduleComponentsMatch(_ lhs: DateComponents, _ rhs: DateComponents) -> Bool {
        guard (lhs.era ?? 1) == (rhs.era ?? 1),
              lhs.year == rhs.year,
              lhs.month == rhs.month,
              lhs.day == rhs.day,
              lhs.weekOfYear == rhs.weekOfYear,
              lhs.weekOfMonth == rhs.weekOfMonth,
              lhs.weekday == rhs.weekday,
              lhs.weekdayOrdinal == rhs.weekdayOrdinal,
              lhs.quarter == rhs.quarter,
              lhs.yearForWeekOfYear == rhs.yearForWeekOfYear,
              (lhs.nanosecond ?? 0) == (rhs.nanosecond ?? 0) else {
            return false
        }
        guard let lhsTime = timeOfDaySeconds(lhs), let rhsTime = timeOfDaySeconds(rhs) else {
            return false
        }
        if let lhsTZ = lhs.timeZone, let rhsTZ = rhs.timeZone, lhsTZ.identifier != rhsTZ.identifier {
            return false
        }
        return lhsTime == rhsTime
    }

    private static func timeOfDaySeconds(_ components: DateComponents) -> Int? {
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let second = components.second ?? 0
        guard hour >= 0, minute >= 0, second >= 0 else { return nil }
        let h = hour.multipliedReportingOverflow(by: 3_600)
        let m = minute.multipliedReportingOverflow(by: 60)
        guard !h.overflow, !m.overflow else { return nil }
        let hm = h.partialValue.addingReportingOverflow(m.partialValue)
        guard !hm.overflow else { return nil }
        let total = hm.partialValue.addingReportingOverflow(second)
        guard !total.overflow else { return nil }
        return total.partialValue
    }

    private static func eventSeconds(_ components: DateComponents) -> Int? {
        durationSeconds(components)
    }

    private static func durationSeconds(_ components: DateComponents) -> Int? {
        guard (components.era ?? 0) == 0,
              (components.year ?? 0) == 0,
              (components.month ?? 0) == 0,
              (components.weekOfYear ?? 0) == 0,
              (components.weekOfMonth ?? 0) == 0,
              (components.weekday ?? 0) == 0,
              (components.weekdayOrdinal ?? 0) == 0,
              (components.quarter ?? 0) == 0,
              (components.yearForWeekOfYear ?? 0) == 0,
              (components.nanosecond ?? 0) == 0 else {
            return nil
        }
        let day = components.day ?? 0
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let second = components.second ?? 0
        guard day >= 0, hour >= 0, minute >= 0, second >= 0 else { return nil }
        let d = day.multipliedReportingOverflow(by: 86_400)
        let h = hour.multipliedReportingOverflow(by: 3_600)
        let m = minute.multipliedReportingOverflow(by: 60)
        guard !d.overflow, !h.overflow, !m.overflow else { return nil }
        let dh = d.partialValue.addingReportingOverflow(h.partialValue)
        guard !dh.overflow else { return nil }
        let dhm = dh.partialValue.addingReportingOverflow(m.partialValue)
        guard !dhm.overflow else { return nil }
        let total = dhm.partialValue.addingReportingOverflow(second)
        guard !total.overflow else { return nil }
        return total.partialValue
    }

    private static let key = "flint.protection.activityDefinitions.v2"
    static func load(from defaults: UserDefaults?) -> [String: Self] {
        guard let defaults else { return [:] }
        let raw: Any?
        if defaults.usesRuleIndex {
            raw = defaults.ruleObject(key)
        } else {
            _ = defaults.flintSynchronize()
            raw = defaults.object(forKey: key)
        }
        guard let data = raw as? Data else { return [:] }
        return (try? JSONDecoder().decode([String: Self].self, from: data)) ?? [:]
    }
    static func save(_ definitions: [String: Self], to defaults: UserDefaults?) {
        guard let defaults, let data = try? JSONEncoder().encode(definitions) else { return }
        if defaults.usesRuleIndex {
            _ = defaults.commitRuleValues([key: data])
        } else {
            defaults.set(data, forKey: key)
            defaults.flintSynchronize()
        }
    }
}
#endif
