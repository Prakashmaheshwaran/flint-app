import Foundation
#if canImport(DeviceActivity) && canImport(FamilyControls)
import DeviceActivity
import FamilyControls
#endif

/// Pure registration planner and 20-monitor capacity ledger for recurring cumulative-use cooldowns
/// and delayed grace-then-block timers. Unit-tested without Screen Time.
public enum FlintUsageCooldownRegistration {
    /// Apple's undocumented per-app `DeviceActivityCenter` monitor limit.
    public static let osMonitorLimit = 20

    public struct MonitorSpec: Equatable, Sendable {
        public enum ScheduleKind: Equatable, Sendable {
            /// Repeating all-day schedule (`00:00:00 → 23:59:59`, `repeats: true`).
            case dailyRepeating
            /// Dated one-shot schedule `[start, end)` (`repeats: false`), optional `warningMinutes`.
            case datedOneShot(start: Date, end: Date, warningMinutes: Int?)
        }

        public let name: String
        public let schedule: ScheduleKind
        public let ruleID: String?
        public let selectionData: Data?
        /// Event name → threshold minutes. Empty for wake-only/heartbeat monitors.
        public let eventMinutes: [String: Int]
        /// Optional exact `warningTime` (`minute` and/or `second`) for short `<15m` padded
        /// `.datedOneShot` schedules so sub-minute re-anchored spans don't truncate to `nil`.
        public let warningTime: DateComponents?

        public init(name: String, schedule: ScheduleKind, ruleID: String? = nil,
                    selectionData: Data? = nil, eventMinutes: [String: Int] = [:],
                    warningTime: DateComponents? = nil) {
            self.name = name
            self.schedule = schedule
            self.ruleID = ruleID
            self.selectionData = selectionData
            self.eventMinutes = eventMinutes
            if let warningTime {
                self.warningTime = warningTime
            } else if case let .datedOneShot(_, _, warningMinutes) = schedule,
                      let warningMinutes, warningMinutes > 0 {
                self.warningTime = DateComponents(minute: warningMinutes)
            } else {
                self.warningTime = nil
            }
        }
    }

    public struct CapacityReport: Equatable, Sendable {
        public let limit: Int
        public let unrelatedCount: Int
        public let steadyOwnedCount: Int
        public let singleTransitionPeak: Int
        public let simultaneousAllRulesPeak: Int
        public let currentUnionCount: Int

        public var fitsSteady: Bool { unrelatedCount + steadyOwnedCount <= limit }
        public var fitsSingleTransition: Bool { unrelatedCount + singleTransitionPeak <= limit }
        public var fitsAllSimultaneous: Bool { unrelatedCount + simultaneousAllRulesPeak <= limit }
        public var fitsCurrentUnion: Bool { currentUnionCount <= limit }
    }

