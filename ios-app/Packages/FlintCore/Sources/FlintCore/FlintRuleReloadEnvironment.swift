import Foundation
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import FamilyControls
import ManagedSettings
import DeviceActivity

/// Reconciliation distinguishes a decoded empty array from unavailable persisted intent.
/// Lives outside FlintGroupStore so its legacy convenience readers stay source compatible.
enum FlintDesiredRules {
    typealias Key = FlintRuleStoreKey
    private struct Marker: Codable { let schema: Int }

    /// Called inside the pair snapshot, before bootstrap, ownership, or migration
    /// writes. A receipt or an earlier empty commit cannot prove Sleep was unused.
    static func sleepIntentIsReadable(in defaults: UserDefaults, proposed: [FlintScheduleRule]? = nil) -> Bool {
        let config: FlintSleepConfig
        do {
            guard let saved = try FlintEmergencyPassRuleEffects.sleepConfiguration(from: defaults) else {
                // Standalone legacy rules can predate the Sleep editor.
                if defaults.ruleObject("flint.sleepConfig.original.adr012") == nil { return true }
                FlintStorageDiagnostics.note("Sleep configuration missing")
                return false
            }
            config = saved
        } catch {
            FlintStorageDiagnostics.note("Sleep configuration validation failed")
            return false
        }
        let rules: [FlintScheduleRule]
        if let proposed {
            rules = proposed
        } else {
            guard let raw = FlintSleepPair.object(Key.schedules.rawValue, in: defaults) else {
                if !config.enabled { return true }
                FlintStorageDiagnostics.note("Sleep enabled with missing schedules")
                return false
            }
            guard let data = raw as? Data,
                  let saved = try? JSONDecoder().decode([FlintScheduleRule].self, from: data) else {
                FlintStorageDiagnostics.note("Saved rule validation failed")
                return false
            }
            rules = saved
        }
        return matchesSleep(config, rules: rules)
    }

    static func matchesSleep(_ config: FlintSleepConfig, rules: [FlintScheduleRule]) -> Bool {
        // Rules can change tiers independently. A queued Sleep edit also saves
        // the new intent while the previous occurrence remains protected.
        func matches(_ id: String, required: Bool) -> Bool {
            let windows = rules.filter { $0.id == id }
            guard let rule = windows.first else { return !required }
            guard windows.count == 1 else { return false }
            if rule.enabled == required { return true }
            // Sleep queues removal as a delete. An unrelated edit cannot
            // explain a disabled config with an active window.
            guard !required, let change = rule.protection?.queuedChange else { return false }
            return change.action == .delete && change.snapshot == nil
        }
        guard matches(FlintSleepRulesController.nightID, required: config.enabled && config.sleepAssist != .off),
              matches(FlintSleepRulesController.morningID, required: config.enabled && config.morningAssist == .fullAssist) else {
            FlintStorageDiagnostics.note("Sleep protection does not match saved schedules")
            return false
        }
        return true
    }

    static func load<Rule: FlintGatedRule>(_ type: Rule.Type, key: Key, from defaults: UserDefaults?,
                                         at now: Date = Date(), migrating: Bool = true,
                                         recoveryDirectory: URL? = FlintRuleRecovery.directory,
                                         nativeActivities: Set<String>? = nil,
                                         ledgerState: (() -> FlintLedgerState?)? = nil) -> [Rule]? {
        guard let defaults else { FlintStorageDiagnostics.note("Saved rule preferences unavailable"); return nil }
        if key != .schedules {
            guard defaults.ruleReadReady else { return nil }
            return loadLocked(type, key: key, from: defaults, at: now, migrating: migrating,
                recoveryDirectory: recoveryDirectory, nativeActivities: nativeActivities, ledgerState: ledgerState)
        }
        return FlintSleepPair.access(defaults, recover: migrating) {
            loadLocked(type, key: key, from: defaults, at: now, migrating: migrating,
                       recoveryDirectory: recoveryDirectory, nativeActivities: nativeActivities, ledgerState: ledgerState)
        } ?? nil
    }

