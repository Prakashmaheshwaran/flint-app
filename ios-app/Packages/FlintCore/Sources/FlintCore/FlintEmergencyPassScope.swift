import Foundation
import CryptoKit
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import FamilyControls
import ManagedSettings
import DeviceActivity

/// Strict scope reads: unreadable or duplicate records fail the entire preview. Revision uses
/// saved policy plus materialized occurrence endpoints, so elapsed display time alone
/// doesn't stale a two-second hold, but a boundary, edit, replacement or target change does.
enum FlintEmergencyPassScope {
    private struct SessionSelection: Decodable {
        let sessionID: String
        let selection: FamilyActivitySelection
    }

    static func load(state: FlintLedgerState, at now: FlintLedgerInstant,
                     defaults: UserDefaults?, calendar: Calendar, migrating: Bool = true,
                     hasThresholdShield: (String) -> Bool = nativeThresholdShield) throws -> FlintPassScope {
        guard let defaults, let scope = try FlintSleepPair.access(defaults, recover: migrating, readOnlyScope: !migrating, {
            try loadLocked(state: state, at: now, defaults: defaults, calendar: calendar,
                           migrating: migrating, hasThresholdShield: hasThresholdShield)
        }) else { throw FlintEmergencyPassError.scopeUnavailable }
        return scope
    }

