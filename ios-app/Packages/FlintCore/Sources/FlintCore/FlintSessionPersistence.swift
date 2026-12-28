import Foundation
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import FamilyControls

/// All methods run inside FlintSessionTransitionLock. Ledger transactions are nested only
/// inside that transition, never inside another ledger transaction. UserDefaults is the session
/// projection; this ledger generation is the authority for acceptance and termination.
final class FlintSessionPersistence {
    let env: FlintSessionEnvironment
    init(environment: FlintSessionEnvironment) { env = environment }

    struct Resolution {
        var available: Bool
        var session: FlintActiveSession? = nil
        var timeVerdict: FlintTimeIntegrity.Verdict = .unverifiable
        var releaseAlreadyObserved = false
    }

    func unavailable() -> Resolution {
        FlintSessionHealth.update(in: env.healthDefaults()) {
            $0.lastArmFailure = .init(sessionName: "Focus session",
                reason: "the running session's generation or record can't be read", at: env.clock.now())
        }
        return Resolution(available: false)
    }

    /// The ordinary pass preparation reads the complete scope. Finish an already accepted
    /// installation first, so its intentional projection gap cannot deadlock that scope read.
    /// No new commitment or pass authority is created here.
    func drainAcceptedInstallation() {
        guard let ledger = env.ledger(), case let .success(state) = ledger.peek(),
              let authority = state.sessionAuthority, authority.isValid, !authority.provesIdle,
              let generation = authority.latest else { return }
        guard let store = env.store(), store.isProtectionStateReadable() else { _ = unavailable(); return }
        let raw = store.loadActiveSession()
        if generation.phase == .applied {
            if raw == nil { _ = unavailable() }
            return
        }
        let status = state.pass.status(at: .init(clock: env.clock), hasActiveCommitment: true)
        let projectionMatches = raw.map {
            generation.matches($0) || ($0.id == generation.previousSession?.id && $0.monitorName == generation.previousMonitorName)
        } ?? !store.hasActiveSessionRecord()
        guard env.recoveryGate().permitsApplication, state.hasValidPassRecovery,
              status.eligibility != .unavailable, !status.isRecovering,
              state.emergencyRecovery?.needsApplication(isRecovering: false) != true,
              projectionMatches,
              finishInstallation(generation, in: store) else { _ = unavailable(); return }
    }

    func authority(in store: FlintSessionStateStoring) -> FlintSessionAuthority? {
        guard let ledger = env.ledger() else { return nil }
        let raw = store.loadActiveSession()
        if raw == nil && store.hasActiveSessionRecord() { return nil }
        // R-20: before any session generation exists (a legacy ledger, or the initial
        // tombstone of a ledger created for a pre-ledger install), an absent projection is
        // idle only without native contradiction. Session-owned restrictions still applied
        // mean a running legacy session lost its record; retain them as unavailable rather
        // than manufacture idle and clear them. A normal legacy end clears this store.
        let retainedNative = raw == nil && env.shield.retainsAppliedSettings()
        let result = ledger.transaction { state -> FlintSessionAuthority? in
            var authority = state.sessionAuthority
            if authority == nil && (state.version >= 3 || state.sessionAuthorityVersion != nil) { return nil }
            if retainedNative && authority?.latest == nil { return nil }
            // Shipped legacy ledgers had no generation field. Upgrade a positively readable
            // legacy absence once; after this migration only the latest tombstone proves idle.
            if authority == nil, store.isProtectionStateReadable() {
                authority = FlintSessionAuthority(initializedAt: state.initializedAt)
                if let raw { authority?.adopt(raw) }
            } else if authority?.latest == nil, let raw {
                authority?.adopt(raw)
            }
            guard let authority, authority.isValid else { return nil }
            state.sessionAuthority = authority
            state.sessionAuthorityVersion = 1
            return authority
        }
        guard store.isProtectionStateReadable() else { return nil }
        return (try? result.get()) ?? nil
    }

