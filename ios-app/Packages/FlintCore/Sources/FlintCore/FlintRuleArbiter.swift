import Foundation
import CryptoKit
#if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
import FamilyControls
import DeviceActivity

/// Commit-time authority for every rule mutation. Host editors and monitor/foreground queue
/// recovery share this lock, strict domain reader and revision checks (ADR-012 §2/8).
final class FlintRuleArbiter {
    struct Mutation<Rule: FlintGatedRule> {
        let id: String
        var proposed: Rule?
        let action: FlintQueuedRuleChange.Action
        let expectedRevision: Int
        var creating = false
        var expectedIncarnation: String? = nil
    }
    private let env: FlintRuleReloadEnvironment
    init(environment: FlintRuleReloadEnvironment) { env = environment }

    func upsert<Rule: FlintGatedRule>(_ rule: Rule, confirmation: FlintRuleConfirmation? = nil,
                                     creating: Bool = false, origin: FlintRuleMutationOrigin = .interactive) -> FlintRuleMutationResult {
        mutate([Mutation(id: rule.id, proposed: rule, action: .edit,
                         expectedRevision: rule.revision, creating: creating)], confirmation: confirmation, origin: origin)
    }

    func delete<Rule: FlintGatedRule>(_ type: Rule.Type, id: String, revision: Int,
                                     confirmation: FlintRuleConfirmation?, origin: FlintRuleMutationOrigin = .interactive) -> FlintRuleMutationResult {
        mutate([Mutation<Rule>(id: id, proposed: nil, action: .delete,
            expectedRevision: revision)], confirmation: confirmation, origin: origin)
    }

    func setEnabled<Rule: FlintGatedRule>(_ type: Rule.Type, id: String, enabled: Bool, revision: Int,
                                         confirmation: FlintRuleConfirmation?, origin: FlintRuleMutationOrigin = .interactive) -> FlintRuleMutationResult {
        withLock {
            guard let all = self.load(type) else { return .unavailable }
            guard var rule = all.first(where: { $0.id == id }) else { return .staleRevision }
            rule.enabled = enabled
            return self.mutate([Mutation(id: id, proposed: rule, action: enabled ? .edit : .turnOff,
                expectedRevision: revision)], confirmation: confirmation, origin: origin)
        }
    }

    func skipNextOccurrence(
        id: String,
        revision: Int,
        confirmation: FlintRuleConfirmation?,
        origin: FlintRuleMutationOrigin = .interactive
    ) -> FlintRuleMutationResult {
        withLock {
            guard self.applyQueued(FlintScheduleRule.self),
                  let all = self.load(FlintScheduleRule.self, freezing: true) else { return .unavailable }
            guard let old = all.first(where: { $0.id == id }) else {
                return .invalid("That schedule couldn’t be found.")
            }
            guard old.revision == revision else { return .staleRevision }
            guard old.validationIssue == nil else { return .unavailable }
            guard old.enabled else {
                return .invalid("Turn this schedule on before skipping its next occurrence.")
            }
            guard old.oneShot == nil else {
                return .invalid("One-time schedules can’t skip an occurrence.")
            }
            guard !old.id.hasPrefix("sleep.") else {
                return .invalid("Sleep schedules can’t skip an occurrence.")
            }
            let now = self.env.clock.now()
            let timeline = FlintRuleOccurrenceClock.date(for: old, clock: self.env.clock)
            if old.occurrence(at: now, clock: self.env.clock) != nil || old.templateOccurrence(at: timeline) != nil {
                return .invalid("Wait until this schedule ends to skip a future time.")
            }
            if old.protection?.queuedChange != nil || old.protection?.pendingEditDelay != nil {
                return .invalid("Cancel the pending change before skipping an occurrence.")
            }
            if let existing = old.validSkippedWindow, existing.end > timeline {
                return .invalid("Only one upcoming occurrence can be skipped at a time.")
            }
            guard let next = FlintScheduleWindow.resolve(old.schedule, at: timeline, calendar: old.ruleCalendar)?.next else {
                return .invalid("Check this schedule’s times before skipping an occurrence.")
            }
            let nextWindow = FlintRuleWindow(start: next.start, end: next.end)
            guard nextWindow.isValid,
                  nextWindow.end.timeIntervalSince(nextWindow.start) <= FlintProtectionConstants.maximumOccurrenceDuration else {
                return .invalid("Check this schedule’s times before skipping an occurrence.")
            }
            var proposed = old
            proposed.skippedOccurrence = nextWindow
            return self.mutate(
                [Mutation(id: id, proposed: proposed, action: .edit, expectedRevision: revision)],
                confirmation: confirmation,
                origin: origin
            )
        }
    }

    func cancelSkippedOccurrence(
        id: String,
        revision: Int,
        confirmation: FlintRuleConfirmation?,
        origin: FlintRuleMutationOrigin = .interactive
    ) -> FlintRuleMutationResult {
        withLock {
            guard self.applyQueued(FlintScheduleRule.self),
                  let all = self.load(FlintScheduleRule.self, freezing: true) else { return .unavailable }
            guard let old = all.first(where: { $0.id == id }) else {
                return .invalid("That schedule couldn’t be found.")
            }
            guard old.revision == revision else { return .staleRevision }
            guard old.skippedOccurrence != nil else {
                return .invalid("This schedule doesn’t have a skipped occurrence to cancel.")
            }
            var proposed = old
            proposed.skippedOccurrence = nil
            return self.mutate(
                [Mutation(id: id, proposed: proposed, action: .edit, expectedRevision: revision)],
                confirmation: confirmation,
                origin: origin
            )
        }
    }

