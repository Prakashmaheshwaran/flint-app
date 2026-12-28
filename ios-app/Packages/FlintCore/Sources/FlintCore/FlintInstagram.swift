#if canImport(DeviceActivity) && canImport(FamilyControls) && canImport(ManagedSettings)
import Foundation
import DeviceActivity
import FamilyControls
import ManagedSettings

public enum FlintInstagramRemovalResult: Equatable, Sendable {
    case removed, disabledOnly, unavailable
    case deletionBlocked(blockers: [FlintDeletionBlocker], nextOpportunity: Date?, hasOpenEnded: Bool)
}

public enum FlintInstagramEnableExpectation: Equatable, Sendable {
    /// Reviewed fresh setup when no Instagram preset existed in the ledger.
    case absent
    /// Reviewed re-enable of one specific settled disabled Instagram preset.
    case disabledPreset(id: UUID)
}

@available(iOS 17.4, *)
public enum FlintInstagram {
    public struct Status {
        public let access: InstagramAccess
        public let token: ApplicationToken?
        public let id: UUID?
        public let queued: Date?
        public let message: String
        public var disabled = false
    }

    public static func selected(_ selection: FamilyActivitySelection) -> ApplicationToken? {
        guard InstagramCycle.validSelection(apps: selection.applicationTokens.count,
            categories: selection.categoryTokens.count, sites: selection.webDomainTokens.count) else { return nil }
        return selection.applicationTokens.first
    }

    public static func status(checked: Bool = true) -> Status {
        let state = try? FlintProtectionLedger.appGroup()?.peek().get()
        return status(
            checked: checked,
            authorized: authorized,
            state: state,
            now: FlintLedgerInstant(clock: .system),
            calendar: .current
        )
    }

    static func status(
        checked: Bool = true,
        authorized approved: Bool,
        state: FlintLedgerState?,
        now: FlintLedgerInstant,
        calendar: Calendar
    ) -> Status {
        func empty(_ message: String, _ access: InstagramAccess) -> Status {
            .init(access: access, token: nil, id: nil, queued: nil, message: message)
        }
        guard checked else { return empty("Checking Screen Time access…", .checking) }
        guard let state else {
            return empty("Protection state unavailable.", .unavailable)
        }
        let gate = FlintPassRecoveryGate.evaluate(state, at: now)
        let access = InstagramAccess.resolve(checked: checked, authorized: approved, available: gate.permitsApplication)
        guard let cycle = state.instagram else {
            if !approved { return empty("Screen Time access required.", access) }
            return empty(gate.permitsApplication ? "Ready to choose an app." : gate.statusLabel, access)
        }
        guard !cycle.installing, !cycle.retired else { return empty("Setup or cleanup pending. Check again.", .unavailable) }
        let message: String
        if cycle.disabled == true { message = "Preset off." }
        else if !gate.permitsApplication { message = gate.statusLabel }
        else if !approved { message = "Screen Time access required." }
        else if cycle.wakeUnavailable {
            message = "The cooldown is off for now. Flint may restore it until the original end time. Tap Check again to retry."
        }
        else if cycle.needsRepair || cycle.pending == true { message = "Monitoring is incomplete. Limits may be missed or stay on until the next boundary. Tap Check again to retry." }
        else if let end = cycle.shieldEnd(now, calendar: calendar) {
            message = "Block scheduled until \(end.formatted(date: .abbreviated, time: .shortened))."
        } else { message = "Five-minute usage limit scheduled." }
        return .init(access: access, token: try? JSONDecoder().decode(ApplicationToken.self, from: cycle.token),
                     id: cycle.id, queued: cycle.disableEstimate(now), message: message, disabled: cycle.disabled == true)
    }

    private static var authorized: Bool {
        AuthorizationCenter.shared.authorizationStatus.flintAllowsScreenTime
    }

