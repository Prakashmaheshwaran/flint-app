import Foundation
import CryptoKit
#if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
import FamilyControls
import DeviceActivity
import ManagedSettings

protocol FlintGatedRule: Codable, Equatable, Identifiable where ID == String {
    static var domain: FlintRuleStoreKey { get }
    var name: String { get }
    var enabled: Bool { get set }
    var breakLevel: BreakLevel { get }
    var selection: FamilyActivitySelection { get }
    var protection: FlintRuleProtection? { get set }
    var activityName: String { get }
    var storeName: String { get }
    var kind: FlintCauseState.Kind { get }
    var window: FlintSchedule? { get }
    var absoluteWindow: FlintRuleWindow? { get }
    var skippedWindow: FlintRuleWindow? { get }
    var allowList: Bool { get }
    var budget: Int? { get }
    var legacyTierNeedsReview: Bool { get }
}

extension FlintGatedRule {
    static var storedKeys: Set<String> {
        let common: Set<String> = ["id", "name", "enabled", "breakLevel", "selection", "protection"]
        switch domain {
        case .schedules: return common.union(["schedule", "allowListMode", "oneShot", "skippedOccurrence"])
        case .limits: return common.union(["thresholdMinutes", "tierNeedsReview"])
        case .openLimits: return common.union(["opensAllowed", "tierNeedsReview"])
        }
    }
    var revision: Int { protection?.revision ?? 0 }
    var absoluteWindow: FlintRuleWindow? { nil }
    var skippedWindow: FlintRuleWindow? { nil }
    var allowList: Bool { false }
    var legacyTierNeedsReview: Bool { false }
    var zone: TimeZone { TimeZone(identifier: protection?.timeZoneID ?? TimeZone.current.identifier) ?? .current }
    var ruleCalendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }

    /// Fail-closed validation of a persisted single-occurrence skip: only honored for enabled
    /// recurring non-sleep schedules when the window is finite, <= 26h, and matches a real
    /// resolved occurrence in the rule's saved `protection.timeZoneID`.
    var validSkippedWindow: FlintRuleWindow? {
        guard Self.domain == .schedules,
              enabled,
              absoluteWindow == nil,
              !id.hasPrefix("sleep."),
              let window,
              let skipped = skippedWindow,
              skipped.start.timeIntervalSinceReferenceDate.isFinite,
              skipped.end.timeIntervalSinceReferenceDate.isFinite,
              skipped.isValid,
              skipped.end.timeIntervalSince(skipped.start) <= FlintProtectionConstants.maximumOccurrenceDuration else {
            return nil
        }
        guard let resolved = FlintScheduleWindow.resolve(window, at: skipped.start, calendar: ruleCalendar)?.current,
              resolved.start == skipped.start,
              resolved.end == skipped.end else {
            return nil
        }
        return skipped
    }

    /// Current commitment, including an unspent budget / live credit. Never uses shield visibility.
    func occurrence(at now: Date, clock: FlintClock? = nil) -> FlintRuleWindow? {
        var resolved = clock ?? .system
        resolved.now = { now }
        return FlintRuleOccurrenceClock.current(for: self, clock: resolved)
    }

    func templateOccurrence(at now: Date) -> FlintRuleWindow? {
        guard enabled else { return nil }
        if let absoluteWindow { return absoluteWindow.contains(now) ? absoluteWindow : nil }
        let calendar = ruleCalendar
        guard let window else {
            guard let day = calendar.dateInterval(of: .day, for: now) else { return nil }
            return .init(start: day.start, end: day.end)
        }
        guard let interval = FlintScheduleWindow.resolve(window, at: now, calendar: calendar)?.current else { return nil }
        let candidate = FlintRuleWindow(start: interval.start, end: interval.end)
        if let skipped = validSkippedWindow, candidate == skipped {
            return nil
        }
        return candidate
    }

    func previewWindow(at wall: Date, clock: FlintClock? = nil) -> FlintRuleWindow? {
        var resolved = clock ?? .system; resolved.now = { wall }
        let now = FlintRuleOccurrenceClock.date(for: self, clock: resolved)
        guard enabled else { return nil }
        if let current = occurrence(at: wall, clock: resolved) { return current }
        if let absoluteWindow { return absoluteWindow.end > now ? absoluteWindow : nil }
        if let current = templateOccurrence(at: now) { return current }
        guard let window, let resolvedWindows = FlintScheduleWindow.resolve(window, at: now, calendar: ruleCalendar) else { return nil }
        let skipped = validSkippedWindow
        if let next = resolvedWindows.upcoming.first(where: { interval in
            guard let skipped else { return true }
            return FlintRuleWindow(start: interval.start, end: interval.end) != skipped
        }) {
            return .init(start: next.start, end: next.end)
        }
        if let skipped,
           let afterSkip = FlintScheduleWindow.resolve(window, at: skipped.end, calendar: ruleCalendar)?.next {
            return .init(start: afterSkip.start, end: afterSkip.end)
        }
        return nil
    }

    func snapshot(end: Date?) throws -> FlintProtectionSnapshot<String> {
        func keys<T: Encodable>(_ set: Set<T>) throws -> Set<String> {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            return try Set(set.map { try encoder.encode($0).base64EncodedString() })
        }
        let mode: FlintProtectionSnapshot<String>.Mode
        if allowList { mode = .allowList(allowedApplications: try keys(selection.applicationTokens)) }
        else {
            mode = .blockList(applications: try keys(selection.applicationTokens),
                categories: try keys(selection.categoryTokens), webDomains: try keys(selection.webDomainTokens))
        }
        return .init(mode: mode, tier: breakLevel, end: end, budget: budget)
    }

    func impact(comparedTo old: Self, at now: Date, clock: FlintClock? = nil) throws -> FlintEditImpact {
        // Opaque categories, mode flips and moved windows/zones cannot prove dominance (§2).
        if allowList != old.allowList || selection.categoryTokens != old.selection.categoryTokens
            || selection.includeEntireCategory != old.selection.includeEntireCategory
            || protection?.timeZoneID != old.protection?.timeZoneID {
            return .weaken
        }
        if absoluteWindow != old.absoluteWindow {
            guard let before = old.absoluteWindow, let after = absoluteWindow,
                  before.start == after.start, after.end >= before.end else { return .weaken }
        }
        var skipStrengthened = false
        if skippedWindow != old.skippedWindow {
            if skippedWindow != nil { return .weaken }
            skipStrengthened = true
        }
        var windowStrengthened = false
        if let a = old.window, let b = window, a != b {
            let oldDays = a.daysOfWeek.isEmpty ? Set(1...7) : a.daysOfWeek
            let newDays = b.daysOfWeek.isEmpty ? Set(1...7) : b.daysOfWeek
            guard newDays.isSuperset(of: oldDays), a.startMinuteOfDay == b.startMinuteOfDay,
                  b.windowMinutes >= a.windowMinutes else { return .weaken }
            windowStrengthened = newDays != oldDays || b.windowMinutes > a.windowMinutes
        } else if (old.window == nil) != (window == nil) { return .weaken }
        var resolved = clock ?? .system; resolved.now = { now }
        let timeline = FlintRuleOccurrenceClock.date(for: old, clock: resolved)
        let oldEnd = old.occurrence(at: now, clock: resolved)?.end
        let newEnd = (oldEnd == nil && skipStrengthened)
            ? nil
            : (templateOccurrence(at: timeline)?.end ?? oldEnd)
        let impact = FlintProtectionPolicy.editImpact(from: try old.snapshot(end: oldEnd),
            to: try snapshot(end: newEnd))
        if impact == .cosmetic, windowStrengthened || skipStrengthened { return .strengthen }
        return impact
    }

    func fingerprint(action: String, includeName: Bool = true) throws -> String {
        func keys<T: Encodable>(_ set: Set<T>) throws -> [String] {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            return try set.map { try encoder.encode($0).base64EncodedString() }.sorted()
        }
        // Canonical arrays: encoding Swift Sets directly is process-order dependent.
        var parts = [action, id, includeName ? name : "", enabled.description, breakLevel.rawValue, allowList.description,
                     selection.includeEntireCategory.description,
                     protection?.timeZoneID ?? TimeZone.current.identifier, budget.map(String.init) ?? "none"]
        if let window {
            parts += [window.daysOfWeek.sorted().map(String.init).joined(separator: ","),
                      String(window.startMinuteOfDay), String(window.endMinuteOfDay)]
        }
        if let absoluteWindow {
            parts += [String(absoluteWindow.start.timeIntervalSince1970), String(absoluteWindow.end.timeIntervalSince1970)]
        }
        if let skippedWindow {
            parts += ["skipped", String(skippedWindow.start.timeIntervalSince1970), String(skippedWindow.end.timeIntervalSince1970)]
        }
        parts += ["applications"] + (try keys(selection.applicationTokens))
        parts += ["categories"] + (try keys(selection.categoryTokens))
        parts += ["domains"] + (try keys(selection.webDomainTokens))
        return SHA256.hash(data: try JSONEncoder().encode(parts)).map { String(format: "%02x", $0) }.joined()
    }

    var validationIssue: String? {
        guard !id.isEmpty, id.utf8.count <= 100 else { return "Invalid rule identity." }
        if let protection, !protection.isValid { return "Saved rule version is unavailable." }
        if let absoluteWindow, !absoluteWindow.isValid { return "Choose a finite window of at most 26 hours." }
        if let window, let issue = window.issues.first { return issue.message }
        if let budget, budget < 0 { return "The daily allowance cannot be negative." }
        if kind == .timeLimit, let budget, budget > Int.max / 60 { return "The daily allowance cannot be represented safely." }
        return nil
    }

    /// Repeating local-zone schedule for recurring rules when no finite or discontinuity carrier
    /// is active. Returns `nil` for one-shot rules (`absoluteWindow != nil`).
    var repeatingBaseSchedule: DeviceActivitySchedule? {
        guard absoluteWindow == nil else { return nil }
        if let window {
            return .init(
                intervalStart: .init(timeZone: zone, hour: window.startHour, minute: window.startMinute),
                intervalEnd: .init(timeZone: zone, hour: window.endHour, minute: window.endMinute),
                repeats: true
            )
        }
        return .init(
            intervalStart: .init(timeZone: zone, hour: 0, minute: 0),
            intervalEnd: .init(timeZone: zone, hour: 23, minute: 59, second: 59),
            repeats: true
        )
    }

    /// Returns the active occurrence when a recurring schedule is inside a DST fall-back
    /// repeated-hour end tail (`firstEnd < active.end`) with no wall discontinuity, so the rule
    /// switches to a finite Gregorian UTC tail carrier until the real `.last` end.
    /// Uses `max(timeline, clock.now()) >= firstEnd` so benign `<= 5s` positive wall drift
    /// (within `FlintTimeIntegrity.discontinuityThreshold`) still triggers the UTC tail carrier.
    func dstFallBackTailWindow(clock: FlintClock) -> FlintRuleWindow? {
        guard absoluteWindow == nil,
              !FlintRuleOccurrenceClock.hasDiscontinuity(for: self, clock: clock),
              let window,
              let active = occurrence(at: clock.now(), clock: clock),
              let firstEnd = FlintScheduleWindow.endpoint(
                  hour: window.endHour,
                  minute: window.endMinute,
                  day: active.end,
                  calendar: ruleCalendar,
                  repeated: .first
              ),
              firstEnd < active.end,
              max(FlintRuleOccurrenceClock.date(for: self, clock: clock), clock.now()) >= firstEnd else {
            return nil
        }
        return active
    }

    func isInDSTFallBackTail(clock: FlintClock) -> Bool {
        dstFallBackTailWindow(clock: clock) != nil
    }

    func registration(clock: FlintClock? = nil) -> FlintActivityRegistration {
        let schedule: DeviceActivitySchedule
        let carrier: FlintRuleWindow?
        if let clock, FlintRuleOccurrenceClock.hasDiscontinuity(for: self, clock: clock) {
            carrier = (previewWindow(at: clock.now(), clock: clock) ?? absoluteWindow).map {
                var displayed = FlintRuleOccurrenceClock.display($0, for: self, clock: clock)
                if window == nil && absoluteWindow == nil && occurrence(at: clock.now(), clock: clock) != nil {
                    if let realign = protection?.postRebootRealign, realign.isValid,
                       FlintRuleOccurrenceClock.date(for: self, clock: clock) < realign.bridgeEnd {
                        if abs(displayed.end.timeIntervalSince(realign.targetMidnight)) <= FlintTimeIntegrity.discontinuityThreshold {
                            displayed.end = realign.targetMidnight
                        }
                        if let bridgeStart = realign.bridgeStart {
                            let shiftedStart = displayed.end.addingTimeInterval(-realign.targetMidnight.timeIntervalSince(bridgeStart))
                            if shiftedStart <= FlintSessionAutoClearPlan.wholeSecond(atOrAfter: clock.now()),
                               shiftedStart < displayed.end {
                                displayed.start = min(displayed.start, shiftedStart)
                            } else if displayed.start > clock.now() {
                                displayed.start = min(displayed.start, clock.now())
                            }
                        } else if displayed.start > clock.now() {
                            displayed.start = min(displayed.start, protection?.timeAnchor?.wall ?? clock.now())
                        }
                    } else if displayed.start > clock.now() {
                        displayed.start = min(displayed.start, protection?.timeAnchor?.wall ?? clock.now())
                    }
                }
                return displayed
            }
        } else if let clock, let active = dstFallBackTailWindow(clock: clock) {
            // During a DST fall-back repeated-hour end (`firstEnd < active.end`), iOS fires
            // `intervalDidEnd` on the first local end (`prematureEnd`). Switch to a finite
            // Gregorian UTC tail carrier for the active occurrence so background release runs
            // at the real `.last` end and `FlintRemovalGuardInventory.verify` stays aligned.
            carrier = FlintRuleOccurrenceClock.display(active, for: self, clock: clock)
        } else { carrier = absoluteWindow }
        if let absoluteWindow = carrier {
            // Native components have whole-second precision. Round forward so a corrected
            // carrier cannot fire before the logical start/end due to truncation.
            // Use explicit Gregorian UTC so finite one-shot and discontinuity carriers never
            // collapse (`nextInterval == nil`) or end 1h early across DST fall-back repeated hours.
            var utcGregorian = Calendar(identifier: .gregorian)
            let gmt = TimeZone(secondsFromGMT: 0)!
            utcGregorian.timeZone = gmt
            var start = utcGregorian.dateComponents([.year, .month, .day, .hour, .minute, .second],
                from: FlintSessionAutoClearPlan.wholeSecond(atOrAfter: absoluteWindow.start))
            var end = utcGregorian.dateComponents([.year, .month, .day, .hour, .minute, .second],
                from: FlintSessionAutoClearPlan.wholeSecond(atOrAfter: absoluteWindow.end))
            start.calendar = utcGregorian; end.calendar = utcGregorian
            start.timeZone = gmt; end.timeZone = gmt
            schedule = .init(intervalStart: start, intervalEnd: end, repeats: false)
        } else if let repeating = repeatingBaseSchedule {
            schedule = repeating
        } else {
            schedule = .init(intervalStart: .init(timeZone: zone, hour: 0, minute: 0),
                intervalEnd: .init(timeZone: zone, hour: 23, minute: 59, second: 59), repeats: true)
        }
        var request = FlintActivityRegistration(name: activityName, schedule: schedule)
        if let limit = self as? FlintLimitRule {
            let event: DeviceActivityEvent
            if #available(iOS 17.4, *) {
                event = .init(applications: selection.applicationTokens, categories: selection.categoryTokens,
                    webDomains: selection.webDomainTokens, threshold: .init(minute: max(1, limit.thresholdMinutes)),
                    includesPastActivity: true)
            } else {
                event = .init(applications: selection.applicationTokens, categories: selection.categoryTokens,
                    webDomains: selection.webDomainTokens, threshold: .init(minute: max(1, limit.thresholdMinutes)))
            }
            request.events = [.init(limit.eventName): event]
        }
        return request
    }
}

