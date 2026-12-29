import Foundation

public struct FlintBreakContext {
    public struct Owner {
        public let contributor: FlintBreakContributor
        public let storeName: String
        public init(_ contributor: FlintBreakContributor, storeName: String) {
            self.contributor = contributor; self.storeName = storeName
        }
    }
    public let owners: [Owner]
    public let unavailableKinds: Set<FlintBreakScope.Target.Kind>
    public init(owners: [Owner], unavailableKinds: Set<FlintBreakScope.Target.Kind> = []) {
        self.owners = owners; self.unavailableKinds = unavailableKinds
    }
    var contributors: [FlintBreakContributor] { owners.map(\.contributor) }
    func canRelease(_ scope: FlintBreakScope) -> Bool {
        guard !scope.targets.contains(where: { unavailableKinds.contains($0.kind) }) else { return false }
        let apps = scope.targets.filter { $0.kind == .application }
        return owners.allSatisfy { owner in
            guard owner.contributor.cause?.isActive == true,
                  case let .allowList(allowed)? = owner.contributor.selection else { return true }
            return allowed.union(apps).count <= FlintShieldLimits.tokenCap
        }
    }
    func authorities(for grant: FlintBreakGrant) throws -> [FlintBreakAuthority] {
        try owners.filter { owner in grant.causes.contains { $0.causeID == owner.contributor.cause?.causeID } }
            .map { try .init(contributor: $0.contributor, storeName: $0.storeName) }
    }