    /// Reserve the single slot before registering. No native API runs inside a transaction.
    /// A dead installer is rolled back after the lease; it never becomes an active rule.
    public static func enable(
        _ selection: FamilyActivitySelection,
        confirmedEnd: Date,
        expected: FlintInstagramEnableExpectation
    ) -> Bool {
        guard let token = selected(selection), let encoded = try? JSONEncoder().encode(token),
              authorized, let ledger = FlintProtectionLedger.appGroup() else { return false }
        let center = DeviceActivityCenter()
        return enable(
            encodedToken: encoded,
            confirmedEnd: confirmedEnd,
            expected: expected,
            currentCalendar: { .current },
            now: { FlintLedgerInstant(clock: .system) },
            authorized: { authorized },
            peek: { ledger.peek() },
            transaction: { body in ledger.transaction(body) },
            inventory: { Set(center.activities.map(\.rawValue)) },
            ensure: { ensure($0, token: token, center: center) },
            withConsent: { body in
                FlintRemovalGuardSettings.withConsent(defaults: .flintGroup) { consent in
                    body(consent)
                }
            },
            stop: { FlintScheduling.stopMonitoring(Array($0)) },
            reconcile: { reconcileAndVerify() }
        )
    }

    static func matchesEnableExpectation(
        _ current: InstagramCycle?,
        expected: FlintInstagramEnableExpectation,
        token encoded: Data
    ) -> Bool {
        switch expected {
        case .absent:
            return current == nil
        case let .disabledPreset(expectedID):
            guard let current else { return false }
            return current.id == expectedID
                && !current.installing
                && !current.retired
                && current.disabled == true
                && current.disableAt == nil
                && current.pending == false
                && current.token == encoded
        }
    }

    static func enable(
        encodedToken encoded: Data,
        confirmedEnd: Date,
        expected: FlintInstagramEnableExpectation,
        currentCalendar: @escaping () -> Calendar,
        now: @escaping () -> FlintLedgerInstant,
        authorized: () -> Bool,
        peek: () -> Result<FlintLedgerState, FlintLedgerError>,
        transaction: @escaping ((inout FlintLedgerState) -> Bool) -> Result<Bool, FlintLedgerError>,
        inventory: () -> Set<String>,
        ensure: (InstagramRegistration.Monitor) -> Bool,
        withFiniteConsent: ((UUID?) -> Bool) -> Bool,
        stop: (Set<String>) -> Void,
        reconcile: () -> Bool
    ) -> Bool {
        enable(
            encodedToken: encoded, confirmedEnd: confirmedEnd, expected: expected,
            currentCalendar: currentCalendar, now: now, authorized: authorized,
            peek: peek, transaction: transaction, inventory: inventory, ensure: ensure,
            withConsent: { body in
                withoutActuallyEscaping(body) { escapingBody in
                    withFiniteConsent { finite in
                        escapingBody(.init(finite: finite))
                    }
                }
            },
            stop: stop, reconcile: reconcile
        )
    }

