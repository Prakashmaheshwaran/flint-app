import Foundation

/// Pure monotonic/wall clock helpers for recurring cumulative-use cooldowns and
/// delayed grace-then-block timers.
///
/// Handles iOS 27's `boottime:` fallback identity safely: when `kern.bootsessionuuid`
/// is unavailable (EPERM), a wall-clock jump also shifts `kern.boottime`. Because a
/// same-boot monotonic reading stays nondecreasing across a wall jump, we NEVER treat
/// a shifted `boottime:` with `now.monotonic >= anchor.monotonic` as a reboot — preventing
/// wall-clock-forward bypass of cooldowns or lock windows.
public enum FlintUsageClockMath {
    public struct ElapsedResult: Equatable, Sendable {
        public let elapsed: TimeInterval
        public let confirmedReboot: Bool
    }

    public static func elapsed(from anchor: FlintLedgerInstant, carried: TimeInterval,
                               to now: FlintLedgerInstant) -> ElapsedResult {
        guard carried.isFinite, carried >= 0,
              anchor.monotonic.isFinite, anchor.monotonic >= 0,
              now.monotonic.isFinite, now.monotonic >= 0 else {
            return .init(elapsed: carried.isFinite ? max(0, carried) : 0, confirmedReboot: false)
        }
        if let oldBoot = anchor.bootID, !FlintClock.isValidBootID(oldBoot) {
            return .init(elapsed: carried, confirmedReboot: false)
        }
        if let newBoot = now.bootID, !FlintClock.isValidBootID(newBoot) {
            return .init(elapsed: carried, confirmedReboot: false)
        }
        if let sameBoot = anchor.elapsed(until: now) {
            return .init(elapsed: carried + max(0, sameBoot), confirmedReboot: false)
        }
        if now.monotonic < anchor.monotonic {
            // Same real kernel boot UUID with monotonic regression (corrupt future anchor)
            // must fail conservatively rather than trusting wall time.
            if let oldBoot = anchor.bootID, let newBoot = now.bootID,
               oldBoot == newBoot, !FlintClock.isFallbackBootID(oldBoot) {
                return .init(elapsed: carried, confirmedReboot: false)
            }
            return .init(elapsed: carried + max(0, now.wall.timeIntervalSince(anchor.wall)), confirmedReboot: true)
        }
        if let oldBoot = anchor.bootID, let newBoot = now.bootID,
           FlintClock.isValidBootID(oldBoot), FlintClock.isValidBootID(newBoot),
           !FlintClock.isFallbackBootID(oldBoot),
           !FlintClock.isFallbackBootID(newBoot),
           oldBoot != newBoot {
            return .init(elapsed: carried + max(0, now.wall.timeIntervalSince(anchor.wall)), confirmedReboot: true)
        }
        // Same-boot candidate where `boottime:` moved (wall-clock jump on iOS 27) or a boot id
        // is missing: trust monotonic elapsed time so neither a forward jump nor a backward jump
        // can bypass a cooldown or stretch a grace window.
        return .init(elapsed: carried + max(0, now.monotonic - anchor.monotonic), confirmedReboot: false)
    }

    private static func parseFallbackBootSeconds(_ bootID: String) -> Int64? {
        guard bootID.hasPrefix(FlintClock.fallbackIDPrefix) else { return nil }
        let raw = String(bootID.dropFirst(FlintClock.fallbackIDPrefix.count))
        guard let sec = Int64(raw), sec > 0, String(sec) == raw else { return nil }
        return sec
    }

    /// True when `anchor` and `now` both use a canonical positive iOS 27 `boottime:<tv_sec>`
    /// fallback with differing `tv_sec` values within 2 seconds, finite non-negative monotonic
    /// uptime did not decrease, and wall-vs-monotonic skew stays within 1 second (normal sub-1s
    /// NTP step crossing a whole-second boundary, not a reboot or manual clock jump).
    public static func isSameBootFallbackWithinNTPJitter(
        anchor: FlintLedgerInstant,
        now: FlintLedgerInstant
    ) -> Bool {
        guard let oldBoot = anchor.bootID, let newBoot = now.bootID,
              oldBoot != newBoot,
              let oldSec = parseFallbackBootSeconds(oldBoot),
              let newSec = parseFallbackBootSeconds(newBoot),
              anchor.monotonic.isFinite, anchor.monotonic >= 0,
              now.monotonic.isFinite, now.monotonic >= 0,
              now.monotonic >= anchor.monotonic else {
            return false
        }
        let secDiff: UInt64 = newSec >= oldSec
            ? UInt64(bitPattern: newSec &- oldSec)
            : UInt64(bitPattern: oldSec &- newSec)
        guard secDiff <= 2 else { return false }
        let monoDelta = now.monotonic - anchor.monotonic
        let wallDelta = now.wall.timeIntervalSince(anchor.wall)
        guard monoDelta.isFinite, wallDelta.isFinite else { return false }
        return abs(wallDelta - monoDelta) <= 1
    }

