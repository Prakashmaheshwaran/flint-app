import Foundation

/// The OS owns cumulative usage. Clock readings only reject impossible callbacks
/// and measure the elapsed cooldown; they never stand in for observed usage.
struct InstagramCycle: Codable, Equatable, Sendable {
    static let prefix = "flint.instagram."
    static let nightStore = "flint.instagram:night"
    static let cycleStore = "flint.instagram:cycle"
    static let ruleID = "instagram:cycle"
    static let cooldown: TimeInterval = 25 * 60

    let id: UUID
    let token: Data
    var generation = UUID()
    var anchor: FlintLedgerInstant
    var cooling = false
    var wake: Date?
    var offset: Int?
    // Decode obsolete deletion requests but never execute them.
    var removeAt: Date?
    var disabled: Bool?
    var disableAt: Date?
    var disableAnchor: FlintLedgerInstant?
    var guardWindow: DateInterval?
    var guardAnchor: FlintLedgerInstant?
    var allFiniteGuard: UUID?
    var removalGuard: Bool?
    var hardcoreGeneration: UUID?
    var cooldownGuard: UUID?
    var cooldownRemovalGuard: Bool?
    var cooldownHardcoreGeneration: UUID?
    var removalAnchor: FlintLedgerInstant?
    var needsRepair = false
    var wakeUnavailable = false
    var usageRegistered = false
    var installing = true
    var restoringDisabledPreset: Bool?
    var retired = false
    var carried: TimeInterval = 0
    // Optional for migration from the original repeating meter.
    var windows: [Window]?
    var pending: Bool?
    /// Set once registration and shield projection have committed, while `flint.guard`
    /// reconciliation is still pending confirmation (`3B-3`). Only this marker authorizes a
    /// deferred removal-guard layer to clear `pending = false`.
    var removalGuardPending: Bool?
    /// Persist exact displaced identities before native changes. A prefix is
    /// enough to route callbacks, never enough to authorize a stop.
    var displaced: Set<String>?
    /// Verified replacement and shield readback committed; cleanup may have
    /// been interrupted before stopMonitoring completed.
    var cleanup: Set<String>?
    /// Positive evidence of the exact installed retry monitor observed for the
    /// active cooling generation, independent of `retryAnchor`.
    var retryReceipt: RetryReceipt?

    struct RetryReceipt: Codable, Equatable, Hashable, Sendable {
        let owner: UUID
        let generation: UUID
        let suffix: Int
        let name: String

        init(owner: UUID, generation: UUID, suffix: Int, name: String? = nil) {
            self.owner = owner
            self.generation = generation
            self.suffix = suffix
            self.name = name ?? InstagramCycle.retryName(generation: generation, suffix: suffix)
        }

        func matches(owner: UUID, generation: UUID) -> Bool {
            self.owner == owner
                && self.generation == generation
                && name == InstagramCycle.retryName(generation: generation, suffix: suffix)
        }
    }

    struct Window: Codable, Equatable, Sendable {
        let day: Date
        let end: Date
        var start: Date
        var generation = UUID()
        var meter: String { InstagramCycle.prefix + "usage." + generation.uuidString }
        var event: String { InstagramCycle.prefix + "event." + generation.uuidString }
    }

    init(token: Data, now: FlintLedgerInstant, calendar: Calendar = .current) {
        id = UUID()
        self.token = token
        anchor = now
        prepareWindows(now.wall, calendar: calendar)
    }

    var night: String { Self.prefix + "night." + id.uuidString }
    var meter: String { windows?.first?.meter ?? Self.prefix + "usage." + generation.uuidString }
    var event: String { windows?.first?.event ?? Self.prefix + "event." + generation.uuidString }
    var backup: String { Self.prefix + "wake." + generation.uuidString }
    var daytime: String { Self.prefix + "day." + id.uuidString }
    var reservations: [String] { [night + ".reserve.0", night + ".reserve.1"] }
    var retryAnchor: Date?

    static func retryName(generation: UUID, suffix: Int) -> String {
        Self.prefix + "retry." + generation.uuidString + "." + String(suffix)
    }

    static func isPlausibleRetryDate(_ date: Date) -> Bool {
        date.timeIntervalSince1970.isFinite && date > .distantPast && date < .distantFuture
    }

