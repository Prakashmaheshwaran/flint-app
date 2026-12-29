import Foundation

// MARK: - Shared Timezone Display & Spoken Formatting

/// Pure timezone city and VoiceOver formatting shared across Travel Time-Zone guidance,
/// Sleep settings, and Daily/Open Limit reset copy. Guarantees zero raw `"/"` or `"_"`
/// characters in display or spoken output, even for invalid or unknown identifiers.
public enum FlintTimeZoneFormatting {
    /// Human-readable city name for UI display (e.g. `"America/New_York"` -> `"New York"`,
    /// `"Asia/Tokyo"` -> `"Tokyo"`). Degrades cleanly for invalid or unknown IDs.
    public static func displayCityName(_ timeZoneID: String) -> String {
        let trimmed = timeZoneID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let last = trimmed.split(separator: "/").last.map(String.init), !last.isEmpty {
            return last.replacingOccurrences(of: "_", with: " ")
        }
        return trimmed
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "/", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Natural localized timezone name for VoiceOver (e.g. `"America/New_York"` ->
    /// `"Eastern Time"`). Guaranteed free of `"/"` and `"_"`.
    public static func spokenName(_ timeZoneID: String, locale: Locale = .current) -> String {
        let trimmed = timeZoneID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let localized = TimeZone(identifier: trimmed)?.localizedName(for: .generic, locale: locale)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !localized.isEmpty,
           !localized.contains("/"),
           !localized.contains("_") {
            return localized
        }
        let segments = trimmed
            .split(separator: "/")
            .map {
                $0.replacingOccurrences(of: "_", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
        return segments.joined(separator: ", ")
    }
}

// MARK: - Local-Only Dismiss-Per-Zone Persistence

/// Persists only the dismissed IANA time-zone identifier under `UserDefaults.standard`.
/// Suppresses the notice only while `TimeZone.current.identifier` matches the dismissed zone;
/// traveling to another zone automatically re-shows the notice with zero notifications or
/// Location Services APIs.
public enum FlintTravelTimeZoneDismissal {
    public static let storageKey = "flint.travelTimeZone.dismissedZoneID"

    public static func dismissedZoneID(in defaults: UserDefaults = .standard) -> String? {
        guard let raw = defaults.string(forKey: storageKey) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func isDismissed(
        for currentTimeZoneID: String,
        in defaults: UserDefaults = .standard
    ) -> Bool {
        guard let dismissed = dismissedZoneID(in: defaults) else { return false }
        return dismissed == currentTimeZoneID
    }

    public static func dismiss(
        for currentTimeZoneID: String,
        in defaults: UserDefaults = .standard
    ) {
        defaults.set(currentTimeZoneID, forKey: storageKey)
    }

    public static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey)
    }
}

// MARK: - Pure Mismatch Detection & Classification

/// A single saved rule whose pinned `protection.timeZoneID` differs from `TimeZone.current`.
public struct FlintTimeZoneMismatchRule: Equatable, Identifiable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case schedule
        case sleep
        case dailyLimit
        case openLimit
    }

    public enum Disposition: Equatable, Sendable {
        /// Idle recurring schedule (including idle Sleep rules) eligible for safe rebase.
        case idleEligible
        /// Currently inside an active window; locked until the block ends.
        case lockedActiveWindow
        /// Has a queued change, pending Voluntary Edit Delay, or active/pending one-time skip.
        case lockedPendingChange
        /// Enabled Daily Time Limit or Daily Open Limit; never rebased mid-day so spent usage
        /// and open counters cannot reset early.
        case lockedDailyMetering
    }

    public let id: String
    public let name: String
    public let kind: Kind
    public let savedTimeZoneID: String
    public let disposition: Disposition
    public let isHardcore: Bool
    public let immediateTargetEnd: Date?

    public init(
        id: String,
        name: String,
        kind: Kind,
        savedTimeZoneID: String,
        disposition: Disposition,
        isHardcore: Bool = false,
        immediateTargetEnd: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.savedTimeZoneID = savedTimeZoneID
        self.disposition = disposition
        self.isHardcore = isHardcore
        self.immediateTargetEnd = immediateTargetEnd
    }
}

/// Pure, framework-independent snapshot of one saved rule for mismatch classification.
public struct FlintTravelTimeZoneRuleInput: Equatable, Sendable {
    public let id: String
    public let name: String
    public let kind: FlintTimeZoneMismatchRule.Kind
    public let enabled: Bool
    public let savedTimeZoneID: String?
    public let isOneShot: Bool
    public let isActiveNow: Bool
    public let hasPendingChange: Bool
    public let isHardcore: Bool
    public let immediateTargetEnd: Date?