    /// Grace-phase elapsed time: behaves conservatively like a release interval so neither
    /// a confirmed reboot nor an ambiguous boot change (iOS 27 `boottime:` shift or missing
    /// boot identity) can extend a finite grace window, while capping any ambiguous wall-clock
    /// boost at `graceSeconds` so a same-boot forward wall jump can never bypass the lock.
    public static func graceElapsed(from anchor: FlintLedgerInstant, carried: TimeInterval,
                                    graceSeconds: TimeInterval, to now: FlintLedgerInstant) -> ElapsedResult {
        let wallDelta = now.wall.timeIntervalSince(anchor.wall)
        if let oldBoot = anchor.bootID, let newBoot = now.bootID,
           oldBoot == newBoot,
           now.monotonic >= anchor.monotonic {
            return .init(elapsed: carried + (now.monotonic - anchor.monotonic), confirmedReboot: false)
        }

        let base = elapsed(from: anchor, carried: carried, to: now)
        if base.confirmedReboot {
            let rollback = wallDelta < -FlintTimeIntegrity.discontinuityThreshold
                || (now.monotonic < anchor.monotonic
                    && wallDelta < now.monotonic - FlintTimeIntegrity.discontinuityThreshold)
            if rollback {
                // Wall clock went backwards across a reboot during grace: fail closed into the lock
                // rather than extending grace indefinitely.
                return .init(elapsed: max(base.elapsed, graceSeconds), confirmedReboot: true)
            }
            return base
        }

        // Ambiguous boot change (`boottime:` fallback changed or boot identity missing) with
        // nondecreasing monotonic uptime: an undetected reboot under-counts monotonic time while
        // a forward wall jump over-counts wall time. Rollback evidence fails closed out of grace;
        // otherwise cap the wall contribution at `graceSeconds` so grace can never be extended
        // and the subsequent lock can never be skipped.
        let monotonicDelta = max(0, now.monotonic - anchor.monotonic)
        let monotonicElapsed = carried + monotonicDelta
        if wallDelta < monotonicDelta - FlintTimeIntegrity.discontinuityThreshold {
            return .init(elapsed: max(monotonicElapsed, graceSeconds), confirmedReboot: false)
        }
        let wallGraceElapsed = min(graceSeconds, carried + max(0, wallDelta))
        return .init(elapsed: max(monotonicElapsed, wallGraceElapsed), confirmedReboot: false)
    }
}

// MARK: - Generic Recurring Cumulative-Use Cooldown Rules

/// Generic, user-configured recurring cumulative-use cooldown rule (no hardcoded presets).
///
/// The OS (`DeviceActivityEvent` with `includesPastActivity = false`) owns cumulative foreground
/// usage accounting. Monotonic/wall anchors reject impossible callbacks and enforce the finite
/// cooldown duration without ordinary early exit or breaks (Emergency Pass remains separate).
///
/// Each enabled rule holds a single `DeviceActivityName` in steady state:
///  - Metering (idle): repeating `00:00:00 → 23:59:59` schedule carrying the usage threshold event
///    plus a `+1m` repair event on the same activity (0 extra OS slots).
///  - Cooling down: a single combined one-shot successor activity starting at `ceil(cooldownEnd)`
///    and spanning `23h55m`, carrying the next cycle's fresh usage threshold event (`includesPastActivity: false`).
///    Its `intervalDidStart` wakes the monitor to lift the cooldown (even on a late phone wake),
///    and it immediately meters the next cycle with zero extra activity slots.
public struct FlintUsageCooldownRule: Codable, Equatable, Identifiable, Sendable {
    public static let activityPrefix = "flint.cooldown."
    public static let heartbeatActivity = "flint.cooldown.heartbeat"
    public static let storePrefix = "flint.cd."
    public static let minUsageMinutes = 1
    public static let maxUsageMinutes = 720
    public static let minCooldownMinutes = 1
    public static let maxCooldownMinutes = 1440
    /// Length of the dated meter window (< 24h to stay within DeviceActivity one-shot bounds).
    public static let postCooldownWindowSpan: TimeInterval = 23 * 3600 + 55 * 60
    /// Small lead so fresh dated metering intervals start cleanly in the future on iOS.
    public static let freshMeterStartLead: TimeInterval = 2

