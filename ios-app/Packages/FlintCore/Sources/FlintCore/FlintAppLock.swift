import Combine
import Foundation

/// Visual and spoken formatting for App Lock brute-force wait countdowns (PIN-U-05).
public enum FlintPINLockoutFormatting {
    /// Whole remaining seconds rounded up while a wait is active (`0` once expired).
    public static func wholeSeconds(remaining: TimeInterval) -> Int {
        guard remaining.isFinite, remaining > 0 else { return 0 }
        return max(1, Int(ceil(remaining)))
    }

    /// Compact tabular visual text for `.monospacedDigit()` rendering.
    public static func visualCountdown(remaining: TimeInterval) -> String {
        let total = wholeSeconds(remaining: remaining)
        guard total > 0 else { return "" }
        let minutes = total / 60
        let seconds = total % 60
        if minutes == 0 {
            return "Try again in \(seconds)s"
        }
        return String(format: "Try again in %dm %02ds", minutes, seconds)
    }

    /// Natural singular/plural spoken English duration (e.g. "1 second", "4 minutes and 12 seconds").
    public static func spokenDuration(remaining: TimeInterval) -> String {
        let total = wholeSeconds(remaining: remaining)
        guard total > 0 else { return "0 seconds" }
        let minutes = total / 60
        let seconds = total % 60
        if minutes == 0 {
            return seconds == 1 ? "1 second" : "\(seconds) seconds"
        }
        let minuteText = minutes == 1 ? "1 minute" : "\(minutes) minutes"
        if seconds == 0 {
            return minuteText
        }
        let secondText = seconds == 1 ? "1 second" : "\(seconds) seconds"
        return "\(minuteText) and \(secondText)"
    }

    /// Natural spoken English countdown for VoiceOver `.accessibilityLabel` and announcements.
    public static func spokenCountdown(remaining: TimeInterval) -> String {
        guard wholeSeconds(remaining: remaining) > 0 else { return "" }
        return "Try again in \(spokenDuration(remaining: remaining))"
    }

    public static func wrongPINMessage(attemptsBeforeLockout: Int) -> String {
        if attemptsBeforeLockout == 1 {
            return "Incorrect PIN. 1 try left before a short wait."
        }
        return "Incorrect PIN"
    }

    public static func lockoutEnteredAnnouncement(
        remaining: TimeInterval,
        includesRecoveryHint: Bool
    ) -> String {
        let base = "Too many wrong PIN tries. \(spokenCountdown(remaining: remaining))."
        if includesRecoveryHint {
            return "\(base) Emergency Pass and recovery is still available."
        }
        return base
    }
}

/// Transition-only VoiceOver announcement state machine for PIN entry and lockout countdowns.
/// Guarantees zero per-second countdown chatter while announcing wrong PINs, lockout entry,
/// an optional single 1-minute milestone on long waits (>= 2m), and lockout expiry.
public struct FlintPINAnnouncementTracker: Equatable, Sendable {
    public private(set) var wasLockedOut = false
    public private(set) var initialLockoutSeconds = 0
    public private(set) var announcedOneMinuteMilestone = false

    public init() {}

    /// Synchronize initial state (e.g. when a view appears already locked out) without announcing.
    public mutating func sync(remaining: TimeInterval) {
        let seconds = FlintPINLockoutFormatting.wholeSeconds(remaining: remaining)
        if seconds > 0 {
            if !wasLockedOut {
                wasLockedOut = true
                initialLockoutSeconds = seconds
                announcedOneMinuteMilestone = seconds <= 60
            }
        } else {
            wasLockedOut = false
            initialLockoutSeconds = 0
            announcedOneMinuteMilestone = false
        }
    }