    var effectiveRetryAnchor: Date? {
        let candidate = retryAnchor ?? anchor.wall
        return Self.isPlausibleRetryDate(candidate) ? candidate : nil
    }

    var retrySuffix: Int? {
        guard effectiveRetryAnchor != nil else { return nil }
        let seconds = (retryAnchor?.timeIntervalSince1970 ?? 0).rounded(.towardZero)
        return Int(exactly: seconds)
    }

    var retry: String? {
        retrySuffix.map { Self.retryName(generation: generation, suffix: $0) }
    }

    var validRetryReceipt: RetryReceipt? {
        guard cooling, let receipt = retryReceipt,
              receipt.matches(owner: id, generation: generation) else { return nil }
        return receipt
    }

    var names: Set<String> {
        guard !retired, disabled != true else { return [] }
        var result = Set((windows ?? []).map(\.meter))
        result.insert(night)
        result.insert(daytime)
        if cooling {
            result.insert(backup)
            if let retry { result.insert(retry) }
        }
        return result
    }

    /// Active monitor identities that `priorCleanup` must never stop before a
    /// verified replacement exists. An intact computed `retry` name stays
    /// protected only while it is still a live recovery opportunity.
    var protectedNames: Set<String> {
        guard !retired, disabled != true else { return [] }
        var result = Set((windows ?? []).map(\.meter))
        result.insert(night)
        result.insert(daytime)
        if cooling {
            result.insert(backup)
            if let receipt = validRetryReceipt { result.insert(receipt.name) }
            if (wakeUnavailable || !usageRegistered), let retry { result.insert(retry) }
        }
        return result
    }

    var pendingCleanupActivities: Set<String> {
        verifiedDisplaced.union((cleanup ?? []).intersection(owned))
    }

    func admitsCallback(_ activity: String) -> Bool {
        guard activity.hasPrefix(Self.prefix) else { return false }
        if names.contains(activity) || validRetryReceipt?.name == activity
            || pendingCleanupActivities.contains(activity) {
            return true
        }
        return pending == true || needsRepair || retired
    }

    private func isValidDisplacedName(_ name: String) -> Bool {
        if name == night || name == daytime || reservations.contains(name) {
            return true
        }
        guard name.hasPrefix(Self.prefix) else { return false }
        let rest = name.dropFirst(Self.prefix.count)
        if rest.hasPrefix("usage.") {
            let raw = String(rest.dropFirst("usage.".count))
            return UUID(uuidString: raw)?.uuidString == raw
        }
        if rest.hasPrefix("wake.") {
            let raw = String(rest.dropFirst("wake.".count))
            return UUID(uuidString: raw)?.uuidString == raw
        }
        if rest.hasPrefix("retry.") {
            let body = rest.dropFirst("retry.".count)
            guard let dot = body.firstIndex(of: ".") else { return false }
            let rawUUID = String(body[..<dot])
            let rawSuffix = String(body[body.index(after: dot)...])
            guard let gen = UUID(uuidString: rawUUID), gen.uuidString == rawUUID,
                  let suffix = Int(rawSuffix), String(suffix) == rawSuffix else {
                return false
            }
            return true
        }
        return false
    }

    var verifiedDisplaced: Set<String> {
        (displaced ?? []).filter(isValidDisplacedName)
    }

    var owned: Set<String> {
        var result = Set((windows ?? []).map(\.meter))
        result.formUnion([night, daytime])
        if cooling {
            result.insert(backup)
            if let retry { result.insert(retry) }
            if let receipt = validRetryReceipt { result.insert(receipt.name) }
        }
        return result.union(verifiedDisplaced).union(reservations)
    }

    /// A registration may complete after another process finished retirement.
    /// Only the displaced owner's exact names can be cleaned up by that worker.
    func orphaned(in inventory: Set<String>, current: Self?) -> Set<String> {
        guard current?.id != id else { return [] }
        return inventory.intersection(owned).subtracting(current?.owned ?? [])
    }