    public init(
        id: String,
        name: String,
        kind: FlintTimeZoneMismatchRule.Kind,
        enabled: Bool,
        savedTimeZoneID: String?,
        isOneShot: Bool = false,
        isActiveNow: Bool = false,
        hasPendingChange: Bool = false,
        isHardcore: Bool = false,
        immediateTargetEnd: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.enabled = enabled
        self.savedTimeZoneID = savedTimeZoneID
        self.isOneShot = isOneShot
        self.isActiveNow = isActiveNow
        self.hasPendingChange = hasPendingChange
        self.isHardcore = isHardcore
        self.immediateTargetEnd = immediateTargetEnd
    }
}

/// Unified travel time-zone check result across schedules (including Sleep), daily time limits,
/// and daily open limits. Fails closed to `.unavailable` when any backing store failed to read.
public enum FlintTravelTimeZoneSummary: Equatable, Sendable {
    case unavailable
    case aligned(currentTimeZoneID: String)
    case mismatch(Mismatch)

    public struct Mismatch: Equatable, Sendable {
        public let currentTimeZoneID: String
        public let rules: [FlintTimeZoneMismatchRule]

        public init(currentTimeZoneID: String, rules: [FlintTimeZoneMismatchRule]) {
            self.currentTimeZoneID = currentTimeZoneID
            self.rules = rules
        }

        public var eligibleRules: [FlintTimeZoneMismatchRule] {
            rules.filter { $0.disposition == .idleEligible }
        }

        public var lockedRules: [FlintTimeZoneMismatchRule] {
            rules.filter { $0.disposition != .idleEligible }
        }

        /// Distinct saved time-zone identifiers in deterministic rule order.
        public var savedTimeZoneIDs: [String] {
            var seen: Set<String> = []
            var ordered: [String] = []
            for rule in rules where seen.insert(rule.savedTimeZoneID).inserted {
                ordered.append(rule.savedTimeZoneID)
            }
            return ordered
        }

        public var singleSavedTimeZoneID: String? {
            let ids = savedTimeZoneIDs
            return ids.count == 1 ? ids[0] : nil
        }

        public var totalCount: Int { rules.count }
    }

    public var isUnavailable: Bool {
        if case .unavailable = self { return true }
        return false
    }

    public var mismatch: Mismatch? {
        if case let .mismatch(value) = self { return value }
        return nil
    }

    public var eligibleRules: [FlintTimeZoneMismatchRule] {
        mismatch?.eligibleRules ?? []
    }

    public var lockedRules: [FlintTimeZoneMismatchRule] {
        mismatch?.lockedRules ?? []
    }

    public func shouldShowBanner(dismissedZoneID: String?) -> Bool {
        guard case let .mismatch(value) = self else { return false }
        return dismissedZoneID != value.currentTimeZoneID
    }

    public func shouldShowBanner(in defaults: UserDefaults = .standard) -> Bool {
        shouldShowBanner(dismissedZoneID: FlintTravelTimeZoneDismissal.dismissedZoneID(in: defaults))
    }

    /// Pure classification over pre-extracted rule inputs. Fails closed to `.unavailable`
    /// whenever `readFailed == true`.
    public static func evaluate(
        inputs: [FlintTravelTimeZoneRuleInput],
        readFailed: Bool = false,
        currentTimeZone: TimeZone = .current
    ) -> Self {
        guard !readFailed else { return .unavailable }
        let currentID = currentTimeZone.identifier
        var mismatched: [FlintTimeZoneMismatchRule] = []
        for input in inputs {
            guard input.enabled else { continue }
            if input.isOneShot { continue }
            let savedID = input.savedTimeZoneID ?? currentID
            guard savedID != currentID else { continue }

            let disposition: FlintTimeZoneMismatchRule.Disposition
            switch input.kind {
            case .dailyLimit, .openLimit:
                disposition = .lockedDailyMetering
            case .schedule, .sleep:
                if input.isActiveNow {
                    disposition = .lockedActiveWindow
                } else if input.hasPendingChange {
                    disposition = .lockedPendingChange
                } else {
                    disposition = .idleEligible
                }
            }
            mismatched.append(
                FlintTimeZoneMismatchRule(
                    id: input.id,
                    name: input.name,
                    kind: input.kind,
                    savedTimeZoneID: savedID,
                    disposition: disposition,
                    isHardcore: input.isHardcore,
                    immediateTargetEnd: disposition == .idleEligible ? input.immediateTargetEnd : nil
                )
            )
        }
        if mismatched.isEmpty {
            return .aligned(currentTimeZoneID: currentID)
        }
        return .mismatch(Mismatch(currentTimeZoneID: currentID, rules: mismatched))
    }
}

// MARK: - Rebase Outcome Types

/// Honest per-rule rejection detail when a requested rule cannot be rebased inside the lock.
public struct FlintTimeZoneRebaseSkip: Equatable, Sendable {
    public enum Reason: String, Equatable, Sendable {
        case notFound
        case disabled
        case oneShot
        case becameActive
        case pendingChange
        case skippedOccurrence
        case alreadyInTargetTimeZone
    }