    public static func makeFreshMeterWindow(at now: FlintLedgerInstant) -> (start: Date, end: Date) {
        let start = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: now.wall.addingTimeInterval(freshMeterStartLead))
        return (start, start.addingTimeInterval(postCooldownWindowSpan))
    }

    public let id: String
    public var name: String
    /// Encoded `FamilyActivitySelection`. Opaque tokens remain local to the ledger/device.
    public var selectionData: Data
    public var usageMinutes: Int
    public var cooldownMinutes: Int
    public var enabled: Bool

    public var generation: UUID
    public var anchor: FlintLedgerInstant
    public var carried: TimeInterval
    public var allFiniteGuard: UUID?
    public var removalGuard: Bool?
    public var hardcoreGeneration: UUID?
    public var cooling: Bool
    public var cooldownEnd: Date?
    public var cooldownOffset: Int?
    public var meterWindowStart: Date?
    public var meterWindowEnd: Date?
    public var usageRegistered: Bool
    public var needsRepair: Bool
    public var wakeUnavailable: Bool
    public var pending: Bool
    public var retired: Bool
    /// Optional user-queued disable/removal that takes effect only after the active cooldown ends.
    public var removeAfterCooldown: Bool
    /// Exact displaced activity names retained until replacement verification commits.
    public var displaced: Set<String>
    /// Verified post-commit names awaiting `stopMonitoring` completion.
    public var cleanup: Set<String>
    /// Dedicated Voluntary Edit Delay payload, isolated from `hasValidTiming`, `anchor`,
    /// `carried`, and `generation` rollover so corrupt Edit Delay data never removes an active cooldown.
    public var pendingEditDelay: FlintPendingEditDelay?

    private enum CodingKeys: String, CodingKey {
        case id, name, selectionData, usageMinutes, cooldownMinutes, enabled
        case generation, anchor, carried, allFiniteGuard, removalGuard, hardcoreGeneration
        case cooling, cooldownEnd, cooldownOffset, meterWindowStart, meterWindowEnd
        case usageRegistered, needsRepair, wakeUnavailable, pending, retired
        case removeAfterCooldown, displaced, cleanup, pendingEditDelay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        selectionData = try c.decode(Data.self, forKey: .selectionData)
        usageMinutes = try c.decode(Int.self, forKey: .usageMinutes)
        cooldownMinutes = try c.decode(Int.self, forKey: .cooldownMinutes)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        generation = try c.decode(UUID.self, forKey: .generation)
        anchor = try c.decode(FlintLedgerInstant.self, forKey: .anchor)
        carried = try c.decode(TimeInterval.self, forKey: .carried)
        allFiniteGuard = try c.decodeIfPresent(UUID.self, forKey: .allFiniteGuard)
        removalGuard = try c.decodeIfPresent(Bool.self, forKey: .removalGuard)
        hardcoreGeneration = try c.decodeIfPresent(UUID.self, forKey: .hardcoreGeneration)
        cooling = try c.decode(Bool.self, forKey: .cooling)
        cooldownEnd = try c.decodeIfPresent(Date.self, forKey: .cooldownEnd)
        cooldownOffset = try c.decodeIfPresent(Int.self, forKey: .cooldownOffset)
        meterWindowStart = try c.decodeIfPresent(Date.self, forKey: .meterWindowStart)
        meterWindowEnd = try c.decodeIfPresent(Date.self, forKey: .meterWindowEnd)
        usageRegistered = try c.decode(Bool.self, forKey: .usageRegistered)
        needsRepair = try c.decode(Bool.self, forKey: .needsRepair)
        wakeUnavailable = try c.decode(Bool.self, forKey: .wakeUnavailable)
        pending = try c.decode(Bool.self, forKey: .pending)
        retired = try c.decode(Bool.self, forKey: .retired)
        removeAfterCooldown = try c.decode(Bool.self, forKey: .removeAfterCooldown)
        displaced = try c.decode(Set<String>.self, forKey: .displaced)
        cleanup = try c.decode(Set<String>.self, forKey: .cleanup)
        // Decode pendingEditDelay defensively so corrupt bytes never fail decoding or hasValidTiming.
        if c.contains(.pendingEditDelay) {
            do {
                if let decoded = try c.decodeIfPresent(FlintPendingEditDelay.self, forKey: .pendingEditDelay) {
                    pendingEditDelay = decoded.isValid ? decoded : .corruptSentinel
                } else {
                    pendingEditDelay = nil
                }
            } catch {
                pendingEditDelay = .corruptSentinel
            }
        } else {
            pendingEditDelay = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(selectionData, forKey: .selectionData)
        try c.encode(usageMinutes, forKey: .usageMinutes)
        try c.encode(cooldownMinutes, forKey: .cooldownMinutes)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(generation, forKey: .generation)
        try c.encode(anchor, forKey: .anchor)
        try c.encode(carried, forKey: .carried)
        try c.encodeIfPresent(allFiniteGuard, forKey: .allFiniteGuard)
        try c.encodeIfPresent(removalGuard, forKey: .removalGuard)
        try c.encodeIfPresent(hardcoreGeneration, forKey: .hardcoreGeneration)
        try c.encode(cooling, forKey: .cooling)
        try c.encodeIfPresent(cooldownEnd, forKey: .cooldownEnd)
        try c.encodeIfPresent(cooldownOffset, forKey: .cooldownOffset)
        try c.encodeIfPresent(meterWindowStart, forKey: .meterWindowStart)
        try c.encodeIfPresent(meterWindowEnd, forKey: .meterWindowEnd)
        try c.encode(usageRegistered, forKey: .usageRegistered)
        try c.encode(needsRepair, forKey: .needsRepair)
        try c.encode(wakeUnavailable, forKey: .wakeUnavailable)
        try c.encode(pending, forKey: .pending)
        try c.encode(retired, forKey: .retired)
        try c.encode(removeAfterCooldown, forKey: .removeAfterCooldown)
        try c.encode(displaced, forKey: .displaced)
        try c.encode(cleanup, forKey: .cleanup)
        // Encode pendingEditDelay even when `.corruptSentinel` (baseRevision == 0) so corruption
        // stays fail-closed across unrelated writes/renames until cleared by .strengthen or replaced.
        try c.encodeIfPresent(pendingEditDelay, forKey: .pendingEditDelay)
    }

    public init(
        id: String = Self.makeID(),
        name: String,
        selectionData: Data,
        usageMinutes: Int,
        cooldownMinutes: Int,
        enabled: Bool = true,
        now: FlintLedgerInstant
    ) {
        self.id = id
        self.name = Self.normalizedName(name)
        self.selectionData = selectionData
        self.usageMinutes = usageMinutes
        self.cooldownMinutes = cooldownMinutes
        self.enabled = enabled
        self.generation = UUID()
        self.anchor = now
        self.carried = 0
        self.cooling = false
        self.cooldownEnd = nil
        self.cooldownOffset = nil
        if enabled {
            let window = Self.makeFreshMeterWindow(at: now)
            self.meterWindowStart = window.start
            self.meterWindowEnd = window.end
        } else {
            self.meterWindowStart = nil
            self.meterWindowEnd = nil
        }
        self.usageRegistered = false
        self.needsRepair = false
        self.wakeUnavailable = false
        self.pending = true
        self.retired = false
        self.removeAfterCooldown = false
        self.displaced = []
        self.cleanup = []
        self.pendingEditDelay = nil
    }

    public static func makeID() -> String {
        String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(8))
    }

    public static func normalizedName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Usage cooldown" : String(trimmed.prefix(80))
    }

    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 32
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
    }

    var hasValidDurations: Bool {
        (Self.minUsageMinutes...Self.maxUsageMinutes).contains(usageMinutes)
            && (Self.minCooldownMinutes...Self.maxCooldownMinutes).contains(cooldownMinutes)
    }

    private var hasValidCheckpoint: Bool {
        anchor.monotonic.isFinite && anchor.monotonic >= 0 && anchor.bootID?.isEmpty != true
            && (Date.distantPast...Date.distantFuture).contains(anchor.wall)
    }

    var hasValidTiming: Bool {
        hasValidCheckpoint && carried.isFinite && carried >= 0
            && (!enabled || retired || hasValidDurations)
            && [cooldownEnd, meterWindowStart, meterWindowEnd].compactMap { $0 }
                .allSatisfy { (Date.distantPast...Date.distantFuture).contains($0) }
    }

    /// A saved end and checkpoint can independently bound recovery when a duration or
    /// the carried count is damaged. Never use this path to schedule a new cooldown.
    func recoveryWindow(at now: FlintLedgerInstant) -> (end: Date, remaining: TimeInterval)? {
        guard enabled, !retired, cooling, hasValidCheckpoint,
              let end = cooldownEnd, (Date.distantPast...Date.distantFuture).contains(end),
              now.monotonic.isFinite, now.monotonic >= 0 else { return nil }
        let span = end.timeIntervalSince(anchor.wall)
        guard span > 0, span <= TimeInterval(Self.maxCooldownMinutes) * 60 + 0.001 else { return nil }
        let elapsed = FlintUsageClockMath.elapsed(from: anchor, carried: 0, to: now).elapsed
        guard elapsed.isFinite, elapsed >= 0 else { return nil }
        return (end, span - elapsed)
    }

    public var usageDuration: TimeInterval { TimeInterval(usageMinutes) * 60 }
    public var cooldownDuration: TimeInterval { TimeInterval(cooldownMinutes) * 60 }
    public var storeName: String { Self.storePrefix + id }
    private static let commitmentPrefix = "usageCooldown:"
    public var commitmentID: String { Self.commitmentPrefix + id }

    public static func isCooldownCommitment(_ key: String) -> Bool {
        key.hasPrefix(commitmentPrefix) && isValidID(String(key.dropFirst(commitmentPrefix.count)))
    }
    public var meterActivity: String { Self.activityPrefix + "m." + id + "." + generation.uuidString }
    public var thresholdEvent: String { Self.activityPrefix + "e." + id + "." + generation.uuidString }
    public var repairEvent: String { thresholdEvent + ".repair" }

    public var activeNames: Set<String> {
        guard enabled, !retired else { return [] }
        return [meterActivity]
    }

    public var ownedNames: Set<String> {
        activeNames.union(displaced).union(cleanup).filter { $0.hasPrefix(Self.activityPrefix) }
    }

    public func isActiveCooldown(at now: FlintLedgerInstant) -> Bool {
        guard enabled, !retired, cooling else { return false }
        return remainingCooldown(at: now) > 0
    }

    public func remainingCooldown(at now: FlintLedgerInstant) -> TimeInterval {
        guard cooling else { return 0 }
        let elapsed = FlintUsageClockMath.elapsed(from: anchor, carried: carried, to: now).elapsed
        return max(0, cooldownDuration - elapsed)
    }

    public func projectedCooldownEnd(at now: FlintLedgerInstant) -> Date? {
        let remaining = remainingCooldown(at: now)
        guard remaining > 0 else { return nil }
        return now.wall.addingTimeInterval(remaining)
    }

    public func shouldShield(at now: FlintLedgerInstant, enforcing: Bool, wakeReady: Bool) -> Bool {
        guard enforcing, enabled, !retired, wakeReady else { return false }
        return isActiveCooldown(at: now)
    }

    /// Advance the rule state for a wall/monotonic observation and optional OS callback.
    /// Returns `true` when the state changed and needs persistence/reconciliation.
    @discardableResult
    public mutating func advance(
        at now: FlintLedgerInstant,
        calendar: Calendar,
        activity: String? = nil,
        event: String? = nil
    ) -> Bool {
        guard enabled, !retired else { return false }
        let before = self
        let previousNames = activeNames
        defer {
            if previousNames != activeNames {
                displaced.formUnion(previousNames.subtracting(activeNames))
            }
            if self != before { pending = true }
        }

        let measured = FlintUsageClockMath.elapsed(from: anchor, carried: carried, to: now)
        let hasMonotonicContinuity = !measured.confirmedReboot
            && anchor.monotonic.isFinite && anchor.monotonic >= 0
            && now.monotonic.isFinite && now.monotonic >= anchor.monotonic
        var eligibleElapsed = measured.elapsed
        if cooling {
            let remaining = cooldownDuration - measured.elapsed
            if remaining > 0 {
                if measured.confirmedReboot
                    || FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(anchor: anchor, now: now) {
                    anchor = now
                    carried = measured.elapsed
                }
                let end = now.wall.addingTimeInterval(remaining)
                let zone = calendar.timeZone.secondsFromGMT(for: end)
                if cooldownOffset != zone || abs((cooldownEnd?.timeIntervalSince(end)) ?? .infinity) > 1 {
                    generation = UUID()
                    anchor = now
                    carried = measured.elapsed
                    cooldownEnd = end
                    cooldownOffset = zone
                    let start = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: end)
                    meterWindowStart = start
                    meterWindowEnd = start.addingTimeInterval(Self.postCooldownWindowSpan)
                    usageRegistered = false
                }
                return self != before
            }

            // Cooldown naturally elapsed.
            allFiniteGuard = nil
            removalGuard = nil
            hardcoreGeneration = nil
            cooling = false
            cooldownEnd = nil
            cooldownOffset = nil
            wakeUnavailable = false

            if removeAfterCooldown && pendingEditDelay?.action != .turnOff {
                enabled = false
                removeAfterCooldown = false
                meterWindowStart = nil
                meterWindowEnd = nil
                carried = 0
                anchor = now
                usageRegistered = false
                return true
            }
            if removeAfterCooldown && pendingEditDelay?.action == .turnOff {
                removeAfterCooldown = false
            }

            // If the post-cooldown dated window also already passed (monotonically on the same
            // boot, or by wall time after a confirmed reboot), roll over cleanly to a fresh window.
            let overdue = max(0, measured.elapsed - cooldownDuration)
            let postCooldownWindowElapsed = overdue >= Self.postCooldownWindowSpan
                || (measured.confirmedReboot && (meterWindowEnd.map { now.wall >= $0 } ?? false))
            if meterWindowEnd != nil, postCooldownWindowElapsed {
                generation = UUID()
                let window = Self.makeFreshMeterWindow(at: now)
                meterWindowStart = window.start
                meterWindowEnd = window.end
                usageRegistered = false
                carried = 0
                anchor = now
                return true
            }

            // Preserve the successor's true eligibility start (not callback delivery time)
            // so real usage accumulated before a delayed callback is still credited.
            let eligibleSince: TimeInterval
            if let windowStart = meterWindowStart {
                let trustedWall = (measured.confirmedReboot || !hasMonotonicContinuity)
                    ? now.wall
                    : anchor.wall.addingTimeInterval(max(0, measured.elapsed - carried))
                eligibleSince = max(0, min(overdue, trustedWall.timeIntervalSince(windowStart)))
            } else {
                eligibleSince = overdue
            }
            carried = max(0, eligibleSince - now.monotonic)
            let uncarriedEligible = eligibleSince - carried
            anchor = FlintLedgerInstant(
                wall: now.wall.addingTimeInterval(-uncarriedEligible),
                monotonic: max(0, now.monotonic - eligibleSince),
                bootID: now.bootID
            )
            // The successor's one-shot event may arrive without its interval start.
            // Count only time after this registered window and the old lock both
            // permitted metering. A wake alone is never proof of app usage.
            guard usageRegistered, meterWindowStart != nil, meterWindowEnd != nil,
                  activity == meterActivity, event != nil else { return true }
            eligibleElapsed = eligibleSince
        }

        // Metering phase (not cooling).
        // Handle threshold or +1m repair threshold callback BEFORE dated window rollover so
        // same-boot forward (+24h) or backward (-5m) wall-clock jumps cannot defeat a firing
        // OS threshold callback or reset accrued usage (CORE-P1-2).
        if activity == meterActivity, let event,
           event == thresholdEvent || event == repairEvent {
            if let windowStart = meterWindowStart,
               (measured.confirmedReboot || !hasMonotonicContinuity),
               now.wall < windowStart.addingTimeInterval(-1) {
                resetMeter(at: now)
                return true
            }

            // The repair event is registered one minute after the primary threshold.
            // Because the OS threshold event is one-shot per interval, rotate the meter identity so
            // the next legitimate usage cycle is still observed.
            let threshold = usageDuration + (event == repairEvent ? 60 : 0)
            guard eligibleElapsed >= max(0, threshold - FlintTimeIntegrity.endSlack) else {
                resetMeter(at: now)
                return true
            }

            // Valid threshold reached: enter finite Pro cooldown with no ordinary early exit.
            cooling = true
            generation = UUID()
            anchor = now
            carried = 0
            usageRegistered = false
            wakeUnavailable = false
            let end = now.wall.addingTimeInterval(cooldownDuration)
            cooldownEnd = end
            cooldownOffset = calendar.timeZone.secondsFromGMT(for: end)
            let start = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: end)
            meterWindowStart = start
            meterWindowEnd = start.addingTimeInterval(Self.postCooldownWindowSpan)
            return true
        }

        // Roll over a dated metering window only once its span actually elapsed monotonically on
        // the same boot (or by wall time after a confirmed reboot) so same-boot +24h wall jumps
        // cannot wipe accrued metering (CORE-P1-2).
        if let windowEnd = meterWindowEnd {
            let isWindowEndCallback = activity == meterActivity && event == nil
            let monotonicSpan = isWindowEndCallback ? Self.postCooldownWindowSpan - 1 : Self.postCooldownWindowSpan
            let shouldRollover: Bool
            if measured.confirmedReboot {
                shouldRollover = now.wall >= windowEnd
                    || (isWindowEndCallback && now.wall >= windowEnd.addingTimeInterval(-1))
            } else if hasMonotonicContinuity {
                shouldRollover = measured.elapsed >= monotonicSpan
            } else {
                shouldRollover = false
            }
            if shouldRollover {
                generation = UUID()
                let window = Self.makeFreshMeterWindow(at: now)
                meterWindowStart = window.start
                meterWindowEnd = window.end
                usageRegistered = false
                carried = 0
                anchor = now
                return true
            }
        } else {
            // Migrate legacy daily-repeating rules (no dated window) onto a fresh dated window
            // so iOS monitors cumulative usage in a clean interval instead of a mid-day repeating window.
            generation = UUID()
            let window = Self.makeFreshMeterWindow(at: now)
            meterWindowStart = window.start
            meterWindowEnd = window.end
            usageRegistered = false
            carried = 0
            anchor = now
            return true
        }
        return self != before
    }

    public mutating func resetMeter(at now: FlintLedgerInstant) {
        if enabled && !retired { displaced.insert(meterActivity) }
        generation = UUID()
        usageRegistered = false
        wakeUnavailable = false
        if enabled && !retired {
            let window = Self.makeFreshMeterWindow(at: now)
            meterWindowStart = window.start
            meterWindowEnd = window.end
        } else {
            meterWindowStart = nil
            meterWindowEnd = nil
        }
        carried = 0
        anchor = now
        pending = true
    }

    public mutating func disableByEmergencyPass(at now: FlintLedgerInstant) {
        retireForCleanup(at: now)
    }

    /// Preserve the identity, selection and configured durations. Discard only the
    /// completed cycle. A bad duration must be corrected before re-enabling.
    mutating func retireForCleanup(at now: FlintLedgerInstant) {
        if enabled && !retired { displaced.insert(meterActivity) }
        enabled = false
        cooling = false
        allFiniteGuard = nil
        removalGuard = nil
        hardcoreGeneration = nil
        cooldownEnd = nil
        cooldownOffset = nil
        meterWindowStart = nil
        meterWindowEnd = nil
        removeAfterCooldown = false
        pendingEditDelay = nil
        usageRegistered = false
        wakeUnavailable = false
        carried = 0
        anchor = now
        pending = true
    }
}

