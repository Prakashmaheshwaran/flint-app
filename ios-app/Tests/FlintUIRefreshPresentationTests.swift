import XCTest
import FamilyControls
import SwiftUI
import UIKit
@testable import FlintCore
@testable import Flint

final class FlintUIRefreshPresentationTests: XCTestCase {
    func testTrimmedNamePreservesStoredValueAndTrimsDisplayOnly() {
        let raw = "Quiet hours "
        XCTAssertEqual(FlintDisplayText.trimmedName(raw, fallback: "Schedule"), "Quiet hours")
        XCTAssertEqual(raw, "Quiet hours ", "Stored name must remain untouched")
        XCTAssertEqual(FlintDisplayText.trimmedName("   \n\t ", fallback: "Schedule"), "Schedule")
        XCTAssertEqual(FlintDisplayText.trimmedName("  Deep Work  ", fallback: "Schedule"), "Deep Work")
    }

    func testUsageCooldownGroupingSortsByUseThenLockAndRetainsRuleIDs() {
        let now = FlintLedgerInstant(wall: Date(timeIntervalSince1970: 1_800_000_000), monotonic: 100, bootID: "b1")
        let empty = Data()
        let x = FlintUsageCooldownRule(id: "r-x", name: "X", selectionData: empty, usageMinutes: 10, cooldownMinutes: 15, now: now)
        let ig = FlintUsageCooldownRule(id: "r-ig", name: "Instagram", selectionData: empty, usageMinutes: 5, cooldownMinutes: 25, now: now)
        let threads = FlintUsageCooldownRule(id: "r-th", name: "Threads", selectionData: empty, usageMinutes: 10, cooldownMinutes: 15, now: now)
        let fb = FlintUsageCooldownRule(id: "r-fb", name: "Facebook", selectionData: empty, usageMinutes: 5, cooldownMinutes: 25, now: now)
        let reddit = FlintUsageCooldownRule(id: "r-rd", name: "Reddit", selectionData: empty, usageMinutes: 10, cooldownMinutes: 15, now: now)
        let short = FlintUsageCooldownRule(id: "r-sh", name: "Shorts", selectionData: empty, usageMinutes: 5, cooldownMinutes: 15, now: now)

        let grouped = FlintUsageCooldownTimingGroup.group([x, ig, threads, fb, reddit, short])
        XCTAssertEqual(grouped.map(\.heading), [
            "5m use → 15m lock",
            "5m use → 25m lock",
            "10m use → 15m lock",
        ])
        XCTAssertEqual(grouped[0].rules.map(\.id), ["r-sh"])
        XCTAssertEqual(grouped[1].rules.map(\.id), ["r-ig", "r-fb"])
        XCTAssertEqual(grouped[2].rules.map(\.id), ["r-x", "r-th", "r-rd"])
    }

    func testUsageCooldownRowStateDistinguishesCoolingMeteringIssueAndOff() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let instant = FlintLedgerInstant(wall: now, monotonic: 100, bootID: "b1")
        var rule = FlintUsageCooldownRule(id: "cd-1", name: "Instagram", selectionData: Data(), usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: instant)

        let coolingStatus = FlintUsageCooldownRuleStatus(
            id: rule.id, name: rule.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: true, cooldownEnd: now.addingTimeInterval(1500),
            removeAfterCooldown: false, needsRepair: false, wakeUnavailable: false,
            message: "Locked"
        )
        let active = FlintUsageCooldownRowState.resolve(rule: rule, status: coolingStatus)
        XCTAssertEqual(active.tone, .active)
        XCTAssertTrue(active.badgeText.hasPrefix("Cooling until "))

