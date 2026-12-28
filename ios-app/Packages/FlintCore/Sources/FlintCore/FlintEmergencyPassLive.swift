import Foundation
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import FamilyControls
import ManagedSettings
import DeviceActivity

extension FlintEmergencyPassController {
    public convenience init() { self.init(environment: .live) }

    public static func displayStatus() async -> Result<FlintEmergencyPassStatus, FlintEmergencyPassError> {
        await Task.detached(priority: .utility) { FlintEmergencyPassController().status() }.value
    }

    /// Extension entry never redeems. Keep the session monitor's longer contention budget;
    /// unreadable accepted work preserves finite resources for a later callback/foreground.
    public static func prepareForMonitorCallback(activity: String) -> Bool {
        let controller = FlintEmergencyPassController(environment: .live(monitorTimeout: 6))
        if isRecoveryActivity(activity) {
            controller.handleRecoveryBoundary(activity: activity)
            return false
        }
        if case .success = controller.prepareOrdinaryPolicy() { return true }
        return false
    }

    /// Called only at ordinary live mutation boundaries, before their domain/ledger locks.
    /// Pass effects already own that transition and must not recursively replay themselves.
    static func prepareForPolicyMutation() -> Bool {
        if isInPolicyTransition { return true }
        guard FlintSleepPair.legacyReady(.flintGroup) else { return false }
        if case .success = FlintEmergencyPassController().prepareOrdinaryPolicy() { return true }
        return false
    }

    @discardableResult
    public func noteTimeLimitThreshold(activity: String, event: String) -> Bool {
        FlintEmergencyPassRuleEffects.noteThreshold(activity: activity, event: event,
            at: .init(clock: .system), defaults: .flintGroup, ledger: FlintProtectionLedger.appGroup())
    }
}

extension FlintEmergencyPassEnvironment {
    static var live: Self { live(monitorTimeout: nil) }