/// Container persisted additively inside `FlintLedgerState`.
public struct FlintUsageCooldownState: Codable, Equatable, Sendable {
    public var rules: [FlintUsageCooldownRule]
    /// Exact displaced names left behind after a rule was deleted and awaits `stopMonitoring`.
    public var retiredActivities: Set<String>
    /// Exact store names whose deleted rule needs one final `clearAllSettings`.
    public var retiredStores: Set<String>
    /// Monotonic revision bumped on state mutations and repair/reinstatement receipts so
    /// same-store `retiredStores` or `needsRepair` updates cannot suffer CAS ABA.
    public var revision: UInt64

    private enum CodingKeys: String, CodingKey {
        case rules, retiredActivities, retiredStores, revision
    }

    public init(
        rules: [FlintUsageCooldownRule] = [],
        retiredActivities: Set<String> = [],
        retiredStores: Set<String> = [],
        revision: UInt64 = 0
    ) {
        self.rules = rules
        self.retiredActivities = retiredActivities
        self.retiredStores = retiredStores
        self.revision = revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rules = try c.decode([FlintUsageCooldownRule].self, forKey: .rules)
        retiredActivities = try c.decode(Set<String>.self, forKey: .retiredActivities)
        retiredStores = try c.decode(Set<String>.self, forKey: .retiredStores)
        revision = try c.decodeIfPresent(UInt64.self, forKey: .revision) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rules, forKey: .rules)
        try c.encode(retiredActivities, forKey: .retiredActivities)
        try c.encode(retiredStores, forKey: .retiredStores)
        if revision != 0 {
            try c.encode(revision, forKey: .revision)
        }
    }

    mutating func bumpRevision() {
        revision &+= 1
        if revision == 0 { revision = 1 }
    }

    public var enabledRules: [FlintUsageCooldownRule] {
        rules.filter { $0.enabled && !$0.retired }
    }

    /// Decoding alone cannot establish unique identity or ownership of a store to be cleared.
    /// Validate this domain separately so unrelated protections and recovery remain readable.
    var hasValidStructure: Bool { ownsRetainedResources && rules.allSatisfy(\.hasValidTiming) }

    // Store and meter names encode the same exact rule ID. Releasing one
    // retired store must not stop another owner's last opportunity to retry.
    func releasableActivities(
        afterClearing cleared: Set<String> = [],
        preservingStores preserved: Set<String> = []
    ) -> Set<String> {
        let blocked = retiredStores.subtracting(cleared).union(preserved)
        return retiredActivities.filter { name in
            guard let id = meterOwner(name) else { return false }
            return !blocked.contains(FlintUsageCooldownRule.storePrefix + id)
        }
    }

    private func meterOwner(_ name: String) -> String? {
        typealias Rule = FlintUsageCooldownRule
        let prefix = Rule.activityPrefix + "m."
        guard name.hasPrefix(prefix) else { return nil }
        let parts = name.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, Rule.isValidID(String(parts[0])),
              UUID(uuidString: String(parts[1])) != nil else { return nil }
        return String(parts[0])
    }

    var ownsRetainedResources: Bool {
        typealias Rule = FlintUsageCooldownRule
        var ids = Set<String>()
        for rule in rules {
            guard Rule.isValidID(rule.id), ids.insert(rule.id).inserted,
                  rule.displaced.allSatisfy({ meterOwner($0) == rule.id }),
                  rule.cleanup.allSatisfy({ meterOwner($0) == rule.id }) else { return false }
        }
        for name in retiredActivities {
            guard let owner = meterOwner(name), !ids.contains(owner) else { return false }
        }
        for store in retiredStores {
            guard store.hasPrefix(Rule.storePrefix) else { return false }
            let id = String(store.dropFirst(Rule.storePrefix.count))
            guard Rule.isValidID(id), !ids.contains(id) else { return false }
        }
        return true
    }

    public var ownedActivities: Set<String> {
        var result = retiredActivities
        for rule in rules { result.formUnion(rule.ownedNames) }
        result.insert(FlintUsageCooldownRule.heartbeatActivity)
        return result.filter { $0.hasPrefix(FlintUsageCooldownRule.activityPrefix) }
    }
}

