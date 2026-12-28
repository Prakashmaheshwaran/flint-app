import Foundation

/// A live block currently in effect. Persisted to the App Group so the host app, the monitor
/// extension, and the shield extensions all agree on what's running and how hard it is to stop.
///
/// Everything after `monitorName` is optional and decoded with `decodeIfPresent` (synthesized
/// for optionals), so a session saved by an older build still loads; those sessions simply lack
/// the time-integrity anchors and are reconciled by wall clock alone.
public struct FlintActiveSession: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let startedAt: Date
    /// nil = open-ended until manually stopped.
    public let endsAt: Date?
    public let breakLevel: BreakLevel
    /// The `DeviceActivityName` currently registered for this session's auto-clear. Unique per
    /// registration (`flint.session.<token>`), so a callback from a replaced or re-registered
    /// activity can never be mistaken for this session's end. Older builds used the shared
    /// `flint.session` name; the monitor still recognizes it.
    public let monitorName: String
    /// Monotonic clock reading (seconds, includes device sleep, resets on reboot) at start —
    /// the anchor that reveals a wall-clock change while the session runs.
    public let monotonicStart: TimeInterval?
    /// Identifies the boot `monotonicStart` belongs to; nil when the OS doesn't expose one.
    public let bootSessionID: String?
    /// The time zone and UTC offset at `endsAt` that the auto-clear's wall-clock components
    /// were computed in. A change means the registered end no longer lands on `endsAt`.
    public let autoClearTimeZoneID: String?
    public let autoClearUTCOffset: Int?
    /// True when the session is shorter than DeviceActivity's 15-minute interval floor and its
    /// end is delivered by `intervalWillEndWarning` inside a padded 15-minute interval.
    public let usesEndWarning: Bool?
    /// How many times the auto-clear was re-registered because iOS ended it before `endsAt`
    /// (bounded, so a device that keeps misfiring can't drain the shared registration pool).
    public let rearmCount: Int?
    /// Re-registrations after forward wall-clock jumps (bounded on their own). nil = none yet.
    public let clockRearmCount: Int?
    /// When the auto-clear was last re-registered for any reason (spaces out repairs).
    public let lastRearmAt: Date?
    /// The protection-contract version the session was started under. nil = started by a build
    /// before ADR-012, so it keeps that build's promised rights until it ends (ADR-012 §12).
    public let contractVersion: Int?
    /// `FlintSessionOrigin` raw value of the request that started it (ADR-012 §11).
    public let origin: String?
    /// The automation that owns it (the Focus filter), for owner-ended stops.
    public let ownerID: String?
    /// The committed length in seconds (ADR-012 §9 "duration remaining"). nil for sessions saved
    /// before it was recorded: their planned length is `endsAt − startedAt`.
    public let plannedDuration: TimeInterval?
    /// The start request that created this session, so a retried request returns it instead of
    /// minting a new id and deadline (PC-03/PC-10).
    public let startRequestID: String?
    /// Last durable remaining-time observation. Optional for pre-checkpoint records (R-05).
    public let remainingCheckpoint: FlintSessionRemainingCheckpoint?
    /// A bounded natural end observed while the policy ledger was unavailable. Keep the exact
    /// record until a generation tombstone can commit; it never authorizes a second release.
    public let naturalEndObservedAt: Date?
    /// Disclosed opt-in frozen at acceptance. Missing in older documents means not opted in.
    public let removalGuard: Bool?
    public let hardcoreGeneration: UUID?
    public let allFiniteGuard: UUID?
    /// The frozen phase plan of a Pomodoro chain (F01). nil = an ordinary single session; old
    /// records decode without it and keep behaving as before.
    public let pomodoro: FlintPomodoroPlan?
    /// The highest phase index whose planned-rest transitions were already reported to history.
    /// Persisted on the record so duplicate callbacks from the host and the monitor, or a replayed
    /// callback, emit each rest's events once. An observation, not a commitment.
    public let pomodoroObservedPhase: Int?
    /// True when this session keeps only its selection's applications available and blocks
    /// everything else Screen Time can shield (an Allow List session). Missing/absent means a
    /// block list, so every record saved before allow lists decodes unchanged.
    public let allowListMode: Bool?
    /// Disclosed opt-in typing-check friction for Harder early stops, frozen at session start.
    /// Always nil for Easy and Hardcore; decoded with `decodeIfPresent` so older records decode
    /// as nil (disabled).
    public let typingChallenge: Bool?

    public static let currentContractVersion = 1

    public init(
        id: String = UUID().uuidString,
        name: String,
        startedAt: Date,
        endsAt: Date?,
        breakLevel: BreakLevel,
        monitorName: String,
        monotonicStart: TimeInterval? = nil,
        bootSessionID: String? = nil,
        autoClearTimeZoneID: String? = nil,
        autoClearUTCOffset: Int? = nil,
        usesEndWarning: Bool? = nil,
        rearmCount: Int? = nil,
        lastRearmAt: Date? = nil,
        contractVersion: Int? = nil,
        origin: String? = nil,
        ownerID: String? = nil,
        plannedDuration: TimeInterval? = nil,
        startRequestID: String? = nil,
        clockRearmCount: Int? = nil,
        remainingCheckpoint: FlintSessionRemainingCheckpoint? = nil,
        naturalEndObservedAt: Date? = nil,
        removalGuard: Bool? = nil,
        allFiniteGuard: UUID? = nil,
        hardcoreGeneration: UUID? = nil,
        pomodoro: FlintPomodoroPlan? = nil,
        pomodoroObservedPhase: Int? = nil,
        allowListMode: Bool? = nil,
        typingChallenge: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.breakLevel = breakLevel
        self.monitorName = monitorName
        self.monotonicStart = monotonicStart
        self.bootSessionID = bootSessionID
        self.autoClearTimeZoneID = autoClearTimeZoneID
        self.autoClearUTCOffset = autoClearUTCOffset
        self.usesEndWarning = usesEndWarning
        self.rearmCount = rearmCount
        self.lastRearmAt = lastRearmAt
        self.contractVersion = contractVersion
        self.origin = origin
        self.ownerID = ownerID
        self.plannedDuration = plannedDuration
        self.startRequestID = startRequestID
        self.clockRearmCount = clockRearmCount
        self.remainingCheckpoint = remainingCheckpoint
        self.naturalEndObservedAt = naturalEndObservedAt
        self.removalGuard = removalGuard
        self.allFiniteGuard = allFiniteGuard
        self.hardcoreGeneration = hardcoreGeneration
        self.pomodoro = pomodoro
        self.pomodoroObservedPhase = pomodoroObservedPhase
        self.allowListMode = allowListMode
        self.typingChallenge = typingChallenge
    }

    /// True only for a positively recorded Allow List session. A missing field is a block list.
    public var isAllowList: Bool { allowListMode == true }

    /// True only for a Harder session that froze the opt-in typing challenge at start.
    public var requiresTypingChallenge: Bool {
        breakLevel == .harder && typingChallenge == true
    }

    /// Time left on the commitment, by the clock ADR-012 §9 trusts: within the boot that started
    /// the latest checkpoint, monotonic elapsed time governs. At the first observation after a
    /// reboot use min(saved remaining, wall remaining), then `checkpointed` anchors that bounded
    /// duration to the new boot. Legacy records use their start anchor or planned/wall fallback.
    public func logicalRemaining(clock: FlintClock) -> TimeInterval? {
        guard let endsAt else { return nil }
        let planned = max(0, plannedDuration ?? endsAt.timeIntervalSince(startedAt))
        if let checkpoint = remainingCheckpoint {
            if let elapsed = checkpoint.elapsed(clock: clock) {
                return max(0, min(planned, checkpoint.remaining - checkpoint.overrun - elapsed))
            }
            return min(planned, checkpoint.remaining, max(0, endsAt.timeIntervalSince(clock.now())))
        }
        if let start = monotonicStart, FlintClock.isSameBootCandidate(bootSessionID, clock.bootSessionID()) {
            let elapsed = clock.monotonic() - start
            if elapsed.isFinite && elapsed >= 0 { return max(0, planned - elapsed) }
        }
        return min(planned, max(0, endsAt.timeIntervalSince(clock.now())))
    }

    /// How long ago the logical deadline passed (negative before it), for callback latency
    /// diagnostics: monotonic within the boot, else the wall end. Unlike `logicalRemaining` it
    /// isn't capped at the planned length; callers gate on `isLogicallyExpired`. nil if open-ended.
    public func logicalOverrun(clock: FlintClock) -> TimeInterval? {
        guard let endsAt else { return nil }
        let planned = max(0, plannedDuration ?? endsAt.timeIntervalSince(startedAt))
        if let checkpoint = remainingCheckpoint {
            if let elapsed = checkpoint.elapsed(clock: clock) {
                return elapsed - checkpoint.remaining + checkpoint.overrun
            }
            if let remaining = logicalRemaining(clock: clock), remaining > 0 { return -remaining }
            return max(checkpoint.overrun, clock.now().timeIntervalSince(endsAt))
        }
        if let start = monotonicStart, FlintClock.isSameBootCandidate(bootSessionID, clock.bootSessionID()) {
            let elapsed = clock.monotonic() - start
            if elapsed.isFinite && elapsed >= 0 { return elapsed - planned }
        }
        return clock.now().timeIntervalSince(endsAt)
    }

    /// Observe and preserve remaining time before a reconcile, registration repair or callback.
    /// Persist this value under the session transition lock. A later boot can never recover more
    /// than this checkpoint, even when wall time rolls back near expiry (PC-55/58).
    public func checkpointed(clock: FlintClock, naturalEndObservedAt: Date? = nil) -> FlintActiveSession {
        // Derive the value and its anchor from one observation. Re-reading the real monotonic
        // clock between those operations would move the deadline later by the read latency.
        let observation = FlintLedgerInstant(clock: clock)
        let clock = FlintClock(now: { observation.wall }, monotonic: { observation.monotonic },
                               bootSessionID: { observation.bootID }, calendar: clock.calendar)
        guard let remaining = logicalRemaining(clock: clock) else { return self }
        let sameBoot: Bool
        if let checkpoint = remainingCheckpoint { sameBoot = checkpoint.elapsed(clock: clock) != nil }
        else {
            sameBoot = FlintClock.isSameBootCandidate(bootSessionID, clock.bootSessionID())
                && monotonicStart.map {
                    let delta = clock.monotonic() - $0
                    return delta.isFinite && delta >= 0
                } == true
        }
        let checkpoint = FlintSessionRemainingCheckpoint(
            remaining: remaining, wall: clock.now(), monotonic: clock.monotonic(),
            bootID: clock.bootSessionID(), overrun: max(0, logicalOverrun(clock: clock) ?? 0),
            timeUncertain: remainingCheckpoint?.timeUncertain == true || !sameBoot)
        return FlintActiveSession(
            id: id, name: name, startedAt: startedAt, endsAt: endsAt, breakLevel: breakLevel,
            monitorName: monitorName, monotonicStart: monotonicStart, bootSessionID: bootSessionID,
            autoClearTimeZoneID: autoClearTimeZoneID, autoClearUTCOffset: autoClearUTCOffset,
            usesEndWarning: usesEndWarning, rearmCount: rearmCount, lastRearmAt: lastRearmAt,
            contractVersion: contractVersion, origin: origin, ownerID: ownerID,
            plannedDuration: plannedDuration, startRequestID: startRequestID,
            clockRearmCount: clockRearmCount, remainingCheckpoint: checkpoint,
            naturalEndObservedAt: naturalEndObservedAt ?? self.naturalEndObservedAt,
            removalGuard: removalGuard, allFiniteGuard: allFiniteGuard, hardcoreGeneration: hardcoreGeneration, pomodoro: pomodoro,
            pomodoroObservedPhase: pomodoroObservedPhase, allowListMode: allowListMode,
            typingChallenge: typingChallenge)
    }

    /// Whether the commitment is over by `logicalRemaining` (allowing `slack` for the whole-second
    /// rounding of the registered interval). Open-ended sessions never expire.
    public func isLogicallyExpired(clock: FlintClock, slack: TimeInterval = 0) -> Bool {
        guard let remaining = logicalRemaining(clock: clock) else { return false }
        return remaining <= slack
    }

    /// The wall-clock end equivalent to the logical remaining time, for display and OS
    /// registration after a same-boot clock change.
    public func logicalEnd(clock: FlintClock) -> Date? {
        logicalRemaining(clock: clock).map { clock.now().addingTimeInterval($0) }
    }

    /// `logicalEnd` for display, publication and cause identity: the recorded wall end while the
    /// clock is steady (so it doesn't jitter between reads), the logical end in whole seconds
    /// after a real discontinuity. Later than `clock.now()` exactly while time remains.
    public func stableLogicalEnd(clock: FlintClock) -> Date? {
        guard let remaining = logicalRemaining(clock: clock) else { return nil }
        let now = clock.now()
        let end = now.addingTimeInterval(remaining)
        guard remaining > 0 else { return min(end, endsAt ?? end) }
        if let endsAt, endsAt > now,
           abs(end.timeIntervalSince(endsAt)) <= FlintTimeIntegrity.discontinuityThreshold { return endsAt }
        return FlintSessionAutoClearPlan.wholeSecond(atOrAfter: end)
    }

    /// Whether the session still enforces: by logical time when a clock is given (ADR-012 §9),
    /// else by its wall end at `now`, for pure callers that hold only a date.
    public func isEnforcing(at now: Date, clock: FlintClock?) -> Bool {
        guard let clock else { return !isExpired(at: now) }
        return !isLogicallyExpired(clock: clock)
    }

    public var isExpired: Bool { isExpired(at: Date()) }

    public func isExpired(at now: Date) -> Bool {
        guard let endsAt else { return false }
        return now >= endsAt
    }

    /// Seconds left, or 0 if open-ended/expired.
    public var remaining: TimeInterval { remaining(at: Date()) }

    public func remaining(at now: Date) -> TimeInterval {
        guard let endsAt else { return 0 }
        return max(0, endsAt.timeIntervalSince(now))
    }

    /// The same session with its auto-clear re-registered under `monitorName` for `plan`.
    func rearmed(
        monitorName: String,
        plan: FlintSessionAutoClearPlan,
        at date: Date,
        countsTowardLimit: Bool,
        countsTowardClockLimit: Bool = false,
        endsAt newEnd: Date? = nil
    ) -> FlintActiveSession {
        FlintActiveSession(
            id: id, name: name, startedAt: startedAt, endsAt: newEnd ?? endsAt, breakLevel: breakLevel,
            monitorName: monitorName, monotonicStart: monotonicStart, bootSessionID: bootSessionID,
            autoClearTimeZoneID: plan.timeZoneIdentifier, autoClearUTCOffset: plan.utcOffsetAtEnd,
            usesEndWarning: plan.usesEndWarning,
            rearmCount: (rearmCount ?? 0) + (countsTowardLimit ? 1 : 0),
            lastRearmAt: date,
            contractVersion: contractVersion,
            origin: origin,
            ownerID: ownerID,
            plannedDuration: plannedDuration ?? endsAt.map { $0.timeIntervalSince(startedAt) },
            startRequestID: startRequestID,
            clockRearmCount: countsTowardClockLimit ? (clockRearmCount ?? 0) + 1 : clockRearmCount,
            remainingCheckpoint: remainingCheckpoint,
            naturalEndObservedAt: naturalEndObservedAt,
            removalGuard: removalGuard, allFiniteGuard: allFiniteGuard, hardcoreGeneration: hardcoreGeneration,
            pomodoro: pomodoro,
            pomodoroObservedPhase: pomodoroObservedPhase,
            allowListMode: allowListMode,
            typingChallenge: typingChallenge
        )
    }

    /// The same session with a strictly extended end time, planned duration, fresh auto-clear
    /// registration, and remaining checkpoint. Preserves every immutable commitment field
    /// (`id`, `name`, `startedAt`, `breakLevel`, `monotonicStart`, `bootSessionID`,
    /// `contractVersion`, `origin`, `ownerID`, `startRequestID`, `removalGuard`,
    /// `allFiniteGuard`, `hardcoreGeneration`, `pomodoro`, `allowListMode`, `typingChallenge`).
    func extended(
        endsAt newEnd: Date,
        plannedDuration newPlannedDuration: TimeInterval,
        monitorName newMonitorName: String,
        plan: FlintSessionAutoClearPlan,
        checkpoint: FlintSessionRemainingCheckpoint,
        lastRearmAt: Date
    ) -> FlintActiveSession {
        FlintActiveSession(
            id: id, name: name, startedAt: startedAt, endsAt: newEnd, breakLevel: breakLevel,
            monitorName: newMonitorName, monotonicStart: monotonicStart, bootSessionID: bootSessionID,
            autoClearTimeZoneID: plan.timeZoneIdentifier, autoClearUTCOffset: plan.utcOffsetAtEnd,
            usesEndWarning: plan.usesEndWarning,
            rearmCount: rearmCount,
            lastRearmAt: lastRearmAt,
            contractVersion: contractVersion,
            origin: origin,
            ownerID: ownerID,
            plannedDuration: newPlannedDuration,
            startRequestID: startRequestID,
            clockRearmCount: clockRearmCount,
            remainingCheckpoint: checkpoint,
            naturalEndObservedAt: naturalEndObservedAt,
            removalGuard: removalGuard,
            allFiniteGuard: allFiniteGuard,
            hardcoreGeneration: hardcoreGeneration,
            pomodoro: pomodoro,
            pomodoroObservedPhase: pomodoroObservedPhase,
            allowListMode: allowListMode,
            typingChallenge: typingChallenge
        )
    }

    /// The same session with a new planned-rest observation marker (F01). History dedup only:
    /// it never changes what the session commits or enforces.
    public func observingPomodoroPhase(_ index: Int?) -> FlintActiveSession {
        FlintActiveSession(
            id: id, name: name, startedAt: startedAt, endsAt: endsAt, breakLevel: breakLevel,
            monitorName: monitorName, monotonicStart: monotonicStart, bootSessionID: bootSessionID,
            autoClearTimeZoneID: autoClearTimeZoneID, autoClearUTCOffset: autoClearUTCOffset,
            usesEndWarning: usesEndWarning, rearmCount: rearmCount, lastRearmAt: lastRearmAt,
            contractVersion: contractVersion, origin: origin, ownerID: ownerID,
            plannedDuration: plannedDuration, startRequestID: startRequestID,
            clockRearmCount: clockRearmCount, remainingCheckpoint: remainingCheckpoint,
            naturalEndObservedAt: naturalEndObservedAt, removalGuard: removalGuard,
            allFiniteGuard: allFiniteGuard, hardcoreGeneration: hardcoreGeneration,
            pomodoro: pomodoro, pomodoroObservedPhase: index, allowListMode: allowListMode,
            typingChallenge: typingChallenge)
    }

    /// The same session with an updated clock-rearm counter, preserving every commitment field
    /// (including `allowListMode`, `typingChallenge`, removal guards, and the frozen Pomodoro plan).
    func withClockRearmCount(_ count: Int?) -> FlintActiveSession {
        FlintActiveSession(
            id: id, name: name, startedAt: startedAt, endsAt: endsAt, breakLevel: breakLevel,
            monitorName: monitorName, monotonicStart: monotonicStart, bootSessionID: bootSessionID,
            autoClearTimeZoneID: autoClearTimeZoneID, autoClearUTCOffset: autoClearUTCOffset,
            usesEndWarning: usesEndWarning, rearmCount: rearmCount, lastRearmAt: lastRearmAt,
            contractVersion: contractVersion, origin: origin, ownerID: ownerID,
            plannedDuration: plannedDuration, startRequestID: startRequestID,
            clockRearmCount: count, remainingCheckpoint: remainingCheckpoint,
            naturalEndObservedAt: naturalEndObservedAt, removalGuard: removalGuard,
            allFiniteGuard: allFiniteGuard, hardcoreGeneration: hardcoreGeneration,
            pomodoro: pomodoro, pomodoroObservedPhase: pomodoroObservedPhase,
            allowListMode: allowListMode, typingChallenge: typingChallenge)
    }

    // MARK: Pomodoro phase (F01)

    /// Trusted logical elapsed time of a Pomodoro chain: `plannedDuration − logicalRemaining`.
    /// nil for an ordinary session, an open-ended one, or a record without a frozen plan.
    public func pomodoroElapsed(clock: FlintClock) -> TimeInterval? {
        guard pomodoro != nil, let remaining = logicalRemaining(clock: clock) else { return nil }
        let planned = max(0, plannedDuration ?? endsAt.map { $0.timeIntervalSince(startedAt) } ?? 0)
        return max(0, min(planned, planned - remaining))
    }

    /// The chain's current phase, derived only from trusted elapsed time. A wall-clock change, a
    /// process restart or a bounded reboot re-anchor can only move this forward.
    public func pomodoroPhase(clock: FlintClock) -> FlintPomodoroPlan.Position? {
        guard let plan = pomodoro, let elapsed = pomodoroElapsed(clock: clock) else { return nil }
        return plan.phaseAt(elapsed: elapsed)
    }

    /// Whether the parent is in a planned rest right now: its own store stops enforcing.
    public func isInPomodoroRest(clock: FlintClock) -> Bool {
        pomodoroPhase(clock: clock)?.phase?.isRest == true
    }
}
