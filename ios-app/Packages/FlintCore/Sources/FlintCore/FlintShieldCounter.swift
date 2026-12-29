import Foundation

/// Readability state of the local aggregate shield counter.
/// Never conflates unreadable or corrupt storage with a valid zero count.
public enum FlintShieldCounterAvailability: Equatable, Sendable {
    /// Storage is readable (including a valid zero count when no shields have been recorded yet).
    case value
    /// App Group storage is unavailable or the persisted payload is corrupt/unsupported.
    case unavailable
}

/// Strictly aggregate, local-only daily shield-shown counter payload (`flint.shieldCounter.v1`).
///
/// Privacy invariants:
/// - Contains ONLY `version` and local calendar day keys (`"YYYY-MM-DD"`) mapped to non-negative integers.
/// - Zero app names, bundle IDs, domains, Screen Time tokens, timestamps, or rule IDs.
/// - Bounded to a rolling 90-day retention window (`<= 90` keys).
public struct FlintShieldCounterSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let retentionDays = 90

    public var version: Int
    /// Local calendar day keys (`"YYYY-MM-DD"`) mapped to aggregate shield-shown counts.
    public var countsByDay: [String: Int]

    public init(version: Int = Self.currentVersion, countsByDay: [String: Int] = [:]) {
        self.version = version
        self.countsByDay = countsByDay
    }
}

/// Read-only projection of local shield counts for Insights (`Today` and `Last 7 days`).
public struct FlintShieldCounterSummary: Equatable, Sendable {
    public let availability: FlintShieldCounterAvailability
    public let todayCount: Int
    public let last7DaysCount: Int

    public init(availability: FlintShieldCounterAvailability, todayCount: Int, last7DaysCount: Int) {
        self.availability = availability
        self.todayCount = todayCount
        self.last7DaysCount = last7DaysCount
    }

    public static let unavailable = FlintShieldCounterSummary(
        availability: .unavailable,
        todayCount: 0,
        last7DaysCount: 0
    )

    public static let zero = FlintShieldCounterSummary(
        availability: .value,
        todayCount: 0,
        last7DaysCount: 0
    )
}

/// In-process monotonic debounce preventing rapid OS `ShieldConfigurationDataSource` re-renders
/// from double-counting the same shield presentation.
public final class FlintShieldCounterDebounce: @unchecked Sendable {
    public static let defaultInterval: TimeInterval = 3.0

    private let lock = NSLock()
    private let minimumInterval: TimeInterval
    private var lastRecordedUptime: TimeInterval?

    public init(minimumInterval: TimeInterval = defaultInterval) {
        self.minimumInterval = minimumInterval
    }

    /// Returns `true` and updates `lastRecordedUptime` when `uptime` is at least
    /// `minimumInterval` seconds after the previous accepted call (or on the first call).
    public func shouldRecord(at uptime: TimeInterval) -> Bool {
        guard uptime.isFinite, uptime >= 0 else { return false }
        lock.lock()
        defer { lock.unlock() }
        if let last = lastRecordedUptime {
            let elapsed = uptime - last
            if elapsed >= 0 && elapsed < minimumInterval {
                return false
            }
        }
        lastRecordedUptime = uptime
        return true
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        lastRecordedUptime = nil
    }
}

/// Best-effort, non-blocking local store for aggregate daily shield-shown counts.
///
/// Uses an isolated App Group `UserDefaults` key (`"flint.shieldCounter.v1"`) so it never touches
/// `FlintProtectionLedger`, `FlintOpenCreditLedger`, `FlintHistoryStore`, or any cross-process
/// file lock. Storage errors or corruption fail silently on write (never delaying or weakening
/// shield presentation) and fail honestly to `.unavailable` on read.
public final class FlintShieldCounterStore {
    public static let storageKey = "flint.shieldCounter.v1"
    public static let shared = FlintShieldCounterStore()

    private let storeLock = NSLock()
    private let defaultsProvider: () -> UserDefaults?
    private let debounce: FlintShieldCounterDebounce
    private let calendarProvider: () -> Calendar
    private let clock: () -> Date
    private let uptimeProvider: () -> TimeInterval

    public init(
        defaults: @escaping () -> UserDefaults? = { .flintGroup },
        debounce: FlintShieldCounterDebounce = FlintShieldCounterDebounce(),
        calendar: @escaping () -> Calendar = { .current },
        now: @escaping () -> Date = Date.init,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.defaultsProvider = defaults
        self.debounce = debounce
        self.calendarProvider = calendar
        self.clock = now
        self.uptimeProvider = uptime
    }