    private static func loadLocked<Rule: FlintGatedRule>(_ type: Rule.Type, key: Key, from defaults: UserDefaults,
        at now: Date, migrating: Bool, recoveryDirectory: URL?, nativeActivities: Set<String>?,
        ledgerState: (() -> FlintLedgerState?)?) -> [Rule]? {
        let initialization = FlintRuleInitialization.receipt(in: defaults)
        guard initialization != .invalid, initialization != .preparing else {
            FlintStorageDiagnostics.note("Rule receipt invalid or incomplete"); return nil
        }
        guard FlintRuleRecovery.available(key.original, defaults: defaults, directory: recoveryDirectory),
              FlintRuleRecovery.available(key.rawValue + ".quarantine.adr012", defaults: defaults,
                directory: recoveryDirectory) else { FlintStorageDiagnostics.note("Rule recovery data unreadable"); return nil }
        func stored(_ name: String) -> Any? {
            key == .schedules ? FlintSleepPair.object(name, in: defaults) : defaults.ruleObject(name)
        }
        let marker = stored(key.marker)
        guard initialization != .complete || marker != nil else {
            FlintStorageDiagnostics.note("Rule marker missing"); return nil
        }
        if let marker {
            guard let data = marker as? Data,
                  let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  Set(fields.keys) == ["schema"],
                  let decoded = try? JSONDecoder().decode(Marker.self, from: data), decoded.schema == 1 else {
                FlintStorageDiagnostics.note("Rule marker invalid"); return nil
            }
        }
        guard let object = stored(key.rawValue) else {
            guard key != .schedules || sleepIntentIsReadable(in: defaults) else { return nil }
            // The live host commits even a never-used domain. A display
            // fallback or extension cannot infer [] after bootstrap failed.
            guard !defaults.usesRuleIndex else {
                FlintStorageDiagnostics.note("Saved rule domain not initialized"); return nil
            }
            // A deleted key on an established domain must never mean "remove all activities".
            guard marker == nil, defaults.ruleObject(key.original) == nil,
                  defaults.ruleObject(key.rawValue + ".quarantine.adr012") == nil,
                  !FlintRuleInitialization.hasDomainEvidence(key, in: defaults,
                    activities: nativeActivities ?? Set(DeviceActivityCenter().activities.map(\.rawValue)),
                    ledger: (ledgerState ?? { FlintProtectionLedger.appGroup().flatMap { try? $0.peek().get() } })(),
                    directory: recoveryDirectory) else { FlintStorageDiagnostics.note("Established rule data missing"); return nil }
            // A read-only peek may describe an actually empty installation. Serialized host
            // startup/mutation writes the positive receipt and all three domains together.
            return []
        }
        guard let data = object as? Data,
              let objects = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              objects.allSatisfy({ Set($0.keys).isSubset(of: Rule.storedKeys) }),
              var rules = try? JSONDecoder().decode([Rule].self, from: data),
              Set(rules.map(\.id)).count == rules.count,
              // The marker is written only after every record has current metadata. Losing
              // that metadata later is corruption, never another import of legacy rights.
              rules.allSatisfy({ $0.validationIssue == nil && (marker == nil || $0.protection != nil) }) else {
            FlintStorageDiagnostics.note("Saved rule validation failed")
            if migrating, defaults.ruleObject(key.rawValue + ".quarantine.adr012") == nil {
                FlintRuleRecovery.retain(object, key: key.rawValue + ".quarantine.adr012",
                    defaults: defaults, directory: recoveryDirectory)
            }
            return nil
        }
        if key == .schedules {
            guard let schedules = rules as? [FlintScheduleRule],
                  sleepIntentIsReadable(in: defaults, proposed: schedules) else { return nil }
        }
        // R-07: a persisted ADR-012 record with retained finite evidence but no time anchor
        // (written before PC-54/55 support, or with the optional field selectively lost)
        // proves no elapsed time. Its wall date must not end the occurrence or make a queue
        // due. Treat it like an unavailable anchor: observation re-anchors once at the
        // retained start, bounded by that saved duration, and records uncertainty. Legacy
        // records (no protection yet) and in-memory new rules are unaffected. So is an
        // unobserved legacy import: its occurrence was derived from wall time at import and
        // carries legacy rights through exactly that end, so re-anchoring adds no trust.
        for index in rules.indices {
            guard var metadata = rules[index].protection, metadata.timeAnchor == nil,
                  metadata.occurrence != nil || metadata.queuedChange != nil else { continue }
            let legacyImport = metadata.usesLegacyActivityName && metadata.queuedChange == nil
                && metadata.legacyRightsUntil != nil && metadata.legacyRightsUntil == metadata.occurrence?.end
            if legacyImport { continue }
            metadata.timeAnchor = .unavailable
            rules[index].protection = metadata
        }
        guard migrating else { return rules }
        var migrated = false
        for index in rules.indices where rules[index].protection == nil {
            let occurrence = rules[index].templateOccurrence(at: now)
            var protection = FlintRuleProtection(legacyRightsUntil: occurrence?.end, usesLegacyActivityName: true,
                requiresTierReview: rules[index].legacyTierNeedsReview)
            protection.occurrence = occurrence
            rules[index].protection = protection
            migrated = true
        }
        if migrated || marker == nil {
            // Backup first. A crash at any checkpoint preserves source bytes and cannot
            // grandfather a later occurrence a second time (PC-70/71).
            if migrated {
                guard FlintRuleRecovery.retain(data, key: key.original, defaults: defaults,
                    directory: recoveryDirectory) else { return nil }
            }
            guard save(rules, key: key, to: defaults) else { return nil }
        }
        return rules
    }

