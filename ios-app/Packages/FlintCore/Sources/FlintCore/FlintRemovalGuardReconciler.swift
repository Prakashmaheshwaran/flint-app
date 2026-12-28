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
            func hasNoPendingOff(_ store: FlintRemovalGuardPreference.Store?) -> Bool {
                guard let store else { return false }
                switch store.load() {
                case .absent: return true
                case .unavailable: return false
                case let .value(value, _): return value.deferredOffUntil == nil
                }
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
            guard report.decision != .keep else {
                report.offFinalized = passOffFinalized
                    || (hasNoPendingOff(env.preference) && hasNoPendingOff(env.allFinitePreference))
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
            }, recoveryGate: { clock in
                .read(at: .init(clock: clock))
            }, pendingPassRelease: {
                guard let ledger = FlintProtectionLedger.appGroup(), case let .success(state) = ledger.peek(),
                      state.hasValidPassRecovery else { return nil }
                return state.emergencyRecovery?.releasePending == true
            }, storageReady: {
                FlintSleepPair.ready(.flintGroup)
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
        return FlintSleepPair.access(defaults) { () -> [FlintRemovalGuardOwner]? in
            guard let input = FlintRuleDeletionGuard.Snapshot.load(env), let before = try? ledger.peek().get() else { return nil }
            let session = store.loadActiveSession(), present = store.hasActiveSessionRecord()
            let center = env.center
            var inventory: [String: DeviceActivitySchedule] = [:]
            for name in center.activities {
                guard let schedule = center.schedule(for: name) else { return nil }
                inventory[name.rawValue] = schedule
            }
            var failedWakes = Set<String>()
            func verify<R: FlintGatedRule>(_ rules: [R]) {
                for rule in rules where rule.protection?.allFiniteGuard != nil {
                    let expected = rule.registration(clock: clock)
                    let id = R.domain.rawValue + ":" + rule.id
                    guard let actual = inventory[rule.activityName] else { failedWakes.insert(id); continue }
                    let events = center.events(for: .init(rule.activityName))
                    guard actual.intervalStart == expected.schedule.intervalStart,
                          actual.intervalEnd == expected.schedule.intervalEnd,
                          actual.warningTime == expected.schedule.warningTime,
                          FlintActivityDefinition(schedule: actual, events: events) == expected.definition else {
                        failedWakes.insert(id); continue
                    }
                    if #available(iOS 17.4, *), events.contains(where: { !$0.value.includesPastActivity }) {
                        failedWakes.insert(id)
                    }
                }
            }
            verify(input.schedules); verify(input.limits); verify(input.opens)
            if let session, session.allFiniteGuard != nil,
               !validSessionWake(session, schedule: inventory[session.monitorName], clock: clock) {
                failedWakes.insert(session.id)
            }
            // No native queries, store readers, or recursive ledger work in the transaction.
            guard let state = try? ledger.transaction({ $0 }).get(), state == before,
                  var owners = project(session: session, recordPresent: present, state: state,
                    schedules: input.schedules, limits: input.limits, openLimits: input.opens,
                    activities: Set(inventory.keys), clock: clock),
                  let independent = independentOwners(state, schedules: inventory, clock: clock) else { return nil }
            for i in owners.indices where failedWakes.contains(owners[i].cause?.causeID ?? "") {
                owners[i].finiteWakeVerified = false
            }
            owners += independent
            return owners
        } ?? nil
    }

    private static func validSessionWake(_ session: FlintActiveSession, schedule: DeviceActivitySchedule?, clock: FlintClock) -> Bool {
        guard let schedule, !schedule.repeats, let end = session.stableLogicalEnd(clock: clock),
              FlintSessionAutoClearPlan.isCurrent(for: session, in: clock.calendar()) else { return false }
        let start = session.lastRearmAt.map { FlintSessionAutoClearPlan.wholeSecond(atOrAfter: $0) } ?? session.startedAt
        guard start < end else { return false }
        let plan = FlintSessionAutoClearPlan.make(start: start, end: end, calendar: clock.calendar())
        return schedule.intervalStart == plan.intervalStart && schedule.intervalEnd == plan.intervalEnd
            && schedule.warningTime == plan.warningTime && session.usesEndWarning == plan.usesEndWarning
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
        func append(_ id: String, capture: UUID?, anchor: FlintLedgerInstant, remaining: TimeInterval, observed: Bool) {
            guard let capture else { return }
            let known = anchor.bootID != nil && anchor.bootID == now.bootID && anchor.elapsed(until: now) != nil
            guard !known || remaining > 0 else { return }
            let end = deadline(max(0, remaining), clock: clock)
            owners.append(.init(cause: .init(causeID: id, occurrenceID: id, kind: .timeLimit,
                tier: .easy, isActive: true, end: end.wall), registration: observed ? .observed : .notObserved,
                removalGuard: nil, logicalEnd: end, timeKnown: known, passRecovered: gate.isRecovering, allFiniteGuard: capture))
        }
        func matches(_ spec: FlintUsageCooldownRegistration.MonitorSpec) -> Bool {
            guard let actual = schedules[spec.name], !actual.repeats else { return false }
            let expected = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: calendar)
            return actual.intervalStart == expected.intervalStart && actual.intervalEnd == expected.intervalEnd
                && actual.warningTime == expected.warningTime && !expected.repeats
        }
        if let cooldowns = state.usageCooldowns {
            guard cooldowns.hasValidStructure else { return nil }
            let specs = FlintUsageCooldownRegistration.cooldownSpecs(for: cooldowns)
            for rule in cooldowns.enabledRules where rule.cooling && rule.allFiniteGuard != nil {
                let seconds = rule.remainingCooldown(at: now)
                let end = now.wall.addingTimeInterval(seconds)
                let valid = rule.meterWindowStart.map { abs($0.timeIntervalSince(end)) <= 1 } == true
                    && !rule.wakeUnavailable && rule.usageRegistered && !rule.pending
                    && specs.first(where: { $0.name == rule.meterActivity }).map(matches) == true
                append(rule.commitmentID, capture: rule.allFiniteGuard, anchor: rule.anchor, remaining: seconds, observed: valid)
            }
        }
        if let block = state.delayedBlock, !block.finished, block.allFiniteGuard != nil {
            guard block.hasValidStructure else { return nil }
            let remaining = block.totalSeconds - block.effectiveElapsed(at: now).elapsed
            let valid = !block.needsRepair && abs(block.blockEnd.timeIntervalSince(now.wall) - remaining) <= 1
                && FlintUsageCooldownRegistration.delayedBlockSpec(for: block, at: now).map(matches) == true
            append(FlintDelayedBlock.commitmentID, capture: block.allFiniteGuard, anchor: block.anchor,
                   remaining: remaining, observed: valid)
        }
        if let cycle = state.instagram, !cycle.installing, !cycle.retired, cycle.disabled != true {
            let needsNight = cycle.guardWindow != nil && cycle.guardAnchor != nil && cycle.allFiniteGuard != nil
            let needsCooldown = cycle.cooling && cycle.cooldownGuard != nil
            if needsNight || needsCooldown {
                let tokenRead = validateInstagramToken(cycle.token, decode: decodeInstagramToken)
                guard tokenRead != .unavailable else { return nil }
                let tokenValid = tokenRead == .valid
                if let window = cycle.guardWindow, let anchor = cycle.guardAnchor, cycle.allFiniteGuard != nil {
                    let seconds = window.end.timeIntervalSince(anchor.wall) - (anchor.elapsed(until: now) ?? 0)
                    let night = schedules[cycle.night]
                    let valid = tokenValid && night?.repeats == true
                        && night?.intervalStart == DateComponents(hour: 22, minute: 30)
                        && night?.intervalEnd == DateComponents(hour: 11, minute: 0) && night?.warningTime == nil
                        && InstagramCycle.occurrence(now.wall, calendar: calendar) == window
                        && abs(window.end.timeIntervalSince(now.wall) - seconds) <= 1
                    append(cycle.night, capture: cycle.allFiniteGuard, anchor: anchor, remaining: seconds, observed: valid)
                }
                if cycle.cooling, cycle.cooldownGuard != nil {
                    let seconds = InstagramCycle.cooldown - cycle.elapsed(at: now)
                    let registration = InstagramRegistration(cycle, calendar: calendar)
                    let wakes = [registration.backup, registration.successorWakes ? registration.meters.first : nil]
                    let valid = tokenValid && !cycle.wakeUnavailable && wakes.compactMap { $0 }.contains { monitor in
                        guard let actual = schedules[monitor.name], !actual.repeats, actual.warningTime == nil,
                              let interval = monitor.interval, abs(interval.start.timeIntervalSince(now.wall) - seconds) <= 1 else { return false }
                        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
                        return actual.intervalStart == calendar.dateComponents(fields, from: interval.start)
                            && actual.intervalEnd == calendar.dateComponents(fields, from: interval.end)
                    }
                    append(cycle.backup, capture: cycle.cooldownGuard, anchor: cycle.anchor, remaining: seconds, observed: valid)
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
        if let session = FlintSessionAuthority.observedProjection(session, authority: state.sessionAuthority, clock: clock) {
            guard session.remainingCheckpoint?.isValid != false else { return nil }
            let remaining = session.logicalRemaining(clock: clock)
            let end = remaining.map { deadline($0, clock: clock) }
            let boot = clock.bootSessionID()
            let anchorBoot = session.remainingCheckpoint?.bootID ?? session.bootSessionID
            let anchorMono = session.remainingCheckpoint?.monotonic ?? session.monotonicStart
            let known = boot != nil && boot == anchorBoot && anchorMono.map { clock.monotonic() >= $0 } == true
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
            let end = deadline(max(0, window.end.timeIntervalSince(timeline)), clock: clock)
            let anchor = metadata.timeAnchor
            // A reboot fallback is bounded, but a positive remaining interval must first
            // be checkpointed by the owner layer. Re-reading an unpersisted wall fallback
            // must not re-arm or repeatedly extend it after further wall-clock changes.
            let known = anchor?.isValid == true && anchor?.bootID != nil
                && anchor?.bootID == clock.bootSessionID()
                && anchor.map { clock.monotonic() >= $0.monotonic } == true
            owners.append(.init(cause: .init(causeID: Rule.domain.rawValue + ":" + rule.id,
                occurrenceID: metadata.incarnation + ":" + window.identity, revision: metadata.activityRevision,
                kind: rule.kind, tier: rule.breakLevel, isActive: rule.enabled && window.contains(timeline),
                end: end.wall, legacyRights: metadata.legacyRightsUntil != nil),
                registration: activities.contains(rule.activityName) ? .observed : .notObserved,
                removalGuard: metadata.removalGuard, logicalEnd: end, timeKnown: known,
                passRecovered: recovering, allFiniteGuard: metadata.allFiniteGuard,
                hardcoreGeneration: metadata.hardcoreGeneration))
        }
        return true
    }

    private static func deadline(_ remaining: TimeInterval, clock: FlintClock) -> FlintLedgerInstant {
        .init(wall: clock.now().addingTimeInterval(remaining), monotonic: clock.monotonic() + remaining,
              bootID: clock.bootSessionID())
    }
}
#endif