    /// Keep two mornings ahead. Promotion preserves the exact OS event even if
    /// the first callback after a missed evening is tomorrow's threshold.
    mutating func prepareWindows(_ now: Date, calendar: Calendar) {
        let old = windows ?? []
        let effectiveNow: Date
        if let first = old.first, now < first.day {
            effectiveNow = first.day
        } else {
            effectiveNow = now
        }
        guard let period = Self.occurrence(effectiveNow, calendar: calendar) else { return }
        var next: [Window] = []
        for index in 0...3 {
            guard let day = calendar.date(byAdding: .day, value: index, to: period.start),
                  let end = calendar.date(bySettingHour: 22, minute: 30, second: 0, of: day),
                  end > effectiveNow, end > (wake ?? effectiveNow) else { continue }
            if let existing = old.first(where: { $0.day == day && $0.end == end }) {
                next.append(existing)
            } else {
                next.append(Window(day: day, end: end, start: day))
            }
            if next.count == 3 { break }
        }
        if next != old {
            windows = next
            if !cooling, let first = next.first {
                generation = first.generation
                usageRegistered = old.contains(first)
            }
        }
    }

    struct Shields: Equatable {
        let night: Bool
        let cooldown: Bool
        static let clear = Shields(night: false, cooldown: false)
    }

    /// True when the Hardcore Night shield `[22:30, 11:00)` is active either by wall time or on
    /// the monotonic trusted instant derived from `guardAnchor`/`guardWindow` on the same boot,
    /// preventing same-boot forward wall jumps from dropping an active Night shield (CORE-P1-3).
    func trustedNightActive(at now: FlintLedgerInstant, calendar: Calendar) -> Bool {
        if Self.isNight(now.wall, calendar: calendar) {
            return true
        }
        guard let guardWindow, let guardAnchor else { return false }
        let measured = FlintUsageClockMath.elapsed(from: guardAnchor, carried: 0, to: now)
        guard !measured.confirmedReboot else { return false }
        let trustedInstant = guardAnchor.wall.addingTimeInterval(measured.elapsed)
        let nightStart = guardWindow.start.addingTimeInterval(11 * 3600 + 30 * 60)
        return trustedInstant >= nightStart && trustedInstant < guardWindow.end
    }

    /// Called with a fresh committed read, including after a competing retirement.
    /// A nightly boundary cannot safely substitute for a missing 25-minute wake.
    static func shields(owner: Self?, enforcing: Bool, at now: FlintLedgerInstant,
                        calendar: Calendar, nightReady: Bool, meterReady: Bool) -> Shields {
        guard enforcing, let owner, !owner.installing, !owner.retired, owner.disabled != true else { return .clear }
        return Shields(night: (nightReady || meterReady) && owner.trustedNightActive(at: now, calendar: calendar),
                       cooldown: meterReady && owner.cooling && owner.elapsed(at: now) < cooldown)
    }

    static func validSelection(apps: Int, categories: Int, sites: Int) -> Bool {
        apps == 1 && categories == 0 && sites == 0
    }

    static func isNight(_ date: Date, calendar: Calendar) -> Bool {
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        return minute >= 22 * 60 + 30 || minute < 11 * 60
    }

    /// One finite Hardcore occurrence per local 11:00 → 11:00, including unspent use.
    static func occurrence(_ date: Date, calendar: Calendar) -> DateInterval? {
        guard let end = calendar.nextDate(after: date, matching: DateComponents(hour: 11, minute: 0, second: 0),
                                          matchingPolicy: .nextTime),
              let start = calendar.date(byAdding: .day, value: -1, to: end),
              start <= date, date < end, end.timeIntervalSince(start) <= 26 * 3600 else { return nil }
        return DateInterval(start: start, end: end)
    }

    func elapsed(at now: FlintLedgerInstant) -> TimeInterval {
        FlintUsageClockMath.elapsed(from: anchor, carried: carried, to: now).elapsed
    }

    func isActiveCooldown(at now: FlintLedgerInstant) -> Bool {
        !installing && !retired && disabled != true && cooling && elapsed(at: now) < Self.cooldown
    }

    func disableEstimate(_ now: FlintLedgerInstant) -> Date? {
        guard let disableAt, let disableAnchor else { return nil }
        let elapsed = FlintUsageClockMath.elapsed(from: disableAnchor, carried: 0, to: now).elapsed
        return now.wall.addingTimeInterval(disableAt.timeIntervalSince(disableAnchor.wall) - elapsed)
    }