    static func unavailable(_ domain: String, previous: FlintArmingHealth) -> FlintArmingHealth.DomainReport {
        .init(enabled: previous.domains[domain]?.enabled ?? 0, attempted: 0, armed: 0,
              failures: [.init(activityName: domain,
                reason: domain == "schedules" ? FlintArmingHealth.scheduleReadFailure :
                    "Saved rules are unavailable and need recovery. Existing finite protection was preserved; Flint did not change registrations or shields. Restore a known-good device backup or try again after updating Flint. Your saved data was retained for recovery.")])
    }

    static func save<Rule: FlintGatedRule>(_ rules: [Rule], key: Key, to defaults: UserDefaults?,
        encode: ([Rule]) throws -> Data = { try JSONEncoder().encode($0) },
        sleepData: Data? = nil) -> Bool {
        guard let defaults, defaults.ruleReadReady, Set(rules.map(\.id)).count == rules.count,
              rules.allSatisfy({ $0.validationIssue == nil && $0.protection != nil }),
              let data = try? encode(rules),
              let marker = try? JSONEncoder().encode(Marker(schema: 1)) else { return false }
        if key != .schedules {
            return sleepData == nil && saveDomain(data, marker: marker, key: key, defaults: defaults)
        }
        return FlintSleepPair.access(defaults) {
            FlintSleepPair.commit(sleepData, rules: data, marker: marker, in: defaults)
        } == true
    }

    private static func saveDomain(_ data: Data, marker: Data, key: Key, defaults: UserDefaults) -> Bool {
        if defaults.usesRuleIndex { return defaults.commitRuleValues([key.rawValue: data, key.marker: marker]) }
        let previous = defaults.object(forKey: key.rawValue)
        let previousMarker = defaults.object(forKey: key.marker)
        var saved = false
        defer {
            if !saved {
                // A failed flush must not leave a weaker cached after-image available to a
                // later reconcile. Restore both keys; unreadable storage remains unavailable.
                if let previous { defaults.set(previous, forKey: key.rawValue) }
                else { defaults.removeObject(forKey: key.rawValue) }
                if let previousMarker { defaults.set(previousMarker, forKey: key.marker) }
                else { defaults.removeObject(forKey: key.marker) }
                defaults.flintSynchronize()
            }
        }
        defaults.set(data, forKey: key.rawValue)
        guard defaults.flintSynchronize(), defaults.data(forKey: key.rawValue) == data else { return false }
        defaults.set(marker, forKey: key.marker)
        guard defaults.flintSynchronize(), defaults.data(forKey: key.marker) == marker else { return false }
        saved = true
        return true
    }

    static func saveFailure(_ domain: String, previous: FlintArmingHealth) -> FlintArmingHealth.DomainReport {
        .init(enabled: previous.domains[domain]?.enabled ?? 0, attempted: 0, armed: 0,
              failures: [.init(activityName: domain,
                reason: "Changes could not be saved. Existing saved rules and protection were preserved.")])
    }
}

