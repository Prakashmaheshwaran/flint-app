import Foundation
import FamilyControls
import ManagedSettings
import FlintCore

/// Pure display-only text utilities. Never mutates stored rule names, IDs, or picker tokens.
enum FlintDisplayText {
    /// Trims surrounding whitespace/newlines for display only (e.g. `"Quiet hours "` → `"Quiet hours"`).
    static func trimmedName(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    static func itemCount(_ count: Int) -> String {
        "\(count) \(count == 1 ? "item" : "items")"
    }

    static func appCount(_ count: Int) -> String {
        "\(count) \(count == 1 ? "app" : "apps")"
    }

    static func schedulesSummary(enabledCount: Int, totalCount: Int) -> String {
        let total = max(0, totalCount)
        let enabled = min(max(0, enabledCount), total)
        if total == 0 { return "Schedules, limits and groups" }
        if total == 1 { return enabled == 1 ? "1 schedule enabled" : "1 schedule off" }
        if enabled == 0 { return "All \(total) schedules off" }
        if enabled == total { return "All \(total) schedules enabled" }
        return "\(enabled) of \(total) schedules enabled"
    }

    static func clockTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func shortDuration(until end: Date, from now: Date) -> String {
        let seconds = end.timeIntervalSince(now)
        guard seconds.isFinite, seconds > 0, seconds / 60 < Double(Int.max) else { return "0m" }
        let minutes = Int((seconds / 60).rounded(.up))
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : String(format: "%dh %02dm", h, m)
    }

    static func spokenDuration(until end: Date, from now: Date) -> String {
        let seconds = end.timeIntervalSince(now)
        guard seconds.isFinite, seconds > 0, seconds / 60 < Double(Int.max) else { return "0 minutes" }
        let minutes = Int((seconds / 60).rounded(.up))
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) \(m == 1 ? "minute" : "minutes")" }
        let hourPart = "\(h) \(h == 1 ? "hour" : "hours")"
        return m == 0 ? hourPart : "\(hourPart) \(m) \(m == 1 ? "minute" : "minutes")"
    }
}

/// Pure presentation state for the Settings "App lock" row so `.unavailable` disables activation
/// and surfaces recovery guidance consistently.
enum SettingsAppLockRowPresentation {
    static let unavailableMessage = "PIN storage is unavailable right now. Recovery remains in Emergency Pass."

    static func isDisabled(pinStatus: FlintAppLock.PINStatus) -> Bool {
        pinStatus == .unavailable
    }

    static func unavailableDetail(pinStatus: FlintAppLock.PINStatus) -> String? {
        pinStatus == .unavailable ? unavailableMessage : nil
    }

    static func accessibilityHint(pinStatus: FlintAppLock.PINStatus) -> String {
        pinStatus == .unavailable ? unavailableMessage : ""
    }
}

/// Pure disabled-button accessibility hints for App Lock & PIN forms.
enum PINActionAccessibilityHints {
    static func unlockHint(pinEmpty: Bool, isLockedOut: Bool, remaining: TimeInterval) -> String {
        if isLockedOut {
            return "Unavailable during wait. \(FlintPINLockoutFormatting.spokenCountdown(remaining: remaining))"
        }
        if pinEmpty {
            return "Enter your PIN first."
        }
        return ""
    }

    static func continueHint(pinEmpty: Bool, isLockedOut: Bool, remaining: TimeInterval) -> String {
        if isLockedOut {
            return "Unavailable during wait. \(FlintPINLockoutFormatting.spokenCountdown(remaining: remaining))"
        }
        if pinEmpty {
            return "Enter your current PIN first."
        }
        return ""
    }

    static func setupSaveHint(
        canSave: Bool,
        pinStatus: FlintAppLock.PINStatus,
        isLocked: Bool,
        pin: String,
        confirmation: String
    ) -> String {
        guard !canSave else { return "" }
        if pinStatus == .unavailable {
            return "PIN storage is unavailable right now."
        }
        if isLocked {
            return "Unlock Flint before saving a new PIN."
        }
        if pin.isEmpty {
            return "Enter a 4 to 6 digit PIN first."
        }
        if !FlintPIN.isValidNewPIN(pin) {
            return "Use 4 to 6 digits with no spaces."
        }
        if confirmation.isEmpty {
            return "Confirm your new PIN to save."
        }
        if pin != confirmation {
            return "PINs don’t match. Enter the same PIN twice."
        }
        return "Complete the PIN fields to save."
    }
}

