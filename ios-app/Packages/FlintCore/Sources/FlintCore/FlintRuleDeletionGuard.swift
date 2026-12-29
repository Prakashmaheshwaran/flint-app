import Foundation

public struct FlintDeletionBlocker: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let phase: String
    public let endsAt: Date?
    public let isOpenEnded: Bool

    public init(id: String, name: String, phase: String, endsAt: Date?, isOpenEnded: Bool = false) {
        self.id = id; self.name = name; self.phase = phase
        self.endsAt = endsAt; self.isOpenEnded = isOpenEnded || endsAt == nil
    }
}

public enum FlintDeletionGuardState: Equatable, Sendable {
    case allowed
    case blocked(blockers: [FlintDeletionBlocker], nextOpportunity: Date?, hasOpenEnded: Bool)
    case unavailable

    public var isAllowed: Bool { self == .allowed }
    public var isBlocked: Bool { if case .blocked = self { return true }; return false }
    public var isUnavailable: Bool { self == .unavailable }
}

#if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
import DeviceActivity
import FamilyControls

public enum FlintRuleDeletionGuard {
    public static func evaluate(at now: Date? = nil) -> FlintDeletionGuardState {
        var env = FlintRuleReloadEnvironment.live
        if let now { env.clock.now = { now } }
        env.withTransitionBoundary = { work in
            FlintSessionController().withTransition { work(); return true } ?? false
        }
        return FlintRuleStoreLock.withLock(environment: env) { locked(env) } ?? .unavailable
    }

    // Load the three strict domains and the session projection BEFORE entering the ledger.
    // The transaction consumes only these values and its own authoritative ledger state.
    struct Snapshot {
        var session: FlintActiveSession?
        var present = false
        var schedules: [FlintScheduleRule] = []
        var limits: [FlintLimitRule] = []
        var opens: [FlintOpenLimitRule] = []

        static func load(_ env: FlintRuleReloadEnvironment) -> Self? {
            guard let defaults = env.defaults, defaults.ruleReadReady else { return nil }
            let activities = Set(env.center.activities.map(\.rawValue))
            let evidence = try? env.ledger()?.peek().get()
            func read<R: FlintGatedRule>(_ type: R.Type) -> [R]? {
                FlintDesiredRules.load(type, key: R.domain, from: defaults, at: env.clock.now(), migrating: false,
                    recoveryDirectory: env.recoveryDirectory, nativeActivities: activities, ledgerState: { evidence })
            }
            guard let schedules = read(FlintScheduleRule.self), let limits = read(FlintLimitRule.self),
                  let opens = read(FlintOpenLimitRule.self) else { return nil }
            let store = FlintGroupStore(projectionDefaults: defaults)
            return .init(session: store.loadActiveSession(), present: store.hasActiveSessionRecord(),
                         schedules: schedules, limits: limits, opens: opens)
        }