extension FlintScheduleRule: FlintGatedRule {
    static var domain: FlintRuleStoreKey { .schedules }
    var activityName: String { monitorName }
    var kind: FlintCauseState.Kind { id.hasPrefix("sleep.") ? .sleep : (oneShot == nil ? .recurringSchedule : .oneShotSchedule) }
    var window: FlintSchedule? { schedule }
    var absoluteWindow: FlintRuleWindow? { oneShot }
    var skippedWindow: FlintRuleWindow? { skippedOccurrence }
    var allowList: Bool { allowListMode }
    var budget: Int? { nil }

    /// Display-only projection of the same saved-zone/frozen-window calculation used by the
    /// arbiter. Editors must still submit mutations to the controller for commit-time checks.
    public func currentOccurrence(at date: Date = Date(), clock: FlintClock = .system) -> FlintRuleWindow? {
        var resolved = clock; resolved.now = { date }
        return occurrence(at: date, clock: resolved).map { FlintRuleOccurrenceClock.display($0, for: self, clock: resolved) }
    }
}

extension FlintLimitRule: FlintGatedRule {
    static var domain: FlintRuleStoreKey { .limits }
    var kind: FlintCauseState.Kind { .timeLimit }
    var window: FlintSchedule? { nil }
    var budget: Int? { thresholdMinutes }
    var legacyTierNeedsReview: Bool { tierNeedsReview == true }
}

