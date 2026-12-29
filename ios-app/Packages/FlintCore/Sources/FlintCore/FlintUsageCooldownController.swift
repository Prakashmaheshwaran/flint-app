import Foundation
import os
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import FamilyControls
import ManagedSettings
import DeviceActivity

// MARK: - Local-Only Usage Cooldown Diagnostic Trace

/// Only fixed codes and counters leave the callback. A meter alias distinguishes generations
/// within one process and day. It deliberately cannot join records across launches.
public enum FlintUsageCooldownTrace {
    public static let storageKey = "flint.cooldown.trace.v2"
    private static let logger = Logger(subsystem: "app.flint.focus", category: "UsageCooldown")

    public enum Kind: String, Codable, Sendable {
        case monitorThrow, monitorVerifyFail, monitorStarted, intervalDidStart, intervalDidEnd
        case eventDidReachThreshold, reconcileDone
    }

    public enum Threshold: String, Codable, Sendable { case primary, repair, unmatched }
    enum Reason: String, Codable, Sendable {
        case missingActivity, missingSchedule, scheduleMismatch, eventCount, missingEvent, eventMismatch
    }

    struct Entry: Codable, Equatable, Sendable {
        let ts: TimeInterval
        let monitor: Bool
        let kind: Kind
        let meterAlias: UInt32?
        let threshold: Threshold?
        let reason: Reason?
        let armed: Int?
        let enabled: Int?
        let cooling: Int?
        let failures: Int?
    }

    public static func callback(_ kind: Kind, activity: String, event: String? = nil) {
        record(kind, activity: activity, event: event)
    }

    static func record(
        _ kind: Kind, activity: String? = nil, event: String? = nil, reason: Reason? = nil,
        armed: Int? = nil, enabled: Int? = nil, cooling: Int? = nil, failures: Int? = nil,
        defaults: UserDefaults? = .flintGroup,
        log: (String) -> Void = { code in logger.notice("Cooldown \(code, privacy: .public)") }
    ) {
        let now = Date().timeIntervalSince1970
        let prefix = FlintUsageCooldownRule.activityPrefix
        var alias: UInt32?
        var threshold: Threshold? = event == nil ? nil : .unmatched
        if let activity, activity.hasPrefix(prefix + "m.") {
            var hasher = Hasher()
            hasher.combine(Int(now / 86_400))
            hasher.combine(activity)
            alias = UInt32(truncatingIfNeeded: hasher.finalize())
            let primary = prefix + "e." + activity.dropFirst(prefix.count + 2)
            if event == primary { threshold = .primary }
            if event == primary + ".repair" { threshold = .repair }
        }
        log(kind.rawValue)
        guard let defaults else { return }
        defaults.removeObject(forKey: "flint.cooldown.trace.v1")
        let history = defaults.data(forKey: storageKey).flatMap {
            try? JSONDecoder().decode([Entry].self, from: $0)
        } ?? []
        var entries = Array(history.suffix(29))
        entries.append(Entry(ts: now, monitor: Bundle.main.bundleURL.pathExtension == "appex",
                             kind: kind, meterAlias: alias, threshold: threshold, reason: reason,
                             armed: armed, enabled: enabled, cooling: cooling, failures: failures))
        if let encoded = try? JSONEncoder().encode(entries) {
            defaults.set(encoded, forKey: storageKey)
        }
    }
}

// MARK: - Usage Cooldown Public Types

public struct FlintUsageCooldownRuleStatus: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let usageMinutes: Int
    public let cooldownMinutes: Int
    public let enabled: Bool
    public let cooling: Bool
    public let cooldownEnd: Date?
    public let removeAfterCooldown: Bool
    public let needsRepair: Bool
    public let wakeUnavailable: Bool
    public let message: String
}

public enum FlintUsageCooldownError: Error, Equatable, LocalizedError, Sendable {
    case deletionBlocked(blockers: [FlintDeletionBlocker], nextOpportunity: Date?, hasOpenEnded: Bool)
    case invalidUsageMinutes(Int)
    case invalidCooldownMinutes(Int)
    case emptySelection
    case tooManyTokens(count: Int, cap: Int)
    case notAuthorized
    case recoverySuspended
    case cooldownActive(until: Date)
    case editDelayRequired(duration: TimeInterval, action: FlintQueuedRuleChange.Action)
    case pendingEditDelayExists
    case capacityExceeded(used: Int, limit: Int)
    case ruleNotFound
    case stateUnavailable

    public var errorDescription: String? {
        switch self {
        case .deletionBlocked: return "Wait until all active blocks end before deleting a rule."
        case .invalidUsageMinutes:
            return "Choose a usage threshold between \(FlintUsageCooldownRule.minUsageMinutes) and \(FlintUsageCooldownRule.maxUsageMinutes) minutes."
        case .invalidCooldownMinutes:
            return "Choose a cooldown between \(FlintUsageCooldownRule.minCooldownMinutes) and \(FlintUsageCooldownRule.maxCooldownMinutes) minutes."
        case .emptySelection:
            return "Choose at least one app, category, or website."
        case let .tooManyTokens(count, cap):
            return "Too many selected items (\(count)); iOS limits each shield to \(cap)."
        case .notAuthorized:
            return "Screen Time access is required first."
        case .recoverySuspended:
            return "Protection is suspended during Emergency Pass recovery. Resume protection first."
        case let .cooldownActive(until):
            return "Active cooldown can’t be bypassed early. It ends at \(until.formatted(date: .omitted, time: .shortened)), or use Emergency Pass in You."
        case let .editDelayRequired(duration, action):
            return "Edit Delay is on: \(action == .delete ? "deleting" : action == .turnOff ? "turning off" : "updating") this cooldown waits \(FlintEditDelayDuration.label(for: duration))."
        case .pendingEditDelayExists:
            return "This cooldown already has a pending Edit Delay change. Cancel it before making another change."
        case let .capacityExceeded(used, limit):
            return "iOS monitor capacity is full (\(used)/\(limit)). Disable or remove another rule first."
        case .ruleNotFound:
            return "That cooldown rule could not be found."
        case .stateUnavailable:
            return "Flint couldn’t read its protection state. Nothing was changed."
        }
    }
}

// MARK: - Delayed Block Public Types (Shortcut API Contract)

public struct FlintDelayedBlockStatus: Equatable, Sendable {
    public let id: UUID
    public let scopeName: String
    public let phase: FlintDelayedBlock.Phase
    public let enteredBlocking: Bool
    public let graceMinutes: Int
    public let blockMinutes: Int
    public let blockStart: Date
    public let blockEnd: Date
    public let needsRepair: Bool

    /// Time alone cannot confirm that the monitor installed the block after grace.
    public var blockingConfirmed: Bool {
        phase.isBlocking && (enteredBlocking || graceMinutes == 0) && !needsRepair
    }

    public init(id: UUID, scopeName: String, phase: FlintDelayedBlock.Phase, graceMinutes: Int,
                blockMinutes: Int, blockStart: Date, blockEnd: Date, needsRepair: Bool, enteredBlocking: Bool = false) {
        self.id = id; self.scopeName = scopeName; self.phase = phase
        self.graceMinutes = graceMinutes; self.blockMinutes = blockMinutes
        self.blockStart = blockStart; self.blockEnd = blockEnd
        self.needsRepair = needsRepair; self.enteredBlocking = enteredBlocking
    }
}

public enum FlintDelayedBlockError: Error, Equatable, LocalizedError, Sendable {
    case invalidGraceMinutes(Int)
    case invalidBlockMinutes(Int)
    case emptySelection
    case tooManyTokens(count: Int, cap: Int)
    case notAuthorized
    case recoverySuspended
    case capacityExceeded(used: Int, limit: Int)
    case registrationFailed
    case stateUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidGraceMinutes:
            return "Choose a grace window between \(FlintDelayedBlock.minGraceMinutes) and \(FlintDelayedBlock.maxGraceMinutes) minutes."
        case .invalidBlockMinutes:
            return "Choose a block duration between \(FlintDelayedBlock.minBlockMinutes) and \(FlintDelayedBlock.maxBlockMinutes) minutes."
        case .emptySelection:
            return "Choose a saved schedule, app group, or selection with at least one app or website first."
        case let .tooManyTokens(count, cap):
            return "Too many selected items (\(count)); iOS limits each shield to \(cap)."
        case .notAuthorized:
            return "Screen Time access is required. Open Flint to grant access."
        case .recoverySuspended:
            return "Protection is paused for Emergency Pass recovery. Resume protection in Flint first."
        case let .capacityExceeded(used, limit):
            return "iOS monitor capacity is full (\(used)/\(limit)). Disable another monitor in Flint first."
        case .registrationFailed:
            return "iOS couldn’t schedule the delayed block. Try again or check Screen Time access in Flint."
        case .stateUnavailable:
            return "Flint couldn’t read its protection state, so nothing was changed. Open Flint to check."
        }
    }
}

public enum FlintDelayedBlockTriggerResult: Equatable, Sendable {
    /// Fresh grace-then-block cycle armed. Never unlocks any existing restriction.
    case started(FlintDelayedBlockStatus)
    /// Already active in grace or lock phase; strict no-op (never extends grace or alters lock).
    case alreadyActive(FlintDelayedBlockStatus)
}

// MARK: - Shared Testable Environment Seam

struct FlintUsageEngineEnvironment {
    var ledger: () -> FlintProtectionLedger?
    var clock: FlintClock
    var rulesEnvironment: FlintRuleReloadEnvironment? = nil
    var wait: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    /// Host creation/enable requires positive approval.
    var isAuthorizedForSetup: () -> Bool
    /// Extension enforcement treats `.notDetermined` as unhydrated rather than revoked; only `.denied` clears.
    var isAuthorizedForEnforcement: () -> Bool
    var registeredActivities: () -> Set<String>
    var hasMonitorEvent: (_ activity: String, _ event: String) -> Bool
    var ensureMonitor: (FlintUsageCooldownRegistration.MonitorSpec, Calendar) -> Bool
    var stopMonitors: (Set<String>) -> Void
    var applyShield: (_ storeName: String, _ selectionData: Data?) -> Bool
    var publishStatus: () -> Void
    var recordHealth: (_ domain: String, _ report: FlintArmingHealth.DomainReport) -> Void

    static var live: Self {
        let isExtension = Bundle.main.bundleURL.pathExtension == "appex"
        return Self(
            ledger: { FlintProtectionLedger.appGroup() },
            clock: .system,
            rulesEnvironment: .live,
            isAuthorizedForSetup: {
                AuthorizationCenter.shared.authorizationStatus.flintAllowsScreenTime
            },
            isAuthorizedForEnforcement: {
                let status = AuthorizationCenter.shared.authorizationStatus
                if isExtension { return status != .denied }
                return status.flintAllowsScreenTime
            },
            registeredActivities: {
                Set(DeviceActivityCenter().activities.map(\.rawValue))
            },
            hasMonitorEvent: { activity, event in
                let center = DeviceActivityCenter()
                let name = DeviceActivityName(activity)
                guard center.activities.contains(name), center.schedule(for: name) != nil else { return false }
                return center.events(for: name)[.init(event)] != nil
            },
            ensureMonitor: { spec, calendar in
                Self.ensureLiveMonitor(spec, calendar: calendar)
            },
            stopMonitors: { names in
                guard !names.isEmpty else { return }
                FlintScheduling.stopMonitoring(Array(names))
            },
            applyShield: { storeName, selectionData in
                Self.applyLiveShield(storeName: storeName, selectionData: selectionData)
            },
            publishStatus: {
                FlintProtectionStatus.publishAfterCommit(writer: isExtension ? .monitor : .host)
            },
            recordHealth: { domain, report in
                guard let group = FlintGroupStore() else { return }
                group.updateArmingHealthDomain(domain, with: report)
            }
        )
    }

    private static func ensureLiveMonitor(_ spec: FlintUsageCooldownRegistration.MonitorSpec, calendar: Calendar) -> Bool {
        let center = DeviceActivityCenter()
        let name = DeviceActivityName(spec.name)
        let schedule = FlintUsageCooldownRegistration.deviceActivitySchedule(for: spec, calendar: calendar)
        guard let events = FlintUsageCooldownRegistration.deviceActivityEvents(for: spec) else { return false }

        func installedReason() -> FlintUsageCooldownTrace.Reason? {
            guard center.activities.contains(name) else { return .missingActivity }
            guard let actual = center.schedule(for: name) else { return .missingSchedule }
            guard FlintActivityDefinition.schedulesMatch(actual, schedule) else { return .scheduleMismatch }
            let observed = center.events(for: name)
            guard observed.count == events.count else { return .eventCount }
            for (key, expected) in events {
                guard let actualEvent = observed[key] else { return .missingEvent }
                let pastMatches: Bool
                if #available(iOS 17.4, *) {
                    pastMatches = actualEvent.includesPastActivity == expected.includesPastActivity
                } else {
                    pastMatches = true
                }
                guard actualEvent.applications == expected.applications
                    && actualEvent.categories == expected.categories
                    && actualEvent.webDomains == expected.webDomains
                    && FlintActivityDefinition.thresholdsMatch(actualEvent.threshold, expected.threshold)
                    && pastMatches else {
                    return .eventMismatch
                }
            }
            return nil
        }
        if installedReason() == nil { return true }
        do {
            try center.startMonitoring(name, during: schedule, events: events)
        } catch {
            FlintUsageCooldownTrace.record(.monitorThrow, activity: spec.name)
            return false
        }
        if let reason = installedReason() {
            FlintUsageCooldownTrace.record(.monitorVerifyFail, activity: spec.name, reason: reason)
            return false
        }
        FlintUsageCooldownTrace.record(.monitorStarted, activity: spec.name)
        return true
    }

    /// Writes ONLY to the dedicated `storeName` (`flint.cd.<id>` or `flint.db`), never touching
    /// any schedule, session, limit, or other rule's store. Verifies readback.
    private static func applyLiveShield(storeName: String, selectionData: Data?) -> Bool {
        let store = ManagedSettingsStore(named: .init(storeName))
        guard let selectionData else {
            store.shield.applications = nil
            store.shield.applicationCategories = nil
            store.shield.webDomains = nil
            store.shield.webDomainCategories = nil
            return store.shield.applications == nil
                && store.shield.applicationCategories == nil
                && store.shield.webDomains == nil
                && store.shield.webDomainCategories == nil
        }
        guard let selection = try? JSONDecoder().decode(FamilyActivitySelection.self, from: selectionData) else {
            return false
        }
        guard FlintShieldLimits.withinCap(selection.applicationTokens.count),
              FlintShieldLimits.withinCap(selection.webDomainTokens.count) else { return false }
        let apps = selection.applicationTokens
        let cats = selection.categoryTokens
        let webs = selection.webDomainTokens
        store.shield.applications = apps.isEmpty ? nil : apps
        store.shield.applicationCategories = cats.isEmpty ? nil : .specific(cats)
        store.shield.webDomains = webs.isEmpty ? nil : webs
        store.shield.webDomainCategories = nil
        let appsMatch = (store.shield.applications ?? []) == apps
        let websMatch = (store.shield.webDomains ?? []) == webs
        let catsMatch: Bool
        if cats.isEmpty {
            catsMatch = store.shield.applicationCategories == nil
        } else if case let .specific(observedCats, except: excepted) = store.shield.applicationCategories {
            catsMatch = observedCats == cats && excepted.isEmpty
        } else {
            catsMatch = false
        }
        return appsMatch && websMatch && catsMatch
    }
}