// MARK: - Generic Grace-Then-Block Timer (iOS Shortcut)

/// One-shot wall-clock grace window followed by a finite additive block (e.g., 3m grace → 15m lock).
///
/// Safety invariants:
///  - Additive only: uses its own dedicated `ManagedSettingsStore` (`flint.db`). Triggering NEVER
///    unlocks or weakens any active schedule, cooldown, or focus session.
///  - Non-extendable: retriggering while in grace or lock is a strict no-op (never shifts `blockStart`
///    or `blockEnd`).
///  - Single OS registration: 1 `DeviceActivityName` (`flint.db.<generation>`) covers both the
///    grace→block transition (`intervalDidStart` at `blockStart`) and block release (`intervalDidEnd`
///    at `blockEnd`, or `intervalWillEndWarning` when `blockSeconds < 15m`).
public struct FlintDelayedBlock: Codable, Equatable, Sendable {
    public static let activityPrefix = "flint.db."
    public static let storeName = "flint.db"
    public static let commitmentID = "delayedBlock"
    public static let minGraceMinutes = 0
    public static let maxGraceMinutes = 60
    public static let minBlockMinutes = 1
    public static let maxBlockMinutes = 720

    public enum Phase: Equatable, Sendable {
        case grace(until: Date, blockEnd: Date)
        case blocking(until: Date)
        case finished