    static func enable(
        encodedToken encoded: Data,
        confirmedEnd: Date,
        expected: FlintInstagramEnableExpectation,
        currentCalendar: @escaping () -> Calendar,
        now: @escaping () -> FlintLedgerInstant,
        authorized: () -> Bool,
        peek: () -> Result<FlintLedgerState, FlintLedgerError>,
        transaction: @escaping ((inout FlintLedgerState) -> Bool) -> Result<Bool, FlintLedgerError>,
        inventory: () -> Set<String>,
        ensure: (InstagramRegistration.Monitor) -> Bool,
        withConsent: ((FlintRemovalGuardSettings.CaptureConsent) -> Bool) -> Bool,
        stop: (Set<String>) -> Void,
        reconcile: () -> Bool
    ) -> Bool {
        guard authorized() else { return false }
        guard case let .success(peeked) = peek() else { return false }
        let previous = peeked.instagram
        guard matchesEnableExpectation(previous, expected: expected, token: encoded) else { return false }

        let calendar = currentCalendar()
        var candidate = InstagramCycle(token: encoded, now: now(), calendar: calendar)
        candidate.guardWindow = InstagramCycle.occurrence(candidate.anchor.wall, calendar: calendar)
        candidate.guardAnchor = candidate.anchor
        candidate.restoringDisabledPreset = previous?.disabled
        let plan = InstagramRegistration(candidate, calendar: calendar)
        var reserved = false
        let committed = plan.setup(inventory: inventory, reserve: {
            guard authorized(),
                  case .success(true) = transaction({ state in
                      let instant = now()
                      guard state.instagram == previous,
                            matchesEnableExpectation(state.instagram, expected: expected, token: encoded),
                            FlintPassRecoveryGate.evaluate(state, at: instant).permitsApplication,
                            InstagramCycle.occurrence(instant.wall, calendar: currentCalendar())?.end == confirmedEnd else {
                          return false
                      }
                      state.instagram = candidate
                      return true
                  }) else { return false }
            reserved = true
            return true
        }, ensure: ensure, prepare: {
            guard authorized(), case let .success(current) = peek() else { return false }
            return current.instagram == candidate
        }, finish: { ready in
            withConsent { consent in
                guard case .success(true) = transaction({ state in
                    let instant = now()
                    guard state.instagram == candidate else { return false }
                    let accept = ready && candidate.elapsed(at: instant) < 120
                        && InstagramCycle.occurrence(instant.wall, calendar: currentCalendar())?.end == confirmedEnd
                        && FlintPassRecoveryGate.evaluate(state, at: instant).permitsApplication
                    if accept {
                        state.instagram?.installing = false
                        state.instagram?.restoringDisabledPreset = nil
                        state.instagram?.allFiniteGuard = consent.finite
                        state.instagram?.removalGuard = consent.hardcore
                        state.instagram?.hardcoreGeneration = consent.hardcore ? consent.hardcoreGeneration : nil
                        state.instagram?.usageRegistered = true
                        // F2: Keep `pending = true` until `reconcileAndVerify` confirms night shield
                        // readback, reservation teardown, and removal-guard reconcile.
                        state.instagram?.pending = true
                    } else if previous?.disabled == true {
                        // F1: Never revert to `previous` before `candidate`'s monitors are verified
                        // stopped; keep `candidate` disabled with `pending = true` so crash or stop
                        // failure still drains every `candidate.owned` slot on reconcile.
                        state.instagram?.disable()
                        state.instagram?.restoringDisabledPreset = nil
                        state.instagram?.installing = false
                    } else {
                        state.instagram?.retired = true
                        state.instagram?.installing = false
                        state.instagram?.pending = true
                    }
                    return accept
                }) else { return false }
                return true
            }
        }, stop: stop)
        if committed {
            guard case let .success(after) = peek(), after.instagram?.id == candidate.id else {
                return false
            }
            return reconcile()
        }
        if reserved {
            if previous?.disabled == true, plan.expected.isDisjoint(with: inventory()) {
                _ = transaction { state in
                    guard let current = state.instagram,
                          current.id == candidate.id,
                          current.installing || (current.disabled == true && current.pending == true) else {
                        return false
                    }
                    state.instagram = previous
                    return true
                }
            }
            if case let .success(after) = peek(), after.instagram?.id == candidate.id {
                _ = reconcile()
            }
        }
        return false
    }

    public static func boundary() -> Date? { InstagramCycle.occurrence(Date(), calendar: .current)?.end }

    /// Compatibility entry point. Only the enabled state changes at the boundary.
    public static func queueRemoval(id: UUID, confirmedEnd: Date) -> Bool {
        disable(id: id, confirmedEnd: confirmedEnd) == .disabledOnly
    }

    public static func disable(id: UUID) -> FlintInstagramRemovalResult {
        guard let end = boundary() else { return .unavailable }
        return disable(id: id, confirmedEnd: end)
    }

    public static func disable(id: UUID, confirmedEnd: Date) -> FlintInstagramRemovalResult {
        guard let ledger = FlintProtectionLedger.appGroup() else { return .unavailable }
        let result = try? ledger.transaction { state -> FlintInstagramRemovalResult in
            let now = FlintLedgerInstant(clock: .system)
            guard let cycle = state.instagram, cycle.id == id, !cycle.installing, !cycle.retired,
                  cycle.disabled != true, cycle.disableAt == nil,
                  FlintPassRecoveryGate.evaluate(state, at: now).permitsApplication,
                  InstagramCycle.occurrence(now.wall, calendar: .current)?.end == confirmedEnd else { return .unavailable }
            state.instagram?.removeAt = nil; state.instagram?.removalAnchor = nil
            state.instagram?.disableAt = confirmedEnd; state.instagram?.disableAnchor = now
            return .disabledOnly
        }.get()
        reconcile()
        return result ?? .unavailable
    }