    /// Returns the single announcement to post after a rejected PIN submission.
    public mutating func onFailedAttempt(
        remaining: TimeInterval,
        attemptsBeforeLockout: Int,
        includesRecoveryHint: Bool
    ) -> String {
        let seconds = FlintPINLockoutFormatting.wholeSeconds(remaining: remaining)
        if seconds > 0 {
            wasLockedOut = true
            initialLockoutSeconds = seconds
            announcedOneMinuteMilestone = seconds <= 60
            return FlintPINLockoutFormatting.lockoutEnteredAnnouncement(
                remaining: remaining,
                includesRecoveryHint: includesRecoveryHint
            )
        }
        return FlintPINLockoutFormatting.wrongPINMessage(attemptsBeforeLockout: attemptsBeforeLockout)
    }

    /// Evaluates a 1-second UI tick and emits an announcement ONLY on state transitions.
    public mutating func onTick(
        remaining: TimeInterval,
        includesRecoveryHint: Bool
    ) -> String? {
        let seconds = FlintPINLockoutFormatting.wholeSeconds(remaining: remaining)
        if seconds > 0 {
            if !wasLockedOut {
                wasLockedOut = true
                initialLockoutSeconds = seconds
                announcedOneMinuteMilestone = seconds <= 60
                return FlintPINLockoutFormatting.lockoutEnteredAnnouncement(
                    remaining: remaining,
                    includesRecoveryHint: includesRecoveryHint
                )
            }
            if initialLockoutSeconds >= 120 && !announcedOneMinuteMilestone && seconds <= 60 {
                announcedOneMinuteMilestone = true
                return "1 minute remaining before you can try your PIN again."
            }
            return nil
        }
        guard wasLockedOut else { return nil }
        wasLockedOut = false
        initialLockoutSeconds = 0
        announcedOneMinuteMilestone = false
        return "You can try your PIN again."
    }

    public mutating func reset() {
        wasLockedOut = false
        initialLockoutSeconds = 0
        announcedOneMinuteMilestone = false
    }
}

/// UI access to Flint only; this does not change OS Screen Time enforcement.
/// One instance is shared by the scene's gate and Settings. Inactive scenes are obscured;
/// only actual backgrounding re-locks and invalidates pending PIN-change authentication.
/// When PIN storage is unavailable, partial, or corrupt, the lock fails closed (P1-1).
/// Failed attempts across unlock, change, and remove share one monotonic progressive lockout (P1-2).
@MainActor
public final class FlintAppLock: ObservableObject {
    public enum Phase: Sendable { case active, inactive, background }

    public enum PINStatus: Equatable, Sendable {
        case notSet
        case set
        case unavailable
    }

    /// Explicit outcome for PIN authentication actions so UI callers distinguish wrong PINs
    /// from unavailable storage, active lockouts, and clear-write failures.
    public enum AuthOutcome: Equatable, Sendable {
        case succeeded
        case wrongPIN
        case lockedOut
        case unavailable
        case storageWriteFailed
        case rejected
    }

    public struct State: Equatable {
        public fileprivate(set) var pinStatus: PINStatus
        public fileprivate(set) var isLocked: Bool
        public fileprivate(set) var phase: Phase = .inactive
        public fileprivate(set) var failedAttempts: Int = 0
        public fileprivate(set) var lockoutCooldownSeconds: TimeInterval = 0
        public fileprivate(set) var lockoutAnchor: FlintLedgerInstant? = nil
        public fileprivate(set) var lockoutReanchoredAfterReboot: Bool = false

        public var pinIsSet: Bool { pinStatus == .set }

        public var isProtected: Bool {
            pinStatus == .unavailable || (pinStatus == .set && (isLocked || phase != .active))
        }

        public var attemptsBeforeLockout: Int {
            max(0, FlintPINLockoutPolicy.thresholdAttempt - failedAttempts)
        }
    }

    @Published public private(set) var state: State
    public var pinIsSet: Bool { state.pinIsSet }
    public var isLocked: Bool { state.isLocked }

