import Foundation
#if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)

/// Read-only dates for the host. A planned interval does not establish that iOS applied a shield.
/// No application names or Screen Time selections are carried by this value.
public struct FlintScheduleProjection: Equatable, Sendable {
    public let current: DateInterval?
    public let upcoming: [DateInterval]
    public let finished: Bool
    public let unresolved: Bool

    public var next: DateInterval? { upcoming.first }
    public var nextBoundary: Date? { current?.end ?? next?.start }
}

extension FlintScheduleRule {
    /// Use one sample of the rule clock for every endpoint. Keep any frozen commitment in
    /// preference to an edited template. A queued change makes later repetitions uncertain.
    public func displaySchedule(at now: Date, clock: FlintClock = .system) -> FlintScheduleProjection {
        var sample = clock
        sample.now = { now }
        if protection?.timeAnchor != nil {
            let monotonic = clock.monotonic()
            let boot = clock.bootSessionID()
            sample.monotonic = { monotonic }
            sample.bootSessionID = { boot }
        }
        let timeline = FlintRuleOccurrenceClock.date(for: self, clock: sample)
        func displayed(_ window: FlintRuleWindow) -> DateInterval {
            let projected = FlintRuleOccurrenceClock.display(window, for: self, clock: sample)
            return DateInterval(start: projected.start, end: projected.end)
        }
        let current = occurrence(at: now, clock: sample).map(displayed)
        let finished = oneShot.map { current == nil && timeline >= $0.end } ?? false
        guard enabled, !finished, protection?.queuedChange == nil else {
            return .init(current: current, upcoming: [], finished: finished, unresolved: false)
        }
        if let oneShot {
            guard oneShot.end > oneShot.start else {
                return .init(current: current, upcoming: [], finished: false, unresolved: true)
            }
            let upcoming = current == nil && oneShot.start > timeline ? [displayed(oneShot)] : []
            return .init(current: current, upcoming: upcoming, finished: false, unresolved: false)
        }
        guard let windows = FlintScheduleWindow.resolve(schedule, at: timeline, calendar: ruleCalendar) else {
            return .init(current: current, upcoming: [], finished: false, unresolved: true)
        }
        let upcoming = windows.upcoming.compactMap { window -> DateInterval? in
            let interval = displayed(.init(start: window.start, end: window.end))
            if let current, interval.start < current.end { return nil }
            return interval
        }
        return .init(current: current, upcoming: upcoming, finished: false, unresolved: false)
    }
}
#endif