    func mutate<Rule: FlintGatedRule>(_ mutations: [Mutation<Rule>],
                                      confirmation: FlintRuleConfirmation?, context: String = "",
                                      origin: FlintRuleMutationOrigin = .interactive,
                                      sleepData: Data? = nil) -> FlintRuleMutationResult {
        withLock {
            let deleting = mutations.contains { $0.action == .delete || $0.proposed == nil }
            if deleting {
                // Never let the ordinary observation path repair an unknown clock
                // and authorize destruction on that very same read.
                guard self.rawAnchorsValidOnCurrentBoot(Rule.self) else { return .unavailable }
            }
            guard !mutations.isEmpty, Set(mutations.map(\.id)).count == mutations.count,
                  self.applyQueued(Rule.self),
                  var all = self.load(Rule.self, freezing: true) else { return .unavailable }
            let original = all
            if deleting {
                for m in mutations {
                    if m.proposed == nil, all.first(where: { $0.id == m.id })?.revision != m.expectedRevision {
                        return .staleRevision
                    }
                    if let incarnation = m.expectedIncarnation,
                       all.first(where: { $0.id == m.id })?.protection?.incarnation != incarnation { return .staleRevision }
                }
                if let veto = self.deletionVeto() { return veto }
                guard mutations.allSatisfy({ ($0.proposed == nil) == ($0.action == .delete) }) else { return .unavailable }
            }
            // Check the requested end state before issuing a confirmation or
            // queuing a change that cannot commit without the paired config.
            if Rule.domain == .schedules, sleepData == nil,
               mutations.contains(where: { $0.id == FlintSleepRulesController.nightID || $0.id == FlintSleepRulesController.morningID }) {
                let remaining = all.filter { rule in !mutations.contains { $0.id == rule.id } }
                guard self.matchesSleepIntent(remaining + mutations.compactMap(\.proposed)) else {
                    return .invalid("Change Sleep windows in Sleep settings.")
                }
            }
            let now = self.env.clock.now()
            var cachedRecoveryYields: Bool?
            func recoveryYieldsEditDelay() -> Bool {
                if let cachedRecoveryYields { return cachedRecoveryYields }
                let yields: Bool
                if case .suspended = self.env.recoveryGate() { yields = true } else { yields = false }
                cachedRecoveryYields = yields
                return yields
            }
            var decisions: [FlintProtectionDecision] = []
            var causes: [FlintCauseState] = []
            var scopes: [String] = [context]
            var waitScopes: [String] = [context]
            var previews: [FlintRuleChangePreview] = []
            var nextOccurrenceEnds: [String: Date] = [:]
            var editDelayIndices: [Int] = []
            var hasCorruptPendingEditDelay = false
            var raisesTier = false
            for (mutationIndex, mutation) in mutations.enumerated() {
                let old = all.first { $0.id == mutation.id }
                if let old {
                    guard !mutation.creating, old.revision == mutation.expectedRevision else { return .staleRevision }
                    guard old.validationIssue == nil else { return .unavailable }
                    if old.protection?.queuedChange != nil {
                        guard mutation.action == .edit, let proposed = mutation.proposed,
                              let impact = try? proposed.impact(comparedTo: old, at: now, clock: self.env.clock),
                              impact == .strengthen || (impact == .cosmetic && proposed.name != old.name) else {
                            return .invalid("This rule already has a queued change. Cancel it before saving another change.")
                        }
                    }
                    if let pending = old.protection?.pendingEditDelay {
                        if pending.isCorrupt || !pending.isValid {
                            hasCorruptPendingEditDelay = true
                        } else if !recoveryYieldsEditDelay() {
                            guard mutation.action == .edit, let proposed = mutation.proposed,
                                  let impact = try? proposed.impact(comparedTo: old, at: now, clock: self.env.clock),
                                  impact == .strengthen
                                    || (impact == .cosmetic && (proposed.name != old.name || (!old.enabled && proposed.enabled))) else {
                                return .invalid("This rule already has a pending Edit Delay change. Cancel it before saving another change.")
                            }
                        }
                    }
                    if Rule.domain == .schedules, let activeSkip = old.validSkippedWindow {
                        let timeline = FlintRuleOccurrenceClock.date(for: old, clock: self.env.clock)
                        if activeSkip.end > timeline {
                            if mutation.action == .turnOff || (old.enabled && mutation.proposed?.enabled == false) {
                                return .invalid("Cancel the skipped occurrence before turning off this schedule.")
                            }
                            if let proposed = mutation.proposed,
                               proposed.window != old.window
                                || proposed.protection?.timeZoneID != old.protection?.timeZoneID
                                || proposed.absoluteWindow != old.absoluteWindow {
                                return .invalid("Cancel the skipped occurrence before changing this schedule’s times.")
                            }
                        }
                    }
                } else if mutation.action == .delete || (mutation.expectedRevision > 1 && !mutation.creating) {
                    return .staleRevision
                }
                if let proposed = mutation.proposed {
                    guard proposed.id == mutation.id else { return .invalid("Rule identity changed.") }
                    if let issue = proposed.validationIssue { return .invalid(issue) }
                    if let window = proposed.absoluteWindow, window != old?.absoluteWindow {
                        // A one-time window may be authored any distance ahead, but a NEW or
                        // CHANGED one must still be able to arm: a start that already passed can
                        // never run, the DeviceActivity floor bounds the length, and a day or more
                        // is not a finite occurrence. A stored window is never re-judged, and an
                        // active window keeps its tier's ordinary edit gate below (PC-11/13/14).
                        let timeline = FlintRuleOccurrenceClock.date(for: old ?? proposed, clock: self.env.clock)
                        if let issue = FlintOneShotSchedule.issue(for: window, now: timeline,
                                startChanged: window.start != old?.absoluteWindow?.start) {
                            return .invalid(issue.message)
                        }
                    }
                    if proposed.skippedWindow != old?.skippedWindow, let proposedSkip = proposed.skippedWindow {
                        guard Rule.domain == .schedules, let old else {
                            return .invalid("Only existing recurring schedules can skip an occurrence.")
                        }
                        guard old.enabled && proposed.enabled else {
                            return .invalid("Turn this schedule on before skipping its next occurrence.")
                        }
                        guard old.absoluteWindow == nil && proposed.absoluteWindow == nil else {
                            return .invalid("One-time schedules can’t skip an occurrence.")
                        }
                        guard !old.id.hasPrefix("sleep.") else {
                            return .invalid("Sleep schedules can’t skip an occurrence.")
                        }
                        let timeline = FlintRuleOccurrenceClock.date(for: old, clock: self.env.clock)
                        if old.occurrence(at: now, clock: self.env.clock) != nil || old.templateOccurrence(at: timeline) != nil {
                            return .invalid("Wait until this schedule ends to skip a future time.")
                        }
                        if let existingSkip = old.validSkippedWindow, existingSkip.end > timeline {
                            return .invalid("Only one upcoming occurrence can be skipped at a time.")
                        }
                        guard let schedule = proposed.window,
                              let next = FlintScheduleWindow.resolve(schedule, at: timeline, calendar: proposed.ruleCalendar)?.next,
                              proposedSkip.isValid,
                              proposedSkip.end.timeIntervalSince(proposedSkip.start) <= FlintProtectionConstants.maximumOccurrenceDuration,
                              FlintRuleWindow(start: next.start, end: next.end) == proposedSkip else {
                            return .invalid("Check this schedule’s times before skipping an occurrence.")
                        }
                    }
                    if proposed.enabled, let issue = self.env.validateSelection(proposed.selection,
                        Rule.domain == .openLimits ? .openLimit : (proposed.allowList ? .allowList : .blockList)) {
                        return .invalid(issue.message)
                    }
                    raisesTier = raisesTier || (old.map {
                        FlintProtectionPolicy.rank(proposed.breakLevel) > FlintProtectionPolicy.rank($0.breakLevel)
                    } ?? (proposed.breakLevel == .hardcore))
                }
                let source = old ?? mutation.proposed!
                let occurrence = old?.occurrence(at: now, clock: self.env.clock)
                let displayEnd = occurrence.map { FlintRuleOccurrenceClock.display($0, for: source, clock: self.env.clock).end }
                // A new draft has no committed incarnation yet (Sleep rebuilds it for each
                // request). Mint that only on commit, after a stable creation preview.
                let identity = old.map { Self.causeID($0, window: occurrence) }
                    ?? "\(Rule.domain.rawValue):\(mutation.id)@new"
                let cause = FlintCauseState(causeID: identity,
                    occurrenceID: occurrence?.identity, revision: old?.revision ?? 0, kind: source.kind,
                    tier: source.breakLevel, isActive: occurrence != nil, end: displayEnd,
                    legacyRights: source.protection?.legacyRightsUntil.map {
                        FlintRuleOccurrenceClock.date(for: source, clock: self.env.clock) < $0
                    } ?? false)
                causes.append(cause)
                let displayed = mutation.proposed ?? source
                let timeline = old.map { FlintRuleOccurrenceClock.date(for: $0, clock: self.env.clock) } ?? now
                let materializedImmediate: FlintRuleWindow? = (old?.enabled == true
                    && mutation.proposed?.enabled == true
                    && occurrence == nil
                    && mutation.proposed?.breakLevel == .hardcore)
                    ? mutation.proposed?.templateOccurrence(at: timeline)
                    : nil
                let immediateHardcoreStart = materializedImmediate != nil
                previews.append(.init(id: displayed.id, name: displayed.name, action: mutation.action,
                    tier: displayed.breakLevel, applicationCount: displayed.selection.applicationTokens.count,
                    categoryCount: displayed.selection.categoryTokens.count,
                    webDomainCount: displayed.selection.webDomainTokens.count, allowList: displayed.allowList,
                    budget: displayed.budget, isTimeLimit: displayed.kind == .timeLimit,
                    timeZoneID: displayed.zone.identifier,
                    window: (materializedImmediate ?? displayed.previewWindow(at: now, clock: self.env.clock) ?? occurrence).map {
                        FlintRuleOccurrenceClock.display($0, for: source, clock: self.env.clock)
                    },
                    immediateHardcoreActivation: immediateHardcoreStart))
                var decision: FlintProtectionDecision
                var requiresEditDelay = false
                if mutation.action == .delete {
                    decision = FlintProtectionPolicy.decide(.delete, for: cause)
                    if old != nil && occurrence == nil { requiresEditDelay = true }
                } else if mutation.action == .turnOff || (old?.enabled == true && mutation.proposed?.enabled == false) {
                    decision = FlintProtectionPolicy.decide(.toggleOff, for: cause)
                    if old != nil && occurrence == nil { requiresEditDelay = true }
                } else if old?.enabled == false, mutation.proposed?.enabled == true,
                          mutation.proposed?.breakLevel == .hardcore {
                    // Enabling a saved Hardcore template begins a new commitment and must
                    // disclose its finite window even when the tier itself did not change.
                    decision = .allow(confirm: true)
                } else if let old, let proposed = mutation.proposed {
                    guard let impact = try? proposed.impact(comparedTo: old, at: now, clock: self.env.clock) else { return .unavailable }
                    let action: FlintProtectionAction = impact == .cosmetic ? .editCosmetic : (impact == .strengthen ? .editStrengthen : .editWeaken)
                    if impact == .strengthen,
                       Self.isSkipOnlyChange(from: old, to: proposed),
                       old.skippedWindow != nil && proposed.skippedWindow == nil {
                        // Cancelling a planned one-time skip restores the already-confirmed
                        // recurring schedule immediately without a secondary confirmation sheet.
                        decision = .allow(confirm: false)
                    } else {
                        decision = FlintProtectionPolicy.decide(action, for: cause)
                    }
                    if immediateHardcoreStart, case .allow(confirm: false) = decision {
                        // Moving or rebasing an idle Hardcore rule directly into an active window
                        // starts an inescapable Hardcore commitment immediately and must be confirmed.
                        decision = .allow(confirm: true)
                    }
                    if occurrence == nil && impact == .weaken && !(!old.enabled && proposed.enabled) {
                        requiresEditDelay = true
                    }
                    if impact == .weaken, proposed.enabled, occurrence != nil,
                       let before = old as? FlintLimitRule, let after = proposed as? FlintLimitRule,
                       before.thresholdMinutes != after.thresholdMinutes || before.selection != after.selection
                        || before.protection?.timeZoneID != after.protection?.timeZoneID,
                       self.env.timeLimitIsShielded(before, now) {
                        // DeviceActivity cannot synchronously report the used minutes for a
                        // revised threshold/target set. Keep today's exhausted snapshot and
                        // offer a future revision instead of claiming an inaccurate release.
                        if case .deferUntil = decision {} else { nextOccurrenceEnds[mutation.id] = displayEnd }
                    }
                } else { decision = .allow(confirm: mutation.proposed?.breakLevel == .hardcore) }
                if requiresEditDelay {
                    editDelayIndices.append(mutationIndex)
                }
                decisions.append(decision)
                guard let fingerprint = try? sourceFingerprint(mutation) else { return .unavailable }
                let activation = occurrence == nil ? (materializedImmediate ?? mutation.proposed?.previewWindow(at: now, clock: self.env.clock)) : nil
                scopes.append("\(cause.causeID):\(old?.revision ?? 0):\(occurrence?.end.timeIntervalSince1970 ?? 0):\(activation?.start.timeIntervalSince1970 ?? 0):\(activation?.end.timeIntervalSince1970 ?? 0):\(immediateHardcoreStart ? 1 : 0):\(fingerprint)")
                guard let before = try? source.fingerprint(action: "current", includeName: false) else { return .unavailable }
                let after: String
                if let proposed = mutation.proposed {
                    guard let value = try? proposed.fingerprint(action: mutation.action.rawValue, includeName: false) else { return .unavailable }
                    after = value
                } else { after = "delete" }
                // Cosmetic revisions invalidate an old confirmation, but do not restart a
                // persisted wait for the same exact protection change (ADR-012 §2/4).
                waitScopes.append("\(cause.causeID):\(old?.activityName ?? "new"):\(occurrence?.end.timeIntervalSince1970 ?? 0):\(before):\(after)")
            }
            let needsEditDelayCheck = !editDelayIndices.isEmpty || hasCorruptPendingEditDelay
            let editDelayState = needsEditDelayCheck ? self.readEditDelayState() : .absent
            let requiredEditDelay: TimeInterval? = (!needsEditDelayCheck || recoveryYieldsEditDelay()) ? nil : (
                hasCorruptPendingEditDelay ? FlintEditDelayDuration.safetyFallback : editDelayState.requiredDelaySeconds
            )
            let hasActiveEditDelay = requiredEditDelay != nil && !editDelayIndices.isEmpty
            // Pre-start feasibility guard: reject a skip immediately if Voluntary Edit Delay
            // would finish at or after the target occurrence starts rather than queuing a doomed skip.
            if let delaySeconds = requiredEditDelay, delaySeconds > 0, !editDelayIndices.isEmpty {
                for index in editDelayIndices {
                    guard let proposed = mutations[index].proposed,
                          let old = all.first(where: { $0.id == mutations[index].id }),
                          proposed.skippedWindow != old.skippedWindow,
                          let targetSkip = proposed.skippedWindow else { continue }
                    let timeline = FlintRuleOccurrenceClock.date(for: old, clock: self.env.clock)
                    if timeline.addingTimeInterval(delaySeconds) >= targetSkip.start {
                        return .invalid("Your Edit Delay finishes after this occurrence starts, so it can’t be skipped.")
                    }
                }
            }

            let policyDeferrals = decisions.compactMap { if case let .deferUntil(end) = $0 { return end }; return nil }
            var deferredEnds = nextOccurrenceEnds
            if !policyDeferrals.isEmpty || !nextOccurrenceEnds.isEmpty || hasActiveEditDelay {
                for index in decisions.indices {
                    switch decisions[index] {
                    case let .deferUntil(end): deferredEnds[mutations[index].id] = end
                    case .wait: deferredEnds[mutations[index].id] = causes[index].end
                    default: break // Easy and inactive members apply in the atomic acceptance.
                    }
                }
            }
            for index in previews.indices {
                previews[index].deferredUntil = deferredEnds[mutations[index].id]
                previews[index].offersEarlierHarderEdit = deferredEnds[mutations[index].id] != nil && causes[index].tier == .harder
            }
            let digest = SHA256.hash(data: Data(scopes.sorted().joined(separator: "|").utf8))
                .map { String(format: "%02x", $0) }.joined()
            let ticket = FlintRuleConfirmation(revision: causes.map(\.revision).max() ?? 0,
                fingerprint: digest, confirmsTierIncrease: raisesTier, preview: previews)
            // Unconditional origin == .interactive gate when Voluntary Edit Delay is armed or
            // unavailable (even when confirmation == nil) — ED-INV-9.
            if let delaySeconds = requiredEditDelay, !editDelayIndices.isEmpty {
                let primaryAction = mutations[editDelayIndices[0]].action
                guard origin == .interactive else {
                    return .editDelayRequired(ticket, duration: delaySeconds, action: primaryAction)
                }
            }
            if let confirmation {
                guard confirmation.revision == ticket.revision, confirmation.fingerprint == ticket.fingerprint else { return .staleRevision }
                guard origin == .interactive else { return .confirmationRequired(ticket, raisesTier: raisesTier) }
            }
            if let index = decisions.firstIndex(where: { if case .deny = $0 { return true }; return false }),
               case let .deny(reason) = decisions[index] {
                let cause = causes[index]
                return .denied(reason, cause: mutations[index].id, tier: cause.tier, end: cause.end)
            }
            if !policyDeferrals.isEmpty {
                // An active Hardcore future weakening still depends on readable protection
                // state (§8). Easy edits, including future exhausted-budget edits, need no
                // ledger; natural expiry remains independently bounded by the saved window.
                guard let ledger = self.env.ledger(), case .success = ledger.read() else { return .unavailable }
            }
            let deferredUntil = deferredEnds.values.max()
            if let delaySeconds = requiredEditDelay, !editDelayIndices.isEmpty {
                let hasDeferredDelete = mutations.contains {
                    ($0.action == .delete || $0.proposed == nil) && deferredEnds[$0.id] != nil
                }
                guard !hasDeferredDelete else { return .unavailable }
                let primaryAction = mutations[editDelayIndices[0]].action
                guard confirmation != nil, !raisesTier || confirmation?.confirmsTierIncrease == true else {
                    return .editDelayRequired(ticket, duration: delaySeconds, action: primaryAction)
                }
                return self.acceptEditDelayBatch(
                    mutations,
                    all: all,
                    decisions: decisions,
                    editDelayIndices: Set(editDelayIndices),
                    deferredEnds: deferredEnds,
                    delaySeconds: delaySeconds,
                    at: now,
                    sleepData: sleepData
                )
            }
            if let end = deferredUntil {
                guard !deleting else { return .unavailable }
                guard confirmation != nil, !raisesTier || confirmation?.confirmsTierIncrease == true else {
                    return policyDeferrals.isEmpty ? .nextOccurrenceRequired(ticket, until: end) : .deferRequired(ticket, until: end)
                }
                return self.acceptDeferredBatch(mutations, all: all, ends: deferredEnds, at: now,
                                                sleepData: sleepData)
            }
            if raisesTier, confirmation?.confirmsTierIncrease != true {
                return .confirmationRequired(ticket, raisesTier: true)
            }
            let harder = zip(causes, decisions).compactMap { cause, decision -> FlintCauseState? in
                if case .wait = decision { return cause }; return nil
            }
            var authorizationCommitted = false
            let enabledBefore = all.filter(\.enabled).count
            let authorizationEnd = harder.compactMap(\.end).max() ?? now
            func unavailableAfterAuthorization() -> FlintRuleMutationResult {
                guard authorizationCommitted else { return .unavailable }
                self.env.recordState(Rule.domain.domain, .init(enabled: enabledBefore,
                    attempted: 0, armed: 0, failures: [.init(activityName: Rule.domain.domain,
                        reason: "Change authorized but not saved — try again. Existing protection stays until \(authorizationEnd.formatted(date: .abbreviated, time: .shortened)).")]))
                return .authorizedButNotSaved(ticket, until: authorizationEnd)
            }
            if !harder.isEmpty {
                let result = self.harderGate(harder, scope: waitScopes, operationID: digest, confirmation: false)
                switch result {
                case .applied: break
                case .authorizedButNotSaved:
                    authorizationCommitted = true
                    if confirmation == nil { return unavailableAfterAuthorization() }
                case let .waiting(_, remaining, required):
                    if remaining > 0 || confirmation == nil { return .waiting(ticket, remaining: remaining, required: required) }
                case .confirmationRequired:
                    if confirmation == nil { return .waiting(ticket, remaining: 0,
                        required: decisions.compactMap { if case let .wait(s) = $0 { return s }; return nil }.max() ?? 60) }
                default: return result
                }
            } else if confirmation == nil, decisions.contains(.allow(confirm: true)) {
                return .confirmationRequired(ticket, raisesTier: raisesTier)
            }
            var prepared: [Rule] = []
            var previous: [Rule] = []
            for mutation in mutations {
                let old = all.first { $0.id == mutation.id }
                if let old { previous.append(old) }
                guard let proposed = mutation.proposed else {
                    all.removeAll { $0.id == mutation.id }; continue
                }
                guard let next = self.successor(proposed, replacing: old, at: now) else {
                    self.rollback(prepared, previous: previous); return unavailableAfterAuthorization()
                }
                guard self.prepare(next, replacing: old) else {
                    self.rollback(prepared, previous: previous)
                    return unavailableAfterAuthorization()
                }
                prepared.append(next)
                if let index = all.firstIndex(where: { $0.id == next.id }) { all[index] = next }
                else { all.append(next) }
            }
            if !harder.isEmpty {
                guard self.occurrencesUnchanged(mutations, original: original, since: now) else {
                    self.rollback(prepared, previous: previous); return .staleRevision
                }
                let gate = self.harderGate(harder, scope: waitScopes, operationID: digest, confirmation: true)
                guard gate == .applied else {
                    self.rollback(prepared, previous: previous)
                    return gate == .staleRevision ? .staleRevision : unavailableAfterAuthorization()
                }
                authorizationCommitted = true
            }
            guard self.occurrencesUnchanged(mutations, original: original, since: now) else {
                self.rollback(prepared, previous: previous); return .staleRevision
            }
            let retiring = self.retiringActivities(prepared, replacing: previous, at: self.env.clock.now())
            FlintPendingRuleCleanup.record(retiring, in: self.env.defaults)
            if deleting {
                guard let expectedOnDisk = FlintDesiredRules.load(Rule.self, key: Rule.domain,
                    from: self.env.defaults, at: self.env.clock.now(), migrating: false,
                    recoveryDirectory: self.env.recoveryDirectory),
                      self.env.acceptSave() else {
                    FlintPendingRuleCleanup.clear(retiring, in: self.env.defaults)
                    self.rollback(prepared, previous: previous); return .unavailable
                }
                guard let fresh = FlintDesiredRules.load(Rule.self, key: Rule.domain,
                    from: self.env.defaults, at: self.env.clock.now(), migrating: false,
                    recoveryDirectory: self.env.recoveryDirectory), fresh == expectedOnDisk else {
                    FlintPendingRuleCleanup.clear(retiring, in: self.env.defaults)
                    self.rollback(prepared, previous: previous); return .staleRevision
                }
                let write: FlintRuleDeletionGuard.Publication
                switch Rule.domain {
                case .schedules:
                    guard let schedules = all as? [FlintScheduleRule] else {
                        FlintPendingRuleCleanup.clear(retiring, in: self.env.defaults)
                        self.rollback(prepared, previous: previous); return .unavailable
                    }
                    write = .schedules(schedules, sleepData)
                case .limits:
                    guard let limits = all as? [FlintLimitRule] else {
                        FlintPendingRuleCleanup.clear(retiring, in: self.env.defaults)
                        self.rollback(prepared, previous: previous); return .unavailable
                    }
                    write = .limits(limits)
                case .openLimits:
                    guard let opens = all as? [FlintOpenLimitRule] else {
                        FlintPendingRuleCleanup.clear(retiring, in: self.env.defaults)
                        self.rollback(prepared, previous: previous); return .unavailable
                    }
                    write = .opens(opens)
                }
                if let veto = self.deletionVeto(publishing: write) {
                    FlintPendingRuleCleanup.clear(retiring, in: self.env.defaults)
                    self.rollback(prepared, previous: previous); return veto
                }
            } else if !self.save(all, sleepData: sleepData) {
                FlintPendingRuleCleanup.clear(retiring, in: self.env.defaults)
                self.rollback(prepared, previous: previous)
                return unavailableAfterAuthorization()
            }
            self.finish(prepared, replacing: previous)
            if let limits = all as? [FlintLimitRule] {
                FlintLimitThresholds.prune(keeping: limits, in: self.env.defaults)
            }
            self.notify()
            return .applied
        }
    }

