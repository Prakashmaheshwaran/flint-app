import XCTest
import CoreGraphics
import FlintCore
@testable import Flint

/// Regression tests for Wave 6 #4: Optional Local Daily Focus Target Line in Insights (`foqos#373`).
/// Covers `W6-4-U01` (storage default, round-trip, fail-closed), `W6-4-U02` (peak scaling and Y clamping),
/// and `W6-4-U03` (natural spoken VoiceOver summary without middle-dots or abbreviations).
final class FlintDailyFocusTargetTests: XCTestCase {

    // MARK: - W6-4-U01: Default .off, persistence round-trip, fail-closed unknown/negative values

    func testW64U01_DefaultStorageKeyCasesAndRoundTripPersistence() throws {
        let suite = "FlintDailyFocusTargetTests.u01.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(FocusDailyTarget.storageKey, "flint.insights.dailyFocusTargetMinutes")
        XCTAssertEqual(FocusDailyTarget.load(from: defaults), .off)
        XCTAssertEqual(FocusDailyTarget.off.rawValue, 0)
        XCTAssertNil(FocusDailyTarget.off.targetSeconds)
        XCTAssertNil(FocusDailyTarget.off.compactLabel)
        XCTAssertEqual(FocusDailyTarget.off.pickerTitle, "Off")
        XCTAssertEqual(FocusDailyTarget.off.spokenTitle, "Off")

        let expected: [(FocusDailyTarget, Int, TimeInterval?, String, String?, String)] = [
            (.off, 0, nil, "Off", nil, "Off"),
            (.minutes30, 30, 1_800, "30 min", "30m", "30 minutes"),
            (.hour1, 60, 3_600, "1 hr", "1h", "1 hour"),
            (.hours2, 120, 7_200, "2 hr", "2h", "2 hours"),
            (.hours4, 240, 14_400, "4 hr", "4h", "4 hours"),
            (.hours6, 360, 21_600, "6 hr", "6h", "6 hours"),
            (.hours8, 480, 28_800, "8 hr", "8h", "8 hours"),
        ]
        XCTAssertEqual(FocusDailyTarget.allCases, expected.map(\.0))

        for (option, minutes, seconds, pickerTitle, compactLabel, spokenTitle) in expected {
            XCTAssertEqual(option.rawValue, minutes)
            XCTAssertEqual(option.id, minutes)
            XCTAssertEqual(option.targetSeconds, seconds)
            XCTAssertEqual(option.pickerTitle, pickerTitle)
            XCTAssertEqual(option.compactLabel, compactLabel)
            XCTAssertEqual(option.spokenTitle, spokenTitle)

            option.save(to: defaults)
            XCTAssertEqual(defaults.integer(forKey: FocusDailyTarget.storageKey), minutes)
            XCTAssertEqual(FocusDailyTarget(storedMinutes: minutes), option)
            XCTAssertEqual(FocusDailyTarget.load(from: defaults), option)
        }
    }

    func testW64U01_UnknownNegativeAndCorruptStoredValuesFailClosedToOff() throws {
        let suite = "FlintDailyFocusTargetTests.failclosed.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        for invalid in [-480, -60, -1, 1, 15, 45, 90, 180, 300, 720, Int.min, Int.max] {
            XCTAssertEqual(
                FocusDailyTarget(storedMinutes: invalid),
                .off,
                "Unknown/negative stored minutes \(invalid) must fail closed to .off"
            )
            defaults.set(invalid, forKey: FocusDailyTarget.storageKey)
            XCTAssertEqual(FocusDailyTarget.load(from: defaults), .off)
        }

        defaults.set("120", forKey: FocusDailyTarget.storageKey)
        XCTAssertEqual(FocusDailyTarget.load(from: defaults), .off)

        defaults.set(true, forKey: FocusDailyTarget.storageKey)
        XCTAssertEqual(FocusDailyTarget.load(from: defaults), .off)