/// Pure grouping and state presentation for recurring cumulative-use cooldown rules.
/// Groups rules by exact `(usageMinutes, cooldownMinutes)`, sorted by use ascending then lock ascending,
/// retaining each individual rule's identity and order within its timing group.
struct FlintUsageCooldownTimingGroup: Identifiable, Equatable {
    let usageMinutes: Int
    let cooldownMinutes: Int
    let rules: [FlintUsageCooldownRule]

    var id: String { "\(usageMinutes)-\(cooldownMinutes)" }
    var heading: String { "\(usageMinutes)m use → \(cooldownMinutes)m lock" }
    var spokenHeading: String { "\(usageMinutes) minutes use, then \(cooldownMinutes) minutes lock" }

    static func group(_ rules: [FlintUsageCooldownRule]) -> [FlintUsageCooldownTimingGroup] {
        struct Key: Hashable {
            let usage: Int
            let cooldown: Int
        }
        var buckets: [Key: [FlintUsageCooldownRule]] = [:]
        for rule in rules {
            buckets[Key(usage: rule.usageMinutes, cooldown: rule.cooldownMinutes), default: []].append(rule)
        }
        return buckets
            .sorted { lhs, rhs in
                if lhs.key.usage != rhs.key.usage { return lhs.key.usage < rhs.key.usage }
                return lhs.key.cooldown < rhs.key.cooldown
            }
            .map { FlintUsageCooldownTimingGroup(usageMinutes: $0.key.usage, cooldownMinutes: $0.key.cooldown, rules: $0.value) }
    }
}

/// Presentation-level gate for live protection claims. Never ends sessions or mutates
/// saved rules; it keeps UI surfaces from claiming active blocking while Screen Time access
/// is revoked or an Emergency Pass recovery window is active.
enum FlintLiveProtectionGate: Equatable {
    case enforcing
    case pausedUnauthorized
    case suspendedRecovery(until: Date)
    case unavailable

    static func evaluate(authorized: Bool, recoveryGate: FlintPassRecoveryGate) -> Self {
        if !authorized { return .pausedUnauthorized }
        switch recoveryGate {
        case .enforcing: return .enforcing
        case let .suspended(until): return .suspendedRecovery(until: until)
        case .unavailable: return .unavailable
        }
    }

    var isEnforcing: Bool { self == .enforcing }

    var pausePillText: String? {
        switch self {
        case .enforcing: nil
        case .pausedUnauthorized: "Paused"
        case .suspendedRecovery: "Recovery"
        case .unavailable: "Unavailable"
        }
    }

    var scheduleStatePill: String? {
        switch self {
        case .enforcing: nil
        case .pausedUnauthorized: "Paused · Screen Time off"
        case let .suspendedRecovery(until): "Recovery until \(FlintDisplayText.clockTime(until))"
        case .unavailable: "State unavailable"
        }
    }

    var statusSentence: String? {
        switch self {
        case .enforcing: nil
        case .pausedUnauthorized: "Paused while Screen Time is off"
        case let .suspendedRecovery(until): "Suspended for recovery until \(FlintDisplayText.clockTime(until))"
        case .unavailable: "Protection state unavailable"
        }
    }
}

/// Pure union of picked FamilyActivitySelection tokens across multiple overlapping sources
/// so duplicate apps, categories, and web domains are counted exactly once.
enum FlintSelectionUnion {
    static func uniqueSummary(from selections: [FamilyActivitySelection]) -> (targets: [PickedTarget], totalCount: Int) {
        var applications = Set<ApplicationToken>()
        var categories = Set<ActivityCategoryToken>()
        var webDomains = Set<WebDomainToken>()
        for selection in selections {
            applications.formUnion(selection.applicationTokens)
            categories.formUnion(selection.categoryTokens)
            webDomains.formUnion(selection.webDomainTokens)
        }
        var combined = FamilyActivitySelection()
        combined.applicationTokens = applications
        combined.categoryTokens = categories
        combined.webDomainTokens = webDomains
        let total = applications.count + categories.count + webDomains.count
        return (combined.flintPickedTargets, total)
    }

    static func uniqueCount<A: Hashable, C: Hashable, W: Hashable>(
        applications: [Set<A>],
        categories: [Set<C>],
        webDomains: [Set<W>]
    ) -> Int {
        let appUnion = applications.reduce(into: Set<A>()) { $0.formUnion($1) }
        let catUnion = categories.reduce(into: Set<C>()) { $0.formUnion($1) }
        let webUnion = webDomains.reduce(into: Set<W>()) { $0.formUnion($1) }
        return appUnion.count + catUnion.count + webUnion.count
    }
}