// MARK: - Usage Cooldown Controller

public final class FlintUsageCooldownController {
    private let env: FlintUsageEngineEnvironment

    public convenience init() { self.init(environment: .live) }
    init(environment: FlintUsageEngineEnvironment) { self.env = environment }

    public static func handles(_ activityName: String) -> Bool {
        activityName.hasPrefix(FlintUsageCooldownRule.activityPrefix)
    }

    /// A missing or unreadable ledger cannot establish that the list is empty.
    public func rulesIfAvailable() -> [FlintUsageCooldownRule]? {
        guard let ledger = env.ledger(), case .success(let state) = ledger.peek(),
              state.usageCooldowns?.hasValidStructure != false else { return nil }
        return state.usageCooldowns?.rules ?? []
    }

    public func rules() -> [FlintUsageCooldownRule] {
        rulesIfAvailable() ?? []
    }

    public func statuses(at date: Date? = nil) -> [FlintUsageCooldownRuleStatus] {
        statuses(for: rules(), at: date)
    }

    /// Project the same rules the caller just read, even if an extension writes meanwhile.
    public func statuses(for rules: [FlintUsageCooldownRule], at date: Date? = nil) -> [FlintUsageCooldownRuleStatus] {
        let now = FlintLedgerInstant(
            wall: date ?? env.clock.now(),
            monotonic: env.clock.monotonic(),
            bootID: env.clock.bootSessionID()
        )
        let authorized = env.isAuthorizedForEnforcement()
        return rules.map { Self.makeStatus(for: $0, at: now, authorized: authorized) }
    }

    public func status(for ruleID: String, at date: Date? = nil) -> FlintUsageCooldownRuleStatus? {
        statuses(at: date).first { $0.id == ruleID }
    }

    public func capacityReport() -> FlintUsageCooldownRegistration.CapacityReport {
        let state = (try? env.ledger()?.peek().get())
        let now = FlintLedgerInstant(clock: env.clock)
        return FlintUsageCooldownRegistration.capacity(
            cooldowns: state?.usageCooldowns ?? FlintUsageCooldownState(),
            delayedBlock: state?.delayedBlock,
            at: now,
            inventory: env.registeredActivities()
        )
    }

    @discardableResult
    public func addRule(
        name: String,
        selection: FamilyActivitySelection,
        usageMinutes: Int,
        cooldownMinutes: Int
    ) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> {
        if let err = validateInputs(selection: selection, usageMinutes: usageMinutes, cooldownMinutes: cooldownMinutes) {
            return .failure(err)
        }
        guard env.isAuthorizedForSetup() else { return .failure(.notAuthorized) }
        guard let encoded = try? JSONEncoder().encode(selection) else { return .failure(.emptySelection) }
        guard let ledger = env.ledger() else { return .failure(.stateUnavailable) }

        // Ensure ledger is initialized before mutating.
        if case .failure = ledger.read() { return .failure(.stateUnavailable) }

        let inventory = env.registeredActivities()
        let txResult = ledger.transaction { state -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> in
            guard state.usageCooldowns?.hasValidStructure != false else { return .failure(.stateUnavailable) }
            let now = FlintLedgerInstant(clock: env.clock)
            guard FlintPassRecoveryGate.evaluate(state, at: now).permitsApplication else {
                return .failure(.recoverySuspended)
            }
            var cooldowns = state.usageCooldowns ?? FlintUsageCooldownState()
            let rule = FlintUsageCooldownRule(
                name: name,
                selectionData: encoded,
                usageMinutes: usageMinutes,
                cooldownMinutes: cooldownMinutes,
                enabled: true,
                now: now
            )
            var candidateState = cooldowns
            candidateState.rules.append(rule)
            guard candidateState.hasValidStructure else { return .failure(.stateUnavailable) }
            let cap = FlintUsageCooldownRegistration.capacity(
                cooldowns: candidateState,
                delayedBlock: state.delayedBlock,
                at: now,
                inventory: inventory
            )
            guard cap.fitsSingleTransition && cap.fitsCurrentUnion else {
                return .failure(.capacityExceeded(used: max(cap.currentUnionCount, cap.unrelatedCount + cap.singleTransitionPeak), limit: cap.limit))
            }
            cooldowns.rules.append(rule)
            state.usageCooldowns = cooldowns
            return .success(rule)
        }
        switch txResult {
        case .failure: return .failure(.stateUnavailable)
        case let .success(.failure(err)): return .failure(err)
        case let .success(.success(rule)):
            _ = reconcile()
            let updated = rules().first(where: { $0.id == rule.id }) ?? rule
            return .success(updated)
        }
    }

    /// Edit impact classification for Usage Cooldowns (§2.3.2):
    ///  - `.weaken` if usageMinutes increases, cooldownMinutes decreases, any app/domain token is
    ///    removed, or categoryTokens / includeEntireCategory changes.
    ///  - `.cosmetic` if only name changed (no selection or timing change).
    ///  - `.strengthen` otherwise.
    public static func editImpact(
        existing: FlintUsageCooldownRule,
        newSelection: FamilyActivitySelection,
        newUsageMinutes: Int,
        newCooldownMinutes: Int
    ) -> FlintEditImpact {
        guard let previous = try? JSONDecoder().decode(FamilyActivitySelection.self, from: existing.selectionData) else {
            return .weaken
        }
        let selectionChanged = previous != newSelection
        let timingChanged = existing.usageMinutes != newUsageMinutes || existing.cooldownMinutes != newCooldownMinutes
        if !selectionChanged && !timingChanged {
            return .cosmetic
        }
        if newUsageMinutes > existing.usageMinutes
            || newCooldownMinutes < existing.cooldownMinutes
            || !previous.applicationTokens.isSubset(of: newSelection.applicationTokens)
            || !previous.webDomainTokens.isSubset(of: newSelection.webDomainTokens)
            || previous.categoryTokens != newSelection.categoryTokens
            || previous.includeEntireCategory != newSelection.includeEntireCategory {
            return .weaken
        }
        return .strengthen
    }

    private func editDelaySeconds(for state: FlintLedgerState, rule: FlintUsageCooldownRule) -> TimeInterval? {
        var configured = false
        if let rulesEnv = env.rulesEnvironment {
            guard let defaults = rulesEnv.defaults, defaults.ruleReadReady else {
                return FlintEditDelayDuration.safetyFallback
            }
            configured = FlintEditDelayStore.hasConfiguredMarker(in: defaults)
        }
        if rule.pendingEditDelay?.isCorrupt == true {
            return FlintEditDelayDuration.safetyFallback
        }
        return FlintEditDelayStore.stateFromLedger(
            state,
            clock: env.clock,
            configuredMarkerPresent: configured
        ).requiredDelaySeconds
    }

    @discardableResult
    public func updateRule(
        id: String,
        name: String,
        selection: FamilyActivitySelection,
        usageMinutes: Int,
        cooldownMinutes: Int,
        origin: FlintRuleMutationOrigin = .background,
        confirmed: Bool = false
    ) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> {
        if let err = validateInputs(selection: selection, usageMinutes: usageMinutes, cooldownMinutes: cooldownMinutes) {
            return .failure(err)
        }
        guard let encoded = try? JSONEncoder().encode(selection) else { return .failure(.emptySelection) }
        guard let ledger = env.ledger() else { return .failure(.stateUnavailable) }

        let txResult = ledger.transaction { state -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> in
            guard state.usageCooldowns?.hasValidStructure != false else { return .failure(.stateUnavailable) }
            let now = FlintLedgerInstant(clock: env.clock)
            guard FlintPassRecoveryGate.evaluate(state, at: now).permitsApplication else {
                return .failure(.recoverySuspended)
            }
            guard var cooldowns = state.usageCooldowns,
                  let idx = cooldowns.rules.firstIndex(where: { $0.id == id }) else {
                return .failure(.ruleNotFound)
            }
            var rule = cooldowns.rules[idx]
            if let until = rule.projectedCooldownEnd(at: now), rule.isActiveCooldown(at: now) {
                return .failure(.cooldownActive(until: until))
            }
            rule.advance(at: now, calendar: env.clock.calendar())
            // Token sets do not have a stable JSON order. A label edit must not restart usage.
            let previous = try? JSONDecoder().decode(FamilyActivitySelection.self, from: rule.selectionData)
            let selectionChanged = previous != selection
            let monitoringChanged = selectionChanged
                || rule.usageMinutes != usageMinutes
                || rule.cooldownMinutes != cooldownMinutes
            let normalizedName = FlintUsageCooldownRule.normalizedName(name)
            let impact = Self.editImpact(
                existing: rule,
                newSelection: selection,
                newUsageMinutes: usageMinutes,
                newCooldownMinutes: cooldownMinutes
            )

            // Cosmetic rename applies immediately and preserves/rebases any pendingEditDelay (§2.3.4).
            if !monitoringChanged {
                rule.name = normalizedName
                if var pending = rule.pendingEditDelay, pending.isValid, pending.action == .edit,
                   let data = pending.snapshot,
                   var snap = try? JSONDecoder().decode(FlintUsageCooldownEditSnapshot.self, from: data) {
                    snap.name = normalizedName
                    if let updatedSnap = try? JSONEncoder().encode(snap) {
                        pending.snapshot = updatedSnap
                        rule.pendingEditDelay = pending
                    }
                }
                cooldowns.rules[idx] = rule
                state.usageCooldowns = cooldowns
                return .success(rule)
            }

            // On an enabled metering cooldown, ANY monitoringChanged edit resets accrued OS usage
            // (`resetMeter`), so Edit Delay gates it unconditionally. On a disabled cooldown,
            // `.strengthen` applies immediately and clears any pendingEditDelay; `.weaken` is delayed.
            let needsEditDelay: Bool
            if let delaySeconds = self.editDelaySeconds(for: state, rule: rule) {
                if rule.enabled {
                    needsEditDelay = true
                } else {
                    needsEditDelay = impact == .weaken
                }
                if needsEditDelay {
                    if let existingPending = rule.pendingEditDelay, !existingPending.isCorrupt {
                        return .failure(.pendingEditDelayExists)
                    }
                    guard origin == .interactive, confirmed else {
                        return .failure(.editDelayRequired(duration: delaySeconds, action: .edit))
                    }
                    let snap = FlintUsageCooldownEditSnapshot(
                        name: normalizedName,
                        selectionData: encoded,
                        usageMinutes: usageMinutes,
                        cooldownMinutes: cooldownMinutes
                    )
                    guard let snapData = try? JSONEncoder().encode(snap) else { return .failure(.stateUnavailable) }
                    rule.pendingEditDelay = FlintPendingEditDelay(
                        action: .edit,
                        baseRevision: 1,
                        snapshot: snapData,
                        fingerprint: "cooldown-edit:\(rule.id):\(usageMinutes):\(cooldownMinutes)",
                        anchor: FlintEditDelayAnchor(duration: delaySeconds, remainingSeconds: delaySeconds, instant: now),
                        status: .countingDown
                    )
                    cooldowns.rules[idx] = rule
                    state.usageCooldowns = cooldowns
                    return .success(rule)
                }
            }

            // Immediate apply (Edit Delay off, or disabled `.strengthen` which also clears pendingEditDelay).
            rule.name = normalizedName
            if selectionChanged { rule.selectionData = encoded }
            rule.usageMinutes = usageMinutes
            rule.cooldownMinutes = cooldownMinutes
            if impact == .strengthen { rule.pendingEditDelay = nil }
            if monitoringChanged && rule.enabled {
                rule.resetMeter(at: now)
            }
            cooldowns.rules[idx] = rule
            state.usageCooldowns = cooldowns
            return .success(rule)
        }
        switch txResult {
        case .failure: return .failure(.stateUnavailable)
        case let .success(.failure(err)): return .failure(err)
        case let .success(.success(rule)):
            _ = reconcile()
            return .success(rules().first(where: { $0.id == rule.id }) ?? rule)
        }
    }

    @discardableResult
    public func setEnabled(
        id: String,
        enabled: Bool,
        origin: FlintRuleMutationOrigin = .background,
        confirmed: Bool = false
    ) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> {
        if enabled && !env.isAuthorizedForSetup() { return .failure(.notAuthorized) }
        guard let ledger = env.ledger() else { return .failure(.stateUnavailable) }
        let inventory = env.registeredActivities()
        let txResult = ledger.transaction { state -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> in
            guard state.usageCooldowns?.hasValidStructure != false else { return .failure(.stateUnavailable) }
            let now = FlintLedgerInstant(clock: env.clock)
            guard FlintPassRecoveryGate.evaluate(state, at: now).permitsApplication else {
                return .failure(.recoverySuspended)
            }
            guard var cooldowns = state.usageCooldowns,
                  let idx = cooldowns.rules.firstIndex(where: { $0.id == id }) else {
                return .failure(.ruleNotFound)
            }
            var rule = cooldowns.rules[idx]
            if !enabled, let until = rule.projectedCooldownEnd(at: now), rule.isActiveCooldown(at: now) {
                return .failure(.cooldownActive(until: until))
            }
            rule.advance(at: now, calendar: env.clock.calendar())
            if enabled && !rule.enabled {
                guard rule.hasValidDurations else { return .failure(.stateUnavailable) }
                rule.enabled = true
                rule.removeAfterCooldown = false
                rule.pendingEditDelay = nil
                rule.resetMeter(at: now)
                var candidate = cooldowns
                candidate.rules[idx] = rule
                let cap = FlintUsageCooldownRegistration.capacity(
                    cooldowns: candidate, delayedBlock: state.delayedBlock, at: now, inventory: inventory
                )
                guard cap.fitsSingleTransition && cap.fitsCurrentUnion else {
                    return .failure(.capacityExceeded(used: max(cap.currentUnionCount, cap.unrelatedCount + cap.singleTransitionPeak), limit: cap.limit))
                }
            } else if !enabled && rule.enabled {
                if let delaySeconds = self.editDelaySeconds(for: state, rule: rule) {
                    if let existingPending = rule.pendingEditDelay, !existingPending.isCorrupt {
                        return .failure(.pendingEditDelayExists)
                    }
                    guard origin == .interactive, confirmed else {
                        return .failure(.editDelayRequired(duration: delaySeconds, action: .turnOff))
                    }
                    rule.pendingEditDelay = FlintPendingEditDelay(
                        action: .turnOff,
                        baseRevision: 1,
                        snapshot: Data("turnOff".utf8),
                        fingerprint: "cooldown-turnOff:\(rule.id)",
                        anchor: FlintEditDelayAnchor(duration: delaySeconds, remainingSeconds: delaySeconds, instant: now),
                        status: .countingDown
                    )
                    cooldowns.rules[idx] = rule
                    state.usageCooldowns = cooldowns
                    return .success(rule)
                }
                rule.displaced.insert(rule.meterActivity)
                rule.enabled = false
                rule.removeAfterCooldown = false
                rule.meterWindowStart = nil
                rule.meterWindowEnd = nil
                rule.usageRegistered = false
                rule.pending = true
            }
            cooldowns.rules[idx] = rule
            state.usageCooldowns = cooldowns
            return .success(rule)
        }
        switch txResult {
        case .failure: return .failure(.stateUnavailable)
        case let .success(.failure(err)): return .failure(err)
        case let .success(.success(rule)):
            _ = reconcile()
            return .success(rules().first(where: { $0.id == rule.id }) ?? rule)
        }
    }