    /// Build Hardcore break contributors for the three ledger-persisted strict timers
    /// (`instagram`, `usageCooldowns`, `delayedBlock`), validating their structure and
    /// decoding their selections so Ordinary Breaks cannot bypass or drop strict protection.
    /// Returns `nil` (fail closed) whenever any timer is structurally invalid, installing,
    /// has uncleared retired stores, or has undecodable targets.
    static func ledgerTimerOwners(
        from state: FlintLedgerState,
        at now: FlintLedgerInstant,
        calendar: Calendar,
        decodeSelection: (Data) -> FlintBreakScope?,
        decodeAppToken: (Data) -> FlintBreakScope.Target?
    ) -> [Owner]? {
        var owners: [Owner] = []

        if let cycle = state.instagram {
            guard !cycle.installing,
                  cycle.anchor.monotonic.isFinite, cycle.anchor.monotonic >= 0,
                  cycle.anchor.wall.timeIntervalSinceReferenceDate.isFinite,
                  cycle.carried.isFinite, cycle.carried >= 0 else { return nil }
            let live = !cycle.retired && cycle.disabled != true
            let pendingCleanup = (cycle.retired || cycle.disabled == true) && (cycle.pending == true || cycle.needsRepair)
            if live || pendingCleanup {
                guard let target = decodeAppToken(cycle.token) else { return nil }
                let frozen = FlintBreakScope(targets: [target])
                guard frozen.isValid else { return nil }
                if pendingCleanup {
                    let end = FlintLedgerInstant(wall: now.wall.addingTimeInterval(1),
                                                 monotonic: now.monotonic + 1, bootID: now.bootID)
                    owners.append(.init(.init(
                        cause: .init(causeID: InstagramCycle.ruleID, occurrenceID: cycle.generation.uuidString,
                                     revision: 0, kind: .timeLimit, tier: .hardcore, isActive: true, end: end.wall),
                        selection: .blockList(frozen), logicalEnd: end, timeKnown: true, harder: nil
                    ), storeName: InstagramCycle.cycleStore))
                } else {
                    let nightActive = InstagramCycle.isNight(now.wall, calendar: calendar)
                    let cooldownRemaining = cycle.cooling ? max(0, InstagramCycle.cooldown - cycle.elapsed(at: now)) : 0
                    let enforcing = nightActive || cooldownRemaining > 0
                    let logicalEnd: FlintLedgerInstant?
                    if enforcing {
                        guard let endDate = cycle.shieldEnd(now, calendar: calendar) else { return nil }
                        let remaining = endDate.timeIntervalSince(now.wall)
                        guard remaining.isFinite, remaining > 0 else { return nil }
                        logicalEnd = FlintLedgerInstant(wall: endDate,
                                                        monotonic: now.monotonic + remaining, bootID: now.bootID)
                    } else {
                        logicalEnd = nil
                    }
                    owners.append(.init(.init(
                        cause: .init(causeID: InstagramCycle.ruleID, occurrenceID: cycle.generation.uuidString,
                                     revision: 0, kind: .timeLimit, tier: .hardcore,
                                     isActive: enforcing, end: logicalEnd?.wall),
                        selection: .blockList(frozen), logicalEnd: logicalEnd, timeKnown: true, harder: nil
                    ), storeName: nightActive ? InstagramCycle.nightStore : InstagramCycle.cycleStore))
                }
            }
        }

        if let cooldowns = state.usageCooldowns {
            guard cooldowns.hasValidStructure, cooldowns.retiredStores.isEmpty else { return nil }
            for rule in cooldowns.rules {
                let activeRule = rule.enabled && !rule.retired
                let pendingInactive = !activeRule && (rule.pending || rule.needsRepair)
                guard activeRule || pendingInactive else { continue }
                guard let frozen = decodeSelection(rule.selectionData), frozen.isValid else { return nil }
                let remaining = activeRule && rule.cooling ? rule.remainingCooldown(at: now) : 0
                let enforcing = pendingInactive || (activeRule && rule.cooling)
                let logicalEnd: FlintLedgerInstant?
                if enforcing {
                    let span = remaining > 0 ? remaining : 1
                    logicalEnd = FlintLedgerInstant(wall: now.wall.addingTimeInterval(span),
                                                    monotonic: now.monotonic + span, bootID: now.bootID)
                } else {
                    logicalEnd = nil
                }
                owners.append(.init(.init(
                    cause: .init(causeID: rule.commitmentID, occurrenceID: rule.generation.uuidString,
                                 revision: 0, kind: .timeLimit, tier: .hardcore,
                                 isActive: enforcing, end: logicalEnd?.wall),
                    selection: .blockList(frozen), logicalEnd: logicalEnd, timeKnown: true, harder: nil
                ), storeName: rule.storeName))
            }
        }

        if let block = state.delayedBlock {
            guard block.hasValidStructure else { return nil }
            if block.finished {
                if block.needsRepair {
                    guard let frozen = decodeSelection(block.selectionData), frozen.isValid else { return nil }
                    let end = FlintLedgerInstant(wall: now.wall.addingTimeInterval(1),
                                                 monotonic: now.monotonic + 1, bootID: now.bootID)
                    owners.append(.init(.init(
                        cause: .init(causeID: FlintDelayedBlock.commitmentID, occurrenceID: block.generation.uuidString,
                                     revision: 0, kind: .oneShotSchedule, tier: .hardcore,
                                     isActive: true, end: end.wall),
                        selection: .blockList(frozen), logicalEnd: end, timeKnown: true, harder: nil
                    ), storeName: FlintDelayedBlock.storeName))
                }
            } else {
                guard let frozen = decodeSelection(block.selectionData), frozen.isValid else { return nil }
                let phase = block.phase(at: now)
                switch phase {
                case .grace:
                    owners.append(.init(.init(
                        cause: .init(causeID: FlintDelayedBlock.commitmentID, occurrenceID: block.generation.uuidString,
                                     revision: 0, kind: .oneShotSchedule, tier: .hardcore,
                                     isActive: false, end: block.blockEnd),
                        selection: .blockList(frozen), logicalEnd: nil, timeKnown: true, harder: nil
                    ), storeName: FlintDelayedBlock.storeName))
                case let .blocking(until):
                    let remaining = until.timeIntervalSince(now.wall)
                    guard remaining.isFinite, remaining > 0 else { return nil }
                    let end = FlintLedgerInstant(wall: until,
                                                 monotonic: now.monotonic + remaining, bootID: now.bootID)
                    owners.append(.init(.init(
                        cause: .init(causeID: FlintDelayedBlock.commitmentID, occurrenceID: block.generation.uuidString,
                                     revision: 0, kind: .oneShotSchedule, tier: .hardcore,
                                     isActive: true, end: until),
                        selection: .blockList(frozen), logicalEnd: end, timeKnown: true, harder: nil
                    ), storeName: FlintDelayedBlock.storeName))
                case .finished:
                    // Elapsed on clock but `finished == false` means shield clear is still pending.
                    let end = FlintLedgerInstant(wall: now.wall.addingTimeInterval(1),
                                                 monotonic: now.monotonic + 1, bootID: now.bootID)
                    owners.append(.init(.init(
                        cause: .init(causeID: FlintDelayedBlock.commitmentID, occurrenceID: block.generation.uuidString,
                                     revision: 0, kind: .oneShotSchedule, tier: .hardcore,
                                     isActive: true, end: end.wall),
                        selection: .blockList(frozen), logicalEnd: end, timeKnown: true, harder: nil
                    ), storeName: FlintDelayedBlock.storeName))
                }
            }
        }

        return owners
    }