    /// Best-effort, strictly non-throwing increment for `ShieldConfigurationExtension`.
    /// Debounced in-process to at most once every 3.0s of `systemUptime`.
    /// Never overwrites corrupt bytes or throws if storage is unavailable.
    @discardableResult
    public func recordBestEffort(now: Date? = nil, uptime: TimeInterval? = nil) -> Bool {
        let resolvedUptime = uptime ?? uptimeProvider()
        guard debounce.shouldRecord(at: resolvedUptime) else { return false }

        storeLock.lock()
        defer { storeLock.unlock() }

        guard let defaults = defaultsProvider() else { return false }
        guard case var .value(snapshot) = readValidatedSnapshot(from: defaults) else {
            return false
        }

        let resolvedNow = now ?? clock()
        let gregorian = Self.gregorianCalendar(matching: calendarProvider())
        let todayKey = Self.dayKey(for: resolvedNow, calendar: gregorian)

        snapshot.countsByDay = Self.pruned(snapshot.countsByDay, relativeTo: resolvedNow, calendar: gregorian)
        let existing = snapshot.countsByDay[todayKey] ?? 0
        snapshot.countsByDay[todayKey] = existing < Int.max ? existing + 1 : Int.max
        snapshot.countsByDay = Self.pruned(snapshot.countsByDay, relativeTo: resolvedNow, calendar: gregorian)
        snapshot.version = FlintShieldCounterSnapshot.currentVersion

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let encoded = try? encoder.encode(snapshot) else { return false }
        defaults.set(encoded, forKey: Self.storageKey)
        return true
    }

    /// Read-only summary of aggregate shield counts for Today and the last 7 calendar days
    /// (inclusive of today and the prior 6 local calendar days).
    public func summary(now: Date? = nil, calendar: Calendar? = nil) -> FlintShieldCounterSummary {
        storeLock.lock()
        defer { storeLock.unlock() }

        guard let defaults = defaultsProvider() else { return .unavailable }
        guard case let .value(snapshot) = readValidatedSnapshot(from: defaults) else {
            return .unavailable
        }

        let resolvedNow = now ?? clock()
        let gregorian = Self.gregorianCalendar(matching: calendar ?? calendarProvider())
        let prunedCounts = Self.pruned(snapshot.countsByDay, relativeTo: resolvedNow, calendar: gregorian)
        let todayStart = gregorian.startOfDay(for: resolvedNow)
        let todayKey = Self.dayKey(for: todayStart, calendar: gregorian)
        let todayCount = prunedCounts[todayKey] ?? 0

        var sevenDayTotal = 0
        for offset in -6...0 {
            guard let day = gregorian.date(byAdding: .day, value: offset, to: todayStart) else { continue }
            let key = Self.dayKey(for: day, calendar: gregorian)
            let value = prunedCounts[key] ?? 0
            let (sum, overflow) = sevenDayTotal.addingReportingOverflow(value)
            sevenDayTotal = overflow ? Int.max : sum
        }

        return FlintShieldCounterSummary(
            availability: .value,
            todayCount: todayCount,
            last7DaysCount: sevenDayTotal
        )
    }

    /// Clears all persisted local shield counts (including any corrupt payload) and resets debounce.
    @discardableResult
    public func clear() -> Bool {
        storeLock.lock()
        defer { storeLock.unlock() }
        debounce.reset()
        guard let defaults = defaultsProvider() else { return false }
        defaults.removeObject(forKey: Self.storageKey)
        return true
    }