    @discardableResult
    public func deleteRule(
        id: String,
        origin: FlintRuleMutationOrigin = .background,
        confirmed: Bool = false
    ) -> Result<Void, FlintUsageCooldownError> {
        guard let ledger = env.ledger() else { return .failure(.stateUnavailable) }
        typealias Outcome = Result<Void, FlintUsageCooldownError>
        func commit(_ snapshot: FlintRuleDeletionGuard.Snapshot) -> Outcome {
            return (try? ledger.transaction { state -> Outcome in
                guard state.usageCooldowns?.hasValidStructure != false else { return .failure(.stateUnavailable) }
                let calendar = env.clock.calendar()
                let instant = FlintLedgerInstant(clock: env.clock)
                guard FlintPassRecoveryGate.evaluate(state, at: instant).permitsApplication else {
                    return .failure(.recoverySuspended)
                }
                guard var cooldowns = state.usageCooldowns,
                      let idx = cooldowns.rules.firstIndex(where: { $0.id == id }) else { return .failure(.ruleNotFound) }
                switch snapshot.project(state, at: instant, calendar: calendar) {
                case .allowed: break
                case .unavailable: return .failure(.stateUnavailable)
                case let .blocked(items, end, open):
                    return .failure(.deletionBlocked(blockers: items, nextOpportunity: end, hasOpenEnded: open))
                }
                var rule = cooldowns.rules[idx]
                if let delaySeconds = self.editDelaySeconds(for: state, rule: rule) {
                    if let existingPending = rule.pendingEditDelay, !existingPending.isCorrupt {
                        return .failure(.pendingEditDelayExists)
                    }
                    guard origin == .interactive, confirmed else {
                        return .failure(.editDelayRequired(duration: delaySeconds, action: .delete))
                    }
                    rule.pendingEditDelay = FlintPendingEditDelay(
                        action: .delete,
                        baseRevision: 1,
                        snapshot: nil,
                        fingerprint: "cooldown-delete:\(rule.id)",
                        anchor: FlintEditDelayAnchor(duration: delaySeconds, remainingSeconds: delaySeconds, instant: instant),
                        status: .countingDown
                    )
                    cooldowns.rules[idx] = rule
                    state.usageCooldowns = cooldowns
                    return .success(())
                }
                let removed = cooldowns.rules.remove(at: idx)
                cooldowns.retiredActivities.formUnion(removed.ownedNames)
                cooldowns.retiredStores.insert(removed.storeName)
                state.usageCooldowns = cooldowns
                return .success(())
            }.get()) ?? .failure(.stateUnavailable)
        }
        let result: Outcome
        if let rules = env.rulesEnvironment {
            result = FlintRuleStoreLock.withLock(environment: rules) { () -> Outcome in
                guard let defaults = rules.defaults else { return .failure(.stateUnavailable) }
                return FlintSleepPair.access(defaults) { () -> Outcome in
                    guard let snapshot = FlintRuleDeletionGuard.Snapshot.load(rules) else { return .failure(.stateUnavailable) }
                    return commit(snapshot)
                } ?? .failure(.stateUnavailable)
            } ?? .failure(.stateUnavailable)
        } else { result = commit(.init()) }
        if case .success = result { _ = reconcile() }
        return result
    }

    /// Allows scheduling disablement for the end of an active cooldown without EVER bypassing it early.
    /// When Voluntary Edit Delay is armed or unavailable, gates both non-cooling calls and short active
    /// cooldown calls so turn-off never occurs before BOTH any active cooldown AND the full Edit Delay elapse (§2.3.1).
    @discardableResult
    public func queueRemovalAfterCooldown(
        id: String,
        origin: FlintRuleMutationOrigin = .background,
        confirmed: Bool = false
    ) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> {
        guard let ledger = env.ledger() else { return .failure(.stateUnavailable) }
        let txResult = ledger.transaction { state -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> in
            guard state.usageCooldowns?.hasValidStructure != false else { return .failure(.stateUnavailable) }
            let now = FlintLedgerInstant(clock: env.clock)
            guard FlintPassRecoveryGate.evaluate(state, at: now).permitsApplication else {
                return .failure(.recoverySuspended)
            }
            guard var cooldowns = state.usageCooldowns,
                  let idx = cooldowns.rules.firstIndex(where: { $0.id == id }) else {
                return .failure(.ruleNotFound)
            }
            var rule = cooldowns.rules[idx]
            rule.advance(at: now, calendar: env.clock.calendar())
            if let delaySeconds = self.editDelaySeconds(for: state, rule: rule) {
                if let existingPending = rule.pendingEditDelay, !existingPending.isCorrupt {
                    return .failure(.pendingEditDelayExists)
                }
                guard origin == .interactive, confirmed else {
                    return .failure(.editDelayRequired(duration: delaySeconds, action: .turnOff))
                }
                rule.removeAfterCooldown = false
                rule.pendingEditDelay = FlintPendingEditDelay(
                    action: .turnOff,
                    baseRevision: 1,
                    snapshot: Data("turnOff".utf8),
                    fingerprint: "cooldown-turnOff:\(rule.id)",
                    anchor: FlintEditDelayAnchor(duration: delaySeconds, remainingSeconds: delaySeconds, instant: now),
                    status: .countingDown
                )
                cooldowns.rules[idx] = rule
                state.usageCooldowns = cooldowns
                return .success(rule)
            }
            if rule.isActiveCooldown(at: now) {
                rule.removeAfterCooldown = true
            } else {
                rule.displaced.insert(rule.meterActivity)
                rule.enabled = false
                rule.removeAfterCooldown = false
                rule.meterWindowStart = nil
                rule.meterWindowEnd = nil
                rule.usageRegistered = false
                rule.pending = true
            }
            cooldowns.rules[idx] = rule
            state.usageCooldowns = cooldowns
            return .success(rule)
        }
        switch txResult {
        case .failure: return .failure(.stateUnavailable)
        case let .success(.failure(err)): return .failure(err)
        case let .success(.success(rule)):
            _ = reconcile()
            return .success(rules().first(where: { $0.id == rule.id }) ?? rule)
        }
    }

    /// Immediately cancels a pending Edit Delay on a Usage Cooldown rule (ED-INV-7).
    @discardableResult
    public func cancelPendingEditDelay(
        id: String,
        origin: FlintRuleMutationOrigin = .interactive
    ) -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> {
        guard origin == .interactive else {
            return .failure(.editDelayRequired(duration: 0, action: .edit))
        }
        guard let ledger = env.ledger() else { return .failure(.stateUnavailable) }
        let txResult = ledger.transaction { state -> Result<FlintUsageCooldownRule, FlintUsageCooldownError> in
            guard state.usageCooldowns?.hasValidStructure != false else { return .failure(.stateUnavailable) }
            guard var cooldowns = state.usageCooldowns,
                  let idx = cooldowns.rules.firstIndex(where: { $0.id == id }) else {
                return .failure(.ruleNotFound)
            }
            cooldowns.rules[idx].pendingEditDelay = nil
            cooldowns.bumpRevision()
            state.usageCooldowns = cooldowns
            return .success(cooldowns.rules[idx])
        }
        switch txResult {
        case .failure: return .failure(.stateUnavailable)
        case let .success(.failure(err)): return .failure(err)
        case let .success(.success(rule)): return .success(rule)
        }
    }

    /// Host-only commit path for matured Usage Cooldown `.delete` delays (§2.3.5, ED-U15).
    /// Acquires `FlintRuleStoreLock -> FlintSleepPair -> Snapshot.load -> ledger.transaction`
    /// in strict lock order (NEVER called from `reconcile()`). Returns `true` even on veto
    /// (retaining the rule with `.deleteVetoed` so sibling rules remain healthy).
    @discardableResult
    public func commitMaturedHostDeletes(reconcileAfterDelete: Bool = true) -> Bool {
        guard Bundle.main.bundleURL.pathExtension != "appex" else { return true }
        guard let ledger = env.ledger() else { return false }
        let now = FlintLedgerInstant(clock: env.clock)
        guard case let .success(peeked) = ledger.peek(),
              let peekedCooldowns = peeked.usageCooldowns,
              peekedCooldowns.rules.contains(where: { rule in
                  guard let pending = rule.pendingEditDelay, pending.isValid, pending.action == .delete else { return false }
                  return pending.anchor.isMatured(at: now) || pending.status == .readyForHostDelete || pending.status == .deleteVetoed
              }) else {
            return true
        }

        func commitWithSnapshot(_ snapshot: FlintRuleDeletionGuard.Snapshot) -> (ok: Bool, deletedAny: Bool) {
            let calendar = env.clock.calendar()
            let instant = FlintLedgerInstant(clock: env.clock)
            var deletedAny = false
            let tx = ledger.transaction { state -> Bool in
                guard var cooldowns = state.usageCooldowns, cooldowns.hasValidStructure else { return false }
                let maturedIndices = cooldowns.rules.indices.filter { idx in
                    let rule = cooldowns.rules[idx]
                    guard let pending = rule.pendingEditDelay, pending.isValid, pending.action == .delete else { return false }
                    return pending.anchor.isMatured(at: instant) || pending.status == .readyForHostDelete || pending.status == .deleteVetoed
                }
                guard !maturedIndices.isEmpty else { return true }
                let guardState = snapshot.project(state, at: instant, calendar: calendar)
                if guardState == .allowed {
                    for idx in maturedIndices.reversed() {
                        let rule = cooldowns.rules[idx]
                        guard !rule.isActiveCooldown(at: instant) else {
                            cooldowns.rules[idx].pendingEditDelay?.status = .deferredToActiveOccurrence
                            continue
                        }
                        let removed = cooldowns.rules.remove(at: idx)
                        cooldowns.retiredActivities.formUnion(removed.ownedNames)
                        cooldowns.retiredStores.insert(removed.storeName)
                        deletedAny = true
                    }
                    cooldowns.bumpRevision()
                    state.usageCooldowns = cooldowns
                    return true
                }
                // Vetoed or unavailable: retain rule, set .deleteVetoed, return true so siblings stay healthy.
                for idx in maturedIndices {
                    cooldowns.rules[idx].pendingEditDelay?.status = .deleteVetoed
                }
                cooldowns.bumpRevision()
                state.usageCooldowns = cooldowns
                return true
            }
            return ((try? tx.get()) ?? false, deletedAny)
        }

        let outcome: (ok: Bool, deletedAny: Bool)
        if let rules = env.rulesEnvironment {
            outcome = FlintRuleStoreLock.withLock(environment: rules) { () -> (ok: Bool, deletedAny: Bool) in
                guard let defaults = rules.defaults else { return (false, false) }
                return FlintSleepPair.access(defaults) { () -> (ok: Bool, deletedAny: Bool) in
                    guard let snapshot = FlintRuleDeletionGuard.Snapshot.load(rules) else { return (false, false) }
                    return commitWithSnapshot(snapshot)
                } ?? (false, false)
            } ?? (false, false)
        } else {
            outcome = commitWithSnapshot(.init())
        }
        if outcome.deletedAny && reconcileAfterDelete {
            _ = reconcile()
        }
        return outcome.ok
    }

