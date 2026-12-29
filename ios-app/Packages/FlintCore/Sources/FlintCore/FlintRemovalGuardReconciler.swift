import Foundation
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import FamilyControls
import ManagedSettings
import DeviceActivity

/// The only owner of the derived removal setting. OS assignment/read-back proves requested
/// configuration, not that a particular iOS version actually prevents deletion.
public struct FlintRemovalGuardReconciler {
    public static let storeName = "flint.guard"
    public static let migrationKey = "flint.removalGuard.sessionStoreMigration.v1"

    public struct Report: Equatable {
        public var decision: FlintRemovalGuard.Decision = .keep
        public var applied = false
        public var migrated = false
        public var offFinalized = false
        public var until: Date?
        var hardcoreUntil: Date?
        var allFiniteUntil: Date?
    }

    struct Environment {
        var clock: FlintClock
        var withAuthority: (() -> Void) -> Bool
        var withConsentLock: (() -> Void) -> Bool = { body in
            FlintRemovalGuardConsentLock(directory: nil).withLock(body) != nil
        }
        var recoveryGate: (FlintClock) -> FlintPassRecoveryGate
        var pendingPassRelease: () -> Bool? = { false }
        var storageReady: () -> Bool = { true }
        var inventory: (FlintClock) -> [FlintRemovalGuardOwner]?
        var isAuthorized: () -> Bool
        var write: (_ store: String, _ deny: Bool?) throws -> Void
        var migrationComplete: () throws -> Bool
        var clearLegacy: () throws -> Void
        var markMigration: () throws -> Void
        var preference: FlintRemovalGuardPreference.Store?
        var allFinitePreference: FlintRemovalGuardPreference.Store? = nil

        func currentOwners(_ clock: FlintClock) -> [FlintRemovalGuardOwner]? {
            guard var owners = inventory(clock) else { return nil }
            if owners.contains(where: { $0.removalGuard == true }) {
                switch preference?.load() {
                case .unavailable: return nil
                case .absent, nil: break
                case let .value(value, _):
                    if let generation = value.consentID {
                        for i in owners.indices where owners[i].hardcoreGeneration != generation { owners[i].removalGuard = nil }
                    }
                }
            }
            if owners.contains(where: { $0.allFiniteGuard != nil }) {
                let consent: UUID?
                switch allFinitePreference?.load() {
                case .unavailable, nil: return nil
                case .absent: consent = nil
                case let .value(value, _): consent = value.enabled ? value.consentID : nil
                }
                for i in owners.indices where owners[i].allFiniteGuard != consent {
                    owners[i].allFiniteGuard = nil
                }
            }
            return owners
        }
    }

    let environment: Environment
    init(environment: Environment) { self.environment = environment }

    @discardableResult
    public static func reconcile() -> Report {
        Self(environment: .live).reconcile()
    }

