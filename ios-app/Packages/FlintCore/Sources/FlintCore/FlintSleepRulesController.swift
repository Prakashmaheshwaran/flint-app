import Foundation
#if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
import FamilyControls

/// Sleep is a batch of rule mutations, never a separate way around the rule gate. Config
/// edits are drafts until this returns applied/queued; loading a screen does not re-save them.
public final class FlintSleepRulesController {
    public static let nightID = "sleep.night"
    public static let morningID = "sleep.morning"
    static let key = "flint.sleepConfig"
    // Resolve once per operation. A retained editor must not pin a failed suite
    // or container lookup, or switch stores midway through a locked save.
    private let resolve: () -> FlintRuleReloadEnvironment
    public init() { resolve = { .live } }
    public init(defaults: UserDefaults?) {
        resolve = {
            var env = FlintRuleReloadEnvironment.live
            env.defaults = defaults
            return env
        }
    }
    init(environment: FlintRuleReloadEnvironment) { resolve = { environment } }
    init(resolve: @escaping () -> FlintRuleReloadEnvironment) { self.resolve = resolve }

    /// Only a verified absence of both the config and Sleep windows permits a new draft.
    public func editorSnapshot() -> (config: FlintSleepConfig, rules: [FlintScheduleRule])? {
        let env = resolve()
        return FlintRuleStoreLock.withLock(environment: env) { () -> (FlintSleepConfig, [FlintScheduleRule])? in
            guard let defaults = env.defaults else { return nil }
            return FlintSleepPair.access(defaults, recover: true) { () -> (FlintSleepConfig, [FlintScheduleRule])? in
                guard let all = env.observedRules(FlintScheduleRule.self) else { return nil }
                do {
                    let config = try self.savedConfig(defaults, rules: all, environment: env)
                    return (config ?? .default, all.filter { $0.id == Self.nightID || $0.id == Self.morningID })
                } catch { FlintStorageDiagnostics.note("Sleep configuration validation failed"); return nil }
            } ?? nil
        } ?? nil
    }

    private func savedConfig(_ defaults: UserDefaults, rules: [FlintScheduleRule],
                             environment env: FlintRuleReloadEnvironment) throws -> FlintSleepConfig? {
        let config = try FlintEmergencyPassRuleEffects.sleepConfiguration(from: defaults)
        guard FlintRuleRecovery.available(Self.key + ".original.adr012", defaults: defaults,
                                          directory: env.recoveryDirectory),
              config != nil || (!rules.contains { $0.id.hasPrefix("sleep.") }
                && defaults.ruleObject(Self.key + ".original.adr012") == nil) else {
            throw FlintEmergencyPassError.scopeUnavailable
        }
        return config
    }

    @discardableResult
    public func save(_ draft: FlintSleepConfig, confirmation: FlintRuleConfirmation? = nil,
                     origin: FlintRuleMutationOrigin = .background) -> FlintRuleMutationResult {
        saveWithReceipt(draft, confirmation: confirmation, origin: origin).result
    }

    public static let unconfirmedSave = "Sleep may have been saved. Your draft is here. Reopen Sleep to check before saving again."