/// Pure layout decision for Rules' horizontal resting rail: caps direct icon tiles and exposes
/// any remaining targets or opaque categories as a trailing `+N` overflow tile instead of dropping them.
enum FlintRestingRailLayout {
    static let maxVisibleTiles = 12

    static func visibleAndOverflow(
        targetCount: Int,
        totalCount: Int,
        limit: Int = maxVisibleTiles
    ) -> (visibleCount: Int, overflowCount: Int) {
        let safeTarget = max(0, targetCount)
        let safeLimit = max(0, limit)
        let visible = min(safeTarget, safeLimit)
        let effectiveTotal = max(safeTarget, max(0, totalCount))
        let overflow = max(0, effectiveTotal - visible)
        return (visible, overflow)
    }
}

extension FlintUsageCooldownRuleStatus {
    /// True when monitor/wake registration or shield verification failed and needs repair.
    /// Live lock/resting claims must yield to this state even while the underlying cooldown timer runs.
    var hasRepairIssue: Bool {
        wakeUnavailable || needsRepair
    }

    /// True only when the cooldown timer is active AND monitor/wake registration is healthy.
    var isEnforcingCooldown: Bool {
        enabled && cooling && cooldownEnd != nil && !hasRepairIssue
    }

    /// True when the raw cooldown timer is still running (so edit guards and expiry stay active)
    /// but enforcement is degraded due to missing wake registration or repair needed.
    var isCoolingNeedingRepair: Bool {
        enabled && cooling && hasRepairIssue
    }

    /// Shared validation for display paths: true only when `rule` is enabled and this status
    /// matches its identity, enabled state, and configured timing, without reporting an impossible
    /// cooling state that lacks both an end time and a repair flag.
    func matchesEnabledRule(_ rule: FlintUsageCooldownRule) -> Bool {
        rule.enabled
            && id == rule.id
            && enabled
            && usageMinutes == rule.usageMinutes
            && cooldownMinutes == rule.cooldownMinutes
            && (!cooling || cooldownEnd != nil || hasRepairIssue)
    }

    /// True when `rule` is enabled and this status passes shared timing/identity validation
    /// while actively cooling (whether healthy enforcing or needing repair).
    func isValidatedCooling(for rule: FlintUsageCooldownRule) -> Bool {
        matchesEnabledRule(rule) && cooling
    }

    /// Conservative edit-lock predicate: true whenever an enabled rule has a raw cooling status
    /// for its ID, even if timing metadata is mismatched or monitoring needs repair. Keep this
    /// strictly for edit/toggle guards while an underlying timer may still be running.
    func hasRawCoolingTimer(for rule: FlintUsageCooldownRule) -> Bool {
        rule.enabled && id == rule.id && enabled && cooling
    }
}

/// Pure visual/VoiceOver state for one usage cooldown rule row.
struct FlintUsageCooldownRowState: Equatable {
    enum Tone: Equatable { case active, issue, metering, off }

    let badgeText: String
    let detailText: String
    let tone: Tone
    let spokenDetail: String?

    init(badgeText: String, detailText: String, tone: Tone, spokenDetail: String? = nil) {
        self.badgeText = badgeText
        self.detailText = detailText
        self.tone = tone
        self.spokenDetail = spokenDetail
    }

    static func repairDetail(for status: FlintUsageCooldownRuleStatus) -> String {
        let trimmed = status.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if status.wakeUnavailable {
            if trimmed.isEmpty || trimmed.localizedCaseInsensitiveContains("locked") {
                return "Cooldown paused because iOS couldn’t schedule its wake. Tap Check again to retry."
            }
            return trimmed
        }
        if trimmed.isEmpty || trimmed.localizedCaseInsensitiveContains("locked") {
            return "Monitoring needs repair. Tap Check again to retry."
        }
        return trimmed
    }

