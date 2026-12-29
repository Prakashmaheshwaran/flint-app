import Foundation

/// Outcome of `FlintSessionController.extendActiveSession(expectedSessionID:additionalMinutes:)`.
/// Strict monotonic duration extension (`newEndsAt > currentEndsAt`) for timed, non-Pomodoro
/// focus sessions (Block List and Allow List) across Easy, Harder, and Hardcore break levels.
public enum FlintSessionExtendOutcome: Equatable, Sendable {
    /// Extension committed: new monitor armed, authority ledger & projection updated, old monitor
    /// retired, removal guard reconciled, status published, and `.extended` lifecycle emitted.
    case extended(session: FlintActiveSession, previousEndsAt: Date, addedMinutes: Int)
    /// Requested `additionalMinutes <= 0`.
    case nonPositiveDuration
    /// Requested extension would exceed the calendar- and DST-aware 23h 59m cap.
    case durationCapExceeded(maxAddableMinutes: Int, maxDurationMinutes: Int)
    /// No active focus session is running.
    case noActiveSession
    /// The expected session already ended (logically expired, natural end observed, or tombstoned).
    case sessionEnded
    /// A different session is now active (`active.id != expectedSessionID`).
    case sessionChanged
    /// Open-ended sessions (`endsAt == nil`) have no end time to extend.
    case openEndedSession
    /// Pomodoro chains have frozen phase plans and are not extended mid-chain.
    case notAllowedForPomodoro
    /// An ordinary 5-minute break is currently active or restoring.
    case ordinaryBreakActive
    /// Removal Guard (`removalGuard` or `allFiniteGuard`) has a pending deferred-off request.
    case removalGuardOffPending(until: Date?)
    /// Screen Time authorization is not currently approved.
    case notAuthorized
    /// Emergency Pass recovery is currently suspending protection.
    case recoverySuspended
    /// Another process held the session-transition lock past its timeout.
    case transitionBusy
    /// `DeviceActivityCenter.startMonitoring` failed or a DST fall-back repeated-hour span would
    /// produce `intervalStart == intervalEnd`; existing end time and monitor stayed untouched.
    case armingFailed
    /// Storage, authority ledger, grants, frozen selection, or projection/rollback failed closed.
    case unavailable
}

/// Live end-time preview shared between `FlintSessionExtensionMath` and `ExtendSessionSheet`.
public struct FlintSessionExtensionPreview: Equatable, Sendable {
    public let currentEnd: Date
    public let newEnd: Date
    public let crossesMidnight: Bool
    public let newRemaining: TimeInterval
    public let maxAddableMinutes: Int

    public init(
        currentEnd: Date,
        newEnd: Date,
        crossesMidnight: Bool,
        newRemaining: TimeInterval,
        maxAddableMinutes: Int
    ) {
        self.currentEnd = currentEnd
        self.newEnd = newEnd
        self.crossesMidnight = crossesMidnight
        self.newRemaining = newRemaining
        self.maxAddableMinutes = maxAddableMinutes
    }
}

/// Pure calendar- and DST-aware duration extension math shared by Core and UI (`INV-E1`, `INV-E3`).
///
/// `DeviceActivitySchedule` takes wall-clock `[.hour, .minute, .second]` components without a date,
/// so both the real elapsed span `newEnd - start` and the local wall-clock span
/// `(newEnd - start) + (offsetEnd - offsetStart)` must not exceed `23h 59m` (`86,340s`).
public enum FlintSessionExtensionMath {
    public static let maxDurationSeconds: TimeInterval = FlintSessionAutoClearPlan.maximumDuration
    public static let maxDurationMinutes: Int = Int(FlintSessionAutoClearPlan.maximumDuration / 60)

    public struct Evaluation: Equatable, Sendable {
        public let start: Date
        public let newEnd: Date
        public let newRemaining: TimeInterval
        public let realSpan: TimeInterval
        public let wallClockSpan: TimeInterval
        public let offsetStart: Int
        public let offsetEnd: Int
        public let isWithinCap: Bool
        public let isFallBackZeroWallSpan: Bool

        public init(
            start: Date,
            newEnd: Date,
            newRemaining: TimeInterval,
            realSpan: TimeInterval,
            wallClockSpan: TimeInterval,
            offsetStart: Int,
            offsetEnd: Int,
            isWithinCap: Bool,
            isFallBackZeroWallSpan: Bool
        ) {
            self.start = start
            self.newEnd = newEnd
            self.newRemaining = newRemaining
            self.realSpan = realSpan
            self.wallClockSpan = wallClockSpan
            self.offsetStart = offsetStart
            self.offsetEnd = offsetEnd
            self.isWithinCap = isWithinCap
            self.isFallBackZeroWallSpan = isFallBackZeroWallSpan
        }
    }

    /// Snaps values within 1 microsecond of a whole second (floating-point addition noise) to
    /// that whole second; genuinely fractional dates round up so the scheduled end never fires
    /// before the logical deadline.
    static func wholeSecondEnd(_ date: Date) -> Date {
        let ref = date.timeIntervalSinceReferenceDate
        guard ref.isFinite else { return date }
        let nearest = ref.rounded()
        if abs(ref - nearest) < 1e-6 {
            return Date(timeIntervalSinceReferenceDate: nearest)
        }
        return FlintSessionAutoClearPlan.wholeSecond(atOrAfter: date)
    }

