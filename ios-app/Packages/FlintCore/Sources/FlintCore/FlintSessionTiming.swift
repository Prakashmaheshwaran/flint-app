import Foundation
import Darwin

// MARK: - Auto-clear plan

/// How a timed session's out-of-app teardown is registered with `DeviceActivityCenter`: the
/// non-repeating interval's wall-clock endpoints and, for short sessions, the end warning.
///
/// `DeviceActivitySchedule` rejects intervals under 15 minutes, yet Flint offers 5- and
/// 10-minute sessions. A session of N < 15 minutes registers a padded 15-minute interval with
/// `warningTime = 15 − N` minutes, so iOS's `intervalWillEndWarning` arrives at N minutes and
/// the monitor ends the session there. If a device never delivers that warning, the padded
/// interval's end still ends the session at 15 minutes — protection is never dropped early.
/// Device behaviour is unverified; lane B's physical-device acceptance checklist records the
/// check, and `.floor` is the honest fallback (refuse sessions under 15 minutes).
///
/// Pure value math so every boundary is unit-tested without Screen Time.
public struct FlintSessionAutoClearPlan: Equatable, Sendable {
    public enum ShortSessionStrategy: Equatable, Sendable {
        /// Pad to 15 minutes and end on `intervalWillEndWarning` (the shipped default).
        case endWarning
        /// Refuse sessions shorter than 15 minutes.
        case floor
    }

    public static let shortSessionStrategy: ShortSessionStrategy = .endWarning

    /// DeviceActivity's minimum interval length.
    public static let minimumInterval: TimeInterval = 15 * 60
    /// Shortest timed session Flint arms.
    public static let minimumDuration: TimeInterval = 60
    /// Longest timed session: the interval is wall-clock hour/minute/second components without
    /// a date, so a span of a day or more would wrap onto the wrong end.
    public static let maximumDuration: TimeInterval = 23 * 3600 + 59 * 60

    public let intervalStart: DateComponents
    public let intervalEnd: DateComponents
    /// Set only when the session is shorter than `minimumInterval`.
    public let warningTime: DateComponents?
    public let timeZoneIdentifier: String
    /// Seconds from GMT at the session's end in `timeZoneIdentifier`.
    public let utcOffsetAtEnd: Int

    public var usesEndWarning: Bool { warningTime != nil }
    /// `true` when `make` upgraded a DST-ambiguous local span to explicit Gregorian UTC date
    /// components so `DeviceActivitySchedule` never wraps or delays auto-clear across DST.
    public var usesExplicitUTCDates: Bool {
        intervalStart.year != nil && intervalEnd.year != nil
    }

    public enum Issue: Equatable, Sendable {
        case tooShort
        case tooLong
    }

    /// Wall-clock span between `start` and `end` in `calendar.timeZone`, accounting for any DST
    /// UTC-offset transition between the two instants.
    public static func wallClockSpan(from start: Date, to end: Date, in calendar: Calendar) -> TimeInterval {
        let realSpan = end.timeIntervalSince(start)
        let offsetStart = calendar.timeZone.secondsFromGMT(for: start)
        let offsetEnd = calendar.timeZone.secondsFromGMT(for: end)
        return realSpan + TimeInterval(offsetEnd - offsetStart)
    }

    /// Whether `start -> end` crosses a DST fall-back transition and lands on the exact same
    /// local wall-clock time (`wallClockSpan == 0` with `offsetEnd < offsetStart` and `end > start`).
    public static func isFallBackZeroWallSpan(from start: Date, to end: Date, in calendar: Calendar) -> Bool {
        let offsetStart = calendar.timeZone.secondsFromGMT(for: start)
        let offsetEnd = calendar.timeZone.secondsFromGMT(for: end)
        guard offsetEnd < offsetStart else { return false }
        let realSpan = end.timeIntervalSince(start)
        guard realSpan.isFinite, realSpan > 0 else { return false }
        return abs(wallClockSpan(from: start, to: end, in: calendar)) < 1e-6
    }