    private let store: FlintGroupStore?
    private let clock: FlintClock
    private var knownRecord: FlintPINRecord?
    private var changeAuthorization: FlintPINRecord?
    private var lockout: FlintPINLockoutState
    /// Records the same-boot instant when a conservative 30m cap for unreadable
    /// `flint.pin.lockout` storage finished elapsing in memory, preventing `refresh()`
    /// from re-arming an infinite 30m loop before the user can submit their valid PIN (L1).
    private var corruptLockoutServedAt: FlintLedgerInstant?
    /// Records the same-boot instant when a real lockout wait finished elapsing in memory
    /// (for example after a post-reboot re-anchor whose `savePINLockoutState` write failed),
    /// preventing stale persisted lockout bytes from trapping a valid PIN in an infinite
    /// re-lockout loop while continuing to retry persisting the cleared cooldown.
    private var servedCooldownAnchor: (failedAttempts: Int, servedAt: FlintLedgerInstant)?
    /// Tracks an unpersisted lockout reset after a valid unlock or PIN rotation so
    /// `refresh()` retries clearing storage instead of resurrecting stale attempts (L3).
    private var pendingLockoutClear = false

    public init(store: FlintGroupStore? = FlintGroupStore(), clock: FlintClock = .system) {
        self.store = store
        self.clock = clock
        let storage = store?.pinStorageState() ?? .unavailable
        switch storage {
        case .notSet:
            knownRecord = nil
            lockout = .empty
            state = State(pinStatus: .notSet, isLocked: false)
        case .unavailable:
            knownRecord = nil
            lockout = .empty
            state = State(pinStatus: .unavailable, isLocked: true)
        case let .set(record):
            knownRecord = record
            var servedAt: FlintLedgerInstant? = nil
            var servedCooldown: (failedAttempts: Int, servedAt: FlintLedgerInstant)? = nil
            let loaded = Self.loadAndReconcileLockout(
                from: store,
                current: .empty,
                at: FlintLedgerInstant(clock: clock),
                corruptLockoutServedAt: &servedAt,
                servedCooldownAnchor: &servedCooldown
            )
            corruptLockoutServedAt = servedAt
            servedCooldownAnchor = servedCooldown
            lockout = loaded
            state = State(
                pinStatus: .set,
                isLocked: true,
                phase: .inactive,
                failedAttempts: loaded.failedAttempts,
                lockoutCooldownSeconds: loaded.cooldownSeconds,
                lockoutAnchor: loaded.anchor,
                lockoutReanchoredAfterReboot: loaded.reanchoredAfterReboot
            )
        }
    }

    public func transition(to phase: Phase) {
        refresh()
        var next = state
        next.phase = phase
        if phase == .background {
            next.isLocked = next.pinStatus != .notSet
            changeAuthorization = nil
        }
        if next != state { state = next }
    }

    /// Applies a lifecycle report after cross-checking it against the scene's live
    /// activation state. UIKit and SwiftUI delivery can coalesce or lag in either
    /// direction:
    /// - A stale `.background` arriving after the scene reactivated must not strand the
    ///   gate in `.background` (blank, non-interactive screen).
    /// - A stale `.active` arriving after UIKit already deactivated or backgrounded the
    ///   scene must not drop the privacy curtain or expose unlocked UI (L2).
    public func transition(to phase: Phase, ifSceneIs observed: Phase) {
        if phase == .background, observed == .active {
            // Reconcile to the live foreground phase; an earlier stale report may already
            // have stranded the gate. Lock state is preserved — the app is still the same
            // protected instance — but it becomes unlockable again. Authorization is not
            // expired because no backgrounding actually occurred.
            refresh()
            var next = state
            next.phase = .active
            if next != state { state = next }
            return
        }
        if phase == .active, observed != .active {
            transition(to: observed)
            return
        }
        transition(to: phase)
    }