    func resolve(in store: FlintSessionStateStoring?) -> Resolution {
        guard let store, let authority = authority(in: store) else { return unavailable() }
        let raw = store.loadActiveSession()
        if raw == nil && store.hasActiveSessionRecord() { return unavailable() }
        if let generation = authority.latest, generation.phase == .installing, !authority.provesIdle {
            guard raw == nil || generation.matches(raw!)
                || (raw?.id == generation.previousSession?.id && raw?.monitorName == generation.previousMonitorName),
                  finishInstallation(generation, in: store) else { return unavailable() }
            var resolved = resolve(in: store)
            if resolved.available && resolved.session == nil { resolved.releaseAlreadyObserved = true }
            return resolved
        }
        if authority.provesIdle {
            if let session = authority.latest?.session,
               (!emitStartIfPending(session) || !emitExtensionIfPending(session)) {
                return unavailable()
            }
            if let raw {
                guard authority.latest?.matches(raw) == true else { return unavailable() }
                // A crash after the terminal commit can leave the old projection/resources.
                if raw.naturalEndObservedAt == nil { env.shield.clear() }
                guard store.retireProjection() else { return unavailable() }
                env.registrar.stopMonitoring([raw.monitorName] + FlintSessionController.pomodoroCarrierNames(for: raw))
            }
            return Resolution(available: true,
                releaseAlreadyObserved: raw != nil || authority.latest?.session.naturalEndObservedAt != nil)
        }
        guard let raw, let observed = authority.observedSession(matching: raw, clock: env.clock) else {
            return unavailable()
        }
        let verdict = FlintTimeIntegrity.verdict(for: observed, clock: env.clock)
        let session = observed.checkpointed(clock: env.clock)
        guard let ledger = env.ledger(), case .success = ledger.transaction({ state in
            guard var current = state.sessionAuthority else { throw FlintSessionAuthorityError.generationMismatch }
            try current.checkpoint(session)
            state.sessionAuthority = current
            // Durable monotonic checkpointing & post-reboot re-anchoring for Easy break cooldowns (`A4`, `EBB-B1`).
            state.ordinaryGrants?.pruneDeadEasyBudgets(sessionAuthority: state.sessionAuthority)
            state.ordinaryGrants?.checkpointEasyBudgets(at: FlintLedgerInstant(clock: env.clock))
        }) else { return unavailable() }
        if raw != session { store.saveActiveSession(session) }
        guard store.loadActiveSession() == session else { return unavailable() }
        guard emitStartIfPending(session) else { return unavailable() }
        guard emitExtensionIfPending(session) else { return unavailable() }
        if let observedEnd = session.naturalEndObservedAt {
            guard session.isLogicallyExpired(clock: env.clock),
                  terminate(session, outcome: .unconfirmed, route: "natural_end_unconfirmed", at: observedEnd) != nil else {
                return unavailable()
            }
            guard store.retireProjection() else { return unavailable() }
            env.registrar.stopMonitoring([session.monitorName] + FlintSessionController.pomodoroCarrierNames(for: session))
            return Resolution(available: true, timeVerdict: verdict, releaseAlreadyObserved: true)
        }
        return Resolution(available: true, session: session, timeVerdict: verdict)
    }