    /// Exact largest whole-minute duration (`0...1439`) starting at `start` in `calendar` whose
    /// real span and local wall-clock span both stay within `maximumDuration` (`23h 59m`).
    public static func maximumDurationMinutes(startingAt start: Date, in calendar: Calendar) -> Int {
        let maxMinutes = Int(maximumDuration / 60)
        for minutes in stride(from: maxMinutes, through: 0, by: -1) {
            let candidateEnd = start.addingTimeInterval(TimeInterval(minutes) * 60)
            let realSpan = candidateEnd.timeIntervalSince(start)
            let wallSpan = wallClockSpan(from: start, to: candidateEnd, in: calendar)
            if realSpan.isFinite, wallSpan.isFinite,
               realSpan <= maximumDuration,
               wallSpan <= maximumDuration {
                return minutes
            }
        }
        return 0
    }

    /// Validates a requested timed duration against the strategy in force.
    public static func issue(
        forDuration duration: TimeInterval,
        strategy: ShortSessionStrategy = shortSessionStrategy
    ) -> Issue? {
        let floor = strategy == .floor ? minimumInterval : minimumDuration
        if duration < floor { return .tooShort }
        if duration > maximumDuration { return .tooLong }
        return nil
    }

    /// Calendar- and DST-aware validation for a finite `[start, end]` auto-clear span.
    /// Enforces both the real duration bounds (`issue(forDuration:)`) and the `23h 59m`
    /// local wall-clock cap (preventing spring-forward spans like `00:30 EST -> 01:00 EDT`
    /// from wrapping past `23h 59m`).
    public static func issue(
        from start: Date,
        to end: Date,
        calendar: Calendar,
        strategy: ShortSessionStrategy = shortSessionStrategy
    ) -> Issue? {
        let realSpan = end.timeIntervalSince(start)
        guard realSpan.isFinite else { return .tooLong }
        if let realIssue = issue(forDuration: realSpan, strategy: strategy) {
            return realIssue
        }
        let wallSpan = wallClockSpan(from: start, to: end, in: calendar)
        guard wallSpan.isFinite else { return .tooLong }
        if wallSpan > maximumDuration { return .tooLong }
        return nil
    }