    private static func loadLocked(state: FlintLedgerState, at now: FlintLedgerInstant,
        defaults: UserDefaults?, calendar: Calendar, migrating: Bool,
        hasThresholdShield: (String) -> Bool) throws -> FlintPassScope {
        guard let defaults,
              let schedules = FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: defaults,
                at: now.wall, migrating: migrating, ledgerState: { state }),
              let limits = FlintDesiredRules.load(FlintLimitRule.self, key: .limits, from: defaults,
                at: now.wall, migrating: migrating, ledgerState: { state }),
              let opens = FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: defaults,
                at: now.wall, migrating: migrating, ledgerState: { state }),
              unique(schedules.map(\.id)), unique(limits.map(\.id)), unique(opens.map(\.id)) else {
            throw FlintEmergencyPassError.scopeUnavailable
        }
        _ = try FlintEmergencyPassRuleEffects.sleepConfiguration(from: defaults)
        let sessionClock = FlintClock(now: { now.wall }, monotonic: { now.monotonic },
            bootSessionID: { now.bootID }, calendar: { calendar })
        let storedSession: FlintActiveSession?
        let sessionRecord = defaults.ruleObject("flint.activeSession")
        if let raw = sessionRecord {
            guard let data = raw as? Data, let session = try? JSONDecoder().decode(FlintActiveSession.self, from: data),
                  session.contractVersion == nil || session.contractVersion == FlintActiveSession.currentContractVersion else {
                throw FlintEmergencyPassError.scopeUnavailable
            }
            storedSession = session
        } else { storedSession = nil }
        guard (state.version < 3 || state.sessionAuthority != nil),
              !FlintSessionAuthority.recordIsUnavailable(storedSession,
                recordPresent: sessionRecord != nil,
                authority: state.sessionAuthority, authorityVersion: state.sessionAuthorityVersion,
                clock: sessionClock) else { throw FlintEmergencyPassError.scopeUnavailable }
        let active = FlintSessionAuthority.observedProjection(storedSession,
            authority: state.sessionAuthority, clock: sessionClock).flatMap {
                $0.isLogicallyExpired(clock: sessionClock) ? nil : $0
            }
        if let active {
            if let object = defaults.ruleObject("flint.activeSession.selection") {
                // A legacy owner restored behind an unapplied replacement still finds that
                // replacement's snapshot. Its own targets are unknown either way, exactly as for
                // a legacy owner with no snapshot, so a readable foreign snapshot is no scope
                // fault for it (R-04). Contract-versioned owners still need their own snapshot.
                guard let data = object as? Data,
                      let saved = try? JSONDecoder().decode(SessionSelection.self, from: data),
                      saved.sessionID == active.id || active.contractVersion == nil else {
                    throw FlintEmergencyPassError.scopeUnavailable
                }
            } else if active.contractVersion != nil {
                throw FlintEmergencyPassError.scopeUnavailable
            }
        }

        let ruleClock = FlintClock(now: { now.wall }, monotonic: { now.monotonic },
            bootSessionID: { now.bootID }, calendar: { calendar })
        func trustedTime<Rule: FlintGatedRule>(_ rule: Rule) -> FlintLedgerInstant {
            .init(wall: FlintRuleOccurrenceClock.date(for: rule, clock: ruleClock),
                monotonic: now.monotonic, bootID: now.bootID)
        }
        var commitments: [FlintPassCommitment] = []
        for rule in schedules where rule.enabled {
            guard rule.validationIssue == nil else {
                throw FlintEmergencyPassError.scopeUnavailable
            }
            if let interval = rule.occurrence(at: now.wall, clock: ruleClock) {
                commitments.append(.init(id: "schedule:\(rule.id)", name: rule.name,
                    kind: rule.id.hasPrefix("sleep.") ? .sleep : (rule.oneShot == nil ? .schedule : .oneShot),
                    naturalStart: interval.start, naturalEnd: interval.end,
                    storeName: rule.storeName, activityName: rule.monitorName, tier: rule.breakLevel,
                    trustedRuleTime: trustedTime(rule)))
            }
        }
        for rule in limits where rule.enabled {
            guard let day = rule.occurrence(at: now.wall, clock: ruleClock) else { continue }
            let trustedDate = FlintRuleOccurrenceClock.date(for: rule, clock: ruleClock)
            let candidate = try thresholdRecord(rule, window: .init(start: day.start, end: day.end))
            let threshold = state.passLimitThresholds?[rule.id]
            let previous = state.emergencyRecovery?.scope.rules.first { $0.id == "timeLimit:\(rule.id)" }
            let wasEnforcing = rule.thresholdMinutes == 0
                || threshold?.provesExhaustion(of: candidate, at: trustedDate) == true
                || (previous?.wasEnforcing == true && previous?.timeLimitThreshold?.provesExhaustion(of: candidate, at: trustedDate) == true)
                || FlintLimitThresholds.hasReached(rule, at: now.wall, in: defaults, clock: ruleClock)
                || (threshold == nil && state.emergencyRecovery == nil
                    && hasThresholdShield(rule.storeName)
                    && FlintLimitThresholds.canInferCurrentDayShield(for: rule, at: now.wall, in: defaults, clock: ruleClock))
            commitments.append(.init(id: "timeLimit:\(rule.id)", name: rule.name, kind: .timeLimit,
                naturalStart: day.start, naturalEnd: day.end,
                storeName: rule.storeName, activityName: rule.activityName, wasEnforcing: wasEnforcing,
                tier: rule.breakLevel, timeLimitThreshold: candidate, trustedRuleTime: trustedTime(rule)))
        }
        for rule in opens where rule.enabled {
            guard let day = rule.occurrence(at: now.wall, clock: ruleClock) else { continue }
            commitments.append(.init(id: "openLimit:\(rule.id)", name: rule.name, kind: .openLimit,
                naturalStart: day.start, naturalEnd: day.end,
                storeName: rule.storeName, activityName: rule.activityName, tier: rule.breakLevel,
                trustedRuleTime: trustedTime(rule)))
        }
        var knownStores = ["flint", FlintWebRestrictionLifecycle.legacyStoreName] + schedules.map(\.storeName)
            + limits.map(\.storeName) + opens.map(\.storeName)
        if let cycle = state.instagram, !cycle.installing, !cycle.retired, cycle.disabled != true {
            guard let window = InstagramCycle.occurrence(now.wall, calendar: calendar) else {
                throw FlintEmergencyPassError.scopeUnavailable
            }
            commitments.append(.init(id: InstagramCycle.ruleID, name: "Instagram preset", kind: .instagram,
                naturalStart: window.start, naturalEnd: window.end, storeName: InstagramCycle.nightStore,
                activityName: cycle.night, wasEnforcing: cycle.cooling || InstagramCycle.isNight(now.wall, calendar: calendar),
                tier: .hardcore))
            knownStores += [InstagramCycle.nightStore, InstagramCycle.cycleStore]
        }
        if let cooldowns = state.usageCooldowns {
            guard cooldowns.ownsRetainedResources else { throw FlintEmergencyPassError.scopeUnavailable }
            // An interrupted disable may leave a shield behind. Cleanup is part of global
            // release, but cannot by itself make a pass spendable.
            for rule in cooldowns.rules {
                knownStores.append(rule.storeName)
                guard rule.enabled && !rule.retired && rule.cooling else { continue }
                if !rule.hasValidTiming {
                    guard let fallback = rule.recoveryWindow(at: now) else { throw FlintEmergencyPassError.scopeUnavailable }
                    guard fallback.remaining > 0 else { continue }
                    let wall = boundedTrustedWall(start: rule.anchor.wall, end: fallback.end, remaining: fallback.remaining)
                    commitments.append(.init(id: rule.commitmentID, name: rule.name, kind: .usageCooldown,
                        naturalStart: rule.anchor.wall, naturalEnd: fallback.end, storeName: rule.storeName,
                        activityName: rule.meterActivity, wasEnforcing: true, tier: .hardcore,
                        trustedRuleTime: .init(wall: wall, monotonic: now.monotonic, bootID: now.bootID)))
                } else if rule.isActiveCooldown(at: now) {
                    // Use persisted boundaries so independent wall/monotonic sampling jitter between
                    // `preview()` and `use()` never changes the commitment revision digest.
                    let persistedEnd = rule.cooldownEnd ?? rule.anchor.wall.addingTimeInterval(rule.cooldownDuration)
                    let span = max(1, rule.cooldownDuration)
                    let rawStart = min(rule.anchor.wall, persistedEnd.addingTimeInterval(-span))
                    let start = persistedEnd.timeIntervalSince(rawStart) <= 26 * 3600
                        ? rawStart
                        : persistedEnd.addingTimeInterval(-span)
                    let boundedEnd = max(persistedEnd, start.addingTimeInterval(1))
                    let trustedWall = boundedTrustedWall(start: start, end: boundedEnd,
                        remaining: rule.remainingCooldown(at: now))
                    commitments.append(.init(id: rule.commitmentID, name: rule.name, kind: .usageCooldown,
                        naturalStart: start, naturalEnd: boundedEnd, storeName: rule.storeName,
                        activityName: rule.meterActivity, wasEnforcing: true, tier: .hardcore,
                        trustedRuleTime: .init(wall: trustedWall, monotonic: now.monotonic, bootID: now.bootID)))
                }
            }
            knownStores += cooldowns.retiredStores
        }
        let delayed = try state.delayedBlock.flatMap { try delayedCommitment($0, at: now) }
        if let delayed { commitments.append(delayed) }
        // Shield readback can race a final write. A validated, owned store remains
        // in the cleanup inventory even after its commitment has expired.
        if state.delayedBlock != nil { knownStores.append(FlintDelayedBlock.storeName) }
        commitments.sort { $0.id < $1.id }
        // A crash after retiring a template can leave a positively identified last-good store.
        // Its retained receipt remains part of the global release scope; unknown receipts close
        // the preview rather than authorizing a blanket store sweep.
        guard case let .available(retained) = FlintRetainedProtection.load(from: defaults) else {
            throw FlintEmergencyPassError.scopeUnavailable
        }
        for activity in retained.keys {
            guard let domain = FlintRuleStoreKey.allCases.first(where: { activity.hasPrefix($0.prefix) }),
                  let id = FlintRuleActivity.ruleID(activity, prefix: domain.prefix), unique([id]) else {
                throw FlintEmergencyPassError.scopeUnavailable
            }
            let prefix: String
            switch domain { case .schedules: prefix = "flint."; case .limits: prefix = "flintL."; case .openLimits: prefix = "flintO." }
            knownStores.append(prefix + id)
        }
        let stores = Array(Set(knownStores)).sorted()
        // Checkpoints re-encode opaque Sets. Canonicalize known Set fields and exclude only
        // explicit pure bookkeeping; all other saved fields remain policy by default.
        var parts = stores.map { "store:" + $0 }
        if let cycle = state.instagram, !cycle.retired, !cycle.installing, cycle.disabled != true {
            parts.append("\(cycle.night):\(cycle.generation):\(cycle.disableAt?.timeIntervalSince1970 ?? 0)")
        }
        if let cooldowns = state.usageCooldowns {
            for rule in cooldowns.rules where rule.enabled && !rule.retired {
                parts.append("cd:\(rule.id):\(rule.generation):\(rule.cooling):\(rule.usageMinutes):\(rule.cooldownMinutes)")
                if !rule.hasValidTiming { parts.append("cd-invalid:\(rule.carried):\(rule.anchor.monotonic)") }
            }
        }
        if let block = state.delayedBlock, delayed != nil {
            parts.append("db:\(block.id):\(block.generation):\(block.blockStart.timeIntervalSince1970):\(block.blockEnd.timeIntervalSince1970)")
            if !block.hasValidStructure { parts.append("db-invalid:\(block.graceSeconds):\(block.blockSeconds)") }
        }
        for key in FlintRuleStoreKey.allCases.map(\.rawValue) + ["flint.activeSession", "flint.activeSession.selection", "flint.selection",
            "flint.sleepConfig", "flint.focusFilterConfig", "flint.pomodoroConfig", "flint.webRestrictions", FlintRetainedProtection.key] {
            guard let object = FlintSleepPair.object(key, in: defaults) else { parts.append("\(key)=absent"); continue }
            guard let data = object as? Data else {
                // Global recovery releases Safari's native stores independently of readable
                // desired web intent. Preserve the bad value; the web adapter reports health.
                if key == "flint.webRestrictions" { parts.append("\(key)=unavailable"); continue }
                throw FlintEmergencyPassError.scopeUnavailable
            }
            // Non-web configuration remains strict; an unknown Sleep/Focus commitment must
            // not silently disappear from the reviewed global scope.
            if key == "flint.sleepConfig", (try? JSONDecoder().decode(FlintSleepConfig.self, from: data)) == nil {
                throw FlintEmergencyPassError.scopeUnavailable
            }
            if key == "flint.focusFilterConfig", (try? JSONDecoder().decode(FlintFocusFilterConfig.self, from: data)) == nil {
                throw FlintEmergencyPassError.scopeUnavailable
            }
            if key == "flint.pomodoroConfig", (try? JSONDecoder().decode(FlintPomodoroConfig.self, from: data)) == nil {
                throw FlintEmergencyPassError.scopeUnavailable
            }
            let policy: Data
            if FlintRuleStoreKey.allCases.contains(where: { $0.rawValue == key }) {
                policy = try canonicalRulePolicy(data)
            } else if key == "flint.activeSession" {
                policy = try FlintSessionAuthority.scopePolicy(data)
            } else { policy = data }
            parts.append("\(key)=\(policy.base64EncodedString())")
        }
        parts += commitments.map { "\($0.id):\($0.naturalStart.timeIntervalSince1970):\($0.naturalEnd.timeIntervalSince1970)" }
        parts += active.map { ["session:\($0.id)"] } ?? []
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\n").utf8))
        let revision = digest.map { String(format: "%02x", $0) }.joined()
        return .init(revision: revision, sessions: active.map { [$0] } ?? [], rules: commitments, stores: stores)
    }

    private static func canonicalRulePolicy(_ data: Data) throws -> Data {
        guard var rules = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FlintEmergencyPassError.scopeUnavailable
        }
        func sortedSet(_ values: [Any]) throws -> [Any] {
            try values.map { value in
                (value, try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]))
            }.sorted { $0.1.lexicographicallyPrecedes($1.1) }.map(\.0)
        }
        for index in rules.indices {
            if var protection = rules[index]["protection"] as? [String: Any] {
                // This is an exclusion allowlist, never a list of policy fields to include.
                for key in ["timeAnchor", "carrierRepair"] { protection.removeValue(forKey: key) }
                rules[index]["protection"] = protection
            }
            if var schedule = rules[index]["schedule"] as? [String: Any], let days = schedule["daysOfWeek"] as? [Any] {
                schedule["daysOfWeek"] = try sortedSet(days); rules[index]["schedule"] = schedule
            }
            if var selection = rules[index]["selection"] as? [String: Any] {
                for key in ["applicationTokens", "categoryTokens", "webDomainTokens", "applications", "categories", "webDomains"] {
                    if let values = selection[key] as? [Any] { selection[key] = try sortedSet(values) }
                }
                rules[index]["selection"] = selection
            }
        }
        return try JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
    }

    private static func delayedCommitment(_ block: FlintDelayedBlock, at now: FlintLedgerInstant) throws -> FlintPassCommitment? {
        guard block.ownsRetainedActivities else { throw FlintEmergencyPassError.scopeUnavailable }
        guard !block.finished else { return nil }
        guard block.hasBoundedSavedWindow else { throw FlintEmergencyPassError.scopeUnavailable }
        if !block.hasValidStructure {
            guard let window = block.recoveryWindow(at: now) else { throw FlintEmergencyPassError.scopeUnavailable }
            guard window.position < block.blockEnd else { return nil }
            let enforcing = block.enteredBlocking || window.position >= block.blockStart
            // A same-boot wall edit cannot cancel grace. A reboot before the saved
            // start, without a live lock checkpoint, does not establish a commitment.
            guard enforcing || now.wall >= window.start
                || !FlintUsageClockMath.elapsed(from: block.anchor, carried: 0, to: now).confirmedReboot else { return nil }
            return .init(id: FlintDelayedBlock.commitmentID, name: block.scopeName, kind: .delayedBlock,
                naturalStart: window.start, naturalEnd: block.blockEnd, storeName: FlintDelayedBlock.storeName,
                activityName: block.activityName, wasEnforcing: enforcing, tier: .hardcore,
                trustedRuleTime: .init(wall: window.position, monotonic: now.monotonic, bootID: now.bootID))
        }
        let phase = block.phase(at: now)
        guard phase.isActive else { return nil }
        let end = block.blockEnd
        let original = end.addingTimeInterval(-block.totalSeconds)
        let raw = min(block.anchor.wall, original)
        let start = end.timeIntervalSince(raw) <= 26 * 3600 ? raw : original
        let remaining = block.totalSeconds - block.effectiveElapsed(at: now).elapsed
        let trustedWall = boundedTrustedWall(start: start, end: end, remaining: remaining)
        return .init(id: FlintDelayedBlock.commitmentID, name: block.scopeName, kind: .delayedBlock,
            naturalStart: start, naturalEnd: end, storeName: FlintDelayedBlock.storeName,
            activityName: block.activityName, wasEnforcing: phase.isBlocking, tier: .hardcore,
            trustedRuleTime: .init(wall: trustedWall, monotonic: now.monotonic, bootID: now.bootID))
    }

    /// Anchor acceptance in the stable saved interval. A changed wall clock neither
    /// extends the timer nor prevents a freshly reviewed pass in the same boot.
    private static func boundedTrustedWall(start: Date, end: Date, remaining: TimeInterval) -> Date {
        guard remaining.isFinite, remaining > 0 else { return end }
        let candidate = end.addingTimeInterval(-remaining)
        if candidate < start { return start }
        if candidate >= end {
            return max(start, Date(timeIntervalSinceReferenceDate: end.timeIntervalSinceReferenceDate.nextDown))
        }
        return candidate
    }

    private static func unique(_ ids: [String]) -> Bool {
        Set(ids).count == ids.count && ids.allSatisfy {
            !$0.isEmpty && $0.count <= 100 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }
        }
    }

    static func nativeThresholdShield(_ name: String) -> Bool {
        let store = ManagedSettingsStore(named: .init(name))
        return store.shield.applications != nil || store.shield.applicationCategories != nil
            || store.shield.webDomains != nil || store.shield.webDomainCategories != nil
    }

    static func thresholdRecord(_ rule: FlintLimitRule, window: DateInterval) throws -> FlintPassLimitThreshold {
        func tokens<T: Encodable>(_ values: Set<T>) throws -> [String] {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            return try values.map { try encoder.encode([$0]).base64EncodedString() }.sorted()
        }
        return .init(window: window, thresholdMinutes: rule.thresholdMinutes,
            applications: Set(try tokens(rule.selection.applicationTokens)),
            categories: Set(try tokens(rule.selection.categoryTokens)),
            webDomains: Set(try tokens(rule.selection.webDomainTokens)),
            includeEntireCategory: rule.selection.includeEntireCategory)
    }
}