    public func saveWithReceipt(_ draft: FlintSleepConfig, confirmation: FlintRuleConfirmation?,
                                origin: FlintRuleMutationOrigin) -> (result: FlintRuleMutationResult, config: FlintSleepConfig?) {
        let env = resolve()
        guard let defaults = env.defaults else { return (.unavailable, nil) }
        var verified: FlintSleepConfig?
        func saveLocked() -> FlintRuleMutationResult {
            guard draft.contractVersion == nil || draft.contractVersion == 12,
                  draft.revision.map({ $0 > 0 }) ?? true else { return .unavailable }
            guard let all = FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules,
                    from: defaults, at: env.clock.now(), recoveryDirectory: env.recoveryDirectory) else { return .unavailable }
            let previous: FlintSleepConfig?
            do { previous = try self.savedConfig(defaults, rules: all, environment: env) }
            catch { return .unavailable }
            // Compare inside both locks, before creating tickets or staging any
            // changes. The placeholder and the first publication both say "1".
            let current = previous.map { FlintSleepConfig.Origin.stored($0.revision) } ?? .absent
            guard draft.origin == current, previous == nil || draft.revision == previous?.revision else {
                return .staleRevision
            }
            guard (previous?.revision ?? 0) < Int.max else { return .unavailable }
            if draft.enabled, draft.sleepAssist != .off, let issue = draft.schedule.issues.first { return .invalid(issue.message) }
            let oldNight = all.first { $0.id == Self.nightID }
            let oldMorning = all.first { $0.id == Self.morningID }
            let legacy = draft.contractVersion == nil
            let nightTier = draft.nightBreakLevel ?? (legacy || oldNight?.enabled == true ? oldNight?.breakLevel : nil)
                ?? (legacy ? (draft.sleepAssist == .fullAssist ? .hardcore : .harder)
                    : (draft.sleepAssist == .fullAssist ? .harder : .easy))
            let morningTier = draft.morningBreakLevel ?? (legacy || oldMorning?.enabled == true ? oldMorning?.breakLevel : nil)
                ?? (legacy ? .hardcore : .harder)
            guard let groups = FlintGroupStore(projectionDefaults: defaults).loadAppGroupsIfAvailable() else { return .unavailable }
            let selected = groups.first { $0.id == draft.allowGroupID }
            let nightWindow = draft.enabled && draft.sleepAssist != .off ? draft.schedule : nil
            let morningWindow = Self.morningWindow(draft)
            if (nightWindow != nil || morningWindow != nil),
               draft.allowGroupID != nil, selected == nil, draft.allowGroupID != previous?.allowGroupID {
                return .staleRevision
            }
            let selection = selected?.selection ?? FamilyActivitySelection()
            var mutations: [FlintRuleArbiter.Mutation<FlintScheduleRule>] = []
            func add(_ id: String, _ old: FlintScheduleRule?, _ window: FlintSchedule?, _ tier: BreakLevel, _ name: String) {
                if let window {
                    let rule = FlintScheduleRule(id: id, name: name, schedule: window, breakLevel: tier,
                        selection: selection, allowListMode: true,
                        protection: old?.protection ?? FlintRuleProtection(timeZoneID: env.clock.calendar().timeZone.identifier))
                    mutations.append(.init(id: id, proposed: rule, action: .edit, expectedRevision: old?.revision ?? 1))
                } else if let old { mutations.append(.init(id: id, proposed: nil, action: .delete, expectedRevision: old.revision)) }
            }
            add(Self.nightID, oldNight, nightWindow, nightTier, "Sleep Mode")
            add(Self.morningID, oldMorning, morningWindow, morningTier, "Morning Assist")
            // R-26: Sleep takes its allowed apps from a saved group, so its refusal says where to
            // choose them. Any save that keeps a window needs them (the arbiter checks each enabled
            // window too). Removing a window is subject to the global deletion veto.
            if mutations.contains(where: { $0.proposed?.enabled == true }),
               env.validateSelection(selection, .allowList) == .emptyAllowList {
                return .invalid(Self.allowedAppsRequired)
            }
            // Defaults govern proposed windows. An inactive window keeps the
            // user's exact choice, including absence, even during legacy migration.
            var saved = draft
            saved.prepareForPublication(revision: (previous?.revision ?? 0) + 1)
            if nightWindow != nil { saved.nightBreakLevel = nightTier }
            if morningWindow != nil { saved.morningBreakLevel = morningTier }
            let context = [String(draft.revision ?? 0), draft.enabled.description, draft.sleepAssist.rawValue,
                draft.morningAssist.rawValue, draft.allowGroupID ?? "none", String(draft.morningAssistMinutes),
                saved.nightBreakLevel?.rawValue ?? "none", saved.morningBreakLevel?.rawValue ?? "none",
                draft.schedule.daysOfWeek.sorted().map(String.init).joined(separator: ",")]
                .joined(separator: "|")
            if previous?.contractVersion == nil, let original = FlintSleepPair.configData(in: defaults) {
                guard FlintRuleRecovery.retain(original, key: Self.key + ".original.adr012",
                    defaults: defaults, directory: env.recoveryDirectory) else { return .unavailable }
            }
            guard let data = try? JSONEncoder().encode(saved) else { return .unavailable }
            let outcome: FlintRuleMutationResult
            if mutations.isEmpty {
                guard env.acceptSave(), Self.persist(data, in: defaults) else { return .unavailable }
                outcome = .applied
            } else {
                outcome = FlintRuleArbiter(environment: env).mutate(mutations, confirmation: confirmation,
                    context: context, origin: origin, sleepData: data)
            }
            guard outcome.didSave else { return outcome }
            // When ANY Sleep Edit Delay (.edit, .turnOff, or .delete) is pending, flint.sleepConfig
            // either stays unchanged (`previous`) or, when a sibling Sleep window was newly created
            // in the same batch, advances by one revision to the reconciled config reflecting only
            // that newly created window while preserving the pending Sleep rule's existing config.
            if case .queued = outcome,
               let latestSchedules = FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules,
                   from: defaults, at: env.clock.now(), migrating: false, recoveryDirectory: env.recoveryDirectory),
               latestSchedules.contains(where: {
                   ($0.id == Self.nightID || $0.id == Self.morningID) && $0.protection?.pendingEditDelay?.deferredSleepData != nil
               }) {
                let createdSiblingSleep = ((oldNight == nil || oldNight?.enabled == false) && nightWindow != nil)
                    || ((oldMorning == nil || oldMorning?.enabled == false) && morningWindow != nil)
                if createdSiblingSleep {
                    guard let persisted = try? FlintEmergencyPassRuleEffects.sleepConfiguration(from: defaults),
                          persisted.revision == (previous?.revision ?? 0) + 1,
                          FlintDesiredRules.matchesSleep(persisted, rules: latestSchedules),
                          FlintSleepPair.verifiesPublished(persisted, in: defaults) else {
                        return .invalid(Self.unconfirmedSave)
                    }
                    verified = persisted
                } else if let previous {
                    guard FlintSleepPair.verifiesPublished(previous, in: defaults) else { return .invalid(Self.unconfirmedSave) }
                    verified = previous
                }
                return outcome
            }
            // The rename already committed. Never roll back protection or
            // automatically retry when only the final observation failed.
            guard FlintSleepPair.verifiesPublished(saved, in: defaults) else { return .invalid(Self.unconfirmedSave) }
            verified = saved
            return outcome
        }
        let result = FlintRuleStoreLock.withLock(environment: env) {
            FlintSleepPair.access(defaults, recover: true, saveLocked) ?? .unavailable
        } ?? .unavailable
        return (result, result.didSave ? verified : nil)
    }

    /// Called under the rule lock, before the arbiter retires any previous registration.
    static func persist(_ data: Data, in defaults: UserDefaults) -> Bool {
        FlintSleepPair.access(defaults) { FlintSleepPair.commit(data, in: defaults) } == true
    }

    public func cancel(confirmation: FlintRuleConfirmation? = nil) {
        guard let confirmation else { return }
        let arbiter = FlintRuleArbiter(environment: resolve())
        _ = arbiter.cancel(FlintScheduleRule.self, id: Self.nightID, confirmation: confirmation)
        _ = arbiter.cancel(FlintScheduleRule.self, id: Self.morningID, confirmation: confirmation)
    }

    /// The Sleep tiers last taken from the saved rules into a draft.
    public struct TierAdoption: Equatable, Sendable {
        public var night: BreakLevel?
        public var morning: BreakLevel?
        public init(night: BreakLevel?, morning: BreakLevel?) { self.night = night; self.morning = morning }
    }

    /// R-27: a Sleep window's tier can be changed in Rules, which doesn't update the saved
    /// Sleep config. A draft takes the tier in force from each enabled window, so a later Sleep
    /// save never reverts it. A window with a queued change has no tier to adopt yet; the draft
    /// keeps its own. With `previous` set (a refresh), a tier the user picked since the last
    /// adoption is kept; nil (opening Sleep or finishing a save) adopts unconditionally.
    public static func adoptingTiersInForce(_ config: FlintSleepConfig, rules: [FlintScheduleRule],
                                            keepingPicksSince previous: TierAdoption? = nil)
        -> (config: FlintSleepConfig, adopted: TierAdoption) {
        func inForce(_ id: String) -> BreakLevel? {
            rules.first { $0.id == id && $0.enabled && $0.protection?.queuedChange == nil && $0.protection?.pendingEditDelay == nil }?.breakLevel
        }
        var draft = config
        var adopted = previous ?? .init(night: nil, morning: nil)
        if previous == nil || draft.nightBreakLevel == previous?.night {
            draft.nightBreakLevel = inForce(nightID) ?? draft.nightBreakLevel
            adopted.night = draft.nightBreakLevel
        }
        if previous == nil || draft.morningBreakLevel == previous?.morning {
            draft.morningBreakLevel = inForce(morningID) ?? draft.morningBreakLevel
            adopted.morning = draft.morningBreakLevel
        }
        return (draft, adopted)
    }

    public static let allowedAppsRequired = FlintSelectionIssue.emptyAllowList.message
        + " Save an app group with them in Block Now, then choose it under Allowed apps."

    private static func morningWindow(_ config: FlintSleepConfig) -> FlintSchedule? {
        guard config.enabled, config.morningAssist == .fullAssist, config.schedule.hasValidEndpoints else { return nil }
        let wake = config.schedule.endMinuteOfDay
        let end = (wake + min(max(config.morningAssistMinutes, FlintSchedule.minimumWindowMinutes), 720)) % FlintSchedule.minutesPerDay
        let days = config.schedule.daysOfWeek
        let shifted = config.sleepAssist != .off && config.schedule.endMinuteOfDay <= config.schedule.startMinuteOfDay
        return .init(daysOfWeek: shifted ? Set(days.map { $0 % 7 + 1 }) : days,
            startHour: wake / 60, startMinute: wake % 60, endHour: end / 60, endMinute: end % 60)
    }
}
#endif