        defaults.set(Data([0xFF]), forKey: FocusDailyTarget.storageKey)
        XCTAssertEqual(FocusDailyTarget.load(from: defaults), .off)
    }

    // MARK: - W6-4-U02: Effective peak scaling and targetLineY clamping

    func testW64U02_EffectivePeakScalesWithTargetAndRestoresDayPeakWhenOff() {
        // Empty / all-nil / zero days clamp to minimum 1s.
        XCTAssertEqual(FocusWeekChartGeometry.effectivePeak(daySeconds: [], targetSeconds: nil), 1)
        XCTAssertEqual(FocusWeekChartGeometry.effectivePeak(daySeconds: [nil, 0, nil], targetSeconds: nil), 1)

        // Target exceeding max day expands peak so dashed line fits inside plot.
        XCTAssertEqual(
            FocusWeekChartGeometry.effectivePeak(daySeconds: [nil, 1_800, 3_600, 0], targetSeconds: 7_200),
            7_200
        )

        // Max day exceeding target keeps day peak.
        XCTAssertEqual(
            FocusWeekChartGeometry.effectivePeak(daySeconds: [1_800, 10_800, 3_600], targetSeconds: 7_200),
            10_800
        )

        // Off (`nil` target) restores pure day-peak scaling.
        XCTAssertEqual(
            FocusWeekChartGeometry.effectivePeak(daySeconds: [nil, 1_800, 3_600, 0], targetSeconds: nil),
            3_600
        )

        // Negative or non-finite values cannot corrupt peak scaling.
        XCTAssertEqual(
            FocusWeekChartGeometry.effectivePeak(
                daySeconds: [-600, .nan, .infinity, 1_800],
                targetSeconds: .nan
            ),
            1_800
        )
    }

    func testW64U02_TargetLineYClampsStrictlyWithinPlotHeight() {
        let height: CGFloat = 56

        // Top of plot when target equals peak.
        XCTAssertEqual(
            FocusWeekChartGeometry.targetLineY(targetSeconds: 7_200, peak: 7_200, plotHeight: height),
            0,
            accuracy: 0.001
        )
        // Exact vertical midpoint when target is half of peak.
        XCTAssertEqual(
            FocusWeekChartGeometry.targetLineY(targetSeconds: 3_600, peak: 7_200, plotHeight: height),
            28,
            accuracy: 0.001
        )
        // Bottom of plot when target is zero.
        XCTAssertEqual(
            FocusWeekChartGeometry.targetLineY(targetSeconds: 0, peak: 7_200, plotHeight: height),
            height,
            accuracy: 0.001
        )
        // Over-peak clamps to top (0); negative target clamps to bottom (plotHeight).
        XCTAssertEqual(
            FocusWeekChartGeometry.targetLineY(targetSeconds: 28_800, peak: 7_200, plotHeight: height),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            FocusWeekChartGeometry.targetLineY(targetSeconds: -300, peak: 7_200, plotHeight: height),
            height,
            accuracy: 0.001
        )
        // Degenerate peak / non-finite / non-positive plotHeight stay bounded.
        for badY in [
            FocusWeekChartGeometry.targetLineY(targetSeconds: 1_800, peak: 0, plotHeight: height),
            FocusWeekChartGeometry.targetLineY(targetSeconds: 1_800, peak: -10, plotHeight: height),
            FocusWeekChartGeometry.targetLineY(targetSeconds: .nan, peak: 3_600, plotHeight: height),
            FocusWeekChartGeometry.targetLineY(targetSeconds: .infinity, peak: 3_600, plotHeight: height),
        ] {
            XCTAssertGreaterThanOrEqual(badY, 0)
            XCTAssertLessThanOrEqual(badY, height)
        }
        XCTAssertEqual(
            FocusWeekChartGeometry.targetLineY(targetSeconds: 3_600, peak: 7_200, plotHeight: 0),
            0
        )
        XCTAssertEqual(
            FocusWeekChartGeometry.targetLineY(targetSeconds: 3_600, peak: 7_200, plotHeight: -10),
            0
        )
    }

    // MARK: - W6-4-U03: Natural spoken VoiceOver summary

    @MainActor
    func testW64U03_SpokenAccessibilitySummaryIsNaturalWithZeroMiddleDotsOrAbbreviations() {
        XCTAssertNil(FocusHistorySection.dailyTargetAccessibilitySummary(for: .off))

        let expectedSummaries: [(FocusDailyTarget, String)] = [
            (.minutes30, "Daily target: 30 minutes."),
            (.hour1, "Daily target: 1 hour."),
            (.hours2, "Daily target: 2 hours."),
            (.hours4, "Daily target: 4 hours."),
            (.hours6, "Daily target: 6 hours."),
            (.hours8, "Daily target: 8 hours."),
        ]

        for (target, expected) in expectedSummaries {
            let summary = FocusHistorySection.dailyTargetAccessibilitySummary(for: target)
            XCTAssertEqual(summary, expected)
            if let summary {
                XCTAssertFalse(summary.contains("·"), "VoiceOver summary must not contain middle dot: \(summary)")
                XCTAssertFalse(summary.contains("hr"), "VoiceOver summary must not contain 'hr' abbreviation: \(summary)")
                XCTAssertFalse(summary.contains("min."), "VoiceOver summary must not abbreviate minutes: \(summary)")
                if let compact = target.compactLabel {
                    XCTAssertFalse(summary.contains(compact), "VoiceOver summary must not leak compact label '\(compact)': \(summary)")
                }
            }
        }
    }
}