    /// Re-resolve ALL contributors for each target, including revision-zero session ends.
    /// An unknown/category overlap never proves release. Returned scope only shrinks.
    func authorizedTargets(for record: FlintOrdinaryGrantState.Record, at now: FlintLedgerInstant)
        -> Set<FlintBreakScope.Target> {
        guard record.remaining(at: now) > 0, contributors.allSatisfy({
            $0.cause != nil && $0.selection != nil && ($0.cause?.isActive != true || $0.timeKnown)
        }) else { return [] }
        let request = FlintBreakScope(targets: record.releasedTargets)
        let resolution = FlintBreakScopeResolution.resolve(request: request, contributors: contributors)
        guard !resolution.stateUnavailable else { return [] }
        return resolution.releasable.targets.filter { target in
            guard !unavailableKinds.contains(target.kind) else { return false }
            let blocking = resolution.blocking.filter { $0.targets.contains(target) }
            return !blocking.isEmpty && blocking.allSatisfy { entry in
                guard let owner = owners.first(where: { $0.contributor.cause?.causeID == entry.cause.causeID }),
                      let accepted = record.authorities.first(where: { $0.cause.causeID == entry.cause.causeID }) else { return false }
                return accepted.matches(owner.contributor, storeName: owner.storeName)
            }
        }
    }
}

public enum FlintBreakOutcome: Equatable {
    case waiting(FlintBreakAuthorization.Request, remaining: TimeInterval, total: TimeInterval)
    case confirmation(FlintBreakAuthorization.Request)
    case active(FlintOrdinaryGrantState.Record, remaining: TimeInterval)
    case ended(FlintBreakEndReason)
    case refused(FlintOrdinaryBreakError)
}

public enum FlintOrdinaryBreakResumeOutcome: Equatable { case ended, applying, unavailable }

/// Injectable transaction/native seam. The live transition takes session → rules locks;
/// context is read again inside every ledger transaction. Native effects never authorize a
/// grant: a registered carrier and positively read-back durable record precede release.
public final class FlintOrdinaryBreakService {
    public enum Callback { case start, warning, end }
    private let ledger: FlintProtectionLedger
    private let clock: FlintClock
    private let transition: (() -> Void) -> Bool
    private let context: (FlintLedgerState, FlintLedgerInstant) -> FlintBreakContext?
    private let register: (FlintOrdinaryGrantState.Record, TimeInterval) throws -> Void
    private let registered: (String) -> Bool
    private let stop: (String) -> Void
    private let apply: ([FlintOrdinaryGrantState.Record], FlintBreakContext?, FlintLedgerInstant) throws -> Void
    private let gate: () -> FlintPassRecoveryGate
    private let reportFailure: (String, String) -> Void
    private let reportRecovery: ([String]) -> Void
    private let history: FlintProtectionHistoryProjection.BreakAppend?
    private let publish: () -> Void
    private let wait: (TimeInterval) -> Void