    private func deletionVeto(publishing write: FlintRuleDeletionGuard.Publication? = nil) -> FlintRuleMutationResult? {
        switch FlintRuleDeletionGuard.locked(env, publishing: write) {
        case .allowed: return nil
        case .unavailable: return .unavailable
        case let .blocked(items, end, open):
            return .deletionBlocked(blockers: items, nextOpportunity: end, hasOpenEnded: open)
        }
    }

    // Cancel every legacy deletion together, even if several Sleep windows belonged
    // to one batch. Keep native activityRevision, counters, edit and off snapshots.
    private func discardDeletes<R: FlintGatedRule>(_ rules: [R]) -> [R]? {
        let deletes = rules.indices.filter { rules[$0].protection?.queuedChange?.action == .delete }
        guard !deletes.isEmpty else { return rules }
        guard let defaults = env.defaults else { return nil }
        return FlintSleepPair.access(defaults) { () -> [R]? in
            var restored = rules
            var sleep: FlintSleepConfig?
            let night = FlintSleepRulesController.nightID, morning = FlintSleepRulesController.morningID
            if R.domain == .schedules, deletes.contains(where: { [night, morning].contains(rules[$0].id) }) {
                do { sleep = try FlintEmergencyPassRuleEffects.sleepConfiguration(from: defaults) }
                catch { return nil }
                if var config = sleep {
                    guard let revision = config.revision, revision < Int.max / 2 else { return nil }
                    if !config.enabled {
                        if !deletes.contains(where: { rules[$0].id == night }) { config.sleepAssist = .off }
                        if config.morningAssist == .fullAssist { config.morningAssist = .off }
                    }
                    config.enabled = true; config.revision = revision + 1
                    sleep = config
                }
            }
            for i in deletes {
                let old = rules[i]
                guard var meta = old.protection, let queue = meta.queuedChange,
                      queue.snapshot == nil, queue.baseRevision == meta.revision else { return nil }
                if sleep != nil, old.id == night {
                    if let mode = queue.previousNightAssist { sleep?.sleepAssist = mode }
                    guard old.enabled, sleep?.sleepAssist != FlintSleepAssistLevel.off else { return nil }
                    sleep?.nightBreakLevel = old.breakLevel
                } else if sleep != nil, old.id == morning {
                    guard old.enabled else { return nil }
                    sleep?.morningAssist = .fullAssist; sleep?.morningBreakLevel = old.breakLevel
                }
                meta.queuedChange = nil; meta.revision += 1
                restored[i].protection = meta
            }
            var data: Data?
            if let sleep {
                guard let schedules = restored as? [FlintScheduleRule], FlintDesiredRules.matchesSleep(sleep, rules: schedules),
                      let encoded = try? JSONEncoder().encode(sleep) else { return nil }
                data = encoded
            }
            guard self.env.acceptSave(),
                  FlintDesiredRules.load(R.self, key: R.domain, from: defaults, at: self.env.clock.now(),
                    migrating: false, recoveryDirectory: self.env.recoveryDirectory) == rules,
                  FlintDesiredRules.save(restored, key: R.domain, to: defaults, sleepData: data) else { return nil }
            self.notify()
            return self.env.freezeOccurrences(restored)
        } ?? nil
    }

    static func domainRawAnchorsValidOnCurrentBoot<Rule: FlintGatedRule>(
        _ type: Rule.Type,
        environment env: FlintRuleReloadEnvironment
    ) -> Bool {
        let instant = FlintLedgerInstant(clock: env.clock)
        guard FlintClock.isValidBootID(instant.bootID),
              instant.monotonic.isFinite, instant.monotonic >= 0 else {
            return false
        }
        guard let raw = FlintDesiredRules.load(
            type,
            key: Rule.domain,
            from: env.defaults,
            at: instant.wall,
            migrating: false,
            recoveryDirectory: env.recoveryDirectory,
            nativeActivities: Set(env.center.activities.map(\.rawValue)),
            ledgerState: { env.ledger().flatMap { try? $0.peek().get() } }
        ) else {
            return false
        }
        return raw.allSatisfy { rule in
            guard rule.enabled else { return true }
            guard let anchor = rule.protection?.timeAnchor else { return false }
            return anchor.isValidOnCurrentBoot(instant)
        }
    }

    static func ledgerDomainsRawAnchorsValidOnCurrentBoot(environment env: FlintRuleReloadEnvironment) -> Bool {
        let instant = FlintLedgerInstant(clock: env.clock)
        guard let boot = instant.bootID,
              FlintClock.isValidBootID(boot),
              instant.monotonic.isFinite, instant.monotonic >= 0,
              instant.wall.timeIntervalSince1970.isFinite else {
            return false
        }
        guard let defaults = env.defaults, defaults.ruleReadReady,
              let ledger = env.ledger() else {
            return false
        }
        let state: FlintLedgerState
        switch ledger.peek() {
        case let .success(decoded):
            state = decoded
        case let .failure(.unavailable(reason)) where reason == "ledger is not initialized":
            // Never-initialized ledger (ledger.json absent AND initializedMarker == nil):
            // no ledger-backed sessionAuthority, usageCooldowns, delayedBlock, or instagram
            // commitment exists yet. Still fail closed if any legacy pre-ledger active session
            // or Edit Delay configured marker exists in UserDefaults.
            return !FlintGroupStore(projectionDefaults: defaults).hasActiveSessionRecord()
                && !FlintEditDelayStore.hasConfiguredMarker(in: defaults)
        case .failure:
            return false
        }
        func rawInstantValid(_ anchor: FlintLedgerInstant) -> Bool {
            guard anchor.wall.timeIntervalSince1970.isFinite,
                  anchor.monotonic.isFinite, anchor.monotonic >= 0,
                  anchor.monotonic <= instant.monotonic else {
                return false
            }
            return FlintClock.isSameBootCandidate(anchor.bootID, boot)
        }
        var clock = instant.clock
        clock.calendar = env.clock.calendar
        let store = FlintGroupStore(projectionDefaults: defaults)
        let session = store.loadActiveSession()
        let recordPresent = store.hasActiveSessionRecord()
        guard !(state.version >= 3 && state.sessionAuthority == nil),
              !FlintSessionAuthority.recordIsUnavailable(
                  session,
                  recordPresent: recordPresent,
                  authority: state.sessionAuthority,
                  authorityVersion: state.sessionAuthorityVersion,
                  clock: clock
              ),
              state.sessionAuthority.map({ !$0.provesIdle && $0.latest?.phase == .installing }) != true else {
            return false
        }
        if let active = FlintSessionAuthority.observedProjection(session, authority: state.sessionAuthority, clock: clock) {
            guard !active.id.isEmpty,
                  active.remainingCheckpoint?.isValid != false,
                  active.remainingCheckpoint?.timeUncertain != true,
                  active.contractVersion == nil || active.contractVersion == FlintActiveSession.currentContractVersion,
                  active.endsAt.map({ $0 > active.startedAt }) ?? (active.plannedDuration == nil) else {
                return false
            }
            if active.endsAt != nil {
                let anchorBoot = active.remainingCheckpoint?.bootID ?? active.bootSessionID
                let anchorWall = active.remainingCheckpoint?.wall ?? active.startedAt
                guard anchorWall.timeIntervalSince1970.isFinite,
                      FlintClock.isSameBootCandidate(anchorBoot, boot),
                      let start = active.remainingCheckpoint?.monotonic ?? active.monotonicStart,
                      start.isFinite, start >= 0, start <= instant.monotonic else {
                    return false
                }
            }
        }
        if let cooldowns = state.usageCooldowns {
            guard cooldowns.hasValidStructure, cooldowns.retiredStores.isEmpty else { return false }
            for rule in cooldowns.rules {
                guard FlintUsageCooldownRule.isValidID(rule.id) else { return false }
                if rule.enabled && !rule.retired && rule.cooling {
                    guard rawInstantValid(rule.anchor), rule.carried.isFinite, rule.carried >= 0 else {
                        return false
                    }
                } else if rule.cooling || rule.needsRepair || rule.pending || rule.wakeUnavailable {
                    return false
                }
            }
        }
        if let block = state.delayedBlock {
            guard block.hasValidStructure else { return false }
            if !block.finished {
                guard rawInstantValid(block.anchor) else { return false }
            } else if block.needsRepair {
                return false
            }
        }
        if let cycle = state.instagram {
            if cycle.installing || cycle.retired { return false }
            if cycle.disabled == true {
                guard cycle.pending == false, !cycle.needsRepair else { return false }
            } else {
                if let guardAnchor = cycle.guardAnchor {
                    guard rawInstantValid(guardAnchor) else { return false }
                } else {
                    guard rawInstantValid(cycle.anchor) else { return false }
                }
                if cycle.cooling {
                    guard rawInstantValid(cycle.anchor), cycle.carried.isFinite, cycle.carried >= 0 else {
                        return false
                    }
                }
                if cycle.disableAt != nil {
                    guard let disableAnchor = cycle.disableAnchor, rawInstantValid(disableAnchor) else {
                        return false
                    }
                }
            }
        }
        return true
    }