    /// The registration that ends a session at `end`, starting now (`start`). `end` may be any
    /// remaining span — a re-registration after a time-zone change passes the remainder.
    ///
    /// Unambiguous intervals use local `[.hour, .minute, .second]` components. Intervals that
    /// cross a DST transition into an ambiguous or wrapping local wall-clock span (for example,
    /// fall-back repeated hours like `01:30 EDT -> 01:30 EST` / `01:30 EDT -> 01:45 EST` or a
    /// timezone-change `rearm` whose spring-forward wall span exceeds `23h 59m`) emit explicit
    /// Gregorian UTC `[.year, .month, .day, .hour, .minute, .second]` components with both
    /// `.calendar` and `.timeZone` tagged so `DeviceActivitySchedule` resolves the exact real
    /// instant across Gregorian and non-Gregorian system calendars alike.
    public static func make(
        start: Date,
        end: Date,
        calendar: Calendar,
        strategy: ShortSessionStrategy = shortSessionStrategy
    ) -> FlintSessionAutoClearPlan {
        let span = end.timeIntervalSince(start)
        var intervalEndDate = end
        var warning: DateComponents?
        if span < minimumInterval {
            intervalEndDate = start.addingTimeInterval(minimumInterval)
            // Whole minutes only, rounded down: the warning may land a little after `end`,
            // never before it (the monitor refuses to end a session early).
            let lead = Int((minimumInterval - max(0, span)) / 60)
            if strategy == .endWarning, lead > 0 { warning = DateComponents(minute: lead) }
        }
        let fields: Set<Calendar.Component> = [.hour, .minute, .second]
        let zone = calendar.timeZone
        let localStart = calendar.dateComponents(fields, from: start)
        let localEnd = calendar.dateComponents(fields, from: intervalEndDate)
        let offsetStart = zone.secondsFromGMT(for: start)
        let offsetIntervalEnd = zone.secondsFromGMT(for: intervalEndDate)
        let wallSpan = intervalEndDate.timeIntervalSince(start) + TimeInterval(offsetIntervalEnd - offsetStart)

        let requiresExplicitUTCDates: Bool
        if intervalEndDate > start, offsetIntervalEnd != offsetStart {
            let repeatedFallBackEnd: Bool
            if offsetIntervalEnd < offsetStart {
                // During a fall-back transition, an end time inside the repeated hour also
                // occurred `offsetStart - offsetIntervalEnd` seconds earlier; a time-of-day
                // schedule would fire on that earlier occurrence instead of `intervalEndDate`.
                let earlier = intervalEndDate.addingTimeInterval(TimeInterval(offsetIntervalEnd - offsetStart))
                repeatedFallBackEnd = earlier >= start && calendar.dateComponents(fields, from: earlier) == localEnd
            } else {
                repeatedFallBackEnd = false
            }
            requiresExplicitUTCDates = !wallSpan.isFinite
                || wallSpan <= 0
                || wallSpan > maximumDuration
                || localStart == localEnd
                || repeatedFallBackEnd
        } else {
            requiresExplicitUTCDates = false
        }

        let startComponents: DateComponents
        let endComponents: DateComponents
        if requiresExplicitUTCDates {
            var utcGregorian = Calendar(identifier: .gregorian)
            let gmt = TimeZone(secondsFromGMT: 0)!
            utcGregorian.timeZone = gmt
            let datedFields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            var from = utcGregorian.dateComponents(datedFields, from: start)
            var to = utcGregorian.dateComponents(datedFields, from: intervalEndDate)
            from.calendar = utcGregorian
            to.calendar = utcGregorian
            from.timeZone = gmt
            to.timeZone = gmt
            startComponents = from
            endComponents = to
        } else {
            startComponents = localStart
            endComponents = localEnd
        }

        return FlintSessionAutoClearPlan(
            intervalStart: startComponents,
            intervalEnd: endComponents,
            warningTime: warning,
            timeZoneIdentifier: zone.identifier,
            utcOffsetAtEnd: zone.secondsFromGMT(for: end)
        )
    }

    /// Whether a session's registered components still land on its `endsAt` in `calendar`. Only
    /// the UTC offset at `endsAt` matters (a renamed zone identifier with the same offset lands
    /// on the same instant). Legacy sessions (no recorded offset) are assumed to.
    public static func isCurrent(for session: FlintActiveSession, in calendar: Calendar) -> Bool {
        guard let endsAt = session.endsAt, let offset = session.autoClearUTCOffset else { return true }
        return calendar.timeZone.secondsFromGMT(for: endsAt) == offset
    }

    /// Whole seconds, rounded up: DeviceActivity takes hour/minute/second components, so a
    /// session's start and end are kept on whole seconds and the registered end lands exactly
    /// on `endsAt` instead of up to a second before it.
    public static func wholeSecond(atOrAfter date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.up))
    }
}

// MARK: - Clock

/// Every time source session enforcement reads, injectable for tests.
public struct FlintClock {
    public var now: () -> Date
    /// Seconds on a system-wide clock that keeps counting through device sleep, ignores
    /// wall-clock changes and restarts at boot (`CLOCK_MONOTONIC_RAW`). Host and extensions
    /// read the same counter, so anchors compare across processes.
    public var monotonic: () -> TimeInterval
    /// Identifies the current boot, or nil when unavailable.
    public var bootSessionID: () -> String?
    public var calendar: () -> Calendar

    public init(
        now: @escaping () -> Date,
        monotonic: @escaping () -> TimeInterval,
        bootSessionID: @escaping () -> String?,
        calendar: @escaping () -> Calendar
    ) {
        self.now = now
        self.monotonic = monotonic
        self.bootSessionID = bootSessionID
        self.calendar = calendar
    }