extension FlintOpenLimitRule: FlintGatedRule {
    static var domain: FlintRuleStoreKey { .openLimits }
    var kind: FlintCauseState.Kind { .openLimit }
    var window: FlintSchedule? { nil }
    var budget: Int? { opensAllowed }
    var legacyTierNeedsReview: Bool { tierNeedsReview == true }
}

/// Every write completely assigns the fields this store owns. A mode flip must not retain
/// .all() domains or old explicit app shields (R-35, PC-11/65).
enum FlintRuleShield {
    static func verified(_ rule: FlintScheduleRule, active: Bool) -> Bool {
        let status = AuthorizationCenter.shared.authorizationStatus
        guard status.flintAllowsScreenTime else { return false }
        let store = FlintManagedRuleShieldWriter(store: ManagedSettingsStore(named: .init(rule.storeName)))
        if !active { return matches(rule, selection: nil, store: store) }
        guard FlintSelectionValidation.armIssue(for: rule.selection, context: rule.allowList ? .allowList : .blockList) == nil,
              let selection = FlintOrdinaryBreaks.verifiedSelection(rule.selection, storeName: rule.storeName,
                                                                   allowList: rule.allowList) else { return false }
        return matches(rule, selection: selection, store: store)
    }

    /// nil means inactive. An active selection can also be empty during a break.
    static func matches(_ rule: FlintScheduleRule, selection: FamilyActivitySelection?,
                        store: FlintRuleShieldReading) -> Bool {
        guard let selection else {
            return store.currentApplications == nil && store.currentApplicationCategories == nil
                && store.currentWebDomains == nil && store.currentWebDomainCategories == nil
        }
        if rule.allowList {
            return store.currentApplications == nil && store.currentWebDomains == nil
                && store.currentApplicationCategories == .all(except: selection.applicationTokens)
                && store.currentWebDomainCategories == .all()
        }
        return store.currentApplications == (selection.applicationTokens.isEmpty ? nil : selection.applicationTokens)
            && store.currentWebDomains == (selection.webDomainTokens.isEmpty ? nil : selection.webDomainTokens)
            && store.currentApplicationCategories == (selection.categoryTokens.isEmpty ? nil : .specific(selection.categoryTokens))
            && store.currentWebDomainCategories == nil
    }