        let meteringStatus = FlintUsageCooldownRuleStatus(
            id: rule.id, name: rule.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: false, cooldownEnd: nil,
            removeAfterCooldown: false, needsRepair: false, wakeUnavailable: false,
            message: "Metering"
        )
        let metering = FlintUsageCooldownRowState.resolve(rule: rule, status: meteringStatus)
        XCTAssertEqual(metering.tone, .metering)
        XCTAssertEqual(metering.badgeText, "Tracking usage")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [rule], statuses: [meteringStatus], liveGate: .enforcing), "Tracking usage")
        let missing = FlintUsageCooldownRowState.resolve(rule: rule, status: nil)
        XCTAssertEqual(missing.tone, .issue)
        XCTAssertEqual(missing.badgeText, "Status unavailable")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [rule], statuses: [], liveGate: .enforcing), "1 needs check")

        let repairStatus = FlintUsageCooldownRuleStatus(
            id: rule.id, name: rule.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: false, cooldownEnd: nil,
            removeAfterCooldown: false, needsRepair: true, wakeUnavailable: false,
            message: "Monitoring needs repair"
        )
        let issue = FlintUsageCooldownRowState.resolve(rule: rule, status: repairStatus)
        XCTAssertEqual(issue.tone, .issue)
        XCTAssertEqual(issue.badgeText, "Needs check")

        rule.enabled = false
        let off = FlintUsageCooldownRowState.resolve(rule: rule, status: nil)
        XCTAssertEqual(off.tone, .off)
        XCTAssertEqual(off.badgeText, "Off")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [rule], statuses: [coolingStatus], liveGate: .enforcing), "Off")
    }

    func testVoiceOverCopyAnnouncesNameStateTimeAndTotalOnce() {
        let label = FlintVoiceOverCopy.scheduleCard(
            rawName: "Quiet hours ",
            stateText: "Active until 10:00",
            cadenceText: "Every day · 22:00 — 10:00",
            itemCount: 9,
            allowList: false
        )
        XCTAssertEqual(label, "Quiet hours, Active until 10:00, Every day · 22:00 — 10:00, 9 items")
        XCTAssertEqual(FlintVoiceOverCopy.scheduleSwitch(rawName: "Quiet hours "), "Quiet hours schedule")

        let zeroItems = FlintVoiceOverCopy.scheduleCard(
            rawName: "   ",
            stateText: "Off",
            cadenceText: "Weekdays · 09:00 — 17:00",
            itemCount: 0,
            allowList: true
        )
        XCTAssertEqual(zeroItems, "Schedule, Off, Weekdays · 09:00 — 17:00, allow list")
    }

    func testGroupsGridLayoutAdaptsAcrossCompactProAndAccessibilityWidths() {
        XCTAssertEqual(FlintGroupsGridLayout.columnCount(groupCount: 1, availableWidth: 362, accessibilitySize: false), 1)
        XCTAssertEqual(FlintGroupsGridLayout.columnCount(groupCount: 2, availableWidth: 343, accessibilitySize: false), 2)
        XCTAssertEqual(FlintGroupsGridLayout.columnCount(groupCount: 3, availableWidth: 362, accessibilitySize: false), 2)
        XCTAssertEqual(FlintGroupsGridLayout.columnCount(groupCount: 2, availableWidth: 300, accessibilitySize: false), 1)
        XCTAssertEqual(FlintGroupsGridLayout.columnCount(groupCount: 3, availableWidth: 362, accessibilitySize: true), 1)
    }

    func testLiveProtectionGatePausesOnRevokedAuthRecoveryAndUnavailableWithoutMutatingRules() {
        let until = Date(timeIntervalSince1970: 1_800_003_600)
        XCTAssertEqual(FlintLiveProtectionGate.evaluate(authorized: true, recoveryGate: .enforcing), .enforcing)
        XCTAssertEqual(FlintLiveProtectionGate.evaluate(authorized: true, recoveryGate: .unavailable), .unavailable)
        XCTAssertEqual(FlintLiveProtectionGate.evaluate(authorized: false, recoveryGate: .enforcing), .pausedUnauthorized)
        XCTAssertEqual(FlintLiveProtectionGate.evaluate(authorized: false, recoveryGate: .suspended(until: until)), .pausedUnauthorized)
        XCTAssertEqual(FlintLiveProtectionGate.evaluate(authorized: false, recoveryGate: .unavailable), .pausedUnauthorized)
        XCTAssertEqual(
            FlintLiveProtectionGate.evaluate(authorized: true, recoveryGate: .suspended(until: until)),
            .suspendedRecovery(until: until)
        )
        XCTAssertTrue(FlintLiveProtectionGate.enforcing.isEnforcing)
        XCTAssertFalse(FlintLiveProtectionGate.pausedUnauthorized.isEnforcing)
        XCTAssertFalse(FlintLiveProtectionGate.suspendedRecovery(until: until).isEnforcing)
        XCTAssertFalse(FlintLiveProtectionGate.unavailable.isEnforcing)
        XCTAssertEqual(FlintLiveProtectionGate.unavailable.pausePillText, "Unavailable")
        XCTAssertEqual(FlintLiveProtectionGate.unavailable.scheduleStatePill, "State unavailable")
        XCTAssertEqual(FlintLiveProtectionGate.unavailable.statusSentence, "Protection state unavailable")
    }

    func testCooldownRowStateSuppressesLiveLockClaimsWhenPausedOrRecovering() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let until = now.addingTimeInterval(1_800)
        let instant = FlintLedgerInstant(wall: now, monotonic: 100, bootID: "b1")
        var rule = FlintUsageCooldownRule(id: "cd-ig", name: "Instagram", selectionData: Data(), usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: instant)
        let cooling = FlintUsageCooldownRuleStatus(
            id: rule.id, name: rule.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: true, cooldownEnd: until,
            removeAfterCooldown: false, needsRepair: false, wakeUnavailable: false,
            message: "Locked"
        )

        let paused = FlintUsageCooldownRowState.resolve(rule: rule, status: cooling, liveGate: .pausedUnauthorized)
        XCTAssertEqual(paused.tone, .issue)
        XCTAssertEqual(paused.badgeText, "Paused")
        XCTAssertFalse(paused.detailText.localizedCaseInsensitiveContains("locked"))

        let recovering = FlintUsageCooldownRowState.resolve(rule: rule, status: cooling, liveGate: .suspendedRecovery(until: until))
        XCTAssertEqual(recovering.tone, .off)
        XCTAssertTrue(recovering.badgeText.hasPrefix("Recovery until "))
        XCTAssertFalse(recovering.detailText.localizedCaseInsensitiveContains("locked"))

        let unavailable = FlintUsageCooldownRowState.resolve(rule: rule, status: cooling, liveGate: .unavailable)
        XCTAssertEqual(unavailable.tone, .issue)
        XCTAssertEqual(unavailable.badgeText, "State unavailable")
        XCTAssertFalse(unavailable.detailText.localizedCaseInsensitiveContains("locked"))
        XCTAssertFalse(unavailable.detailText.localizedCaseInsensitiveContains("cooling"))

        rule.enabled = false
        let disabledPaused = FlintUsageCooldownRowState.resolve(rule: rule, status: nil, liveGate: .pausedUnauthorized)
        XCTAssertEqual(disabledPaused.badgeText, "Off")
        XCTAssertEqual(disabledPaused.tone, .off)
    }

    func testSelectionUnionDeduplicatesOverlappingAppsCategoriesAndDomains() {
        let count = FlintSelectionUnion.uniqueCount(
            applications: [Set(["ig", "x"]), Set(["ig", "reddit"])],
            categories: [Set(["social", "news"]), Set(["social"])],
            webDomains: [Set(["x.com"]), Set(["x.com", "reddit.com"])]
        )
        XCTAssertEqual(count, 7)
    }

    func testRestingRailLayoutExposesOverflowBeyondTwelveAndForCategories() {
        let exact = FlintRestingRailLayout.visibleAndOverflow(targetCount: 12, totalCount: 12)
        XCTAssertEqual(exact.visibleCount, 12)
        XCTAssertEqual(exact.overflowCount, 0)

        let overApps = FlintRestingRailLayout.visibleAndOverflow(targetCount: 15, totalCount: 15)
        XCTAssertEqual(overApps.visibleCount, 12)
        XCTAssertEqual(overApps.overflowCount, 3)

        let withCategories = FlintRestingRailLayout.visibleAndOverflow(targetCount: 9, totalCount: 12)
        XCTAssertEqual(withCategories.visibleCount, 9)
        XCTAssertEqual(withCategories.overflowCount, 3)

        let categoriesOnly = FlintRestingRailLayout.visibleAndOverflow(targetCount: 0, totalCount: 4)
        XCTAssertEqual(categoriesOnly.visibleCount, 0)
        XCTAssertEqual(categoriesOnly.overflowCount, 4)
    }

    func testAppearancePreferenceDefaultsToDarkAndMapsSchemes() {
        let suiteName = "FlintAppearanceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(FlintAppearancePreference.current(defaults: defaults), .dark)
        XCTAssertEqual(FlintAppearancePreference.dark.colorScheme, .dark)
        XCTAssertEqual(FlintAppearancePreference.light.colorScheme, .light)
        XCTAssertNil(FlintAppearancePreference.system.colorScheme)

        defaults.set(FlintAppearancePreference.light.rawValue, forKey: FlintAppearancePreference.storageKey)
        XCTAssertEqual(FlintAppearancePreference.current(defaults: defaults), .light)

        defaults.set(FlintAppearancePreference.system.rawValue, forKey: FlintAppearancePreference.storageKey)
        XCTAssertEqual(FlintAppearancePreference.current(defaults: defaults), .system)
    }

    func testAdaptiveBrandPaletteMeetsWCAGContrastInBothLightAndDark() {
        let styles: [UIUserInterfaceStyle] = [.light, .dark]
        let surfaces: [(String, UIColor)] = [
            ("ground", FlintBrand.groundUI),
            ("card", UIColor(FlintBrand.card)),
            ("sheet", UIColor(FlintBrand.sheet)),
            ("bar", UIColor(FlintBrand.bar)),
        ]
        for style in styles {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let bone = FlintBrand.boneUI.resolvedColor(with: traits)
            let mist = FlintBrand.mistUI.resolvedColor(with: traits)
            let stone = UIColor(FlintBrand.stone).resolvedColor(with: traits)
            let emberText = FlintBrand.emberTextUI.resolvedColor(with: traits)
            let danger = UIColor(FlintBrand.danger).resolvedColor(with: traits)
            let controlBorder = FlintBrand.controlBorderUI.resolvedColor(with: traits)
            let ember = FlintBrand.emberUI.resolvedColor(with: traits)
            let onEmber = FlintBrand.onEmberUI.resolvedColor(with: traits)

            XCTAssertGreaterThanOrEqual(contrastRatio(onEmber, ember), 7.0, "onEmber on ember (\(style.rawValue))")

            for (surfaceName, surfaceColor) in surfaces {
                let bg = surfaceColor.resolvedColor(with: traits)
                XCTAssertGreaterThanOrEqual(contrastRatio(bone, bg), 10.0, "bone on \(surfaceName) (\(style.rawValue))")
                XCTAssertGreaterThanOrEqual(contrastRatio(mist, bg), 4.5, "mist on \(surfaceName) (\(style.rawValue))")
                XCTAssertGreaterThanOrEqual(contrastRatio(stone, bg), 4.5, "stone on \(surfaceName) (\(style.rawValue))")
                XCTAssertGreaterThanOrEqual(contrastRatio(emberText, bg), 4.5, "emberText on \(surfaceName) (\(style.rawValue))")
                XCTAssertGreaterThanOrEqual(contrastRatio(danger, bg), 4.5, "danger on \(surfaceName) (\(style.rawValue))")
                XCTAssertGreaterThanOrEqual(contrastRatio(controlBorder, bg), 3.0, "controlBorder on \(surfaceName) (\(style.rawValue))")
            }
        }
    }

    private func contrastRatio(_ a: UIColor, _ b: UIColor) -> Double {
        let l1 = relativeLuminance(a)
        let l2 = relativeLuminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func relativeLuminance(_ color: UIColor) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ c: CGFloat) -> Double {
            let v = Double(c)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    func testTodayRecoverySummaryQualifiesScheduleResumption() {
        let until = Date(timeIntervalSince1970: 1_800_003_600)
        let scheduleCopy = TodayView.recoverySummary(until: until, currentScheduleName: "Quiet hours ")
        XCTAssertTrue(scheduleCopy.contains("Quiet hours resumes when recovery ends, if still scheduled."))
        XCTAssertFalse(scheduleCopy.contains("Quiet hours  "))

        let fallbackCopy = TodayView.recoverySummary(until: until)
        XCTAssertTrue(fallbackCopy.contains("if still scheduled."))
    }

    func testExpiryRefreshSchedulePicksEarliestFutureDeadlineAndIgnoresExpired() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recoveryEnd = now.addingTimeInterval(600)
        let earlierCooldownEnd = now.addingTimeInterval(180)
        let expiredCooldownEnd = now.addingTimeInterval(-30)

        XCTAssertNil(FlintExpiryRefreshSchedule.nextRefreshDate(now: now, recoveryGate: .enforcing))
        XCTAssertNil(FlintExpiryRefreshSchedule.nextRefreshDate(now: now, recoveryGate: .unavailable))
        XCTAssertNil(FlintExpiryRefreshSchedule.nextRefreshDate(
            now: now,
            recoveryGate: .suspended(until: now.addingTimeInterval(-1)),
            cooldownEnds: [expiredCooldownEnd]
        ))

        let onlyRecovery = FlintExpiryRefreshSchedule.nextRefreshDate(
            now: now,
            recoveryGate: .suspended(until: recoveryEnd)
        )
        XCTAssertEqual(onlyRecovery, recoveryEnd.addingTimeInterval(FlintExpiryRefreshSchedule.expiryLeeway))

        let earliest = FlintExpiryRefreshSchedule.nextRefreshDate(
            now: now,
            recoveryGate: .suspended(until: recoveryEnd),
            cooldownEnds: [expiredCooldownEnd, earlierCooldownEnd]
        )
        XCTAssertEqual(earliest, earlierCooldownEnd.addingTimeInterval(FlintExpiryRefreshSchedule.expiryLeeway))
    }

    func testExpiryRefreshScheduleExtractsActiveRecurringAndOneShotDeadlines() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 23, minute: 0))!
        let overnight = FlintScheduleRule(
            name: "Quiet hours",
            schedule: FlintSchedule(daysOfWeek: [], startHour: 22, startMinute: 0, endHour: 10, endMinute: 0),
            selection: FamilyActivitySelection(),
            enabled: true, protection: .init(timeZoneID: "UTC")
        )
        let disabled = FlintScheduleRule(
            name: "Off",
            schedule: FlintSchedule(daysOfWeek: [], startHour: 22, startMinute: 0, endHour: 23, endMinute: 30),
            selection: FamilyActivitySelection(),
            enabled: false
        )
        let deadlines = FlintExpiryRefreshSchedule.scheduleDeadlines(in: [overnight, disabled], at: now)
        let expectedEnd = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10, minute: 0))!
        XCTAssertEqual(deadlines, [expectedEnd])
    }

    func testCooldownWakeUnavailableAndNeedsRepairSuppressLiveClaimsWhilePreservingRawTimer() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let until = now.addingTimeInterval(1_500)
        let instant = FlintLedgerInstant(wall: now, monotonic: 100, bootID: "b1")
        let brokenRule = FlintUsageCooldownRule(
            id: "cd-wakefail", name: "WakeFail ", selectionData: Data(),
            usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: instant
        )
        let healthyRule = FlintUsageCooldownRule(
            id: "cd-healthy", name: "Instagram", selectionData: Data(),
            usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: instant
        )

        let wakeUnavailableStatus = FlintUsageCooldownRuleStatus(
            id: brokenRule.id, name: brokenRule.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: true, cooldownEnd: until,
            removeAfterCooldown: false, needsRepair: true, wakeUnavailable: true,
            message: "Cooldown paused because iOS couldn’t schedule its wake. Tap Check again to retry."
        )
        XCTAssertTrue(wakeUnavailableStatus.cooling, "Raw timer must stay true for edit guards")
        XCTAssertTrue(wakeUnavailableStatus.hasRepairIssue)
        XCTAssertFalse(wakeUnavailableStatus.isEnforcingCooldown)
        XCTAssertTrue(wakeUnavailableStatus.isCoolingNeedingRepair)

        let rowState = FlintUsageCooldownRowState.resolve(rule: brokenRule, status: wakeUnavailableStatus, liveGate: .enforcing)
        XCTAssertEqual(rowState.tone, .issue)
        XCTAssertEqual(rowState.badgeText, "Needs check")
        XCTAssertTrue(rowState.detailText.contains("couldn’t schedule its wake"))
        XCTAssertFalse(rowState.detailText.localizedCaseInsensitiveContains("locked"))

        let voiceOver = FlintVoiceOverCopy.cooldownRow(rawName: brokenRule.name, state: rowState, itemCount: 2)
        XCTAssertTrue(voiceOver.contains("WakeFail, Needs check"))
        XCTAssertTrue(voiceOver.contains("couldn’t schedule its wake"))
        XCTAssertFalse(voiceOver.localizedCaseInsensitiveContains("locked"))
        XCTAssertFalse(voiceOver.localizedCaseInsensitiveContains("cooling until"))

        let cardState = FlintTodayCooldownCardState.resolve(
            status: wakeUnavailableStatus, itemCount: 2, at: now, liveGate: .enforcing
        )
        XCTAssertEqual(cardState.tone, .issue)
        XCTAssertEqual(cardState.symbol, "exclamationmark.triangle")
        XCTAssertEqual(cardState.pill, "Needs check")
        XCTAssertEqual(cardState.spokenPill, "Needs check")
        XCTAssertFalse(cardState.showsRestingScope)
        XCTAssertFalse(cardState.subtitle.localizedCaseInsensitiveContains("locked"))

        // Synthetic stale "Locked" message with needsRepair still never leaks lock copy.
        let repairOnlyStatus = FlintUsageCooldownRuleStatus(
            id: brokenRule.id, name: brokenRule.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: true, cooldownEnd: until,
            removeAfterCooldown: false, needsRepair: true, wakeUnavailable: false,
            message: "Locked until 10:25"
        )
        let repairRow = FlintUsageCooldownRowState.resolve(rule: brokenRule, status: repairOnlyStatus, liveGate: .enforcing)
        XCTAssertEqual(repairRow.tone, .issue)
        XCTAssertEqual(repairRow.badgeText, "Needs check")
        XCTAssertFalse(repairRow.detailText.localizedCaseInsensitiveContains("locked"))

        // Excluded from resting apps / live enforcement, preserved in raw expiry schedule.
        XCTAssertTrue(FlintUsageCooldownSummary.enforcingIDs(in: [wakeUnavailableStatus]).isEmpty)
        XCTAssertTrue(FlintUsageCooldownSummary.enforcingIDs(rules: [brokenRule], statuses: [wakeUnavailableStatus]).isEmpty)
        XCTAssertEqual(FlintUsageCooldownSummary.rawExpiryDates(in: [wakeUnavailableStatus]), [until])
        XCTAssertEqual(
            FlintUsageCooldownSummary.quickLinkSubtitle(
                rules: [brokenRule], statuses: [wakeUnavailableStatus], liveGate: .enforcing
            ),
            "1 needs check"
        )

        let healthyStatus = FlintUsageCooldownRuleStatus(
            id: healthyRule.id, name: healthyRule.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: true, cooldownEnd: until,
            removeAfterCooldown: false, needsRepair: false, wakeUnavailable: false,
            message: "Locked"
        )
        XCTAssertEqual(FlintUsageCooldownSummary.enforcingIDs(in: [wakeUnavailableStatus, healthyStatus]), [healthyRule.id])
        XCTAssertEqual(FlintUsageCooldownSummary.enforcingIDs(rules: [brokenRule, healthyRule], statuses: [wakeUnavailableStatus, healthyStatus]), [healthyRule.id])
        XCTAssertEqual(FlintUsageCooldownSummary.rawExpiryDates(in: [wakeUnavailableStatus, healthyStatus]), [until, until])
        XCTAssertEqual(
            FlintUsageCooldownSummary.quickLinkSubtitle(
                rules: [brokenRule, healthyRule],
                statuses: [wakeUnavailableStatus, healthyStatus],
                liveGate: .enforcing
            ),
            "1 cooling now · 1 needs check"
        )
    }

    func testUsageCooldownSummaryHandlesPluralsMissingStatusAndStaleDisabledRules() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let until = now.addingTimeInterval(1_200)
        let instant = FlintLedgerInstant(wall: now, monotonic: 100, bootID: "b1")

        let r1 = FlintUsageCooldownRule(id: "cd-1", name: "Instagram", selectionData: Data(), usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: instant)
        let r2 = FlintUsageCooldownRule(id: "cd-2", name: "X", selectionData: Data(), usageMinutes: 10, cooldownMinutes: 15, enabled: true, now: instant)
        let r3 = FlintUsageCooldownRule(id: "cd-3", name: "Reddit", selectionData: Data(), usageMinutes: 10, cooldownMinutes: 15, enabled: false, now: instant)

        func status(for rule: FlintUsageCooldownRule, enabled: Bool = true, cooling: Bool = false, end: Date? = nil, repair: Bool = false, usage: Int? = nil, cooldown: Int? = nil) -> FlintUsageCooldownRuleStatus {
            FlintUsageCooldownRuleStatus(
                id: rule.id, name: rule.name,
                usageMinutes: usage ?? rule.usageMinutes,
                cooldownMinutes: cooldown ?? rule.cooldownMinutes,
                enabled: enabled, cooling: cooling, cooldownEnd: end,
                removeAfterCooldown: false, needsRepair: repair, wakeUnavailable: false,
                message: cooling ? "Locked" : "Tracking"
            )
        }

        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [], statuses: [], liveGate: .enforcing), "Set up a usage cooldown")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1], statuses: [status(for: r1)], liveGate: .enforcing), "Tracking usage")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1, r2], statuses: [status(for: r1), status(for: r2)], liveGate: .enforcing), "Tracking usage for all 2")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1, r3], statuses: [status(for: r1)], liveGate: .enforcing), "Tracking usage for 1 of 2")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r3], statuses: [], liveGate: .enforcing), "Off")
        let r4Off = FlintUsageCooldownRule(id: "cd-4", name: "TikTok", selectionData: Data(), usageMinutes: 10, cooldownMinutes: 15, enabled: false, now: instant)
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r3, r4Off], statuses: [], liveGate: .enforcing), "All off")

        // Cooling singular/plural
        let s1Cool = status(for: r1, cooling: true, end: until)
        let s2Cool = status(for: r2, cooling: true, end: until)
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1], statuses: [s1Cool], liveGate: .enforcing), "1 cooling now")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1, r2], statuses: [s1Cool, s2Cool], liveGate: .enforcing), "All 2 cooling now")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1, r2, r3], statuses: [s1Cool, status(for: r2)], liveGate: .enforcing), "1 of 3 cooling now")

        // Issue singular/plural (no awkward "1 needs check · 1 total" or "2 needs check")
        let s1Issue = status(for: r1, repair: true)
        let s2Issue = status(for: r2, repair: true)
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1], statuses: [s1Issue], liveGate: .enforcing), "1 needs check")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1, r2], statuses: [s1Issue, s2Issue], liveGate: .enforcing), "All 2 need check")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1, r2, r3], statuses: [s1Issue, status(for: r2)], liveGate: .enforcing), "1 of 3 needs check")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1, r2, r3], statuses: [s1Issue, s2Issue], liveGate: .enforcing), "2 of 3 need check")
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1, r2, r3], statuses: [s1Cool, s2Issue], liveGate: .enforcing), "1 cooling now · 1 needs check")
        let r5 = FlintUsageCooldownRule(id: "cd-5", name: "News", selectionData: Data(), usageMinutes: 10, cooldownMinutes: 15, enabled: true, now: instant)
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r1, r2, r5], statuses: [s1Cool, s2Issue], liveGate: .enforcing), "1 cooling now · 2 need check")

        // Stale disabled rule with cooling/repair status must NEVER be counted as active, resting, locked, or paused
        let staleCoolingForOff = status(for: r3, enabled: true, cooling: true, end: until)
        let staleRepairForOff = status(for: r3, enabled: true, cooling: true, end: until, repair: true)
        XCTAssertEqual(FlintUsageCooldownSummary.quickLinkSubtitle(rules: [r3], statuses: [staleCoolingForOff], liveGate: .enforcing), "Off")
        XCTAssertTrue(FlintUsageCooldownSummary.enforcingStatuses(rules: [r3], statuses: [staleCoolingForOff]).isEmpty)
        XCTAssertTrue(FlintUsageCooldownSummary.enforcingIDs(rules: [r3], statuses: [staleCoolingForOff]).isEmpty)
        XCTAssertTrue(FlintUsageCooldownSummary.repairCoolingStatuses(rules: [r3], statuses: [staleRepairForOff]).isEmpty)
        XCTAssertTrue(FlintUsageCooldownSummary.validatedCoolingStatuses(rules: [r3], statuses: [staleCoolingForOff, staleRepairForOff]).isEmpty)
        XCTAssertNil(FlintUsageCooldownSummary.recoveryCooldownName(rules: [r3], statuses: [staleCoolingForOff]))
        XCTAssertFalse(FlintUsageCooldownRowState.locksToggle(rule: r3, status: staleCoolingForOff))
        XCTAssertFalse(FlintUsageCooldownRowState.showsDisableAfterCooldown(rule: r3, status: staleCoolingForOff, liveGate: .enforcing))
        XCTAssertEqual(FlintUsageCooldownEditorState.resolve(rule: r3, status: staleCoolingForOff, liveGate: .enforcing), .init(editsLocked: false, banner: nil))
        XCTAssertEqual(FlintUsageCooldownSummary.rawExpiryDates(in: [staleCoolingForOff]), [until])

        // Mismatched timing (e.g. 5m rule with stale 10m cooling status, or mismatched cooldown duration)
        // or cooling missing cooldownEnd without repair resolves to Status unavailable across row, editor,
        // and recovery display paths while preserving conservative edit guards and raw expiry refresh.
        let mismatchedUsage = status(for: r1, cooling: true, end: until, usage: 10)
        let mismatchedCooldown = status(for: r1, cooling: true, end: until, cooldown: 15)
        let missingEnd = status(for: r1, cooling: true, end: nil, repair: false)
        for bad in [mismatchedUsage, mismatchedCooldown, missingEnd] {
            let resolved = FlintUsageCooldownRowState.resolve(rule: r1, status: bad, liveGate: .enforcing)
            XCTAssertEqual(resolved.tone, .issue)
            XCTAssertEqual(resolved.badgeText, "Status unavailable")
            XCTAssertFalse(FlintUsageCooldownRowState.showsDisableAfterCooldown(rule: r1, status: bad, liveGate: .enforcing))
            XCTAssertTrue(FlintUsageCooldownRowState.locksToggle(rule: r1, status: bad), "Conservative toggle guard must remain locked")

            let editor = FlintUsageCooldownEditorState.resolve(rule: r1, status: bad, liveGate: .enforcing)
            XCTAssertTrue(editor.editsLocked, "Conservative editor guard must remain locked")
            XCTAssertEqual(editor.banner?.style, .issue)
            XCTAssertEqual(editor.banner?.title, "Status unavailable")
            XCTAssertEqual(editor.banner?.showsDisableAfterCooldown, false)
            XCTAssertFalse(editor.banner?.title.localizedCaseInsensitiveContains("active until") == true)

            XCTAssertTrue(FlintUsageCooldownSummary.enforcingIDs(rules: [r1], statuses: [bad]).isEmpty)
            XCTAssertTrue(FlintUsageCooldownSummary.repairCoolingStatuses(rules: [r1], statuses: [bad]).isEmpty)
            XCTAssertTrue(FlintUsageCooldownSummary.validatedCoolingStatuses(rules: [r1], statuses: [bad]).isEmpty)
            XCTAssertNil(FlintUsageCooldownSummary.recoveryCooldownName(rules: [r1], statuses: [bad]))
            let recoveryText = TodayView.recoverySummary(
                until: until,
                activeCooldownName: FlintUsageCooldownSummary.recoveryCooldownName(rules: [r1], statuses: [bad])
            )
            XCTAssertFalse(recoveryText.contains("Instagram is paused"))
            XCTAssertTrue(recoveryText.contains("Saved protection resumes automatically"))
        }
        // Raw expiry refresh still preserves end dates from stale/mismatched statuses.
        XCTAssertEqual(FlintUsageCooldownSummary.rawExpiryDates(in: [mismatchedUsage, mismatchedCooldown, missingEnd]), [until, until])

        // Matched healthy cooling and matched repair-needing cooling still show consistent editor/row/recovery states.
        XCTAssertTrue(FlintUsageCooldownRowState.locksToggle(rule: r1, status: s1Cool))
        XCTAssertTrue(FlintUsageCooldownRowState.showsDisableAfterCooldown(rule: r1, status: s1Cool, liveGate: .enforcing))
        XCTAssertFalse(FlintUsageCooldownRowState.showsDisableAfterCooldown(rule: r1, status: s1Cool, liveGate: .suspendedRecovery(until: until)))
        let activeEditor = FlintUsageCooldownEditorState.resolve(rule: r1, status: s1Cool, liveGate: .enforcing)
        XCTAssertTrue(activeEditor.editsLocked)
        XCTAssertEqual(activeEditor.banner?.style, .active)
        XCTAssertEqual(activeEditor.banner?.title, "Cooldown active until \(FlintDisplayText.clockTime(until))")
        XCTAssertEqual(activeEditor.banner?.showsDisableAfterCooldown, true)
        XCTAssertEqual(FlintUsageCooldownSummary.recoveryCooldownName(rules: [r1], statuses: [s1Cool]), r1.name)
        let activeRecoveryText = TodayView.recoverySummary(
            until: until,
            activeCooldownName: FlintUsageCooldownSummary.recoveryCooldownName(rules: [r1], statuses: [s1Cool])
        )
        XCTAssertTrue(activeRecoveryText.contains("Instagram is paused during recovery."))

        var r1Queued = r1
        r1Queued.removeAfterCooldown = true
        XCTAssertFalse(FlintUsageCooldownRowState.showsDisableAfterCooldown(rule: r1Queued, status: s1Cool, liveGate: .enforcing))
        XCTAssertEqual(FlintUsageCooldownEditorState.resolve(rule: r1Queued, status: s1Cool, liveGate: .enforcing).banner?.showsDisableAfterCooldown, false)

        let matchedRepairCooling = status(for: r1, cooling: true, end: until, repair: true)
        XCTAssertTrue(FlintUsageCooldownRowState.locksToggle(rule: r1, status: matchedRepairCooling))
        XCTAssertTrue(FlintUsageCooldownRowState.showsDisableAfterCooldown(rule: r1, status: matchedRepairCooling, liveGate: .enforcing))
        let repairEditor = FlintUsageCooldownEditorState.resolve(rule: r1, status: matchedRepairCooling, liveGate: .enforcing)
        XCTAssertTrue(repairEditor.editsLocked)
        XCTAssertEqual(repairEditor.banner?.style, .issue)
        XCTAssertEqual(repairEditor.banner?.title, "Cooldown needs check")
        XCTAssertEqual(repairEditor.banner?.showsDisableAfterCooldown, true)
        XCTAssertEqual(FlintUsageCooldownSummary.validatedCoolingStatuses(rules: [r1], statuses: [matchedRepairCooling]), [matchedRepairCooling])

        // Non-enforcing liveGate suppresses active claims in editor while preserving edit locks.
        let pausedEditor = FlintUsageCooldownEditorState.resolve(rule: r1, status: s1Cool, liveGate: .pausedUnauthorized)
        XCTAssertTrue(pausedEditor.editsLocked)
        XCTAssertEqual(pausedEditor.banner?.style, .paused)
        XCTAssertEqual(pausedEditor.banner?.title, "Cooldown paused")
        XCTAssertEqual(pausedEditor.banner?.showsDisableAfterCooldown, false)
        let recoveryEditor = FlintUsageCooldownEditorState.resolve(rule: r1, status: s1Cool, liveGate: .suspendedRecovery(until: until))
        XCTAssertTrue(recoveryEditor.editsLocked)
        XCTAssertEqual(recoveryEditor.banner?.style, .paused)
        XCTAssertEqual(recoveryEditor.banner?.title, "Protection paused for recovery")
        XCTAssertEqual(recoveryEditor.banner?.showsDisableAfterCooldown, false)
        let mismatchedRecoveryEditor = FlintUsageCooldownEditorState.resolve(rule: r1, status: mismatchedUsage, liveGate: .suspendedRecovery(until: until))
        XCTAssertTrue(mismatchedRecoveryEditor.editsLocked)
        XCTAssertEqual(mismatchedRecoveryEditor.banner?.style, .issue)
        XCTAssertEqual(mismatchedRecoveryEditor.banner?.title, "Status unavailable")
        XCTAssertEqual(mismatchedRecoveryEditor.banner?.showsDisableAfterCooldown, false)
        let unavailableEditor = FlintUsageCooldownEditorState.resolve(rule: r1, status: s1Cool, liveGate: .unavailable)
        XCTAssertTrue(unavailableEditor.editsLocked)
        XCTAssertEqual(unavailableEditor.banner?.style, .issue)
        XCTAssertEqual(unavailableEditor.banner?.title, "Protection state unavailable")
        XCTAssertEqual(unavailableEditor.banner?.showsDisableAfterCooldown, false)
    }

    func testIdleSublinePartsUsesTrackingCopyAndCountsMissingStatusAsIssue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let instant = FlintLedgerInstant(wall: now, monotonic: 100, bootID: "b1")
        let r1 = FlintUsageCooldownRule(id: "cd-1", name: "Instagram", selectionData: Data(), usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: instant)
        let r2 = FlintUsageCooldownRule(id: "cd-2", name: "X", selectionData: Data(), usageMinutes: 10, cooldownMinutes: 15, enabled: true, now: instant)
        let rOff = FlintUsageCooldownRule(id: "cd-3", name: "Reddit", selectionData: Data(), usageMinutes: 10, cooldownMinutes: 15, enabled: false, now: instant)

        let s1 = FlintUsageCooldownRuleStatus(
            id: r1.id, name: r1.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: false, cooldownEnd: nil,
            removeAfterCooldown: false, needsRepair: false, wakeUnavailable: false,
            message: "Tracking"
        )
        let s2 = FlintUsageCooldownRuleStatus(
            id: r2.id, name: r2.name, usageMinutes: 10, cooldownMinutes: 15,
            enabled: true, cooling: false, cooldownEnd: nil,
            removeAfterCooldown: false, needsRepair: false, wakeUnavailable: false,
            message: "Tracking"
        )
        let staleOff = FlintUsageCooldownRuleStatus(
            id: rOff.id, name: rOff.name, usageMinutes: 10, cooldownMinutes: 15,
            enabled: true, cooling: false, cooldownEnd: nil,
            removeAfterCooldown: false, needsRepair: true, wakeUnavailable: false,
            message: "Repair"
        )

        XCTAssertEqual(FlintUsageCooldownSummary.idleSublineParts(rules: [r1], statuses: [], liveGate: .enforcing), ["1 cooldown needs check"])
        XCTAssertEqual(FlintUsageCooldownSummary.idleSublineParts(rules: [r1, r2], statuses: [], liveGate: .enforcing), ["2 cooldowns need check"])
        XCTAssertEqual(FlintUsageCooldownSummary.idleSublineParts(rules: [r1, r2], statuses: [s1], liveGate: .enforcing), ["1 cooldown tracking usage", "1 cooldown needs check"])
        XCTAssertEqual(FlintUsageCooldownSummary.idleSublineParts(rules: [r1, r2, rOff], statuses: [s1, s2, staleOff], liveGate: .enforcing), ["2 cooldowns tracking usage"])
        XCTAssertTrue(FlintUsageCooldownSummary.idleSublineParts(rules: [r1], statuses: [s1], liveGate: .pausedUnauthorized).isEmpty)
    }

    func testSchedulesSummaryHandlesSingularPluralAndAllStates() {
        XCTAssertEqual(FlintDisplayText.schedulesSummary(enabledCount: 0, totalCount: 0), "Schedules, limits and groups")
        XCTAssertEqual(FlintDisplayText.schedulesSummary(enabledCount: 1, totalCount: 1), "1 schedule enabled")
        XCTAssertEqual(FlintDisplayText.schedulesSummary(enabledCount: 0, totalCount: 1), "1 schedule off")
        XCTAssertEqual(FlintDisplayText.schedulesSummary(enabledCount: 0, totalCount: 3), "All 3 schedules off")
        XCTAssertEqual(FlintDisplayText.schedulesSummary(enabledCount: 3, totalCount: 3), "All 3 schedules enabled")
        XCTAssertEqual(FlintDisplayText.schedulesSummary(enabledCount: 2, totalCount: 3), "2 of 3 schedules enabled")
    }

    func testCooldownDetailAndVoiceOverCopyStayConsistentAcrossAllStates() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let until = now.addingTimeInterval(1_500)
        let instant = FlintLedgerInstant(wall: now, monotonic: 100, bootID: "b1")
        var rule = FlintUsageCooldownRule(id: "cd-1", name: "Instagram ", selectionData: Data(), usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: instant)
        let cooling = FlintUsageCooldownRuleStatus(
            id: rule.id, name: rule.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: true, cooldownEnd: until,
            removeAfterCooldown: false, needsRepair: false, wakeUnavailable: false,
            message: "Locked"
        )

        // Active without removeAfterCooldown
        let activeState = FlintUsageCooldownRowState.resolve(rule: rule, status: cooling, liveGate: .enforcing)
        let activeVO = FlintVoiceOverCopy.cooldownRow(rawName: rule.name, state: activeState, itemCount: 2)
        XCTAssertEqual(activeVO, "Instagram, \(activeState.badgeText), 2 items")
        XCTAssertFalse(activeVO.contains("turns off after"))

        // Active with removeAfterCooldown: VoiceOver preserves "turns off after"
        rule.removeAfterCooldown = true
        let activeRemoving = FlintUsageCooldownRowState.resolve(rule: rule, status: cooling, liveGate: .enforcing)
        XCTAssertTrue(activeRemoving.detailText.contains("turns off after"))
        let removingVO = FlintVoiceOverCopy.cooldownRow(rawName: rule.name, state: activeRemoving, itemCount: 1)
        XCTAssertEqual(removingVO, "Instagram, \(activeRemoving.badgeText), turns off after, 1 item")
        rule.removeAfterCooldown = false

        // Tracking usage: clean VoiceOver without arrow
        let trackingStatus = FlintUsageCooldownRuleStatus(
            id: rule.id, name: rule.name, usageMinutes: 5, cooldownMinutes: 25,
            enabled: true, cooling: false, cooldownEnd: nil,
            removeAfterCooldown: false, needsRepair: false, wakeUnavailable: false,
            message: "Tracking"
        )
        let trackingState = FlintUsageCooldownRowState.resolve(rule: rule, status: trackingStatus, liveGate: .enforcing)
        let trackingVO = FlintVoiceOverCopy.cooldownRow(rawName: rule.name, state: trackingState, itemCount: 2)
        XCTAssertEqual(trackingVO, "Instagram, Tracking usage, 2 items")
        XCTAssertFalse(trackingVO.contains("→"))

        // Missing status: VoiceOver announces both Status unavailable and Check again guidance
        let missingState = FlintUsageCooldownRowState.resolve(rule: rule, status: nil, liveGate: .enforcing)
        let missingVO = FlintVoiceOverCopy.cooldownRow(rawName: rule.name, state: missingState, itemCount: 2)
        XCTAssertEqual(missingVO, "Instagram, Status unavailable, Tap Check again to refresh this cooldown., 2 items")

        // Unavailable gate: no arrow in VoiceOver
        let unavailableState = FlintUsageCooldownRowState.resolve(rule: rule, status: cooling, liveGate: .unavailable)
        let unavailableVO = FlintVoiceOverCopy.cooldownRow(rawName: rule.name, state: unavailableState, itemCount: 2)
        XCTAssertEqual(unavailableVO, "Instagram, State unavailable, Protection state unavailable, 2 items")
        XCTAssertFalse(unavailableVO.contains("→"))

        // Today cooldown card with 0 items uses spoken-friendly timing without arrow
        let todayCard = FlintTodayCooldownCardState.resolve(status: cooling, itemCount: 0, at: now, liveGate: .enforcing)
        XCTAssertTrue(todayCard.subtitle.contains("5m use, 25m lock"))
        XCTAssertFalse(todayCard.subtitle.contains("→"))
    }

    func testDelayedBlockNeedsRepairSuppressesLockClaimsAcrossBlockingAndGrace() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let start = now.addingTimeInterval(180)
        let end = now.addingTimeInterval(1_080)

        let blockingRepair = FlintDelayedBlockStatus(
            id: UUID(), scopeName: "Quiet hours ",
            phase: .blocking(until: end),
            graceMinutes: 3, blockMinutes: 15,
            blockStart: now.addingTimeInterval(-60), blockEnd: end,
            needsRepair: true
        )
        let blockingRepairCard = FlintDelayedBlockCardState.resolve(status: blockingRepair, at: now, liveGate: .enforcing)
        XCTAssertEqual(blockingRepairCard.tone, .issue)
        XCTAssertEqual(blockingRepairCard.symbol, "exclamationmark.triangle")
        XCTAssertEqual(blockingRepairCard.title, "Quiet hours")
        XCTAssertEqual(blockingRepairCard.pill, "Needs check")
        XCTAssertEqual(blockingRepairCard.spokenPill, "Needs check")
        XCTAssertTrue(blockingRepairCard.subtitle.contains("Blocking may not be active"))
        XCTAssertFalse(blockingRepairCard.subtitle.localizedCaseInsensitiveContains("until"))
        XCTAssertEqual(blockingRepairCard.secondaryIcon, "exclamationmark.triangle")
        XCTAssertEqual(blockingRepairCard.secondarySummary, "Quiet hours · needs check")

        let graceRepair = FlintDelayedBlockStatus(
            id: UUID(), scopeName: "Quiet hours ",
            phase: .grace(until: start, blockEnd: end),
            graceMinutes: 3, blockMinutes: 15,
            blockStart: start, blockEnd: end,
            needsRepair: true
        )
        let graceRepairCard = FlintDelayedBlockCardState.resolve(status: graceRepair, at: now, liveGate: .enforcing)
        XCTAssertEqual(graceRepairCard.tone, .issue)
        XCTAssertEqual(graceRepairCard.symbol, "exclamationmark.triangle")
        XCTAssertEqual(graceRepairCard.pill, "Needs check")
        XCTAssertFalse(graceRepairCard.subtitle.localizedCaseInsensitiveContains("starts at"))
        XCTAssertEqual(graceRepairCard.secondarySummary, "Quiet hours · needs check")

        let healthyBlocking = FlintDelayedBlockStatus(
            id: UUID(), scopeName: "Quiet hours ",
            phase: .blocking(until: end),
            graceMinutes: 3, blockMinutes: 15,
            blockStart: now.addingTimeInterval(-60), blockEnd: end,
            needsRepair: false, enteredBlocking: true
        )
        let healthyCard = FlintDelayedBlockCardState.resolve(status: healthyBlocking, at: now, liveGate: .enforcing)
        XCTAssertEqual(healthyCard.tone, .active)
        XCTAssertEqual(healthyCard.symbol, "lock.fill")
        XCTAssertTrue(healthyCard.subtitle.hasPrefix("Until "))
        XCTAssertTrue(healthyCard.pill.hasSuffix("left"))
        XCTAssertEqual(healthyCard.secondaryIcon, "lock.fill")
        XCTAssertTrue(healthyCard.secondarySummary.contains("active until"))

        let healthyGrace = FlintDelayedBlockStatus(
            id: UUID(), scopeName: "Quiet hours ",
            phase: .grace(until: start, blockEnd: end),
            graceMinutes: 3, blockMinutes: 15,
            blockStart: start, blockEnd: end,
            needsRepair: false
        )
        let healthyGraceCard = FlintDelayedBlockCardState.resolve(status: healthyGrace, at: now, liveGate: .enforcing)
        XCTAssertEqual(healthyGraceCard.tone, .active)
        XCTAssertEqual(healthyGraceCard.symbol, "clock")
        XCTAssertTrue(healthyGraceCard.subtitle.hasPrefix("Blocking starts at "))
        XCTAssertTrue(healthyGraceCard.pill.hasPrefix("Starts in "))
        XCTAssertEqual(healthyGraceCard.secondaryIcon, "clock")
        XCTAssertTrue(healthyGraceCard.secondarySummary.contains("starts at"))

        let pausedCard = FlintDelayedBlockCardState.resolve(status: healthyBlocking, at: now, liveGate: .pausedUnauthorized)
        XCTAssertEqual(pausedCard.tone, .paused)
        XCTAssertEqual(pausedCard.symbol, "exclamationmark.triangle")
        XCTAssertEqual(pausedCard.pill, "Paused")
    }

    func testTodayKeepsUnavailableCooldownsDistinctFromAnEmptyList() {
        let snapshot = TodayView.captureLiveProtection(
            readRecoveryGate: { .enforcing },
            readSchedules: { [] },
            readCooldownRules: { nil },
            readCooldownStatuses: { _, _ in
                XCTFail("Unavailable rules must not be projected")
                return []
            },
            readDelayedBlock: { _ in nil }
        )
        XCTAssertNil(snapshot.cooldownRules)
        XCTAssertTrue(snapshot.cooldownStatuses.isEmpty)
    }

    func testTodayLiveProtectionCaptureSamplesFreshWallTimeBeforeReadingProjections() {
        let staleNow = Date(timeIntervalSince1970: 1_800_000_000)
        let freshNow = staleNow.addingTimeInterval(600) // 10 minutes later after foreground resume

        let startInstant = FlintLedgerInstant(wall: staleNow, monotonic: 1_000, bootID: "boot-1")
        var rule = FlintUsageCooldownRule(
            id: "cd-1", name: "Instagram", selectionData: Data(),
            usageMinutes: 5, cooldownMinutes: 25, enabled: true, now: startInstant
        )
        rule.cooling = true
        rule.anchor = startInstant

        let delayed = FlintDelayedBlock(
            id: UUID(), scopeName: "Quiet hours", selectionData: Data(),
            graceMinutes: 3, blockMinutes: 20, now: startInstant, calendar: Calendar(identifier: .gregorian)
        )

        var cooldownReadDate: Date?
        var delayedReadDate: Date?

        let snapshot = TodayView.captureLiveProtection(
            now: { freshNow },
            readRecoveryGate: { .enforcing },
            readSchedules: { [] },
            readCooldownRules: { [rule] },
            readCooldownStatuses: { saved, sampled in
                XCTAssertEqual(saved.map(\.id), [rule.id])
                cooldownReadDate = sampled
                let instant = FlintLedgerInstant(wall: sampled, monotonic: 1_600, bootID: "boot-1")
                let projectedEnd = rule.projectedCooldownEnd(at: instant)
                return [
                    FlintUsageCooldownRuleStatus(
                        id: rule.id, name: rule.name, usageMinutes: 5, cooldownMinutes: 25,
                        enabled: true, cooling: true, cooldownEnd: projectedEnd,
                        removeAfterCooldown: false, needsRepair: false, wakeUnavailable: false,
                        message: "Locked"
                    )
                ]
            },
            readDelayedBlock: { sampled in
                delayedReadDate = sampled
                let instant = FlintLedgerInstant(wall: sampled, monotonic: 1_600, bootID: "boot-1")
                let phase = delayed.phase(at: instant)
                guard case let .blocking(until) = phase else { return nil }
                return FlintDelayedBlockStatus(
                    id: delayed.id, scopeName: delayed.scopeName, phase: phase,
                    graceMinutes: delayed.graceMinutes, blockMinutes: delayed.blockMinutes,
                    blockStart: delayed.blockStart, blockEnd: until, needsRepair: false
                )
            }
        )

        XCTAssertEqual(snapshot.sampledAt, freshNow)
        XCTAssertEqual(cooldownReadDate, freshNow)
        XCTAssertEqual(delayedReadDate, freshNow)
        // 25m cooldown started at staleNow (monotonic 1000); at monotonic 1600 (10m elapsed), 15m remain -> freshNow + 900 == staleNow + 1500.
        XCTAssertEqual(snapshot.cooldownStatuses.first?.cooldownEnd, staleNow.addingTimeInterval(25 * 60))
        // 3m grace + 20m block = 23m total; at monotonic 1600 (10m elapsed), 13m remain -> freshNow + 780 == staleNow + 1380.
        XCTAssertEqual(snapshot.delayedBlock?.blockEnd, staleNow.addingTimeInterval(23 * 60))
    }
}