    public static let system = FlintClock(
        now: { Date() },
        monotonic: { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 },
        bootSessionID: { FlintClock.readBootSessionID() },
        // `autoupdatingCurrent` follows a time-zone change made while the process runs.
        calendar: { Calendar.autoupdatingCurrent }
    )

    /// Marks a boot identity derived from `kern.boottime` rather than the real boot session UUID.
    /// It is wall-clock derived, so a clock change moves it; callers must not read a changed
    /// value as proof of a reboot.
    static let fallbackIDPrefix = "boottime:"

    /// Whether `value` is a canonical positive `boottime:<tv_sec>` fallback identity (`tv_sec > 0`,
    /// ASCII digits only, no leading zeros or trailing characters).
    static func isFallbackBootID(_ value: String) -> Bool {
        guard value.hasPrefix(fallbackIDPrefix) else { return false }
        let suffix = value.dropFirst(fallbackIDPrefix.count)
        guard !suffix.isEmpty,
              suffix.allSatisfy({ $0.isASCII && $0.isNumber }),
              let seconds = Int64(suffix), seconds > 0,
              String(seconds) == suffix else {
            return false
        }
        return true
    }

    /// Rejects empty strings and malformed `boottime:` identities (`"boottime:"`, `"boottime:bad"`, `"boottime:0"`).
    static func isValidBootID(_ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return false }
        if value.hasPrefix(fallbackIDPrefix) { return isFallbackBootID(value) }
        return true
    }

    /// Whether two boot identities can belong to the same boot.
    ///
    /// Exact non-empty valid matches prove the same boot. On iOS 27, `kern.bootsessionuuid` returns
    /// EPERM so `readBootSessionID()` falls back to `boottime:<tv_sec>`, which shifts whenever
    /// Settings > Date & Time changes without a reboot. Callers pair this with `monotonicNow >=
    /// anchor` so same-boot wall jumps keep trusting monotonic elapsed time while a real reboot
    /// (where monotonic resets below the anchor) still falls back safely.
    static func isSameBootCandidate(_ saved: String?, _ current: String?) -> Bool {
        guard let saved, let current, isValidBootID(saved), isValidBootID(current) else { return false }
        if saved == current { return true }
        return isFallbackBootID(saved) && isFallbackBootID(current)
    }

    static func readBootSessionID() -> String? {
        if let uuid = readBootSessionUUID() { return uuid }
        // iOS 27 denies kern.bootsessionuuid to third-party apps (EPERM). kern.boottime is
        // still available and is stable across the host and its extensions for one boot, so
        // use its whole-second boot instant as the shared identity. Because it is wall-clock
        // derived, a clock change moves it: `verdict` and `elapsed` never treat a shifted
        // fallback identity with non-decreasing monotonic time as a reboot (preventing a
        // forward wall jump from ending active sessions early), while monotonic resets still
        // take the bounded reboot path.
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0, bootTime.tv_sec > 0 else {
            return nil
        }
        return "\(fallbackIDPrefix)\(bootTime.tv_sec)"
    }

    private static func readBootSessionUUID() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(cString: buffer)
        return value.isEmpty ? nil : value
    }
}

// MARK: - Time integrity

/// Detects a wall-clock change during a running session by comparing elapsed wall time with
/// elapsed monotonic time since the session's anchors.
///
/// Detection only, for now. iOS cannot veto a clock change, and DeviceActivity fires on
/// wall-clock components, so a clock moved forward can still end a session early and one moved
/// back can stretch it; Flint records the anomaly so it is never silent. ADR-012 §9 decides that
/// same-boot monotonic time governs remaining durations — applying that (re-deriving `endsAt`
/// and the registration) is lane B's wave-2 follow-up, not this type's. `CLOCK_MONOTONIC_RAW`
/// ignores frequency correction, so crystal drift of a few seconds a day can register as a
/// small anomaly on a very long session; it is advisory only.
public enum FlintTimeIntegrity {
    /// A wall-vs-monotonic discrepancy above this is a clock discontinuity (ADR-012 §9).
    public static let discontinuityThreshold: TimeInterval = 5
    /// How far from `endsAt` a monitor end may be observed and still be reported as an on-time
    /// completion to focus history (its provisional 120 s rule; ADR-012 §11 still forbids
    /// ending before the logical deadline, which `endSlack` enforces).
    public static let onTimeWindow: TimeInterval = 120
    /// How early an end callback may arrive and still be the planned end — DeviceActivity
    /// resolves whole-second components. The monitor waits out that remainder before releasing
    /// (ADR-012 §4: never before the logical deadline); anything earlier is premature.
    public static let endSlack: TimeInterval = 1

