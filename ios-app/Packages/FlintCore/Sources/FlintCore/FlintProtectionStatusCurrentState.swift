import Foundation
#if canImport(FamilyControls) && canImport(DeviceActivity)
import FamilyControls
import DeviceActivity
import ManagedSettings

extension FlintProtectionStatusBuilder.RuleInput {
    /// Projects only rule metadata; the FamilyActivitySelection never crosses this boundary.
    public static func schedule(_ rule: FlintScheduleRule,
                                kind: FlintProtectionStatusSnapshot.Kind = .recurringSchedule,
                                armed: Bool, observed: Bool, now: Date, calendar: Calendar,
                                clock: FlintClock? = nil) -> Self {
        guard rule.protection != nil else {
            // A one-shot is never a weekly window, even without versioned metadata: its mirror
            // weekday would otherwise publish a next occurrence every week.
            if let oneShot = rule.oneShot {
                let window = DateInterval(start: oneShot.start, end: oneShot.end)
                return .init(id: rule.id, kind: .oneShotSchedule, displayName: rule.name, tier: rule.breakLevel,
                    enabled: rule.enabled && now < oneShot.end, armed: armed, observed: observed,
                    currentWindow: oneShot.contains(now) ? window : nil,
                    nextWindow: oneShot.start > now ? window : nil)
            }
            return .schedule(id: rule.id, kind: kind, displayName: rule.name, tier: rule.breakLevel,
                schedule: rule.schedule, enabled: rule.enabled, armed: armed, observed: observed, now: now, calendar: calendar)
        }
        var resolved = clock ?? .system; resolved.now = { now }
        let timeline = FlintRuleOccurrenceClock.date(for: rule, clock: resolved)
        // A finished one-shot is history, not a cause: it is deliberately unregistered, so it must
        // not publish registration_unobserved/failed or degrade every other surface's status.
        let finishedOneShot = rule.oneShot.map { timeline >= $0.end && rule.occurrence(at: now, clock: resolved) == nil } ?? false
        func displayed(_ window: FlintRuleWindow) -> DateInterval {
            let display = FlintRuleOccurrenceClock.display(window, for: rule, clock: resolved)
            return .init(start: display.start, end: display.end)
        }
        let current = rule.occurrence(at: now, clock: resolved).map(displayed)
        let next: DateInterval?
        if let oneShot = rule.oneShot {
            next = oneShot.start > timeline ? displayed(oneShot) : nil
        } else {
            next = FlintScheduleWindow.resolve(rule.schedule, at: timeline, calendar: rule.ruleCalendar)?.next.map {
                displayed(.init(start: $0.start, end: $0.end))
            }
        }
        return .init(id: rule.id, kind: rule.oneShot == nil ? kind : .oneShotSchedule,
            displayName: rule.name, tier: rule.breakLevel, enabled: rule.enabled && !finishedOneShot,
            armed: armed, observed: observed, available: rule.validationIssue == nil,
            currentWindow: current, nextWindow: next)
    }
}

extension FlintProtectionStatus {
    public struct ObservationEnvironment {
        public var authorized: () -> Bool?
        public var registeredActivities: () -> Set<String>
        public var clock: FlintClock
        public var loadActiveSession: () -> FlintActiveSession?
        public var hasActiveSessionRecord: () -> Bool
        public var loadArmingHealth: () -> FlintArmingHealth
        public var loadLedgerState: () -> FlintLedgerState?
        var timeLimitNativeShielded: ((FlintLimitRule) -> Bool)?
        fileprivate var observeCoverage: ((CoverageInputs) -> Void)?
        fileprivate var deriveCoverageEnforcement = false

        public init(authorized: @escaping () -> Bool?, registeredActivities: @escaping () -> Set<String>,
                    clock: FlintClock,
                    loadActiveSession: @escaping () -> FlintActiveSession? = { FlintGroupStore()?.loadActiveSession() },
                    hasActiveSessionRecord: @escaping () -> Bool = { FlintGroupStore()?.hasActiveSessionRecord() ?? false },
                    loadArmingHealth: @escaping () -> FlintArmingHealth = { FlintGroupStore()?.loadArmingHealth() ?? .init() },
                    loadLedgerState: @escaping () -> FlintLedgerState? = { try? FlintProtectionLedger.appGroup()?.peek().get() }) {
            self.authorized = authorized
            self.registeredActivities = registeredActivities
            self.clock = clock
            self.loadActiveSession = loadActiveSession
            self.hasActiveSessionRecord = hasActiveSessionRecord
            self.loadArmingHealth = loadArmingHealth
            self.loadLedgerState = loadLedgerState
        }