    @discardableResult
    static func apply<Rule: FlintGatedRule>(_ rule: Rule, clock: FlintClock = .system) -> Bool {
        FlintSessionController().withTransition {
            guard FlintPassRecoveryGate.read().permitsApplication else { return false }
            applyLocked(rule, clock: clock)
            return true
        } ?? false
    }

    static func applyLocked<Rule: FlintGatedRule>(_ rule: Rule, clock: FlintClock,
        applyShield: (() -> Void)? = nil, readWeb: () -> FlintWebRestrictionRead = FlintWebRestrictions.readForEnforcement,
        webOwners: () -> [FlintScheduleRule]? = liveWebOwners,
        webChildren: FlintWebRestrictionChildren = .live,
        webWriter: any FlintWebRestrictionWriting = FlintManagedWebRestrictionWriter(), recordWeb: ((String) -> Void)? = nil) {
        if let applyShield { applyShield() } else {
            let selection = FlintOrdinaryBreaks.filteredSelection(rule.selection, storeName: rule.storeName, allowList: rule.allowList)
            apply(rule, to: FlintManagedRuleShieldWriter(store: ManagedSettingsStore(named: .init(rule.storeName))), selection: selection)
        }
        if let schedule = rule as? FlintScheduleRule {
            reconcileWeb(schedule, read: readWeb(), writer: webWriter, clock: clock,
                         owners: webOwners, children: webChildren, record: recordWeb)
        }
    }