        func project(_ state: FlintLedgerState, at now: FlintLedgerInstant, calendar: Calendar) -> FlintDeletionGuardState {
            var clock = now.clock
            clock.calendar = { calendar }
            guard let boot = now.bootID, FlintClock.isValidBootID(boot), now.monotonic.isFinite, now.monotonic >= 0,
                  now.wall.timeIntervalSince1970.isFinite,
                  FlintPassRecoveryGate.evaluate(state, at: now) == .enforcing,
                  !(state.version >= 3 && state.sessionAuthority == nil),
                  !FlintSessionAuthority.recordIsUnavailable(session, recordPresent: present,
                    authority: state.sessionAuthority, authorityVersion: state.sessionAuthorityVersion, clock: clock),
                  state.sessionAuthority.map({ !$0.provesIdle && $0.latest?.phase == .installing }) != true else { return .unavailable }
            var blockers: [FlintDeletionBlocker] = []
            func usageTimeKnown(_ anchor: FlintLedgerInstant) -> Bool {
                guard anchor.wall.timeIntervalSince1970.isFinite,
                      anchor.monotonic.isFinite, anchor.monotonic >= 0,
                      anchor.monotonic <= now.monotonic else { return false }
                return FlintClock.isSameBootCandidate(anchor.bootID, boot)
            }
            if let s = FlintSessionAuthority.observedProjection(session, authority: state.sessionAuthority, clock: clock) {
                guard !s.id.isEmpty, s.remainingCheckpoint?.isValid != false, s.remainingCheckpoint?.timeUncertain != true,
                      s.contractVersion == nil || s.contractVersion == FlintActiveSession.currentContractVersion,
                      s.endsAt.map({ $0 > s.startedAt }) ?? (s.plannedDuration == nil) else { return .unavailable }
                if s.endsAt != nil {
                    let anchorBoot = s.remainingCheckpoint?.bootID ?? s.bootSessionID
                    let anchorWall = s.remainingCheckpoint?.wall ?? s.startedAt
                    guard anchorWall.timeIntervalSince1970.isFinite,
                          FlintClock.isSameBootCandidate(anchorBoot, boot),
                          let start = s.remainingCheckpoint?.monotonic ?? s.monotonicStart,
                          start.isFinite, start >= 0, start <= now.monotonic else { return .unavailable }
                }
                // An observed, unretired session whose logical deadline already passed still has
                // an unverified shield release and cannot authorize deletion.
                guard s.isEnforcing(at: now.wall, clock: clock) else { return .unavailable }
                blockers.append(.init(id: "session:" + s.id, name: s.name,
                    phase: s.isInPomodoroRest(clock: clock) ? "Planned rest" : "Focus session",
                    endsAt: s.stableLogicalEnd(clock: clock)))
            }
            func append<R: FlintGatedRule>(_ rules: [R], phase: String) -> Bool {
                guard Set(rules.map(\.id)).count == rules.count else { return false }
                for rule in rules where rule.enabled {
                    guard rule.validationIssue == nil, let meta = rule.protection, meta.isValid,
                          let anchor = meta.timeAnchor, anchor.isValid,
                          anchor.wall.timeIntervalSince1970.isFinite,
                          FlintClock.isSameBootCandidate(anchor.bootID, boot),
                          anchor.monotonic <= now.monotonic else { return false }
                    let timeline = FlintRuleOccurrenceClock.date(for: rule, clock: clock)
                    if let queue = meta.queuedChange, queue.window.end <= timeline { return false }
                    guard let window = rule.occurrence(at: now.wall, clock: clock) else { continue }
                    guard window.isValid, window.contains(timeline) else { return false }
                    let remaining = window.end.timeIntervalSince(timeline)
                        + FlintRuleOccurrenceClock.remainingPostRebootHold(for: rule, clock: clock)
                    blockers.append(.init(id: FlintRuleArbiter.causeID(rule, window: window), name: rule.name,
                        phase: rule.kind == .sleep ? "Sleep" : phase,
                        endsAt: now.wall.addingTimeInterval(remaining)))
                }
                return true
            }
            guard append(schedules, phase: "Active schedule"), append(limits, phase: "Daily time limit"),
                  append(opens, phase: "Daily open limit") else { return .unavailable }
            guard Self.appendUsageCooldowns(state.usageCooldowns, at: now, usageTimeKnown: usageTimeKnown,
                                            into: &blockers) else { return .unavailable }
            guard state.delayedBlock?.hasKnownReleaseState(at: now) != false else { return .unavailable }
            if let block = state.delayedBlock, !block.finished {
                guard usageTimeKnown(block.anchor) else { return .unavailable }
                let phase = block.phase(at: now)
                if phase.isActive {
                    blockers.append(.init(id: FlintDelayedBlock.commitmentID, name: block.scopeName,
                        phase: phase.isBlocking ? "Blocking" : "Grace period",
                        endsAt: now.wall.addingTimeInterval(block.totalSeconds - block.effectiveElapsed(at: now).elapsed)))
                }
            }
            if let cycle = state.instagram {
                if cycle.installing || cycle.retired { return .unavailable }
                if cycle.disabled == true {
                    guard cycle.pending == false, !cycle.needsRepair else { return .unavailable }
                } else {
                    guard let period = InstagramCycle.occurrence(now.wall, calendar: calendar),
                          !cycle.cooling || (usageTimeKnown(cycle.anchor) && cycle.carried.isFinite && cycle.carried >= 0) else {
                        return .unavailable
                    }
                    let elapsed = cycle.cooling
                        ? FlintUsageClockMath.elapsed(from: cycle.anchor, carried: cycle.carried, to: now).elapsed
                        : 0
                    let remaining = InstagramCycle.cooldown - elapsed
                    let cooling = cycle.cooling && remaining > 0
                    let restEnd = cooling ? now.wall.addingTimeInterval(remaining) : nil
                    let touchesNight = calendar.date(bySettingHour: 22, minute: 30, second: 0, of: period.start)
                        .map { (restEnd ?? now.wall) >= $0 } ?? false
                    let night = InstagramCycle.isNight(now.wall, calendar: calendar)
                    let shieldEnd = [night || touchesNight ? period.end : nil, restEnd].compactMap { $0 }.max()
                    blockers.append(.init(id: InstagramCycle.ruleID, name: "Instagram",
                        phase: night ? "Night block" : (cooling ? "Cooldown" : "Daily limit"),
                        endsAt: max(period.end, shieldEnd ?? period.end)))
                }
            }
            if blockers.isEmpty { return .allowed }
            let open = blockers.contains(where: \.isOpenEnded)
            return .blocked(blockers: blockers, nextOpportunity: open ? nil : blockers.compactMap(\.endsAt).max(),
                            hasOpenEnded: open)
        }