    public let ruleID: String
    public let reason: Reason

    public init(ruleID: String, reason: Reason) {
        self.ruleID = ruleID
        self.reason = reason
    }
}

/// Details of an idle Hardcore schedule that would immediately start blocking upon rebasing
/// into `timeZoneID`, used for explicit ADR-012 confirmation before committing.
public struct FlintTimeZoneImmediateActivation: Equatable, Sendable {
    public let ruleID: String
    public let name: String
    public let endsAt: Date
    public let timeZoneID: String

    public init(ruleID: String, name: String, endsAt: Date, timeZoneID: String) {
        self.ruleID = ruleID
        self.name = name
        self.endsAt = endsAt
        self.timeZoneID = timeZoneID
    }
}

/// Outcome of `FlintSchedulesController.rebaseIdleTimeZone(ruleIDs:to:origin:confirmation:)`.
public enum FlintTimeZoneRebaseOutcome: Equatable, Sendable {
    case updated(updatedIDs: [String], skipped: [FlintTimeZoneRebaseSkip], targetTimeZoneID: String)
    case queued(
        queuedIDs: [String],
        skipped: [FlintTimeZoneRebaseSkip],
        targetTimeZoneID: String,
        delaySeconds: TimeInterval,
        until: Date
    )
    case confirmationRequired(
        ruleIDs: [String],
        immediateHardcoreRules: [FlintTimeZoneImmediateActivation],
        confirmation: FlintRuleConfirmation,
        skipped: [FlintTimeZoneRebaseSkip],
        targetTimeZoneID: String
    )
    case noEligibleRules(skipped: [FlintTimeZoneRebaseSkip])
    case interactiveOriginRequired
    case failed(message: String, skipped: [FlintTimeZoneRebaseSkip])
    case unavailable

    public var didMutate: Bool {
        switch self {
        case .updated, .queued: return true
        default: return false
        }
    }

    public var skipped: [FlintTimeZoneRebaseSkip] {
        switch self {
        case let .updated(_, skipped, _),
             let .queued(_, skipped, _, _, _),
             let .confirmationRequired(_, _, _, skipped, _),
             let .noEligibleRules(skipped),
             let .failed(_, skipped):
            return skipped
        case .interactiveOriginRequired, .unavailable:
            return []
        }
    }
}

/// Pure per-rule eligibility decision shared by `FlintSchedulesController.rebaseIdleTimeZone`
/// (executed inside `FlintRuleStoreLock`) and host-side tests.
public enum FlintTravelTimeZoneRebasePlanner {
    /// True when a schedule carries a non-expired (or invalid/fail-closed) skipped occurrence.
    public static func hasPendingSkippedOccurrence(
        skippedStart: Date,
        skippedEnd: Date,
        isValid: Bool,
        timeline: Date
    ) -> Bool {
        guard isValid else { return true }
        guard skippedStart.timeIntervalSinceReferenceDate.isFinite,
              skippedEnd.timeIntervalSinceReferenceDate.isFinite else { return true }
        return timeline < skippedEnd
    }

    /// Returns `nil` iff the rule is eligible to rebase to `targetTimeZoneID`, or the exact
    /// rejection reason otherwise.
    public static func rejectionReason(
        enabled: Bool,
        isOneShot: Bool,
        isActiveNow: Bool,
        hasQueuedOrPendingEditDelay: Bool,
        hasPendingSkippedOccurrence: Bool,
        savedTimeZoneID: String?,
        targetTimeZoneID: String
    ) -> FlintTimeZoneRebaseSkip.Reason? {
        guard enabled else { return .disabled }
        guard !isOneShot else { return .oneShot }
        if isActiveNow { return .becameActive }
        if hasQueuedOrPendingEditDelay { return .pendingChange }
        if hasPendingSkippedOccurrence { return .skippedOccurrence }
        if savedTimeZoneID == targetTimeZoneID { return .alreadyInTargetTimeZone }
        return nil
    }
}

// MARK: - Screen Time Rule Adapters

#if os(iOS) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
public enum FlintTravelTimeZone {
    /// True when a schedule rule carries a non-expired (or invalid/fail-closed) planned one-time
    /// skip (`foqos#694`), so a time-zone shift cannot silently move the skipped occurrence onto
    /// another day.
    static func hasPendingSkippedOccurrence(_ rule: FlintScheduleRule, clock: FlintClock) -> Bool {
        guard let skipped = rule.skippedOccurrence else { return false }
        guard skipped.isValid else { return true }
        // Ignore stale mismatched skips left over from older builds or edited windows.
        guard rule.validSkippedWindow == skipped else { return false }
        let timeline = FlintRuleOccurrenceClock.date(for: rule, clock: clock)
        return FlintTravelTimeZoneRebasePlanner.hasPendingSkippedOccurrence(
            skippedStart: skipped.start,
            skippedEnd: skipped.end,
            isValid: skipped.isValid,
            timeline: timeline
        ) && !FlintRuleOccurrenceClock.isOver(skipped, for: rule, clock: clock)
    }