    /// True when the active preset currently owns an armed or cooldown removal guard whose
    /// `flint.guard` store reconciliation must succeed before `pending` may clear (`3B-3`).
    var requiresRemovalGuard: Bool {
        guard !installing, !retired, disabled != true else { return false }
        return removalGuard == true
            || allFiniteGuard != nil
            || (cooling && (cooldownRemovalGuard == true || cooldownGuard != nil))
    }

    /// True when an active, non-cooling preset whose usage meter was previously registered no
    /// longer observes that meter or its threshold event in OS inventory (including immediately
    /// after post-reboot `guardAnchor` re-anchoring or a guard-retry `pending == true` state).
    func shouldResetLostMeter(
        authorized: Bool,
        inventory: Set<String>,
        hasEvent: Bool
    ) -> Bool {
        guard authorized, !installing, !retired, disabled != true,
              usageRegistered, !cooling else {
            return false
        }
        return !inventory.contains(meter) || !hasEvent
    }

    mutating func disable() {
        disabled = true; disableAt = nil; disableAnchor = nil
        removeAt = nil; removalAnchor = nil
        allFiniteGuard = nil; cooldownGuard = nil
        removalGuard = nil; hardcoreGeneration = nil
        cooldownRemovalGuard = nil; cooldownHardcoreGeneration = nil
        removalGuardPending = nil
        pending = true
    }

    /// Retires or disables an abandoned in-process `enable()` cycle whenever a confirmed reboot
    /// occurred (even with a backward wall-clock shift) or the 120s install lease elapsed (F8).
    @discardableResult
    mutating func expireDeadInstallerIfNeeded(at now: FlintLedgerInstant) -> Bool {
        guard installing else { return false }
        let installMeasured = FlintUsageClockMath.elapsed(from: anchor, carried: carried, to: now)
        guard installMeasured.confirmedReboot || installMeasured.elapsed >= 120 else { return false }
        if restoringDisabledPreset == true {
            disable()
        } else {
            retired = true
            pending = true
        }
        restoringDisabledPreset = nil
        installing = false
        return true
    }

    func shieldEnd(_ now: FlintLedgerInstant, calendar: Calendar) -> Date? {
        let period = Self.occurrence(now.wall, calendar: calendar)
        let remaining = Self.cooldown - elapsed(at: now)
        let restEnd = cooling && remaining > 0 ? now.wall.addingTimeInterval(remaining) : nil
        let touchesNight = period.flatMap {
            calendar.date(bySettingHour: 22, minute: 30, second: 0, of: $0.start)
        }.map { (restEnd ?? now.wall) >= $0 } ?? false
        let nightEnd = Self.isNight(now.wall, calendar: calendar) || touchesNight ? period?.end : nil
        guard let end = [nightEnd, restEnd].compactMap({ $0 }).max() else { return nil }
        return end
    }