        /// Maps FamilyControls authorization status into the projection's three-state input:
        /// `true` = positively authorized, `false` = known permission loss (`not_authorized`),
        /// `nil` = authorization could not be read (`state_unavailable`).
        ///
        /// In the host app, `.notDetermined` means access was not granted or was revoked back to
        /// undetermined and must report `false` (`not_authorized`). In an `.appex` extension
        /// (monitor, shield action, shield configuration), `AuthorizationCenter.shared.authorizationStatus`
        /// can read `.notDetermined` before XPC hydration even while protection is approved and
        /// actively enforcing; return `nil` there while keeping `.denied` as `false` (`not_authorized`).
        static func resolveAuthorization(_ status: AuthorizationStatus, isExtension: Bool) -> Bool? {
            if status.flintAllowsScreenTime { return true }
            switch status {
            case .denied:
                return false
            case .notDetermined:
                return isExtension ? nil : false
            default:
                return nil
            }
        }

        public static var system: Self {
            let isExtension = Bundle.main.bundleURL.pathExtension == "appex"
            var env = Self(authorized: {
                resolveAuthorization(AuthorizationCenter.shared.authorizationStatus, isExtension: isExtension)
            },
                 registeredActivities: { Set(DeviceActivityCenter().activities.map(\.rawValue)) }, clock: .system)
            env.timeLimitNativeShielded = { limit in
                let store = ManagedSettingsStore(named: .init(limit.storeName))
                return store.shield.applications != nil || store.shield.applicationCategories != nil
                    || store.shield.webDomains != nil || store.shield.webDomainCategories != nil
            }
            return env
        }
    }

    public struct RuleObservation: Equatable, Sendable {
        public let armed: Bool
        public let observed: Bool

        public init(armed: Bool, observed: Bool) {
            self.armed = armed
            self.observed = observed
        }
    }

    /// One-line commit hook, intentionally not installed in controllers/extensions here.
    /// Supply the committed ledger's pass value (or `try? ledger.peek().get().pass`),
    /// or an already projected pass status. This
    /// never calls ledger.read(): that API transacts/writes and would nest the commit's lock.
    /// Missing established state must not imply a free pass.
    @discardableResult
    public static func publishFromCurrentState(
        now: Date = Date(), defaults: UserDefaults? = .flintGroup,
        pass: FlintProtectionStatusSnapshot.Pass = .init(eligibility: .unavailable),
        ledgerPass: FlintLedgerState.Pass? = nil,
        ruleObservations: [String: RuleObservation] = [:],
        thresholdReached: [String: Bool] = [:], openEnforcing: [String: Bool] = [:],
        sessionArmed: Bool? = nil, sessionKind: FlintProtectionStatusSnapshot.Session.Kind = .session,
        sessionOrigin: FlintProtectionStatusSnapshot.Session.Origin? = nil,
        timeIntegrity: FlintTimeIntegrity.Verdict? = nil, quotaCalendar: Calendar = .current,
        writer: Writer = .host,
        environment: ObservationEnvironment = .system,
        effects: PublicationEffects = .system,
        recoveryApplying: Bool? = nil
    ) -> FlintProtectionStatusSnapshot {
        let inputs = currentInputs(now: now, defaults: defaults, pass: pass, ledgerPass: ledgerPass,
            ruleObservations: ruleObservations, thresholdReached: thresholdReached,
            openEnforcing: openEnforcing, sessionArmed: sessionArmed,
            sessionKind: sessionKind, sessionOrigin: sessionOrigin,
            timeIntegrity: timeIntegrity, quotaCalendar: quotaCalendar, environment: environment,
            recoveryApplying: recoveryApplying)
        let snapshot = FlintProtectionStatusBuilder.make(inputs).withWriter(writer.rawValue)
        publish(snapshot, to: defaults, writer: writer, effects: effects)
        return snapshot
    }