    /// True when an enabled schedule is currently inside an active window (either a frozen
    /// occurrence or a live template window on its trusted timeline).
    static func isScheduleActive(_ rule: FlintScheduleRule, at now: Date, clock: FlintClock) -> Bool {
        guard rule.enabled else { return false }
        var sample = clock
        sample.now = { now }
        let timeline = FlintRuleOccurrenceClock.date(for: rule, clock: sample)
        return rule.occurrence(at: now, clock: sample) != nil
            || rule.templateOccurrence(at: timeline) != nil
    }
}

extension FlintTravelTimeZoneSummary {
    /// Evaluates travel time-zone mismatches directly from loaded rule stores.
    /// Passing `nil` for any domain signals a read failure and fails closed to `.unavailable`.
    public static func evaluate(
        schedules: [FlintScheduleRule]?,
        limits: [FlintLimitRule]?,
        openLimits: [FlintOpenLimitRule]?,
        at now: Date = Date(),
        clock: FlintClock = .system,
        currentTimeZone: TimeZone = .current
    ) -> Self {
        guard let schedules, let limits, let openLimits else {
            return .unavailable
        }
        var sample = clock
        sample.now = { now }

        var inputs: [FlintTravelTimeZoneRuleInput] = []
        inputs.reserveCapacity(schedules.count + limits.count + openLimits.count)

        for rule in schedules {
            let isSleep = rule.id.hasPrefix("sleep.")
            let isActive = FlintTravelTimeZone.isScheduleActive(rule, at: now, clock: sample)
            let hasPending = rule.protection?.queuedChange != nil
                || rule.protection?.pendingEditDelay != nil
                || FlintTravelTimeZone.hasPendingSkippedOccurrence(rule, clock: sample)
            let immediateTargetEnd: Date?
            if rule.enabled,
               rule.oneShot == nil,
               !isActive,
               !hasPending,
               (rule.protection?.timeZoneID ?? currentTimeZone.identifier) != currentTimeZone.identifier {
                var rebased = rule
                var protection = rule.protection ?? FlintRuleProtection(timeZoneID: currentTimeZone.identifier)
                protection.timeZoneID = currentTimeZone.identifier
                rebased.protection = protection
                let timeline = FlintRuleOccurrenceClock.date(for: rule, clock: sample)
                immediateTargetEnd = rebased.templateOccurrence(at: timeline).map {
                    FlintRuleOccurrenceClock.display($0, for: rebased, clock: sample).end
                }
            } else {
                immediateTargetEnd = nil
            }
            inputs.append(
                FlintTravelTimeZoneRuleInput(
                    id: rule.id,
                    name: rule.name,
                    kind: isSleep ? .sleep : .schedule,
                    enabled: rule.enabled,
                    savedTimeZoneID: rule.protection?.timeZoneID,
                    isOneShot: rule.oneShot != nil,
                    isActiveNow: isActive,
                    hasPendingChange: hasPending,
                    isHardcore: rule.breakLevel == .hardcore,
                    immediateTargetEnd: immediateTargetEnd
                )
            )
        }

        for limit in limits {
            inputs.append(
                FlintTravelTimeZoneRuleInput(
                    id: limit.id,
                    name: limit.name,
                    kind: .dailyLimit,
                    enabled: limit.enabled,
                    savedTimeZoneID: limit.protection?.timeZoneID,
                    isOneShot: false,
                    isActiveNow: limit.enabled,
                    hasPendingChange: limit.protection?.queuedChange != nil
                        || limit.protection?.pendingEditDelay != nil
                )
            )
        }

        for open in openLimits {
            inputs.append(
                FlintTravelTimeZoneRuleInput(
                    id: open.id,
                    name: open.name,
                    kind: .openLimit,
                    enabled: open.enabled,
                    savedTimeZoneID: open.protection?.timeZoneID,
                    isOneShot: false,
                    isActiveNow: open.enabled,
                    hasPendingChange: open.protection?.queuedChange != nil
                        || open.protection?.pendingEditDelay != nil
                )
            )
        }

        return evaluate(inputs: inputs, readFailed: false, currentTimeZone: currentTimeZone)
    }
}
#endif