    public static func delete(id: UUID) -> FlintInstagramRemovalResult {
        let env = FlintRuleReloadEnvironment.live
        guard let defaults = env.defaults, let ledger = env.ledger() else { return .unavailable }
        let result = FlintRuleStoreLock.withLock(environment: env) { () -> FlintInstagramRemovalResult in
            FlintSleepPair.access(defaults) { () -> FlintInstagramRemovalResult in
                guard let input = FlintRuleDeletionGuard.Snapshot.load(env) else { return .unavailable }
                return (try? ledger.transaction { state -> FlintInstagramRemovalResult in
                    guard let cycle = state.instagram, cycle.id == id, !cycle.installing, !cycle.retired else { return .unavailable }
                    switch input.project(state, at: .init(clock: .system), calendar: .current) {
                    case .unavailable: return .unavailable
                    case let .blocked(items, end, open):
                        return .deletionBlocked(blockers: items, nextOpportunity: end, hasOpenEnded: open)
                    case .allowed:
                        guard cycle.disabled == true, cycle.pending == false else { return .unavailable }
                        state.instagram = nil
                        return .removed
                    }
                }.get()) ?? .unavailable
            } ?? .unavailable
        } ?? .unavailable
        FlintRemovalGuardReconciler.reconcile()
        return result
    }

    public static func handles(_ name: String) -> Bool { name.hasPrefix(InstagramCycle.prefix) }

    /// Persist positive threshold evidence first. Re-read after effects so a racing
    /// pass, expiry or replacement always gets the last projection.
    public static func reconcile(activity: String? = nil, event: String? = nil,
                                 reconcileRemovalGuard: Bool = true) {
        _ = reconcileAndVerify(activity: activity, event: event, reconcileRemovalGuard: reconcileRemovalGuard)
    }

    static func admitsCallback(_ activity: String, for cycle: InstagramCycle) -> Bool {
        cycle.admitsCallback(activity)
    }

    static func advanceState(
        _ state: inout FlintLedgerState,
        now: FlintLedgerInstant,
        calendar: Calendar,
        consent: FlintRemovalGuardSettings.CaptureConsent,
        activity: String? = nil,
        threshold: String? = nil
    ) {
        let window = InstagramCycle.occurrence(now.wall, calendar: calendar)
        let finiteRollover = window.flatMap { period in
            consent.finiteDisclosedAt.map { $0 <= period.start } == true ? consent.finite : nil
        }
        let hardcoreRollover = window.map { period in
            consent.hardcore && consent.hardcoreDisclosedAt.map { $0 <= period.start } == true
        } ?? false
        if state.instagram?.installing == true {
            _ = state.instagram?.expireDeadInstallerIfNeeded(at: now)
        }
        let prior = state.instagram
        let wasActiveCooldown = prior?.isActiveCooldown(at: now) == true
        state.instagram?.advance(now, calendar: calendar, activity: activity, threshold: threshold)
        if let current = state.instagram, !current.installing, !current.retired, current.disabled != true {
            let currentWindow = InstagramCycle.occurrence(now.wall, calendar: calendar)
            if let prevWindow = current.guardWindow, let prevAnchor = current.guardAnchor {
                let priorSpan = min(max(0, prevWindow.end.timeIntervalSince(prevAnchor.wall)), prevWindow.duration)
                let measured = FlintUsageClockMath.elapsed(from: prevAnchor, carried: 0, to: now)
                if let window,
                   prevWindow != window,
                   window.start == currentWindow?.start,
                   measured.elapsed >= priorSpan,
                   window.end > prevWindow.end,
                   now.wall >= prevWindow.end {
                    let rolloverBoundary = max(window.start, prevWindow.end)
                    let finiteOnRollover = consent.finiteDisclosedAt.map { $0 <= rolloverBoundary } == true ? consent.finite : nil
                    let hardcoreOnRollover = consent.hardcore && consent.hardcoreDisclosedAt.map { $0 <= rolloverBoundary } == true
                    state.instagram?.guardWindow = window
                    state.instagram?.guardAnchor = now
                    state.instagram?.allFiniteGuard = finiteOnRollover
                    state.instagram?.removalGuard = hardcoreOnRollover
                    state.instagram?.hardcoreGeneration = hardcoreOnRollover ? consent.hardcoreGeneration : nil
                } else if measured.confirmedReboot {
                    let wallRemaining = max(0, prevWindow.end.timeIntervalSince(now.wall))
                    let boundedRemaining = min(priorSpan, wallRemaining)
                    state.instagram?.guardAnchor = FlintLedgerInstant(
                        wall: prevWindow.end.addingTimeInterval(-boundedRemaining),
                        monotonic: now.monotonic,
                        bootID: now.bootID
                    )
                } else if FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(anchor: prevAnchor, now: now) {
                    let boundedRemaining = max(0, priorSpan - max(0, now.monotonic - prevAnchor.monotonic))
                    state.instagram?.guardAnchor = FlintLedgerInstant(
                        wall: prevWindow.end.addingTimeInterval(-boundedRemaining),
                        monotonic: now.monotonic,
                        bootID: now.bootID
                    )
                }
            } else if let window, window.start == currentWindow?.start {
                state.instagram?.guardWindow = window
                state.instagram?.guardAnchor = now
                state.instagram?.allFiniteGuard = finiteRollover
                state.instagram?.removalGuard = hardcoreRollover
                state.instagram?.hardcoreGeneration = hardcoreRollover ? consent.hardcoreGeneration : nil
            }
            if !wasActiveCooldown && current.isActiveCooldown(at: now) {
                state.instagram?.cooldownGuard = consent.finite
                state.instagram?.cooldownRemovalGuard = consent.hardcore
                state.instagram?.cooldownHardcoreGeneration = consent.hardcore ? consent.hardcoreGeneration : nil
            }
        }
        if state.instagram != prior { state.instagram?.pending = true }
    }