    static func resolve(
        rule: FlintUsageCooldownRule,
        status: FlintUsageCooldownRuleStatus?,
        liveGate: FlintLiveProtectionGate = .enforcing
    ) -> Self {
        if !rule.enabled {
            return .init(
                badgeText: "Off",
                detailText: "\(rule.usageMinutes)m use → \(rule.cooldownMinutes)m lock",
                tone: .off
            )
        }
        switch liveGate {
        case .pausedUnauthorized:
            return .init(
                badgeText: "Paused",
                detailText: "Paused while Screen Time is off",
                tone: .issue,
                spokenDetail: "Paused while Screen Time is off"
            )
        case let .suspendedRecovery(until):
            let time = FlintDisplayText.clockTime(until)
            return .init(
                badgeText: "Recovery until \(time)",
                detailText: "Suspended for recovery · \(rule.usageMinutes)m use → \(rule.cooldownMinutes)m lock",
                tone: .off
            )
        case .unavailable:
            return .init(
                badgeText: "State unavailable",
                detailText: "Protection state unavailable · \(rule.usageMinutes)m use → \(rule.cooldownMinutes)m lock",
                tone: .issue,
                spokenDetail: "Protection state unavailable"
            )
        case .enforcing:
            break
        }
        guard let status, status.matchesEnabledRule(rule) else {
            return .init(
                badgeText: "Status unavailable",
                detailText: "Tap Check again to refresh this cooldown.",
                tone: .issue,
                spokenDetail: "Tap Check again to refresh this cooldown."
            )
        }
        if status.hasRepairIssue {
            let detail = Self.repairDetail(for: status)
            return .init(
                badgeText: "Needs check",
                detailText: detail,
                tone: .issue,
                spokenDetail: detail
            )
        }
        if status.isEnforcingCooldown, let end = status.cooldownEnd {
            let time = FlintDisplayText.clockTime(end)
            let turnsOffAfter = rule.removeAfterCooldown || status.removeAfterCooldown
            let suffix = turnsOffAfter ? " · turns off after" : ""
            return .init(
                badgeText: "Cooling until \(time)",
                detailText: "Locked until \(time)\(suffix)",
                tone: .active,
                spokenDetail: turnsOffAfter ? "turns off after" : nil
            )
        }
        return .init(
            badgeText: "Tracking usage",
            detailText: "\(rule.usageMinutes)m cumulative use → \(rule.cooldownMinutes)m lock",
            tone: .metering
        )
    }

    /// True when the row should offer "Disable after cooldown ends": requires a live enforcing gate,
    /// a status that passes shared timing/identity validation while cooling, and no removal queued yet.
    static func showsDisableAfterCooldown(
        rule: FlintUsageCooldownRule,
        status: FlintUsageCooldownRuleStatus?,
        liveGate: FlintLiveProtectionGate = .enforcing
    ) -> Bool {
        guard liveGate.isEnforcing, let status, status.isValidatedCooling(for: rule) else { return false }
        return !rule.removeAfterCooldown && !status.removeAfterCooldown
    }

    /// Conservative guard for disabling the row switch while an underlying cooldown timer may still run,
    /// even if timing metadata is mismatched or monitoring needs repair.
    static func locksToggle(
        rule: FlintUsageCooldownRule,
        status: FlintUsageCooldownRuleStatus?
    ) -> Bool {
        status?.hasRawCoolingTimer(for: rule) == true
    }
}

/// Pure presentation and guard state for `UsageCooldownEditor`.
/// Separates conservative edit locking (`editsLocked`) from validated display banners so stale or
/// timing-mismatched statuses never claim "Cooldown active until ..." or offer "Disable after cooldown ends"
/// while keeping edits locked until refreshed.
struct FlintUsageCooldownEditorState: Equatable {
    enum BannerStyle: Equatable {
        case active
        case issue
        case paused
    }

    struct Banner: Equatable {
        let style: BannerStyle
        let title: String
        let message: String
        let showsDisableAfterCooldown: Bool
    }

    let editsLocked: Bool
    let banner: Banner?