    /// Keep the app list and rule status on the same read. Re-reading desired rules
    /// after a concurrent edit could otherwise pair a timer with a different target.
    public static func currentCoverage(
        now: Date = Date(), defaults: UserDefaults? = .flintGroup,
        environment: ObservationEnvironment = .system,
        loadSelection: (String) -> FamilyActivitySelection?
    ) -> CoverageInputs {
        var observed: CoverageInputs?
        var source = environment
        source.observeCoverage = { observed = $0 }
        source.deriveCoverageEnforcement = true
        let inputs = currentInputs(now: now, defaults: defaults, environment: source)
        guard var result = observed else {
            var missing = CoverageInputs(protection: inputs)
            missing.unavailableSources = [.protection]
            return missing
        }
        if let session = inputs.activeSession?.session {
            result.sessionAllowListMode = session.isAllowList
            result.sessionSelection = loadSelection(session.id)
        }
        return result
    }

    /// Uses the shared typed rule loaders and public session decode/presence APIs rather than
    /// duplicating their storage keys. No controller, registration or shield is mutated.
    /// Observations/thresholds can be supplied by the committing adapter without depending on
    /// B3b's upcoming types. Unknown threshold flags remain non-enforcing.
    public static func currentInputs(
        now: Date = Date(), defaults: UserDefaults? = .flintGroup,
        pass: FlintProtectionStatusSnapshot.Pass = .init(eligibility: .unavailable),
        ledgerPass: FlintLedgerState.Pass? = nil,
        ruleObservations: [String: RuleObservation] = [:],
        thresholdReached: [String: Bool] = [:], openEnforcing: [String: Bool] = [:],
        sessionArmed: Bool? = nil, sessionKind: FlintProtectionStatusSnapshot.Session.Kind = .session,
        sessionOrigin: FlintProtectionStatusSnapshot.Session.Origin? = nil,
        timeIntegrity: FlintTimeIntegrity.Verdict? = nil, quotaCalendar: Calendar = .current,
        environment: ObservationEnvironment = .system,
        recoveryApplying: Bool? = nil
    ) -> FlintProtectionStatusBuilder.Inputs {
        guard defaults != nil else {
            return .init(now: now, quotaCalendar: quotaCalendar, authorized: nil, pass: pass,
                         timeIntegrity: nil, available: false, timeIntegrityApplies: false)
        }
        let state = environment.loadLedgerState()
        var clock = environment.clock
        clock.now = { now }
        let rawSession = environment.loadActiveSession()
        let active = FlintSessionAuthority.observedProjection(rawSession,
            authority: state?.sessionAuthority, clock: clock)
        let activities = environment.registeredActivities()
        let loadedSchedules = FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: defaults,
            at: now, migrating: false, nativeActivities: activities, ledgerState: { state })
        let loadedLimits = FlintDesiredRules.load(FlintLimitRule.self, key: .limits, from: defaults,
            at: now, migrating: false, nativeActivities: activities, ledgerState: { state })
        let loadedOpens = FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: defaults,
            at: now, migrating: false, nativeActivities: activities, ledgerState: { state })
        let authorityUnavailable = state.map { $0.version >= 3 && $0.sessionAuthority == nil } ?? true
        // An accepted but unapplied generation reads as unavailable here, as it does for every
        // session mutation. Pass scope deliberately still projects it (the pass must stay
        // reachable while a retained predecessor blocks the installation, §7).
        let installing = state?.sessionAuthority.map { !$0.provesIdle && $0.latest?.phase == .installing } ?? false
        let cooldownsValid = state?.usageCooldowns?.hasValidStructure != false
        let instant = FlintLedgerInstant(wall: now, monotonic: clock.monotonic(), bootID: clock.bootSessionID())
        let delayedValid = state?.delayedBlock?.hasKnownReleaseState(at: instant) != false
        var unavailable: [CoverageInputs.Source] = []
        if authorityUnavailable { unavailable.append(.protection) }
        if installing || FlintSessionAuthority.recordIsUnavailable(rawSession,
            recordPresent: environment.hasActiveSessionRecord(), authority: state?.sessionAuthority,
            authorityVersion: state?.sessionAuthorityVersion, clock: clock) { unavailable.append(.session) }
        if !cooldownsValid { unavailable.append(.cooldowns) }
        if !delayedValid { unavailable.append(.delayedBlock) }
        if loadedSchedules == nil { unavailable.append(.schedules) }
        if loadedLimits == nil { unavailable.append(.timeLimits) }
        if loadedOpens == nil { unavailable.append(.openLimits) }
        let schedules = loadedSchedules ?? []
        let limits = loadedLimits ?? []
        let opens = loadedOpens ?? []
        let health = environment.loadArmingHealth()
        func observation(id: String, activity: String, domain: String) -> RuleObservation {
            if let supplied = ruleObservations[id] { return supplied }
            // Aggregate health proves this rule armed only when the entire domain succeeded.
            let report = health.domains[domain]
            let armed = report.map {
                $0.updatedAt <= now && $0.enabled > 0 && $0.armed == $0.enabled && $0.failures.isEmpty
            } ?? false
            return RuleObservation(armed: armed, observed: activities.contains(activity))
        }
        var rules = schedules.map { rule -> FlintProtectionStatusBuilder.RuleInput in
            let status = observation(id: rule.id, activity: rule.monitorName, domain: "schedules")
            return .schedule(rule, kind: rule.id.hasPrefix("sleep.") ? .sleep : .recurringSchedule,
                armed: status.armed, observed: status.observed,
                now: now, calendar: quotaCalendar, clock: environment.clock)
        }
        var effectiveThresholdReached = thresholdReached
        var effectiveOpenEnforcing = openEnforcing
        if environment.deriveCoverageEnforcement {
            let reached = FlintLimitThresholds.reachedToday(
                limits: limits, now: now, in: defaults, clock: clock
            )
            for (id, value) in reached where effectiveThresholdReached[id] == nil {
                effectiveThresholdReached[id] = value
            }
            for rule in limits where rule.enabled && effectiveThresholdReached[rule.id] == nil {
                if rule.thresholdMinutes == 0 {
                    effectiveThresholdReached[rule.id] = true
                    continue
                }
                if let window = rule.occurrence(at: now, clock: clock),
                   let record = state?.passLimitThresholds?[rule.id],
                   let candidate = try? FlintEmergencyPassScope.thresholdRecord(
                       rule, window: .init(start: window.start, end: window.end)
                   ),
                   record.provesExhaustion(of: candidate, at: FlintRuleOccurrenceClock.date(for: rule, clock: clock)) {
                    effectiveThresholdReached[rule.id] = true
                    continue
                }
                if let nativeCheck = environment.timeLimitNativeShielded,
                   FlintLimitThresholds.observationStatus(for: rule, at: now, in: defaults, clock: clock) == .notReached {
                    if nativeCheck(rule) && FlintLimitThresholds.canInferCurrentDayShield(
                        for: rule, at: now, in: defaults, clock: clock
                    ) {
                        effectiveThresholdReached[rule.id] = true
                    } else if !nativeCheck(rule) {
                        effectiveThresholdReached[rule.id] = false
                    }
                }
            }
            let openCreditsValid = state?.openCredits.isValid == true
            let liveGrants = openCreditsValid ? (state?.openCredits.grants ?? [:]) : [:]
            for rule in opens where rule.enabled && effectiveOpenEnforcing[rule.id] == nil {
                guard rule.occurrence(at: now, clock: clock) != nil else { continue }
                let targetKeys = Set(rule.selection.applicationTokens.map { FlintOpenLimit.key(for: $0) })
                    .union(rule.selection.webDomainTokens.map { FlintOpenLimit.key(for: $0) })
                guard !targetKeys.isEmpty else {
                    effectiveOpenEnforcing[rule.id] = false
                    continue
                }
                if openCreditsValid {
                    let allReleased = targetKeys.allSatisfy { key in
                        guard let grant = liveGrants[key] else { return false }
                        return grant.coveredCauses.contains(rule.id)
                            && grant.remaining(at: instant) > 0
                            && activities.contains(grant.activityName)
                    }
                    effectiveOpenEnforcing[rule.id] = !allReleased
                } else {
                    effectiveOpenEnforcing[rule.id] = true
                }
            }
        }
        rules += limits.map { rule in
            let status = observation(id: rule.id, activity: rule.activityName, domain: "limits")
            let current = rule.occurrence(at: now, clock: environment.clock).map {
                FlintRuleOccurrenceClock.display($0, for: rule, clock: environment.clock)
            }
            return .init(id: rule.id, kind: .timeLimit, displayName: rule.name, tier: rule.breakLevel,
                enabled: rule.enabled, armed: status.armed, observed: status.observed,
                currentWindow: current.map { .init(start: $0.start, end: $0.end) },
                active: current != nil, thresholdReached: effectiveThresholdReached[rule.id])
        }
        rules += opens.map { rule in
            let status = observation(id: rule.id, activity: rule.activityName, domain: "openLimits")
            let current = rule.occurrence(at: now, clock: environment.clock).map {
                FlintRuleOccurrenceClock.display($0, for: rule, clock: environment.clock)
            }
            return .init(id: rule.id, kind: .openLimit, displayName: rule.name, tier: rule.breakLevel,
                enabled: rule.enabled, armed: status.armed, observed: status.observed,
                currentWindow: current.map { .init(start: $0.start, end: $0.end) },
                active: current != nil, enforcing: effectiveOpenEnforcing[rule.id] == true,
                opensAllowed: rule.opensAllowed)
        }
        let preset = (state?.instagram?.token).flatMap { try? JSONDecoder().decode(ApplicationToken.self, from: $0) }
        if let cycle = state?.instagram, !cycle.installing, !cycle.retired, cycle.disabled != true,
           let window = InstagramCycle.occurrence(now, calendar: clock.calendar()) {
            let tokenValid = preset != nil
            let end = cycle.shieldEnd(instant, calendar: clock.calendar())
            let required = InstagramRegistration(cycle, calendar: clock.calendar(), now: now).required
            rules.append(.init(id: InstagramCycle.ruleID, kind: .timeLimit, displayName: "Instagram preset",
                tier: .hardcore,
                armed: !cycle.needsRepair && cycle.pending != true && !cycle.wakeUnavailable,
                observed: required.isSubset(of: activities),
                available: tokenValid,
                currentWindow: .init(start: window.start, end: end ?? window.end),
                active: true,
                thresholdReached: tokenValid ? (end != nil) : nil,
                nextBoundary: end))
        }
        if cooldownsValid, let cooldowns = state?.usageCooldowns {
            for rule in cooldowns.enabledRules {
                let cooling = rule.isActiveCooldown(at: instant)
                let end = rule.projectedCooldownEnd(at: instant)
                let fallbackEnd = rule.meterWindowEnd ?? now.addingTimeInterval(FlintUsageCooldownRule.postCooldownWindowSpan)
                let start = min(rule.anchor.wall, now)
                let finish = end ?? fallbackEnd
                let validWindow = finish > start && finish > now
                rules.append(.init(id: rule.commitmentID, kind: .timeLimit, displayName: rule.name,
                    tier: .hardcore, enabled: true, armed: !rule.needsRepair && !rule.pending && !rule.wakeUnavailable,
                    observed: activities.contains(rule.meterActivity),
                    available: validWindow,
                    currentWindow: validWindow ? .init(start: start, end: finish) : nil,
                    active: true, thresholdReached: cooling, nextBoundary: end))
            }
        }
        if delayedValid, let block = state?.delayedBlock, !block.finished {
            let phase = block.phase(at: instant)
            switch phase {
            case let .grace(until, blockEnd):
                rules.append(.init(id: FlintDelayedBlock.commitmentID, kind: .oneShotSchedule, displayName: block.scopeName,
                    tier: .hardcore, enabled: true, armed: !block.needsRepair,
                    observed: activities.contains(block.activityName),
                    currentWindow: nil, nextWindow: .init(start: until, end: blockEnd),
                    enforcing: false, nextBoundary: until))
            case let .blocking(until):
                let confirmed = block.enteredBlocking && !block.needsRepair && activities.contains(block.activityName)
                rules.append(.init(id: FlintDelayedBlock.commitmentID, kind: .oneShotSchedule, displayName: block.scopeName,
                    tier: .hardcore, enabled: true, armed: confirmed,
                    observed: activities.contains(block.activityName),
                    currentWindow: .init(start: min(block.blockStart, now), end: max(until, now.addingTimeInterval(1))),
                    nextWindow: nil, enforcing: confirmed, nextBoundary: until))
            case .finished:
                break
            }
        }
        // Legacy sessions predate origin tracking; absent origins retain the app UI default.
        // The end shown and published is the logical one: a same-boot wall jump moves it (§9).
        // A frozen chain plan identifies a Pomodoro parent regardless of the caller's default.
        let effectiveKind: FlintProtectionStatusSnapshot.Session.Kind =
            active?.pomodoro != nil ? .pomodoro : sessionKind
        let session = active.map { active -> FlintProtectionStatusBuilder.SessionInput in
            let position = active.pomodoroPhase(clock: clock)
            let elapsed = active.pomodoroElapsed(clock: clock)
            let phase = position?.phase
            let phaseEndsAt = phase.flatMap { phase in
                elapsed.map { now.addingTimeInterval(phase.end - $0) }
            }
            return FlintProtectionStatusBuilder.SessionInput(active,
                armed: sessionArmed ?? activities.contains(active.monitorName),
                enforcing: !active.isInPomodoroRest(clock: clock),
                kind: effectiveKind,
                origin: sessionOrigin ?? active.origin.flatMap(FlintProtectionStatusSnapshot.Session.Origin.init(rawValue:)) ?? .appUI,
                logicalEnd: active.stableLogicalEnd(clock: clock),
                phase: phase == nil ? nil : (phase?.isRest == true ? .rest : .focus),
                round: phase?.round, rounds: active.pomodoro?.rounds, phaseEndsAt: phaseEndsAt)
        }
        let liveActive = active.flatMap { $0.isLogicallyExpired(clock: clock) ? nil : $0 }
        // A recent observed wall-clock anomaly remains relevant without a manual session.
        // Old diagnostic history and repaired zone/registration events are not clock verdicts.
        let anomaly = FlintSessionHealth.load(from: defaults).lastTimeAnomaly.flatMap { anomaly -> FlintTimeIntegrity.Verdict? in
            // A future observation can itself reveal a backwards wall-clock change.
            if anomaly.detectedAt > now { return .unverifiable }
            guard now.timeIntervalSince(anomaly.detectedAt) <= 300 else { return nil }
            switch anomaly.kind {
            case .wallAhead: return .wallAhead(seconds: anomaly.seconds)
            case .wallBehind: return .wallBehind(seconds: anomaly.seconds)
            default: return nil
            }
        }
        let verdict = timeIntegrity ?? liveActive.map {
            FlintTimeIntegrity.verdict(for: $0, clock: clock)
        } ?? anomaly
        let timeIntegrityApplies = timeIntegrity != nil || liveActive != nil || anomaly != nil
        let hasActiveCommitment = (session.map { ($0.logicalEnd.map { now < $0 } ?? true) && $0.session.startedAt <= now }
            ?? false) || rules.contains { $0.isActive(at: now) }
        // Every caller, including App detail and the shield, observes pending work from the
        // same read-only authority. A caller cannot turn a durable pending flag off.
        let recovering = state?.pass.status(at: instant, hasActiveCommitment: true).isRecovering ?? false
        let pending = state?.hasValidPassRecovery == true
            && state?.emergencyRecovery?.needsApplication(isRecovering: recovering) == true
        let applying = recoveryApplying == true || pending
        let projectedPass = state.map {
            FlintProtectionStatusSnapshot.Pass($0, at: instant, hasActiveCommitment: hasActiveCommitment)
        } ?? ledgerPass.map {
            FlintProtectionStatusSnapshot.Pass($0,
                at: instant, hasActiveCommitment: hasActiveCommitment)
        } ?? pass
        let breakProjection = FlintProtectionStatusSnapshot.OrdinaryBreak.project(from: state?.ordinaryGrants, at: instant)
        if breakProjection.isInvalid { unavailable.append(.protection) }
        var result = FlintProtectionStatusBuilder.Inputs(now: now, quotaCalendar: quotaCalendar, activeSession: session,
            recordUnreadable: !unavailable.isEmpty, rules: rules,
            authorized: environment.authorized(),
            pass: projectedPass, timeIntegrity: verdict, available: defaults != nil,
            timeIntegrityApplies: timeIntegrityApplies, recoveryApplying: applying,
            ordinaryBreak: breakProjection.ordinaryBreak,
            ordinaryBreakRestoring: breakProjection.isRestoring)
        if let token = preset {
            result.instagramTarget = targetKey(for: token)
        }
        if cooldownsValid, let cooldowns = state?.usageCooldowns {
            for rule in cooldowns.enabledRules {
                result.usageCooldownSelections[rule.commitmentID] = rule.selectionData
            }
        }
        if delayedValid, let block = state?.delayedBlock, !block.finished {
            result.delayedBlockSelection = block.selectionData
        }
        if let observe = environment.observeCoverage {
            var coverage = CoverageInputs(protection: result, schedules: schedules, timeLimits: limits, openLimits: opens)
            coverage.unavailableSources = unavailable
            if let remaining = state?.ordinaryGrants?.records.map({ $0.remaining(at: instant) }).filter({ $0 > 0 }).min() {
                coverage.ordinaryBreakEnd = now.addingTimeInterval(remaining)
            }
            if let preset {
                var selection = FamilyActivitySelection()
                selection.applicationTokens = [preset]
                coverage.presetSelection = selection
            }
            observe(coverage)
        }
        return result
    }
}
#endif