    static func live(monitorTimeout: TimeInterval?) -> Self {
        let session = FlintSessionController()
        return .init(ledger: { FlintProtectionLedger.appGroup() }, clock: .system,
            scope: { state, now in
                try FlintEmergencyPassScope.load(state: state, at: now, defaults: .flintGroup, calendar: .autoupdatingCurrent)
            }, registerCarrier: { name, start, end in
                let center = DeviceActivityCenter()
                if let schedule = center.schedule(for: .init(name)), let interval = schedule.nextInterval,
                   center.activities.contains(.init(name)) {
                    let warning = schedule.warningTime
                    let lead = (warning?.hour ?? 0) * 3600 + (warning?.minute ?? 0) * 60 + (warning?.second ?? 0)
                    let logicalEnd = interval.end.addingTimeInterval(-TimeInterval(lead))
                    // A padded warning rounds to whole minutes; up to 60 seconds late is
                    // expected. Re-register only for a changed logical deadline/clock.
                    if (0...60).contains(logicalEnd.timeIntervalSince(end)) { return }
                }
                // DeviceActivity resolves whole seconds. Rounding down would make a normal
                // carrier fire before the monotonic recovery deadline with no later callback.
                let roundedEnd = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: end)
                let plan = FlintSessionAutoClearPlan.make(start: start, end: roundedEnd,
                    calendar: .autoupdatingCurrent, strategy: .endWarning)
                try FlintScheduling.startMonitoring(name, during: DeviceActivitySchedule(
                    intervalStart: plan.intervalStart, intervalEnd: plan.intervalEnd,
                    repeats: false, warningTime: plan.warningTime))
                guard center.activities.contains(.init(name)), center.schedule(for: .init(name)) != nil else {
                    throw FlintEmergencyPassError.carrierUnavailable
                }
            }, stopCarrier: { FlintScheduling.stopMonitoring([$0]) },
            terminate: { sessions, at in
                for ended in sessions {
                    guard session.endCommittedEmergencyPass(ended, at: at) else { throw FlintEmergencyPassError.applying }
                }
            }, release: { committedScope in
                var names = Set(committedScope.stores)
                // A rule can start inside recovery; include the fresh validated store inventory.
                // If that read fails the original positively identified stores still release.
                if let ledger = FlintProtectionLedger.appGroup(), case let .success(state) = ledger.peek(),
                   let fresh = try? FlintEmergencyPassScope.load(state: state, at: .init(clock: .system),
                        defaults: .flintGroup, calendar: .autoupdatingCurrent) {
                    names.formUnion(fresh.stores)
                }
                for name in names {
                    guard FlintPassRecoveryGate.read().isRecovering else { throw FlintEmergencyPassError.applying }
                    if name == "flint" { FlintShieldStore().clear() }
                    else { ManagedSettingsStore(named: .init(name)).clearAllSettings() }
                }
                let guardReport = FlintRemovalGuardReconciler.reconcile()
                guard guardReport.decision == .release, guardReport.applied, guardReport.migrated, guardReport.offFinalized else {
                    throw FlintEmergencyPassError.applying
                }
                if case let .suspended(until) = FlintPassRecoveryGate.read(), let group = FlintGroupStore() {
                    var health = group.loadArmingHealth()
                    for domain in ["session", "schedules", "limits", "openLimits", "webRestrictions", "usageCooldowns", "delayedBlock"] {
                        var report = health.domains[domain] ?? .init(enabled: 0, attempted: 0, armed: 0, failures: [])
                        report.armed = 0; report.suspendedUntil = until; report.updatedAt = Date()
                        health.domains[domain] = report
                    }
                    group.saveArmingHealth(health)
                }
            }, resume: { state, now in
                try FlintEmergencyPassRuleEffects.resumeProtection(
                    state: state,
                    current: { try? FlintProtectionLedger.appGroup()?.peek().get() },
                    rules: { try FlintEmergencyPassRuleEffects.resume(state: state, at: now) },
                    cooldowns: { FlintUsageCooldownController().reconcile() },
                    delayedBlock: { FlintDelayedBlockController().reconcile() },
                    preset: {
                        if #available(iOS 17.4, *) { return FlintInstagram.reconcileAndVerify() }
                        return false
                    },
                    finalize: {
                        let report = FlintRemovalGuardReconciler.reconcile()
                        return report.offFinalized && report.decision != .keep
                            && ((report.applied && report.migrated)
                                || (report.decision == .deny
                                    && !AuthorizationCenter.shared.authorizationStatus.flintAllowsScreenTime))
                    }
                )
            }, disable: { try FlintEmergencyPassRuleEffects.disable($0) },
            emit: { recovery in
                FlintSessionLifecycle.didUsePass(operationID: recovery.operationID,
                    sessions: recovery.scope.sessions, recoveryEnd: recovery.recoveryEnd,
                    at: recovery.acceptedAt.wall, origin: "app_ui", reason: "emergency_pass")
            }, publish: {
                FlintProtectionStatus.publishAfterCommit()
            }, transition: { work in
                let before = try? FlintProtectionLedger.appGroup()?.peek().get()
                let result = session.withTransition(timeout: monitorTimeout) {
                    FlintRuleStoreLock.withLock(environment: .live) {
                        work(); return true
                    } ?? false
                } ?? false
                // Restore the independent preset outside the pass/rule transactions,
                // including a replay after the recovery carrier fired with Flint closed.
                if let after = try? FlintProtectionLedger.appGroup()?.peek().get() {
                    defer { if before?.emergencyRecovery != after.emergencyRecovery { FlintRemovalGuardReconciler.reconcile() } }
                    // Resuming timers is part of the acknowledged work above. Only suspension
                    // and disable transitions need this follow-up outside the locks.
                    guard FlintPassRecoveryGate.evaluate(after, at: .init(clock: .system)).isRecovering else { return result }
                    if #available(iOS 17.4, *), before?.instagram != nil,
                       before?.emergencyRecovery != after.emergencyRecovery || before?.instagram != after.instagram {
                        FlintInstagram.reconcile()
                    }
                    if before?.usageCooldowns != nil || after.usageCooldowns != nil,
                       before?.emergencyRecovery != after.emergencyRecovery || before?.usageCooldowns != after.usageCooldowns {
                        FlintUsageCooldownController().reconcile()
                    }
                    if before?.delayedBlock != nil || after.delayedBlock != nil,
                       before?.emergencyRecovery != after.emergencyRecovery || before?.delayedBlock != after.delayedBlock {
                        FlintDelayedBlockController().reconcile()
                    }
                }
                return result
            }, prepareAcceptedSession: {
                session.prepareAcceptedInstallationForScope()
            }, prepareScope: {
                guard let ledger = FlintProtectionLedger.appGroup(), case .success = ledger.read() else {
                    throw FlintEmergencyPassError.unavailable
                }
                let arbiter = FlintRuleArbiter(environment: .live)
                guard arbiter.applyQueued(FlintScheduleRule.self), arbiter.applyQueued(FlintLimitRule.self),
                      arbiter.applyQueued(FlintOpenLimitRule.self) else { throw FlintEmergencyPassError.scopeUnavailable }
            }, readScope: { state, now in
                try FlintEmergencyPassScope.load(state: state, at: now, defaults: .flintGroup,
                    calendar: .autoupdatingCurrent, migrating: false)
            })
    }
}