    static func resolve(
        rule: FlintUsageCooldownRule?,
        status: FlintUsageCooldownRuleStatus?,
        liveGate: FlintLiveProtectionGate = .enforcing
    ) -> Self {
        guard let rule, let status, status.hasRawCoolingTimer(for: rule) else {
            return .init(editsLocked: false, banner: nil)
        }
        if case .unavailable = liveGate {
            return .init(
                editsLocked: true,
                banner: .init(
                    style: .issue,
                    title: "Protection state unavailable",
                    message: "Flint can’t verify protection state right now. Edits stay locked until protection state is confirmed.",
                    showsDisableAfterCooldown: false
                )
            )
        }
        guard status.isValidatedCooling(for: rule) else {
            return .init(
                editsLocked: true,
                banner: .init(
                    style: .issue,
                    title: "Status unavailable",
                    message: "Tap Check again on Usage cooldowns to refresh this cooldown. Edits stay locked until Flint confirms its state. Emergency Pass remains available in You.",
                    showsDisableAfterCooldown: false
                )
            )
        }
        switch liveGate {
        case .enforcing:
            break
        case .pausedUnauthorized:
            return .init(
                editsLocked: true,
                banner: .init(
                    style: .paused,
                    title: "Cooldown paused",
                    message: "Paused while Screen Time is off. Edits stay locked while this cooldown timer runs. Emergency Pass remains available in You.",
                    showsDisableAfterCooldown: false
                )
            )
        case let .suspendedRecovery(until):
            return .init(
                editsLocked: true,
                banner: .init(
                    style: .paused,
                    title: "Protection paused for recovery",
                    message: "Suspended for recovery until \(FlintDisplayText.clockTime(until)). Edits stay locked while this cooldown timer runs.",
                    showsDisableAfterCooldown: false
                )
            )
        case .unavailable:
            return .init(
                editsLocked: true,
                banner: .init(
                    style: .issue,
                    title: "Protection state unavailable",
                    message: "Flint can’t verify protection state right now. Edits stay locked until protection state is confirmed.",
                    showsDisableAfterCooldown: false
                )
            )
        }
        let canQueueRemoval = !rule.removeAfterCooldown && !status.removeAfterCooldown
        if status.hasRepairIssue {
            let timingSuffix = status.cooldownEnd.map { " until \(FlintDisplayText.clockTime($0))" } ?? ""
            return .init(
                editsLocked: true,
                banner: .init(
                    style: .issue,
                    title: "Cooldown needs check",
                    message: "\(FlintUsageCooldownRowState.repairDetail(for: status)) Edits stay locked while the cooldown timer runs\(timingSuffix). Emergency Pass remains available in You.",
                    showsDisableAfterCooldown: canQueueRemoval
                )
            )
        }
        guard let end = status.cooldownEnd else {
            return .init(
                editsLocked: true,
                banner: .init(
                    style: .issue,
                    title: "Status unavailable",
                    message: "Tap Check again on Usage cooldowns to refresh this cooldown. Edits stay locked until Flint confirms its state. Emergency Pass remains available in You.",
                    showsDisableAfterCooldown: false
                )
            )
        }
        return .init(
            editsLocked: true,
            banner: .init(
                style: .active,
                title: "Cooldown active until \(FlintDisplayText.clockTime(end))",
                message: "Active cooldowns can’t be edited, disabled, or deleted early. Emergency Pass remains available in You.",
                showsDisableAfterCooldown: canQueueRemoval
            )
        )
    }
}

/// Pure presentation state for Today's usage cooldown card, prioritizing live-gate and repair issues
/// over lock/resting claims while keeping raw timers untouched for edit guards and expiry refreshes.
struct FlintTodayCooldownCardState: Equatable {
    enum Tone: Equatable { case active, issue, paused }

    let tone: Tone
    let symbol: String
    let title: String
    let subtitle: String
    let pill: String?
    let spokenPill: String?
    let showsRestingScope: Bool

    static func resolve(
        status: FlintUsageCooldownRuleStatus,
        itemCount: Int,
        at now: Date,
        liveGate: FlintLiveProtectionGate
    ) -> Self {
        let title = FlintDisplayText.trimmedName(status.name, fallback: "Usage cooldown")
        if !liveGate.isEnforcing {
            let sentence = liveGate.statusSentence ?? "Paused"
            return .init(
                tone: .paused,
                symbol: "exclamationmark.triangle",
                title: title,
                subtitle: sentence,
                pill: liveGate.pausePillText ?? "Paused",
                spokenPill: sentence,
                showsRestingScope: false
            )
        }
        if status.hasRepairIssue {
            return .init(
                tone: .issue,
                symbol: "exclamationmark.triangle",
                title: title,
                subtitle: FlintUsageCooldownRowState.repairDetail(for: status),
                pill: "Needs check",
                spokenPill: "Needs check",
                showsRestingScope: false
            )
        }
        let end = status.cooldownEnd
        let remaining = end.map { "\(FlintDisplayText.shortDuration(until: $0, from: now)) left" }
        let spokenRemaining = end.map { "\(FlintDisplayText.spokenDuration(until: $0, from: now)) left" }
        let untilText = end.map { "Locked until \(FlintDisplayText.clockTime($0))" } ?? "Cooldown active"
        let detail = itemCount > 0
            ? "\(untilText) · \(FlintDisplayText.itemCount(itemCount))"
            : "\(untilText) · \(status.usageMinutes)m use, \(status.cooldownMinutes)m lock"
        return .init(
            tone: .active,
            symbol: "timer",
            title: title,
            subtitle: detail,
            pill: remaining,
            spokenPill: spokenRemaining,
            showsRestingScope: itemCount > 0
        )
    }
}