    @discardableResult
    func reconcile() -> Report {
        var report = Report()
        let env = environment
        guard env.storageReady() else { return report }
        _ = env.withAuthority {
            guard env.withConsentLock({
            // Freeze time and the matching calendar together for registration comparisons.
            var clock = FlintLedgerInstant(clock: env.clock).clock
            let calendar = env.clock.calendar()
            clock.calendar = { calendar }
            func finishOff(_ store: FlintRemovalGuardPreference.Store?, scope: FlintRemovalGuardScope,
                           owners: [FlintRemovalGuardOwner]?) -> Bool {
                guard let store else { return false }
                switch store.load() {
                case .absent: return true
                case .unavailable: return false
                case let .value(value, _):
                    guard value.deferredOffUntil != nil else { return true }
                    switch FlintRemovalGuard.decidePreferenceChange(to: false, owners: owners,
                        clock: clock, scope: scope) {
                    case .allow:
                        do {
                            try store.save(.init(enabled: false, disclosedAt: value.disclosedAt,
                                                 disclosureVersion: value.disclosureVersion,
                                                 consentID: scope == .hardcoreOnly ? UUID() : nil))
                            return true
                        } catch {
                            return false
                        }
                    case .deferUntil:
                        return true
                    case .deny, .wait, .notApplicable:
                        return false
                    }
                }
            }
            func verifyBothScopes(owners: [FlintRemovalGuardOwner]?) -> Bool {
                let hardcoreOK = finishOff(env.preference, scope: .hardcoreOnly, owners: owners)
                let finiteOK = finishOff(env.allFinitePreference, scope: .allFiniteActiveBlocks, owners: owners)
                return hardcoreOK && finiteOK
            }
            let owners: [FlintRemovalGuardOwner]?
            var passOffFinalized = false
            switch env.recoveryGate(clock) {
            case .suspended:
                // A positively committed pass covers every owner, including unreadable
                // domains and new occurrences. Its release cannot depend on their reads.
                owners = []
            case .enforcing:
                // If a committed pass release did not finish persisting a pending-off
                // preference (for example after a storage write failure), retry finalizing
                // it against empty owners before reading currentOwners or allowing rearm.
                switch env.pendingPassRelease() {
                case nil:
                    return
                case true:
                    guard verifyBothScopes(owners: []) else { return }
                    passOffFinalized = true
                case false:
                    break
                }
                owners = env.currentOwners(clock)
            case .unavailable:
                return
            }
            report.decision = FlintRemovalGuard.decide(owners: owners, clock: clock)
            // Keep never reconciles denyAppRemoval (applied == false); never report
            // offFinalized == true here so Emergency Pass resume cannot acknowledge
            // without reconciling the guard store (R3).
            guard report.decision != .keep else {
                return
            }
            // Permission loss never authorizes arming. Clearing remains available, especially
            // during committed pass recovery; do not use permitsApplication here.
            if report.decision == .deny && !env.isAuthorized() {
                report.offFinalized = passOffFinalized || verifyBothScopes(owners: owners)
                return
            }
            do {
                try env.write(Self.storeName, report.decision == .deny ? true : nil)
                report.applied = true
                if report.decision == .deny {
                    let active = owners?.filter {
                        FlintRemovalGuard.decide(owners: [$0], clock: clock) == .deny
                    } ?? []
                    report.until = active.compactMap(\.logicalEnd?.wall).max()
                    report.hardcoreUntil = active.filter { $0.removalGuard == true && $0.cause?.tier == .hardcore }.compactMap(\.logicalEnd?.wall).max()
                    report.allFiniteUntil = active.filter { $0.allFiniteGuard != nil && $0.finiteWakeVerified }.compactMap(\.logicalEnd?.wall).max()
                }
                // Release is an idempotent successful apply, including an already-clear
                // guard. Keep and failed assignment cannot retire the old writer's value.
                if try !env.migrationComplete() {
                    try env.clearLegacy()
                    try env.markMigration()
                }
                report.migrated = try env.migrationComplete()
            } catch { /* Retry the exact derived-write → old-clear → marker order next time. */ }
            guard report.applied else { return }
            report.offFinalized = verifyBothScopes(owners: owners)
            }) else { return }
        }
        return report
    }

    static func migrationComplete(defaults: UserDefaults?) throws -> Bool {
        guard let defaults, defaults.ruleReadReady else { throw FlintRemovalGuardPreference.Error.unavailable }
        let marker = defaults.ruleObject(migrationKey)
        guard !(marker is NSNull) else { throw FlintRemovalGuardPreference.Error.unavailable }
        // Missing, stale or malformed markers all require the same idempotent migration.
        return marker as? String == "complete-v1"
    }

    static func markMigration(defaults: UserDefaults?) throws {
        guard let defaults else { throw FlintRemovalGuardPreference.Error.unavailable }
        if defaults.usesRuleIndex {
            guard defaults.commitRuleValues([migrationKey: "complete-v1"]) else {
                throw FlintRemovalGuardPreference.Error.unavailable
            }
        } else {
            defaults.set("complete-v1", forKey: migrationKey)
        }
        guard try migrationComplete(defaults: defaults) else { throw FlintRemovalGuardPreference.Error.readBackFailed }
    }
}