        public var isActive: Bool { self != .finished }
        public var isBlocking: Bool {
            if case .blocking = self { return true }
            return false
        }
    }

    public let id: UUID
    public var generation: UUID
    public var scopeName: String
    public var selectionData: Data
    public var graceSeconds: TimeInterval
    public var blockSeconds: TimeInterval
    public var anchor: FlintLedgerInstant
    public var carried: TimeInterval
    public var blockStart: Date
    public var blockEnd: Date
    public var utcOffsetAtEnd: Int
    public var allFiniteGuard: UUID?
    public var removalGuard: Bool?
    public var hardcoreGeneration: UUID?
    /// Persisted one-way ratchet once the lock phase starts so a post-reboot `boottime:` shift
    /// can never regress an active lock back into `.grace` and clear the shield.
    public var enteredBlocking: Bool
    public var finished: Bool
    public var needsRepair: Bool
    public var displaced: Set<String>
    public var cleanup: Set<String>

    private enum CodingKeys: String, CodingKey {
        case id, generation, scopeName, selectionData, graceSeconds, blockSeconds
        case anchor, carried, blockStart, blockEnd, utcOffsetAtEnd
        case allFiniteGuard, removalGuard, hardcoreGeneration, enteredBlocking, finished, needsRepair, displaced, cleanup
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        generation = try c.decode(UUID.self, forKey: .generation)
        scopeName = try c.decode(String.self, forKey: .scopeName)
        selectionData = try c.decode(Data.self, forKey: .selectionData)
        graceSeconds = try c.decode(TimeInterval.self, forKey: .graceSeconds)
        blockSeconds = try c.decode(TimeInterval.self, forKey: .blockSeconds)
        anchor = try c.decode(FlintLedgerInstant.self, forKey: .anchor)
        carried = try c.decode(TimeInterval.self, forKey: .carried)
        blockStart = try c.decode(Date.self, forKey: .blockStart)
        blockEnd = try c.decode(Date.self, forKey: .blockEnd)
        utcOffsetAtEnd = try c.decode(Int.self, forKey: .utcOffsetAtEnd)
        allFiniteGuard = try c.decodeIfPresent(UUID.self, forKey: .allFiniteGuard)
        removalGuard = try c.decodeIfPresent(Bool.self, forKey: .removalGuard)
        hardcoreGeneration = try c.decodeIfPresent(UUID.self, forKey: .hardcoreGeneration)
        enteredBlocking = try c.decodeIfPresent(Bool.self, forKey: .enteredBlocking) ?? (graceSeconds <= 0)
        finished = try c.decode(Bool.self, forKey: .finished)
        needsRepair = try c.decode(Bool.self, forKey: .needsRepair)
        displaced = try c.decode(Set<String>.self, forKey: .displaced)
        cleanup = try c.decode(Set<String>.self, forKey: .cleanup)
    }