    /// Completion of one already-accepted desired state, including a crash before its session
    /// save. An applied generation never enters this recovery on an unexplained missing key.
    func finishInstallation(_ generation: FlintSessionAuthority.Generation,
                            in store: FlintSessionStateStoring) -> Bool {
        guard env.recoveryGate().permitsApplication else { return false }
        var session = generation.session.checkpointed(clock: env.clock)
        let selection = generation.selection.flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) }
        if generation.selection != nil && selection == nil { return false }
        if session.isLogicallyExpired(clock: env.clock) {
            if generation.restoresAppliedSession == true {
                // This interval actually applied before the interrupted replacement. Its own
                // deadline, rather than the unapplied replacement, authorizes completion.
                let instant = FlintLedgerInstant(clock: env.clock)
                let observed = session.checkpointed(clock: instant.clock)
                store.saveActiveSession(observed)
                guard store.loadActiveSession() == observed, markApplied(observed),
                      emitStartIfPending(observed),
                      terminate(observed, outcome: .completed, route: "completed", at: instant.wall) != nil else { return false }
                guard cleanupTerminated(observed, previousMonitor: generation.previousMonitorName, in: store) else { return false }
                FlintSessionLifecycle.didEnd(observed, route: .completed, at: instant.wall,
                    logicalEnd: instant.wall.addingTimeInterval(-max(0, observed.logicalOverrun(clock: instant.clock) ?? 0)))
                clearArmFailure()
                return true
            }
            if let previous = generation.previousSession {
                let observed = previous.checkpointed(clock: env.clock)
                let previousSelection = generation.previousApplication?.selection
                    ?? store.loadSessionSelection(sessionID: previous.id).flatMap { try? JSONEncoder().encode($0) }
                if !observed.isLogicallyExpired(clock: env.clock), previousSelection == nil {
                    // A legacy predecessor can still own the last-good native shield without
                    // a frozen target snapshot. Adopt its positively read current record;
                    // never clear/reapply unknown targets or stop its dependable end.
                    var adopted = FlintSessionAuthority(initializedAt: previous.startedAt)
                    adopted.adopt(previous)
                    guard store.isProtectionStateReadable(), let raw = store.loadActiveSession() else { return false }
                    // R-04: the projection may instead be this exact unapplied replacement,
                    // saved before its native application. The generation's own predecessor is
                    // then the positively known owner; restore it so ordinary stop and Emergency
                    // Pass scope can reach it. A missing or foreign projection still refuses.
                    let known: FlintActiveSession
                    if let current = adopted.observedSession(matching: raw, clock: env.clock) { known = current }
                    else if generation.matches(raw), FlintSessionAuthority.sameCommitment(raw, generation.session) { known = observed }
                    else { return false }
                    guard !known.isLogicallyExpired(clock: env.clock) else { return false }
                    let restored = known.checkpointed(clock: env.clock)
                    store.saveActiveSession(restored)
                    guard store.loadActiveSession() == restored,
                          let ledger = env.ledger(), case .success = ledger.transaction({ state in
                            guard var authority = state.sessionAuthority,
                                  authority.latest?.matches(session) == true else { throw FlintSessionAuthorityError.generationMismatch }
                            try authority.restorePrevious(restored, selection: nil,
                                retainingAppliedResources: true, at: env.clock.now())
                            state.sessionAuthority = authority
                            if session.id != restored.id {
                                state.resetHarder(cause: session.id)
                                state.ordinaryGrants?.pruneEasyBudget(sessionID: session.id)
                            }
                          }) else { return false }
                    if session.monitorName != restored.monitorName {
                        env.registrar.stopMonitoring([session.monitorName]
                            + FlintSessionController.pomodoroCarrierNames(for: session))
                    }
                    _ = unavailable() // known record, unknown target repair; keep health visible
                    return true
                }
                guard observed.isLogicallyExpired(clock: env.clock) || previousSelection != nil,
                      let ledger = env.ledger(), case .success = ledger.transaction({ state in
                        guard var authority = state.sessionAuthority,
                              authority.latest?.matches(session) == true else { throw FlintSessionAuthorityError.generationMismatch }
                        try authority.restorePrevious(observed, selection: previousSelection, at: env.clock.now())
                        state.sessionAuthority = authority
                        if session.id != observed.id {
                            state.resetHarder(cause: session.id)
                            state.ordinaryGrants?.pruneEasyBudget(sessionID: session.id)
                        }
                      }), case let .success(state) = ledger.peek(),
                      let restored = state.sessionAuthority?.latest else { return false }
                return finishInstallation(restored, in: store)
            }
            // Acceptance alone is not evidence that protection applied for the interval.
            // Commit the terminal result before releasing its exact projection/resources.
            store.saveActiveSession(session)
            guard store.loadActiveSession() == session,
                  terminate(session, outcome: .unconfirmed, route: "start_expired_unapplied", at: env.clock.now()) != nil else { return false }
            guard cleanupTerminated(session, previousMonitor: generation.previousMonitorName, in: store) else { return false }
            clearArmFailure()
            return true
        }
        if !session.isLogicallyExpired(clock: env.clock), let end = session.logicalEnd(clock: env.clock),
           !env.registrar.registeredActivityNames().contains(session.monitorName) {
            let rearmStart = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: env.clock.now())
            let rearmEnd = session.stableLogicalEnd(clock: env.clock) ?? FlintSessionAutoClearPlan.wholeSecond(atOrAfter: end)
            let plan = FlintSessionAutoClearPlan.make(start: rearmStart, end: max(rearmEnd, rearmStart),
                calendar: env.clock.calendar(), strategy: .endWarning)
            do { try env.registrar.startMonitoring(session.monitorName, plan: plan) } catch { return false }
            let updated = session.rearmed(monitorName: session.monitorName, plan: plan,
                at: rearmStart, countsTowardLimit: false).checkpointed(clock: env.clock)
            guard let ledger = env.ledger(), case .success = ledger.transaction({ state in
                guard var authority = state.sessionAuthority else { throw FlintSessionAuthorityError.generationMismatch }
                try authority.recordInstallingMonitor(updated)
                state.sessionAuthority = authority
            }) else { return false }
            session = updated
        }
        guard store.persistProjection(session, selection: selection) else { return false }
        if !session.isLogicallyExpired(clock: env.clock) {
            // A Pomodoro parent replays its phase, never a stale focus claim (design §4), and
            // applyShield picks the block-list or allow-list write for the session's mode (F02).
            if session.isInPomodoroRest(clock: env.clock), selection != nil {
                env.shield.clear()
            } else if !session.isInPomodoroRest(clock: env.clock) {
                do {
                    if let selection {
                        try FlintSessionController.applyShield(selection, for: session, shield: env.shield)
                    }
                } catch { return false }
                env.webRestrictions.reconcile(session, clock: env.clock)
            }
        }
        guard markApplied(session) else { return false }
        if generation.emitsExtension == true, let ledger = env.ledger() {
            // Crash-recovered extension cancels pending Harder waits while preserving committedCount
            // and leaving Easy break budgets untouched (Adjustments 6 & 7).
            _ = ledger.transaction { state in
                state.cancelHarderWait(cause: session.id)
                if let pending = state.ordinaryGrants?.pending {
                    for key in Array(state.harder.keys)
                        where state.harder[key]?.pending?.operationID == pending.operationID
                        && state.harder[key]?.pending?.kind == "break" {
                        state.cancelHarderWait(cause: key)
                    }
                    state.ordinaryGrants?.pending = nil
                }
                for key in Array(state.harder.keys) where state.harder[key]?.pending?.kind == "break" {
                    state.cancelHarderWait(cause: key)
                }
            }
        }
        if let previous = generation.previousMonitorName, previous != session.monitorName {
            env.registrar.stopMonitoring([previous])
        }
        guard emitStartIfPending(session) else { return false }
        clearArmFailure()
        env.reconcileRemovalGuard()
        guard emitExtensionIfPending(session) else { return false }
        return true
    }

    private func cleanupTerminated(_ session: FlintActiveSession, previousMonitor: String?,
                                   in store: FlintSessionStateStoring) -> Bool {
        if session.naturalEndObservedAt == nil { env.shield.clear() }
        guard store.retireProjection() else { return false }
        var monitors = [session.monitorName] + FlintSessionController.pomodoroCarrierNames(for: session)
        if let previousMonitor, previousMonitor != session.monitorName { monitors.append(previousMonitor) }
        env.registrar.stopMonitoring(monitors)
        env.reconcileRemovalGuard()
        return true
    }

    private func clearArmFailure() {
        FlintSessionHealth.update(in: env.healthDefaults()) { $0.lastArmFailure = nil }
    }

    /// Keep the start pending until synchronous lifecycle delivery returns. The flag repairs a
    /// crash after application but before delivery; it does not claim sink-level exactly-once IO.
    func emitStartIfPending(_ session: FlintActiveSession) -> Bool {
        guard let ledger = env.ledger(), case let .success(state) = ledger.peek(),
              let generation = state.sessionAuthority?.latest, generation.matches(session) else { return false }
        guard generation.phase == .applied, generation.emitsStart == true, generation.startEventEmitted != true else { return true }
        FlintSessionLifecycle.didStart(generation.session, replacing: generation.previousSession,
            source: generation.source, at: generation.session.startedAt)
        guard case .success = ledger.transaction({ state in
            guard state.sessionAuthority?.latest?.matches(session) == true else {
                throw FlintSessionAuthorityError.generationMismatch
            }
            state.sessionAuthority?.latest?.startEventEmitted = true
        }) else { return false }
        return true
    }

    /// Keep an accepted duration-extension lifecycle event pending until synchronous delivery
    /// completes. Publishes status BEFORE emitting `.extended` so `GlanceLifecycleSink` reads
    /// the fresh `logicalEnd` on its first pass (Adjustments 5 & 8).
    func emitExtensionIfPending(_ session: FlintActiveSession, at date: Date? = nil) -> Bool {
        guard let ledger = env.ledger(), case let .success(state) = ledger.peek(),
              let generation = state.sessionAuthority?.latest, generation.matches(session) else { return false }
        guard generation.phase == .applied,
              generation.emitsExtension == true,
              generation.extensionEventEmitted != true else { return true }
        let previousEndsAt = generation.previousEndsAt
            ?? generation.previousSession?.endsAt
            ?? generation.session.startedAt
        let observedAt = date ?? generation.session.lastRearmAt ?? env.clock.now()
        env.publishStatus()
        FlintSessionLifecycle.didExtend(generation.session, previousEndsAt: previousEndsAt, at: observedAt)
        guard case .success = ledger.transaction({ state in
            guard state.sessionAuthority?.latest?.matches(session) == true else {
                throw FlintSessionAuthorityError.generationMismatch
            }
            state.sessionAuthority?.latest?.extensionEventEmitted = true
        }) else { return false }
        return true
    }

    func markApplied(_ session: FlintActiveSession) -> Bool {
        guard let ledger = env.ledger(), case .success = ledger.transaction({ state in
            guard var authority = state.sessionAuthority else { throw FlintSessionAuthorityError.generationMismatch }
            let previousID = authority.latest?.previousSession?.id
            try authority.checkpoint(session)
            try authority.markApplied(session)
            state.sessionAuthority = authority
            if let previousID, previousID != session.id {
                state.resetHarder(cause: previousID)
                state.ordinaryGrants?.pruneEasyBudget(sessionID: previousID)
            }
        }) else { return false }
        return true
    }

    func terminate(_ session: FlintActiveSession, outcome: FlintAcceptedStartResult.Outcome,
                   route: String, at date: Date) -> Bool? {
        guard let ledger = env.ledger(), case let .success(changed) = ledger.transaction({ state -> Bool in
            guard var authority = state.sessionAuthority else { throw FlintSessionAuthorityError.generationMismatch }
            if !authority.provesIdle { try authority.checkpoint(session) }
            let changed = try authority.terminate(session, outcome: outcome, route: route, at: date)
            state.sessionAuthority = authority
            state.resetHarder(cause: session.id)
            state.ordinaryGrants?.pruneEasyBudget(sessionID: session.id)
            return changed
        }) else { _ = unavailable(); return nil }
        return changed
    }
}
#endif