    /// Finalizes `pending` after an external removal-guard reconciliation pass (such as
    /// `FlintProtectionReconciler`'s deferred Layer 8 after `prepare()` ran with
    /// `reconcileRemovalGuard: false`). Clears `pending = false` only when `guardApplied == true`,
    /// `removalGuardPending == true` (proving registration and shields already settled), and no
    /// reservation slots remain in `observed`. If `guardApplied == false` and the active cycle
    /// requires a removal guard, ensures `pending = true` so guard failures are never masked (`3B-3`).
    @discardableResult
    static func completeDeferredRemovalGuard(
        guardApplied: Bool,
        ledger: FlintProtectionLedger? = FlintProtectionLedger.appGroup(),
        observedActivities: () -> Set<String> = { Set(DeviceActivityCenter().activities.map(\.rawValue)) }
    ) -> Bool {
        guard let ledger, case let .success(peeked) = ledger.peek(),
              let cycle = peeked.instagram,
              !cycle.installing, !cycle.retired, cycle.disabled != true else {
            return true
        }
        guard cycle.requiresRemovalGuard else {
            guard cycle.removalGuardPending == true else { return true }
            let observed = observedActivities()
            return (try? ledger.transaction { state -> Bool in
                guard state.instagram == cycle else { return false }
                state.instagram?.pruneAbsent(from: observed, keepPendingForRemovalGuard: false)
                return state.instagram?.pending != true
            }.get()) ?? false
        }
        if guardApplied {
            guard cycle.removalGuardPending == true else { return cycle.pending != true }
            let observed = observedActivities()
            guard Set(cycle.reservations).isDisjoint(with: observed) else { return false }
            return (try? ledger.transaction { state -> Bool in
                guard state.instagram == cycle else { return false }
                state.instagram?.pruneAbsent(from: observed, keepPendingForRemovalGuard: false)
                return state.instagram?.pending != true
            }.get()) ?? false
        } else {
            guard cycle.pending != true || cycle.removalGuardPending != true else { return false }
            _ = ledger.transaction { state in
                guard state.instagram == cycle else { return }
                state.instagram?.pending = true
                state.instagram?.removalGuardPending = true
            }
            return false
        }
    }