    public init(
        id: UUID = UUID(),
        scopeName: String,
        selectionData: Data,
        graceMinutes: Int,
        blockMinutes: Int,
        now: FlintLedgerInstant,
        calendar: Calendar
    ) {
        self.id = id
        self.generation = UUID()
        let trimmed = scopeName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.scopeName = trimmed.isEmpty ? "Selected apps" : String(trimmed.prefix(80))
        self.selectionData = selectionData
        self.graceSeconds = TimeInterval(graceMinutes) * 60
        self.blockSeconds = TimeInterval(blockMinutes) * 60
        self.anchor = now
        self.carried = 0
        self.blockStart = now.wall.addingTimeInterval(self.graceSeconds)
        self.blockEnd = self.blockStart.addingTimeInterval(self.blockSeconds)
        self.utcOffsetAtEnd = calendar.timeZone.secondsFromGMT(for: self.blockEnd)
        self.enteredBlocking = (graceMinutes == 0)
        self.finished = false
        self.needsRepair = false
        self.displaced = []
        self.cleanup = []
    }

    public var totalSeconds: TimeInterval { graceSeconds + blockSeconds }
    public var graceMinutes: Int { Int(exactly: graceSeconds / 60) ?? 0 }
    public var blockMinutes: Int { Int(exactly: blockSeconds / 60) ?? 0 }
    public var activityName: String { Self.activityPrefix + generation.uuidString }

    var ownsRetainedActivities: Bool {
        func owns(_ name: String) -> Bool {
            name.hasPrefix(Self.activityPrefix)
                && UUID(uuidString: String(name.dropFirst(Self.activityPrefix.count))) != nil
        }
        return displaced.allSatisfy(owns) && cleanup.allSatisfy(owns)
    }

    /// For recovery, validate the saved dates independently of the duration fields.
    /// A rescheduled monitor can have less than its original block time remaining.
    var hasBoundedSavedWindow: Bool {
        let span = blockEnd.timeIntervalSince(blockStart)
        return (Date.distantPast...Date.distantFuture).contains(blockStart)
            && (Date.distantPast...Date.distantFuture).contains(blockEnd)
            && span > 0 && span <= TimeInterval(Self.maxBlockMinutes) * 60 + 0.001
    }

    /// Reject bad timer fields at this domain's boundary, not while decoding the whole ledger.
    /// Other restrictions and Emergency Pass still need their original records.
    public var hasValidStructure: Bool {
        guard ownsRetainedActivities else { return false }
        // A timer deliberately ended through Emergency Pass needs only its exact ownership
        // for cleanup. Never calculate a duration from a retired record.
        if finished { return true }
        guard let grace = Int(exactly: graceSeconds / 60),
              let duration = Int(exactly: blockSeconds / 60),
              (Self.minGraceMinutes...Self.maxGraceMinutes).contains(grace),
              (Self.minBlockMinutes...Self.maxBlockMinutes).contains(duration),
              carried.isFinite, (0...totalSeconds).contains(carried),
              anchor.monotonic.isFinite, anchor.monotonic >= 0, anchor.bootID?.isEmpty != true,
              (Date.distantPast...Date.distantFuture).contains(anchor.wall),
              hasBoundedSavedWindow else { return false }
        return true
    }