    public init(ledger: FlintProtectionLedger, clock: FlintClock,
                transition: @escaping (() -> Void) -> Bool,
                context: @escaping (FlintLedgerState, FlintLedgerInstant) -> FlintBreakContext?,
                register: @escaping (FlintOrdinaryGrantState.Record, TimeInterval) throws -> Void,
                registered: @escaping (String) -> Bool, stop: @escaping (String) -> Void,
                apply: @escaping ([FlintOrdinaryGrantState.Record], FlintBreakContext?, FlintLedgerInstant) throws -> Void,
                gate: @escaping () -> FlintPassRecoveryGate = { .enforcing },
                reportFailure: @escaping (String, String) -> Void = { _, _ in },
                reportRecovery: @escaping ([String]) -> Void = { _ in },
                history: FlintProtectionHistoryProjection.BreakAppend? = nil,
                publish: @escaping () -> Void = {},
                wait: @escaping (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)) {
        self.ledger = ledger; self.clock = clock; self.transition = transition; self.context = context
        self.register = register; self.registered = registered; self.stop = stop; self.apply = apply; self.gate = gate
        self.reportFailure = reportFailure
        self.reportRecovery = reportRecovery
        self.history = history
        self.publish = publish
        self.wait = wait
    }

    private struct ReconcileResult {
        let applied: Bool
        let shouldPublish: Bool
    }

    public func request(scope: FlintBreakScope, operationID: String? = nil) -> FlintBreakOutcome {
        var answer: FlintBreakOutcome = .refused(.unavailable)
        guard transition({
            guard self.gate().permitsApplication, self.reconcileLocked().applied else { return }
            let result = self.ledger.transaction { state -> FlintBreakOutcome in
                let now = FlintLedgerInstant(clock: self.clock)
                guard let context = self.context(state, now), scope.isValid,
                      context.canRelease(scope) else { throw FlintOrdinaryBreakError.unavailable }
                var grants = state.ordinaryGrants ?? FlintOrdinaryGrantState()
                let id = try operationID ?? (grants.pending?.scope == scope ? grants.pending?.operationID : nil) ?? grants.newOperationID()
                let request = FlintBreakAuthorization.Request(operationID: id, scope: scope)
                if let receipt = grants.receipt(for: request) { return .ended(receipt.reason) }
                if let record = grants.records.first(where: { $0.grant.operationID == id }) {
                    guard record.grant.scope == scope else { throw FlintOrdinaryBreakError.unavailable }
                    return record.endReason.map(FlintBreakOutcome.ended) ?? .active(record, remaining: record.remaining(at: now))
                }
                guard grants.validOperation(id, generation: grants.generation), !grants.contains(id) else {
                    return .refused(.expiredRequest)
                }
                guard grants.hasCapacity else { return .refused(.capacity) }
                switch FlintBreakAuthorization.decide(contributors: context.contributors,
                    existingGrants: grants.records.filter { $0.endReason == nil }.map(\.grant),
                    request: request, clock: now.clock, easyBudgets: grants.easyBudgets ?? [:]) {
                case let .deny(reason): return self.denied(reason, grants: grants, now: now)
                case .confirmEasy:
                    grants.pending = request; state.ordinaryGrants = grants
                    return .confirmation(request)
                case let .wait(total, causes):
                    let binding = FlintBreakAuthorization.waitScope(request: request, contributors: context.contributors)
                    guard !binding.isEmpty else { throw FlintOrdinaryBreakError.unavailable }
                    var remaining: TimeInterval = 0
                    for cause in causes {
                        switch state.requestHarderWait(cause: cause.causeID, kind: "break", scope: binding,
                                                      operationID: id, at: now) {
                        case let .waiting(left): remaining = max(remaining, left)
                        case .matured: break
                        case .none: throw FlintOrdinaryBreakError.unavailable
                        }
                    }
                    grants.pending = request; state.ordinaryGrants = grants
                    return remaining > 0 ? .waiting(request, remaining: remaining, total: total) : .confirmation(request)
                case .replay, .replayExpired: throw FlintOrdinaryBreakError.unavailable
                }
            }
            if case let .success(value) = result { answer = value }
        }) else { return .refused(.unavailable) }
        return answer
    }