    static func reconcileWeb(_ rule: FlintScheduleRule, read: FlintWebRestrictionRead,
                             writer: any FlintWebRestrictionWriting, clock: FlintClock,
                             owners: () -> [FlintScheduleRule]? = liveWebOwners,
                             children: FlintWebRestrictionChildren = .live, addingOnly: Bool = false,
                             record: ((String) -> Void)? = nil) {
        let snapshot: [FlintScheduleRule]?
        if read == .busy { snapshot = nil } else { snapshot = owners() }
        FlintWebRestrictionRuleAdapter.reconcile(rule, read: read, owners: snapshot, children: children,
            writer: writer, clock: clock, addingOnly: addingOnly,
            record: { note in if let record { record(note) } else { recordWebNote(rule, note: note, clock: clock) } })
    }

    private static func liveWebOwners() -> [FlintScheduleRule]? {
        FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: .flintGroup, migrating: false)
    }

    private static func recordWebNote(_ rule: FlintScheduleRule, note: String, clock: FlintClock) {
        FlintWebRestrictionRuleAdapter.record(rule, note: note, clock: clock)
    }

    /// Without mutation authority, union restrictions; never clear a field or widen an
    /// exception. A concurrent newer revision may already have made the store stricter.
    @discardableResult
    static func add<Rule: FlintGatedRule>(_ rule: Rule, clock: FlintClock = .system) -> Bool {
        FlintSessionController().withTransition {
            guard FlintPassRecoveryGate.read().permitsApplication else { return false }
            addLocked(rule, clock: clock)
            return true
        } ?? false
    }

    static func addLocked<Rule: FlintGatedRule>(_ rule: Rule, clock: FlintClock,
        addShield: (() -> Void)? = nil, readWeb: () -> FlintWebRestrictionRead = FlintWebRestrictions.readForEnforcement,
        webOwners: () -> [FlintScheduleRule]? = liveWebOwners,
        webChildren: FlintWebRestrictionChildren = .live,
        webWriter: any FlintWebRestrictionWriting = FlintManagedPositiveWebRestrictionWriter(), recordWeb: ((String) -> Void)? = nil) {
        if let addShield { addShield() } else {
            let store = ManagedSettingsStore(named: .init(rule.storeName))
            let selection = FlintOrdinaryBreaks.filteredSelection(rule.selection, storeName: rule.storeName, allowList: rule.allowList)
            add(rule, to: FlintManagedRuleShieldWriter(store: store), selection: selection)
        }
        if let schedule = rule as? FlintScheduleRule {
            reconcileWeb(schedule, read: readWeb(), writer: webWriter, clock: clock,
                         owners: webOwners, children: webChildren, addingOnly: true, record: recordWeb)
        }
    }

    static func add<Rule: FlintGatedRule>(_ rule: Rule, to writer: FlintRuleShieldReading,
                                        selection override: FamilyActivitySelection? = nil) {
        let selection = override ?? rule.selection
        if rule.allowList {
            writer.applicationCategories(union(.all(except: selection.applicationTokens), writer.currentApplicationCategories))
            writer.webDomainCategories(union(.all(), writer.currentWebDomainCategories))
        } else {
            if !selection.applicationTokens.isEmpty {
                writer.applications((writer.currentApplications ?? []).union(selection.applicationTokens))
            }
            if !selection.categoryTokens.isEmpty {
                writer.applicationCategories(union(.specific(selection.categoryTokens), writer.currentApplicationCategories))
            }
            if !selection.webDomainTokens.isEmpty {
                writer.webDomains((writer.currentWebDomains ?? []).union(selection.webDomainTokens))
            }
        }
    }

    private static func union<Activity>(_ addition: ShieldSettings.ActivityCategoryPolicy<Activity>,
                                        _ previous: ShieldSettings.ActivityCategoryPolicy<Activity>?)
        -> ShieldSettings.ActivityCategoryPolicy<Activity> {
        switch (previous, addition) {
        case (nil, _), (.some(.none), _): return addition
        case let (.some(.all(old)), .all(new)),
             let (.some(.all(old)), .specific(_, new)),
             let (.some(.specific(_, old)), .all(new)):
            return .all(except: old.intersection(new))
        case let (.some(.specific(old, oldExceptions)), .specific(new, newExceptions)):
            return .specific(old.union(new), except: oldExceptions.intersection(newExceptions))
        default: return .all() // unknown policy never proves that releasing a target is safe
        }
    }

    static func apply<Rule: FlintGatedRule>(_ rule: Rule, to writer: FlintRuleShieldWriting,
                                          selection override: FamilyActivitySelection? = nil) {
        let selection = override ?? rule.selection
        writer.applications(!rule.allowList && !selection.applicationTokens.isEmpty ? selection.applicationTokens : nil)
        writer.applicationCategories(rule.allowList ? .all(except: selection.applicationTokens)
            : (selection.categoryTokens.isEmpty ? nil : .specific(selection.categoryTokens))
        )
        writer.webDomains(!rule.allowList && !selection.webDomainTokens.isEmpty ? selection.webDomainTokens : nil)
        writer.webDomainCategories(rule.allowList ? .all() : nil)
    }
}

