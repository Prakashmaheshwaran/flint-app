import FlintCore
import SwiftUI
import UIKit
import XCTest
@testable import Flint

/// Targeted unit & 375pt layout regressions for UX & Accessibility Repair Batch 5
/// (`SWP5-P2-1..5`; `SWP5-U01..SWP5-U04`).
@MainActor
final class FlintUXRepairBatch5Tests: XCTestCase {
    private let english = Locale(identifier: "en_US")
    private let french = Locale(identifier: "fr_FR")

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 4_000))
    }

    private func schedule(
        days: Set<Int> = Set(1...7),
        startHour: Int = 22,
        startMinute: Int = 30,
        endHour: Int = 7,
        endMinute: Int = 0
    ) -> FlintSchedule {
        FlintSchedule(
            daysOfWeek: days,
            startHour: startHour,
            startMinute: startMinute,
            endHour: endHour,
            endMinute: endMinute
        )
    }

    // MARK: - SWP5-U01: Sleep Dial Duration Breakpoint

    func testSleepDialDurationMovesBelowDialAtXXLargeAndAboveSWP5U01() {
        let insideDial: [DynamicTypeSize] = [.xSmall, .small, .medium, .large, .xLarge]
        for size in insideDial {
            XCTAssertFalse(
                SleepDialHeaderLayout.showsDurationBelowDial(for: size),
                "Expected duration inside dial at \(size)"
            )
        }

        let belowDial: [DynamicTypeSize] = [
            .xxLarge,
            .xxxLarge,
            .accessibility1,
            .accessibility2,
            .accessibility3,
            .accessibility4,
            .accessibility5
        ]
        for size in belowDial {
            XCTAssertTrue(
                SleepDialHeaderLayout.showsDurationBelowDial(for: size),
                "Expected duration below dial at \(size)"
            )
        }
    }

    // MARK: - SWP5-U02: Spoken Time Summary & Timezone Formatting

    func testSpokenTimeSummaryUsesPlainWordsAndReadableTimeZoneSWP5U02() {
        let overnight = schedule(startHour: 22, startMinute: 30, endHour: 7, endMinute: 0)
        let spokenOvernight = SleepPresentation.spokenTimeSummary(
            overnight,
            timeZoneID: "America/New_York",
            locale: english
        )
        XCTAssertTrue(spokenOvernight.contains(" to "), "Expected spoken 'to' separator: \(spokenOvernight)")
        XCTAssertTrue(spokenOvernight.contains("next morning"), "Expected overnight phrasing: \(spokenOvernight)")
        XCTAssertFalse(spokenOvernight.contains("→"))
        XCTAssertFalse(spokenOvernight.contains("/"))
        XCTAssertFalse(spokenOvernight.contains("_"))
        XCTAssertTrue(spokenOvernight.contains("Eastern"), "Expected localized timezone name: \(spokenOvernight)")

        // Same-day window omits "next morning" and keeps locale-formatted clock times.
        let sameDay = schedule(startHour: 19, startMinute: 0, endHour: 21, endMinute: 15)
        let spokenSameDay = SleepPresentation.spokenTimeSummary(
            sameDay,
            timeZoneID: "Europe/Warsaw",
            locale: french
        )
        XCTAssertTrue(spokenSameDay.contains("19:00"))
        XCTAssertTrue(spokenSameDay.contains("21:15"))
        XCTAssertTrue(spokenSameDay.contains(" to "))
        XCTAssertFalse(spokenSameDay.contains("next morning"))
        XCTAssertFalse(spokenSameDay.contains("→"))
        XCTAssertFalse(spokenSameDay.contains("/"))
        XCTAssertFalse(spokenSameDay.contains("_"))

        // Fallback formatting for unknown/custom IANA IDs removes slashes and underscores.
        let spokenFallback = SleepPresentation.spokenTimeSummary(
            overnight,
            timeZoneID: "Custom_Region/Test_City",
            locale: english
        )
        XCTAssertTrue(spokenFallback.contains("Custom Region, Test City"), "Got: \(spokenFallback)")
        XCTAssertFalse(spokenFallback.contains("→"))
        XCTAssertFalse(spokenFallback.contains("/"))
        XCTAssertFalse(spokenFallback.contains("_"))

        // Empty or whitespace timezone ID omits trailing comma cleanly.
        let spokenBlankZone = SleepPresentation.spokenTimeSummary(
            sameDay,
            timeZoneID: "   ",
            locale: english
        )
        XCTAssertFalse(spokenBlankZone.hasSuffix(","))
        XCTAssertFalse(spokenBlankZone.contains("→"))

        // Visual timeSummary remains untouched for sighted labels & existing tests.
        let visualOvernight = SleepPresentation.timeSummary(overnight, locale: english)
        XCTAssertTrue(visualOvernight.contains("→"))
        XCTAssertTrue(visualOvernight.hasSuffix("next morning"))
    }

    // MARK: - SWP5-U03: PIN Save Failure Copy & Disabled Sleep Nights Opacity

    func testPINSaveFailureConstantsAndDisabledNightsOpacitySWP5U03() {
        XCTAssertEqual(
            PINSetupPresentation.saveFailedMessage,
            "Couldn’t save your PIN. Please try again."
        )
        XCTAssertEqual(PINSetupPresentation.saveErrorIdentifier, "pin.setup.saveError")

        XCTAssertEqual(SleepModeView.nightsOpacity(disabled: true), 0.45, accuracy: 0.0001)
        XCTAssertEqual(SleepModeView.nightsOpacity(disabled: false), 1.0, accuracy: 0.0001)
    }

    // MARK: - SWP5-U04: 375pt Layout Hosting at Regular, XXXL & AX5

    func testSleepDialHeaderAndPINSetupFit375ptAtXXXLAndAX5SWP5U04() {
        var config = FlintSleepConfig.default
        config.enabled = true
        config.sleepAssist = .fullAssist
        config.schedule = schedule(startHour: 22, startMinute: 45, endHour: 9, endMinute: 30)

        let sleepVM = SleepModeViewModel(
            snapshot: { (config: config, rules: []) },
            groups: { [] },
            health: { nil }
        )

        let dialLarge = measure(SleepDialHeader(vm: sleepVM), width: 375, size: .large)
        let dialXXXL = measure(SleepDialHeader(vm: sleepVM), width: 375, size: .xxxLarge)
        let dialAX5 = measure(SleepDialHeader(vm: sleepVM), width: 375, size: .accessibility5)

        XCTAssertLessThanOrEqual(dialLarge.width, 375.5)
        XCTAssertLessThanOrEqual(dialXXXL.width, 375.5)
        XCTAssertLessThanOrEqual(dialAX5.width, 375.5)
        XCTAssertGreaterThan(dialXXXL.height, dialLarge.height, "Duration should move below dial at XXXL")
        XCTAssertGreaterThan(dialAX5.height, dialLarge.height, "Duration should move below dial at AX5")

        let appLock = FlintAppLock(store: nil)
        let pinSetup = PINSetupView(appLock: appLock, onSave: { _ in false })
        let pinXXXL = measure(pinSetup, width: 375, size: .xxxLarge)
        let pinAX5 = measure(pinSetup, width: 375, size: .accessibility5)

        XCTAssertLessThanOrEqual(pinXXXL.width, 375.5)
        XCTAssertGreaterThan(pinXXXL.height, 0)
        XCTAssertLessThanOrEqual(pinAX5.width, 375.5)
        XCTAssertGreaterThan(pinAX5.height, 0)
    }
}