    static func reconcileAndVerify(activity: String? = nil, event: String? = nil,
                                   reconcileRemovalGuard: Bool = true) -> Bool {
        let center = DeviceActivityCenter()
        return reconcileAndVerify(
            activity: activity,
            event: event,
            reconcileRemovalGuard: reconcileRemovalGuard,
            ledger: FlintProtectionLedger.appGroup(),
            now: { FlintLedgerInstant(clock: .system) },
            currentCalendar: { .current },
            withConsent: { body in
                FlintRemovalGuardSettings.withConsent(defaults: .flintGroup) { consent in
                    body(consent)
                }
            },
            isAuthorized: { authorized },
            isAllowed: { AuthorizationCenter.shared.authorizationStatus != .denied },
            inventory: { Set(center.activities.map(\.rawValue)) },
            hasMeterEvent: { meter, eventName in
                center.events(for: .init(meter))[.init(eventName)] != nil
            },
            decodeToken: { data in
                try? JSONDecoder().decode(ApplicationToken.self, from: data)
            },
            ensure: { monitor, token in
                ensure(monitor, token: token, center: center)
            },
            applyShields: { plan, token in
                apply(plan, token: token)
            },
            stop: { names in
                FlintScheduling.stopMonitoring(Array(names))
            },
            reconcileGuard: {
                FlintRemovalGuardReconciler.reconcile()
            },
            publish: {
                FlintProtectionStatus.publishAfterCommit()
            }
        )
    }