    /// Reconcile all recurring cumulative-use cooldown rules: advance state, verify/heal lost OS
    /// monitors, register replacements before retiring old ones, project per-rule shields with
    /// readback, and stop exact displaced registrations only after commit.
    @discardableResult
    public func reconcile(activity: String? = nil, event: String? = nil,
                          reconcileRemovalGuard: Bool = true) -> FlintArmingHealth.DomainReport {
        defer {
            if reconcileRemovalGuard, let rules = env.rulesEnvironment {
                FlintRuleStoreLock.afterUnlock(environment: rules, rules.reconcileRemovalGuard)
            }
        }
        guard let ledger = env.ledger(), case .success(let initial) = ledger.peek() else {
            let report = FlintArmingHealth.DomainReport(enabled: 0, attempted: 0, armed: 0, failures: [
                .init(activityName: "usageCooldowns", reason: "Protection ledger is unavailable.")
            ], recordUnreadable: true)
            env.recordHealth("usageCooldowns", report)
            return report
        }
        guard let peekedCooldowns = initial.usageCooldowns else {
            let report = FlintArmingHealth.DomainReport(enabled: 0, attempted: 0, armed: 0, failures: [])
            env.recordHealth("usageCooldowns", report)
            return report
        }

        guard peekedCooldowns.ownsRetainedResources else {
            let report = FlintArmingHealth.DomainReport(enabled: peekedCooldowns.enabledRules.count,
                attempted: 0, armed: 0, failures: [
                    .init(activityName: "usageCooldowns", reason: "Saved cooldowns need attention.")
                ], recordUnreadable: true)
            env.recordHealth("usageCooldowns", report)
            return report
        }

        // If a cooldown-end wake callback arrives up to `endSlack` early (DeviceActivity resolves
        // whole seconds), wait out the brief remainder before locking so we neither release early
        // nor miss the one-shot wake boundary.
        if let activity, event == nil,
           let rule = peekedCooldowns.rules.first(where: { $0.meterActivity == activity && $0.enabled && !$0.retired && $0.cooling && $0.hasValidTiming }) {
            let advisoryNow = FlintLedgerInstant(clock: env.clock)
            let remaining = rule.remainingCooldown(at: advisoryNow)
            if remaining > 0, remaining <= FlintTimeIntegrity.endSlack {
                env.wait(remaining + 0.01)
            }
        }

        let calendar = env.clock.calendar()
        var lastShieldWrites: [String: (ruleID: String, data: Data?, verified: Bool)] = [:]
        func unverifiedOrphanStores(in state: FlintUsageCooldownState) -> Set<String> {
            let activeRuleIDs = Set(state.rules.map(\.id))
            return Set(lastShieldWrites.compactMap { storeName, entry in
                guard !activeRuleIDs.contains(entry.ruleID) else { return nil }
                return (entry.verified && entry.data == nil) ? nil : storeName
            })
        }
        enum DesiredCooldownShield: Equatable {
            case preserve, clear, apply(Data)
        }
        func desiredShield(for ruleID: String) -> DesiredCooldownShield {
            guard env.isAuthorizedForEnforcement() else { return .clear }
            let exitNow = FlintLedgerInstant(clock: env.clock)
            guard let latest = try? ledger.peek().get() else { return .preserve }
            let latestGate = FlintPassRecoveryGate.evaluate(latest, at: exitNow)
            guard latestGate != .unavailable else { return .preserve }
            if let latestCooldowns = latest.usageCooldowns, !latestCooldowns.ownsRetainedResources {
                return .preserve
            }
            guard latestGate.permitsApplication,
                  let latestRule = latest.usageCooldowns?.rules.first(where: { $0.id == ruleID }) else {
                return .clear
            }
            guard latestRule.hasValidTiming else { return .preserve }
            let currentInventory = env.registeredActivities()
            guard latestRule.shouldShield(
                at: exitNow,
                enforcing: true,
                wakeReady: currentInventory.contains(latestRule.meterActivity)
            ) else {
                return .clear
            }
            return .apply(latestRule.selectionData)
        }
        // A previous attempt may have landed after another worker removed its rule
        // and completed cleanup. A successful retry only verifies stores it wrote.
        @discardableResult
        func reconcileTouchedShieldsOnExit(excluding handled: Set<String> = []) -> Bool {
            var settled = true
            for storeName in lastShieldWrites.keys.sorted() where !handled.contains(storeName) {
                guard var entry = lastShieldWrites[storeName] else { continue }
                var target = desiredShield(for: entry.ruleID)
                for _ in 0..<2 {
                    let data: Data?
                    guard target != .preserve else { break }
                    switch target {
                    case .preserve, .clear: data = nil
                    case .apply(let selection): data = selection
                    }
                    if entry.verified && entry.data == data { break }
                    entry.verified = env.applyShield(storeName, data)
                    if entry.verified { entry.data = data }
                    target = desiredShield(for: entry.ruleID)
                }
                lastShieldWrites[storeName] = entry
                let matches: Bool
                switch target {
                case .preserve:
                    // Unreadable state or unavailable pass gate cannot verify that the
                    // OS shield matches. Preserve existing shields, mark exit unsettled,
                    // and record a repair/retired-store receipt for recovery.
                    matches = false
                case .clear: matches = entry.verified && entry.data == nil
                case .apply(let selection): matches = entry.verified && entry.data == selection
                }
                guard !matches else { continue }
                settled = false
                // Never perform an OS write under the ledger lock. Save retry intent
                // only for the exact current owner, or the now-orphaned store, and bump
                // revision so an in-flight clear cannot ABA-erase the receipt.
                _ = ledger.transaction { state in
                    var current = state.usageCooldowns ?? FlintUsageCooldownState()
                    guard current.ownsRetainedResources else { return }
                    if let index = current.rules.firstIndex(where: { $0.id == entry.ruleID }) {
                        current.rules[index].needsRepair = true
                        if !current.rules[index].enabled || current.rules[index].retired {
                            current.rules[index].pending = true
                        }
                    } else {
                        current.retiredStores.insert(storeName)
                    }
                    current.bumpRevision()
                    state.usageCooldowns = current
                }
            }
            return settled
        }
        for attempt in 0..<3 {
            // 1. Advance state transactionally.
            let advanced = FlintRemovalGuardSettings.withConsent(defaults: env.rulesEnvironment?.defaults) { consent in
                return ledger.transaction { state -> FlintLedgerState in
                    let now = FlintLedgerInstant(clock: env.clock)
                    guard var cooldowns = state.usageCooldowns, cooldowns.ownsRetainedResources else { return state }
                    let passGate = FlintPassRecoveryGate.evaluate(state, at: now)
                    let beforeAdvance = cooldowns
                    for index in cooldowns.rules.indices {
                        let rule = cooldowns.rules[index]
                        guard rule.hasValidTiming else {
                            // A verified expired owner may enter normal cleanup. A failed
                            // clear remains retryable. Unknown windows stay untouched.
                            if let window = rule.recoveryWindow(at: now), window.remaining <= 0,
                               passGate.permitsApplication {
                                cooldowns.rules[index].retireForCleanup(at: now)
                                cooldowns.rules[index].needsRepair = true
                            }
                            continue
                        }
                        // A single event can expire one cycle and start the next. A
                        // time-zone change on a running cycle must keep its own consent.
                        let wasActive = cooldowns.rules[index].isActiveCooldown(at: now)
                        cooldowns.rules[index].advance(
                            at: now,
                            calendar: calendar,
                            activity: activity,
                            event: attempt == 0 ? event : nil
                        )
                        if !wasActive && cooldowns.rules[index].isActiveCooldown(at: now) {
                            cooldowns.rules[index].allFiniteGuard = consent.finite
                            cooldowns.rules[index].removalGuard = consent.hardcore
                            cooldowns.rules[index].hardcoreGeneration = consent.hardcore ? consent.hardcoreGeneration : nil
                        }
                        // Reconcile pendingEditDelay without FlintRuleDeletionGuard (no silent background deletes, §2.3.5).
                        if var pending = cooldowns.rules[index].pendingEditDelay, pending.isValid {
                            _ = pending.anchor.checkpoint(at: now)
                            if pending.anchor.isMatured(at: now) {
                                if cooldowns.rules[index].isActiveCooldown(at: now) {
                                    pending.status = .deferredToActiveOccurrence
                                    cooldowns.rules[index].pendingEditDelay = pending
                                } else {
                                    switch pending.action {
                                    case .turnOff:
                                        // F4: Never commit matured weakening/disable when pass gate is `.unavailable`.
                                        guard passGate != .unavailable else {
                                            cooldowns.rules[index].pendingEditDelay = pending
                                            break
                                        }
                                        if cooldowns.rules[index].enabled {
                                            cooldowns.rules[index].displaced.insert(cooldowns.rules[index].meterActivity)
                                        }
                                        cooldowns.rules[index].enabled = false
                                        cooldowns.rules[index].removeAfterCooldown = false
                                        cooldowns.rules[index].meterWindowStart = nil
                                        cooldowns.rules[index].meterWindowEnd = nil
                                        cooldowns.rules[index].usageRegistered = false
                                        cooldowns.rules[index].pending = true
                                        cooldowns.rules[index].pendingEditDelay = nil
                                    case .edit:
                                        // F4: Refuse matured `.edit` under `.unavailable` pass gate or with invalid
                                        // snapshot bounds/selection/token cap without mutating the rule or poisoning `hasValidStructure`.
                                        guard passGate != .unavailable,
                                              let data = pending.snapshot,
                                              let snap = try? JSONDecoder().decode(FlintUsageCooldownEditSnapshot.self, from: data),
                                              snap.hasValidBounds,
                                              let selection = try? JSONDecoder().decode(FamilyActivitySelection.self, from: snap.selectionData),
                                              self.validateInputs(
                                                  selection: selection,
                                                  usageMinutes: snap.usageMinutes,
                                                  cooldownMinutes: snap.cooldownMinutes
                                              ) == nil else {
                                            cooldowns.rules[index].pendingEditDelay = pending
                                            break
                                        }
                                        cooldowns.rules[index].name = FlintUsageCooldownRule.normalizedName(snap.name)
                                        cooldowns.rules[index].selectionData = snap.selectionData
                                        cooldowns.rules[index].usageMinutes = snap.usageMinutes
                                        cooldowns.rules[index].cooldownMinutes = snap.cooldownMinutes
                                        if cooldowns.rules[index].enabled {
                                            cooldowns.rules[index].resetMeter(at: now)
                                        }
                                        cooldowns.rules[index].pendingEditDelay = nil
                                    case .delete:
                                        // NEVER silently delete inside reconcile(); mark ready for host commit only.
                                        pending.status = .readyForHostDelete
                                        cooldowns.rules[index].pendingEditDelay = pending
                                    }
                                }
                            } else {
                                if !cooldowns.rules[index].isActiveCooldown(at: now),
                                   pending.status == .deferredToActiveOccurrence {
                                    pending.status = .countingDown
                                }
                                cooldowns.rules[index].pendingEditDelay = pending
                            }
                        }
                    }
                    if cooldowns != beforeAdvance {
                        cooldowns.bumpRevision()
                    }
                    state.usageCooldowns = cooldowns
                    return state
                }
            }
            guard let snapshot = try? advanced.get(), snapshot.usageCooldowns?.ownsRetainedResources != false else {
                let hadTouched = !lastShieldWrites.isEmpty
                reconcileTouchedShieldsOnExit()
                let report = FlintArmingHealth.DomainReport(enabled: 0, attempted: 0, armed: 0, failures: [
                    .init(activityName: "usageCooldowns", reason: "Couldn’t verify cooldown state.")
                ], recordUnreadable: true)
                env.recordHealth("usageCooldowns", report)
                if hadTouched { env.publishStatus() }
                return report
            }

            // Check ownership against the entire record before isolating malformed timers.
            // Compare the full snapshot at every write, including untouched siblings.
            var savedCooldowns = snapshot.usageCooldowns ?? FlintUsageCooldownState()
            var cooldowns = savedCooldowns
            cooldowns.rules.removeAll { !$0.hasValidTiming }
            let isolated = cooldowns.rules.count != savedCooldowns.rules.count
            let now = FlintLedgerInstant(clock: env.clock)
            let gate = FlintPassRecoveryGate.evaluate(snapshot, at: now)
            guard gate != .unavailable else {
                let hadTouched = !lastShieldWrites.isEmpty
                reconcileTouchedShieldsOnExit()
                let report = FlintArmingHealth.DomainReport(enabled: savedCooldowns.enabledRules.count, attempted: 0, armed: 0, failures: [
                    .init(activityName: "usageCooldowns", reason: "Emergency Pass gate unavailable; existing shields preserved.")
                ], recordUnreadable: isolated ? true : nil)
                env.recordHealth("usageCooldowns", report)
                if hadTouched { env.publishStatus() }
                return report
            }

            // Clear any retired stores from deleted rules first.
            var failures: [FlintArmingHealth.Failure] = []
            var clearedStores = Set<String>()
            var committedClearedStores = Set<String>()
            for storeName in cooldowns.retiredStores {
                if env.applyShield(storeName, nil) {
                    clearedStores.insert(storeName)
                    if let entry = lastShieldWrites[storeName] {
                        lastShieldWrites[storeName] = (entry.ruleID, nil, true)
                    }
                } else {
                    if let entry = lastShieldWrites[storeName] {
                        lastShieldWrites[storeName] = (entry.ruleID, nil, false)
                    }
                    failures.append(.init(activityName: "usageCooldowns", reason: "Couldn’t clear a removed cooldown."))
                }
            }

            // Detect revoked authorization truthfully: clear shields and flag enabled rules as needing repair.
            let authorizedForEnforcement = env.isAuthorizedForEnforcement()
            if !authorizedForEnforcement {
                for rule in cooldowns.rules {
                    let cleared = env.applyShield(rule.storeName, nil)
                    lastShieldWrites[rule.storeName] = (rule.id, nil, cleared)
                }
                for (storeName, entry) in lastShieldWrites.sorted(by: { $0.key < $1.key }) where entry.data != nil {
                    let cleared = env.applyShield(storeName, nil)
                    lastShieldWrites[storeName] = (entry.ruleID, nil, cleared)
                }
                guard !env.isAuthorizedForEnforcement() else { continue }
                let marked = ledger.transaction { state -> Bool in
                    guard !env.isAuthorizedForEnforcement(),
                          var current = state.usageCooldowns, current == savedCooldowns else { return false }
                    for idx in current.rules.indices where current.rules[idx].enabled && !current.rules[idx].retired {
                        current.rules[idx].needsRepair = true
                        current.rules[idx].usageRegistered = false
                    }
                    current.bumpRevision()
                    state.usageCooldowns = current
                    return true
                }
                guard (try? marked.get()) == true else { continue }
                if !reconcileTouchedShieldsOnExit() {
                    failures.append(.init(activityName: "usageCooldowns", reason: "Couldn’t verify a previous shield update."))
                }
                var report = FlintArmingHealth.DomainReport(
                    enabled: savedCooldowns.enabledRules.count,
                    attempted: cooldowns.enabledRules.count,
                    armed: 0,
                    failures: failures + savedCooldowns.enabledRules.map {
                        .init(activityName: $0.meterActivity, reason: "Screen Time access was revoked.")
                    },
                    notAuthorized: true, recordUnreadable: isolated ? true : nil
                )
                if case let .suspended(until) = gate { report.suspendedUntil = until }
                env.recordHealth("usageCooldowns", report)
                env.publishStatus()
                return report
            }

            if isolated && cooldowns.rules.isEmpty && cooldowns.retiredStores.isEmpty && cooldowns.retiredActivities.isEmpty {
                let repaired = reconcileTouchedShieldsOnExit()
                var report = FlintArmingHealth.DomainReport(enabled: savedCooldowns.enabledRules.count,
                    attempted: 0, armed: 0, failures: repaired ? [] : [
                        .init(activityName: "usageCooldowns", reason: "Couldn’t verify a previous shield update.")
                    ], observedActivities: [], recordUnreadable: true)
                if case let .suspended(until) = gate { report.suspendedUntil = until }
                env.recordHealth("usageCooldowns", report)
                env.publishStatus()
                return report
            }

            // Detect lost OS counters for previously registered metering rules (e.g., after OS reset or reboot).
            // Guard by exact `(rule.id, rule.generation)` and metering state inside the transaction so a
            // concurrent threshold commit is never clobbered.
            if env.isAuthorizedForSetup() {
                var lostGenerations: [String: UUID] = [:]
                for rule in cooldowns.enabledRules where rule.usageRegistered && !rule.cooling && !rule.pending {
                    if !env.hasMonitorEvent(rule.meterActivity, rule.thresholdEvent) {
                        lostGenerations[rule.id] = rule.generation
                    }
                }
                if !lostGenerations.isEmpty {
                    _ = ledger.transaction { state in
                        guard var cd = state.usageCooldowns, cd == savedCooldowns else { return }
                        let resetNow = FlintLedgerInstant(clock: env.clock)
                        for idx in cd.rules.indices {
                            let current = cd.rules[idx]
                            guard let expectedGen = lostGenerations[current.id],
                                  current.generation == expectedGen,
                                  current.enabled, !current.retired, !current.cooling, !current.pending else { continue }
                            cd.rules[idx].resetMeter(at: resetNow)
                        }
                        if !clearedStores.isEmpty {
                            cd.retiredStores.subtract(clearedStores)
                        }
                        cd.bumpRevision()
                        state.usageCooldowns = cd
                    }
                    continue
                }
            }

            // First retire any already-committed post-verification cleanup activities so slots are freed safely.
            let preInventory = env.registeredActivities()
            let specs = FlintUsageCooldownRegistration.cooldownSpecs(for: cooldowns)
            let desiredNames = Set(specs.map(\.name))
            let pendingOrphans = unverifiedOrphanStores(in: savedCooldowns)
            // A newly cleared store still owns its meter until the clear is committed.
            // At capacity, commit the verified clear inline (without consuming a contention
            // attempt) whenever it actually unblocks a retired activity in `preInventory`.
            if !clearedStores.isEmpty,
               preInventory.union(desiredNames).count > FlintUsageCooldownRegistration.osMonitorLimit {
                let alreadyReleasable = cooldowns.releasableActivities(preservingStores: pendingOrphans)
                let newlyFreeable = cooldowns.releasableActivities(
                    afterClearing: clearedStores,
                    preservingStores: pendingOrphans
                ).subtracting(alreadyReleasable)
                    .intersection(preInventory)
                    .subtracting(desiredNames)
                if !newlyFreeable.isEmpty {
                    let committedClear: FlintUsageCooldownState? = (try? ledger.transaction { state -> FlintUsageCooldownState? in
                        guard var current = state.usageCooldowns, current == savedCooldowns else { return nil }
                        current.retiredStores.subtract(clearedStores)
                        current.bumpRevision()
                        state.usageCooldowns = current
                        return current
                    }.get()) ?? nil
                    guard let committedClear else { continue }
                    committedClearedStores.formUnion(clearedStores)
                    clearedStores.removeAll()
                    savedCooldowns = committedClear
                    cooldowns = committedClear
                    cooldowns.rules.removeAll { !$0.hasValidTiming }
                }
            }
            // Keep every remaining wake for an unconfirmed release or an unreconciled
            // write from an earlier attempt. Recheck the ledger before stopping so a
            // concurrently reinstated receipt is never stripped of its last meter.
            if let latestPre = try? ledger.peek().get(),
               let latestPreCooldowns = latestPre.usageCooldowns,
               latestPreCooldowns == savedCooldowns {
                let clearedRetirements = cooldowns.releasableActivities(preservingStores: pendingOrphans)
                let preCleanup = cooldowns.enabledRules.reduce(into: clearedRetirements) { $0.formUnion($1.cleanup) }
                    .intersection(preInventory)
                    .subtracting(desiredNames)
                if !preCleanup.isEmpty {
                    env.stopMonitors(preCleanup)
                }
            }

            // 2. Ensure desired monitors (1 per enabled rule + 1 shared heartbeat).
            var observedBySpec: Set<String> = []

            for spec in specs {
                if env.ensureMonitor(spec, calendar) {
                    observedBySpec.insert(spec.name)
                } else {
                    failures.append(.init(activityName: spec.name,
                                          reason: "Couldn’t register cooldown monitor with iOS."))
                }
            }

            // A successful start can disappear while the other rules register. A timed
            // shield is safe only while its own wake remains in the final inventory.
            func confirmMonitors(in inventory: Set<String>) {
                for name in observedBySpec.subtracting(inventory).sorted() {
                    failures.append(.init(activityName: name, reason: "iOS lost a cooldown monitor. Check again to retry."))
                }
                observedBySpec.formIntersection(inventory)
            }
            confirmMonitors(in: env.registeredActivities())

            // 3. A pass can start or end without changing any cooldown record. Also reject
            // a plan that crossed a timer boundary, even when no callback arrived. Compare
            // the gate's decision, not a sampled wall deadline that can jitter.
            func matches(_ state: FlintLedgerState, at instant: FlintLedgerInstant) -> Bool {
                guard state.usageCooldowns == savedCooldowns else { return false }
                let current = FlintPassRecoveryGate.evaluate(state, at: instant)
                guard current != .unavailable, current.permitsApplication == gate.permitsApplication else {
                    return false
                }
                return cooldowns.enabledRules.allSatisfy { !$0.cooling || $0.isActiveCooldown(at: instant) }
            }
            let freshNow = FlintLedgerInstant(clock: env.clock)
            guard let fresh = try? ledger.peek().get(), matches(fresh, at: freshNow),
                  env.isAuthorizedForEnforcement() else { continue }

            // 4. Project per-rule shields into `flint.cd.<id>` with readback verification.
            var ruleReady: [String: Bool] = [:]
            var ruleWakeUnavailable: [String: Bool] = [:]
            for rule in cooldowns.rules {
                let monitorReady = observedBySpec.contains(rule.meterActivity)
                let wakeUnavailable = rule.enabled && !rule.retired && rule.cooling && !monitorReady
                ruleWakeUnavailable[rule.id] = wakeUnavailable
                let shouldBlock = rule.shouldShield(
                    at: freshNow,
                    enforcing: gate.permitsApplication,
                    wakeReady: monitorReady
                )
                let shieldOK = env.applyShield(rule.storeName, shouldBlock ? rule.selectionData : nil)
                lastShieldWrites[rule.storeName] = (rule.id, shouldBlock ? rule.selectionData : nil, shieldOK)
                ruleReady[rule.id] = (!rule.enabled || rule.retired) ? shieldOK : (monitorReady && shieldOK)
                if !shieldOK {
                    failures.append(.init(activityName: rule.meterActivity,
                                          reason: "Couldn’t verify the cooldown shield update."))
                }
            }

            // 5. Commit verified state & move exact retired names into `cleanup`.
            let afterInventory = env.registeredActivities()
            let lostDuringWrite = observedBySpec.subtracting(afterInventory)
            if !lostDuringWrite.isEmpty {
                confirmMonitors(in: afterInventory)
                guard let current = try? ledger.peek().get(),
                      matches(current, at: FlintLedgerInstant(clock: env.clock)) else { continue }
                for rule in cooldowns.enabledRules where rule.cooling && lostDuringWrite.contains(rule.meterActivity) {
                    ruleWakeUnavailable[rule.id] = true
                    ruleReady[rule.id] = false
                    let cleared = env.applyShield(rule.storeName, nil)
                    lastShieldWrites[rule.storeName] = (rule.id, nil, cleared)
                    if !cleared {
                        failures.append(.init(activityName: rule.meterActivity,
                                              reason: "Couldn’t clear a cooldown after its wake was lost."))
                    }
                }
            }
            // A late writer may have restored a shield after release, or cleared a
            // newly resumed shield. Retry against the current owner before reporting.
            guard env.isAuthorizedForEnforcement() else { continue }
            var committedState: FlintUsageCooldownState?
            let commitResult = ledger.transaction { state -> FlintUsageCooldownState? in
                guard env.isAuthorizedForEnforcement(),
                      matches(state, at: FlintLedgerInstant(clock: env.clock)),
                      var current = state.usageCooldowns else { return nil }
                let beforeCommit = current
                for idx in current.rules.indices {
                    let rule = current.rules[idx]
                    guard rule.hasValidTiming else { continue }
                    let isObserved = afterInventory.contains(rule.meterActivity) && observedBySpec.contains(rule.meterActivity)
                    current.rules[idx].usageRegistered = rule.enabled && !rule.retired && isObserved
                    current.rules[idx].wakeUnavailable = ruleWakeUnavailable[rule.id] == true
                    current.rules[idx].needsRepair = ruleReady[rule.id] != true || (rule.enabled && !rule.retired && !isObserved)
                    if !rule.enabled || rule.retired {
                        current.rules[idx].pending = ruleReady[rule.id] != true
                    } else if isObserved {
                        current.rules[idx].pending = false
                    }
                    let oldCandidates = current.rules[idx].displaced.intersection(afterInventory)
                        .subtracting(rule.activeNames)
                    if !current.rules[idx].pending {
                        current.rules[idx].cleanup.formUnion(oldCandidates)
                        current.rules[idx].displaced = current.rules[idx].displaced.intersection(afterInventory)
                            .subtracting(current.rules[idx].cleanup)
                    }
                }
                current.retiredStores.subtract(clearedStores)
                current.retiredActivities.formIntersection(afterInventory)
                if current != beforeCommit || !failures.isEmpty {
                    current.bumpRevision()
                }
                state.usageCooldowns = current
                return current
            }
            guard case let .success(saved?) = commitResult else { continue }
            committedState = saved

            // 6. Stop ONLY exact committed displaced/retired registrations.
            if let committedState {
                var verifiedTimers = committedState
                verifiedTimers.rules.removeAll { !$0.hasValidTiming }
                let handled = Set(verifiedTimers.rules.map(\.storeName))
                    .union(clearedStores)
                    .union(committedClearedStores)
                let repaired = reconcileTouchedShieldsOnExit(excluding: handled)
                if !repaired {
                    failures.append(.init(activityName: "usageCooldowns", reason: "Couldn’t verify a previous shield update."))
                }
                // Re-read the ledger after exit shield reconciliation so neither our own
                // failed-clear receipt nor a concurrent worker's reinstated receipt can
                // lose its last surviving wake.
                if let latest = try? ledger.peek().get(),
                   let stopBaseline = latest.usageCooldowns,
                   stopBaseline.ownsRetainedResources {
                    var latestVerified = stopBaseline
                    latestVerified.rules.removeAll { !$0.hasValidTiming }
                    let latestIsolated = latestVerified.rules.count != stopBaseline.rules.count
                    let preservedStores = unverifiedOrphanStores(in: stopBaseline)
                    var toStop = FlintUsageCooldownRegistration.cooldownRetirements(
                        state: verifiedTimers,
                        observed: afterInventory,
                        preservingStores: preservedStores
                    ).intersection(
                        FlintUsageCooldownRegistration.cooldownRetirements(
                            state: latestVerified,
                            observed: afterInventory,
                            preservingStores: preservedStores
                        )
                    )
                    if isolated || latestIsolated || !repaired || !preservedStores.isEmpty {
                        toStop.remove(FlintUsageCooldownRule.heartbeatActivity)
                    }
                    if !toStop.isEmpty {
                        env.stopMonitors(toStop)
                        let finalInventory = env.registeredActivities()
                        _ = ledger.transaction { state in
                            guard var current = state.usageCooldowns, current == stopBaseline else { return }
                            for idx in current.rules.indices where current.rules[idx].hasValidTiming {
                                current.rules[idx].cleanup.formIntersection(finalInventory)
                                current.rules[idx].displaced.formIntersection(finalInventory)
                            }
                            current.retiredActivities.formIntersection(finalInventory)
                            if current != stopBaseline {
                                current.bumpRevision()
                            }
                            state.usageCooldowns = current
                        }
                    }
                }
                let enabledCount = committedState.enabledRules.count
                let armedCount = verifiedTimers.enabledRules.filter { !$0.needsRepair && $0.usageRegistered }.count
                var report = FlintArmingHealth.DomainReport(
                    enabled: enabledCount,
                    attempted: specs.count,
                    armed: armedCount,
                    failures: failures,
                    observedActivities: Array(observedBySpec).sorted(),
                    recordUnreadable: isolated ? true : nil
                )
                if case let .suspended(until) = gate { report.suspendedUntil = until }
                if activity != nil || event != nil || !failures.isEmpty {
                    FlintUsageCooldownTrace.record(
                        .reconcileDone, activity: activity, event: event,
                        armed: armedCount, enabled: enabledCount,
                        cooling: committedState.enabledRules.filter(\.cooling).count, failures: failures.count
                    )
                }
                env.recordHealth("usageCooldowns", report)
                env.publishStatus()
                return report
            }
        }

        reconcileTouchedShieldsOnExit()
        let latestState = try? ledger.peek().get()
        let latestCooldowns = latestState?.usageCooldowns
        let fallbackEnabled: Int
        let fallbackUnreadable: Bool?
        if let latestCooldowns {
            fallbackEnabled = latestCooldowns.enabledRules.count
            fallbackUnreadable = latestCooldowns.hasValidStructure ? nil : true
        } else if latestState == nil {
            fallbackEnabled = 0
            fallbackUnreadable = true
        } else {
            fallbackEnabled = 0
            fallbackUnreadable = nil
        }
        var fallback = FlintArmingHealth.DomainReport(
            enabled: fallbackEnabled,
            attempted: 0,
            armed: 0,
            failures: [
                .init(activityName: "usageCooldowns", reason: "Concurrent updates prevented cooldown reconciliation; retry.")
            ],
            recordUnreadable: fallbackUnreadable
        )
        if let latestState,
           case let .suspended(until) = FlintPassRecoveryGate.evaluate(latestState, at: FlintLedgerInstant(clock: env.clock)) {
            fallback.suspendedUntil = until
        }
        env.recordHealth("usageCooldowns", fallback)
        env.publishStatus()
        return fallback
    }