    public func confirm(_ request: FlintBreakAuthorization.Request) -> FlintBreakOutcome {
        var answer: FlintBreakOutcome = .refused(.unavailable)
        guard transition({
            guard self.gate().permitsApplication else { return }
            guard self.reconcileLocked().applied else {
                if case let .success(state) = self.ledger.peek(),
                   let record = state.ordinaryGrants?.records.first(where: {
                       $0.grant.operationID == request.operationID && $0.grant.scope == request.scope &&
                           $0.remaining(at: .init(clock: self.clock)) > 0
                   }) { answer = .active(record, remaining: record.remaining(at: .init(clock: self.clock))) }
                return
            }
            var registration: String?
            var refusal: FlintOrdinaryBreakError?
            let committed = self.ledger.transaction { state -> String in
                let now = FlintLedgerInstant(clock: self.clock)
                guard let grants = state.ordinaryGrants, let context = self.context(state, now) else {
                    throw FlintOrdinaryBreakError.unavailable
                }
                guard context.canRelease(request.scope) else {
                    throw FlintOrdinaryBreakError.unavailable
                }
                if let receipt = grants.receipt(for: request) { return receipt.grantID }
                if let record = grants.records.first(where: { $0.grant.operationID == request.operationID }) {
                    guard record.grant.scope == request.scope else { throw FlintOrdinaryBreakError.unavailable }
                    return record.grant.id // read-back below decides live versus terminal receipt
                }
                guard grants.pending == request, grants.validOperation(request.operationID, generation: grants.generation),
                      !grants.contains(request.operationID) else {
                    refusal = .expiredRequest; throw FlintOrdinaryBreakError.expiredRequest
                }
                let result = FlintBreakAuthorization.commitPlan(contributors: context.contributors,
                    existingGrants: grants.records.filter { $0.endReason == nil }.map(\.grant), request: request,
                    clock: now.clock, grantID: UUID().uuidString, confirmed: true,
                    easyBudgets: grants.easyBudgets ?? [:])
                guard case let .commit(plan) = result else {
                    switch result {
                    case .waitNotMatured: refusal = .waitNotMatured
                    case .pendingMismatch: refusal = .pendingMismatch
                    case .denied(.hardcore): refusal = .hardcore
                    case .denied(.easyBudgetExhausted): refusal = .easyBudgetExhausted
                    case let .denied(.easyCooldown(left)): refusal = .easyCooldown(left)
                    default: refusal = .unavailable
                    }
                    throw refusal!
                }
                let authorities = try context.authorities(for: plan.grant)
                // Validate the entire batch against a value copy before native registration.
                var checked = state
                try checked.commitOrdinaryBreak(plan, authorities: authorities, request: request,
                                               contributors: context.contributors, at: now)
                let record = FlintOrdinaryGrantState.Record(grant: plan.grant, authorities: authorities)
                registration = record.activityName
                try self.register(record, record.remaining(at: now))
                guard self.registered(record.activityName), record.remaining(at: .init(clock: self.clock)) > 0 else {
                    throw FlintOrdinaryBreakError.unavailable
                }
                try state.commitOrdinaryBreak(plan, authorities: authorities, request: request,
                                             contributors: context.contributors, at: .init(clock: self.clock))
                state.ordinaryGrants?.pending = nil
                return record.grant.id
            }
            guard case let .success(id) = committed else {
                if let registration { self.stop(registration) }
                answer = .refused(refusal ?? .unavailable); return
            }
            // Acceptance is durable even if native application needs retry. Surface that
            // pending state, rather than suggesting the accepted/charged request failed.
            let reconciled = self.reconcileLocked()
            if !reconciled.shouldPublish { self.publish() }
            guard case let .success(state) = self.ledger.peek() else { return }
            if let receipt = state.ordinaryGrants?.receipt(for: request) { answer = .ended(receipt.reason); return }
            guard let record = state.ordinaryGrants?.records.first(where: { $0.grant.id == id }) else { return }
            answer = record.endReason.map(FlintBreakOutcome.ended) ?? .active(record, remaining: record.remaining(at: .init(clock: self.clock)))
        }) else { return .refused(.unavailable) }
        return answer
    }

