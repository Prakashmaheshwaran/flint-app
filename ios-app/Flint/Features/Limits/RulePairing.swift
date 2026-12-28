import FamilyControls
import FlintCore
import Foundation

/// Pure matching and copy-safety projection for pairing a saved schedule with a saved daily limit.
/// Performs no I/O, storage reads, or mutations; callers rebuild from fresh typed reads before
/// rendering or opening a new independent editor draft.
struct RulePairing: Equatable {
    enum Source: Equatable {
        case schedule(FlintScheduleRule)
        case dailyLimit(FlintLimitRule)
    }

    let matches: [String]?
    let hasCategories: Bool
    let canCreate: Bool

    private let safeCopy: FamilyActivitySelection?

    init(
        source: Source,
        schedules: [FlintScheduleRule]?,
        limits: [FlintLimitRule]?,
        now: Date,
        authorized: Bool
    ) {
        guard let schedules,
              let limits,
              Self.hasUniqueValidIDs(schedules.map(\.id)),
              Self.hasUniqueValidIDs(limits.map(\.id)) else {
            matches = nil
            hasCategories = false
            canCreate = false
            safeCopy = nil
            return
        }

        switch source {
        case let .schedule(rule):
            guard Self.isValidID(rule.id),
                  Self.isValidProtection(rule.protection),
                  schedules.filter({ $0.id == rule.id }) == [rule],
                  limits.allSatisfy({ !$0.enabled || Self.isValidProtection($0.protection) }) else {
                matches = nil
                hasCategories = false
                canCreate = false
                safeCopy = nil
                return
            }

            // Allow-list schedules store kept-open exceptions, never a block list.
            if rule.allowListMode {
                matches = []
                hasCategories = false
                canCreate = false
                safeCopy = nil
                return
            }

            let eligibleLimits = limits.enumerated().filter { $0.element.enabled }
            let matchedNames = eligibleLimits
                .compactMap { item -> (index: Int, limit: FlintLimitRule, overlap: Int)? in
                    let overlap = Self.directOverlapCount(rule.selection, item.element.selection)
                    return overlap > 0 ? (item.offset, item.element, overlap) : nil
                }
                .sorted { lhs, rhs in
                    if lhs.overlap != rhs.overlap { return lhs.overlap > rhs.overlap }
                    if lhs.limit.thresholdMinutes != rhs.limit.thresholdMinutes {
                        return lhs.limit.thresholdMinutes < rhs.limit.thresholdMinutes
                    }
                    return lhs.index < rhs.index
                }
                .map {
                    let name = FlintDisplayText.trimmedName($0.limit.name, fallback: "Daily limit")
                    return $0.limit.protection?.queuedChange == nil ? name : name + " (change pending)"
                }

            let timingValid = rule.oneShot != nil
                ? !Self.isExpiredOrInvalidOneShot(rule, now: now)
                : rule.schedule.isValid
            let selectionValid = FlintSelectionValidation.issue(for: rule.selection, context: .blockList) == nil
            let allowed = authorized
                && matchedNames.isEmpty
                && rule.enabled
                && rule.protection?.queuedChange == nil
                && timingValid
                && selectionValid

            matches = matchedNames
            hasCategories = !rule.selection.categoryTokens.isEmpty
                || eligibleLimits.contains { !$0.element.selection.categoryTokens.isEmpty }
            canCreate = allowed
            safeCopy = allowed ? Self.detachedBlockSelection(from: rule.selection) : nil

        case let .dailyLimit(rule):
            guard Self.isValidID(rule.id),
                  Self.isValidProtection(rule.protection),
                  limits.filter({ $0.id == rule.id }) == [rule],
                  schedules.allSatisfy({ !$0.enabled || Self.isValidProtection($0.protection) }) else {
                matches = nil
                hasCategories = false
                canCreate = false
                safeCopy = nil
                return
            }

            let eligibleSchedules = schedules.enumerated().filter { _, schedule in
                schedule.enabled
                    && !schedule.allowListMode
                    && !Self.isExpiredOrInvalidOneShot(schedule, now: now)
            }
            let matchedNames = eligibleSchedules
                .compactMap { item -> (index: Int, schedule: FlintScheduleRule, active: Bool, overlap: Int)? in
                    let overlap = Self.directOverlapCount(rule.selection, item.element.selection)
                    guard overlap > 0 else { return nil }
                    let active = item.element.currentOccurrence(at: now) != nil
                    return (item.offset, item.element, active, overlap)
                }
                .sorted { lhs, rhs in
                    if lhs.active != rhs.active { return lhs.active }
                    if lhs.overlap != rhs.overlap { return lhs.overlap > rhs.overlap }
                    return lhs.index < rhs.index
                }
                .map {
                    let name = FlintDisplayText.trimmedName($0.schedule.name, fallback: "Schedule")
                    return $0.schedule.protection?.queuedChange == nil ? name : name + " (change pending)"
                }

            let budgetValid = rule.thresholdMinutes >= 0 && rule.thresholdMinutes <= Int.max / 60
            let selectionValid = FlintSelectionValidation.issue(for: rule.selection, context: .blockList) == nil
            let allowed = authorized
                && matchedNames.isEmpty
                && rule.enabled
                && rule.protection?.queuedChange == nil
                && budgetValid
                && selectionValid

            matches = matchedNames
            hasCategories = !rule.selection.categoryTokens.isEmpty
                || eligibleSchedules.contains { !$0.element.selection.categoryTokens.isEmpty }
            canCreate = allowed
            safeCopy = allowed ? Self.detachedBlockSelection(from: rule.selection) : nil
        }
    }