    static func allRuleDomainsRawAnchorsValidOnCurrentBoot(environment env: FlintRuleReloadEnvironment) -> Bool {
        domainRawAnchorsValidOnCurrentBoot(FlintScheduleRule.self, environment: env)
            && domainRawAnchorsValidOnCurrentBoot(FlintLimitRule.self, environment: env)
            && domainRawAnchorsValidOnCurrentBoot(FlintOpenLimitRule.self, environment: env)
            && ledgerDomainsRawAnchorsValidOnCurrentBoot(environment: env)
    }

    private func rawAnchorsValidOnCurrentBoot<Rule: FlintGatedRule>(_ type: Rule.Type) -> Bool {
        Self.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: env)
    }

    /// Called before native reconciliation AND by monitor start/end callbacks. A queued batch
    /// crosses its old logical end before today's adjacent occurrence can be materialized.
    /// `allowHostDeletes` defaults to `false` so background `FlintMonitor` / `FlintRuleMonitor`
    /// callbacks NEVER silently commit matured Edit Delay `.delete`s (ED-INV-9).
    @discardableResult
    func applyQueued<Rule: FlintGatedRule>(
        _ type: Rule.Type,
        preservingLimitActivity: (activity: String, event: String)? = nil,
        allowHostDeletes: Bool = false
    ) -> Bool {
        FlintRuleStoreLock.withLock(environment: env) {
            // F5: Capture raw pre-observation disk timeAnchor validity BEFORE `load(type)` runs
            // `observedRules`, so a first post-reboot read can never re-anchor sibling clocks and
            // authorize a matured Edit Delay `.delete` on that very same read.
            let preObservationAnchorsValid = !allowHostDeletes || self.rawAnchorsValidOnCurrentBoot(type)
            let canCommitHostDeletes = allowHostDeletes
                && preObservationAnchorsValid
                && Bundle.main.bundleURL.pathExtension != "appex"
            guard let loaded = self.load(type), var all = self.discardDeletes(loaded) else { return false }
            let now = self.env.clock.now()
            let due = all.filter { rule in
                rule.protection?.queuedChange.map { FlintRuleOccurrenceClock.isOver($0.window, for: rule, clock: self.env.clock) } ?? false
            }
            if due.isEmpty {
                return self.reconcilePendingEditDelays(type, canCommitHostDeletes: canCommitHostDeletes)
            }
            let original = all
            var prepared: [Rule] = []
            func failed() -> Bool {
                self.rollback(prepared, previous: due)
                var recovery = original
                let reason = "The queued change couldn't be applied. The saved rule remains scheduled; Flint will retry at a safe boundary."
                var rolledLimits: Set<String> = []
                for old in due {
                    guard let index = recovery.firstIndex(where: { $0.id == old.id }),
                          let queue = old.protection?.queuedChange else { continue }
                    var retained = old
                    if let next = old.templateOccurrence(at: FlintRuleOccurrenceClock.date(for: old, clock: self.env.clock)), next.start >= queue.window.end {
                        // The original recurring template already reached its next natural
                        // occurrence. Keep that finite snapshot and retry only at its own end,
                        // never weaken a newly active Hardcore occurrence on a later foreground.
                        let capture = retained.breakLevel == .hardcore && self.env.captureRemovalGuard(self.env.defaults)
                        retained.protection?.removalGuard = capture
                        retained.protection?.hardcoreGeneration = capture ? FlintRemovalGuardSettings.hardcoreGeneration(self.env.defaults) : nil
                        retained.protection?.allFiniteGuard = FlintRemovalGuardSettings.captureFinite(defaults: self.env.defaults, start: next.start)
                        retained.protection?.occurrence = next
                        var retry = FlintQueuedRuleChange(action: queue.action, baseRevision: queue.baseRevision,
                            window: next, snapshot: queue.snapshot, fingerprint: queue.fingerprint, batchID: queue.batchID)
                        retry.failureReason = reason
                        retained.protection?.queuedChange = retry
                        if retained is FlintLimitRule {
                            rolledLimits.insert(retained.id)
                        }
                    } else { retained.protection?.queuedChange?.failureReason = reason }
                    recovery[index] = retained
                }
                let saved = self.save(recovery)
                if saved {
                    for old in due {
                        guard let rule = recovery.first(where: { $0.id == old.id }) else { continue }
                        let endedOneShot = rule.absoluteWindow.map { FlintRuleOccurrenceClock.isOver($0, for: rule, clock: self.env.clock) } ?? false
                        if rule.enabled && !endedOneShot {
                            let observed = self.env.center.activities.contains(.init(rule.activityName))
                                && self.env.center.schedule(for: .init(rule.activityName)) != nil
                            if observed {
                                _ = FlintWebRestrictionRuleAdapter.freeze([rule], environment: self.env,
                                    existingWebStores: self.env.existingWebStores)
                            }
                            let armed = observed || self.prepare(rule, replacing: nil)
                            if let limit = rule as? FlintLimitRule, rolledLimits.contains(limit.id) {
                                let hasOccurrence = limit.occurrence(at: now, clock: self.env.clock) != nil
                                let preserving = preservingLimitActivity.map {
                                    limit.activityName == $0.activity && limit.eventName == $0.event
                                } == true
                                let activeZero = limit.thresholdMinutes == 0 && hasOccurrence
                                let reachedToday = FlintLimitThresholds.hasReached(limit, at: now, in: self.env.defaults, clock: self.env.clock)
                                    || FlintEmergencyPassRuleEffects.timeLimitReached(limit, at: now, ledger: self.env.ledger(), clock: self.env.clock)
                                if armed && hasOccurrence {
                                    if activeZero || reachedToday || preserving {
                                        self.finish([rule], replacing: [rule], resetTimeBudget: false)
                                    } else {
                                        self.finish([rule], replacing: [old], resetTimeBudget: true)
                                    }
                                } else if !hasOccurrence || (!activeZero && !reachedToday && !preserving) {
                                    self.env.clearStore(limit.storeName)
                                    self.env.clearLimitThreshold(limit.id)
                                }
                            } else if armed && rule.occurrence(at: now, clock: self.env.clock) != nil {
                                self.finish([rule], replacing: [old], resetTimeBudget: false)
                            } else if rule.occurrence(at: now, clock: self.env.clock) == nil { self.env.clearStore(rule.storeName) } // independent natural end
                        } else if endedOneShot {
                            self.env.clearStore(rule.storeName)
                            self.env.center.stopMonitoring([.init(rule.activityName)])
                        }
                    }
                }
                self.env.recordState(Rule.domain.domain, .init(enabled: recovery.filter(\.enabled).count,
                    attempted: 0, armed: 0, failures: [.init(activityName: Rule.domain.domain, reason: reason)]))
                return false
            }
            for old in due {
                guard let queue = old.protection?.queuedChange, queue.baseRevision == old.revision else { return failed() }
                guard queue.action != .delete else { return false }
                guard let data = queue.snapshot, var next = try? JSONDecoder().decode(Rule.self, from: data),
                      next.id == old.id, next.revision == old.revision + 1, next.validationIssue == nil,
                      next.protection?.incarnation == old.protection?.incarnation,
                      next.protection?.queuedChange == nil,
                      (try? next.fingerprint(action: queue.action.rawValue)) == queue.fingerprint else { return failed() }
                next.protection?.timeAnchor = old.protection?.timeAnchor
                next.protection?.rebootedInPeriod = old.protection?.rebootedInPeriod ?? false
                next.protection?.postRebootRealign = old.protection?.postRebootRealign
                let timeline = FlintRuleOccurrenceClock.date(for: old, clock: self.env.clock)
                if var nextSchedule = next as? FlintScheduleRule,
                   let oldSchedule = old as? FlintScheduleRule,
                   nextSchedule.skippedOccurrence != oldSchedule.skippedOccurrence,
                   let queuedSkip = nextSchedule.skippedOccurrence,
                   timeline >= queuedSkip.start || nextSchedule.validSkippedWindow != queuedSkip {
                    nextSchedule.skippedOccurrence = nil
                    if let stripped = nextSchedule as? Rule { next = stripped }
                }
                let nextOccurrence = next.templateOccurrence(at: timeline)
                if nextOccurrence?.identity != old.protection?.occurrence?.identity {
                    let capture = nextOccurrence.map { _ in
                        next.breakLevel == .hardcore && self.env.captureRemovalGuard(self.env.defaults)
                    }
                    next.protection?.removalGuard = capture
                    next.protection?.hardcoreGeneration = capture == true ? FlintRemovalGuardSettings.hardcoreGeneration(self.env.defaults) : nil
                    next.protection?.allFiniteGuard = nextOccurrence.flatMap { FlintRemovalGuardSettings.captureFinite(defaults: self.env.defaults, start: $0.start) }
                } else {
                    next.protection?.removalGuard = old.protection?.removalGuard
                    next.protection?.hardcoreGeneration = old.protection?.hardcoreGeneration
                    next.protection?.allFiniteGuard = old.protection?.allFiniteGuard
                }
                next.protection?.occurrence = nextOccurrence
                guard self.prepare(next, replacing: old) else { return failed() }
                prepared.append(next)
                guard let index = all.firstIndex(where: { $0.id == old.id }) else { return failed() }
                all[index] = next
            }
            // Adjacent handover safety (P1-6): freeze newly active observed siblings (including
            // stale prior-day occurrences and midnight-rolling daily schedules / 0-min limits /
            // open limits) into `all` BEFORE `save(all)` and freeze their web restrictions BEFORE
            // applying protection and BEFORE `finish()` clears due stores.
            let dueIDs = Set(due.map(\.id))
            var handoverSiblings: [Rule] = []
            for index in all.indices {
                let sibling = all[index]
                let shieldsOnActivation = (sibling as? FlintLimitRule).map { $0.thresholdMinutes == 0 } ?? true
                guard !dueIDs.contains(sibling.id), sibling.enabled, shieldsOnActivation,
                      let currentOccurrence = sibling.occurrence(at: now, clock: self.env.clock),
                      sibling.protection?.occurrence != currentOccurrence,
                      self.env.hasObservedMonitor(sibling) else { continue }
                var updated = sibling
                if updated.protection?.occurrence?.identity != currentOccurrence.identity {
                    let capture = updated.breakLevel == .hardcore && self.env.captureRemovalGuard(self.env.defaults)
                    updated.protection?.removalGuard = capture
                    updated.protection?.hardcoreGeneration = capture ? FlintRemovalGuardSettings.hardcoreGeneration(self.env.defaults) : nil
                    updated.protection?.allFiniteGuard = FlintRemovalGuardSettings.captureFinite(defaults: self.env.defaults, start: currentOccurrence.start)
                }
                updated.protection?.occurrence = currentOccurrence
                all[index] = updated
                handoverSiblings.append(updated)
            }
            let retiring = self.retiringActivities(prepared, replacing: due, at: now, resetTimeBudget: true)
            FlintPendingRuleCleanup.record(retiring, in: self.env.defaults)
            let dueSleepIDs = Rule.domain == .schedules
                ? Set(due.map(\.id).filter { $0 == FlintSleepRulesController.nightID || $0 == FlintSleepRulesController.morningID })
                : Set<String>()
            let savedAll: Bool
            if !dueSleepIDs.isEmpty {
                guard let defaults = self.env.defaults, let schedules = all as? [FlintScheduleRule] else {
                    FlintPendingRuleCleanup.clear(retiring, in: self.env.defaults)
                    return failed()
                }
                savedAll = FlintSleepPair.access(defaults) { () -> Bool in
                    switch self.reconciledSleepConfigFromRules(for: schedules, changedSleepIDs: dueSleepIDs) {
                    case .noConfig, .unchanged:
                        return self.save(all)
                    case let .synced(sleepData):
                        return self.save(all, sleepData: sleepData)
                    case .unavailable:
                        return false
                    }
                } == true
            } else {
                savedAll = self.save(all)
            }
            guard savedAll else {
                FlintPendingRuleCleanup.clear(retiring, in: self.env.defaults)
                return failed()
            }
            if !handoverSiblings.isEmpty {
                _ = FlintWebRestrictionRuleAdapter.freeze(handoverSiblings, environment: self.env,
                    existingWebStores: self.env.existingWebStores)
                for sibling in handoverSiblings {
                    if let schedule = sibling as? FlintScheduleRule {
                        self.env.applyProtection(schedule)
                    } else if let limit = sibling as? FlintLimitRule, limit.thresholdMinutes == 0 {
                        self.env.applyProtection(limit)
                        self.env.markLimitThreshold(limit, now)
                    } else if let open = sibling as? FlintOpenLimitRule {
                        self.env.applyProtection(open)
                    }
                }
            }
            self.finish(prepared, replacing: due, resetTimeBudget: true)
            if let limits = all as? [FlintLimitRule] {
                FlintLimitThresholds.prune(keeping: limits, in: self.env.defaults)
            }
            self.recordLateQueues(due, remaining: all)
            self.notify()
            return self.reconcilePendingEditDelays(type, canCommitHostDeletes: canCommitHostDeletes)
        } ?? false
    }

    /// Reconciles dedicated `pendingEditDelay` records without touching `FlintQueuedRuleChange`.
    /// - Throttled monotonic checkpoints and reboot re-anchors under `FlintRuleStoreLock`.
    /// - Active occurrences (Hardcore, Harder, or pre-start boundary) defer commit until occurrence end (ED-INV-5).
    /// - Background calls or first post-reboot reads (`canCommitHostDeletes == false`) transition matured `.delete`
    ///   to `.readyForHostDelete` only.
    /// - Clean same-boot host calls (`canCommitHostDeletes == true`) publish matured `.delete` atomically via
    ///   `FlintRuleDeletionGuard.locked(env, publishing:)`; a veto retains the rule with `.deleteVetoed` and
    ///   returns `true` so sibling rules stay healthy.
    private func reconcilePendingEditDelays<Rule: FlintGatedRule>(
        _ type: Rule.Type,
        canCommitHostDeletes: Bool
    ) -> Bool {
        guard var all = self.load(type) else { return false }
        let pendingIndices = all.indices.filter { all[$0].protection?.pendingEditDelay != nil }
        guard !pendingIndices.isEmpty else { return true }

        let nowInstant = FlintLedgerInstant(clock: env.clock)
        let now = nowInstant.wall
        var checkpointMutated = false
        var maturedEdits: [(index: Int, old: Rule, next: Rule)] = []
        var maturedEditSleepData: Data?
        var maturedEditSleepIDs: Set<String> = []
        var maturedDeleteIndices: [Int] = []
        var deferredSleepData: Data?

        for index in pendingIndices {
            let rule = all[index]
            guard var meta = rule.protection, var pending = meta.pendingEditDelay else { continue }
            guard pending.isValid else { continue }

            // F3: Reject and clear any stale pendingEditDelay captured against a superseded revision
            // (e.g. after Emergency Pass disabled the rule or another revision bump occurred).
            if pending.baseRevision != rule.revision {
                meta.pendingEditDelay = nil
                all[index].protection = meta
                checkpointMutated = true
                continue
            }

            let didCheckpoint = pending.anchor.checkpoint(at: nowInstant)
            if !pending.anchor.isMatured(at: nowInstant) {
                if didCheckpoint {
                    meta.pendingEditDelay = pending
                    all[index].protection = meta
                    checkpointMutated = true
                }
                continue
            }

            // ED-INV-5: Never weaken or delete while an occurrence is active (including pre-start
            // boundary where the first reconcile happens at intervalDidStart).
            let timeline = FlintRuleOccurrenceClock.date(for: rule, clock: env.clock)
            let isActiveNow = rule.enabled && (
                rule.occurrence(at: now, clock: env.clock) != nil
                || rule.templateOccurrence(at: timeline) != nil
            )
            // Maturation guard for queued one-time skips: if the target occurrence has already
            // started (or the rule is active or skip no longer resolves), discard the queued skip
            // rather than interrupting an active block or saving a stale skip.
            if pending.action == .edit,
               let data = pending.snapshot,
               let candidate = try? JSONDecoder().decode(Rule.self, from: data),
               candidate.skippedWindow != rule.skippedWindow,
               let queuedSkip = candidate.skippedWindow,
               (isActiveNow || timeline >= queuedSkip.start || candidate.validSkippedWindow != queuedSkip) {
                meta.pendingEditDelay = nil
                all[index].protection = meta
                checkpointMutated = true
                continue
            }
            if isActiveNow {
                if didCheckpoint || pending.status != .deferredToActiveOccurrence {
                    pending.status = .deferredToActiveOccurrence
                    meta.pendingEditDelay = pending
                    all[index].protection = meta
                    checkpointMutated = true
                }
                continue
            }

            switch pending.action {
            case .edit, .turnOff:
                // CORE-P3-1 / F4 parity: never mature `.edit`/`.turnOff` weakening when the
                // recovery gate is `.unavailable` (matching FlintUsageCooldownController).
                guard env.recoveryGate() != .unavailable,
                      let data = pending.snapshot,
                      var next = try? JSONDecoder().decode(Rule.self, from: data),
                      next.id == rule.id,
                      next.protection?.incarnation == meta.incarnation,
                      next.validationIssue == nil,
                      (try? next.fingerprint(action: pending.action.rawValue)) == pending.fingerprint else {
                    if didCheckpoint {
                        meta.pendingEditDelay = pending
                        all[index].protection = meta
                        checkpointMutated = true
                    }
                    continue
                }
                let skipOnly = Self.isSkipOnlyChange(from: rule, to: next)
                next.protection?.revision = rule.revision + 1
                next.protection?.activityRevision = skipOnly ? meta.activityRevision : rule.revision + 1
                if skipOnly {
                    next.protection?.usesLegacyActivityName = meta.usesLegacyActivityName
                }
                next.protection?.pendingEditDelay = nil
                next.protection?.queuedChange = nil
                next.protection?.timeAnchor = meta.timeAnchor
                next.protection?.rebootedInPeriod = meta.rebootedInPeriod
                next.protection?.postRebootRealign = meta.postRebootRealign
                let nextOccurrence = next.templateOccurrence(at: FlintRuleOccurrenceClock.date(for: rule, clock: env.clock))
                if let nextOccurrence {
                    let capture = next.breakLevel == .hardcore && env.captureRemovalGuard(env.defaults)
                    next.protection?.removalGuard = capture
                    next.protection?.hardcoreGeneration = capture ? FlintRemovalGuardSettings.hardcoreGeneration(env.defaults) : nil
                    next.protection?.allFiniteGuard = FlintRemovalGuardSettings.captureFinite(defaults: env.defaults, start: nextOccurrence.start)
                } else {
                    next.protection?.removalGuard = nil
                    next.protection?.hardcoreGeneration = nil
                    next.protection?.allFiniteGuard = nil
                }
                next.protection?.occurrence = nextOccurrence
                maturedEdits.append((index: index, old: rule, next: next))
                if Rule.domain == .schedules,
                   (rule.id == FlintSleepRulesController.nightID || rule.id == FlintSleepRulesController.morningID),
                   let sleepPayload = pending.deferredSleepData {
                    maturedEditSleepData = sleepPayload
                    maturedEditSleepIDs.insert(rule.id)
                }

            case .delete:
                if !canCommitHostDeletes {
                    if didCheckpoint || pending.status != .readyForHostDelete {
                        pending.status = .readyForHostDelete
                        meta.pendingEditDelay = pending
                        all[index].protection = meta
                        checkpointMutated = true
                    }
                } else {
                    maturedDeleteIndices.append(index)
                    if let sleepPayload = pending.deferredSleepData {
                        deferredSleepData = sleepPayload
                    }
                }
            }
        }

        // Apply matured non-delete edits/turn-offs + checkpoints first.
        // Roll back only failed matured edits so unaffected sibling checkpoints persist
        // and sibling matured deletes still execute.
        if !maturedEdits.isEmpty {
            var succeededEdits: [(index: Int, old: Rule, next: Rule)] = []
            var succeededSleepIDs: Set<String> = []
            for item in maturedEdits {
                guard self.prepare(item.next, replacing: item.old) else {
                    continue
                }
                succeededEdits.append(item)
                if maturedEditSleepIDs.contains(item.old.id) {
                    succeededSleepIDs.insert(item.old.id)
                }
                all[item.index] = item.next
            }
            var editSleepDataToPublish: Data?
            if Rule.domain == .schedules, !succeededSleepIDs.isEmpty {
                if let schedules = all as? [FlintScheduleRule],
                   case let .reconciled(reconciled) = self.reconciledSleepConfigData(
                       for: schedules,
                       candidateData: maturedEditSleepData,
                       maturedEditIDs: succeededSleepIDs
                   ) {
                    editSleepDataToPublish = reconciled
                } else {
                    let failedSleep = succeededEdits.filter { succeededSleepIDs.contains($0.old.id) }
                    self.rollback(failedSleep.map(\.next), previous: failedSleep.map(\.old))
                    for item in failedSleep {
                        all[item.index] = item.old
                    }
                    succeededEdits.removeAll { succeededSleepIDs.contains($0.old.id) }
                    succeededSleepIDs.removeAll()
                }
            }
            if !succeededEdits.isEmpty {
                let prepared = succeededEdits.map(\.next)
                let previous = succeededEdits.map(\.old)
                let retiring = self.retiringActivities(prepared, replacing: previous, at: now)
                FlintPendingRuleCleanup.record(retiring, in: env.defaults)
                if self.save(all, sleepData: editSleepDataToPublish) {
                    self.finish(prepared, replacing: previous)
                    if let limits = all as? [FlintLimitRule] {
                        FlintLimitThresholds.prune(keeping: limits, in: env.defaults)
                    }
                    self.notify()
                    checkpointMutated = false
                } else {
                    FlintPendingRuleCleanup.clear(retiring, in: env.defaults)
                    self.rollback(prepared, previous: previous)
                    for item in succeededEdits {
                        all[item.index] = item.old
                    }
                }
            }
        }
        if checkpointMutated && maturedDeleteIndices.isEmpty {
            if self.save(all) {
                self.notify()
            }
            return true
        }

        // Host-only matured deletes published atomically through FlintRuleDeletionGuard.locked(env, publishing:).
        if !maturedDeleteIndices.isEmpty {
            let deleteIDs = Set(maturedDeleteIndices.map { all[$0].id })
            let deletedRules = maturedDeleteIndices.map { all[$0] }
            let remaining = all.filter { !deleteIDs.contains($0.id) }
            let retiring = deletedRules.map(\.activityName)
            FlintPendingRuleCleanup.record(retiring, in: env.defaults)

            let write: FlintRuleDeletionGuard.Publication?
            switch Rule.domain {
            case .schedules:
                let touchesSleep = deletedRules.contains {
                    $0.id == FlintSleepRulesController.nightID || $0.id == FlintSleepRulesController.morningID
                }
                if let remainingSchedules = remaining as? [FlintScheduleRule] {
                    if touchesSleep {
                        switch self.reconciledSleepConfigData(
                            for: remainingSchedules,
                            candidateData: deferredSleepData,
                            maturedEditIDs: []
                        ) {
                        case .noConfig:
                            // Standalone legacy sleep.night/sleep.morning (flint.sleepConfig == nil and
                            // no .original.adr012 recovery record) may delete through FlintRuleDeletionGuard
                            // when no paired Sleep config was deferred (B6-P2-3).
                            write = deferredSleepData == nil ? .schedules(remainingSchedules, nil) : nil
                        case let .reconciled(reconciled):
                            write = .schedules(remainingSchedules, reconciled)
                        case .unavailable:
                            write = nil
                        }
                    } else {
                        write = .schedules(remainingSchedules, nil)
                    }
                } else {
                    write = nil
                }
            case .limits:
                write = (remaining as? [FlintLimitRule]).map { .limits($0) }
            case .openLimits:
                write = (remaining as? [FlintOpenLimitRule]).map { .opens($0) }
            }

            if let write, self.deletionVeto(publishing: write) == nil {
                self.finish([], replacing: deletedRules)
                if let limits = remaining as? [FlintLimitRule] {
                    FlintLimitThresholds.prune(keeping: limits, in: env.defaults)
                }
                self.notify()
                return true
            }

            // Vetoed (or unavailable): retain the rule(s), mark .deleteVetoed, and return true
            // so sibling rules are never bricked into .unavailable.
            FlintPendingRuleCleanup.clear(retiring, in: env.defaults)
            for idx in maturedDeleteIndices {
                all[idx].protection?.pendingEditDelay?.status = .deleteVetoed
            }
            _ = self.save(all)
            self.notify()
            return true
        }

        return true
    }

    private enum SleepConfigReconciliation {
        case noConfig
        case reconciled(Data)
        case unavailable
    }

    private enum SleepConfigSync {
        case noConfig
        case unchanged
        case synced(Data)
        case unavailable
    }

    /// Reconciles `flint.sleepConfig` against the actual post-commit Sleep schedule array inside
    /// `FlintSleepPair.access`, verifying `FlintDesiredRules.matchesSleep` before returning encoded
    /// bytes. Handles partial-cancel paired Sleep deletes and matured Sleep edits without ever
    /// letting `flint.sleepConfig` disagree with the surviving Sleep rules.
    private func reconciledSleepConfigData(
        for proposedRules: [FlintScheduleRule],
        candidateData: Data?,
        maturedEditIDs: Set<String>
    ) -> SleepConfigReconciliation {
        guard let defaults = env.defaults else { return .unavailable }
        return FlintSleepPair.access(defaults) { () -> SleepConfigReconciliation in
            let current: FlintSleepConfig?
            do { current = try FlintEmergencyPassRuleEffects.sleepConfiguration(from: defaults) }
            catch { return .unavailable }
            guard let current else {
                return defaults.ruleObject("flint.sleepConfig.original.adr012") == nil ? .noConfig : .unavailable
            }
            let candidate = candidateData.flatMap { try? JSONDecoder().decode(FlintSleepConfig.self, from: $0) }
            let nightRule = proposedRules.first { $0.id == FlintSleepRulesController.nightID && $0.enabled }
            let morningRule = proposedRules.first { $0.id == FlintSleepRulesController.morningID && $0.enabled }
            let hasNight = nightRule != nil
            let hasMorning = morningRule != nil

            var config: FlintSleepConfig
            if !hasNight && !hasMorning {
                config = candidate ?? current
                config.enabled = false
            } else if hasNight && !hasMorning {
                config = current
                if let candidate, maturedEditIDs.contains(FlintSleepRulesController.nightID) {
                    config.schedule = nightRule?.schedule ?? candidate.schedule
                    config.allowGroupID = candidate.allowGroupID
                    if candidate.sleepAssist != .off { config.sleepAssist = candidate.sleepAssist }
                    config.nightBreakLevel = nightRule?.breakLevel ?? candidate.nightBreakLevel
                } else {
                    config.nightBreakLevel = nightRule?.breakLevel ?? config.nightBreakLevel
                }
                config.enabled = true
                if config.sleepAssist == .off {
                    config.sleepAssist = current.sleepAssist != .off ? current.sleepAssist : .windDown
                }
                config.morningAssist = (candidate?.morningAssist == .slowUplift) ? .slowUplift : .off
            } else if !hasNight && hasMorning {
                config = current
                if let candidate, maturedEditIDs.contains(FlintSleepRulesController.morningID) {
                    config.schedule = candidate.schedule
                    config.allowGroupID = candidate.allowGroupID
                    config.morningAssistMinutes = candidate.morningAssistMinutes
                    config.morningBreakLevel = morningRule?.breakLevel ?? candidate.morningBreakLevel
                } else {
                    config.morningBreakLevel = morningRule?.breakLevel ?? config.morningBreakLevel
                }
                config.enabled = true
                config.sleepAssist = .off
                config.morningAssist = .fullAssist
            } else {
                config = current
                if let candidate {
                    if maturedEditIDs.contains(FlintSleepRulesController.nightID) {
                        config.schedule = nightRule?.schedule ?? candidate.schedule
                        config.allowGroupID = candidate.allowGroupID
                        if candidate.sleepAssist != .off { config.sleepAssist = candidate.sleepAssist }
                        config.nightBreakLevel = nightRule?.breakLevel ?? candidate.nightBreakLevel
                    }
                    if maturedEditIDs.contains(FlintSleepRulesController.morningID) {
                        config.morningAssistMinutes = candidate.morningAssistMinutes
                        config.allowGroupID = candidate.allowGroupID
                        config.morningBreakLevel = morningRule?.breakLevel ?? candidate.morningBreakLevel
                    }
                }
                config.enabled = true
                if config.sleepAssist == .off {
                    config.sleepAssist = current.sleepAssist != .off ? current.sleepAssist : .windDown
                }
                config.morningAssist = .fullAssist
                config.nightBreakLevel = nightRule?.breakLevel ?? config.nightBreakLevel
                config.morningBreakLevel = morningRule?.breakLevel ?? config.morningBreakLevel
            }

            let nextRevision = (current.revision ?? 0) + 1
            guard nextRevision < Int.max / 2 else { return .unavailable }
            config.prepareForPublication(revision: nextRevision)
            guard FlintDesiredRules.matchesSleep(config, rules: proposedRules),
                  let encoded = try? JSONEncoder().encode(config) else {
                return .unavailable
            }
            return .reconciled(encoded)
        } ?? .unavailable
    }

    /// Reconciles `flint.sleepConfig` back onto the surviving `sleep.night` / `sleep.morning` rules
    /// when a queued Sleep change is cancelled or matures without a paired `deferredSleepData` payload
    /// (`B6-P2-1`), so stale schedule, tier, morning duration, or `allowGroupID` drafts cannot persist.
    private func reconciledSleepConfigFromRules(
        for proposedRules: [FlintScheduleRule],
        changedSleepIDs: Set<String>
    ) -> SleepConfigSync {
        guard let defaults = env.defaults else { return .unavailable }
        return FlintSleepPair.access(defaults) { () -> SleepConfigSync in
            let current: FlintSleepConfig?
            do { current = try FlintEmergencyPassRuleEffects.sleepConfiguration(from: defaults) }
            catch { return .unavailable }
            guard let current else {
                return defaults.ruleObject("flint.sleepConfig.original.adr012") == nil ? .noConfig : .unavailable
            }
            let nightRule = proposedRules.first { $0.id == FlintSleepRulesController.nightID && $0.enabled }
            let morningRule = proposedRules.first { $0.id == FlintSleepRulesController.morningID && $0.enabled }
            var config = current

            if changedSleepIDs.contains(FlintSleepRulesController.nightID) {
                if let nightRule {
                    config.enabled = true
                    config.schedule = nightRule.schedule
                    config.nightBreakLevel = nightRule.breakLevel
                    if config.sleepAssist == .off { config.sleepAssist = .windDown }
                } else {
                    config.sleepAssist = .off
                    if morningRule == nil { config.enabled = false }
                }
            }

            if changedSleepIDs.contains(FlintSleepRulesController.morningID) {
                if let morningRule {
                    config.enabled = true
                    config.morningAssist = .fullAssist
                    config.morningBreakLevel = morningRule.breakLevel
                    let minutes = morningRule.schedule.windowMinutes
                    if minutes >= FlintSchedule.minimumWindowMinutes && minutes <= 720 {
                        config.morningAssistMinutes = minutes
                    }
                    if nightRule == nil {
                        config.sleepAssist = .off
                        config.schedule.daysOfWeek = morningRule.schedule.daysOfWeek
                        config.schedule.endHour = morningRule.schedule.startHour
                        config.schedule.endMinute = morningRule.schedule.startMinute
                        if config.schedule.windowMinutes < FlintSchedule.minimumWindowMinutes {
                            let fallbackStart = (morningRule.schedule.startMinuteOfDay - 9 * 60 + FlintSchedule.minutesPerDay) % FlintSchedule.minutesPerDay
                            config.schedule.startHour = fallbackStart / 60
                            config.schedule.startMinute = fallbackStart % 60
                        }
                    }
                } else {
                    if config.morningAssist == .fullAssist { config.morningAssist = .off }
                    if nightRule == nil { config.enabled = false }
                }
            }

            let selectionRule: FlintScheduleRule?
            if changedSleepIDs.contains(FlintSleepRulesController.nightID), let nightRule {
                selectionRule = nightRule
            } else if changedSleepIDs.contains(FlintSleepRulesController.morningID), let morningRule {
                selectionRule = morningRule
            } else {
                selectionRule = nightRule ?? morningRule
            }

            if let selectionRule {
                guard let groups = FlintGroupStore(projectionDefaults: defaults).loadAppGroupsIfAvailable() else {
                    return .unavailable
                }
                let currentGroupMatches = config.allowGroupID.flatMap { groupID in
                    groups.first(where: { $0.id == groupID })
                }?.selection == selectionRule.selection
                if !currentGroupMatches {
                    config.allowGroupID = groups.first(where: { $0.selection == selectionRule.selection })?.id
                }
            }

            guard config != current else { return .unchanged }
            let nextRevision = (current.revision ?? 0) + 1
            guard nextRevision < Int.max / 2 else { return .unavailable }
            config.prepareForPublication(revision: nextRevision)
            guard FlintDesiredRules.matchesSleep(config, rules: proposedRules),
                  let encoded = try? JSONEncoder().encode(config) else {
                return .unavailable
            }
            return .synced(encoded)
        } ?? .unavailable
    }

    @discardableResult
    func cancelQueued<Rule: FlintGatedRule>(_ type: Rule.Type, id: String,
                                           expected: FlintRuleProtection) -> FlintRuleMutationResult {
        withLock {
            if let expectedDelay = expected.pendingEditDelay {
                guard var all = FlintDesiredRules.load(type, key: Rule.domain, from: self.env.defaults,
                    migrating: false, recoveryDirectory: self.env.recoveryDirectory) else { return .unavailable }
                guard let index = all.firstIndex(where: { $0.id == id }),
                      var current = all[index].protection,
                      current.incarnation == expected.incarnation, current.revision == expected.revision,
                      current.pendingEditDelay == expectedDelay else { return .staleRevision }
                // Clear pendingEditDelay directly without touching discardDeletes or flint.sleepConfig.
                current.pendingEditDelay = nil
                current.revision += 1
                all[index].protection = current
                guard self.save(all) else { return .unavailable }
                self.notify()
                return .applied
            }
            let deleting = expected.queuedChange?.action == .delete
            // Cancellation must not migrate or persist a clock observation
            // ahead of the paired commit, even if staging subsequently fails.
            guard var all = deleting ? FlintDesiredRules.load(type, key: Rule.domain, from: self.env.defaults,
                migrating: false, recoveryDirectory: self.env.recoveryDirectory) : self.load(type) else { return .unavailable }
            guard let index = all.firstIndex(where: { $0.id == id }),
                  var current = all[index].protection,
                  current.incarnation == expected.incarnation, current.revision == expected.revision,
                  let queue = expected.queuedChange, current.queuedChange == queue else { return .staleRevision }
            if deleting { return self.discardDeletes(all) == nil ? .unavailable : .applied }
            // Removing a future weakening preserves the effective native revision and counters.
            // Match the stored queue itself; a discarded wait/confirmation ticket is irrelevant.
            // Reconcile persisted flint.sleepConfig atomically when cancelling a queued Sleep edit
            // so stale schedule/allowGroupID/tier drafts never linger (B6-P2-1).
            current.queuedChange = nil; current.revision += 1
            all[index].protection = current
            let saved: Bool
            if Rule.domain == .schedules,
               id == FlintSleepRulesController.nightID || id == FlintSleepRulesController.morningID {
                guard let defaults = self.env.defaults, let schedules = all as? [FlintScheduleRule] else {
                    return .unavailable
                }
                saved = FlintSleepPair.access(defaults) { () -> Bool in
                    switch self.reconciledSleepConfigFromRules(for: schedules, changedSleepIDs: [id]) {
                    case .noConfig, .unchanged:
                        return self.save(all)
                    case let .synced(sleepData):
                        return self.save(all, sleepData: sleepData)
                    case .unavailable:
                        return false
                    }
                } == true
            } else {
                saved = self.save(all)
            }
            guard saved else { return .unavailable }
            self.notify()
            return .applied
        }
    }

    @discardableResult
    func cancel<Rule: FlintGatedRule>(_ type: Rule.Type, id: String, confirmation: FlintRuleConfirmation? = nil) -> Bool {
        FlintRuleStoreLock.withLock(environment: env) {
            guard let all = self.load(type), let rule = all.first(where: { $0.id == id }),
                  let occurrence = rule.occurrence(at: self.env.clock.now(), clock: self.env.clock), let ledger = self.env.ledger() else { return false }
            return (try? ledger.transaction { state in
                let cause = Self.causeID(rule, window: occurrence)
                if let confirmation, state.harder[cause]?.pending?.operationID != confirmation.fingerprint { return false }
                state.cancelHarderWait(cause: cause); return true
            }.get()) ?? false
        } ?? false
    }

    private func harderGate(_ causes: [FlintCauseState], scope: [String], operationID: String,
                            confirmation: Bool) -> FlintRuleMutationResult {
        guard let ledger = env.ledger() else { return .unavailable }
        return (try? ledger.transaction { state -> FlintRuleMutationResult in
            let instant = FlintLedgerInstant(clock: self.env.clock)
            guard causes.allSatisfy({ $0.end.map { instant.wall < $0 } ?? false }) else { return .staleRevision }
            var remaining: TimeInterval = 0
            var required: TimeInterval = 0
            var allCommitted = true
            for cause in causes {
                if state.hasCommittedHarderWait(cause: cause.causeID, operationID: operationID) { continue }
                allCommitted = false
                required = max(required, FlintProtectionPolicy.harderWait(forCount: state.harder[cause.causeID]?.committedCount ?? 0))
                switch state.requestHarderWait(cause: cause.causeID, kind: "rule.mutation", scope: scope.sorted(),
                    operationID: operationID, at: instant) {
                case let .waiting(seconds): remaining = max(remaining, seconds)
                case .matured: break
                case .none: return .unavailable
                }
            }
            let placeholder = FlintRuleConfirmation(revision: 0, fingerprint: operationID)
            if allCommitted {
                return confirmation ? .applied : .authorizedButNotSaved(placeholder,
                    until: causes.compactMap(\.end).max() ?? instant.wall)
            }
            if remaining > 0 { return .waiting(placeholder, remaining: remaining, required: required) }
            guard confirmation else { return .waiting(placeholder, remaining: 0, required: required) }
            for cause in causes {
                if state.hasCommittedHarderWait(cause: cause.causeID, operationID: operationID) { continue }
                switch state.commitHarderWait(cause: cause.causeID, operationID: operationID, at: instant) {
                case .committed, .alreadyCommitted: break
                case .nothingPending, .notMatured: return .unavailable
                }
            }
            return .applied
        }.get()) ?? .unavailable
    }

    private func sourceFingerprint<Rule: FlintGatedRule>(_ mutation: Mutation<Rule>) throws -> String {
        if let proposed = mutation.proposed { return try proposed.fingerprint(action: mutation.action.rawValue) }
        return "delete:\(mutation.id)"
    }

    private func acceptEditDelayBatch<Rule: FlintGatedRule>(
        _ mutations: [Mutation<Rule>],
        all original: [Rule],
        decisions: [FlintProtectionDecision],
        editDelayIndices: Set<Int>,
        deferredEnds: [String: Date],
        delaySeconds: TimeInterval,
        at now: Date,
        sleepData: Data?
    ) -> FlintRuleMutationResult {
        var all = original
        let batchID = UUID()
        let anchor = FlintEditDelayAnchor(
            duration: delaySeconds,
            remainingSeconds: delaySeconds,
            instant: FlintLedgerInstant(clock: env.clock),
            reanchoredAfterReboot: false
        )
        var preflight: [Rule] = []
        var prepared: [Rule] = []
        var previous: [Rule] = []
        var accepted = false
        var hasDeferredSleepMutation = false
        var createdSleepIDs: Set<String> = []
        defer {
            rollback(preflight, previous: original)
            if !accepted { rollback(prepared, previous: original) }
        }

        for (index, mutation) in mutations.enumerated() {
            let old = all.first { $0.id == mutation.id }
            if editDelayIndices.contains(index) {
                guard var current = old, var metadata = current.protection else { return .unavailable }
                metadata.revision += 1
                let snapshot: Data?
                let fingerprint: String
                if mutation.action == .delete {
                    snapshot = nil
                    fingerprint = "delete:\(mutation.id)"
                } else {
                    guard var future = mutation.proposed else { return .unavailable }
                    var next = metadata
                    next.revision += 1
                    next.activityRevision = next.revision
                    next.usesLegacyActivityName = false
                    next.legacyRightsUntil = nil
                    next.queuedChange = nil
                    next.pendingEditDelay = nil
                    next.occurrence = nil
                    next.timeZoneID = future.protection?.timeZoneID ?? metadata.timeZoneID
                    future.protection = next
                    guard future.validationIssue == nil else { return .unavailable }
                    guard let encoded = try? JSONEncoder().encode(future),
                          let fp = try? future.fingerprint(action: mutation.action.rawValue) else { return .unavailable }
                    snapshot = encoded
                    fingerprint = fp
                }
                let isSleepRule = Rule.domain == .schedules
                    && (mutation.id == FlintSleepRulesController.nightID || mutation.id == FlintSleepRulesController.morningID)
                if isSleepRule { hasDeferredSleepMutation = true }
                metadata.pendingEditDelay = FlintPendingEditDelay(
                    action: mutation.action,
                    baseRevision: metadata.revision,
                    snapshot: snapshot,
                    fingerprint: fingerprint,
                    batchID: batchID,
                    deferredSleepData: isSleepRule ? sleepData : nil,
                    anchor: anchor,
                    status: .countingDown
                )
                current.protection = metadata
                guard current.validationIssue == nil,
                      let pos = all.firstIndex(where: { $0.id == current.id }) else { return .unavailable }
                all[pos] = current
            } else if let end = deferredEnds[mutation.id] {
                guard var current = old, var metadata = current.protection,
                      let window = current.occurrence(at: now, clock: env.clock),
                      abs(FlintRuleOccurrenceClock.display(window, for: current, clock: env.clock).end.timeIntervalSince(end)) < 1 else {
                    return .unavailable
                }
                metadata.occurrence = window
                metadata.revision += 1
                guard var future = mutation.proposed else { return .unavailable }
                var next = metadata
                next.revision += 1
                next.activityRevision = next.revision
                next.usesLegacyActivityName = false
                next.legacyRightsUntil = nil
                next.queuedChange = nil
                next.pendingEditDelay = nil
                next.occurrence = nil
                next.timeZoneID = future.protection?.timeZoneID ?? metadata.timeZoneID
                future.protection = next
                guard future.validationIssue == nil, prepare(future, replacing: nil) else { return .unavailable }
                preflight.append(future)
                guard let encoded = try? JSONEncoder().encode(future),
                      let fp = try? sourceFingerprint(mutation) else { return .unavailable }
                metadata.queuedChange = .init(
                    action: mutation.action,
                    baseRevision: metadata.revision,
                    window: window,
                    snapshot: encoded,
                    fingerprint: fp,
                    batchID: batchID.uuidString
                )
                current.protection = metadata
                guard current.validationIssue == nil,
                      let pos = all.firstIndex(where: { $0.id == current.id }) else { return .unavailable }
                all[pos] = current
            } else {
                // Defense-in-depth: never let .wait, .deferUntil, or .deny commit immediately.
                switch decisions[index] {
                case .wait, .deferUntil, .deny: return .unavailable
                case .allow, .notApplicable: break
                }
                if let old { previous.append(old) }
                guard let proposed = mutation.proposed else {
                    all.removeAll { $0.id == mutation.id }
                    continue
                }
                guard let next = successor(proposed, replacing: old, at: now),
                      prepare(next, replacing: old) else { return .unavailable }
                if Rule.domain == .schedules,
                   (mutation.id == FlintSleepRulesController.nightID || mutation.id == FlintSleepRulesController.morningID),
                   (old == nil || old?.enabled == false), next.enabled {
                    createdSleepIDs.insert(mutation.id)
                }
                prepared.append(next)
                if let pos = all.firstIndex(where: { $0.id == next.id }) { all[pos] = next }
                else { all.append(next) }
            }
        }

        guard occurrencesUnchanged(mutations, original: original, since: now) else { return .staleRevision }
        let retiring = retiringActivities(prepared, replacing: previous, at: now)
        FlintPendingRuleCleanup.record(retiring, in: env.defaults)
        // Keep flint.sleepConfig unchanged while ANY Sleep Edit Delay (.edit, .turnOff, or .delete) is pending,
        // unless a sibling Sleep window was newly created in the same batch: reconcile only the new window so
        // flint.sleepConfig satisfies matchesSleep without leaking any pending weakened Sleep draft.
        let effectiveSleepData: Data?
        if hasDeferredSleepMutation {
            if !createdSleepIDs.isEmpty {
                guard let schedules = all as? [FlintScheduleRule],
                      case let .reconciled(reconciled) = reconciledSleepConfigData(
                          for: schedules,
                          candidateData: sleepData,
                          maturedEditIDs: createdSleepIDs
                      ) else {
                    FlintPendingRuleCleanup.clear(retiring, in: env.defaults)
                    return .unavailable
                }
                effectiveSleepData = reconciled
            } else {
                effectiveSleepData = nil
            }
        } else {
            effectiveSleepData = sleepData
        }
        guard save(all, sleepData: effectiveSleepData) else {
            FlintPendingRuleCleanup.clear(retiring, in: env.defaults)
            return .unavailable
        }
        accepted = true
        finish(prepared, replacing: previous)
        notify()
        let estimatedEnd = max(now.addingTimeInterval(delaySeconds), deferredEnds.values.max() ?? now)
        return .queued(until: estimatedEnd)
    }

    private func readEditDelayState() -> FlintEditDelayReadState {
        FlintEditDelayStore.readState(defaults: env.defaults, ledger: env.ledger(), clock: env.clock)
    }

    private func acceptDeferredBatch<Rule: FlintGatedRule>(_ mutations: [Mutation<Rule>], all original: [Rule],
                                                         ends: [String: Date], at now: Date,
                                                         sleepData: Data?) -> FlintRuleMutationResult {
        guard mutations.allSatisfy({ $0.action != .delete && $0.proposed != nil }) else { return .unavailable }
        var all = original
        let batchID = UUID().uuidString
        var preflight: [Rule] = []
        var prepared: [Rule] = []
        var previous: [Rule] = []
        var accepted = false
        defer {
            rollback(preflight, previous: original)
            if !accepted { rollback(prepared, previous: original) }
        }
        for mutation in mutations {
            let old = all.first { $0.id == mutation.id }
            if let end = ends[mutation.id] {
                guard var current = old, var metadata = current.protection,
                      let window = current.occurrence(at: now, clock: env.clock),
                      abs(FlintRuleOccurrenceClock.display(window, for: current, clock: env.clock).end.timeIntervalSince(end)) < 1 else { return .unavailable }
                metadata.occurrence = window; metadata.revision += 1
                var future = mutation.proposed
                if future != nil {
                    var next = metadata
                    next.revision += 1; next.activityRevision = next.revision
                    next.usesLegacyActivityName = false; next.legacyRightsUntil = nil
                    next.queuedChange = nil; next.occurrence = nil
                    next.timeZoneID = future!.protection?.timeZoneID ?? metadata.timeZoneID
                    future!.protection = next
                    guard future!.validationIssue == nil, prepare(future!, replacing: nil) else { return .unavailable }
                    preflight.append(future!)
                }
                let snapshot = future.flatMap { try? JSONEncoder().encode($0) }
                guard future == nil || snapshot != nil,
                      let fingerprint = try? sourceFingerprint(mutation) else { return .unavailable }
                metadata.queuedChange = .init(action: mutation.action, baseRevision: metadata.revision,
                    window: window, snapshot: snapshot, fingerprint: fingerprint, batchID: batchID)
                current.protection = metadata
                guard current.validationIssue == nil, let index = all.firstIndex(where: { $0.id == current.id }) else { return .unavailable }
                all[index] = current
            } else {
                if let old { previous.append(old) }
                guard let proposed = mutation.proposed else {
                    all.removeAll { $0.id == mutation.id }; continue
                }
                guard let next = successor(proposed, replacing: old, at: now), prepare(next, replacing: old) else { return .unavailable }
                prepared.append(next)
                if let index = all.firstIndex(where: { $0.id == next.id }) { all[index] = next }
                else { all.append(next) }
            }
        }
        // All native preflights and revision fences succeeded; one domain write accepts every
        // member. Each active strict member keeps its own boundary, never a sibling's window.
        guard occurrencesUnchanged(mutations, original: original, since: now) else { return .staleRevision }
        let retiring = retiringActivities(prepared, replacing: previous, at: now)
        FlintPendingRuleCleanup.record(retiring, in: env.defaults)
        guard let end = ends.values.max(), save(all, sleepData: sleepData) else {
            FlintPendingRuleCleanup.clear(retiring, in: env.defaults)
            return .unavailable
        }
        accepted = true
        finish(prepared, replacing: previous)
        notify()
        return .queued(until: end)
    }

    private func occurrencesUnchanged<Rule: FlintGatedRule>(_ mutations: [Mutation<Rule>],
                                                           original: [Rule], since start: Date) -> Bool {
        let now = env.clock.now()
        return mutations.allSatisfy { mutation in
            guard let old = original.first(where: { $0.id == mutation.id }) else { return true }
            // The original frozen window identifies the preview; a boundary crossed during
            // native preflight invalidates it even when wall time did not advance normally.
            return old.protection?.occurrence == old.occurrence(at: now, clock: env.clock)
        }
    }

    private func successor<Rule: FlintGatedRule>(_ proposed: Rule, replacing old: Rule?, at now: Date) -> Rule? {
        var next = proposed
        var metadata = old?.protection ?? .init(
            timeZoneID: next.protection?.timeZoneID ?? env.clock.calendar().timeZone.identifier,
            requiresTierReview: next.protection?.requiresTierReview ?? false
        )
        let impact = old.flatMap { try? next.impact(comparedTo: $0, at: now, clock: env.clock) }
        let skipOnly = old.map { Self.isSkipOnlyChange(from: $0, to: next) } ?? false
        let timeline = old.map { FlintRuleOccurrenceClock.date(for: $0, clock: env.clock) } ?? now
        metadata.revision = (old?.revision ?? 0) + 1
        if (impact != .cosmetic && !skipOnly) || old?.enabled != next.enabled {
            metadata.activityRevision = metadata.revision; metadata.usesLegacyActivityName = false
        }
        metadata.contractVersion = 12
        metadata.timeZoneID = next.protection?.timeZoneID ?? metadata.timeZoneID
        metadata.queuedChange = nil
        metadata.pendingEditDelay = nil
        metadata.legacyRightsUntil = next.enabled && old?.enabled == true ? old?.protection?.legacyRightsUntil : nil
        if var schedule = next as? FlintScheduleRule, let storedSkip = schedule.skippedOccurrence {
            schedule.protection = metadata
            if !schedule.enabled || schedule.validSkippedWindow != storedSkip || storedSkip.end <= timeline {
                schedule.skippedOccurrence = nil
                guard let updated = schedule as? Rule else { return nil }
                next = updated
            }
        }
        if let window = old?.occurrence(at: now, clock: env.clock), next.enabled {
            if impact == .weaken {
                metadata.occurrence = next.templateOccurrence(at: timeline).map { .init(start: window.start, end: $0.end) }
            } else {
                metadata.occurrence = .init(start: window.start,
                    end: max(window.end, next.templateOccurrence(at: timeline)?.end ?? window.end))
            }
        } else { metadata.occurrence = next.templateOccurrence(at: timeline) }
        if impact != .strengthen, let queued = old?.protection?.queuedChange {
            guard let preserved = rebase(queued, type: Rule.self, revision: metadata.revision,
                end: max(queued.window.end, metadata.occurrence?.end ?? queued.window.end)) else { return nil }
            metadata.queuedChange = preserved
        }
        // Cosmetic rename (enabled unchanged) preserves pendingEditDelay — rebasing valid payloads
        // and retaining `.corruptSentinel` so fail-closed corruption cannot be wiped by renaming.
        // `.strengthen` and `setEnabled(true)` clear pendingEditDelay.
        if impact == .cosmetic, old?.enabled == next.enabled, let pending = old?.protection?.pendingEditDelay {
            if pending.isValid {
                guard let preserved = rebaseEditDelay(pending, type: Rule.self, newName: next.name, revision: metadata.revision) else {
                    return nil
                }
                metadata.pendingEditDelay = preserved
            } else {
                metadata.pendingEditDelay = .corruptSentinel
            }
        }
        if metadata.occurrence?.identity != old?.protection?.occurrence?.identity {
            metadata.allFiniteGuard = metadata.occurrence.flatMap { _ in FlintRemovalGuardSettings.captureFinite(defaults: env.defaults) }
            metadata.removalGuard = metadata.occurrence.map { _ in
                next.breakLevel == .hardcore && env.captureRemovalGuard(env.defaults)
            }
            metadata.hardcoreGeneration = metadata.removalGuard == true ? FlintRemovalGuardSettings.hardcoreGeneration(env.defaults) : nil
        } else if old?.breakLevel != .hardcore && next.breakLevel == .hardcore && metadata.occurrence != nil {
            let captured = env.captureRemovalGuard(env.defaults)
            metadata.removalGuard = captured
            metadata.hardcoreGeneration = captured ? FlintRemovalGuardSettings.hardcoreGeneration(env.defaults) : nil
        }
        next.protection = metadata
        FlintRuleOccurrenceClock.observe(&next, clock: env.clock)
        return next.validationIssue == nil ? next : nil
    }

    private func rebaseEditDelay<Rule: FlintGatedRule>(
        _ pending: FlintPendingEditDelay,
        type: Rule.Type,
        newName: String,
        revision: Int
    ) -> FlintPendingEditDelay? {
        var payload = pending.snapshot
        var fingerprint = pending.fingerprint
        if pending.action != .delete {
            guard let bytes = pending.snapshot,
                  var future = try? JSONDecoder().decode(type, from: bytes) else { return nil }
            future.protection?.revision = revision + 1
            future.protection?.activityRevision = revision + 1
            if var schedule = future as? FlintScheduleRule {
                schedule.name = newName
                guard let updated = schedule as? Rule else { return nil }
                future = updated
            } else if var limit = future as? FlintLimitRule {
                limit.name = newName
                guard let updated = limit as? Rule else { return nil }
                future = updated
            } else if var open = future as? FlintOpenLimitRule {
                open.name = newName
                guard let updated = open as? Rule else { return nil }
                future = updated
            }
            guard let encoded = try? JSONEncoder().encode(future),
                  let nextFP = try? future.fingerprint(action: pending.action.rawValue) else { return nil }
            payload = encoded
            fingerprint = nextFP
        }
        return FlintPendingEditDelay(
            action: pending.action,
            baseRevision: revision,
            snapshot: payload,
            fingerprint: fingerprint,
            batchID: pending.batchID,
            deferredSleepData: pending.deferredSleepData,
            anchor: pending.anchor,
            status: pending.status
        )
    }

    private func rebase<Rule: FlintGatedRule>(_ queue: FlintQueuedRuleChange, type: Rule.Type,
                                             revision: Int, end: Date) -> FlintQueuedRuleChange? {
        var payload: Data?
        if queue.action != .delete {
            guard let bytes = queue.snapshot, var future = try? JSONDecoder().decode(type, from: bytes) else { return nil }
            future.protection?.revision = revision + 1; future.protection?.activityRevision = revision + 1
            guard let encoded = try? JSONEncoder().encode(future) else { return nil }
            payload = encoded
        }
        var result = FlintQueuedRuleChange(action: queue.action, baseRevision: revision,
            window: .init(start: queue.window.start, end: end), snapshot: payload,
            fingerprint: queue.fingerprint, batchID: queue.batchID)
        result.failureReason = queue.failureReason
        result.previousNightAssist = queue.previousNightAssist
        return result
    }

    private func prepare<Rule: FlintGatedRule>(_ next: Rule, replacing old: Rule?) -> Bool {
        guard next.enabled else { return true }
        _ = FlintWebRestrictionRuleAdapter.freeze([next], environment: env, existingWebStores: env.existingWebStores)
        if next.activityName == old?.activityName { return true } // cosmetic: no restart/counter reset
        // A one-shot whose window is already over on its trusted timeline has nothing left to
        // arm (e.g. a queued change applied at its end, or an edit of a finished one-shot).
        // Registering its past non-repeating interval could only be refused or fire stale.
        if let window = next.absoluteWindow, FlintRuleOccurrenceClock.isOver(window, for: next, clock: env.clock) {
            return true
        }
        if let old = old as? FlintLimitRule, old.enabled, old.occurrence(at: env.clock.now(), clock: env.clock) != nil {
            if #available(iOS 17.4, *) {} else { return false } // cannot reset already-used daily usage
        }
        let request = next.registration(clock: env.clock)
        do {
            try env.center.startMonitoring(.init(request.name), during: request.schedule, events: request.events)
            guard env.center.activities.contains(.init(request.name)), env.center.schedule(for: .init(request.name)) != nil else {
                env.center.stopMonitoring([.init(request.name)]); return false
            }
            return true
        } catch { return false }
    }

    private func rollback<Rule: FlintGatedRule>(_ prepared: [Rule], previous: [Rule]) {
        let oldNames = Set(previous.map(\.activityName))
        let names = prepared.filter { $0.enabled && !oldNames.contains($0.activityName) }.map { DeviceActivityName($0.activityName) }
        if !names.isEmpty { env.center.stopMonitoring(names) }
    }

    private func retiringActivities<Rule: FlintGatedRule>(
        _ prepared: [Rule],
        replacing old: [Rule],
        at now: Date,
        resetTimeBudget: Bool = false
    ) -> [String] {
        old.compactMap { previous in
            let replacement = prepared.first { $0.id == previous.id }
            let disablesOrDeletes = replacement?.enabled != true
            let movesToInactiveWindow = replacement?.enabled == true
                && (replacement?.window != nil || replacement?.absoluteWindow != nil)
                && replacement?.occurrence(at: now, clock: env.clock) == nil
                && (replacement?.activityName != previous.activityName || previous.occurrence(at: now, clock: env.clock) != nil)
            let resetsLimitBudget = resetTimeBudget
                && (replacement as? FlintLimitRule).map { $0.enabled && $0.thresholdMinutes > 0 } == true
            guard disablesOrDeletes || movesToInactiveWindow || resetsLimitBudget else { return nil }
            if disablesOrDeletes {
                let previousOccurrence = previous.occurrence(at: now, clock: env.clock)
                let legacyRights = previous.protection?.legacyRightsUntil.map {
                    FlintRuleOccurrenceClock.date(for: previous, clock: env.clock) < $0
                } ?? false
                if previous.breakLevel == .hardcore, previousOccurrence != nil, !legacyRights {
                    return nil
                }
            }
            return previous.activityName
        }
    }

    private func finish<Rule: FlintGatedRule>(_ prepared: [Rule], replacing old: [Rule], resetTimeBudget: Bool = false) {
        let now = env.clock.now()
        var retiredPending: [String] = []
        for rule in prepared where rule.enabled {
            if let schedule = rule as? FlintScheduleRule, schedule.occurrence(at: env.clock.now(), clock: env.clock) != nil {
                env.applyProtection(schedule)
            } else if let limit = rule as? FlintLimitRule {
                if limit.thresholdMinutes == 0 || (!resetTimeBudget && old.compactMap({ $0 as? FlintLimitRule })
                    .contains(where: { $0.id == rule.id && env.timeLimitIsShielded($0, now) })) {
                    // Strengthening keeps an exhausted shield. A cosmetic edit below quota
                    // never exhausts the allowance; a due future revision starts a fresh day.
                    env.applyProtection(limit)
                    env.markLimitThreshold(limit, now)
                } else if resetTimeBudget {
                    env.clearStore(limit.storeName)
                    env.clearLimitThreshold(limit.id)
                }
            } else if let open = rule as? FlintOpenLimitRule { env.applyProtection(open) }
        }
        for previous in old {
            let replacement = prepared.first { $0.id == previous.id }
            let previousOccurrence = previous.occurrence(at: now, clock: env.clock)
            let legacyRights = previous.protection?.legacyRightsUntil.map {
                FlintRuleOccurrenceClock.date(for: previous, clock: env.clock) < $0
            } ?? false
            if replacement?.enabled != true, previous.breakLevel == .hardcore,
               previousOccurrence != nil, !legacyRights {
                // Defense at the native retirement boundary as well as the policy gate:
                // a wall jump is never permission to clear/stop an active Hardcore cause.
                env.record(Rule.domain.domain, .init(enabled: old.filter(\.enabled).count,
                    attempted: 0, armed: 0, failures: [.init(activityName: previous.activityName,
                        reason: "Active Hardcore protection retained until its trusted occurrence end.")]))
                continue
            }
            let clearedForInactive = replacement?.enabled != true
                || ((replacement?.window != nil || replacement?.absoluteWindow != nil)
                    && replacement?.occurrence(at: env.clock.now(), clock: env.clock) == nil)
            if clearedForInactive {
                env.clearStore(previous.storeName)
                if previous.kind == .timeLimit { env.clearLimitThreshold(previous.id) }
            }
            let resetLimitBudget = resetTimeBudget
                && (replacement as? FlintLimitRule).map { $0.enabled && $0.thresholdMinutes > 0 } == true
            if replacement?.activityName != previous.activityName || replacement?.enabled != true {
                env.center.stopMonitoring([.init(previous.activityName)])
                retiredPending.append(previous.activityName)
            } else if clearedForInactive || resetLimitBudget {
                retiredPending.append(previous.activityName)
            }
        }
        FlintPendingRuleCleanup.clear(retiredPending, in: env.defaults)
    }

    private func matchesSleepIntent<Rule: FlintGatedRule>(_ all: [Rule]) -> Bool {
        guard let defaults = env.defaults, let schedules = all as? [FlintScheduleRule] else { return false }
        return FlintDesiredRules.sleepIntentIsReadable(in: defaults, proposed: schedules)
    }

    private func save<Rule: FlintGatedRule>(_ all: [Rule], sleepData: Data? = nil) -> Bool {
        if Rule.domain == .schedules, sleepData == nil {
            guard let defaults = env.defaults else { return false }
            return FlintSleepPair.access(defaults) {
                self.matchesSleepIntent(all) && self.env.acceptSave()
                    && FlintDesiredRules.save(all, key: Rule.domain, to: defaults)
            } == true
        }
        return env.acceptSave() && FlintDesiredRules.save(all, key: Rule.domain, to: env.defaults, sleepData: sleepData)
    }
    private func load<Rule: FlintGatedRule>(_ type: Rule.Type, freezing: Bool = false) -> [Rule]? {
        guard let rules = env.observedRules(type) else { return nil }
        return freezing ? env.freezeOccurrences(rules) : rules
    }
    private func withLock(_ body: () -> FlintRuleMutationResult) -> FlintRuleMutationResult {
        FlintRuleStoreLock.withLock(environment: env, body) ?? .unavailable
    }
    private func notify() {
        env.ordinaryPolicyDidChange()
        FlintRuleStoreLock.afterUnlock(environment: env) {
            self.env.reconcileRemovalGuard()
            self.env.publishStatus()
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
        }
    }
    private func recordLateQueues<Rule: FlintGatedRule>(_ applied: [Rule], remaining: [Rule]) {
        let notes = applied.compactMap { rule -> FlintArmingHealth.Failure? in
            guard let queue = rule.protection?.queuedChange,
                  FlintRuleOccurrenceClock.date(for: rule, clock: env.clock).timeIntervalSince(queue.window.end) > 60 else { return nil }
            // This minute is a diagnostic threshold, never a grace period or release authority.
            let formatter = DateFormatter()
            formatter.timeZone = rule.zone; formatter.dateStyle = .medium; formatter.timeStyle = .short
            return .init(activityName: "queued.\(rule.id)",
                reason: "Queued change to \(rule.name) applied late (due \(formatter.string(from: queue.window.end))).")
        }
        guard !notes.isEmpty else { return }
        FlintRuleStoreLock.afterUnlock(environment: env) {
            // A containing reload records native observations before unlocking. Preserve that
            // report and append a diagnostic that cannot masquerade as an activity failure.
            var report = self.env.loadHealth().domains[Rule.domain.domain]
                ?? .init(enabled: remaining.filter(\.enabled).count, attempted: 0, armed: 0, failures: [])
            let keys = Set(notes.map(\.activityName))
            report.failures.removeAll { keys.contains($0.activityName) }
            report.failures.append(contentsOf: notes)
            report.updatedAt = self.env.clock.now()
            self.env.recordState(Rule.domain.domain, report)
        }
    }
    static func causeID<Rule: FlintGatedRule>(_ rule: Rule, window: FlintRuleWindow?) -> String {
        "\(Rule.domain.rawValue):\(rule.id):\(rule.protection?.incarnation ?? "legacy")@\(window?.identity ?? "inactive")"
    }

    private static func isSkipOnlyChange<Rule: FlintGatedRule>(from old: Rule, to next: Rule) -> Bool {
        guard let oldSchedule = old as? FlintScheduleRule,
              let nextSchedule = next as? FlintScheduleRule,
              oldSchedule.skippedOccurrence != nextSchedule.skippedOccurrence else {
            return false
        }
        var strippedOld = oldSchedule
        strippedOld.skippedOccurrence = nil
        strippedOld.protection = nil
        var strippedNext = nextSchedule
        strippedNext.skippedOccurrence = nil
        strippedNext.protection = nil
        return strippedOld == strippedNext
            && oldSchedule.protection?.timeZoneID == nextSchedule.protection?.timeZoneID
    }
}
#endif