struct FlintRuleReloadEnvironment {
    var defaults: UserDefaults?
    var center: any FlintActivityRegistering
    var clearStore: (String) -> Void
    var applyOpenShield: (FlintOpenLimitRule) -> Bool
    var record: (String, FlintArmingHealth.DomainReport) -> Void
    var loadHealth: () -> FlintArmingHealth = { .init() }
    var reconcileOpenCredits: () -> Void = {}
    var clock: FlintClock = .system
    var ledger: () -> FlintProtectionLedger? = { .appGroup() }
    // Tests use an isolated temporary lock. The production environment requires the App Group.
    var lockDirectory: URL? = FileManager.default.temporaryDirectory.appendingPathComponent("FlintRuleTestLocks")
    var acceptSave: () -> Bool = { true }
    var validateSelection: (FamilyActivitySelection, FlintSelectionContext) -> FlintSelectionIssue? = {
        FlintSelectionValidation.issue(for: $0, context: $1)
    }
    var applyRuleShield: (FlintScheduleRule, FlintClock) -> Bool = { FlintRuleShield.apply($0, clock: $1) }
    var applyLimitShield: (FlintLimitRule, FlintClock) -> Bool = { FlintRuleShield.apply($0, clock: $1) }
    var timeLimitIsShielded: (FlintLimitRule, Date) -> Bool = { limit, _ in
        let store = ManagedSettingsStore(named: .init(limit.storeName))
        return store.shield.applications != nil || store.shield.applicationCategories != nil
            || store.shield.webDomains != nil || store.shield.webDomainCategories != nil
    }
    /// Production binds to the shared session-transition lock; tests can simulate busy scope.
    var withTransitionBoundary: (() -> Void) -> Bool = { body in body(); return true }
    var markLimitThreshold: (FlintLimitRule, Date) -> Void = { _, _ in }
    var clearLimitThreshold: (String) -> Void = { _ in }
    var publishStatus: () -> Void = {}
    /// Positive-only restoration when a callback cannot commit a rule transition.
    var addRuleShield: ((FlintScheduleRule, FlintClock) -> Bool)? = nil
    var addLimitShield: ((FlintLimitRule, FlintClock) -> Bool)? = nil
    var addOpenShield: ((FlintOpenLimitRule) -> Bool)? = nil
    var recoveryDirectory: URL? = FlintRuleRecovery.directory
    var recoveryGate: () -> FlintPassRecoveryGate = { .enforcing }
    /// Positive threshold evidence precedes lock acquisition and any outbox recovery.
    var observeLimitThreshold: (String, String) -> Void = { _, _ in }
    var ordinaryPolicyDidChange: () -> Void = {}

    @discardableResult
    func applyProtection<Rule: FlintGatedRule>(_ rule: Rule, addingOnly: Bool = false) -> Bool {
        guard recoveryGate().permitsApplication else {
            recordState(Rule.domain.domain, .init(enabled: loadHealth().domains[Rule.domain.domain]?.enabled ?? 1,
                attempted: 0, armed: 0, failures: [], updatedAt: clock.now()))
            return false
        }
        let applied: Bool
        if let schedule = rule as? FlintScheduleRule {
            applied = (addingOnly ? addRuleShield ?? applyRuleShield : applyRuleShield)(schedule, clock)
        } else if let limit = rule as? FlintLimitRule {
            applied = (addingOnly ? addLimitShield ?? applyLimitShield : applyLimitShield)(limit, clock)
        } else if let open = rule as? FlintOpenLimitRule {
            applied = (addingOnly ? addOpenShield ?? applyOpenShield : applyOpenShield)(open)
        } else {
            applied = false
        }
        if !applied {
            recordState(Rule.domain.domain, .init(enabled: loadHealth().domains[Rule.domain.domain]?.enabled ?? 1,
                attempted: 1, armed: 0, failures: [.init(activityName: rule.activityName,
                    reason: "Protection could not be applied yet. Flint will retry saved protection.")], updatedAt: clock.now()))
        }
        if applied { ordinaryPolicyDidChange() }
        return applied
    }

