import XCTest
import SwiftUI
import UIKit
@testable import FlintCore
@testable import Flint

/// Regression tests for Hardening Batch 3D (Core Accessibility & Contrast — disjoint slice):
/// - A11Y-M1: EmergencyPassDisclosure spoken helpers (0 "·") & EmergencyPassSheetTiles accessibilitySummary (0 "—").
/// - A11Y-M2: OpenLimitsView human city/spoken timezone formatting & comma-separated VoiceOver labels on OpenLimitsView/LimitsView.
/// - A11Y-M3: FlintDotPill default dot & FlintTabIcon selected accent use FlintBrand.emberText (>= 3:1 Light contrast).
/// - A11Y-L1 (disjoint files): ScheduleWeekdays & InstagramPresetScheduleHeader spoken labels (0 "·").
/// - A11Y-L3: StatsReportHelpPresentation dismiss/title contract.
final class FlintHardeningBatch3DA11yTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_206_800)

    // MARK: - A11Y-M1: EmergencyPassSheet

    func testA11YM1SpokenDisclosuresContainNoMiddleDotAndPreserveRedaction() {
        let end = now.addingTimeInterval(1800)
        let timedSession = FlintActiveSession(
            name: "Private Focus",
            startedAt: now,
            endsAt: end,
            breakLevel: .hardcore,
            monitorName: "session",
            monotonicStart: 100,
            bootSessionID: "boot-1"
        )
        let openSession = FlintActiveSession(
            name: "Open Focus",
            startedAt: now,
            endsAt: nil,
            breakLevel: .harder,
            monitorName: "session-open"
        )
        let clock = FlintClock(now: { self.now }, monotonic: { 100 }, bootSessionID: { "boot-1" }, calendar: { .current })

        let spokenRedactedTimed = EmergencyPassDisclosure.spokenSession(timedSession, redacted: true, clock: clock)
        XCTAssertFalse(spokenRedactedTimed.contains("·"))
        XCTAssertFalse(spokenRedactedTimed.contains("Private Focus"))
        XCTAssertEqual(spokenRedactedTimed, "Hardcore, \(FlintEmergencyPassStatus.dateText(end))")

        let spokenRedactedOpen = EmergencyPassDisclosure.spokenSession(openSession, redacted: true, clock: clock)
        XCTAssertFalse(spokenRedactedOpen.contains("·"))
        XCTAssertEqual(spokenRedactedOpen, "Harder, until ended")

        XCTAssertEqual(EmergencyPassDisclosure.spokenSession(timedSession, redacted: false, clock: clock), "Private Focus")

        // Rule disclosures: normal, shifted wall clock, and elapsed.
        let naturalEnd = now.addingTimeInterval(18 * 60)
        let observedRuleWall = now.addingTimeInterval(4 * 60)
        let checkpoint = FlintLedgerInstant(wall: observedRuleWall, monotonic: 10_240, bootID: "boot-a")
        let rule = FlintPassCommitment(
            id: "delayed-block",
            name: "Secret Quiet Hours",
            kind: .delayedBlock,
            naturalStart: now,
            naturalEnd: naturalEnd,
            storeName: "flint.db",
            activityName: "flint.db.m.1",
            tier: .hardcore,
            trustedRuleTime: checkpoint
        )

        let normalClock = FlintClock(now: { observedRuleWall }, monotonic: { 10_240 }, bootSessionID: { "boot-a" }, calendar: { .current })
        let normalSpoken = EmergencyPassDisclosure.spokenRule(rule, redacted: false, clock: normalClock)
        XCTAssertFalse(normalSpoken.contains("·"))
        XCTAssertEqual(normalSpoken, "Secret Quiet Hours, ends \(FlintEmergencyPassStatus.dateText(naturalEnd))")

        let redactedNormalSpoken = EmergencyPassDisclosure.spokenRule(rule, redacted: true, clock: normalClock)
        XCTAssertFalse(redactedNormalSpoken.contains("·"))
        XCTAssertFalse(redactedNormalSpoken.contains("Secret"))
        XCTAssertEqual(redactedNormalSpoken, "Hardcore, ends \(FlintEmergencyPassStatus.dateText(naturalEnd))")

        let shiftedWall = observedRuleWall.addingTimeInterval(3600)
        let shiftedClock = FlintClock(now: { shiftedWall }, monotonic: { 10_240 }, bootSessionID: { "boot-a" }, calendar: { .current })
        let expectedAdjusted = FlintEmergencyPassStatus.dateText(shiftedWall.addingTimeInterval(14 * 60))
        let shiftedSpoken = EmergencyPassDisclosure.spokenRule(rule, redacted: true, clock: shiftedClock)
        XCTAssertFalse(shiftedSpoken.contains("·"))
        XCTAssertEqual(shiftedSpoken, "Hardcore, ends about \(expectedAdjusted)")

        let elapsedClock = FlintClock(
            now: { shiftedWall.addingTimeInterval(15 * 60) },
            monotonic: { 10_240 + 15 * 60 },
            bootSessionID: { "boot-a" },
            calendar: { .current }
        )
        let elapsedSpoken = EmergencyPassDisclosure.spokenRule(rule, redacted: false, clock: elapsedClock)
        XCTAssertFalse(elapsedSpoken.contains("·"))
        XCTAssertEqual(elapsedSpoken, "Secret Quiet Hours, end time passed (refresh to confirm)")
    }

    func testA11YM1PassTilesAccessibilitySummaryReplacesEmDashWithUnavailable() {
        let readyStatus = FlintEmergencyPassStatus(
            pass: FlintPassStatus(eligibility: .available, recoveryRemaining: 0),
            nextAvailableAt: nil,
            recoveryUntil: nil,
            recovery: nil,
            timeUncertain: false
        )
        let readyTiles = EmergencyPassSheetTiles(status: readyStatus)
        XCTAssertEqual(readyTiles.accessibilitySummary, "1 pass left this week. Next pass Ready.")
        XCTAssertFalse(readyTiles.accessibilitySummary.contains("—"))

        let unavailableStatus = FlintEmergencyPassStatus(
            pass: FlintPassStatus(eligibility: .unavailable, recoveryRemaining: 0),
            nextAvailableAt: nil,
            recoveryUntil: nil,
            recovery: nil,
            timeUncertain: false
        )
        for status in [nil, unavailableStatus] {
            let tiles = EmergencyPassSheetTiles(status: status)
            XCTAssertEqual(tiles.nextPassValue, "—")
            XCTAssertEqual(tiles.accessibilitySummary, "0 passes left this week. Next pass unavailable.")
            XCTAssertFalse(tiles.accessibilitySummary.contains("—"))
        }

        let nextDate = now.addingTimeInterval(6 * 86_400)
        let coolingStatus = FlintEmergencyPassStatus(
            pass: FlintPassStatus(eligibility: .coolingDown(remaining: 6 * 86_400), recoveryRemaining: 0),
            nextAvailableAt: nextDate,
            recoveryUntil: nil,
            recovery: nil,
            timeUncertain: false
        )
        let expectedDay = nextDate.formatted(.dateTime.month(.abbreviated).day())
        let coolingTiles = EmergencyPassSheetTiles(status: coolingStatus)
        XCTAssertEqual(coolingTiles.accessibilitySummary, "0 passes left this week. Next pass \(expectedDay).")
        XCTAssertFalse(coolingTiles.accessibilitySummary.contains("—"))
    }

    // MARK: - A11Y-M2: OpenLimitsView & LimitsView

    func testA11YM2OpenLimitsSubtitleFormatsHumanCityAndSpokenLabelsStripSeparators() {
        let english = Locale(identifier: "en_US")

        let nySubtitle = OpenLimitsView.subtitleText(breakLevel: .hardcore, timeZoneID: "America/New_York")
        XCTAssertEqual(nySubtitle, "Hardcore · Resets daily (New York)")
        XCTAssertFalse(nySubtitle.contains("/"))
        XCTAssertFalse(nySubtitle.contains("_"))

        let baSubtitle = OpenLimitsView.subtitleText(breakLevel: .easy, timeZoneID: "America/Argentina/Buenos_Aires")
        XCTAssertEqual(baSubtitle, "Easy · Resets daily (Buenos Aires)")
        XCTAssertFalse(baSubtitle.contains("/"))
        XCTAssertFalse(baSubtitle.contains("_"))

        let invalidSubtitle = OpenLimitsView.subtitleText(breakLevel: .harder, timeZoneID: "///")
        XCTAssertEqual(invalidSubtitle, "Harder · Resets daily")
        XCTAssertFalse(invalidSubtitle.contains("/"))
        XCTAssertFalse(invalidSubtitle.contains("_"))

        let spokenSubtitle = OpenLimitsView.subtitleAccessibilityLabel(
            breakLevel: .hardcore,
            timeZoneID: "America/New_York",
            locale: english
        )
        XCTAssertFalse(spokenSubtitle.contains("·"))
        XCTAssertFalse(spokenSubtitle.contains("/"))
        XCTAssertFalse(spokenSubtitle.contains("_"))
        XCTAssertTrue(spokenSubtitle.contains("Hardcore"))
        XCTAssertTrue(spokenSubtitle.contains("Eastern Time"))

        let rowLabel = OpenLimitsView.rowAccessibilityLabel(
            name: "Feeds",
            opensAllowed: 3,
            breakLevel: .hardcore,
            timeZoneID: "America/New_York",
            requiresTierReview: true,
            statusCaption: "Armed",
            locale: english
        )
        XCTAssertFalse(rowLabel.contains("·"))
        XCTAssertFalse(rowLabel.contains("/"))
        XCTAssertFalse(rowLabel.contains("_"))
        XCTAssertTrue(rowLabel.contains("3 opens per day"))
        XCTAssertTrue(rowLabel.contains("Resets daily in Eastern Time"))
        XCTAssertTrue(rowLabel.contains("Review migrated tier"))
        XCTAssertTrue(rowLabel.contains("Armed"))
    }

    func testA11YM2LimitsViewSpokenLabelsContainNoMiddleDot() {
        let subtitleLabel = LimitsView.subtitleAccessibilityLabel(breakLevel: .harder)
        XCTAssertEqual(subtitleLabel, "Resets daily, Harder")
        XCTAssertFalse(subtitleLabel.contains("·"))

        let rowLabel = LimitsView.rowAccessibilityLabel(
            name: "Social",
            thresholdMinutes: 30,
            breakLevel: .hardcore,
            requiresTierReview: false,
            statusCaption: "Armed"
        )
        XCTAssertFalse(rowLabel.contains("·"))
        XCTAssertEqual(rowLabel, "Social, 30 minutes per day, Resets daily, Hardcore, Armed")
    }

    // MARK: - A11Y-M3: FlintDotPill & FlintTabIcon non-text contrast

    func testA11YM3FlintDotPillAndTabIconUseEmberTextWithLightModeContrast() throws {
        let pillDot = try XCTUnwrap(FlintDotPill(text: "Protected").dot)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let expected = UIColor(FlintBrand.emberText).resolvedColor(with: traits)
            XCTAssertEqual(UIColor(FlintDotPill.defaultDotColor).resolvedColor(with: traits), expected)
            XCTAssertEqual(UIColor(pillDot).resolvedColor(with: traits), expected)
            XCTAssertEqual(UIColor(FlintTabIcon.selectedAccentColor).resolvedColor(with: traits), expected)
        }

        let light = UITraitCollection(userInterfaceStyle: .light)
        let accent = UIColor(FlintBrand.emberText).resolvedColor(with: light)
        let rawEmber = UIColor(FlintBrand.ember).resolvedColor(with: light)
        let ground = UIColor(FlintBrand.ground).resolvedColor(with: light)
        let card = UIColor(FlintBrand.card).resolvedColor(with: light)

        XCTAssertNotEqual(accent, rawEmber, "Light-mode accent must use calibrated emberText, not raw ember")
        XCTAssertGreaterThanOrEqual(Self.contrastRatio(accent, ground), 3.0, "Accent must meet WCAG 3:1 against Light ground")
        XCTAssertGreaterThanOrEqual(Self.contrastRatio(accent, card), 3.0, "Accent must meet WCAG 3:1 against Light card")
    }

    // MARK: - A11Y-L1 (Disjoint files): ScheduleDraftTiming & InstagramPresetView

    func testA11YL1DisjointSectionHeadersSpeakWithoutMiddleDot() {
        XCTAssertEqual(ScheduleWeekdays.headerAccessibilityLabel(days: []), "Repeat on")
        XCTAssertEqual(ScheduleWeekdays.headerAccessibilityLabel(days: ScheduleDraftDays.everyDay), "Repeats, Every day")
        XCTAssertEqual(ScheduleWeekdays.headerAccessibilityLabel(days: ScheduleDraftDays.weekdays), "Repeats, Weekdays")
        XCTAssertEqual(ScheduleWeekdays.headerAccessibilityLabel(days: ScheduleDraftDays.weekends), "Repeats, Weekends")
        XCTAssertEqual(ScheduleWeekdays.headerAccessibilityLabel(days: [2]), "Repeats, 1 day")
        XCTAssertEqual(ScheduleWeekdays.headerAccessibilityLabel(days: [2, 4, 6]), "Repeats, 3 days")

        for days: Set<Int> in [[], ScheduleDraftDays.everyDay, ScheduleDraftDays.weekdays, ScheduleDraftDays.weekends, [2], [2, 4, 6]] {
            XCTAssertFalse(ScheduleWeekdays.headerAccessibilityLabel(days: days).contains("·"))
        }

        XCTAssertEqual(InstagramPresetScheduleHeader.title, "Every day · local time")
        XCTAssertEqual(InstagramPresetScheduleHeader.accessibilityLabel, "Every day, local time")
        XCTAssertFalse(InstagramPresetScheduleHeader.accessibilityLabel.contains("·"))
    }

    // MARK: - A11Y-L3: StatsView reportHelp sheet presentation

    func testA11YL3StatsReportHelpPresentationDefinesTopDismissTitle() {
        XCTAssertEqual(StatsReportHelpPresentation.title, "Screen Time reports")
        XCTAssertEqual(StatsReportHelpPresentation.dismissButtonTitle, "Done")
    }

    // MARK: - Helpers

    private static func contrastRatio(_ lhs: UIColor, _ rhs: UIColor) -> Double {
        let l1 = relativeLuminance(lhs)
        let l2 = relativeLuminance(rhs)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func relativeLuminance(_ color: UIColor) -> Double {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linearize(_ c: CGFloat) -> Double {
            let v = Double(c)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }
}