    public enum Verdict: Equatable, Sendable {
        case consistent
        /// The wall clock reads later than real elapsed time (moved forward) by `seconds`.
        case wallAhead(seconds: TimeInterval)
        /// The wall clock reads earlier than real elapsed time (moved back) by `seconds`.
        case wallBehind(seconds: TimeInterval)
        /// No anchors (older session) or the device rebooted since the start.
        case unverifiable
    }

    public static func verdict(for session: FlintActiveSession, clock: FlintClock) -> Verdict {
        if let checkpoint = session.remainingCheckpoint {
            let current = verdict(wallStart: checkpoint.wall, monotonicStart: checkpoint.monotonic,
                bootSessionID: checkpoint.bootID, now: clock.now(), monotonicNow: clock.monotonic(),
                currentBootSessionID: clock.bootSessionID())
            if checkpoint.timeUncertain, current == .consistent { return .unverifiable }
            return current
        }
        return verdict(
            wallStart: session.startedAt, monotonicStart: session.monotonicStart,
            bootSessionID: session.bootSessionID,
            now: clock.now(), monotonicNow: clock.monotonic(), currentBootSessionID: clock.bootSessionID()
        )
    }

    public static func verdict(
        wallStart: Date,
        monotonicStart: TimeInterval?,
        bootSessionID: String?,
        now: Date,
        monotonicNow: TimeInterval,
        currentBootSessionID: String?
    ) -> Verdict {
        guard let monotonicStart else { return .unverifiable }
        // A monotonic reading below the anchor proves a reboot.
        guard monotonicNow >= monotonicStart else { return .unverifiable }
        // Matching identities prove the same boot. Differing identities prove a reboot only when
        // both are real boot session ids: the iOS 27 `boottime:` fallback is wall-clock derived,
        // so a clock change moves it, and it must not be read as a reboot (nor silently as
        // "unverifiable" when the skew itself is attributable).
        var sameBootKnown = false
        var fallbackMismatch = false
        if let bootSessionID, let currentBootSessionID {
            let anchoredFallback = FlintClock.isFallbackBootID(bootSessionID)
            let currentFallback = FlintClock.isFallbackBootID(currentBootSessionID)
            if bootSessionID == currentBootSessionID {
                sameBootKnown = FlintClock.isValidBootID(bootSessionID)
            } else if !anchoredFallback, !currentFallback,
                      !bootSessionID.hasPrefix(FlintClock.fallbackIDPrefix),
                      !currentBootSessionID.hasPrefix(FlintClock.fallbackIDPrefix) {
                return .unverifiable // a real boot id changed: the anchored boot is gone
            } else if anchoredFallback, currentFallback {
                fallbackMismatch = true
            }
            // A real id on one side and the fallback on the other leaves the boot unknown.
        }
        let skew = now.timeIntervalSince(wallStart) - (monotonicNow - monotonicStart)
        // A forward skew under a moved fallback identity is not attributed to a reboot: report
        // the anomaly rather than silence it (ADR-012 §9), while same-boot monotonic elapsed
        // keeps governing remaining duration as long as monotonic uptime has not reset. Only a
        // real boot-id change or monotonic reset is a reboot.
        let reportedAsClockChange = sameBootKnown || fallbackMismatch
        if skew > discontinuityThreshold { return reportedAsClockChange ? .wallAhead(seconds: skew) : .unverifiable }
        // A reboot can never make the wall clock look behind (the monotonic guard above already
        // rules one out), so a mirrored wall time is always a clock change -- even when the boot
        // identity is absent, mixed, or moved by the very clock change being measured.
        if skew < -discontinuityThreshold { return .wallBehind(seconds: -skew) }
        return .consistent
    }
}