/// Pure presentation state for Today's delayed block card and secondary summary rows.
/// Suppresses lock icons and active-lock claims whenever `needsRepair` is set or live enforcement is gated.
struct FlintDelayedBlockCardState: Equatable {
    enum Tone: Equatable { case active, issue, paused }

    let tone: Tone
    let symbol: String
    let title: String
    let subtitle: String
    let pill: String
    let spokenPill: String
    let secondaryIcon: String
    let secondarySummary: String

    static func resolve(
        status: FlintDelayedBlockStatus,
        at now: Date,
        liveGate: FlintLiveProtectionGate
    ) -> Self {
        let title = FlintDisplayText.trimmedName(status.scopeName, fallback: "Delayed block")
        if !liveGate.isEnforcing {
            let sentence = liveGate.statusSentence ?? "Paused"
            let pillText = liveGate.pausePillText ?? "Paused"
            return .init(
                tone: .paused,
                symbol: "exclamationmark.triangle",
                title: title,
                subtitle: sentence,
                pill: pillText,
                spokenPill: sentence,
                secondaryIcon: "exclamationmark.triangle",
                secondarySummary: "\(title) · \(pillText.lowercased())"
            )
        }
        if status.needsRepair {
            let subtitle = status.phase.isBlocking
                ? "Monitoring needs attention. Blocking may not be active."
                : "Monitoring needs attention. Delayed block may not start on time."
            return .init(
                tone: .issue,
                symbol: "exclamationmark.triangle",
                title: title,
                subtitle: subtitle,
                pill: "Needs check",
                spokenPill: "Needs check",
                secondaryIcon: "exclamationmark.triangle",
                secondarySummary: "\(title) · needs check"
            )
        }
        let isBlocking = status.phase.isBlocking
        if isBlocking && !status.blockingConfirmed {
            return .init(
                tone: .issue,
                symbol: "clock",
                title: title,
                subtitle: "Grace has ended. Flint is waiting for iOS to confirm blocking.",
                pill: "Checking",
                spokenPill: "Blocking unconfirmed",
                secondaryIcon: "clock",
                secondarySummary: "\(title) · waiting for confirmation"
            )
        }
        let targetDate = isBlocking ? status.blockEnd : status.blockStart
        let subtitle = isBlocking
            ? "Until \(FlintDisplayText.clockTime(status.blockEnd)) · \(status.blockMinutes)m block"
            : "Blocking starts at \(FlintDisplayText.clockTime(status.blockStart)) · \(status.blockMinutes)m block"
        let pill = isBlocking
            ? "\(FlintDisplayText.shortDuration(until: targetDate, from: now)) left"
            : "Starts in \(FlintDisplayText.shortDuration(until: targetDate, from: now))"
        let spokenPill = isBlocking
            ? "\(FlintDisplayText.spokenDuration(until: targetDate, from: now)) left"
            : "Starts in \(FlintDisplayText.spokenDuration(until: targetDate, from: now))"
        let secondaryDetail = isBlocking
            ? "active until \(FlintDisplayText.clockTime(status.blockEnd))"
            : "starts at \(FlintDisplayText.clockTime(status.blockStart))"
        return .init(
            tone: .active,
            symbol: isBlocking ? "lock.fill" : "clock",
            title: title,
            subtitle: subtitle,
            pill: pill,
            spokenPill: spokenPill,
            secondaryIcon: isBlocking ? "lock.fill" : "clock",
            secondarySummary: "\(title) · \(secondaryDetail)"
        )
    }
}

/// Pure summaries and filtering helpers for usage cooldowns across Today and Rules.
enum FlintUsageCooldownSummary {
    static func enforcingIDs(in statuses: [FlintUsageCooldownRuleStatus]) -> Set<String> {
        Set(statuses.filter(\.isEnforcingCooldown).map(\.id))
    }