    public func cancel(_ request: FlintBreakAuthorization.Request) {
        _ = transition {
            _ = self.ledger.transaction { state in
                for key in state.harder.keys where state.harder[key]?.pending?.operationID == request.operationID &&
                    state.harder[key]?.pending?.kind == "break" { state.cancelHarderWait(cause: key) }
                if state.ordinaryGrants?.pending == request { state.ordinaryGrants?.pending = nil }
            }
        }
    }

    public func resumeNow(grantID: String) -> Bool {
        resumeNowOutcome(grantID: grantID) == .ended
    }

    public func resumeNowOutcome(grantID: String) -> FlintOrdinaryBreakResumeOutcome {
        var outcome: FlintOrdinaryBreakResumeOutcome = .unavailable
        guard transition({
            guard case .success = self.ledger.transaction({ state in
                guard let i = state.ordinaryGrants?.records.firstIndex(where: { $0.grant.id == grantID }) else {
                    throw FlintOrdinaryBreakError.unavailable
                }
                state.ordinaryGrants?.endRecord(at: i, reason: .resumeNow, at: .init(clock: self.clock),
                                                sessionAuthority: state.sessionAuthority)
            }) else { return }
            let reconciled = self.reconcileLocked()
            if !reconciled.shouldPublish { self.publish() }
            outcome = reconciled.applied ? .ended : .applying
        }) else { return .unavailable }
        return outcome
    }

    @discardableResult
    public func reconcile(activity: String? = nil, callback: Callback? = nil) -> Bool {
        // An end or warning callback arriving up to `endSlack` early (DeviceActivity resolves
        // whole seconds) waits out the brief remainder before taking `transition`, so no lock
        // is held during the wait and a <= 1s early warning cleanly finishes the break instead
        // of re-arming a new 15-minute carrier. This peek is advisory: `reconcileEnforcementLocked`
        // re-verifies `remaining(at: now) == 0` under the lock so re-shielding never fires early.
        if let activity, callback == .warning || callback == .end,
           case let .success(state) = ledger.peek(),
           let record = state.ordinaryGrants?.records.first(where: {
               $0.endReason == nil && $0.activityName == activity
           }) {
            let advisoryNow = FlintLedgerInstant(clock: clock)
            if FlintOrdinaryGrantState.validObservation(advisoryNow),
               FlintLedgerInstant.isSameBootWithinTolerance(record.grant.acceptedAt.bootID, advisoryNow.bootID),
               advisoryNow.monotonic >= record.grant.acceptedAt.monotonic {
                let remaining = record.remaining(at: advisoryNow)
                if remaining.isFinite, remaining > 0, remaining <= FlintTimeIntegrity.endSlack {
                    wait(remaining)
                }
            }
        }
        var success = false
        guard transition({ success = self.reconcileLocked(activity: activity, callback: callback).applied }) else { return false }
        return success
    }

    /// Every break transition in any process passes through here. After the enforcement
    /// work, committed break intents are projected into history (ADR-012 §11) and any
    /// committed state change publishes the shared status snapshot. Projection is best
    /// effort and never changes this result: a failed receipt leaves the intent in the
    /// ledger outbox for the next drain or host refresh.
    private func reconcileLocked(activity: String? = nil, callback: Callback? = nil) -> ReconcileResult {
        let outcome = reconcileEnforcementLocked(activity: activity, callback: callback)
        if let history { FlintProtectionHistoryProjection.drainOrdinaryBreaks(ledger: ledger, append: history) }
        if outcome.shouldPublish { publish() }
        return outcome
    }