    func recordState(_ domain: String, _ report: FlintArmingHealth.DomainReport) {
        var current = report
        switch recoveryGate() {
        case .enforcing: current.suspendedUntil = nil
        case let .suspended(until): current.suspendedUntil = until; current.armed = 0
        case .unavailable:
            current.armed = 0
            current.failures.append(.init(activityName: domain,
                reason: "Protection state unavailable. Saved commitments and finite protection were retained."))
        }
        record(domain, current)
    }
    var installationEvidence: () -> Bool = FlintRuleInitialization.externalEvidence
    /// nil selects the live native query; an indeterminate injected result retains stores.
    var existingWebStores: (() -> Bool?)? = nil
    var captureRemovalGuard: (UserDefaults?) -> Bool = { FlintRemovalGuardSettings.capture(defaults: $0) }
    var reconcileRemovalGuard: () -> Void = { FlintRemovalGuardReconciler.reconcile() }
    /// Read-only hint for missed boundaries. Only the locked, validated owner can mutate a store.
    var scheduleStoreMismatch: ((FlintScheduleRule, Bool) -> Bool)?
    var verifyScheduleStore: ((FlintScheduleRule, Bool) -> Bool)?
    var scheduleCheckStore: FlintGroupStore?
    /// Read-only check for orphaned settings left in a disabled/ended rule's store (P1-8).
    var storeHasAppliedSettings: ((String) -> Bool)?

    /// True when the OS currently observes this rule's monitor registration (and matching live
    /// usage events for Time Limits). Never arm a shield for an unmonitored rule (P1-6).
    func hasObservedMonitor<Rule: FlintGatedRule>(_ rule: Rule) -> Bool {
        let name = DeviceActivityName(rule.activityName)
        guard center.activities.contains(name), center.schedule(for: name) != nil else { return false }
        if let limit = rule as? FlintLimitRule {
            return limit.registration(clock: clock).definition.matchesLiveEvents(center.events(for: name))
        }
        return true
    }

    /// The caller holds the transition lock. Checkpoint before decisions, but do not freeze a
    /// successor here: queued changes must apply before the next occurrence can be accepted.
    func observedRules<Rule: FlintGatedRule>(_ type: Rule.Type) -> [Rule]? {
        guard var rules = FlintDesiredRules.load(type, key: Rule.domain, from: defaults, at: clock.now(),
            recoveryDirectory: recoveryDirectory, nativeActivities: Set(center.activities.map(\.rawValue)),
            ledgerState: { ledger().flatMap { try? $0.peek().get() } }) else { return nil }
        let before = rules
        var notes: [FlintArmingHealth.Failure] = []
        for index in rules.indices {
            let anchor = rules[index].protection?.timeAnchor
            if let note = FlintRuleOccurrenceClock.observe(&rules[index], clock: clock) {
                notes.append(.init(activityName: rules[index].activityName, reason: note))
            } else if let anchor, anchor.isValid, let next = rules[index].protection?.timeAnchor,
                      rules[index].protection?.rebootedInPeriod == before[index].protection?.rebootedInPeriod,
                      rules[index].protection?.postRebootRealign == before[index].protection?.postRebootRealign,
                      abs(next.timeline.timeIntervalSince(anchor.timeline)) < 1 {
                // A read-only UI refresh need not rewrite every opaque selection. Every
                // decision still projects the full monotonic delta from the durable anchor.
                rules[index].protection?.timeAnchor = anchor
            }
        }
        if rules != before {
            guard acceptSave(), FlintDesiredRules.save(rules, key: Rule.domain, to: defaults) else { return nil }
        }
        if !notes.isEmpty {
            let domain = "ruleTime." + Rule.domain.domain
            var report = loadHealth().domains[domain] ?? .init(enabled: 0, attempted: 0, armed: 0, failures: [])
            report.failures = Array((report.failures + notes).suffix(64))
            record(domain, report)
        }
        return rules
    }

    /// Natural transitions are committed once, before resetting a daily budget or releasing a
    /// shield. A callback's wall date is never sufficient authority for either operation.
    func freezeOccurrences<Rule: FlintGatedRule>(_ rules: [Rule], preservingLimitShields: Set<String> = []) -> [Rule]? {
        freezeOccurrencesResult(rules, preservingLimitShields: preservingLimitShields)?.rules
    }

