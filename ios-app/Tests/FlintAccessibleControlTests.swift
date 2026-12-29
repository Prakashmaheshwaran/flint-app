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

    func testSharedButtonStylesExpandContainerHeightForMultiLineAX5Labels() throws {
        // Width matches a 375pt viewport inside a FlintCard (16pt outer + 16pt card padding each side).
        let cardWidth: CGFloat = 311
        let styles: [(String, AnyView, AnyView, CGFloat)] = [
            (
                "EmberButtonStyle",
                AnyView(Button("OK") {}.buttonStyle(EmberButtonStyle())),
                AnyView(Button("Save and start Hardcore") {}.buttonStyle(EmberButtonStyle())),
                56
            ),
            (
                "BoneButtonStyle",
                AnyView(Button("OK") {}.buttonStyle(BoneButtonStyle())),
                AnyView(Button("Save and start Hardcore") {}.buttonStyle(BoneButtonStyle())),
                56
            ),
            (
                "QuietButtonStyle",
                AnyView(Button("OK") {}.buttonStyle(QuietButtonStyle())),
                AnyView(Button("Review & update idle rules") {}.buttonStyle(QuietButtonStyle())),
                48
            ),
            (
                "GhostButtonStyle",
                AnyView(Button("OK") {}.buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))),
                AnyView(
                    Button(action: {}) {
                        Text("Review & update idle rules")
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                ),
                44
            ),
            (
                "ChipButtonStyle",
                AnyView(Button("OK") {}.buttonStyle(ChipButtonStyle(selected: false, height: 44, stretch: true))),
                AnyView(Button("Review & update idle rules") {}.buttonStyle(ChipButtonStyle(selected: true, height: 44, stretch: true))),
                44
            ),
        ]

        for (name, shortButton, longButton, minHeight) in styles {
            let longDefault = measure(longButton, width: cardWidth, size: .large)
            let shortAX5 = measure(shortButton, width: cardWidth, size: .accessibility5)
            let longAX5 = measure(longButton, width: cardWidth, size: .accessibility5)

            XCTAssertGreaterThanOrEqual(longDefault.height, minHeight, "\(name) default minHeight")
            XCTAssertGreaterThanOrEqual(shortAX5.height, minHeight, "\(name) short AX5 minHeight")
            XCTAssertGreaterThan(
                longAX5.height,
                shortAX5.height,
                "\(name) container must expand vertically for wrapped AX5 lines instead of collapsing to 1 line"
            )
            XCTAssertGreaterThan(longAX5.height, longDefault.height, "\(name) AX5 height must exceed default")
            XCTAssertLessThanOrEqual(longAX5.width, cardWidth + 0.5, "\(name) AX5 width must stay within \(cardWidth)pt")
        }

        // Verify source guard: every shared pill button style sets .lineLimit(nil) and applies
        // outer .fixedSize(horizontal: false, vertical: true) after .contentShape(...).
        let flintUIURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Flint/DesignSystem/FlintUI.swift")
        let source = try String(contentsOf: flintUIURL, encoding: .utf8)
        for styleName in [
            "struct EmberButtonStyle: ButtonStyle",
            "struct BoneButtonStyle: ButtonStyle",
            "struct QuietButtonStyle: ButtonStyle",
            "struct GhostButtonStyle: ButtonStyle",
            "struct ChipButtonStyle: ButtonStyle",
        ] {
            let afterHeader = try XCTUnwrap(source.components(separatedBy: styleName).dropFirst().first, styleName)
            let bodyBlock = afterHeader.components(separatedBy: "\nstruct ").first ?? afterHeader
            XCTAssertTrue(bodyBlock.contains(".lineLimit(nil)"), "\(styleName) must set .lineLimit(nil)")
            let afterContentShape = try XCTUnwrap(
                bodyBlock.components(separatedBy: ".contentShape(").dropFirst().first,
                "\(styleName) must define .contentShape"
            )
            XCTAssertTrue(
                afterContentShape.contains(".fixedSize(horizontal: false, vertical: true)"),
                "\(styleName) must apply outer .fixedSize(horizontal: false, vertical: true) after .contentShape"
            )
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