    static func reconcileAndVerify<Token>(
        activity: String? = nil,
        event: String? = nil,
        reconcileRemovalGuard: Bool = true,
        ledger: FlintProtectionLedger?,
        now: @escaping () -> FlintLedgerInstant,
        currentCalendar: @escaping () -> Calendar,
        withConsent: ((FlintRemovalGuardSettings.CaptureConsent) -> Result<FlintLedgerState, FlintLedgerError>) -> Result<FlintLedgerState, FlintLedgerError>,
        isAuthorized: () -> Bool,
        isAllowed: () -> Bool,
        inventory: () -> Set<String>,
        hasMeterEvent: (_ meter: String, _ event: String) -> Bool,
        decodeToken: (Data) -> Token?,
        ensure: (InstagramRegistration.Monitor, Token) -> Bool,
        applyShields: (InstagramCycle.Shields, Token?) -> Bool,
        stop: (Set<String>) -> Void,
        reconcileGuard: () -> FlintRemovalGuardReconciler.Report,
        publish: () -> Void
    ) -> Bool {
        var removalGuardReconciled = false
        defer { if reconcileRemovalGuard && !removalGuardReconciled { _ = reconcileGuard() } }
        guard let ledger,
              let first = try? ledger.peek().get() else { return false }
        guard let initial = first.instagram else { return true }
        if let activity, !admitsCallback(activity, for: initial) { return false }
        for attempt in 0..<4 {
            let advanced = withConsent { consent in
                let instant = now()
                let calendar = currentCalendar()
                return ledger.transaction { state -> FlintLedgerState in
                    advanceState(&state, now: instant, calendar: calendar, consent: consent,
                                 activity: activity, threshold: attempt == 0 ? event : nil)
                    return state
                }
            }
            guard let snapshot = try? advanced.get() else { return false }
            guard let cycle = snapshot.instagram, !cycle.installing else {
                clearIfUnowned(ledger, applyShields: applyShields)
                return snapshot.instagram == nil
            }
            let gate = FlintPassRecoveryGate.evaluate(snapshot, at: now())
            guard gate != .unavailable else { return false }
            let token = decodeToken(cycle.token)
            // Extensions can see .notDetermined before the authorization cache
            // hydrates. Never interpret that as a revocation of existing intent.
            let allowed = isAllowed()
            let currentInventory = inventory()
            guard let latest = try? ledger.peek().get(), latest.instagram == cycle else { continue }
            if cycle.retired || cycle.disabled == true || !allowed {
                guard applyShields(.clear, nil) else { continue }
                if cycle.retired || cycle.disabled == true {
                    stop(currentInventory.intersection(cycle.owned))
                    guard cycle.owned.isDisjoint(with: inventory()) else { continue }
                    guard case .success(true) = ledger.transaction({ state -> Bool in
                        guard state.instagram == cycle else { return false }
                        if cycle.retired { state.instagram = nil }
                        else {
                            state.instagram?.pending = false
                            state.instagram?.removalGuardPending = nil
                            state.instagram?.retryReceipt = nil
                            state.instagram?.displaced = nil
                            state.instagram?.cleanup = nil
                        }
                        return true
                    }) else { continue }
                }
                publish()
                return cycle.retired || cycle.disabled == true
            }
            guard let token else { return false }
            if cycle.shouldResetLostMeter(
                authorized: isAuthorized(),
                inventory: currentInventory,
                hasEvent: hasMeterEvent(cycle.meter, cycle.event)
            ) {
                // A lost OS counter cannot be restored. Retire its callback identity
                // before starting a replacement, including after a reboot (`3B-3`).
                _ = ledger.transaction { state in
                    guard state.instagram == cycle else { return }
                    state.instagram?.resetMeter(now())
                    state.instagram?.pending = true
                    state.instagram?.removalGuardPending = nil
                }
                continue
            }
            let registration = InstagramRegistration(cycle, calendar: currentCalendar(), now: now().wall)
            var expected = cycle
            let settled = registration.replace(inventory: currentInventory, ensure: {
                ensure($0, token)
            }, project: { result in
                guard let current = try? ledger.peek().get(), current.instagram == expected else { return false }
                let instant = now()
                let currentGate = FlintPassRecoveryGate.evaluate(current, at: instant)
                guard currentGate != .unavailable, currentGate.permitsApplication == gate.permitsApplication,
                      isAllowed() else { return false }
                let plan = InstagramCycle.shields(owner: cycle, enforcing: currentGate.permitsApplication,
                    at: instant, calendar: currentCalendar(), nightReady: result.night,
                    meterReady: cycle.cooling ? result.wake : result.meter)
                return applyShields(plan, token)
            }, commit: { result in
                let observed = inventory()
                guard result.keep.isSubset(of: observed) else { return false }
                let saved = try? ledger.transaction { state -> InstagramCycle? in
                    let instant = now()
                    guard state.instagram == expected,
                          FlintPassRecoveryGate.evaluate(state, at: instant).permitsApplication == gate.permitsApplication,
                          !cycle.cooling || cycle.elapsed(at: instant) < InstagramCycle.cooldown else { return nil }
                    // Keep `pending = true` (`removalGuardPending = true`) until `flint.guard`
                    // reconciliation confirms `guardReport.applied == true` (`3B-3`).
                    state.instagram?.commitRegistration(
                        result,
                        plan: registration,
                        observed: observed,
                        keepPendingForRemovalGuard: true
                    )
                    return state.instagram
                }.get()
                guard let saved else { return false }
                expected = saved
                return true
            }, stop: { names in
                guard let latest = try? ledger.peek().get(), latest.instagram == expected else { return }
                stop(names)
            })
            if settled {
                if expected.hasPendingCleanup || expected.pending == true {
                    let observed = inventory()
                    if let pruned = try? ledger.transaction({ state -> InstagramCycle? in
                        guard state.instagram == expected else { return nil }
                        state.instagram?.pruneAbsent(from: observed, keepPendingForRemovalGuard: true)
                        return state.instagram
                    }).get() {
                        expected = pruned
                    }
                }
                var removalGuardOK = true
                if reconcileRemovalGuard {
                    removalGuardReconciled = true
                    let guardReport = reconcileGuard()
                    if expected.requiresRemovalGuard {
                        if guardReport.applied {
                            let observed = inventory()
                            if let cleared = try? ledger.transaction({ state -> InstagramCycle? in
                                guard state.instagram == expected else { return nil }
                                state.instagram?.pruneAbsent(from: observed, keepPendingForRemovalGuard: false)
                                return state.instagram
                            }).get() {
                                expected = cleared
                            } else {
                                removalGuardOK = false
                            }
                        } else {
                            removalGuardOK = false
                            if expected.pending != true || expected.removalGuardPending != true {
                                if let marked = try? ledger.transaction({ state -> InstagramCycle? in
                                    guard state.instagram == expected else { return nil }
                                    state.instagram?.pending = true
                                    state.instagram?.removalGuardPending = true
                                    return state.instagram
                                }).get() {
                                    expected = marked
                                }
                            }
                        }
                    } else if expected.removalGuardPending == true {
                        let observed = inventory()
                        if let cleared = try? ledger.transaction({ state -> InstagramCycle? in
                            guard state.instagram == expected else { return nil }
                            state.instagram?.pruneAbsent(from: observed, keepPendingForRemovalGuard: false)
                            return state.instagram
                        }).get() {
                            expected = cleared
                        }
                    }
                }
                publish()
                guard removalGuardOK,
                      let final = try? ledger.peek().get(), final.instagram == expected,
                      FlintPassRecoveryGate.evaluate(final, at: now()) == .enforcing else { return false }
                let pendingOK = reconcileRemovalGuard
                    ? expected.pending != true
                    : (expected.pending != true || (expected.requiresRemovalGuard && expected.removalGuardPending == true))
                return !expected.needsRepair && !expected.wakeUnavailable && pendingOK
            }
            if let latest = try? ledger.peek().get(), latest.instagram?.id != cycle.id {
                let stale = cycle.orphaned(in: inventory(), current: latest.instagram)
                stop(stale)
            }
            clearIfUnowned(ledger, applyShields: applyShields)
        }
        return false
    }

