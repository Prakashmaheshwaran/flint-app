import SwiftUI
import UIKit
import XCTest
import FlintCore
@testable import Flint

@MainActor
final class FlintAccessibleControlTests: XCTestCase {
    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    func testGhostButtonAdaptsShapePaddingAndBorderForAccessibilitySizes() {
        XCTAssertEqual(GhostButtonStyle.cornerRadius(for: 44, accessibilitySize: false), 22)
        XCTAssertEqual(GhostButtonStyle.cornerRadius(for: 44, accessibilitySize: true), 18)
        XCTAssertGreaterThan(
            GhostButtonStyle.horizontalPadding(accessibilitySize: true),
            GhostButtonStyle.horizontalPadding(accessibilitySize: false)
        )
        XCTAssertGreaterThan(
            GhostButtonStyle.verticalPadding(accessibilitySize: true),
            GhostButtonStyle.verticalPadding(accessibilitySize: false)
        )
        XCTAssertGreaterThan(
            GhostButtonStyle.borderWidth(accessibilitySize: true),
            GhostButtonStyle.borderWidth(accessibilitySize: false)
        )

        for title in ["Replace selection", "Try again"] {
            for disabled in [false, true] {
                let button = Button(title) {}
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText))
                    .disabled(disabled)
                for width: CGFloat in [220, 305, 343] {
                    let regular = measure(button, width: width, size: .large)
                    let ax5 = measure(button, width: width, size: .accessibility5)
                    XCTAssertGreaterThanOrEqual(regular.height, 44)
                    XCTAssertGreaterThanOrEqual(ax5.height, regular.height)
                    XCTAssertLessThanOrEqual(regular.width, width + 0.5)
                    XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
                }
            }
        }
    }

    func testRuleNumberEntryCopyExplainsStepsUnitsAndLockedState() {
        let steppedMinutes = RuleNumberDraft(original: 30, range: 5...480, step: 5)
        XCTAssertEqual(
            RuleNumberEntryCopy.instructions(for: steppedMinutes, unit: .minutes, canEdit: true),
            "Enter 5 to 480 minutes in steps of 5."
        )
        XCTAssertEqual(
            RuleNumberEntryCopy.invalidMessage(for: steppedMinutes, unit: .minutes),
            "Use a whole number from 5 to 480 in steps of 5."
        )
        XCTAssertTrue(
            RuleNumberEntryCopy.instructions(for: steppedMinutes, unit: .minutes, canEdit: false)
                .contains("can’t be edited")
        )

        let opens = RuleNumberDraft(original: 3, range: 1...20, step: 1)
        XCTAssertEqual(
            RuleNumberEntryCopy.instructions(for: opens, unit: .opens, canEdit: true),
            "Enter 1 to 20 opens."
        )
        XCTAssertEqual(
            RuleNumberEntryCopy.invalidMessage(for: opens, unit: .opens),
            "Use a whole number from 1 to 20."
        )

        let steppedOpens = RuleNumberDraft(original: 2, range: 2...10, step: 2)
        XCTAssertEqual(
            RuleNumberEntryCopy.instructions(for: steppedOpens, unit: .opens, canEdit: true),
            "Enter 2 to 10 opens in steps of 2."
        )
        XCTAssertEqual(
            RuleNumberEntryCopy.invalidMessage(for: steppedOpens, unit: .opens),
            "Use a whole number from 2 to 10 in steps of 2."
        )
    }

    func testDisabledRuleCountControlFitsNarrowAndAccessibilityWidths() {
        let control = RuleCountControl(title: "Block for", value: .constant(25), range: 1...1_440)
            .disabled(true)
        for width: CGFloat in [240, 303, 335] {
            let regular = measure(control, width: width, size: .large)
            let ax5 = measure(control, width: width, size: .accessibility5)
            XCTAssertGreaterThanOrEqual(regular.height, 44)
            XCTAssertGreaterThan(ax5.height, regular.height)
            XCTAssertLessThanOrEqual(regular.width, width + 0.5)
            XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
        }
    }

    func testRuleGroupLabelDistinguishesPendingSelectionFromAppliedAndUnsupportedStates() {
        XCTAssertEqual(RuleGroupLabel.statusSymbol(problem: nil, selected: false), "circle")
        XCTAssertEqual(RuleGroupLabel.statusSymbol(problem: nil, selected: true), "circle.inset.filled")
        XCTAssertNotEqual(RuleGroupLabel.statusSymbol(problem: nil, selected: true), "checkmark.circle.fill")
        XCTAssertEqual(RuleGroupLabel.statusSymbol(problem: .allowAppsOnly, selected: false), "exclamationmark.circle")
        XCTAssertNotEqual(RuleGroupLabel.statusSymbol(problem: .allowAppsOnly, selected: false), "info.circle")

        let pending = RuleGroupLabel(name: "Everyday essentials", counts: .init(apps: 4), problem: nil, selected: true)
        let unsupported = RuleGroupLabel(
            name: "Study and reading",
            counts: .init(apps: 2, categories: 1, sites: 1),
            problem: .allowAppsOnly,
            selected: false
        )
        for label in [pending, unsupported] {
            for width: CGFloat in [240, 305, 335] {
                let regular = measure(label, width: width, size: .large)
                let ax5 = measure(label, width: width, size: .accessibility5)
                XCTAssertGreaterThanOrEqual(regular.height, 44)
                XCTAssertGreaterThan(ax5.height, regular.height)
                XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
            }
        }
    }

    func testScheduleDayBarTracksElapsedTodayAndHidesUnlabeledBarAtAccessibilitySizes() throws {
        XCTAssertTrue(ScheduleDayBarMetrics.showsBar(for: .large))
        XCTAssertTrue(ScheduleDayBarMetrics.showsBar(for: .xxxLarge))
        XCTAssertFalse(ScheduleDayBarMetrics.showsBar(for: .accessibility1))
        XCTAssertFalse(ScheduleDayBarMetrics.showsBar(for: .accessibility5))

        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-28T08:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let protection = FlintRuleProtection(timeZoneID: calendar.timeZone.identifier)
        let rules = [
            FlintScheduleRule(name: "Wind down", schedule: .init(startHour: 22, endHour: 6), protection: protection),
            FlintScheduleRule(name: "Deep work", schedule: .init(daysOfWeek: [2, 3], startHour: 9, endHour: 12), protection: protection),
        ]
        let week = ScheduleWeek(rules: rules, timeline: .init(rules: rules, at: now, calendar: calendar))
        let today = try XCTUnwrap(week.days.first)
        let tomorrow = try XCTUnwrap(week.days.dropFirst().first)

        // 08:00 UTC is 03:00 EST -> 3 / 24 = 0.125 elapsed.
        XCTAssertEqual(try XCTUnwrap(ScheduleDayBarMetrics.elapsedFraction(for: today, now: now)), 0.125, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(ScheduleDayBarMetrics.elapsedFraction(for: today, now: nil)), 0.125, accuracy: 0.0001)
        XCTAssertNil(ScheduleDayBarMetrics.elapsedFraction(for: tomorrow, now: now))
        XCTAssertNil(ScheduleDayBarMetrics.elapsedFraction(for: tomorrow, now: nil))
        XCTAssertNil(ScheduleDayBarMetrics.elapsedFraction(for: today, now: today.window.start))

        let card = ScheduleDayCard(day: today, now: now)
        for width: CGFloat in [270, 335] {
            let regular = measure(card, width: width, size: .large)
            let ax5 = measure(card, width: width, size: .accessibility5)
            XCTAssertGreaterThan(regular.height, 140)
            XCTAssertGreaterThan(ax5.height, regular.height)
            XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
        }
    }
}