    /// A changed, removed, or unreadable record cannot leave stale authentication or an open
    /// gate behind. Also reconciles persisted monotonic lockout state against the live clock.
    public func refresh() {
        let storage = store?.pinStorageState() ?? .unavailable
        switch storage {
        case .unavailable:
            knownRecord = nil
            changeAuthorization = nil
            lockout = .empty
            corruptLockoutServedAt = nil
            servedCooldownAnchor = nil
            pendingLockoutClear = false
            let next = State(pinStatus: .unavailable, isLocked: true, phase: state.phase)
            if next != state { state = next }
        case .notSet:
            knownRecord = nil
            changeAuthorization = nil
            lockout = .empty
            corruptLockoutServedAt = nil
            servedCooldownAnchor = nil
            pendingLockoutClear = false
            let next = State(pinStatus: .notSet, isLocked: false, phase: state.phase)
            if next != state { state = next }
        case let .set(record):
            let now = FlintLedgerInstant(clock: clock)
            let recordChanged = (record != knownRecord) || (state.pinStatus != .set)
            if recordChanged {
                corruptLockoutServedAt = nil
                servedCooldownAnchor = nil
                pendingLockoutClear = false
            }
            let reconciled: FlintPINLockoutState
            if pendingLockoutClear {
                // Retry clearing stale pre-unlock lockout state without resurrecting old
                // failed attempts or corrupt caps onto an already-verified session/PIN (L3).
                pendingLockoutClear = !persistClearedLockout()
                reconciled = pendingLockoutClear ? .empty : Self.loadAndReconcileLockout(
                    from: store,
                    current: .empty,
                    at: now,
                    corruptLockoutServedAt: &corruptLockoutServedAt,
                    servedCooldownAnchor: &servedCooldownAnchor
                )
            } else {
                let baseLockout = recordChanged ? .empty : lockout
                reconciled = Self.loadAndReconcileLockout(
                    from: store,
                    current: baseLockout,
                    at: now,
                    corruptLockoutServedAt: &corruptLockoutServedAt,
                    servedCooldownAnchor: &servedCooldownAnchor
                )
            }
            lockout = reconciled
            let locked: Bool
            if recordChanged {
                knownRecord = record
                changeAuthorization = nil
                locked = true
            } else {
                if reconciled.cooldownSeconds > 0 {
                    changeAuthorization = nil
                }
                locked = state.isLocked
            }
            let next = State(
                pinStatus: .set,
                isLocked: locked,
                phase: state.phase,
                failedAttempts: reconciled.failedAttempts,
                lockoutCooldownSeconds: reconciled.cooldownSeconds,
                lockoutAnchor: reconciled.anchor,
                lockoutReanchoredAfterReboot: reconciled.reanchoredAfterReboot
            )
            if next != state { state = next }
        }
    }

    /// Pure, read-only remaining lockout duration at `instant` (defaults to the injected clock).
    /// Safe to invoke during SwiftUI view rendering; does not mutate `@Published state`.
    public func remainingLockout(at instant: FlintLedgerInstant? = nil) -> TimeInterval {
        guard state.pinStatus == .set,
              lockout.cooldownSeconds > 0,
              let anchor = lockout.anchor else {
            return 0
        }
        let now = instant ?? FlintLedgerInstant(clock: clock)
        guard let elapsed = anchor.elapsed(until: now) else {
            // Across reboot or monotonic discontinuity, conservatively report the full tier wait.
            return lockout.cooldownSeconds
        }
        return max(0, lockout.cooldownSeconds - elapsed)
    }

    /// Explicitly reconciles active lockout state (clearing expired waits or persisting a
    /// reboot re-anchor). Call on timer expiry or scene reactivation outside view body evaluation.
    public func reconcileLockout() {
        guard state.pinStatus == .set else { return }
        let now = FlintLedgerInstant(clock: clock)
        let wasConservativeCap = lockout.failedAttempts >= FlintPINLockoutPolicy.maxTierAttempt
            && lockout.cooldownSeconds >= FlintPINLockoutPolicy.maxTierCooldown
            && lockout.anchor?.elapsed(until: now) != nil
        let hadActiveSameBootCooldown = lockout.cooldownSeconds > 0
            && lockout.anchor?.elapsed(until: now) != nil
        let reconciled = Self.reconcile(lockout, at: now, store: store)
        if wasConservativeCap && reconciled.cooldownSeconds == 0 {
            corruptLockoutServedAt = now
        }
        if hadActiveSameBootCooldown && reconciled.cooldownSeconds == 0 {
            servedCooldownAnchor = (failedAttempts: reconciled.failedAttempts, servedAt: now)
        }
        lockout = reconciled
        applyLockoutToState(reconciled)
    }