    /// Desired monitor specs for all enabled cooldown rules (1 slot/rule + 1 shared repeating heartbeat).
    public static func cooldownSpecs(for state: FlintUsageCooldownState) -> [MonitorSpec] {
        guard state.hasValidStructure else { return [] }
        let enabled = state.enabledRules
        guard !enabled.isEmpty else { return [] }
        var specs: [MonitorSpec] = enabled.map { rule in
            let schedule: MonitorSpec.ScheduleKind
            if let start = rule.meterWindowStart, let end = rule.meterWindowEnd {
                let safeStart = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: start)
                let safeEnd = FlintSessionAutoClearPlan.wholeSecond(
                    atOrAfter: max(end, safeStart.addingTimeInterval(FlintSessionAutoClearPlan.minimumInterval))
                )
                schedule = .datedOneShot(start: safeStart, end: safeEnd, warningMinutes: nil)
            } else {
                schedule = .dailyRepeating
            }
            return MonitorSpec(
                name: rule.meterActivity,
                schedule: schedule,
                ruleID: rule.id,
                selectionData: rule.selectionData,
                eventMinutes: [
                    rule.thresholdEvent: rule.usageMinutes,
                    rule.repairEvent: rule.usageMinutes + 1,
                ]
            )
        }
        // One shared repeating daily heartbeat across ALL cooldown rules (1 slot total) so any
        // dated window whose `intervalDidEnd` was missed while powered off is healed on next use.
        specs.append(MonitorSpec(name: FlintUsageCooldownRule.heartbeatActivity, schedule: .dailyRepeating))
        return specs
    }

    /// Desired monitor spec for an active delayed grace-then-block timer (0 idle, 1 active).
    ///
    /// Anchors directly to `block.blockStart` and `block.blockEnd` in BOTH `.grace` and `.blocking`
    /// so the registered `DeviceActivitySchedule` stays invariant across `intervalDidStart` and
    /// foreground reconciles (preventing re-registration churn or shifting `paddedEnd`).
    public static func delayedBlockSpec(for block: FlintDelayedBlock?, at now: FlintLedgerInstant) -> MonitorSpec? {
        guard let block, block.hasValidStructure, !block.finished else { return nil }
        guard block.phase(at: now).isActive else { return nil }
        let start = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: block.blockStart)
        let span = block.blockEnd.timeIntervalSince(block.blockStart)
        if span >= FlintSessionAutoClearPlan.minimumInterval {
            let end = FlintSessionAutoClearPlan.wholeSecond(atOrAfter: block.blockEnd)
            return MonitorSpec(name: block.activityName,
                               schedule: .datedOneShot(start: start, end: end, warningMinutes: nil))
        }
        let paddedEnd = start.addingTimeInterval(FlintSessionAutoClearPlan.minimumInterval)
        // Round down to whole seconds so the warning never arrives before logical `block.blockEnd`,
        // while avoiding up to 59.9s of release delay on non-whole-minute re-anchored spans.
        let rawLead = paddedEnd.timeIntervalSince(max(start, block.blockEnd))
        let maxLeadSeconds = Int(FlintSessionAutoClearPlan.minimumInterval) - 1
        let leadSeconds = rawLead.isFinite ? min(maxLeadSeconds, max(0, Int(floor(rawLead)))) : 0
        let warningMinutes = leadSeconds / 60
        let warningRemainderSeconds = leadSeconds % 60
        let warningComponents: DateComponents?
        if leadSeconds > 0 {
            if warningRemainderSeconds == 0 {
                warningComponents = DateComponents(minute: warningMinutes)
            } else if warningMinutes == 0 {
                warningComponents = DateComponents(second: warningRemainderSeconds)
            } else {
                warningComponents = DateComponents(minute: warningMinutes, second: warningRemainderSeconds)
            }
        } else {
            warningComponents = nil
        }
        return MonitorSpec(
            name: block.activityName,
            schedule: .datedOneShot(start: start, end: paddedEnd, warningMinutes: warningMinutes > 0 ? warningMinutes : nil),
            warningTime: warningComponents
        )
    }

    /// Compute capacity impact across cooldown rules + delayed block against live OS inventory.
    /// Never assumes unrelated activities can be stopped to make room.
    public static func capacity(
        cooldowns: FlintUsageCooldownState,
        delayedBlock: FlintDelayedBlock?,
        at now: FlintLedgerInstant,
        inventory: Set<String>,
        limit: Int = osMonitorLimit
    ) -> CapacityReport {
        let cdSpecs = cooldownSpecs(for: cooldowns)
        let dbSpec = delayedBlockSpec(for: delayedBlock, at: now)
        let desiredNames = Set(cdSpecs.map(\.name)).union(dbSpec.map { [$0.name] } ?? [])
        let owned = cooldowns.ownedActivities.union(delayedBlock?.ownedNames ?? [])
        let unrelated = inventory.subtracting(owned)
        let enabledRuleCount = cooldowns.enabledRules.count
        let heartbeatCount = enabledRuleCount > 0 ? 1 : 0
        let delayedCount = dbSpec == nil ? 0 : 1
        let steadyOwned = enabledRuleCount + heartbeatCount + delayedCount
        let singlePeak = steadyOwned + (enabledRuleCount > 0 ? 1 : 0)
        let allPeak = steadyOwned + enabledRuleCount
        let currentUnion = inventory.union(desiredNames).count
        return CapacityReport(
            limit: limit,
            unrelatedCount: unrelated.count,
            steadyOwnedCount: steadyOwned,
            singleTransitionPeak: singlePeak,
            simultaneousAllRulesPeak: allPeak,
            currentUnionCount: currentUnion
        )
    }

    /// Exact safe retirement set: stops ONLY owned activities that are no longer desired,
    /// and ONLY when their owning rule's replacement is already verified in `observed`
    /// or its shield release has been verified.
    public static func cooldownRetirements(
        state: FlintUsageCooldownState,
        observed: Set<String>,
        preservingStores: Set<String> = []
    ) -> Set<String> {
        guard state.hasValidStructure else { return [] }
        let desired = Set(cooldownSpecs(for: state).map(\.name))
        var retire = Set<String>()
        retire.formUnion(observed.intersection(state.releasableActivities(preservingStores: preservingStores)).subtracting(desired))
        var awaitingRelease = !state.retiredStores.isEmpty || !preservingStores.isEmpty
        for rule in state.rules {
            let candidates = observed.intersection(rule.ownedNames).subtracting(desired)
            if !rule.enabled || rule.retired {
                if rule.pending || rule.needsRepair {
                    awaitingRelease = true
                    continue
                }
                retire.formUnion(candidates)
            } else if observed.contains(rule.meterActivity) && !rule.pending {
                retire.formUnion(candidates)
            }
        }
        if !awaitingRelease && state.enabledRules.isEmpty && observed.contains(FlintUsageCooldownRule.heartbeatActivity) {
            retire.insert(FlintUsageCooldownRule.heartbeatActivity)
        }
        return retire.filter { $0.hasPrefix(FlintUsageCooldownRule.activityPrefix) }
    }

    public static func delayedBlockRetirements(
        block: FlintDelayedBlock?,
        observed: Set<String>,
        at now: FlintLedgerInstant
    ) -> Set<String> {
        guard let block, block.hasValidStructure else { return [] }
        let desired = delayedBlockSpec(for: block, at: now).map { Set([$0.name]) } ?? []
        let candidates = observed.intersection(block.ownedNames).subtracting(desired)
        if block.finished || desired.isEmpty {
            return candidates
        }
        // Only retire a displaced delayed-block activity once the replacement is observed.
        guard desired.isSubset(of: observed) else { return [] }
        return candidates
    }

    #if canImport(DeviceActivity) && canImport(FamilyControls)
    static func deviceActivitySchedule(for spec: MonitorSpec, calendar: Calendar) -> DeviceActivitySchedule {
        switch spec.schedule {
        case .dailyRepeating:
            return DeviceActivitySchedule(
                intervalStart: DateComponents(hour: 0, minute: 0, second: 0),
                intervalEnd: DateComponents(hour: 23, minute: 59, second: 59),
                repeats: true
            )
        case let .datedOneShot(start, end, warningMinutes):
            let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            let warning = spec.warningTime ?? warningMinutes.flatMap { $0 > 0 ? DateComponents(minute: $0) : nil }
            var utcGregorian = Calendar(identifier: .gregorian)
            let gmt = TimeZone(secondsFromGMT: 0)!
            utcGregorian.timeZone = gmt
            var startComponents = utcGregorian.dateComponents(fields, from: start)
            var endComponents = utcGregorian.dateComponents(fields, from: end)
            startComponents.calendar = utcGregorian
            endComponents.calendar = utcGregorian
            startComponents.timeZone = gmt
            endComponents.timeZone = gmt
            return DeviceActivitySchedule(
                intervalStart: startComponents,
                intervalEnd: endComponents,
                repeats: false,
                warningTime: warning
            )
        }
    }

    static func deviceActivityEvents(for spec: MonitorSpec, useLegacyInitializer: Bool = false) -> [DeviceActivityEvent.Name: DeviceActivityEvent]? {
        guard !spec.eventMinutes.isEmpty else { return [:] }
        guard let data = spec.selectionData,
              let selection = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data) else {
            return nil
        }
        // Since iOS 17.4 we can explicitly exclude prior use from a repeating interval.
        // Older systems can meter a fresh dated cycle, never an ambiguous all-day interval.
        let dated: Bool
        switch spec.schedule {
        case let .datedOneShot(start, end, _):
            guard start < end else { return nil }
            dated = true
        case .dailyRepeating: dated = false
        }
        var result: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]
        for (eventName, minutes) in spec.eventMinutes {
            guard minutes > 0 else { return nil }
            let threshold = DateComponents(minute: minutes)
            if #available(iOS 17.4, *), !useLegacyInitializer {
                result[.init(eventName)] = DeviceActivityEvent(
                    applications: selection.applicationTokens, categories: selection.categoryTokens,
                    webDomains: selection.webDomainTokens, threshold: threshold, includesPastActivity: dated)
            } else {
                guard dated else { return nil }
                result[.init(eventName)] = DeviceActivityEvent(
                    applications: selection.applicationTokens, categories: selection.categoryTokens,
                    webDomains: selection.webDomainTokens, threshold: threshold)
            }
        }
        return result
    }
    #endif
}