extension FlintRemovalGuardReconciler.Environment {
    static var live: Self {
        var rules = FlintRuleReloadEnvironment.live
        // This adapter only reads committed recovery. Replaying the pass here would recurse
        // into its release closure and can deadlock. Preserve the same lock order without
        // calling prepareForPolicyMutation or gating release on permitsApplication.
        rules.withTransitionBoundary = { body in
            FlintSessionController().withTransition { body(); return true } ?? false
        }
        let defaults = UserDefaults.flintGroup
        return .init(clock: .system,
            withAuthority: { work in
                FlintRuleStoreLock.withLock(environment: rules) { work(); return true } ?? false
            }, withConsentLock: { work in
                FlintRemovalGuardConsentLock.appGroup().withLock(work) != nil
            }, recoveryGate: { clock in
                .read(at: .init(clock: clock))
            }, pendingPassRelease: {
                guard let ledger = FlintProtectionLedger.appGroup(), case let .success(state) = ledger.peek(),
                      state.hasValidPassRecovery else { return nil }
                return state.emergencyRecovery?.releasePending == true
            }, storageReady: {
                FlintSleepPair.readyForReconciler(.flintGroup)
            }, inventory: { clock in
                FlintRemovalGuardInventory.load(environment: rules, store: FlintGroupStore(), clock: clock)
            }, isAuthorized: {
                AuthorizationCenter.shared.authorizationStatus.flintAllowsScreenTime
            },
            write: { name, value in
                let store = ManagedSettingsStore(named: .init(name))
                store.application.denyAppRemoval = value
                guard store.application.denyAppRemoval == value else { throw FlintRemovalGuardPreference.Error.readBackFailed }
            }, migrationComplete: {
                try FlintRemovalGuardReconciler.migrationComplete(defaults: defaults)
            }, clearLegacy: {
                let legacy = ManagedSettingsStore(named: .init("flint"))
                legacy.application.denyAppRemoval = nil
                guard legacy.application.denyAppRemoval == nil else { throw FlintRemovalGuardPreference.Error.readBackFailed }
            }, markMigration: {
                try FlintRemovalGuardReconciler.markMigration(defaults: defaults)
            }, preference: defaults.map { .init(defaults: $0) },
            allFinitePreference: defaults.map { .init(defaults: $0, key: FlintRemovalGuardPreference.allActiveBlocksKey) })
    }
}