    public func unlock(with pin: String) -> Bool {
        unlockResult(with: pin) == .succeeded
    }

    public func unlockResult(with pin: String) -> AuthOutcome {
        refresh()
        if state.pinStatus == .unavailable {
            return .unavailable
        }
        guard state.phase == .active,
              state.pinStatus == .set,
              let record = knownRecord,
              !pin.isEmpty else {
            return .rejected
        }
        let now = FlintLedgerInstant(clock: clock)
        guard remainingLockout(at: now) <= 0 else { return .lockedOut }
        guard FlintPIN.verify(pin, against: record) else {
            recordFailedAttempt(at: now)
            return remainingLockout(at: now) > 0 ? .lockedOut : .wrongPIN
        }
        clearLockoutState()
        let next = State(
            pinStatus: .set,
            isLocked: false,
            phase: state.phase,
            failedAttempts: 0,
            lockoutCooldownSeconds: 0,
            lockoutAnchor: nil,
            lockoutReanchoredAfterReboot: false
        )
        if next != state { state = next }
        return .succeeded
    }

    public func authorizePINChange(currentPIN: String) -> Bool {
        authorizePINChangeResult(currentPIN: currentPIN) == .succeeded
    }

    public func authorizePINChangeResult(currentPIN: String) -> AuthOutcome {
        refresh()
        changeAuthorization = nil
        if state.pinStatus == .unavailable {
            return .unavailable
        }
        guard canEdit,
              state.pinStatus == .set,
              let record = knownRecord,
              !currentPIN.isEmpty else {
            return .rejected
        }
        let now = FlintLedgerInstant(clock: clock)
        guard remainingLockout(at: now) <= 0 else { return .lockedOut }
        guard FlintPIN.verify(currentPIN, against: record) else {
            recordFailedAttempt(at: now)
            return remainingLockout(at: now) > 0 ? .lockedOut : .wrongPIN
        }
        clearLockoutState()
        applyLockoutToState(.empty)
        changeAuthorization = record
        return .succeeded
    }

    public func cancelPINChange() {
        changeAuthorization = nil
    }

    /// New-PIN format/confirmation belongs to the setup form and FlintPIN's storage policy.
    /// Existing records may only be replaced using current-PIN authentication in this visit.
    /// Unavailable storage or an active lockout can never be overwritten or cleared.
    @discardableResult
    public func savePIN(_ pin: String) -> Bool {
        refresh()
        let now = FlintLedgerInstant(clock: clock)
        guard canEdit,
              state.pinStatus != .unavailable,
              remainingLockout(at: now) <= 0,
              !pin.isEmpty,
              state.pinStatus == .notSet || (knownRecord != nil && changeAuthorization == knownRecord) else {
            return false
        }
        let previous = knownRecord
        guard FlintPIN.set(pin, store) else { return false }
        guard case let .set(saved) = store?.pinStorageState() ?? .unavailable,
              saved != previous,
              FlintPIN.verify(pin, against: saved) else {
            return false
        }
        knownRecord = saved
        changeAuthorization = nil
        clearLockoutState()
        state = State(
            pinStatus: .set,
            isLocked: false,
            phase: state.phase,
            failedAttempts: 0,
            lockoutCooldownSeconds: 0,
            lockoutAnchor: nil,
            lockoutReanchoredAfterReboot: false
        )
        return true
    }

    public func removePIN(currentPIN: String) -> Bool {
        removePINResult(currentPIN: currentPIN) == .succeeded
    }

    public func removePINResult(currentPIN: String) -> AuthOutcome {
        refresh()
        changeAuthorization = nil
        if state.pinStatus == .unavailable {
            return .unavailable
        }
        guard canEdit,
              state.pinStatus == .set,
              let record = knownRecord,
              !currentPIN.isEmpty else {
            return .rejected
        }
        let now = FlintLedgerInstant(clock: clock)
        guard remainingLockout(at: now) <= 0 else { return .lockedOut }
        guard FlintPIN.verify(currentPIN, against: record) else {
            recordFailedAttempt(at: now)
            return remainingLockout(at: now) > 0 ? .lockedOut : .wrongPIN
        }
        let cleared = FlintPIN.clear(store)
        if cleared {
            lockout = .empty
            corruptLockoutServedAt = nil
            servedCooldownAnchor = nil
            pendingLockoutClear = false
        }
        refresh()
        if state.pinStatus == .notSet {
            return .succeeded
        }
        if state.pinStatus == .unavailable {
            return .unavailable
        }
        return .storageWriteFailed
    }