protocol FlintRuleShieldWriting {
    func applications(_ tokens: Set<ApplicationToken>?)
    func applicationCategories(_ policy: ShieldSettings.ActivityCategoryPolicy<Application>?)
    func webDomains(_ tokens: Set<WebDomainToken>?)
    func webDomainCategories(_ policy: ShieldSettings.ActivityCategoryPolicy<WebDomain>?)
}

protocol FlintRuleShieldReading: FlintRuleShieldWriting {
    var currentApplications: Set<ApplicationToken>? { get }
    var currentApplicationCategories: ShieldSettings.ActivityCategoryPolicy<Application>? { get }
    var currentWebDomains: Set<WebDomainToken>? { get }
    var currentWebDomainCategories: ShieldSettings.ActivityCategoryPolicy<WebDomain>? { get }
}

private struct FlintManagedRuleShieldWriter: FlintRuleShieldReading {
    let store: ManagedSettingsStore
    var currentApplications: Set<ApplicationToken>? { store.shield.applications }
    var currentApplicationCategories: ShieldSettings.ActivityCategoryPolicy<Application>? { store.shield.applicationCategories }
    var currentWebDomains: Set<WebDomainToken>? { store.shield.webDomains }
    var currentWebDomainCategories: ShieldSettings.ActivityCategoryPolicy<WebDomain>? { store.shield.webDomainCategories }
    func applications(_ tokens: Set<ApplicationToken>?) { store.shield.applications = tokens }
    func applicationCategories(_ policy: ShieldSettings.ActivityCategoryPolicy<Application>?) { store.shield.applicationCategories = policy }
    func webDomains(_ tokens: Set<WebDomainToken>?) { store.shield.webDomains = tokens }
    func webDomainCategories(_ policy: ShieldSettings.ActivityCategoryPolicy<WebDomain>?) { store.shield.webDomainCategories = policy }
}