    mutating func advance(_ now: FlintLedgerInstant, calendar: Calendar,
                          activity: String? = nil, threshold: String? = nil) {
        removeAt = nil; removalAnchor = nil
        guard !retired, !installing, disabled != true else { return }
        let previous = names
        let previousRetry = validRetryReceipt?.name
        let previousGeneration = generation
        let previousAnchor = retryAnchor?.timeIntervalSince1970.bitPattern
        var retryReanchored = false
        defer {
            let removed = previous.subtracting(names)
            if !removed.isEmpty { displaced = (displaced ?? []).union(removed) }
            if let previousRetry,
               !cooling || disabled == true || retired || generation != previousGeneration
                || retryReanchored
                || retryAnchor?.timeIntervalSince1970.bitPattern != previousAnchor {
                if !names.contains(previousRetry) {
                    displaced = (displaced ?? []).union([previousRetry])
                }
                retryReceipt = nil
            }
        }
        if let end = disableEstimate(now), now.wall >= end { disable(); return }
        let measured = FlintUsageClockMath.elapsed(from: anchor, carried: carried, to: now)
        let elapsed = measured.elapsed
        let windowNow = measured.confirmedReboot
            ? now.wall
            : anchor.wall.addingTimeInterval(elapsed)
        if cooling {
            prepareWindows(windowNow, calendar: calendar)
            let remaining = Self.cooldown - elapsed
            if remaining > 0 {
                if wakeUnavailable,
                   let activity,
                   let threshold,
                   threshold == activity + ".event",
                   activity == retry || activity == validRetryReceipt?.name {
                    retryAnchor = now.wall
                    retryReanchored = true
                }
                // Re-anchor once across a confirmed reboot or sub-second NTP jitter
                // on iOS 27 `boottime:`. Never treat a same-boot `boottime:` wall jump
                // as a reboot or bank unelapsed wall time.
                if measured.confirmedReboot
                    || FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(anchor: anchor, now: now) {
                    anchor = now
                    carried = elapsed
                }
                let end = now.wall.addingTimeInterval(remaining)
                let zone = calendar.timeZone.secondsFromGMT(for: end)
                if offset != zone || abs(wake?.timeIntervalSince(end) ?? .infinity) > 1 {
                    generation = UUID()
                    wake = end
                    offset = zone
                    scheduleSuccessor()
                }
                return
            }
            cooling = false
            cooldownGuard = nil
            cooldownRemovalGuard = nil
            cooldownHardcoreGeneration = nil
            retryAnchor = nil
            wake = nil
            offset = nil
            wakeUnavailable = false
            carried = 0
            prepareWindows(windowNow, calendar: calendar)
            // Preserve the successor's original start, not the delivery time.
            let start = windows?.first?.start ?? windowNow
            let since = max(0, min(elapsed - Self.cooldown, windowNow.timeIntervalSince(start)))
            carried = max(0, since - now.monotonic)
            anchor = .init(wall: now.wall.addingTimeInterval(-since),
                           monotonic: max(0, now.monotonic - since), bootID: now.bootID)
            generation = windows?.first?.generation ?? UUID()
        } else {
            // Evaluate an active daytime threshold callback before window eviction when the
            // active window is still open on trusted monotonic time (CORE-P1-3), then refresh
            // future windows on `windowNow` so same-boot forward wall jumps cannot wipe metering.
            if let window = windows?.first, activity == meter, threshold == event,
               windowNow >= window.start, windowNow < window.end {
                let thresholdElapsedOK = measured.confirmedReboot
                    ? (now.wall >= window.start && now.wall < window.end && now.wall.timeIntervalSince(window.start) >= 300)
                    : (windowNow.timeIntervalSince(window.start) >= 300)
                guard self.elapsed(at: now) >= 300, thresholdElapsedOK else {
                    resetMeter(now)
                    return
                }
                cooling = true
                retryAnchor = nil
                generation = UUID()
                anchor = now
                carried = 0
                usageRegistered = false
                wake = now.wall.addingTimeInterval(Self.cooldown)
                offset = calendar.timeZone.secondsFromGMT(for: now.wall.addingTimeInterval(Self.cooldown))
                scheduleSuccessor()
                return
            }
            prepareWindows(windowNow, calendar: calendar)
        }
        guard let window = windows?.first, activity == meter, threshold == event,
              windowNow >= window.start, windowNow < window.end else { return }
        let windowElapsedOK = measured.confirmedReboot
            ? (now.wall >= window.start && now.wall < window.end && now.wall.timeIntervalSince(window.start) >= 300)
            : (windowNow.timeIntervalSince(window.start) >= 300)
        guard self.elapsed(at: now) >= 300, windowElapsedOK else {
            // An impossible one-shot event may have consumed the OS threshold.
            // Replace only that exact pair; duplicates cannot reset the new meter.
            resetMeter(now)
            return
        }
        cooling = true
        retryAnchor = nil
        generation = UUID()
        anchor = now
        carried = 0
        usageRegistered = false
        wake = now.wall.addingTimeInterval(Self.cooldown)
        offset = calendar.timeZone.secondsFromGMT(for: now.wall.addingTimeInterval(Self.cooldown))
        scheduleSuccessor()
    }

    private mutating func scheduleSuccessor() {
        guard let wake, let first = windows?.first, wake > first.day else { return }
        if wake >= first.end {
            windows?.removeFirst()
        } else {
            windows?[0].generation = UUID()
            windows?[0].start = Date(timeIntervalSince1970: ceil(wake.timeIntervalSince1970))
        }
    }