    /// Returns only statuses whose corresponding rule exists, is enabled, matches its timing,
    /// and resolves to active enforcement under `liveGate`. Prevents stale statuses on disabled
    /// or edited rules from appearing as active cooldowns or resting items.
    static func enforcingStatuses(
        rules: [FlintUsageCooldownRule],
        statuses: [FlintUsageCooldownRuleStatus],
        liveGate: FlintLiveProtectionGate = .enforcing
    ) -> [FlintUsageCooldownRuleStatus] {
        guard liveGate.isEnforcing else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: statuses.map { ($0.id, $0) })
        return rules.compactMap { rule in
            guard let status = byID[rule.id],
                  FlintUsageCooldownRowState.resolve(rule: rule, status: status, liveGate: liveGate).tone == .active else {
                return nil
            }
            return status
        }
    }

    /// Returns only statuses for enabled rules whose timing matches and whose cooldown is running
    /// with a wake/repair issue. Prevents disabled or timing-mismatched rules from surfacing.
    static func repairCoolingStatuses(
        rules: [FlintUsageCooldownRule],
        statuses: [FlintUsageCooldownRuleStatus]
    ) -> [FlintUsageCooldownRuleStatus] {
        let byID = Dictionary(statuses.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        return rules.compactMap { rule in
            guard let status = byID[rule.id],
                  status.matchesEnabledRule(rule),
                  status.isCoolingNeedingRepair else {
                return nil
            }
            return status
        }
    }

    /// Returns all cooling statuses whose corresponding rule exists, is enabled, and passes
    /// shared timing/identity validation (healthy enforcing or needing repair).
    static func validatedCoolingStatuses(
        rules: [FlintUsageCooldownRule],
        statuses: [FlintUsageCooldownRuleStatus]
    ) -> [FlintUsageCooldownRuleStatus] {
        let byID = Dictionary(statuses.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        return rules.compactMap { rule in
            guard let status = byID[rule.id], status.isValidatedCooling(for: rule) else {
                return nil
            }
            return status
        }
    }

    /// Selects a validated cooling rule name for Today's Emergency Pass recovery summary.
    /// Prefers healthy enforcing cooldowns, then validated repair-needing cooldowns, and returns
    /// nil for disabled, missing-end, or timing-mismatched statuses.
    static func recoveryCooldownName(
        rules: [FlintUsageCooldownRule],
        statuses: [FlintUsageCooldownRuleStatus]
    ) -> String? {
        enforcingStatuses(rules: rules, statuses: statuses, liveGate: .enforcing).first?.name
            ?? repairCoolingStatuses(rules: rules, statuses: statuses).first?.name
    }

    static func enforcingIDs(
        rules: [FlintUsageCooldownRule],
        statuses: [FlintUsageCooldownRuleStatus],
        liveGate: FlintLiveProtectionGate = .enforcing
    ) -> Set<String> {
        Set(enforcingStatuses(rules: rules, statuses: statuses, liveGate: liveGate).map(\.id))
    }

    /// Preserves raw cooldown timers (including wakeUnavailable/needsRepair) so expiry refreshes
    /// still fire when the underlying timer completes.
    static func rawExpiryDates(in statuses: [FlintUsageCooldownRuleStatus]) -> [Date] {
        statuses.compactMap { $0.cooling ? $0.cooldownEnd : nil }
    }

    static func quickLinkSubtitle(
        rules: [FlintUsageCooldownRule],
        statuses: [FlintUsageCooldownRuleStatus],
        liveGate: FlintLiveProtectionGate
    ) -> String {
        let total = rules.count
        if total == 0 { return "Set up a usage cooldown" }
        if !liveGate.isEnforcing, let status = liveGate.statusSentence {
            return "\(status) · \(total) saved"
        }
        let byID = Dictionary(uniqueKeysWithValues: statuses.map { ($0.id, $0) })
        let tones = rules.map { FlintUsageCooldownRowState.resolve(rule: $0, status: byID[$0.id], liveGate: liveGate).tone }
        let cooling = tones.filter { $0 == .active }.count
        let issues = tones.filter { $0 == .issue }.count
        let issuePhrase = issues == 1 ? "1 needs check" : "\(issues) need check"
        if cooling > 0 && issues > 0 {
            return "\(cooling) cooling now · \(issuePhrase)"
        }
        if cooling > 0 {
            if total == 1 { return "1 cooling now" }
            if cooling == total { return "All \(total) cooling now" }
            return "\(cooling) of \(total) cooling now"
        }
        if issues > 0 {
            if total == 1 { return "1 needs check" }
            if issues == total { return "All \(total) need check" }
            return issues == 1 ? "1 of \(total) needs check" : "\(issues) of \(total) need check"
        }
        let tracking = tones.filter { $0 == .metering }.count
        if tracking == 0 { return total == 1 ? "Off" : "All off" }
        if total == 1 { return "Tracking usage" }
        if tracking == total { return "Tracking usage for all \(total)" }
        return "Tracking usage for \(tracking) of \(total)"
    }

    static func idleSublineParts(
        rules: [FlintUsageCooldownRule],
        statuses: [FlintUsageCooldownRuleStatus],
        liveGate: FlintLiveProtectionGate
    ) -> [String] {
        guard liveGate.isEnforcing, !rules.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: statuses.map { ($0.id, $0) })
        let tones = rules.map { FlintUsageCooldownRowState.resolve(rule: $0, status: byID[$0.id], liveGate: liveGate).tone }
        let tracking = tones.filter { $0 == .metering }.count
        let issues = tones.filter { $0 == .issue }.count
        var parts: [String] = []
        if tracking > 0 {
            parts.append("\(tracking) \(tracking == 1 ? "cooldown" : "cooldowns") tracking usage")
        }
        if issues > 0 {
            parts.append("\(issues) \(issues == 1 ? "cooldown needs" : "cooldowns need") check")
        }
        return parts
    }
}