/// Tracks rule activities whose retirement was committed (`save(all)`) in case the process
/// crashes before `finish()` clears their stores and stops their OS activities (P1-8).
/// Entries are cleared on normal `finish()`, on monitor cleanup, and on controller `reload()`.
enum FlintPendingRuleCleanup {
    static let key = "flint.protection.pendingRuleCleanup.v1"
    private static let lock = NSLock()

    static func record(_ activities: [String], in defaults: UserDefaults?) {
        guard !activities.isEmpty, let defaults else { return }
        lock.lock()
        defer { lock.unlock() }
        var current = read(from: defaults)
        let before = current.count
        current.formUnion(activities)
        guard current.count != before else { return }
        save(current, to: defaults)
    }

    static func clear(_ activities: [String], in defaults: UserDefaults?) {
        guard !activities.isEmpty, let defaults else { return }
        lock.lock()
        defer { lock.unlock() }
        var current = read(from: defaults)
        let before = current.count
        current.subtract(activities)
        guard current.count != before else { return }
        save(current, to: defaults)
    }

    static func load(prefix: String, from defaults: UserDefaults?) -> Set<String> {
        guard let defaults else { return [] }
        lock.lock()
        defer { lock.unlock() }
        return read(from: defaults).filter { $0.hasPrefix(prefix) }
    }

    private static func read(from defaults: UserDefaults) -> Set<String> {
        guard let data = defaults.data(forKey: key),
              let values = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(values)
    }

    private static func save(_ values: Set<String>, to defaults: UserDefaults) {
        if values.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(values.sorted()) {
            defaults.set(data, forKey: key)
        } else {
            return
        }
        defaults.flintSynchronize()
    }
}

enum FlintRuleCleanup {
    static func storeName(forID id: String, domain: FlintRuleStoreKey) -> String {
        switch domain {
        case .schedules: return "flint." + id
        case .limits: return "flintL." + id
        case .openLimits: return "flintO." + id
        }
    }

    @discardableResult
    static func clearRemoved<Rule: FlintGatedRule>(_ name: String, rules: [Rule], environment: FlintRuleReloadEnvironment) -> String? {
        guard let id = FlintRuleActivity.ruleID(name, prefix: Rule.domain.prefix) else { return nil }
        // Old and new revisions share a named store. Retiring the old registration must not
        // clear the successor's shield after arm-before-retire. When `name` is the current
        // revision itself, reconcile only calls `onRemove` to clear an expired/unbounded
        // retained shield.
        if rules.contains(where: { rule in
            rule.id == id && rule.enabled && rule.activityName != name && (rule.absoluteWindow.map {
                !FlintRuleOccurrenceClock.isOver($0, for: rule, clock: environment.clock)
            } ?? true)
        }) { return nil }
        let store = storeName(forID: id, domain: Rule.domain)
        environment.clearStore(store)
        if Rule.domain == .limits { environment.clearLimitThreshold(id) }
        return store
    }

