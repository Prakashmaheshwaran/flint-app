import Foundation

public enum InstagramAccess: Equatable, Sendable {
    case checking, required, unavailable, ready

    static func resolve(checked: Bool, authorized: Bool, available: Bool) -> Self {
        guard checked else { return .checking }
        guard authorized else { return .required }
        return available ? .ready : .unavailable
    }

    public var permitsSetup: Bool { self == .ready }
}

/// DeviceActivity delivers starts on device use *within* the interval. The
/// successor and its independent backup must both span a late return.
struct InstagramRegistration {
    static let limit = 20
    // Recurring day/night + three dated windows + successor and backup
    // while the exhausted meter is still live. The same peak applies at night.
    static let peak = 7
    struct Monitor: Equatable {
        let name: String
        let event: String?
        let interval: DateInterval? // nil for repeating local boundaries
        let daytime: Bool

        /// A second threshold on the *existing* meter costs no additional
        /// activity slot. If the extension dies after saving exhaustion, or
        /// every replacement fails, another minute of use wakes repair.
        /// Only the five-minute identity can ever start a cooldown.
        var eventMinutes: [String: Int] {
            guard let event else { return [:] }
            return [event: 5, event + ".repair": 6]
        }

        init(_ name: String, event: String? = nil, start: Date? = nil, end: Date? = nil, daytime: Bool = false) {
            self.name = name
            self.event = event
            self.daytime = daytime
            if let start, let end {
                interval = DateInterval(start: start, end: max(end, start.addingTimeInterval(900)))
            } else { interval = nil }
        }
    }

    struct Result {
        let night: Bool
        let meter: Bool
        let wake: Bool
        let ready: Bool
        let keep: Set<String>
        let canRetire: Bool
    }

    let night: Monitor
    let daytime: Monitor
    let meters: [Monitor]
    let backup: Monitor?
    let retry: Monitor?
    let retryReceipt: InstagramCycle.RetryReceipt?
    let successorWakes: Bool
    let owned: Set<String>
    let essentialMeters: Int
    let reservations: [Monitor]
    let priorCleanup: Set<String>

    init(_ cycle: InstagramCycle, calendar: Calendar, now: Date? = nil) {
        owned = cycle.owned
        priorCleanup = (cycle.cleanup ?? [])
            .intersection(cycle.owned)
            .subtracting(cycle.protectedNames)
            .union(cycle.reservations)
        reservations = cycle.reservations.map {
            Monitor($0, start: cycle.windows?.last?.day, end: cycle.windows?.last?.end)
        }
        // When the first meter is already tomorrow's, it alone covers
        // the next morning. Otherwise protect both today and tomorrow.
        essentialMeters = (cycle.windows?.first?.day ?? .distantPast) > (now ?? cycle.anchor.wall) ? 1 : 2
        night = Monitor(cycle.night)
        // A user can skip the entire dated horizon and every night callback.
        // This independent recurring start replenishes it on the next daytime use.
        daytime = Monitor(cycle.daytime, daytime: true)
        meters = (cycle.windows ?? []).map { Monitor($0.meter, event: $0.event, start: $0.start, end: $0.end) }
        guard let wake = cycle.wake, let period = InstagramCycle.occurrence(wake, calendar: calendar),
              let evening = calendar.date(bySettingHour: 22, minute: 30, second: 0, of: period.start) else {
            backup = nil
            retry = nil
            retryReceipt = nil
            successorWakes = false
            return
        }
        let start = Date(timeIntervalSince1970: ceil(wake.timeIntervalSince1970))
        let end = evening > wake ? evening : period.end
        successorWakes = meters.first?.interval?.start == start
        backup = Monitor(cycle.backup, start: start, end: end)
        // During the day a fresh event retries failed registrations without Flint.
        guard cycle.cooling, let suffix = cycle.retrySuffix, let anchor = cycle.effectiveRetryAnchor else {
            retry = nil
            retryReceipt = nil
            return
        }
        let receipt = InstagramCycle.RetryReceipt(owner: cycle.id, generation: cycle.generation, suffix: suffix)
        let lowerBound = min(period.start, start.addingTimeInterval(-InstagramCycle.cooldown))
        let candidateStart = Date(timeIntervalSince1970: ceil(anchor.timeIntervalSince1970) + 60)
        let retryStart = min(start, max(lowerBound, candidateStart))
        retry = Monitor(receipt.name, event: receipt.name + ".event", start: retryStart, end: end)
        retryReceipt = receipt
    }

    var required: Set<String> {
        var result = Set(meters.prefix(essentialMeters).map(\.name))
        result.formUnion([daytime.name, night.name])
        if let backup { result.insert(backup.name) }
        return result
    }

    var expected: Set<String> {
        Set(meters.map(\.name))
            .union([night.name, daytime.name])
            .union(reservations.map(\.name))
    }