/// Native re-application is a consequence of ending recovery, never a new commitment. Only
/// currently enabled templates and their naturally active occurrences are considered.
enum FlintEmergencyPassRuleEffects {
    static func timeLimitReached(_ rule: FlintLimitRule, at now: Date, ledger: FlintProtectionLedger?,
                                 clock: FlintClock? = nil) -> Bool {
        var resolved = clock ?? .system; resolved.now = { now }
        let trustedDate = FlintRuleOccurrenceClock.date(for: rule, clock: resolved)
        guard let ledger, case let .success(state) = ledger.peek(), state.hasValidPassRecovery,
              let window = rule.occurrence(at: now, clock: resolved),
              let current = try? FlintEmergencyPassScope.thresholdRecord(rule, window: .init(start: window.start, end: window.end)) else { return false }
        return state.passLimitThresholds?[rule.id]?.provesExhaustion(of: current, at: trustedDate) == true
            || state.emergencyRecovery?.scope.rules.contains(where: {
                $0.id == "timeLimit:\(rule.id)" && $0.wasEnforcing
                    && $0.timeLimitThreshold?.provesExhaustion(of: current, at: trustedDate) == true
            }) == true
    }
    static func resume(state: FlintLedgerState, at now: FlintLedgerInstant,
                       environment: FlintRuleReloadEnvironment = .live,
                       web: FlintWebRestrictionLifecycle = .init(),
                       existingWebStores: (() -> Bool)? = nil) throws {
        var reports: [String: FlintArmingHealth.DomainReport] = [:]
        var env = environment
        let record = env.record
        env.record = { domain, report in reports[domain] = report; record(domain, report) }
        // Queued changes whose natural boundary passed are already authorized. Reconcile
        // them before deriving today's resume scope; no missed occurrence is recreated.
        let arbiter = FlintRuleArbiter(environment: env)
        guard arbiter.applyQueued(FlintScheduleRule.self), arbiter.applyQueued(FlintLimitRule.self),
              arbiter.applyQueued(FlintOpenLimitRule.self) else { throw FlintEmergencyPassError.applying }
        FlintSchedulesController(environment: env).reload(allowHostDeletes: false)
        FlintLimitsController(environment: env).reload(allowHostDeletes: false)
        FlintOpenLimitsController(environment: env).reload(reapplyShields: false, allowHostDeletes: false)
        let fresh = FlintLedgerInstant(clock: env.clock)
        // SDK registration can take time; observations may persist without the outer session
        // lock during it. Derive native writes from a fresh durable threshold view.
        guard let ledger = env.ledger(), case let .success(current) = ledger.peek(),
              current.hasValidPassRecovery,
              current.emergencyRecovery?.operationID == state.emergencyRecovery?.operationID else {
            throw FlintEmergencyPassError.applying
        }
        let scope = try FlintEmergencyPassScope.load(state: current, at: fresh, defaults: env.defaults,
            calendar: env.clock.calendar(), hasThresholdShield: { _ in false })
        guard let schedules = FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: env.defaults),
              let limits = FlintDesiredRules.load(FlintLimitRule.self, key: .limits, from: env.defaults),
              let opens = FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: env.defaults) else {
            throw FlintEmergencyPassError.scopeUnavailable
        }
        // A missing/corrupt Safari preference cannot prevent the other domains resuming.
        // The committed pass already released their native stores; only this child is unknown.
        let loadedWeb = FlintWebRestrictions.loadForEnforcement(from: env.defaults, existingWebStores: existingWebStores)
        let config = loadedWeb.flatMap { $0.validationMessage == nil ? $0 : nil }
        web.resetObservations()
        var webApplied = 0
        defer {
            var failures: [FlintArmingHealth.Failure] = []
            if config == nil { failures.append(.init(activityName: "webRestrictions",
                reason: "Saved website preferences are unavailable. Known frozen rules resumed; unknown website rules need repair.")) }
            failures += web.unavailableStores.sorted().map { .init(activityName: $0,
                reason: "This occurrence's website policy is unavailable. Other protection resumed; Safari settings need repair.") }
            env.record("webRestrictions", .init(enabled: webApplied, attempted: webApplied, armed: webApplied,
                failures: failures,
                updatedAt: env.clock.now()))
        }
        func observed(_ name: String, domain: String) -> Bool {
            guard let report = reports[domain], report.observedActivities?.contains(name) == true,
                  !report.failures.contains(where: { $0.activityName == name || $0.activityName == domain }) else { return false }
            return env.center.activities.contains(.init(name)) && env.center.schedule(for: .init(name)) != nil
        }
        var incomplete = false
        for rule in schedules {
            guard rule.enabled, rule.occurrence(at: env.clock.now(), clock: env.clock) != nil else {
                env.clearStore(rule.storeName); continue
            }
            guard observed(rule.activityName, domain: "schedules") else { incomplete = true; continue }
            guard env.applyProtection(rule) else { incomplete = true; continue }
            web.reconcileRule(rule, config: config, now: env.clock.now(), clock: env.clock)
            if web.appliedStores.contains(rule.storeName) { webApplied += 1 }
        }
        for rule in limits {
            let date = FlintRuleOccurrenceClock.date(for: rule, clock: env.clock)
            guard rule.enabled, scope.rules.contains(where: { $0.id == "timeLimit:\(rule.id)" && $0.wasEnforcing
                && $0.naturalStart <= date && date < $0.naturalEnd }) else {
                env.clearStore(rule.storeName); continue
            }
            guard observed(rule.activityName, domain: "limits") else { incomplete = true; continue }
            guard env.applyProtection(rule) else { incomplete = true; continue }
        }
        for rule in opens {
            guard rule.enabled, rule.occurrence(at: env.clock.now(), clock: env.clock) != nil else {
                env.clearStore(rule.storeName); continue
            }
            guard observed(rule.activityName, domain: "openLimits") else { incomplete = true; continue }
            guard env.applyProtection(rule) else { incomplete = true; continue }
        }
        if incomplete { throw FlintEmergencyPassError.applying }
    }

    /// Persist the observed threshold even when recovery suppresses the native apply. The
    /// original natural end bounds it; midnight/reboot never replays an expired occurrence.
    /// This observation runs before trying the session transition lock. Read without migration
    /// and match both callback revisions, so a late old callback cannot exhaust its replacement.
    static func noteThreshold(activity: String, event: String, at now: FlintLedgerInstant,
                              defaults: UserDefaults?, ledger: FlintProtectionLedger?) -> Bool {
        guard let rules = FlintDesiredRules.load(FlintLimitRule.self, key: .limits,
                from: defaults, at: now.wall, migrating: false),
              let rule = rules.first(where: { $0.enabled && $0.activityName == activity && $0.eventName == event }) else {
            return false
        }
        // Preserve the peer's exact revision/window-bound positive observation even if a
        // different ledger writer is busy. This is usage evidence, never pass authority.
        let clock = FlintClock(now: { now.wall }, monotonic: { now.monotonic },
            bootSessionID: { now.bootID }, calendar: { rule.ruleCalendar })
        FlintLimitThresholds.markReached(rule, at: now.wall, in: defaults, clock: clock)
        return noteThreshold(rule: rule, at: now, ledger: ledger, rules: rules)
    }

    static func noteThreshold(rule: FlintLimitRule, at now: FlintLedgerInstant, ledger: FlintProtectionLedger?,
                              rules: [FlintLimitRule]? = nil) -> Bool {
        let clock = FlintClock(now: { now.wall }, monotonic: { now.monotonic },
            bootSessionID: { now.bootID }, calendar: { rule.ruleCalendar })
        guard rule.enabled, let day = rule.occurrence(at: now.wall, clock: clock), let ledger,
              let receipt = try? FlintEmergencyPassScope.thresholdRecord(rule, window: .init(start: day.start, end: day.end)) else { return false }
        return (try? ledger.transaction { state -> Void in
            state.passLimitThresholds = (state.passLimitThresholds ?? [:]).filter { id, threshold in
                // An observation has no authority to discard a peer it cannot read. Known
                // receipts expire only on that rule's trusted timeline, never callback wall time.
                guard let peer = (rules ?? [rule]).first(where: { $0.id == id }) else { return true }
                return !FlintRuleOccurrenceClock.isOver(.init(start: threshold.window.start, end: threshold.window.end),
                    for: peer, clock: clock)
            }
            state.passLimitThresholds?[rule.id] = receipt
        }.get()) != nil
    }
}
#endif