    private func reconcileEnforcementLocked(activity: String?, callback: Callback?) -> ReconcileResult {
        let result = ledger.transaction { state -> (records: [FlintOrdinaryGrantState.Record], mutated: Bool) in
            guard var grants = state.ordinaryGrants else { return ([], false) }
            let initialRecords = grants.records
            let now = FlintLedgerInstant(clock: self.clock)
            guard FlintOrdinaryGrantState.validObservation(now) else { throw FlintOrdinaryBreakError.unavailable }
            // Prune proven-dead Easy budgets and checkpoint live ones (`A4`, `EBB-B1`).
            // Intentionally excluded from `mutated` / `shouldPublish` so idle cooldown checkpoints
            // or dead-budget cleanup never republish Live Activity (`N1`).
            grants.pruneDeadEasyBudgets(sessionAuthority: state.sessionAuthority)
            grants.checkpointEasyBudgets(at: now)
            let context = self.context(state, now)
            for i in grants.records.indices where grants.records[i].endReason == nil {
                let record = grants.records[i]
                if !FlintLedgerInstant.isSameBootWithinTolerance(record.grant.acceptedAt.bootID, now.bootID)
                    || now.monotonic < record.grant.acceptedAt.monotonic {
                    grants.endRecord(at: i, reason: .reboot, at: now, sessionAuthority: state.sessionAuthority)
                } else if record.remaining(at: now) == 0 {
                    grants.endRecord(at: i, reason: .deadline, at: now, sessionAuthority: state.sessionAuthority)
                    let late = max(0, now.monotonic - record.grant.deadline.monotonic)
                    if late > 1 {
                        state.remember(.init(id: record.grant.id + ".break.expiry", kind: "break.expiry",
                            result: callback == .end ? "missed_warning_recovered" : "late_reshield",
                            at: now.wall))
                    }
                } else if let context {
                    let allowed = context.authorizedTargets(for: record, at: now)
                    if allowed != record.releasedTargets {
                        grants.records[i].releasedTargets = allowed; grants.records[i].applicationPending = true
                        if allowed.isEmpty {
                            let newCause = context.owners.contains { owner in
                                owner.contributor.cause?.isActive == true && !record.authorities.contains {
                                    $0.cause.causeID == owner.contributor.cause?.causeID
                                }
                            }
                            let oldStillPresent = context.owners.contains { owner in
                                owner.contributor.cause?.isActive == true && record.authorities.contains {
                                    $0.cause.causeID == owner.contributor.cause?.causeID
                                }
                            }
                            grants.endRecord(at: i, reason: newCause && oldStillPresent ? .newCommitment : .supersession,
                                             at: now, sessionAuthority: state.sessionAuthority)
                        }
                    }
                }
                guard grants.records[i].endReason == nil else { continue }
                let elapsed = record.carrierCheckpoint.elapsed(until: now)
                let clockMoved = elapsed.map { abs(now.wall.timeIntervalSince(record.carrierCheckpoint.wall) - $0) > FlintTimeIntegrity.discontinuityThreshold } ?? true
                let repair = !self.registered(record.activityName) || clockMoved ||
                    (activity == record.activityName && (callback == .warning || callback == .end))
                if repair {
                    do {
                        try self.register(grants.records[i], record.remaining(at: now))
                        guard self.registered(record.activityName) else { throw FlintOrdinaryBreakError.unavailable }
                        grants.records[i].carrierCheckpoint = now
                    } catch {
                        grants.endRecord(at: i, reason: .carrierFailed, at: now, sessionAuthority: state.sessionAuthority)
                        state.remember(.init(id: record.grant.id + ".break.carrier_failed", kind: "break.carrier_failed",
                            result: "protection_restoration_pending", at: now.wall))
                    }
                }
            }
            state.ordinaryGrants = grants
            return (grants.records, grants.records != initialRecords)
        }
        guard case let .success((records, mutated)) = result else {
            return .init(applied: false, shouldPublish: false)
        }
        let hadPendingOrEnded = records.contains(where: { $0.applicationPending || $0.endReason != nil })
        let shouldPublish = mutated || hadPendingOrEnded
        if let activity, !records.contains(where: { $0.activityName == activity }) { stop(activity) }
        if records.isEmpty {
            guard gate() != .unavailable else { return .init(applied: false, shouldPublish: shouldPublish) }
            reportRecovery([])
            return .init(applied: true, shouldPublish: shouldPublish)
        }
        // Native application follows a fresh durable snapshot while the outer transition
        // still excludes callbacks and policy changes. Deadlines are checked again here.
        guard case let .success(state) = ledger.peek() else {
            return .init(applied: false, shouldPublish: shouldPublish)
        }
        let now = FlintLedgerInstant(clock: clock)
        let current = context(state, now)
        switch gate() {
        case .enforcing:
            do { try apply(records, current, now) } catch { return .init(applied: false, shouldPublish: shouldPublish) }
        case .suspended:
            // Active Emergency Pass owns shield release; do not re-apply shields during recovery.
            break
        case .unavailable:
            // Fail closed: never stop carriers, clear applicationPending, archive, or clear arming health.
            return .init(applied: false, shouldPublish: shouldPublish)
        }
        for record in records where record.endReason != nil {
            stop(record.activityName)
            if record.endReason == .carrierFailed { reportFailure(record.activityName, FlintBreakEndReason.carrierFailed.message) }
        }
        let applied = (try? ledger.transaction { state in
            guard var grants = state.ordinaryGrants else { return }
            let clearedAt = FlintLedgerInstant(clock: self.clock)
            for i in grants.records.indices { grants.records[i].applicationPending = false }
            try grants.archiveFinished(at: clearedAt, sessionAuthority: state.sessionAuthority)
            grants.pruneDeadEasyBudgets(sessionAuthority: state.sessionAuthority)
            state.ordinaryGrants = grants
        }.get()) != nil
        if applied && !records.contains(where: { $0.endReason == .carrierFailed }) {
            reportRecovery(records.filter { $0.remaining(at: now) > 0 }.map(\.activityName))
        }
        return .init(applied: applied, shouldPublish: shouldPublish)
    }

