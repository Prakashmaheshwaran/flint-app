import Foundation
#if canImport(FamilyControls)
import FamilyControls
import ManagedSettings

extension FlintProtectionStatus {
    /// Caller-owned model/selection snapshots used only in-process. No Codable conformance,
    /// storage, token derivation or mutable picker lookup crosses the shared DTO boundary.
    public struct CoverageInputs {
        public enum Source: Equatable, Sendable {
            case session, schedules, timeLimits, openLimits, cooldowns, delayedBlock, protection
        }

        public var protection: FlintProtectionStatusBuilder.Inputs
        public internal(set) var unavailableSources: [Source] = []
        public internal(set) var ordinaryBreakEnd: Date?
        var presetSelection: FamilyActivitySelection?
        /// The active session's frozen selection, never the next session's picker selection.
        public var sessionSelection: FamilyActivitySelection?
        public var sessionAllowListMode: Bool
        public var schedules: [FlintScheduleRule]
        public var timeLimits: [FlintLimitRule]
        public var openLimits: [FlintOpenLimitRule]

        public init(protection: FlintProtectionStatusBuilder.Inputs,
                    sessionSelection: FamilyActivitySelection? = nil, sessionAllowListMode: Bool = false,
                    schedules: [FlintScheduleRule] = [], timeLimits: [FlintLimitRule] = [],
                    openLimits: [FlintOpenLimitRule] = []) {
            self.protection = protection
            self.sessionSelection = sessionSelection
            self.sessionAllowListMode = sessionAllowListMode
            self.schedules = schedules
            self.timeLimits = timeLimits
            self.openLimits = openLimits
        }

        public enum SelectionHint: Equatable {
            case chosen(items: Int, includesCategories: Bool)
            case allowList(exceptions: Int)
            case unknown
        }

        /// Counts for on-device explanations. Neither the tokens nor their stable
        /// identifiers belong in the shared status snapshot.
        public func selectionHint(for cause: FlintProtectionStatusSnapshot.Cause) -> SelectionHint {
            guard let (picked, allowing) = selection(for: cause) else { return .unknown }
            let apps = picked.applicationTokens.count
            if allowing { return apps > 0 ? .allowList(exceptions: apps) : .unknown }
            let count = apps + picked.webDomainTokens.count + picked.categoryTokens.count
            return count == 0 ? .unknown : .chosen(items: count, includesCategories: !picked.categoryTokens.isEmpty)
        }

        /// Resolve by domain and identity together. An inactive legacy rule may
        /// use the same ID in another domain. It must never replace this selection.
        fileprivate func selection(for cause: FlintProtectionStatusSnapshot.Cause) -> (FamilyActivitySelection, Bool)? {
            func decoded(_ data: Data?) -> (FamilyActivitySelection, Bool)? {
                guard let data, let picked = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data) else {
                    return nil
                }
                return (picked, false)
            }
            switch cause.kind {
            case .session, .pomodoro:
                guard protection.activeSession?.session.id == cause.id, let sessionSelection else { return nil }
                return (sessionSelection, sessionAllowListMode)
            case .oneShotSchedule where cause.id == FlintDelayedBlock.commitmentID:
                return decoded(protection.delayedBlockSelection)
            case .oneShotSchedule, .recurringSchedule, .sleep:
                let matches = schedules.filter { $0.id == cause.id }
                guard matches.count == 1, let rule = matches.first else { return nil }
                return (rule.selection, rule.allowListMode)
            case .timeLimit:
                if cause.id == InstagramCycle.ruleID { return presetSelection.map { ($0, false) } }
                if FlintUsageCooldownRule.isCooldownCommitment(cause.id) {
                    return decoded(protection.usageCooldownSelections[cause.id])
                }
                let matches = timeLimits.filter { $0.id == cause.id }
                guard matches.count == 1, let rule = matches.first else { return nil }
                return (rule.selection, false)
            case .openLimit:
                let matches = openLimits.filter { $0.id == cause.id }
                guard matches.count == 1, let rule = matches.first else { return nil }
                return (rule.selection, false)
            }
        }

        /// For the in-app list only. Never export these selections in the public
        /// status snapshot or substitute the session picker's next draft.
        public func pickedSelectionsIfAvailable() -> [FamilyActivitySelection]? {
            guard protection.available, !protection.recordUnreadable else { return nil }
            var selections = schedules.map(\.selection) + timeLimits.map(\.selection) + openLimits.map(\.selection)
            if protection.rules.contains(where: { $0.enabled && $0.id == InstagramCycle.ruleID }) {
                guard let presetSelection else { return nil }
                selections.append(presetSelection)
            }
            if let active = protection.activeSession,
               active.session.startedAt <= protection.now,
               active.logicalEnd.map({ $0 > protection.now }) ?? true,
               !active.session.isAllowList && !sessionAllowListMode {
                guard let sessionSelection else { return nil }
                selections.append(sessionSelection)
            }
            var timers = Array(protection.usageCooldownSelections.values)
            if let delayed = protection.delayedBlockSelection,
               protection.rules.contains(where: { $0.id == FlintDelayedBlock.commitmentID && $0.enabled }) {
                timers.append(delayed)
            }
            for data in timers {
                guard let picked = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data),
                      !picked.applicationTokens.isEmpty || !picked.categoryTokens.isEmpty || !picked.webDomainTokens.isEmpty
                else { return nil }
                selections.append(picked)
            }
            return selections
        }
    }

    /// Exact alias of the existing counter-key encoding; no second hashing algorithm.
    public static func targetKey(for token: ApplicationToken) -> String { FlintOpenLimit.key(for: token) }
    public static func targetKey(for token: WebDomainToken) -> String { FlintOpenLimit.key(for: token) }

    /// Pure scope adapter shared by app/detail and shield callers. Opaque categories cannot
    /// prove app membership, so their scope is unknown and contributors reports uncertainty.
    /// Missing frozen selections are unknown too, never replaced with the mutable picker.
    public static func coverageScopes(for inputs: CoverageInputs) -> [String: TargetScope] {
        let snapshot = FlintProtectionStatusBuilder.make(inputs.protection)
        guard snapshot.state != .unavailable else { return [:] }
        func scope(_ selection: FamilyActivitySelection, allowList: Bool = false) -> TargetScope {
            guard selection.categoryTokens.isEmpty else { return .unknown }
            let apps = Set(selection.applicationTokens.map { targetKey(for: $0) })
            if allowList {
                // The production allow-list adapter exempts applications only.
                return .allExcept(apps)
            }
            let sites = Set(selection.webDomainTokens.map { targetKey(for: $0) })
            return .only(apps.union(sites))
        }
        var result = [String: TargetScope]()
        for cause in snapshot.causes {
            // The public API is keyed by ID. Concurrent causes with that ID
            // cannot establish a target match through this map.
            guard result[cause.id] == nil else {
                result[cause.id] = .unknown
                continue
            }
            if cause.kind == .timeLimit, cause.id == InstagramCycle.ruleID, let key = inputs.protection.instagramTarget {
                result[cause.id] = .only([key])
            } else if let (selection, allowing) = inputs.selection(for: cause) {
                result[cause.id] = scope(selection, allowList: allowing)
            } else {
                result[cause.id] = .unknown
            }
        }
        return result
    }
}
#endif