/// Complete positive inventory, built under session transition → rule lock → ledger. A
/// failed read in ANY domain is nil; an inactive template contributes no guard ownership.
enum FlintRemovalGuardInventory {
    static func load(environment env: FlintRuleReloadEnvironment, store: FlintSessionStateStoring?,
                     clock: FlintClock) -> [FlintRemovalGuardOwner]? {
        guard let defaults = env.defaults, let store, store.isProtectionStateReadable(),
              let ledger = env.ledger() else { return nil }
        return FlintSleepPair.access(defaults, recover: false, readOnlyScope: true, timeout: 0.1) { () -> [FlintRemovalGuardOwner]? in
            guard let input = FlintRuleDeletionGuard.Snapshot.load(env), let before = try? ledger.peek().get() else { return nil }
            let session = store.loadActiveSession(), present = store.hasActiveSessionRecord()
            let center = env.center
            var inventory: [String: DeviceActivitySchedule] = [:]
            for name in center.activities {
                guard let schedule = center.schedule(for: name) else { return nil }
                inventory[name.rawValue] = schedule
            }
            var failedWakes = Set<String>()
            var pendingRepair = Set<String>()
            func verify<R: FlintGatedRule>(_ rules: [R]) {
                for rule in rules where rule.protection?.allFiniteGuard != nil {
                    let expected = rule.registration(clock: clock)
                    let id = R.domain.rawValue + ":" + rule.id
                    guard let actual = inventory[rule.activityName] else { failedWakes.insert(id); continue }
                    let events = center.events(for: .init(rule.activityName))
                    let pastActivityOK: Bool
                    if #available(iOS 17.4, *) {
                        pastActivityOK = !events.contains(where: { !$0.value.includesPastActivity })
                    } else {
                        pastActivityOK = true
                    }
                    if FlintActivityDefinition.schedulesMatch(actual, expected.schedule),
                       expected.definition.matchesLiveEvents(events),
                       pastActivityOK {
                        continue
                    }
                    // If the rule's activity and threshold events are still intact and only
                    // wall/timezone wake alignment shifted pending owner-layer repair, keep
                    // any active guard instead of releasing it prematurely (P0-5).
                    let timeline = FlintRuleOccurrenceClock.date(for: rule, clock: clock)
                    let wallShifted = abs(clock.now().timeIntervalSince(timeline)) > FlintTimeIntegrity.discontinuityThreshold
                    let zoneShifted = rule.protection?.timeAnchor.map {
                        $0.deviceZoneID != clock.calendar().timeZone.identifier
                    } == true
                    // During a DST fall-back repeated-hour tail (`[firstEnd, active.end)`), the
                    // live repeating local schedule stays valid until owner-layer repair swaps in
                    // the finite UTC tail carrier; classify it as `.pendingRepair` (`.keep`) rather
                    // than `.release`, while unmatched or forged schedules still fail closed.
                    let dstFallBackTailPendingSwap = !expected.schedule.repeats
                        && actual.repeats
                        && rule.absoluteWindow == nil
                        && rule.isInDSTFallBackTail(clock: clock)
                        && rule.repeatingBaseSchedule.map { FlintActivityDefinition.schedulesMatch(actual, $0) } == true
                    if pastActivityOK, expected.definition.matchesLiveEvents(events),
                       (wallShifted || zoneShifted || dstFallBackTailPendingSwap) {
                        pendingRepair.insert(id)
                    } else {
                        failedWakes.insert(id)
                    }
                }
            }
            verify(input.schedules); verify(input.limits); verify(input.opens)
            if let session, session.allFiniteGuard != nil,
               !validSessionWake(session, schedule: inventory[session.monitorName], clock: clock) {
                if inventory[session.monitorName] != nil, sessionNeedsWallOrZoneRepair(session, clock: clock) {
                    pendingRepair.insert(session.id)
                } else {
                    failedWakes.insert(session.id)
                }
            }
            // No native queries, store readers, or recursive ledger work in the transaction.
            guard let state = try? ledger.transaction({ $0 }).get(), state == before,
                  var owners = project(session: session, recordPresent: present, state: state,
                    schedules: input.schedules, limits: input.limits, openLimits: input.opens,
                    activities: Set(inventory.keys), clock: clock),
                  let independent = independentOwners(state, schedules: inventory, clock: clock) else { return nil }
            for i in owners.indices {
                let id = owners[i].cause?.causeID ?? ""
                if pendingRepair.contains(id) {
                    owners[i].registration = .pendingRepair
                } else if failedWakes.contains(id) {
                    owners[i].finiteWakeVerified = false
                }
            }
            owners += independent
            return owners
        } ?? nil
    }

    private static func sessionNeedsWallOrZoneRepair(_ session: FlintActiveSession, clock: FlintClock) -> Bool {
        if !FlintSessionAutoClearPlan.isCurrent(for: session, in: clock.calendar()) { return true }
        switch FlintTimeIntegrity.verdict(for: session, clock: clock) {
        case .wallAhead, .wallBehind: return true
        case .consistent, .unverifiable: break
        }
        if let wallEnd = session.endsAt, let logicalEnd = session.stableLogicalEnd(clock: clock),
           abs(wallEnd.timeIntervalSince(logicalEnd)) > FlintTimeIntegrity.discontinuityThreshold {
            return true
        }
        return false
    }

    private static func validSessionWake(_ session: FlintActiveSession, schedule: DeviceActivitySchedule?, clock: FlintClock) -> Bool {
        guard let schedule, !schedule.repeats, let end = session.stableLogicalEnd(clock: clock),
              FlintSessionAutoClearPlan.isCurrent(for: session, in: clock.calendar()) else { return false }
        let start = session.lastRearmAt.map { FlintSessionAutoClearPlan.wholeSecond(atOrAfter: $0) } ?? session.startedAt
        guard start < end else { return false }
        let plan = FlintSessionAutoClearPlan.make(start: start, end: end, calendar: clock.calendar())
        let expected = DeviceActivitySchedule(intervalStart: plan.intervalStart, intervalEnd: plan.intervalEnd,
                                              repeats: false, warningTime: plan.warningTime)
        return FlintActivityDefinition.schedulesMatch(schedule, expected) && session.usesEndWarning == plan.usesEndWarning
    }

    enum InstagramTokenRead: Equatable {
        case valid
        case malformed
        case unavailable
    }

    /// Structural decode failures identify a damaged saved selection that cannot enforce
    /// a shield; unexpected non-DecodingError failures remain unavailable so inventory keeps.
    static func validateInstagramToken(
        _ data: Data,
        decode: (Data) throws -> ApplicationToken = {
            try JSONDecoder().decode(ApplicationToken.self, from: $0)
        }
    ) -> InstagramTokenRead {
        do {
            _ = try decode(data)
            return .valid
        } catch is DecodingError {
            return .malformed
        } catch {
            return .unavailable
        }
    }

    static func independentOwners(
        _ state: FlintLedgerState,
        schedules: [String: DeviceActivitySchedule],
        clock: FlintClock,
        decodeInstagramToken: (Data) throws -> ApplicationToken = {
            try JSONDecoder().decode(ApplicationToken.self, from: $0)
        }
    ) -> [FlintRemovalGuardOwner]? {
        let now = FlintLedgerInstant(clock: clock), calendar = clock.calendar()
        let gate = FlintPassRecoveryGate.evaluate(state, at: now)
        guard gate != .unavailable else { return nil }
        var owners: [FlintRemovalGuardOwner] = []
        func sameBootElapsed(from anchor: FlintLedgerInstant) -> TimeInterval? {
            if let elapsed = anchor.elapsed(until: now),
               let anchorBoot = anchor.bootID, !anchorBoot.isEmpty, anchorBoot == now.bootID {
                return elapsed
            }
            if FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(anchor: anchor, now: now) {
                return now.monotonic - anchor.monotonic
            }
            return nil
        }
        func append(
            _ id: String,
            allFiniteGuard: UUID?,
            removalGuard: Bool?,
            hardcoreGeneration: UUID?,
            anchor: FlintLedgerInstant,
            remaining: TimeInterval,
            registration: FlintRemovalGuardOwner.Registration
        ) {
            guard removalGuard == true || allFiniteGuard != nil else { return }
            let known = sameBootElapsed(from: anchor) != nil
            guard !known || remaining > 0 else { return }
            let end = deadline(max(0, remaining), clock: clock)
            owners.append(.init(
                cause: .init(causeID: id, occurrenceID: id, kind: .timeLimit,
                             tier: .hardcore, isActive: true, end: end.wall),
                registration: registration,
                removalGuard: removalGuard,
                logicalEnd: end,
                timeKnown: known,
                passRecovered: gate.isRecovering,
                allFiniteGuard: allFiniteGuard,
                hardcoreGeneration: hardcoreGeneration
            ))
        }
        func matches(_ spec: FlintUsageCooldownRegistration.MonitorSpec) -> Bool {
            guard let actual = schedules[spec.name], !actual.repeats else { return false }
            let expected = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: calendar)
            return !expected.repeats && FlintActivityDefinition.schedulesMatch(actual, expected)
        }
        if let cooldowns = state.usageCooldowns {
            guard cooldowns.hasValidStructure else { return nil }
            let specs = FlintUsageCooldownRegistration.cooldownSpecs(for: cooldowns)
            for rule in cooldowns.enabledRules where rule.cooling && (rule.allFiniteGuard != nil || rule.removalGuard == true) {
                let seconds = rule.remainingCooldown(at: now)
                let end = now.wall.addingTimeInterval(seconds)
                let roundedEnd = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: end)
                let wallAligned = rule.meterWindowStart.map { abs($0.timeIntervalSince(roundedEnd)) <= 1 } == true
                    && (rule.cooldownEnd.map { abs($0.timeIntervalSince(end)) <= 1 } ?? true)
                let zoneAligned = rule.cooldownOffset.map { $0 == calendar.timeZone.secondsFromGMT(for: end) } ?? true
                let exactSchedule = specs.first(where: { $0.name == rule.meterActivity }).map(matches) == true
                let registration: FlintRemovalGuardOwner.Registration
                if wallAligned && zoneAligned && !rule.wakeUnavailable && rule.usageRegistered && !rule.pending && exactSchedule {
                    registration = .observed
                } else if schedules[rule.meterActivity] != nil, !rule.wakeUnavailable, rule.usageRegistered,
                          (!wallAligned || !zoneAligned || rule.needsRepair || rule.pending) {
                    registration = .pendingRepair
                } else {
                    registration = .notObserved
                }
                append(rule.commitmentID, allFiniteGuard: rule.allFiniteGuard,
                       removalGuard: rule.removalGuard, hardcoreGeneration: rule.hardcoreGeneration,
                       anchor: rule.anchor, remaining: seconds, registration: registration)
            }
        }
        if let block = state.delayedBlock, !block.finished,
           (block.allFiniteGuard != nil || block.removalGuard == true) {
            guard block.hasValidStructure else { return nil }
            let remaining = block.totalSeconds - block.effectiveElapsed(at: now).elapsed
            let wallAligned = abs(block.blockEnd.timeIntervalSince(now.wall) - remaining) <= 1
            let zoneAligned = block.utcOffsetAtEnd == calendar.timeZone.secondsFromGMT(for: block.blockEnd)
            let exactSchedule = FlintUsageCooldownRegistration.delayedBlockSpec(for: block, at: now).map(matches) == true
            let registration: FlintRemovalGuardOwner.Registration
            if !block.needsRepair && wallAligned && zoneAligned && exactSchedule {
                registration = .observed
            } else if schedules[block.activityName] != nil,
                      (block.needsRepair || !wallAligned || !zoneAligned) {
                registration = .pendingRepair
            } else {
                registration = .notObserved
            }
            append(FlintDelayedBlock.commitmentID, allFiniteGuard: block.allFiniteGuard,
                   removalGuard: block.removalGuard, hardcoreGeneration: block.hardcoreGeneration,
                   anchor: block.anchor, remaining: remaining, registration: registration)
        }
        if let cycle = state.instagram, !cycle.installing, !cycle.retired, cycle.disabled != true {
            let needsNight = cycle.guardWindow != nil && cycle.guardAnchor != nil
                && (cycle.allFiniteGuard != nil || cycle.removalGuard == true)
            let needsCooldown = cycle.cooling
                && (cycle.cooldownGuard != nil || cycle.cooldownRemovalGuard == true)
            if needsNight || needsCooldown {
                let tokenRead = validateInstagramToken(cycle.token, decode: decodeInstagramToken)
                guard tokenRead != .unavailable else { return nil }
                let tokenValid = tokenRead == .valid
                if let window = cycle.guardWindow, let anchor = cycle.guardAnchor,
                   (cycle.allFiniteGuard != nil || cycle.removalGuard == true) {
                    let seconds = window.end.timeIntervalSince(anchor.wall) - (sameBootElapsed(from: anchor) ?? 0)
                    let expectedNight = DeviceActivitySchedule(
                        intervalStart: DateComponents(hour: 22, minute: 30),
                        intervalEnd: DateComponents(hour: 11, minute: 0),
                        repeats: true
                    )
                    let nightScheduleMatches = schedules[cycle.night].map {
                        FlintActivityDefinition.schedulesMatch($0, expectedNight)
                    } == true
                    let windowAligned = InstagramCycle.occurrence(now.wall, calendar: calendar) == window
                        && abs(window.end.timeIntervalSince(now.wall) - seconds) <= 1
                    let registration: FlintRemovalGuardOwner.Registration
                    if tokenValid && nightScheduleMatches && windowAligned {
                        registration = .observed
                    } else if tokenValid && nightScheduleMatches && !windowAligned {
                        registration = .pendingRepair
                    } else {
                        registration = .notObserved
                    }
                    append(cycle.night, allFiniteGuard: cycle.allFiniteGuard,
                           removalGuard: cycle.removalGuard, hardcoreGeneration: cycle.hardcoreGeneration,
                           anchor: anchor, remaining: seconds, registration: registration)
                }
                if cycle.cooling, (cycle.cooldownGuard != nil || cycle.cooldownRemovalGuard == true) {
                    let seconds = InstagramCycle.cooldown - cycle.elapsed(at: now)
                    let expectedEnd = now.wall.addingTimeInterval(seconds)
                    let roundedExpectedEnd = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: expectedEnd)
                    let registrationPlan = InstagramRegistration(cycle, calendar: calendar)
                    let wakes = [registrationPlan.backup, registrationPlan.successorWakes ? registrationPlan.meters.first : nil].compactMap { $0 }
                    let wakeAligned = cycle.wake.map { abs($0.timeIntervalSince(expectedEnd)) <= 1 } ?? true
                    let exactWake = tokenValid && !cycle.wakeUnavailable && wakeAligned && wakes.contains { monitor in
                        guard let actual = schedules[monitor.name], !actual.repeats, actual.warningTime == nil,
                              let interval = monitor.interval,
                              abs(interval.start.timeIntervalSince(roundedExpectedEnd)) <= 1 else { return false }
                        let expected = InstagramRegistration.deviceActivitySchedule(for: monitor, calendar: calendar)
                        return FlintActivityDefinition.schedulesMatch(actual, expected)
                    }
                    let hasPresentWake = wakes.contains { schedules[$0.name] != nil }
                        || (cycle.pending == true && cycle.verifiedDisplaced.contains { name in
                            (name.hasPrefix(InstagramCycle.prefix + "wake.")
                                || name.hasPrefix(InstagramCycle.prefix + "usage."))
                                && schedules[name].map { !$0.repeats } == true
                        })
                    let wakeShifted = cycle.needsRepair
                        || cycle.pending == true
                        || !wakeAligned
                        || wakes.contains { $0.interval.map { abs($0.start.timeIntervalSince(roundedExpectedEnd)) > 1 } == true }
                        || cycle.offset.map { $0 != calendar.timeZone.secondsFromGMT(for: expectedEnd) } == true
                    let registration: FlintRemovalGuardOwner.Registration
                    if exactWake {
                        registration = .observed
                    } else if tokenValid && !cycle.wakeUnavailable && hasPresentWake && wakeShifted {
                        registration = .pendingRepair
                    } else {
                        registration = .notObserved
                    }
                    append(cycle.backup, allFiniteGuard: cycle.cooldownGuard,
                           removalGuard: cycle.cooldownRemovalGuard, hardcoreGeneration: cycle.cooldownHardcoreGeneration,
                           anchor: cycle.anchor, remaining: seconds, registration: registration)
                }
            }
        }
        return owners
    }

    static func project(session: FlintActiveSession?, recordPresent: Bool, state: FlintLedgerState?,
                        schedules: [FlintScheduleRule]?, limits: [FlintLimitRule]?, openLimits: [FlintOpenLimitRule]?,
                        activities: Set<String>?, clock: FlintClock) -> [FlintRemovalGuardOwner]? {
        guard let state, let schedules, let limits, let openLimits, let activities,
              !(state.version >= 3 && state.sessionAuthority == nil),
              !FlintSessionAuthority.recordIsUnavailable(session, recordPresent: recordPresent,
                authority: state.sessionAuthority, authorityVersion: state.sessionAuthorityVersion, clock: clock),
              state.sessionAuthority.map({ !$0.provesIdle && $0.latest?.phase == .installing }) != true else { return nil }
        let pass = FlintPassRecoveryGate.evaluate(state, at: .init(clock: clock))
        guard pass != .unavailable else { return nil }
        var owners: [FlintRemovalGuardOwner] = []
        let now = FlintLedgerInstant(clock: clock)
        if let session = FlintSessionAuthority.observedProjection(session, authority: state.sessionAuthority, clock: clock) {
            guard session.remainingCheckpoint?.isValid != false else { return nil }
            let remaining = session.logicalRemaining(clock: clock)
            let end = remaining.map { deadline($0, clock: clock) }
            let anchorBoot = session.remainingCheckpoint?.bootID ?? session.bootSessionID
            let anchorMono = session.remainingCheckpoint?.monotonic ?? session.monotonicStart
            let anchorWall = session.remainingCheckpoint?.wall ?? session.startedAt
            let known = sameBootTimeKnown(anchorWall: anchorWall, anchorMonotonic: anchorMono,
                                          anchorBoot: anchorBoot, now: now)
            owners.append(.init(cause: .init(causeID: session.id, occurrenceID: session.id,
                kind: .session, tier: session.breakLevel, isActive: remaining.map { $0 > 0 } ?? true,
                end: end?.wall, legacyRights: session.contractVersion == nil),
                registration: activities.contains(session.monitorName) ? .observed : .notObserved,
                removalGuard: session.removalGuard, logicalEnd: end,
                timeKnown: known,
                passRecovered: pass.isRecovering, allFiniteGuard: session.endsAt == nil ? nil : session.allFiniteGuard,
                hardcoreGeneration: session.hardcoreGeneration))
        }
        guard append(schedules, to: &owners, activities: activities, recovering: pass.isRecovering, clock: clock),
              append(limits, to: &owners, activities: activities, recovering: pass.isRecovering, clock: clock),
              append(openLimits, to: &owners, activities: activities, recovering: pass.isRecovering, clock: clock) else { return nil }
        return owners
    }

    private static func append<Rule: FlintGatedRule>(_ rules: [Rule], to owners: inout [FlintRemovalGuardOwner],
        activities: Set<String>, recovering: Bool, clock: FlintClock) -> Bool {
        guard Set(rules.map(\.id)).count == rules.count else { return false }
        for rule in rules {
            guard rule.validationIssue == nil else { return false }
            // Never materialize a template in this read path, nor borrow its opt-in for a
            // different occurrence. Only the persisted accepted window contributes.
            guard let metadata = rule.protection, let window = metadata.occurrence else { continue }
            let timeline = FlintRuleOccurrenceClock.date(for: rule, clock: clock)
            let remainingHold = window.end > timeline
                ? FlintRuleOccurrenceClock.remainingPostRebootHold(for: rule, clock: clock)
                : 0
            let end = deadline(max(0, window.end.timeIntervalSince(timeline)) + remainingHold, clock: clock)
            let anchor = metadata.timeAnchor
            // A reboot fallback is bounded, but a positive remaining interval must first
            // be checkpointed by the owner layer. Re-reading an unpersisted wall fallback
            // must not re-arm or repeatedly extend it after further wall-clock changes.
            // Accept sub-1s iOS 27 `boottime:` NTP steps via FlintUsageClockMath (R2).
            let now = FlintLedgerInstant(clock: clock)
            let known = anchor?.isValid == true && sameBootTimeKnown(
                anchorWall: anchor?.wall,
                anchorMonotonic: anchor?.monotonic,
                anchorBoot: anchor?.bootID,
                now: now
            )
            owners.append(.init(cause: .init(causeID: Rule.domain.rawValue + ":" + rule.id,
                occurrenceID: metadata.incarnation + ":" + window.identity, revision: metadata.activityRevision,
                kind: rule.kind, tier: rule.breakLevel, isActive: rule.enabled && window.contains(timeline),
                end: end.wall, legacyRights: metadata.legacyRightsUntil != nil),
                registration: activities.contains(rule.activityName) ? .observed : .notObserved,
                removalGuard: metadata.removalGuard, logicalEnd: end, timeKnown: known,
                passRecovered: recovering, allFiniteGuard: metadata.allFiniteGuard,
                hardcoreGeneration: metadata.hardcoreGeneration,
                postRebootHoldRemaining: remainingHold))
        }
        return true
    }

    private static func sameBootTimeKnown(
        anchorWall: Date?,
        anchorMonotonic: TimeInterval?,
        anchorBoot: String?,
        now: FlintLedgerInstant
    ) -> Bool {
        guard let anchorBoot, !anchorBoot.isEmpty,
              let anchorMonotonic, anchorMonotonic.isFinite, anchorMonotonic >= 0,
              now.monotonic.isFinite, now.monotonic >= anchorMonotonic,
              let boot = now.bootID, !boot.isEmpty else {
            return false
        }
        if boot == anchorBoot { return true }
        guard let anchorWall, anchorWall.timeIntervalSince1970.isFinite else { return false }
        let anchor = FlintLedgerInstant(wall: anchorWall, monotonic: anchorMonotonic, bootID: anchorBoot)
        return FlintUsageClockMath.isSameBootFallbackWithinNTPJitter(anchor: anchor, now: now)
    }

    private static func deadline(_ remaining: TimeInterval, clock: FlintClock) -> FlintLedgerInstant {
        .init(wall: clock.now().addingTimeInterval(remaining), monotonic: clock.monotonic() + remaining,
              bootID: clock.bootSessionID())
    }
}
#endif