    /// Pure local POSIX Gregorian day key (`"YYYY-MM-DD"`).
    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let gregorian = gregorianCalendar(matching: calendar)
        let components = gregorian.dateComponents([.year, .month, .day], from: date)
        let year = max(0, components.year ?? 1970)
        let month = max(1, components.month ?? 1)
        let day = max(1, components.day ?? 1)
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// Prunes entries strictly older than `today - (retentionDays - 1)` (90-day rolling window),
    /// guards against far-future wall-clock jumps wiping local history in one write, drops bogus
    /// far-future keys once the clock returns, and guarantees at most `retentionDays` keys remain.
    public static func pruned(
        _ countsByDay: [String: Int],
        relativeTo now: Date,
        calendar: Calendar = .current
    ) -> [String: Int] {
        let gregorian = gregorianCalendar(matching: calendar)
        let todayStart = gregorian.startOfDay(for: now)
        let retention = FlintShieldCounterSnapshot.retentionDays
        guard let normalCutoffDate = gregorian.date(byAdding: .day, value: -(retention - 1), to: todayStart),
              let maxFutureDate = gregorian.date(byAdding: .day, value: 2, to: todayStart) else {
            return [:]
        }
        let todayKey = dayKey(for: todayStart, calendar: gregorian)
        let normalCutoffKey = dayKey(for: normalCutoffDate, calendar: gregorian)
        let maxFutureKey = dayKey(for: maxFutureDate, calendar: gregorian)

        let validEntries = countsByDay.filter { key, value in
            value >= 0 && isValidDayKey(key)
        }
        // If wall time jumped >= retentionDays ahead of every recorded prior day key, anchor
        // the pruning cutoff to the latest existing prior key so a brief forward clock jump cannot
        // permanently wipe up to 90 days of local counts (even across the post-increment prune).
        let effectiveCutoffKey: String
        if let maxPriorKey = validEntries.keys.filter({ $0 < todayKey }).max(),
           maxPriorKey < normalCutoffKey,
           let maxPriorDate = date(fromDayKey: maxPriorKey, calendar: gregorian),
           let anchoredCutoff = gregorian.date(byAdding: .day, value: -(retention - 1), to: maxPriorDate) {
            effectiveCutoffKey = dayKey(for: anchoredCutoff, calendar: gregorian)
        } else {
            effectiveCutoffKey = normalCutoffKey
        }

        var filtered = validEntries.filter { key, _ in
            key >= effectiveCutoffKey && key <= maxFutureKey
        }
        if filtered.count > retention {
            let pastOrToday = filtered.keys.filter { $0 <= todayKey }.sorted().suffix(retention)
            var kept = Set(pastOrToday)
            if kept.count < retention {
                let future = filtered.keys.filter { $0 > todayKey }.sorted().prefix(retention - kept.count)
                kept.formUnion(future)
            }
            filtered = filtered.filter { kept.contains($0.key) }
        }
        return filtered
    }

    // MARK: - Validation Helpers

    private enum ReadResult {
        case value(FlintShieldCounterSnapshot)
        case unavailable
    }

    private func readValidatedSnapshot(from defaults: UserDefaults) -> ReadResult {
        guard let rawObject = defaults.object(forKey: Self.storageKey) else {
            return .value(FlintShieldCounterSnapshot())
        }
        guard let data = rawObject as? Data else {
            return .unavailable
        }
        guard let jsonObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(jsonObject.keys).isSubset(of: ["version", "countsByDay"]),
              let snapshot = try? JSONDecoder().decode(FlintShieldCounterSnapshot.self, from: data),
              snapshot.version == FlintShieldCounterSnapshot.currentVersion else {
            return .unavailable
        }
        for (key, value) in snapshot.countsByDay {
            guard value >= 0, Self.isValidDayKey(key) else {
                return .unavailable
            }
        }
        return .value(snapshot)
    }

    private static func gregorianCalendar(matching calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        gregorian.locale = Locale(identifier: "en_US_POSIX")
        return gregorian
    }

    private static func date(fromDayKey key: String, calendar: Calendar) -> Date? {
        let bytes = Array(key.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
        func digit(_ index: Int) -> Int? {
            let b = bytes[index]
            guard b >= 48 && b <= 57 else { return nil }
            return Int(b - 48)
        }
        guard let y0 = digit(0), let y1 = digit(1), let y2 = digit(2), let y3 = digit(3),
              let m0 = digit(5), let m1 = digit(6),
              let d0 = digit(8), let d1 = digit(9) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        comps.month = m0 * 10 + m1
        comps.day = d0 * 10 + d1
        return calendar.date(from: comps)
    }

    static func isValidDayKey(_ key: String) -> Bool {
        let bytes = Array(key.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return false }
        func digit(_ index: Int) -> Int? {
            let b = bytes[index]
            guard b >= 48 && b <= 57 else { return nil }
            return Int(b - 48)
        }
        guard let y0 = digit(0), let y1 = digit(1), let y2 = digit(2), let y3 = digit(3),
              let m0 = digit(5), let m1 = digit(6),
              let d0 = digit(8), let d1 = digit(9) else {
            return false
        }
        let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        let month = m0 * 10 + m1
        let day = d0 * 10 + d1
        guard year >= 1970, (1...12).contains(month), (1...31).contains(day) else { return false }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var comps = DateComponents()
        comps.calendar = utc
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = utc.date(from: comps) else { return false }
        let check = utc.dateComponents([.year, .month, .day], from: date)
        return check.year == year && check.month == month && check.day == day
    }
}