    /// Evaluates a candidate `additionalMinutes` for `active` at `clock`.
    /// Returns `nil` if the session is open-ended, expired, or has non-finite remaining time.
    public static func evaluate(
        for active: FlintActiveSession,
        additionalMinutes: Int,
        clock: FlintClock
    ) -> Evaluation? {
        guard active.endsAt != nil,
              let currentRemaining = active.logicalRemaining(clock: clock),
              currentRemaining.isFinite,
              currentRemaining > 0 else {
            return nil
        }
        let now = clock.now()
        guard now.timeIntervalSince1970.isFinite else { return nil }
        let start = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: now)
        let calendar = clock.calendar()
        return evaluate(
            now: now,
            start: start,
            currentRemaining: currentRemaining,
            additionalMinutes: additionalMinutes,
            calendar: calendar
        )
    }

    static func evaluate(
        now: Date,
        start: Date,
        currentRemaining: TimeInterval,
        additionalMinutes: Int,
        calendar: Calendar
    ) -> Evaluation? {
        guard additionalMinutes >= 1 else { return nil }
        let additionalSeconds = TimeInterval(additionalMinutes) * 60.0
        let newRemaining = currentRemaining + additionalSeconds
        guard newRemaining.isFinite, newRemaining > currentRemaining else { return nil }
        let newEnd = wholeSecondEnd(now.addingTimeInterval(newRemaining))
        guard newEnd.timeIntervalSince1970.isFinite else { return nil }
        let realSpan = newEnd.timeIntervalSince(start)
        let offsetStart = calendar.timeZone.secondsFromGMT(for: start)
        let offsetEnd = calendar.timeZone.secondsFromGMT(for: newEnd)
        let wallClockSpan = FlintSessionAutoClearPlan.wallClockSpan(from: start, to: newEnd, in: calendar)
        let withinCap = realSpan.isFinite
            && wallClockSpan.isFinite
            && realSpan > 0
            && newRemaining <= maxDurationSeconds
            && realSpan <= maxDurationSeconds
            && wallClockSpan <= maxDurationSeconds
        let isFallBackZeroWallSpan = FlintSessionAutoClearPlan.isFallBackZeroWallSpan(
            from: start,
            to: newEnd,
            in: calendar
        )
        return Evaluation(
            start: start,
            newEnd: newEnd,
            newRemaining: newRemaining,
            realSpan: realSpan,
            wallClockSpan: wallClockSpan,
            offsetStart: offsetStart,
            offsetEnd: offsetEnd,
            isWithinCap: withinCap,
            isFallBackZeroWallSpan: isFallBackZeroWallSpan
        )
    }

    /// Exact largest non-negative integer `m` satisfying both `realSpan <= 23h 59m` and
    /// `wallClockSpan <= 23h 59m` in `clock.calendar()`.
    public static func maxAddableMinutes(
        for active: FlintActiveSession,
        clock: FlintClock
    ) -> Int {
        guard active.endsAt != nil,
              active.pomodoro == nil,
              let currentRemaining = active.logicalRemaining(clock: clock),
              currentRemaining.isFinite,
              currentRemaining > 0 else {
            return 0
        }
        let now = clock.now()
        guard now.timeIntervalSince1970.isFinite else { return 0 }
        let start = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: now)
        let calendar = clock.calendar()
        let rawUpper = Int(floor((maxDurationSeconds - currentRemaining) / 60.0)) + 1
        let upper = min(maxDurationMinutes, max(0, rawUpper))
        guard upper >= 1 else { return 0 }
        for candidate in stride(from: upper, through: 1, by: -1) {
            if let eval = evaluate(
                now: now,
                start: start,
                currentRemaining: currentRemaining,
                additionalMinutes: candidate,
                calendar: calendar
            ), eval.isWithinCap {
                return candidate
            }
        }
        return 0
    }

    /// Computes a calendar-aware live end-time preview for UI display.
    public static func previewEnd(
        for active: FlintActiveSession,
        additionalMinutes: Int,
        clock: FlintClock
    ) -> FlintSessionExtensionPreview? {
        guard let currentEnd = active.stableLogicalEnd(clock: clock) ?? active.endsAt else {
            return nil
        }
        let maxAddable = maxAddableMinutes(for: active, clock: clock)
        guard let eval = evaluate(for: active, additionalMinutes: additionalMinutes, clock: clock) else {
            return nil
        }
        let calendar = clock.calendar()
        let crossesMidnight = !calendar.isDate(eval.newEnd, inSameDayAs: currentEnd)
        return FlintSessionExtensionPreview(
            currentEnd: currentEnd,
            newEnd: eval.newEnd,
            crossesMidnight: crossesMidnight,
            newRemaining: eval.newRemaining,
            maxAddableMinutes: maxAddable
        )
    }
}