    private func validateInputs(
        selection: FamilyActivitySelection,
        usageMinutes: Int,
        cooldownMinutes: Int
    ) -> FlintUsageCooldownError? {
        guard (FlintUsageCooldownRule.minUsageMinutes...FlintUsageCooldownRule.maxUsageMinutes).contains(usageMinutes) else {
            return .invalidUsageMinutes(usageMinutes)
        }
        guard (FlintUsageCooldownRule.minCooldownMinutes...FlintUsageCooldownRule.maxCooldownMinutes).contains(cooldownMinutes) else {
            return .invalidCooldownMinutes(cooldownMinutes)
        }
        let hasTargets = !selection.applicationTokens.isEmpty
            || !selection.categoryTokens.isEmpty
            || !selection.webDomainTokens.isEmpty
        guard hasTargets else { return .emptySelection }
        if !FlintShieldLimits.withinCap(selection.applicationTokens.count) {
            return .tooManyTokens(count: selection.applicationTokens.count, cap: FlintShieldLimits.tokenCap)
        }
        if !FlintShieldLimits.withinCap(selection.webDomainTokens.count) {
            return .tooManyTokens(count: selection.webDomainTokens.count, cap: FlintShieldLimits.tokenCap)
        }
        return nil
    }

    private static func makeStatus(for rule: FlintUsageCooldownRule, at now: FlintLedgerInstant, authorized: Bool = true) -> FlintUsageCooldownRuleStatus {
        let end = rule.projectedCooldownEnd(at: now)
        let activeCooling = authorized && rule.isActiveCooldown(at: now)
        let needsRepair = rule.needsRepair || (rule.enabled && (!authorized || rule.pending || rule.wakeUnavailable))
        let message: String
        if !rule.enabled {
            message = "Paused"
        } else if !authorized {
            message = "Screen Time access is off. Re-enable access to protect."
        } else if rule.wakeUnavailable {
            message = "Cooldown paused because iOS couldn’t schedule its wake. Tap Check again to retry."
        } else if rule.needsRepair || rule.pending {
            message = "Monitoring needs repair. Tap Check again to retry."
        } else if activeCooling, let end {
            let suffix = rule.removeAfterCooldown ? " (disables after cooldown)" : ""
            message = "Locked until \(end.formatted(date: .omitted, time: .shortened))\(suffix)"
        } else {
            message = "\(rule.usageMinutes)m use → \(rule.cooldownMinutes)m lock"
        }
        return FlintUsageCooldownRuleStatus(
            id: rule.id,
            name: rule.name,
            usageMinutes: rule.usageMinutes,
            cooldownMinutes: rule.cooldownMinutes,
            enabled: rule.enabled,
            cooling: activeCooling,
            cooldownEnd: activeCooling ? end : nil,
            removeAfterCooldown: rule.removeAfterCooldown,
            needsRepair: needsRepair,
            wakeUnavailable: rule.wakeUnavailable,
            message: message
        )
    }
}