    /// True when an enabled, non-ended rule currently owns `id`'s shared store (active schedule
    /// window, zero-minute limit, reached daily Time Limit, or enabled Open Limit).
    /// Fails closed when threshold-observation storage is transiently contended/unreadable so
    /// contention can never clear an exhausted Hardcore Time Limit's shield.
    static func hasActiveOwner<Rule: FlintGatedRule>(
        id: String,
        rules: [Rule],
        environment: FlintRuleReloadEnvironment,
        retiringActivity: String? = nil
    ) -> Bool {
        let now = environment.clock.now()
        return rules.contains { rule in
            guard rule.id == id && rule.enabled else { return false }
            if let window = rule.absoluteWindow,
               FlintRuleOccurrenceClock.isOver(window, for: rule, clock: environment.clock) {
                return false
            }
            if (rule.window != nil || rule.absoluteWindow != nil),
               rule.occurrence(at: now, clock: environment.clock) == nil {
                return false
            }
            if let limit = rule as? FlintLimitRule, limit.thresholdMinutes > 0 {
                switch FlintLimitThresholds.observationStatus(
                    for: limit, at: now, in: environment.defaults, clock: environment.clock
                ) {
                case .reached, .unavailable:
                    return true
                case .notReached:
                    if FlintEmergencyPassRuleEffects.timeLimitReached(
                        limit, at: now, ledger: environment.ledger(), clock: environment.clock
                    ) {
                        return true
                    }
                    // For the current active revision (not a superseded rollover revision), keep
                    // an active current-day native shield if transient contention dropped a write.
                    if retiringActivity == nil || retiringActivity == limit.activityName {
                        return environment.timeLimitIsShielded(limit, now)
                            && FlintLimitThresholds.canInferCurrentDayShield(
                                for: limit, at: now, in: environment.defaults, clock: environment.clock
                            )
                    }
                    return false
                }
            }
            return true
        }
    }

    /// Handles a recorded pending-cleanup receipt (`FlintPendingRuleCleanup`) for `name`.
    /// Uses `hasActiveOwner` so crash recovery clears orphaned stores from disabled/deleted/ended
    /// rules, enabled-to-inactive-window schedule edits, and daily Time Limit budget rollovers
    /// while never touching a shared store currently owned by an active replacement revision.
    @discardableResult
    static func clearPending<Rule: FlintGatedRule>(
        _ name: String,
        rules: [Rule],
        environment: FlintRuleReloadEnvironment
    ) -> String? {
        guard let id = FlintRuleActivity.ruleID(name, prefix: Rule.domain.prefix),
              !hasActiveOwner(id: id, rules: rules, environment: environment, retiringActivity: name) else { return nil }
        let store = storeName(forID: id, domain: Rule.domain)
        environment.clearStore(store)
        if Rule.domain == .limits { environment.clearLimitThreshold(id) }
        return store
    }

    /// Reconcile orphaned disabled/ended/deleted rule stores after `FlintActivityRegistration.reconcile`,
    /// closing the crash window between `save(all)` and `finish()` even when the OS activity was
    /// already pruned or stopped. Never touches a shared store owned by any enabled non-ended rule.
    static func reconcileOrphaned<Rule: FlintGatedRule>(
        _ rules: [Rule],
        clearedStores: Set<String>,
        environment: FlintRuleReloadEnvironment
    ) {
        let prefix = Rule.domain.prefix
        var cleared = clearedStores
        let now = environment.clock.now()
        let pending = FlintPendingRuleCleanup.load(prefix: prefix, from: environment.defaults)
        if !pending.isEmpty {
            var handled: [String] = []
            for name in pending.sorted() {
                guard let id = FlintRuleActivity.ruleID(name, prefix: prefix) else {
                    handled.append(name)
                    continue
                }
                if !hasActiveOwner(id: id, rules: rules, environment: environment, retiringActivity: name) {
                    let store = storeName(forID: id, domain: Rule.domain)
                    if !cleared.contains(store) {
                        environment.clearStore(store)
                        if Rule.domain == .limits { environment.clearLimitThreshold(id) }
                        cleared.insert(store)
                    }
                    if environment.center.activities.contains(.init(name)) {
                        environment.center.stopMonitoring([.init(name)])
                    }
                } else if !rules.contains(where: { $0.id == id && $0.enabled && $0.activityName == name }),
                          environment.center.activities.contains(.init(name)) {
                    environment.center.stopMonitoring([.init(name)])
                }
                handled.append(name)
            }
            FlintPendingRuleCleanup.clear(handled, in: environment.defaults)
        }
        for rule in rules {
            let endedOneShot = rule.absoluteWindow.map {
                FlintRuleOccurrenceClock.isOver($0, for: rule, clock: environment.clock)
            } ?? false
            guard !rule.enabled || endedOneShot else { continue }
            guard !cleared.contains(rule.storeName) else { continue }
            let hasRetainedStore = environment.storeHasAppliedSettings?(rule.storeName) == true
            let hasLimitThreshold = (rule as? FlintLimitRule).map {
                environment.timeLimitIsShielded($0, now)
            } ?? false
            guard hasRetainedStore || hasLimitThreshold else { continue }
            environment.clearStore(rule.storeName)
            if Rule.domain == .limits { environment.clearLimitThreshold(rule.id) }
            cleared.insert(rule.storeName)
        }
    }
}
#endif