    private var canEdit: Bool {
        state.phase == .active && !state.isLocked && state.pinStatus != .unavailable
    }

    private func recordFailedAttempt(at now: FlintLedgerInstant) {
        changeAuthorization = nil
        corruptLockoutServedAt = nil
        servedCooldownAnchor = nil
        pendingLockoutClear = false
        var next = lockout
        if next.failedAttempts < FlintPINLockoutState.maxFailedAttempts {
            next.failedAttempts += 1
        } else {
            next.failedAttempts = FlintPINLockoutState.maxFailedAttempts
        }
        let cooldown = FlintPINLockoutPolicy.cooldownDuration(forFailedAttempts: next.failedAttempts)
        if cooldown > 0 {
            next.cooldownSeconds = cooldown
            next.anchor = now
            next.reanchoredAfterReboot = false
        } else {
            next.cooldownSeconds = 0
            next.anchor = nil
            next.reanchoredAfterReboot = false
        }
        lockout = next
        _ = store?.savePINLockoutState(next)
        applyLockoutToState(next)
    }

    private func persistClearedLockout() -> Bool {
        guard let store else { return false }
        if store.clearPINLockoutState() { return true }
        return store.savePINLockoutState(.empty)
    }

    private func clearLockoutState() {
        lockout = .empty
        corruptLockoutServedAt = nil
        servedCooldownAnchor = nil
        pendingLockoutClear = !persistClearedLockout()
    }

    private func applyLockoutToState(_ lockout: FlintPINLockoutState) {
        var next = state
        next.failedAttempts = lockout.failedAttempts
        next.lockoutCooldownSeconds = lockout.cooldownSeconds
        next.lockoutAnchor = lockout.anchor
        next.lockoutReanchoredAfterReboot = lockout.reanchoredAfterReboot
        if next != state { state = next }
    }