// MARK: - Session health (user-visible arming and time state)

/// What went wrong arming or timing the manual session, persisted so Settings can show it even
/// when the failing start came from a background intent or a Focus filter.
public struct FlintSessionHealth: Codable, Equatable, Sendable {
    public struct ArmFailure: Codable, Equatable, Sendable {
        public let sessionName: String
        public let reason: String
        public let at: Date
    }

    public struct TimeAnomaly: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            /// The wall clock moved forward during the session.
            case wallAhead
            /// The wall clock moved back during the session.
            case wallBehind
            /// The time zone changed; the auto-clear was re-registered for the same end.
            case timeZoneChanged
            /// iOS delivered the session's end before `endsAt`; Flint kept the block and
            /// re-registered its end.
            case prematureEnd
            /// A short session's end warning never arrived; its padded interval end finished it
            /// `seconds` after `endsAt` (the device check for the warning-time adapter).
            case missedEndWarning
            /// An end callback arrived `seconds` after the logical deadline, so the block was
            /// released that late (PC-76 records the latency).
            case lateEnd
        }

        public let kind: Kind
        /// Size of the detected skew in seconds; 0 when not measurable.
        public let seconds: TimeInterval
        public let sessionID: String
        public let detectedAt: Date
    }

    public var lastArmFailure: ArmFailure?
    public var lastTimeAnomaly: TimeAnomaly?
    /// A background request (a Focus turning on or off) that Flint refused or only partly did,
    /// and why — so a refusal is never silent (ADR-012 §1, C11).
    public struct Refusal: Codable, Equatable, Sendable {
        public enum Action: String, Codable, Sendable { case start, stop }
        public let action: Action
        public let sessionName: String
        public let reason: String
        public let at: Date
    }

    /// The last refused or unfinished background request; cleared when a session starts.
    public var lastRefusal: Refusal?
    /// Set while a session is recorded as running but Screen Time authorization is not approved,
    /// i.e. iOS is enforcing nothing for it. Cleared once authorization is back or it ends.
    public var unauthorizedSince: Date?

    public init(lastArmFailure: ArmFailure? = nil, lastTimeAnomaly: TimeAnomaly? = nil, unauthorizedSince: Date? = nil) {
        self.lastArmFailure = lastArmFailure
        self.lastTimeAnomaly = lastTimeAnomaly
        self.unauthorizedSince = unauthorizedSince
    }

    private static let storageKey = "flint.sessionHealth"

    public static func load(from defaults: UserDefaults? = .flintGroup) -> FlintSessionHealth {
        guard let data = defaults?.data(forKey: storageKey),
              let health = try? JSONDecoder().decode(FlintSessionHealth.self, from: data) else {
            return FlintSessionHealth()
        }
        return health
    }

    public func save(to defaults: UserDefaults? = .flintGroup) {
        defaults?.set(try? JSONEncoder().encode(self), forKey: Self.storageKey)
    }

    /// Record a refused (or unfinished) background request for Flint to show.
    public static func recordRefusal(action: Refusal.Action, name: String, reason: String, at date: Date = Date(),
                                     in defaults: UserDefaults? = .flintGroup) {
        update(in: defaults) { $0.lastRefusal = Refusal(action: action, sessionName: name, reason: reason, at: date) }
    }

    /// Dismiss the shown refusal.
    public static func clearRefusal(in defaults: UserDefaults? = .flintGroup) {
        update(in: defaults) { $0.lastRefusal = nil }
    }

    /// Load-modify-save; a no-op without the App Group.
    static func update(in defaults: UserDefaults?, _ change: (inout FlintSessionHealth) -> Void) {
        guard let defaults else { return }
        var health = load(from: defaults)
        change(&health)
        health.save(to: defaults)
    }
}