// MARK: - Delayed Block Controller (Grace-then-Block for Shortcuts)

public final class FlintDelayedBlockController {
    public enum CallbackEdge: Equatable, Sendable {
        case start, end, warning
    }

    private let env: FlintUsageEngineEnvironment

    public convenience init() { self.init(environment: .live) }
    init(environment: FlintUsageEngineEnvironment) { self.env = environment }

    public static func handles(_ activityName: String) -> Bool {
        activityName.hasPrefix(FlintDelayedBlock.activityPrefix)
    }

    public func status(at date: Date? = nil) -> FlintDelayedBlockStatus? {
        try? statusResult(at: date).get()
    }

    public func statusResult(at date: Date? = nil) -> Result<FlintDelayedBlockStatus?, FlintDelayedBlockError> {
        guard let state = try? env.ledger()?.peek().get() else { return .failure(.stateUnavailable) }
        guard let block = state.delayedBlock else { return .success(nil) }
        guard block.hasValidStructure else { return .failure(.stateUnavailable) }
        if block.finished { return block.needsRepair ? .failure(.stateUnavailable) : .success(nil) }
        let now = FlintLedgerInstant(
            wall: date ?? env.clock.now(),
            monotonic: env.clock.monotonic(),
            bootID: env.clock.bootSessionID()
        )
        let phase = block.phase(at: now)
        guard phase.isActive else { return .failure(.stateUnavailable) }
        return .success(makeStatus(for: block, phase: phase))
    }

    /// Trigger a generic grace-then-block cycle (default: 3m wall-clock grace → 15m lock).
    ///
    /// Guarantees:
    ///  - Never unlocks or weakens any existing restriction (uses dedicated `flint.db` store).
    ///  - Never extends grace or alters an active lock when retriggered (returns `.alreadyActive`).
    @discardableResult
    public func trigger(
        scopeName: String,
        selection: FamilyActivitySelection,
        graceMinutes: Int = 3,
        blockMinutes: Int = 15
    ) -> Result<FlintDelayedBlockTriggerResult, FlintDelayedBlockError> {
        guard (FlintDelayedBlock.minGraceMinutes...FlintDelayedBlock.maxGraceMinutes).contains(graceMinutes) else {
            return .failure(.invalidGraceMinutes(graceMinutes))
        }
        guard (FlintDelayedBlock.minBlockMinutes...FlintDelayedBlock.maxBlockMinutes).contains(blockMinutes) else {
            return .failure(.invalidBlockMinutes(blockMinutes))
        }
        let hasTargets = !selection.applicationTokens.isEmpty
            || !selection.categoryTokens.isEmpty
            || !selection.webDomainTokens.isEmpty
        guard hasTargets else { return .failure(.emptySelection) }
        if !FlintShieldLimits.withinCap(selection.applicationTokens.count) {
            return .failure(.tooManyTokens(count: selection.applicationTokens.count, cap: FlintShieldLimits.tokenCap))
        }
        if !FlintShieldLimits.withinCap(selection.webDomainTokens.count) {
            return .failure(.tooManyTokens(count: selection.webDomainTokens.count, cap: FlintShieldLimits.tokenCap))
        }
        guard env.isAuthorizedForSetup() else { return .failure(.notAuthorized) }
        guard let encoded = try? JSONEncoder().encode(selection) else { return .failure(.emptySelection) }
        guard let ledger = env.ledger() else { return .failure(.stateUnavailable) }
        guard case .success(let initial) = ledger.read() else { return .failure(.stateUnavailable) }
        if let prior = initial.delayedBlock {
            let checkNow = FlintLedgerInstant(clock: env.clock)
            let expiredDamaged = Self.canRetireExpiredDamaged(prior, at: checkNow)
            guard prior.hasValidStructure || expiredDamaged else { return .failure(.stateUnavailable) }
            if expiredDamaged || (prior.finished ? prior.needsRepair : !prior.phase(at: checkNow).isActive) {
                guard reconcile().failures.isEmpty else { return .failure(.stateUnavailable) }
            }
        }

        let calendar = env.clock.calendar()

        struct PassOperationIdentity: Equatable {
            let lastOperationID: String?
            let recoveryOperationID: String?

            init(_ state: FlintLedgerState) {
                lastOperationID = state.pass.lastOperationID
                recoveryOperationID = state.emergencyRecovery?.operationID
            }
        }

        enum TxOutcome {
            case created(FlintDelayedBlock, PassOperationIdentity)
            case alreadyActive(FlintDelayedBlock, FlintDelayedBlock.Phase)
            case needsReconcile
            case failed(FlintDelayedBlockError)
        }

        func attemptCreateTransaction() -> Result<TxOutcome, FlintLedgerError> {
            let inventory = env.registeredActivities()
            return FlintRemovalGuardSettings.withConsent(defaults: env.rulesEnvironment?.defaults) { consent in
                ledger.transaction { state -> TxOutcome in
                    let now = FlintLedgerInstant(clock: env.clock)
                    guard FlintPassRecoveryGate.evaluate(state, at: now).permitsApplication,
                          state.emergencyRecovery?.needsApplication(isRecovering: false) != true else {
                        return .failed(.recoverySuspended)
                    }
                    guard state.delayedBlock?.hasValidStructure != false,
                          state.usageCooldowns?.hasValidStructure != false else { return .failed(.stateUnavailable) }
                    if let existing = state.delayedBlock {
                        guard !existing.finished || !existing.needsRepair else { return .failed(.stateUnavailable) }
                        let phase = existing.phase(at: now)
                        if phase.isActive {
                            return .alreadyActive(existing, phase)
                        }
                        if !existing.finished {
                            return .needsReconcile
                        }
                    }
                    var candidate = FlintDelayedBlock(
                        scopeName: scopeName,
                        selectionData: encoded,
                        graceMinutes: graceMinutes,
                        blockMinutes: blockMinutes,
                        now: now,
                        calendar: calendar
                    )
                    if let prior = state.delayedBlock {
                        candidate.displaced.formUnion(prior.ownedNames)
                    }
                    // A second caller must not mistake the proposed record for proof of a shield.
                    candidate.needsRepair = true
                    let cap = FlintUsageCooldownRegistration.capacity(
                        cooldowns: state.usageCooldowns ?? FlintUsageCooldownState(),
                        delayedBlock: candidate,
                        at: now,
                        inventory: inventory
                    )
                    guard cap.fitsCurrentUnion else {
                        return .failed(.capacityExceeded(used: cap.currentUnionCount, limit: cap.limit))
                    }
                    let originalPass = PassOperationIdentity(state)
                    candidate.allFiniteGuard = consent.finite
                    candidate.removalGuard = consent.hardcore
                    candidate.hardcoreGeneration = consent.hardcore ? consent.hardcoreGeneration : nil
                    state.delayedBlock = candidate
                    return .created(candidate, originalPass)
                }
            }
        }

        var txResult = attemptCreateTransaction()
        if case .success(.needsReconcile) = txResult {
            // Bounded single retry when a healthy prior block crosses `blockEnd` between the
            // pre-check and `ledger.transaction` (`3B-6`). Corrupt/suspended state never retries.
            guard reconcile().failures.isEmpty else { return .failure(.stateUnavailable) }
            txResult = attemptCreateTransaction()
        }

        switch txResult {
        case .failure, .success(.needsReconcile):
            return .failure(.stateUnavailable)
        case let .success(.failed(err)):
            return .failure(err)
        case let .success(.alreadyActive(existing, phase)):
            // Strict no-op: never extend grace, alter lock, mutate stored state, or write/clear shields on a retry.
            return .success(.alreadyActive(makeStatus(for: existing, phase: phase)))
        case let .success(.created(created, originalPass)):
            var isSuspended = false
            var shieldUnverified = false
            var taintedHealthyCreated = false

            func isConfirmedInterveningPass(in state: FlintLedgerState, at now: FlintLedgerInstant) -> Bool {
                let gate = FlintPassRecoveryGate.evaluate(state, at: now)
                guard gate != .unavailable else { return false }
                return gate.isRecovering || PassOperationIdentity(state) != originalPass
            }
            func needsRecoveryApplication(in state: FlintLedgerState) -> Bool {
                state.emergencyRecovery?.needsApplication(isRecovering: false) == true
            }
            @discardableResult
            func latchInterveningPass(in state: FlintLedgerState, at now: FlintLedgerInstant) -> Bool {
                if isConfirmedInterveningPass(in: state, at: now) {
                    isSuspended = true
                    return true
                }
                return false
            }
            @discardableResult
            func checkInterveningPassNow() -> Bool {
                if isSuspended { return true }
                guard let state = try? ledger.peek().get() else { return false }
                return latchInterveningPass(in: state, at: FlintLedgerInstant(clock: env.clock))
            }
            func applyOutcome(_ outcome: ReconcileOutcome) {
                if outcome.report.suspendedUntil != nil {
                    isSuspended = true
                }
                if outcome.taintedHealthyBlockID == created.id {
                    taintedHealthyCreated = true
                } else if outcome.committedBlockID == created.id,
                          outcome.report.armed == 1,
                          outcome.verifiedShieldWrite,
                          !outcome.exitShieldUnverified,
                          !outcome.shieldWriteFailed {
                    taintedHealthyCreated = false
                }
                if outcome.exitShieldUnverified || outcome.shieldWriteFailed {
                    shieldUnverified = true
                } else if outcome.verifiedShieldWrite {
                    shieldUnverified = false
                }
            }

            enum RetireTxOutcome {
                case retiredByUs
                case alreadySettled(suspended: Bool)
                case needsCleanup(suspended: Bool)
                case damaged
                case unavailable
                case suspended
                case preserveUncertain
                case observeArmed(FlintDelayedBlock, FlintDelayedBlock.Phase)
            }
            enum RetireResult {
                case retired(suspended: Bool)
                case preservedArmed(FlintDelayedBlockStatus)
                case unconfirmed
            }
            func confirmLiveStart(_ block: FlintDelayedBlock, phase: FlintDelayedBlock.Phase) -> FlintDelayedBlockStatus? {
                // Reading the monitor can race with an Emergency Pass on the very first
                // attempt as well as during retirement. Latch any intervening pass even if
                // it already resumed or elapsed by the time we read back the ledger.
                let observed = makeStatus(for: block, phase: phase)
                let latest = try? ledger.peek().get()
                let now = FlintLedgerInstant(clock: env.clock)
                if let latest, latchInterveningPass(in: latest, at: now) { return nil }
                guard !observed.needsRepair, !isSuspended, !shieldUnverified, let latest else { return nil }
                guard FlintPassRecoveryGate.evaluate(latest, at: now).permitsApplication,
                      !needsRecoveryApplication(in: latest),
                      env.isAuthorizedForEnforcement() else { return nil }
                guard let current = latest.delayedBlock,
                      current.id == created.id, current.hasValidStructure,
                      !current.finished, !current.needsRepair,
                      current.activityName == block.activityName,
                      current.selectionData == block.selectionData else { return nil }
                let currentPhase = current.phase(at: now)
                guard currentPhase.isActive else { return nil }
                let confirmed = makeStatus(for: current, phase: currentPhase, monitorObserved: true)
                return confirmed.needsRepair ? nil : confirmed
            }
            func verifiedAcceptedStatus(using outcome: ReconcileOutcome) -> FlintDelayedBlockStatus? {
                if outcome.report.suspendedUntil != nil {
                    isSuspended = true
                    return nil
                }
                guard !isSuspended, !shieldUnverified,
                      let accepted = try? ledger.peek().get() else { return nil }
                let now = FlintLedgerInstant(clock: env.clock)
                if latchInterveningPass(in: accepted, at: now) { return nil }
                guard FlintPassRecoveryGate.evaluate(accepted, at: now).permitsApplication,
                      !needsRecoveryApplication(in: accepted) else { return nil }
                guard let current = accepted.delayedBlock,
                      current.id == created.id, current.hasValidStructure,
                      !current.finished, !current.needsRepair else { return nil }
                let phase = current.phase(at: now)
                guard phase.isActive else { return nil }
                return confirmLiveStart(current, phase: phase)
            }
            func retireCreated(allowPreserveArmed: Bool) -> RetireResult {
                // A newer block shares this store. Only retire the exact start we still own,
                // preserve another caller's verified live arm without monitor work under lock,
                // and treat failed retirement, damaged state, or unverified cleanup as unconfirmed.
                var observedSuspension = isSuspended
                var repairedAfterObserve = false
                for preservePass in 0..<2 {
                    let canPreserve = allowPreserveArmed && preservePass == 0 && !observedSuspension && !shieldUnverified
                    var txOutcome: RetireTxOutcome?
                    for _ in 0..<3 {
                        let tx = ledger.transaction { state -> RetireTxOutcome in
                            let now = FlintLedgerInstant(clock: env.clock)
                            let gate = FlintPassRecoveryGate.evaluate(state, at: now)
                            let passIntervened = isConfirmedInterveningPass(in: state, at: now)
                            let suspendedNow = observedSuspension || passIntervened
                            guard var pending = state.delayedBlock, pending.id == created.id else {
                                if shieldUnverified,
                                   var replacement = state.delayedBlock,
                                   replacement.hasValidStructure,
                                   !replacement.needsRepair {
                                    replacement.needsRepair = true
                                    state.delayedBlock = replacement
                                }
                                return .alreadySettled(suspended: suspendedNow)
                            }
                            guard pending.hasValidStructure else { return .damaged }
                            if pending.finished {
                                if pending.needsRepair {
                                    return .needsCleanup(suspended: suspendedNow)
                                }
                                if shieldUnverified {
                                    pending.needsRepair = true
                                    state.delayedBlock = pending
                                }
                                return .alreadySettled(suspended: suspendedNow)
                            }
                            if gate == .unavailable {
                                if (shieldUnverified || taintedHealthyCreated) && !pending.needsRepair {
                                    pending.needsRepair = true
                                    state.delayedBlock = pending
                                }
                                return .unavailable
                            }
                            let pendingRecoveryApp = needsRecoveryApplication(in: state)
                            if !suspendedNow, (!pending.needsRepair || taintedHealthyCreated), pending.phase(at: now).isActive {
                                if pendingRecoveryApp {
                                    if (shieldUnverified || taintedHealthyCreated) && !pending.needsRepair {
                                        pending.needsRepair = true
                                        state.delayedBlock = pending
                                    }
                                    return .unavailable
                                }
                                if shieldUnverified || taintedHealthyCreated {
                                    // A concurrent worker armed this block, but our own shield touch is unverified
                                    // or cleared its shield on transient loss. Never confirm over an unverified
                                    // or cleared shield and never destroy the live arm.
                                    pending.needsRepair = true
                                    state.delayedBlock = pending
                                    return .preserveUncertain
                                }
                                if canPreserve, gate.permitsApplication {
                                    return .observeArmed(pending, pending.phase(at: now))
                                }
                                // Another worker armed this block after our repair pass; preserve it untouched.
                                return .unavailable
                            }
                            pending.displaced.insert(pending.activityName)
                            pending.finished = true
                            pending.needsRepair = true
                            state.delayedBlock = pending
                            return (suspendedNow || pendingRecoveryApp) ? .suspended : .retiredByUs
                        }
                        if case let .success(value) = tx {
                            txOutcome = value
                            break
                        }
                    }
                    guard let txOutcome else { return .unconfirmed }
                    switch txOutcome {
                    case .damaged, .unavailable, .preserveUncertain:
                        return .unconfirmed
                    case let .alreadySettled(suspended):
                        if suspended {
                            observedSuspension = true
                            isSuspended = true
                        }
                        if shieldUnverified {
                            return .unconfirmed
                        }
                        return .retired(suspended: observedSuspension)
                    case let .observeArmed(armedBlock, armedPhase):
                        if let verified = confirmLiveStart(armedBlock, phase: armedPhase) {
                            return .preservedArmed(verified)
                        }
                        if checkInterveningPassNow() {
                            observedSuspension = true
                            continue
                        }
                        if !repairedAfterObserve {
                            repairedAfterObserve = true
                            let repairOutcome = reconcileInternal()
                            applyOutcome(repairOutcome)
                            if repairOutcome.report.suspendedUntil != nil || checkInterveningPassNow() {
                                observedSuspension = true
                                continue
                            }
                            if let repaired = verifiedAcceptedStatus(using: repairOutcome) {
                                return .preservedArmed(repaired)
                            }
                            if checkInterveningPassNow() {
                                observedSuspension = true
                                continue
                            }
                            if repairOutcome.report.recordUnreadable == true
                                || repairOutcome.gateUnavailable
                                || repairOutcome.exhaustedRetries
                                || shieldUnverified {
                                latchNeedsRepairIfUnverified()
                                return .unconfirmed
                            }
                            let conclusivelyUnviable = repairOutcome.committedBlockID == created.id
                                && repairOutcome.confirmedNonViable
                            let replacedOrFinished: Bool = {
                                guard let latest = try? ledger.peek().get() else { return false }
                                let latestNow = FlintLedgerInstant(clock: env.clock)
                                if latchInterveningPass(in: latest, at: latestNow) {
                                    observedSuspension = true
                                    return true
                                }
                                let latestGate = FlintPassRecoveryGate.evaluate(latest, at: latestNow)
                                guard latestGate != .unavailable, !needsRecoveryApplication(in: latest) else {
                                    return false
                                }
                                guard let current = latest.delayedBlock, current.id == created.id else {
                                    return true
                                }
                                return current.hasValidStructure && (current.finished || !current.phase(at: latestNow).isActive)
                            }()
                            if observedSuspension || conclusivelyUnviable || replacedOrFinished {
                                continue
                            }
                            return .unconfirmed
                        }
                        return .unconfirmed
                    case .suspended:
                        observedSuspension = true
                        isSuspended = true
                        fallthrough
                    case .retiredByUs:
                        return runRetirementCleanup(&observedSuspension)
                    case let .needsCleanup(suspended):
                        if suspended {
                            observedSuspension = true
                            isSuspended = true
                        }
                        return runRetirementCleanup(&observedSuspension)
                    }
                }
                return .unconfirmed
            }

            func latchNeedsRepairIfUnverified() {
                guard shieldUnverified else { return }
                for _ in 0..<3 {
                    let tx = ledger.transaction { state in
                        guard var current = state.delayedBlock,
                              current.hasValidStructure,
                              !current.needsRepair else { return }
                        current.needsRepair = true
                        state.delayedBlock = current
                    }
                    if case .success = tx { break }
                }
            }

            func runRetirementCleanup(_ observedSuspension: inout Bool) -> RetireResult {
                if let peekedState = try? ledger.peek().get() {
                    if latchInterveningPass(in: peekedState, at: FlintLedgerInstant(clock: env.clock)) {
                        observedSuspension = true
                    }
                    if let peeked = peekedState.delayedBlock, peeked.id != created.id {
                        if shieldUnverified {
                            latchNeedsRepairIfUnverified()
                            return .unconfirmed
                        }
                        return .retired(suspended: observedSuspension)
                    }
                }
                let cleanup = reconcileInternal()
                applyOutcome(cleanup)
                if cleanup.report.suspendedUntil != nil || checkInterveningPassNow() {
                    observedSuspension = true
                }
                if cleanup.report.failures.isEmpty && !shieldUnverified {
                    return .retired(suspended: observedSuspension)
                }
                if let afterState = try? ledger.peek().get() {
                    if latchInterveningPass(in: afterState, at: FlintLedgerInstant(clock: env.clock)) {
                        observedSuspension = true
                    }
                    if !shieldUnverified, let after = afterState.delayedBlock {
                        if after.id != created.id || (after.hasValidStructure && after.finished && !after.needsRepair) {
                            return .retired(suspended: observedSuspension)
                        }
                    }
                }
                latchNeedsRepairIfUnverified()
                return .unconfirmed
            }

            var outcome = reconcileInternal()
            applyOutcome(outcome)
            if let status = verifiedAcceptedStatus(using: outcome) {
                return .success(.started(status))
            }
            _ = checkInterveningPassNow()
            if !isSuspended && (outcome.report.armed == 1 || shieldUnverified || outcome.exhaustedRetries) {
                let peekedState = try? ledger.peek().get()
                if let peekedState {
                    _ = latchInterveningPass(in: peekedState, at: FlintLedgerInstant(clock: env.clock))
                }
                let peeked = peekedState?.delayedBlock
                let replacedOrDamaged = peeked.map { $0.id != created.id || !$0.hasValidStructure } ?? false
                if !isSuspended && !replacedOrDamaged {
                    if outcome.exitNonApplyFailure, !taintedHealthyCreated {
                        if peekedState == nil
                            || (peeked?.id == created.id && peeked?.hasValidStructure == true
                                && peeked?.finished == false && peeked?.needsRepair == false) {
                            taintedHealthyCreated = true
                        }
                    }
                    outcome = reconcileInternal()
                    applyOutcome(outcome)
                    if let status = verifiedAcceptedStatus(using: outcome) {
                        return .success(.started(status))
                    }
                    _ = checkInterveningPassNow()
                }
            }
            switch retireCreated(allowPreserveArmed: !isSuspended && !shieldUnverified) {
            case let .preservedArmed(status):
                return .success(.started(status))
            case let .retired(suspended):
                return .failure((isSuspended || suspended) ? .recoverySuspended : .registrationFailed)
            case .unconfirmed:
                return .failure(.stateUnavailable)
            }
        }
    }