    func freezeOccurrencesResult<Rule: FlintGatedRule>(
        _ rules: [Rule],
        preservingLimitShields: Set<String> = []
    ) -> (rules: [Rule], applied: Set<String>, applyFailed: Bool)? {
        var next = rules
        var changed: [Rule] = []
        for index in next.indices {
            // applyQueued normally precedes this call. A direct/misordered caller must not
            // freeze the old template's successor across a due queue or invalidate its blob.
            if let queue = next[index].protection?.queuedChange,
               FlintRuleOccurrenceClock.isOver(queue.window, for: next[index], clock: clock) { continue }
            var ruleChanged = false
            // Auto-clear expired single-occurrence skips once the rule's trusted timeline
            // reaches or passes `skippedOccurrence.end`.
            if var schedule = next[index] as? FlintScheduleRule,
               let skipped = schedule.skippedOccurrence,
               skipped.isValid,
               FlintRuleOccurrenceClock.isOver(skipped, for: schedule, clock: clock) {
                schedule.skippedOccurrence = nil
                if let updated = schedule as? Rule {
                    next[index] = updated
                    ruleChanged = true
                }
            }
            let current = next[index].occurrence(at: clock.now(), clock: clock)
            if next[index].protection?.occurrence != current {
                if next[index].protection?.occurrence?.identity != current?.identity {
                    let capture = current.map { _ in
                        next[index].breakLevel == .hardcore && captureRemovalGuard(defaults)
                    }
                    next[index].protection?.removalGuard = capture
                    next[index].protection?.hardcoreGeneration = capture == true ? FlintRemovalGuardSettings.hardcoreGeneration(defaults) : nil
                    next[index].protection?.allFiniteGuard = current.flatMap { FlintRemovalGuardSettings.captureFinite(defaults: defaults, start: $0.start) }
                }
                next[index].protection?.occurrence = current
                ruleChanged = true
            }
            if ruleChanged {
                changed.append(next[index])
            }
        }
        guard changed.isEmpty || (acceptSave() && FlintDesiredRules.save(next, key: Rule.domain, to: defaults)) else { return nil }
        _ = FlintWebRestrictionRuleAdapter.freeze(next, environment: self, existingWebStores: existingWebStores, completeRuleSnapshot: true)
        // Adjacent handover safety (P1-6): shield newly active observed siblings BEFORE clearing
        // ended siblings so mutate/discardDeletes/monitor/reload freezes never open an unshielded gap.
        var applied: Set<String> = []
        var applyFailed = false
        let now = clock.now()
        for rule in changed where rule.enabled && rule.occurrence(at: now, clock: clock) != nil {
            guard hasObservedMonitor(rule) else { continue }
            if let schedule = rule as? FlintScheduleRule {
                if applyProtection(schedule) { applied.insert(schedule.id) } else { applyFailed = true }
            } else if let limit = rule as? FlintLimitRule, limit.thresholdMinutes == 0 {
                if applyProtection(limit) {
                    markLimitThreshold(limit, now)
                    applied.insert(limit.id)
                } else {
                    applyFailed = true
                }
            } else if let open = rule as? FlintOpenLimitRule {
                if applyProtection(open) { applied.insert(open.id) } else { applyFailed = true }
            }
        }
        for rule in changed {
            if let limit = rule as? FlintLimitRule {
                let activeZero = limit.enabled && limit.thresholdMinutes == 0
                    && limit.occurrence(at: now, clock: clock) != nil
                let reachedToday = FlintLimitThresholds.hasReached(limit, at: now, in: defaults, clock: clock)
                    || FlintEmergencyPassRuleEffects.timeLimitReached(limit, at: now, ledger: ledger(), clock: clock)
                if !preservingLimitShields.contains(limit.id) && !activeZero && !reachedToday {
                    clearStore(limit.storeName)
                }
                if !reachedToday {
                    clearLimitThreshold(limit.id)
                }
            } else if rule.kind != .openLimit, rule.occurrence(at: now, clock: clock) == nil {
                clearStore(rule.storeName)
            }
        }
        if !changed.isEmpty { FlintRuleStoreLock.afterUnlock(environment: self, reconcileRemovalGuard) }
        return (next, applied, applyFailed)
    }