    private static func clearIfUnowned<Token>(
        _ ledger: FlintProtectionLedger,
        applyShields: (InstagramCycle.Shields, Token?) -> Bool
    ) {
        guard let latest = try? ledger.peek().get(),
              latest.instagram == nil || latest.instagram?.installing == true else { return }
        _ = applyShields(.clear, nil)
    }

    private static func shield(_ name: String, _ token: ApplicationToken?) {
        ManagedSettingsStore(named: .init(name)).shield.applications = token.map { [$0] }
    }

    private static func apply(_ plan: InstagramCycle.Shields, token: ApplicationToken?) -> Bool {
        if plan.night { shield(InstagramCycle.nightStore, token) }
        if plan.cooldown { shield(InstagramCycle.cycleStore, token) }
        if !plan.night { shield(InstagramCycle.nightStore, nil) }
        if !plan.cooldown { shield(InstagramCycle.cycleStore, nil) }
        func matches(_ name: String, _ active: Bool) -> Bool {
            let observed = ManagedSettingsStore(named: .init(name)).shield.applications ?? []
            return observed == (active ? Set([token].compactMap { $0 }) : [])
        }
        return matches(InstagramCycle.nightStore, plan.night) && matches(InstagramCycle.cycleStore, plan.cooldown)
    }

    private static func ensure(_ monitor: InstagramRegistration.Monitor, token: ApplicationToken,
                               center: DeviceActivityCenter) -> Bool {
        let schedule: DeviceActivitySchedule
        let name = DeviceActivityName(monitor.name)
        var events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]
        if let interval = monitor.interval {
            let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            let calendar = Calendar.current
            schedule = .init(intervalStart: calendar.dateComponents(fields, from: interval.start),
                             intervalEnd: calendar.dateComponents(fields, from: interval.end), repeats: false)
        } else if monitor.daytime {
            schedule = .init(intervalStart: .init(hour: 11, minute: 0),
                             intervalEnd: .init(hour: 22, minute: 30), repeats: true)
        } else {
            schedule = .init(intervalStart: .init(hour: 22, minute: 30),
                             intervalEnd: .init(hour: 11, minute: 0), repeats: true)
        }
        for (event, minutes) in monitor.eventMinutes {
            events[.init(event)] = DeviceActivityEvent(applications: [token],
                threshold: DateComponents(minute: minutes), includesPastActivity: false)
        }
        func ensure(_ name: DeviceActivityName, _ schedule: DeviceActivitySchedule,
                    _ expected: [DeviceActivityEvent.Name: DeviceActivityEvent]) -> Bool {
            func installed() -> Bool {
                guard center.activities.contains(name), let actual = center.schedule(for: name),
                      FlintActivityDefinition.schedulesMatch(actual, schedule) else { return false }
                let observed = center.events(for: name)
                return observed.count == expected.count && expected.allSatisfy { key, event in
                    guard let value = observed[key] else { return false }
                    return value.applications == event.applications
                        && FlintActivityDefinition.thresholdsMatch(value.threshold, event.threshold)
                        && value.categories.isEmpty && value.webDomains.isEmpty && !value.includesPastActivity
                }
            }
            if installed() { return true }
            do { try center.startMonitoring(name, during: schedule, events: expected) }
            catch { return false }
            return installed()
        }
        return ensure(name, schedule, events)
    }
}
#endif