/// Pure VoiceOver label builders so names, states, end times, and item totals are spoken once
/// without leaking decorative lock icons or repeating overflow counts.
enum FlintVoiceOverCopy {
    static func scheduleCard(
        rawName: String,
        stateText: String,
        cadenceText: String,
        itemCount: Int,
        allowList: Bool
    ) -> String {
        let name = FlintDisplayText.trimmedName(rawName, fallback: "Schedule")
        var parts = [name, stateText, cadenceText]
        if itemCount > 0 {
            let scope = allowList ? "allowing \(FlintDisplayText.itemCount(itemCount))" : FlintDisplayText.itemCount(itemCount)
            parts.append(scope)
        } else if allowList {
            parts.append("allow list")
        }
        return parts.joined(separator: ", ")
    }

    static func scheduleSwitch(rawName: String) -> String {
        "\(FlintDisplayText.trimmedName(rawName, fallback: "Schedule")) schedule"
    }

    static func cooldownRow(
        rawName: String,
        state: FlintUsageCooldownRowState,
        itemCount: Int
    ) -> String {
        let name = FlintDisplayText.trimmedName(rawName, fallback: "Usage cooldown")
        var parts = [name, state.badgeText]
        if let spoken = state.spokenDetail, !spoken.isEmpty, spoken != state.badgeText {
            parts.append(spoken)
        }
        if itemCount > 0 {
            parts.append(FlintDisplayText.itemCount(itemCount))
        }
        return parts.joined(separator: ", ")
    }

    static func todayActiveCard(
        title: String,
        detail: String,
        remaining: String?,
        itemCount: Int,
        allowList: Bool
    ) -> String {
        var parts = [title, detail]
        if let remaining { parts.append(remaining) }
        if itemCount > 0 {
            parts.append(allowList ? "allowing \(FlintDisplayText.itemCount(itemCount))" : FlintDisplayText.itemCount(itemCount))
        }
        return parts.joined(separator: ", ")
    }
}

/// Pure layout decision for Rules' Groups grid: 1 group uses full width, 2+ groups use 2 equal
/// columns when each column is >= 160pt at standard sizes, collapsing to a 1-column list otherwise.
enum FlintGroupsGridLayout {
    static func columnCount(groupCount: Int, availableWidth: CGFloat, accessibilitySize: Bool) -> Int {
        guard groupCount > 1, !accessibilitySize else { return 1 }
        let spacing: CGFloat = 12
        let twoColWidth = (availableWidth - spacing) / 2
        return twoColWidth >= 160 ? 2 : 1
    }
}

/// Computes the earliest upcoming state-transition deadline that requires a screen refresh
/// (Emergency Pass recovery end, active usage cooldown end, or active session/schedule end).
enum FlintExpiryRefreshSchedule {
    /// Small positive leeway so wall-clock reads taken right when the task wakes observe
    /// the post-expiry instant without spinning in a tight loop.
    static let expiryLeeway: TimeInterval = 0.5

    static func nextRefreshDate(
        now: Date,
        recoveryGate: FlintPassRecoveryGate,
        cooldownEnds: [Date] = [],
        additionalDeadlines: [Date] = []
    ) -> Date? {
        var candidates: [Date] = []
        if case let .suspended(until) = recoveryGate, until > now {
            candidates.append(until)
        }
        for end in cooldownEnds where end > now {
            candidates.append(end)
        }
        for deadline in additionalDeadlines where deadline > now {
            candidates.append(deadline)
        }
        guard let earliest = candidates.min() else { return nil }
        return earliest.addingTimeInterval(expiryLeeway)
    }

    /// Include the start of an inactive recurring schedule so a visible screen never
    /// has to wait for a foreground transition to learn that its window started.
    static func scheduleDeadlines(in rules: [FlintScheduleRule], at now: Date) -> [Date] {
        ScheduleTimeline(rules: rules, at: now).deadlines
    }
}