extension FlintEmergencyPassRuleEffects {
    /// Run independent repairs even when a sibling fails. The caller keeps resumePending
    /// and the recovery carrier until all owned timers have been verified. This also runs
    /// on explicit bootless retry, which intentionally leaves the durable outbox unchanged.
    static func resumeProtection(
        state: FlintLedgerState,
        current: (() -> FlintLedgerState?)? = nil,
        rules: () throws -> Void,
        cooldowns: () -> FlintArmingHealth.DomainReport,
        delayedBlock: () -> FlintArmingHealth.DomainReport,
        preset: () -> Bool = { false },
        finalize: () -> Bool
    ) throws {
        func verified(_ report: FlintArmingHealth.DomainReport) -> Bool {
            report.failures.isEmpty && report.recordUnreadable != true
                && report.notAuthorized != true && report.rearmFailed != true
                && report.suspendedUntil == nil && report.armed == report.enabled
                && report.enabled >= 0 && (report.observed ?? 0) >= report.enabled
        }
        let rulesResult = Result { try rules() }
        guard let fresh = current.map({ $0() }) ?? state,
              fresh.emergencyRecovery?.operationID == state.emergencyRecovery?.operationID else {
            throw FlintEmergencyPassError.applying
        }
        // Keep diagnostics for pre-existing structural damage, without blocking every
        // healthy rule forever. Busy storage in a well-formed domain always needs retry.
        let cooldownsReady = fresh.usageCooldowns.map { saved in
            let report = cooldowns()
            if verified(report) { return true }
            // A quarantined timer is never evidence for its healthy siblings. Require
            // fresh observations for each of their meters, including after rotation.
            guard saved.ownsRetainedResources, !saved.hasValidStructure,
                  report.recordUnreadable == true, let observed = report.observedActivities,
                  let committed = current.map({ $0() }) ?? fresh,
                  committed.emergencyRecovery?.operationID == fresh.emergencyRecovery?.operationID,
                  let timers = committed.usageCooldowns, timers.ownsRetainedResources,
                  report.enabled == timers.enabledRules.count else { return false }
            let healthy = timers.enabledRules.filter(\.hasValidTiming)
            var checked = report
            checked.enabled = healthy.count
            checked.recordUnreadable = nil
            return verified(checked) && Set(healthy.map(\.meterActivity)).isSubset(of: Set(observed))
        } ?? true
        let blockReady = fresh.delayedBlock.map { saved in
            let report = delayedBlock()
            return verified(report) || (!saved.hasValidStructure && saved.ownsRetainedActivities && report.recordUnreadable == true)
        } ?? true
        let presetReady = fresh.instagram == nil || preset()
        let guardReady = finalize()
        try rulesResult.get()
        guard cooldownsReady, blockReady, presetReady, guardReady else { throw FlintEmergencyPassError.applying }
    }

    static func disable(_ authorization: FlintPassDisableAuthorization, defaults: UserDefaults? = .flintGroup) throws {
        try applyCommittedDisable(authorization, ledger: FlintProtectionLedger.appGroup(), defaults: defaults)
        for rule in authorization.rules where rule.kind != .instagram {
            ManagedSettingsStore(named: .init(rule.storeName)).clearAllSettings()
            FlintScheduling.stopMonitoring([rule.activityName])
        }
    }

    /// An ordinary caller has no capability to supply. A saved capability also stops working
    /// after acknowledgement, outbox replacement or any change to the exact pending list.
    static func applyCommittedDisable(_ authorization: FlintPassDisableAuthorization?, ledger: FlintProtectionLedger?,
                                      defaults: UserDefaults?) throws {
        guard let authorization, !authorization.rules.isEmpty, let ledger,
              case let .success(state) = ledger.peek(), state.hasValidPassRecovery,
              state.pass.usage == .used, state.pass.lastOperationID == authorization.operationID,
              let recovery = state.emergencyRecovery, recovery.operationID == authorization.operationID,
              recovery.acceptedAt == authorization.acceptedAt, recovery.scope.revision == authorization.scopeRevision,
              recovery.disabledRules == authorization.rules else { throw FlintEmergencyPassError.unavailable }
        let templates = authorization.rules.filter {
            $0.kind != .instagram && $0.kind != .usageCooldown && $0.kind != .delayedBlock
        }
        if !templates.isEmpty {
            guard let defaults, try FlintSleepPair.access(defaults, recover: true, {
                try persistDisabledRules(templates, defaults: defaults)
                return true
            }) == true else { throw FlintEmergencyPassError.scopeUnavailable }
        }
    }