    /// Returns a standalone block-list value copy only when every safety guard passes.
    func copyIfSafe() -> FamilyActivitySelection? {
        guard canCreate else { return nil }
        return safeCopy
    }

    private static func isValidID(_ id: String) -> Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && id.utf8.count <= 100
    }

    private static func hasUniqueValidIDs(_ ids: [String]) -> Bool {
        var seen: Set<String> = []
        seen.reserveCapacity(ids.count)
        for id in ids {
            guard isValidID(id), seen.insert(id).inserted else { return false }
        }
        return true
    }

    private static func isValidProtection(_ protection: FlintRuleProtection?) -> Bool {
        guard let protection else { return true }
        guard protection.contractVersion == 12,
              UUID(uuidString: protection.incarnation) != nil,
              protection.revision > 0,
              protection.revision < Int.max / 2,
              protection.activityRevision > 0,
              protection.activityRevision <= protection.revision,
              TimeZone(identifier: protection.timeZoneID) != nil else {
            return false
        }
        if let occurrence = protection.occurrence, !isValidWindow(occurrence) {
            return false
        }
        if let queued = protection.queuedChange {
            guard queued.baseRevision == protection.revision,
                  isValidWindow(queued.window) else {
                return false
            }
            if let occurrence = protection.occurrence, queued.window.end < occurrence.end {
                return false
            }
        }
        return true
    }

    private static func isValidWindow(_ window: FlintRuleWindow) -> Bool {
        let span = window.end.timeIntervalSince(window.start)
        return span.isFinite && span > 0 && span <= FlintProtectionConstants.maximumOccurrenceDuration
    }

    private static func isExpiredOrInvalidOneShot(_ rule: FlintScheduleRule, now: Date) -> Bool {
        guard let oneShot = rule.oneShot else { return false }
        let span = oneShot.end.timeIntervalSince(oneShot.start)
        guard span.isFinite, span > 0 else { return true }
        return rule.oneShotPhase(at: now)?.isFinished == true
    }

    private static func directOverlapCount(_ lhs: FamilyActivitySelection, _ rhs: FamilyActivitySelection) -> Int {
        lhs.applicationTokens.intersection(rhs.applicationTokens).count
            + lhs.categoryTokens.intersection(rhs.categoryTokens).count
            + lhs.webDomainTokens.intersection(rhs.webDomainTokens).count
    }

    private static func detachedBlockSelection(from selection: FamilyActivitySelection) -> FamilyActivitySelection {
        var copy = FamilyActivitySelection(includeEntireCategory: selection.includeEntireCategory)
        copy.applicationTokens = selection.applicationTokens
        copy.categoryTokens = selection.categoryTokens
        copy.webDomainTokens = selection.webDomainTokens
        return copy
    }
}