    public var activeNames: Set<String> { finished ? [] : [activityName] }
    public var ownedNames: Set<String> {
        activeNames.union(displaced).union(cleanup).filter { $0.hasPrefix(Self.activityPrefix) }
    }

    /// A passed deadline without a verified clear cannot authorize a deletion or a healthy status.
    func hasKnownReleaseState(at now: FlintLedgerInstant) -> Bool {
        guard hasValidStructure else { return false }
        return finished ? !needsRepair : phase(at: now).isActive
    }

    /// Read the independently saved monitor window when the duration fields cannot be used.
    /// Never create a new timer, infer an owner, or use an unbounded elapsed value for release.
    func recoveryWindow(at now: FlintLedgerInstant) -> (start: Date, position: Date)? {
        guard !finished, ownsRetainedActivities, hasBoundedSavedWindow,
              (Date.distantPast...Date.distantFuture).contains(anchor.wall),
              anchor.monotonic.isFinite, anchor.monotonic >= 0, anchor.bootID?.isEmpty != true,
              now.monotonic.isFinite, now.monotonic >= 0 else { return nil }
        let grace = blockStart.timeIntervalSince(anchor.wall)
        guard grace <= TimeInterval(Self.maxGraceMinutes) * 60 + 0.001,
              enteredBlocking || grace >= -0.001, anchor.wall < blockEnd else { return nil }
        let elapsed = FlintUsageClockMath.elapsed(from: anchor, carried: 0, to: now).elapsed
        guard elapsed.isFinite, elapsed >= 0 else { return nil }
        return (min(blockStart, anchor.wall), anchor.wall.addingTimeInterval(elapsed))
    }

    public static func canStart(existing: FlintDelayedBlock?, at now: FlintLedgerInstant) -> Bool {
        guard let existing else { return true }
        guard existing.hasValidStructure else { return false }
        if existing.finished { return !existing.needsRepair }
        return existing.phase(at: now) == .finished
    }

    public func effectiveElapsed(at now: FlintLedgerInstant) -> FlintUsageClockMath.ElapsedResult {
        if enteredBlocking {
            let raw = FlintUsageClockMath.elapsed(from: anchor, carried: carried, to: now)
            return .init(elapsed: max(raw.elapsed, graceSeconds), confirmedReboot: raw.confirmedReboot)
        }
        return FlintUsageClockMath.graceElapsed(
            from: anchor, carried: carried, graceSeconds: graceSeconds, to: now
        )
    }

    public func phase(at now: FlintLedgerInstant) -> Phase {
        guard !finished else { return .finished }
        let elapsed = effectiveElapsed(at: now).elapsed
        if !enteredBlocking && elapsed < graceSeconds {
            let untilStart = graceSeconds - elapsed
            let untilEnd = totalSeconds - elapsed
            return .grace(
                until: now.wall.addingTimeInterval(untilStart),
                blockEnd: now.wall.addingTimeInterval(untilEnd)
            )
        }
        if elapsed < totalSeconds {
            return .blocking(until: now.wall.addingTimeInterval(totalSeconds - elapsed))
        }
        return .finished
    }

    public func shouldShield(at now: FlintLedgerInstant, enforcing: Bool) -> Bool {
        guard enforcing, !finished else { return false }
        return phase(at: now).isBlocking
    }

    /// Advance phase, handle reboot re-anchoring and clock/timezone shifts, and mark completion.
    @discardableResult
    public mutating func advance(at now: FlintLedgerInstant, calendar: Calendar) -> Bool {
        guard !finished else { return false }
        let before = self
        let previousNames = activeNames
        defer {
            if previousNames != activeNames {
                displaced.formUnion(previousNames.subtracting(activeNames))
            }
        }

        let measured = effectiveElapsed(at: now)
        if measured.elapsed >= totalSeconds {
            finished = true
            needsRepair = true // A clock boundary is not a successful shield clear.
            return true
        }
        if !enteredBlocking && measured.elapsed >= graceSeconds {
            enteredBlocking = true
            needsRepair = true // Clear only after both the shield and the end monitor are verified.
            // Checkpoint lock entry so a subsequent reboot with lower uptime detects the reboot
            // accurately and never regresses back into grace.
            anchor = now
            carried = measured.elapsed
        } else if measured.confirmedReboot
            || FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(anchor: anchor, now: now) {
            anchor = now
            carried = measured.elapsed
        }
        let expectedStart = now.wall.addingTimeInterval(max(0, graceSeconds - measured.elapsed))
        let expectedEnd = now.wall.addingTimeInterval(totalSeconds - measured.elapsed)
        let zone = calendar.timeZone.secondsFromGMT(for: expectedEnd)
        let inGrace = !enteredBlocking && measured.elapsed < graceSeconds
        let startMoved = inGrace && abs(blockStart.timeIntervalSince(expectedStart)) > 1
        let endMoved = abs(blockEnd.timeIntervalSince(expectedEnd)) > 1
        if utcOffsetAtEnd != zone || startMoved || endMoved {
            generation = UUID()
            needsRepair = true
            // The saved window and its elapsed checkpoint must move together. A later
            // recovery read cannot safely combine pre-shift and post-shift coordinates.
            anchor = now
            carried = measured.elapsed
            blockStart = expectedStart
            blockEnd = expectedEnd
            utcOffsetAtEnd = zone
        }
        return self != before
    }

    public mutating func finishByEmergencyPass() { retireForCleanup() }

    mutating func retireForCleanup() {
        guard !finished else { return }
        displaced.insert(activityName)
        finished = true
        needsRepair = true
    }
}