    private static func loadAndReconcileLockout(
        from store: FlintGroupStore?,
        current: FlintPINLockoutState,
        at now: FlintLedgerInstant,
        corruptLockoutServedAt: inout FlintLedgerInstant?,
        servedCooldownAnchor: inout (failedAttempts: Int, servedAt: FlintLedgerInstant)?
    ) -> FlintPINLockoutState {
        let candidate: FlintPINLockoutState
        switch store?.pinLockoutStorageState() ?? .unavailable {
        case .absent:
            corruptLockoutServedAt = nil
            servedCooldownAnchor = nil
            candidate = current
        case let .loaded(stored):
            corruptLockoutServedAt = nil
            // Never allow a stale or unpersisted store read to weaken a stricter in-memory lockout,
            // or a failed reboot re-anchor write to reset an active same-boot wait on every refresh.
            if stored.failedAttempts > current.failedAttempts {
                servedCooldownAnchor = nil
                candidate = stored
            } else if current.failedAttempts > stored.failedAttempts {
                candidate = current
            } else if stored.cooldownSeconds > current.cooldownSeconds {
                let servedMatchesCurrent = current.cooldownSeconds == 0
                    && servedCooldownAnchor.map {
                        $0.failedAttempts == current.failedAttempts
                            && $0.servedAt.elapsed(until: now) != nil
                    } == true
                let storedIsNewerOnSameBoot = servedCooldownAnchor.flatMap { served in
                    stored.anchor.flatMap { served.servedAt.elapsed(until: $0) }
                }.map { $0 > 0 } ?? false
                if servedMatchesCurrent && !storedIsNewerOnSameBoot {
                    // Wait already elapsed on this boot while persisting the cleared cooldown failed;
                    // retry saving `current` instead of re-arming stale persisted cooldown bytes.
                    _ = store?.savePINLockoutState(current)
                    candidate = current
                } else {
                    servedCooldownAnchor = nil
                    candidate = stored
                }
            } else if current.cooldownSeconds > stored.cooldownSeconds {
                candidate = current
            } else if current.cooldownSeconds > 0,
                      let currentElapsed = current.anchor?.elapsed(until: now) {
                if let storedElapsed = stored.anchor?.elapsed(until: now) {
                    let currentRemaining = max(0, current.cooldownSeconds - currentElapsed)
                    let storedRemaining = max(0, stored.cooldownSeconds - storedElapsed)
                    candidate = currentRemaining >= storedRemaining ? current : stored
                } else {
                    candidate = current
                }
            } else {
                if stored.cooldownSeconds == 0 && current.cooldownSeconds == 0 {
                    servedCooldownAnchor = nil
                }
                candidate = stored.cooldownSeconds > 0 ? stored : current
            }
        case .unavailable:
            servedCooldownAnchor = nil
            // Corrupt lockout state fails conservatively to the maximum cap tier rather than resetting.
            // Preserve an existing same-boot conservative cap anchor (and once elapsed, its served
            // clearance) if overwriting storage failed so repeated refreshes or countdown ticks never
            // trap the user in an infinite 30-minute lockout loop (L1).
            let cap = FlintPINLockoutPolicy.maxTierCooldown
            if current.failedAttempts >= FlintPINLockoutPolicy.maxTierAttempt,
               current.cooldownSeconds >= cap,
               current.anchor?.elapsed(until: now) != nil {
                let reconciled = reconcile(current, at: now, store: store)
                if reconciled.cooldownSeconds == 0 {
                    corruptLockoutServedAt = now
                }
                return reconciled
            }
            if current.failedAttempts >= FlintPINLockoutPolicy.maxTierAttempt,
               current.cooldownSeconds == 0,
               let servedAt = corruptLockoutServedAt,
               servedAt.elapsed(until: now) != nil {
                return current
            }
            corruptLockoutServedAt = nil
            let conservative = FlintPINLockoutState(
                failedAttempts: max(current.failedAttempts, FlintPINLockoutPolicy.maxTierAttempt),
                cooldownSeconds: cap,
                anchor: now,
                reanchoredAfterReboot: false
            )
            _ = store?.savePINLockoutState(conservative)
            return conservative
        }
        let hadActiveSameBootCooldown = candidate.cooldownSeconds > 0
            && candidate.anchor?.elapsed(until: now) != nil
        let reconciled = reconcile(candidate, at: now, store: store)
        if hadActiveSameBootCooldown && reconciled.cooldownSeconds == 0 {
            servedCooldownAnchor = (failedAttempts: reconciled.failedAttempts, servedAt: now)
        }
        return reconciled
    }

    private static func reconcile(
        _ input: FlintPINLockoutState,
        at now: FlintLedgerInstant,
        store: FlintGroupStore?
    ) -> FlintPINLockoutState {
        var next = input
        guard next.cooldownSeconds > 0 else { return next }
        guard let anchor = next.anchor, let elapsed = anchor.elapsed(until: now) else {
            // Reboot or monotonic discontinuity while a wait is active: re-anchor conservatively
            // for the current tier so a device restart can never clear or shorten the wait.
            let tierCooldown = max(
                next.cooldownSeconds,
                FlintPINLockoutPolicy.cooldownDuration(forFailedAttempts: next.failedAttempts)
            )
            next.cooldownSeconds = tierCooldown
            next.anchor = now
            next.reanchoredAfterReboot = true
            _ = store?.savePINLockoutState(next)
            return next
        }
        if elapsed >= next.cooldownSeconds {
            // Wait elapsed within the same boot; clear the active cooldown anchor while retaining
            // `failedAttempts` so another wrong PIN escalates to the next tier.
            next.cooldownSeconds = 0
            next.anchor = nil
            next.reanchoredAfterReboot = false
            _ = store?.savePINLockoutState(next)
        }
        return next
    }
}