    /// Delivers committed break intents to `append` (a durable history receipt) under the
    /// same transition as every break mutation. A retry reuses each row's stable ID, so a
    /// crash after append but before acknowledgement does not duplicate history.
    public func drainEvents(append: FlintProtectionHistoryProjection.BreakAppend) -> Bool {
        var success = false
        guard transition({
            success = FlintProtectionHistoryProjection.drainOrdinaryBreaks(ledger: self.ledger, append: append)
        }) else { return false }
        return success
    }

    /// Whether an unavailable-context fallback should still restore an authority's shield:
    /// untimed Easy owners always restore; finite owners restore while on the same boot
    /// candidate (including iOS 27 `boottime:` NTP/wall shifts) before their monotonic end.
    static func shouldRestoreUnavailableAuthority(logicalEnd: FlintLedgerInstant?,
                                                  at now: FlintLedgerInstant) -> Bool {
        guard let logicalEnd else { return true }
        return FlintLedgerInstant.isSameBootCandidate(logicalEnd.bootID, now.bootID)
            && logicalEnd.monotonic > now.monotonic
    }

    private func denied(_ reason: FlintBreakAuthorization.Denial, grants: FlintOrdinaryGrantState,
                        now: FlintLedgerInstant) -> FlintBreakOutcome {
        switch reason {
        case .hardcore: return .refused(.hardcore)
        case .unavailable: return .refused(.unavailable)
        case .easyBudgetExhausted: return .refused(.easyBudgetExhausted)
        case let .easyCooldown(left): return .refused(.easyCooldown(left))
        case let .activeGrant(left):
            if let record = grants.records.first(where: { $0.remaining(at: now) > 0 }) { return .active(record, remaining: left) }
            return .refused(.activeGrant(left))
        }
    }
}