    private struct ReconcileOutcome {
        let report: FlintArmingHealth.DomainReport
        let exitShieldUnverified: Bool
        let verifiedShieldWrite: Bool
        let shieldWriteFailed: Bool
        let exhaustedRetries: Bool
        let gateUnavailable: Bool
        let committedBlockID: UUID?
        let confirmedNonViable: Bool
        let taintedHealthyBlockID: UUID?
        let exitNonApplyFailure: Bool
    }

    private static func canRetireExpiredDamaged(_ block: FlintDelayedBlock, at now: FlintLedgerInstant) -> Bool {
        guard !block.hasValidStructure, let window = block.recoveryWindow(at: now) else { return false }
        return window.position >= block.blockEnd
    }

    @discardableResult
    public func reconcile(activity: String? = nil, edge: CallbackEdge? = nil,
                          reconcileRemovalGuard: Bool = true) -> FlintArmingHealth.DomainReport {
        reconcileInternal(activity: activity, edge: edge, reconcileRemovalGuard: reconcileRemovalGuard).report
    }

    private func reconcileInternal(activity: String? = nil, edge: CallbackEdge? = nil,
                                   reconcileRemovalGuard: Bool = true) -> ReconcileOutcome {
        defer {
            if reconcileRemovalGuard, let rules = env.rulesEnvironment {
                FlintRuleStoreLock.afterUnlock(environment: rules, rules.reconcileRemovalGuard)
            }
        }
        guard let ledger = env.ledger(), case .success(let initial) = ledger.peek(),
              initial.delayedBlock.map({ $0.hasValidStructure || Self.canRetireExpiredDamaged($0, at: .init(clock: env.clock)) }) != false else {
            let report = FlintArmingHealth.DomainReport(enabled: 0, attempted: 0, armed: 0, failures: [
                .init(activityName: "delayedBlock", reason: "Protection ledger is unavailable.")
            ], recordUnreadable: true)
            env.recordHealth("delayedBlock", report)
            return ReconcileOutcome(
                report: report,
                exitShieldUnverified: false,
                verifiedShieldWrite: false,
                shieldWriteFailed: false,
                exhaustedRetries: false,
                gateUnavailable: false,
                committedBlockID: nil,
                confirmedNonViable: false,
                taintedHealthyBlockID: nil,
                exitNonApplyFailure: false
            )
        }
        guard let peekedBlock = initial.delayedBlock else {
            let report = FlintArmingHealth.DomainReport(enabled: 0, attempted: 0, armed: 0, failures: [])
            env.recordHealth("delayedBlock", report)
            return ReconcileOutcome(
                report: report,
                exitShieldUnverified: false,
                verifiedShieldWrite: false,
                shieldWriteFailed: false,
                exhaustedRetries: false,
                gateUnavailable: false,
                committedBlockID: nil,
                confirmedNonViable: false,
                taintedHealthyBlockID: nil,
                exitNonApplyFailure: false
            )
        }

        // If a one-shot grace→block (`start`) or block→finished (`end`/`warning`) boundary arrives
        // up to `endSlack` early, wait out the brief remainder before locking so we neither drop
        // the one-shot transition nor release before the logical deadline.
        if peekedBlock.hasValidStructure, !peekedBlock.finished, let activity, activity == peekedBlock.activityName, let edge {
            let advisoryNow = FlintLedgerInstant(clock: env.clock)
            let measured = peekedBlock.effectiveElapsed(at: advisoryNow)
            switch edge {
            case .start:
                let remaining = peekedBlock.graceSeconds - measured.elapsed
                if remaining > 0, remaining <= FlintTimeIntegrity.endSlack {
                    env.wait(remaining + 0.01)
                }
            case .end, .warning:
                let remaining = peekedBlock.totalSeconds - measured.elapsed
                if remaining > 0, remaining <= FlintTimeIntegrity.endSlack {
                    env.wait(remaining + 0.01)
                }
            }
        }

        let calendar = env.clock.calendar()
        var touchedShield = false
        enum DesiredDelayedShield: Equatable {
            case preserve
            case clear
            case unhealthyClear(blockID: UUID?, wasHealthy: Bool)
            case apply(Data)
        }
        func desiredDelayedShield() -> DesiredDelayedShield {
            let authorized = env.isAuthorizedForEnforcement()
            let exitNow = FlintLedgerInstant(clock: env.clock)
            guard let latest = try? ledger.peek().get() else {
                return authorized ? .preserve : .unhealthyClear(blockID: nil, wasHealthy: false)
            }
            let latestGate = FlintPassRecoveryGate.evaluate(latest, at: exitNow)
            guard latestGate != .unavailable else {
                return authorized ? .preserve : .unhealthyClear(blockID: nil, wasHealthy: false)
            }
            guard let latestBlock = latest.delayedBlock else { return .clear }
            guard latestBlock.hasValidStructure else {
                return authorized ? .preserve : .unhealthyClear(blockID: nil, wasHealthy: false)
            }
            guard latestGate.permitsApplication else { return .clear }
            guard latestBlock.shouldShield(at: exitNow, enforcing: true) else { return .clear }
            guard authorized else {
                return .unhealthyClear(blockID: latestBlock.id, wasHealthy: !latestBlock.needsRepair)
            }
            let currentInventory = env.registeredActivities()
            guard currentInventory.contains(latestBlock.activityName) else {
                return .unhealthyClear(blockID: latestBlock.id, wasHealthy: !latestBlock.needsRepair)
            }
            return .apply(latestBlock.selectionData)
        }
        enum ExitShieldResult {
            case untouched, verified, unverified
        }
        struct ExitShieldOutcome {
            let result: ExitShieldResult
            let taintedHealthyBlockID: UUID?
            let exitNonApplyFailure: Bool
        }
        @discardableResult
        func reconcileTouchedShieldOnExit() -> ExitShieldOutcome {
            guard touchedShield else {
                return ExitShieldOutcome(result: .untouched, taintedHealthyBlockID: nil, exitNonApplyFailure: false)
            }
            var settled = false
            var confirmedUnhealthyClear = false
            var unhealthyBlockID: UUID?
            var taintedHealthyBlockID: UUID?
            var sawApplyFailure = false
            var sawNonApplyFailure = false
            exitLoop: for _ in 0..<3 {
                confirmedUnhealthyClear = false
                unhealthyBlockID = nil
                switch desiredDelayedShield() {
                case .preserve:
                    // Unreadable ledger, unavailable pass gate, or damaged block:
                    // never overwrite the shield, and never count preservation as verification.
                    sawNonApplyFailure = true
                    continue exitLoop
                case .clear:
                    // Never rely on an earlier attempt's cached write across intervening clears.
                    guard env.applyShield(FlintDelayedBlock.storeName, nil) else {
                        sawNonApplyFailure = true
                        continue exitLoop
                    }
                    switch desiredDelayedShield() {
                    case .clear:
                        settled = true
                        break exitLoop
                    case let .unhealthyClear(latestID, latestHealthy):
                        sawNonApplyFailure = true
                        confirmedUnhealthyClear = true
                        unhealthyBlockID = latestID
                        if latestHealthy, let latestID {
                            taintedHealthyBlockID = latestID
                        }
                        continue exitLoop
                    case .preserve:
                        sawNonApplyFailure = true
                        continue exitLoop
                    case .apply:
                        continue exitLoop
                    }
                case let .unhealthyClear(blockID, wasHealthy):
                    // Clear an unverified or unauthorized shield safely, but never count
                    // clearing an active enforcing blocking rule as verified.
                    sawNonApplyFailure = true
                    if wasHealthy, let blockID {
                        taintedHealthyBlockID = blockID
                    }
                    guard env.applyShield(FlintDelayedBlock.storeName, nil) else { continue exitLoop }
                    switch desiredDelayedShield() {
                    case .clear:
                        settled = true
                        break exitLoop
                    case let .unhealthyClear(latestID, latestHealthy):
                        confirmedUnhealthyClear = true
                        unhealthyBlockID = latestID
                        if let effectiveID = latestID ?? blockID,
                           latestHealthy || (effectiveID == blockID && wasHealthy) {
                            taintedHealthyBlockID = effectiveID
                        }
                        break exitLoop
                    case .preserve, .apply:
                        continue exitLoop
                    }
                case let .apply(data):
                    // Never rely on an earlier attempt's cached write across intervening clears.
                    guard env.applyShield(FlintDelayedBlock.storeName, data) else {
                        sawApplyFailure = true
                        continue exitLoop
                    }
                    switch desiredDelayedShield() {
                    case let .apply(latestData) where latestData == data:
                        settled = true
                        break exitLoop
                    case .preserve, .clear:
                        sawNonApplyFailure = true
                        continue exitLoop
                    case let .unhealthyClear(latestID, latestHealthy):
                        sawNonApplyFailure = true
                        if latestHealthy, let latestID {
                            taintedHealthyBlockID = latestID
                        }
                        continue exitLoop
                    case .apply:
                        continue exitLoop
                    }
                }
            }
            let exitNonApplyFailure = !settled && (sawNonApplyFailure || !sawApplyFailure)
            if !settled {
                _ = ledger.transaction { state in
                    guard var current = state.delayedBlock, current.hasValidStructure else { return }
                    if confirmedUnhealthyClear {
                        if let unhealthyBlockID {
                            guard current.id == unhealthyBlockID, !current.finished else { return }
                        } else {
                            guard !current.finished else { return }
                        }
                    }
                    if (confirmedUnhealthyClear || exitNonApplyFailure)
                        && !current.finished && !current.needsRepair {
                        taintedHealthyBlockID = current.id
                    }
                    current.needsRepair = true
                    state.delayedBlock = current
                }
            }
            return ExitShieldOutcome(
                result: settled ? .verified : .unverified,
                taintedHealthyBlockID: settled ? nil : taintedHealthyBlockID,
                exitNonApplyFailure: exitNonApplyFailure
            )
        }
        for _ in 0..<3 {
            guard let snapshot = try? ledger.transaction({ state -> FlintLedgerState in
                guard var block = state.delayedBlock else { return state }
                let now = FlintLedgerInstant(clock: env.clock)
                if block.hasValidStructure {
                    block.advance(at: now, calendar: calendar)
                } else if Self.canRetireExpiredDamaged(block, at: now) {
                    // Retain the damaged fields and durable cleanup intent until verified.
                    block.retireForCleanup()
                } else {
                    return state
                }
                state.delayedBlock = block
                return state
            }).get(), snapshot.delayedBlock?.hasValidStructure != false else {
                let hadTouched = touchedShield
                let exitOutcome = reconcileTouchedShieldOnExit()
                let exitOK = exitOutcome.result != .unverified
                var failures: [FlintArmingHealth.Failure] = [
                    .init(activityName: "delayedBlock", reason: "Couldn't save delayed block state.")
                ]
                if !exitOK {
                    failures.append(.init(activityName: "delayedBlock", reason: "Couldn't verify the delayed block shield on exit."))
                }
                let report = FlintArmingHealth.DomainReport(enabled: 0, attempted: 0, armed: 0, failures: failures, recordUnreadable: true)
                env.recordHealth("delayedBlock", report)
                if hadTouched { env.publishStatus() }
                return ReconcileOutcome(
                    report: report,
                    exitShieldUnverified: !exitOK,
                    verifiedShieldWrite: exitOutcome.result == .verified,
                    shieldWriteFailed: false,
                    exhaustedRetries: false,
                    gateUnavailable: false,
                    committedBlockID: nil,
                    confirmedNonViable: false,
                    taintedHealthyBlockID: exitOutcome.taintedHealthyBlockID,
                    exitNonApplyFailure: exitOutcome.exitNonApplyFailure
                )
            }

            guard let block = snapshot.delayedBlock else {
                let hadTouched = touchedShield
                let exitOutcome = reconcileTouchedShieldOnExit()
                let exitOK = exitOutcome.result != .unverified
                let failures: [FlintArmingHealth.Failure] = exitOK ? [] : [
                    .init(activityName: "delayedBlock", reason: "Couldn't verify the delayed block shield on exit.")
                ]
                let report = FlintArmingHealth.DomainReport(enabled: 0, attempted: 0, armed: 0, failures: failures)
                env.recordHealth("delayedBlock", report)
                if hadTouched { env.publishStatus() }
                return ReconcileOutcome(
                    report: report,
                    exitShieldUnverified: !exitOK,
                    verifiedShieldWrite: exitOutcome.result == .verified,
                    shieldWriteFailed: false,
                    exhaustedRetries: false,
                    gateUnavailable: false,
                    committedBlockID: nil,
                    confirmedNonViable: false,
                    taintedHealthyBlockID: exitOutcome.taintedHealthyBlockID,
                    exitNonApplyFailure: exitOutcome.exitNonApplyFailure
                )
            }

            let now = FlintLedgerInstant(clock: env.clock)
            let gate = FlintPassRecoveryGate.evaluate(snapshot, at: now)
            guard gate != .unavailable else {
                let hadTouched = touchedShield
                let exitOutcome = reconcileTouchedShieldOnExit()
                let exitOK = exitOutcome.result != .unverified
                var failures: [FlintArmingHealth.Failure] = [
                    .init(activityName: "delayedBlock", reason: "Emergency Pass gate unavailable.")
                ]
                if !exitOK {
                    failures.append(.init(activityName: "delayedBlock", reason: "Couldn't verify the delayed block shield on exit."))
                }
                let report = FlintArmingHealth.DomainReport(enabled: block.finished ? 0 : 1, attempted: 0, armed: 0, failures: failures)
                env.recordHealth("delayedBlock", report)
                if hadTouched { env.publishStatus() }
                return ReconcileOutcome(
                    report: report,
                    exitShieldUnverified: !exitOK,
                    verifiedShieldWrite: exitOutcome.result == .verified,
                    shieldWriteFailed: false,
                    exhaustedRetries: false,
                    gateUnavailable: true,
                    committedBlockID: nil,
                    confirmedNonViable: false,
                    taintedHealthyBlockID: exitOutcome.taintedHealthyBlockID,
                    exitNonApplyFailure: exitOutcome.exitNonApplyFailure
                )
            }

            let authorized = env.isAuthorizedForEnforcement()
            let active = !block.finished && authorized
            var failures: [FlintArmingHealth.Failure] = []
            func failure(_ reason: String) {
                failures.append(.init(activityName: block.activityName, reason: reason))
            }

            var registered = false
            if active {
                guard let spec = FlintUsageCooldownRegistration.delayedBlockSpec(for: block, at: now) else {
                    // The deadline passed between sampling and registration.
                    continue
                }
                registered = env.ensureMonitor(spec, calendar)
                if !registered { failure("Couldn't register the delayed block timer with iOS.") }
            } else if !block.finished {
                failure("Screen Time access was revoked.")
            }

            // Registration may have taken us past a boundary, a new trigger, or an Emergency
            // Pass. Never apply the stale plan. A suspended pass still needs its end timer.
            func matches(_ state: FlintLedgerState, at instant: FlintLedgerInstant) -> Bool {
                guard state.delayedBlock == block,
                      state.pass.lastOperationID == snapshot.pass.lastOperationID,
                      state.emergencyRecovery?.operationID == snapshot.emergencyRecovery?.operationID else { return false }
                let currentGate = FlintPassRecoveryGate.evaluate(state, at: instant)
                guard currentGate != .unavailable, currentGate.permitsApplication == gate.permitsApplication else {
                    return false
                }
                let phase = block.phase(at: instant)
                return block.finished || (phase.isActive && phase.isBlocking == block.enteredBlocking)
            }
            let before = FlintLedgerInstant(clock: env.clock)
            guard let fresh = try? ledger.peek().get(), matches(fresh, at: before),
                  env.isAuthorizedForEnforcement() == authorized else { continue }
            var monitorOK = registered && env.registeredActivities().contains(block.activityName)
            if registered && !monitorOK { failure("The delayed block timer disappeared before verification.") }
            let shouldShield = monitorOK && block.shouldShield(at: before, enforcing: gate.permitsApplication)
            touchedShield = true
            let verified = env.applyShield(FlintDelayedBlock.storeName, shouldShield ? block.selectionData : nil)
            if !verified {
                failure(shouldShield ? "Couldn't verify the delayed block." : "Couldn't verify the delayed block was cleared.")
            }

            // Keep any last wake-up when a clear failed. Never stop a different generation's
            // monitor, including a timer accepted by a new trigger while we were writing.
            guard let after = try? ledger.peek().get(), matches(after, at: FlintLedgerInstant(clock: env.clock)),
                  env.isAuthorizedForEnforcement() == authorized else { continue }
            var observed = env.registeredActivities()
            if verified && (block.finished || (monitorOK && observed.contains(block.activityName))) {
                let toStop = FlintUsageCooldownRegistration.delayedBlockRetirements(
                    block: block, observed: observed, at: before
                )
                if !toStop.isEmpty {
                    env.stopMonitors(toStop)
                    observed = env.registeredActivities()
                    if !toStop.isDisjoint(with: observed) { failure("An old delayed block timer still needs cleanup.") }
                }
            }

            var fallbackClearFailed = false
            if monitorOK && !observed.contains(block.activityName) {
                monitorOK = false
                failure("The delayed block timer disappeared during verification.")
                if shouldShield {
                    guard let owner = try? ledger.peek().get(), owner.delayedBlock == block else { continue }
                    touchedShield = true
                    if !env.applyShield(FlintDelayedBlock.storeName, nil) {
                        fallbackClearFailed = true
                        failure("Couldn't clear an unverified delayed block.")
                    }
                }
            }

            let persisted = try? ledger.transaction { state -> Bool in
                guard env.isAuthorizedForEnforcement() == authorized,
                      matches(state, at: FlintLedgerInstant(clock: env.clock)) else { return false }
                var current = block
                current.needsRepair = !verified || (!block.finished && !monitorOK)
                    || (block.finished && !failures.isEmpty)
                current.displaced.formIntersection(observed)
                current.cleanup.formIntersection(observed)
                state.delayedBlock = current
                return true
            }.get()
            guard persisted == true else { continue }

            var report = FlintArmingHealth.DomainReport(
                enabled: block.finished ? 0 : 1, attempted: active ? 1 : 0,
                armed: gate.permitsApplication && monitorOK && verified ? 1 : 0, failures: failures,
                observedActivities: monitorOK ? [block.activityName] : []
            )
            if case let .suspended(until) = gate {
                report.suspendedUntil = until
            }
            env.recordHealth("delayedBlock", report)
            env.publishStatus()
            let shieldWriteFailed = !verified || fallbackClearFailed
            return ReconcileOutcome(
                report: report,
                exitShieldUnverified: false,
                verifiedShieldWrite: !shieldWriteFailed,
                shieldWriteFailed: shieldWriteFailed,
                exhaustedRetries: false,
                gateUnavailable: false,
                committedBlockID: block.id,
                confirmedNonViable: block.finished || !authorized || (active && !monitorOK),
                taintedHealthyBlockID: nil,
                exitNonApplyFailure: false
            )
        }

        let exitOutcome = reconcileTouchedShieldOnExit()
        let exitOK = exitOutcome.result != .unverified
        let fallbackEnabled = (try? ledger.peek().get())?.delayedBlock.map { $0.finished ? 0 : 1 }
            ?? (peekedBlock.finished ? 0 : 1)
        var fallbackFailures: [FlintArmingHealth.Failure] = [
            .init(activityName: "delayedBlock", reason: "Concurrent updates prevented delayed block reconciliation.")
        ]
        if !exitOK {
            fallbackFailures.append(.init(activityName: "delayedBlock", reason: "Couldn't verify the delayed block shield on exit."))
        }
        let fallback = FlintArmingHealth.DomainReport(enabled: fallbackEnabled, attempted: 0, armed: 0, failures: fallbackFailures)
        env.recordHealth("delayedBlock", fallback)
        env.publishStatus()
        return ReconcileOutcome(
            report: fallback,
            exitShieldUnverified: !exitOK,
            verifiedShieldWrite: exitOutcome.result == .verified,
            shieldWriteFailed: false,
            exhaustedRetries: true,
            gateUnavailable: false,
            committedBlockID: nil,
            confirmedNonViable: false,
            taintedHealthyBlockID: exitOutcome.taintedHealthyBlockID,
            exitNonApplyFailure: exitOutcome.exitNonApplyFailure
        )
    }