    /// Called only after durable capability validation. A replay doesn't increment an already
    /// disabled rule again; queued edits cannot re-enable it.
    private static func persistDisabledRules(_ exact: [FlintPassCommitment], defaults: UserDefaults?) throws {
        guard let oldSchedules = FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: defaults),
              let oldLimits = FlintDesiredRules.load(FlintLimitRule.self, key: .limits, from: defaults),
              let oldOpens = FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: defaults) else {
            throw FlintEmergencyPassError.scopeUnavailable
        }
        let schedules = try disabling(oldSchedules, exact: exact)
        let limits = try disabling(oldLimits, exact: exact)
        let opens = try disabling(oldOpens, exact: exact)
        let ids = Set(exact.map(\.id))
        var sleep = try sleepConfiguration(from: defaults)
        var changedSleep = false
        if ids.contains("schedule:sleep.night"), sleep?.sleepAssist != nil, sleep?.sleepAssist != .off {
            sleep?.sleepAssist = .off; changedSleep = true
        }
        if ids.contains("schedule:sleep.morning"), sleep?.morningAssist != nil, sleep?.morningAssist != .off {
            sleep?.morningAssist = .off; changedSleep = true
        }
        var sleepData: Data?
        if changedSleep {
            guard var sleep, (sleep.revision ?? 0) < Int.max / 2 - 1 else {
                throw FlintEmergencyPassError.applying
            }
            sleep.contractVersion = 12; sleep.revision = (sleep.revision ?? 0) + 1
            // The committed pass outbox is the authority for this mutation. Calling the
            // ordinary Sleep editor here would re-enter rule authorization/outbox draining.
            sleepData = try JSONEncoder().encode(sleep)
        }
        // The pass outbox can replay independent limits. Commit the Sleep pair last.
        guard FlintDesiredRules.save(limits, key: .limits, to: defaults),
              FlintDesiredRules.save(opens, key: .openLimits, to: defaults),
              FlintDesiredRules.load(FlintLimitRule.self, key: .limits, from: defaults) == limits,
              FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: defaults) == opens,
              FlintDesiredRules.save(schedules, key: .schedules, to: defaults, sleepData: sleepData) else {
            throw FlintEmergencyPassError.applying
        }
    }

    /// Preserve future/unknown config bytes instead of decoding defaults and overwriting them.
    static func sleepConfiguration(from defaults: UserDefaults?) throws -> FlintSleepConfig? {
        guard let defaults, let result = try FlintSleepPair.access(defaults, {
            try readSleep(defaults)
        }) else { throw FlintEmergencyPassError.scopeUnavailable }
        return result
    }

    private static func readSleep(_ defaults: UserDefaults) throws -> FlintSleepConfig? {
        guard let raw = FlintSleepPair.object("flint.sleepConfig", in: defaults) else {
            guard FlintSleepPair.object("flint.sleepConfig.initialized", in: defaults) == nil else {
                throw FlintEmergencyPassError.scopeUnavailable
            }
            return nil
        }
        let keys: Set<String> = ["enabled", "schedule", "sleepAssist", "morningAssist", "allowGroupID",
            "morningAssistMinutes", "nightBreakLevel", "morningBreakLevel", "revision", "contractVersion"]
        guard let data = raw as? Data,
              let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(fields.keys).isSubset(of: keys),
              let config = try? JSONDecoder().decode(FlintSleepConfig.self, from: data),
              (config.contractVersion == nil && config.revision == nil)
                || (config.contractVersion == 12 && (config.revision ?? 0) > 0) else {
            throw FlintEmergencyPassError.scopeUnavailable
        }
        return config
    }

    private static func disabling<Rule: FlintGatedRule>(_ rules: [Rule], exact: [FlintPassCommitment]) throws -> [Rule] {
        let prefix: String
        switch Rule.domain { case .schedules: prefix = "schedule:"; case .limits: prefix = "timeLimit:"; case .openLimits: prefix = "openLimit:" }
        return try rules.map { original in
            guard let reviewed = exact.first(where: { $0.id == prefix + original.id }) else { return original }
            if !original.enabled && original.protection?.queuedChange == nil && original.protection?.pendingEditDelay == nil {
                return original
            }
            // Ordinary mutations drain this outbox first. A mismatched enabled replacement
            // is never disabled by an old confirmation if storage changed outside that path.
            guard !original.enabled || reviewed.activityName == original.activityName,
                  var metadata = original.protection, metadata.revision < Int.max / 2 - 1 else {
                throw FlintEmergencyPassError.applying
            }
            var disabled = original
            disabled.enabled = false
            metadata.revision += 1; metadata.activityRevision = metadata.revision
            metadata.queuedChange = nil; metadata.pendingEditDelay = nil; metadata.occurrence = nil
            metadata.legacyRightsUntil = nil; metadata.usesLegacyActivityName = false
            disabled.protection = metadata
            return disabled
        }
    }
}
#endif