        private static func appendUsageCooldowns(
            _ cooldowns: FlintUsageCooldownState?,
            at now: FlintLedgerInstant,
            usageTimeKnown: (FlintLedgerInstant) -> Bool,
            into blockers: inout [FlintDeletionBlocker]
        ) -> Bool {
            guard let cooldowns else { return true }
            guard cooldowns.hasValidStructure, cooldowns.retiredStores.isEmpty else { return false }
            for rule in cooldowns.rules {
                guard FlintUsageCooldownRule.isValidID(rule.id) else { return false }
                if rule.enabled && !rule.retired && rule.cooling {
                    guard usageTimeKnown(rule.anchor), rule.carried.isFinite, rule.carried >= 0,
                          (1...1440).contains(rule.cooldownMinutes),
                          let end = rule.projectedCooldownEnd(at: now) else { return false }
                    blockers.append(.init(id: rule.commitmentID, name: rule.name, phase: "Cooldown", endsAt: end))
                } else if rule.cooling || rule.needsRepair || rule.pending || rule.wakeUnavailable {
                    return false
                }
            }
            return true
        }
    }

    // Concrete storage operations only: no user-supplied closures, native effects or
    // policy readers. Hold the ledger through publication so an independent threshold
    // or delayed start must linearize entirely before or after a destructive write.
    enum Publication {
        case schedules([FlintScheduleRule], Data?)
        case limits([FlintLimitRule])
        case opens([FlintOpenLimitRule])
        case groups([FlintAppGroup])
        case web(FlintWebRestrictions, Data?)

        func save(in defaults: UserDefaults) -> Bool {
            switch self {
            case let .schedules(rules, config):
                return FlintDesiredRules.save(rules, key: .schedules, to: defaults, sleepData: config)
            case let .limits(rules): return FlintDesiredRules.save(rules, key: .limits, to: defaults)
            case let .opens(rules): return FlintDesiredRules.save(rules, key: .openLimits, to: defaults)
            case let .groups(groups): return FlintGroupStore(projectionDefaults: defaults).saveVerified(groups)
            case let .web(config, data): return FlintWebRestrictions.writeStorage(to: defaults, config: config, children: data)
            }
        }
    }

    static func locked(_ env: FlintRuleReloadEnvironment, publishing write: Publication? = nil) -> FlintDeletionGuardState {
        guard let defaults = env.defaults, let ledger = env.ledger() else { return .unavailable }
        return FlintSleepPair.access(defaults) { () -> FlintDeletionGuardState in
            guard let snapshot = Snapshot.load(env) else { return .unavailable }
            return (try? ledger.transaction { state -> FlintDeletionGuardState in
                let calendar = env.clock.calendar()
                let instant = FlintLedgerInstant(clock: env.clock)
                let result = snapshot.project(state, at: instant, calendar: calendar)
                if let write, result.isAllowed, !write.save(in: defaults) { return .unavailable }
                return result
            }.get()) ?? .unavailable
        } ?? .unavailable
    }
}
#endif