    func rulesForDisplay<Rule: FlintGatedRule>(_ type: Rule.Type) -> [Rule]? {
        if let read = FlintRuleStoreLock.withLock(environment: self, {
            observedRules(type)
        }) { return read }
        // A busy transition is not evidence that the saved blob is corrupt. A display-only
        // peek may show its valid revision; commits still acquire the boundary and re-check it.
        return FlintDesiredRules.load(type, key: Rule.domain, from: defaults, at: clock.now(), migrating: false,
            recoveryDirectory: recoveryDirectory, nativeActivities: Set(center.activities.map(\.rawValue)),
            ledgerState: { ledger().flatMap { try? $0.peek().get() } })
    }

    static var live: Self {
        let group = FlintGroupStore()
        return .init(defaults: .flintGroup, center: DeviceActivityCenter(),
            clearStore: { ManagedSettingsStore(named: .init($0)).clearAllSettings() },
            applyOpenShield: { FlintOpenLimitEnforcer.applyShield(for: $0) },
            record: { domain, report in
                guard let group else { return }
                group.updateArmingHealthDomain(domain, with: report)
            }, loadHealth: { group?.loadArmingHealth() ?? .init() },
            reconcileOpenCredits: { FlintOpenCredit.reconcile() },
            lockDirectory: FlintGroupStore.container?
                .appendingPathComponent("FlintRules", isDirectory: true),
            timeLimitIsShielded: { limit, now in
                let store = ManagedSettingsStore(named: .init(limit.storeName))
                let nativeShielded = store.shield.applications != nil || store.shield.applicationCategories != nil
                    || store.shield.webDomains != nil || store.shield.webDomainCategories != nil
                return FlintLimitThresholds.hasReached(limit, at: now, in: .flintGroup)
                    || FlintEmergencyPassRuleEffects.timeLimitReached(limit, at: now, ledger: .appGroup())
                    || (nativeShielded && FlintLimitThresholds.canInferCurrentDayShield(
                        for: limit, at: now, in: .flintGroup))
            }, withTransitionBoundary: { body in
                // One cross-process order: session transition → rule domain → ledger.
                FlintSessionController().withTransition {
                    guard FlintEmergencyPassController.prepareForPolicyMutation() else {
                        FlintStorageDiagnostics.note("Pass preparation unavailable"); return false
                    }
                    body(); return true
                } ?? false
            }, markLimitThreshold: { FlintLimitThresholds.markReached($0, at: $1) },
            clearLimitThreshold: { FlintLimitThresholds.clear($0) },
            publishStatus: { FlintProtectionStatus.publishAfterCommit() },
            addRuleShield: { FlintRuleShield.add($0, clock: $1) },
            addLimitShield: { FlintRuleShield.add($0, clock: $1) },
            addOpenShield: { FlintOpenCredit.addShieldFromSnapshot(for: $0) },
            recoveryGate: { FlintPassRecoveryGate.read() },
            observeLimitThreshold: { activity, event in
                _ = FlintEmergencyPassController().noteTimeLimitThreshold(activity: activity, event: event)
            }, ordinaryPolicyDidChange: { FlintOrdinaryBreaks.policyDidChange() },
            scheduleStoreMismatch: { rule, active in
                let store = ManagedSettingsStore(named: .init(rule.storeName))
                let shielded = store.shield.applications != nil || store.shield.applicationCategories != nil
                    || store.shield.webDomains != nil || store.shield.webDomainCategories != nil
                guard active else { return shielded }
                guard !shielded else { return false }
                if rule.allowList { return true }
                let selection = FlintOrdinaryBreaks.filteredSelection(rule.selection, storeName: rule.storeName)
                return !selection.applicationTokens.isEmpty || !selection.categoryTokens.isEmpty
                    || !selection.webDomainTokens.isEmpty
            }, verifyScheduleStore: FlintRuleShield.verified, scheduleCheckStore: group,
            storeHasAppliedSettings: { storeName in
                FlintShieldStore(named: storeName).hasAppliedSettings
                    || ManagedSettingsStore(named: .init(storeName)).media.denyExplicitContent != nil
            })
    }
}
#endif