    /// Check before reserving any state, then sample again after registration
    /// and immediately before publishing the prepared installation.
    func setup(inventory: () -> Set<String>, reserve: () -> Bool,
               ensure: (Monitor) -> Bool, prepare: () -> Bool,
               finish: (Bool) -> Bool, stop: (Set<String>) -> Void) -> Bool {
        let baseline = Set(meters.map(\.name)).union([night.name, daytime.name])
        let held = Set(reservations.map(\.name))
        let expected = baseline.union(held)
        func fits(_ current: Set<String>) -> Bool {
            expected.isSubset(of: current) && current.count <= Self.limit
        }
        let before = inventory()
        guard meters.count == 3, before.isDisjoint(with: expected),
              before.count <= Self.limit - Self.peak, reserve() else { return false }
        let result = install(ensure)
        // Hold the two spare slots with event-free future intervals through
        // the ledger commit. Counting free slots alone races other registrars.
        let ready = result.ready && result.keep == baseline && reservations.allSatisfy(ensure)
            && fits(inventory()) && prepare() && fits(inventory())
        let committed = finish(ready)
        if !committed || !ready {
            stop(expected.intersection(inventory()))
            return false
        }
        stop(held)
        return true
    }

    func retirements(_ result: Result, inventory: Set<String>) -> Set<String> {
        let candidates = inventory.intersection(owned).subtracting(result.keep).subtracting(required)
        if result.canRetire { return candidates }
        // A spent retry may be superseded while both expiry registrations
        // are still unavailable. Never discard the last recovery opportunity.
        if let retry, result.keep.contains(retry.name) {
            return candidates.filter { $0.hasPrefix(InstagramCycle.prefix + "retry.") }
        }
        return []
    }

    func install(_ ensure: (Monitor) -> Bool) -> Result {
        var keep = Set<String>()
        func attempt(_ item: Monitor) -> Bool {
            guard ensure(item) else { return false }
            keep.insert(item.name)
            return true
        }
        let primary = meters.first.map(attempt) ?? false
        let nightReady = attempt(night)
        let dayReady = attempt(daytime)
        let morning = meters.prefix(essentialMeters).dropFirst().map(attempt)
        let backupReady = backup.map(attempt) ?? false
        let wake = backup == nil || backupReady || (primary && successorWakes)
        if (!wake || !primary), let retry { _ = attempt(retry) }
        for item in meters.dropFirst(essentialMeters) { _ = attempt(item) }
        let safe = nightReady && dayReady && primary && wake
        return Result(night: nightReady, meter: primary, wake: wake,
                      ready: safe && !morning.contains(false) && (backup == nil || backupReady),
                      keep: keep, canRetire: safe)
    }

    /// The old callback is a recovery opportunity through installation, native
    /// shield readback, and durable acknowledgement. Interruption leaves it live.
    @discardableResult
    func replace(inventory: Set<String>, ensure: (Monitor) -> Bool,
                 project: (Result) -> Bool, commit: (Result) -> Bool,
                 stop: (Set<String>) -> Void) -> Bool {
        let pending = inventory.intersection(priorCleanup)
        if !pending.isEmpty { stop(pending) }
        var remaining = inventory.subtracting(pending)
        let deficit = max(0, remaining.union(required).count - Self.limit)
        let distant = meters.dropFirst(essentialMeters).reversed().map(\.name).filter(remaining.contains)
        let reclaimed = Set(distant.prefix(deficit))
        if !reclaimed.isEmpty { stop(reclaimed) }
        remaining.subtract(reclaimed)
        var stopped = Set<String>()
        var result = install(ensure)
        remaining.formUnion(result.keep)
        guard project(result), commit(result) else { return false }
        while true {
            let retired = retirements(result, inventory: remaining).subtracting(stopped)
            guard !retired.isEmpty else { return true }
            stop(retired)
            stopped.formUnion(retired)
            remaining.subtract(retired)
            // At five slots the verified successor is the expiry. Retire
            // the spent meter or superseded retry only after readback + commit,
            // then use released slots for backup, distant windows, and any
            // follow-up retirement revealed by the restored commit.
            guard !result.ready || !meters.allSatisfy({ result.keep.contains($0.name) }) else {
                return true
            }
            result = install(ensure)
            remaining.formUnion(result.keep)
            guard project(result), commit(result) else { return false }
        }
    }
}

#if canImport(DeviceActivity)
import DeviceActivity

extension InstagramRegistration {
    /// Builds a Gregorian UTC `DeviceActivitySchedule` for finite one-shot intervals so
    /// non-Gregorian system calendars and DST fall-back repeated hours never collapse
    /// (`nextInterval == nil`), fire 1h early, or drop `FlintRemovalGuard` ownership
    /// (`CORE-P1-1`, `REL-B4`).
    static func deviceActivitySchedule(for monitor: Monitor,
                                       calendar: Calendar = .current) -> DeviceActivitySchedule {
        if let interval = monitor.interval {
            let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            let gmt = TimeZone(secondsFromGMT: 0)!
            var utcGregorian = Calendar(identifier: .gregorian)
            utcGregorian.timeZone = gmt
            var startComponents = utcGregorian.dateComponents(fields, from: interval.start)
            var endComponents = utcGregorian.dateComponents(fields, from: interval.end)
            startComponents.calendar = utcGregorian
            endComponents.calendar = utcGregorian
            startComponents.timeZone = gmt
            endComponents.timeZone = gmt
            return .init(intervalStart: startComponents, intervalEnd: endComponents, repeats: false)
        } else if monitor.daytime {
            return .init(intervalStart: .init(hour: 11, minute: 0),
                         intervalEnd: .init(hour: 22, minute: 30), repeats: true)
        } else {
            return .init(intervalStart: .init(hour: 22, minute: 30),
                         intervalEnd: .init(hour: 11, minute: 0), repeats: true)
        }
    }
}
#endif