    mutating func resetMeter(_ now: FlintLedgerInstant) {
        displaced = (displaced ?? []).union([meter])
        if let activeRetry = validRetryReceipt?.name {
            displaced = (displaced ?? []).union([activeRetry])
            retryReceipt = nil
        }
        generation = UUID()
        usageRegistered = false
        removalGuardPending = nil
        if windows?.isEmpty == false { windows?[0].generation = generation }
        wakeUnavailable = false
        carried = 0
        anchor = now
    }

    var hasPendingCleanup: Bool {
        !(displaced ?? []).isEmpty || !(cleanup ?? []).isEmpty
    }

    mutating func commitRegistration(_ result: InstagramRegistration.Result,
                                     plan: InstagramRegistration,
                                     observed: Set<String>,
                                     keepPendingForRemovalGuard: Bool = false) {
        var nextDisplaced = verifiedDisplaced.intersection(observed)
        let previousRetry = validRetryReceipt
        if let receipt = plan.retryReceipt,
           receipt.matches(owner: id, generation: generation),
           cooling,
           result.keep.contains(receipt.name),
           observed.contains(receipt.name) {
            if let previousRetry, previousRetry.name != receipt.name, observed.contains(previousRetry.name) {
                nextDisplaced.insert(previousRetry.name)
            }
            nextDisplaced.remove(receipt.name)
            retryReceipt = receipt
        } else if let previousRetry, observed.contains(previousRetry.name) {
            if result.canRetire {
                nextDisplaced.insert(previousRetry.name)
                retryReceipt = nil
            } else {
                retryReceipt = previousRetry
            }
        } else {
            retryReceipt = nil
        }
        let retiredNow = plan.retirements(result, inventory: observed)
        nextDisplaced.formUnion(retiredNow.subtracting(reservations))
        nextDisplaced.subtract(result.keep)
        displaced = nextDisplaced.isEmpty ? nil : nextDisplaced
        var nextCleanup = retiredNow
        if result.meter && result.wake {
            var prior = plan.priorCleanup
            if let existing = cleanup {
                prior.formUnion(existing.intersection(plan.owned).subtracting(protectedNames))
            }
            if let activeRetry = retryReceipt?.name {
                prior.remove(activeRetry)
            }
            nextCleanup.formUnion(
                prior.intersection(observed)
                    .subtracting(result.keep)
                    .subtracting(plan.required)
            )
        }
        cleanup = nextCleanup.isEmpty ? nil : nextCleanup
        needsRepair = !result.ready
        wakeUnavailable = cooling && !result.wake
        usageRegistered = result.meter
        let awaitingGuard = keepPendingForRemovalGuard && requiresRemovalGuard
        removalGuardPending = awaitingGuard ? true : nil
        pending = !Set(reservations).isDisjoint(with: observed) || awaitingGuard
    }

    mutating func pruneAbsent(from observed: Set<String>,
                              keepPendingForRemovalGuard: Bool = false) {
        if displaced != nil {
            let remaining = verifiedDisplaced.intersection(observed)
            self.displaced = remaining.isEmpty ? nil : remaining
        }
        if let cleanup {
            let remaining = cleanup.intersection(owned).intersection(observed)
            self.cleanup = remaining.isEmpty ? nil : remaining
        }
        if let receipt = retryReceipt,
           !receipt.matches(owner: id, generation: generation) || !cooling || !observed.contains(receipt.name) {
            retryReceipt = nil
        }
        let awaitingGuard = keepPendingForRemovalGuard && requiresRemovalGuard
        if awaitingGuard {
            removalGuardPending = true
        } else {
            removalGuardPending = nil
        }
        if pending == true, !installing, !retired, disabled != true,
           !awaitingGuard,
           Set(reservations).isDisjoint(with: observed) {
            pending = false
        }
    }
}

private extension KeyedDecodingContainer {
    // A damaged optional cleanup receipt proves no ownership. Keep the rest
    // of the ledger readable, including Emergency Pass and unrelated rules.
    func decodeIfPresent(_ type: InstagramCycle.RetryReceipt.Type, forKey key: Key) -> InstagramCycle.RetryReceipt? {
        try? decode(type, forKey: key)
    }
}