    private func makeStatus(
        for block: FlintDelayedBlock,
        phase: FlintDelayedBlock.Phase,
        monitorObserved: Bool? = nil
    ) -> FlintDelayedBlockStatus {
        let blockStart: Date
        let blockEnd: Date
        switch phase {
        case let .grace(until, end):
            blockStart = until
            blockEnd = end
        case let .blocking(until):
            // After a backward wall-clock jump, logical `until` can fall before the persisted
            // pre-jump `block.blockStart`. Derive an ordered start so `blockEnd > blockStart`
            // holds and callers like `FlintDelayedBlockRunner.effectivePhase` preserve the end time.
            if until <= block.blockStart {
                let derived = until.addingTimeInterval(-block.blockSeconds)
                blockStart = derived < until ? derived : until.addingTimeInterval(-1)
            } else {
                blockStart = block.blockStart
            }
            blockEnd = until
        case .finished:
            blockStart = block.blockStart
            blockEnd = block.blockEnd
        }
        let hasMonitor = monitorObserved ?? env.registeredActivities().contains(block.activityName)
        return FlintDelayedBlockStatus(
            id: block.id,
            scopeName: block.scopeName,
            phase: phase,
            graceMinutes: block.graceMinutes,
            blockMinutes: block.blockMinutes,
            blockStart: blockStart,
            blockEnd: blockEnd,
            needsRepair: block.needsRepair || !env.isAuthorizedForEnforcement() || !hasMonitor,
            enteredBlocking: block.enteredBlocking
        )
    }
}
#endif
