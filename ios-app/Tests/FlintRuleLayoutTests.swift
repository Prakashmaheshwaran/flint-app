import SwiftUI
import UIKit
import XCTest
import FlintCore
@testable import Flint

/// Offscreen production components, with synthetic values only. No permission or shared store.
@MainActor
final class FlintRuleLayoutTests: XCTestCase {
    func testSavedGroupChoiceAndIncompatibleSelectionsStayReadable() throws {
        let allowed = RuleGroupLabel(name: "Everyday essentials", counts: .init(apps: 4), problem: nil, selected: true)
        let mixed = RuleGroupLabel(name: "Study and reading", counts: .init(apps: 2, categories: 1, sites: 1),
                                   problem: .allowAppsOnly, selected: false)
        let sample = VStack(alignment: .leading, spacing: 14) {
            RuleGroupIntroduction(context: .allowList)
            FlintCard {
                allowed
                RuleGroupConfirmation(replacing: true, action: {})
            }
            FlintCard { mixed }
        }
        for (width, scheme) in [(375.0, ColorScheme.light), (402.0, .dark)] {
            let normal = try capture(sample, name: "Groups", width: width, scheme: scheme)
            let large = try capture(sample, name: "Groups", width: width, scheme: scheme, size: .accessibility5)
            XCTAssertGreaterThan(large.height, normal.height)
        }
        for width: CGFloat in [240, 305, 335] {
            for size: DynamicTypeSize in [.large, .xxxLarge, .accessibility5] {
                for label in [allowed, mixed] {
                    let frame = measure(label, width: width, size: size)
                    XCTAssertGreaterThanOrEqual(frame.height, 44)
                    XCTAssertLessThanOrEqual(frame.width, width + 0.5)
                }
            }
        }
    }

    func testWeekPlanFitsBothWidthsAndKeepsOverlapsLegibleAtAccessibilitySizes() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-28T08:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let protection = FlintRuleProtection(timeZoneID: calendar.timeZone.identifier)
        let rules = [
            FlintScheduleRule(name: "Morning reading", schedule: .init(daysOfWeek: [2, 4, 6], startHour: 7, endHour: 10),
                              protection: protection),
            FlintScheduleRule(name: "Deep work", schedule: .init(daysOfWeek: [2, 3, 4, 5, 6], startHour: 9, endHour: 12),
                              protection: protection),
            FlintScheduleRule(name: "Wind down", schedule: .init(startHour: 22, endHour: 6),
                              protection: protection),
        ]
        let week = ScheduleWeek(rules: rules, timeline: .init(rules: rules, at: now, calendar: calendar))
        let first = try XCTUnwrap(week.days.first)
        let second = try XCTUnwrap(week.days.dropFirst().first)
        let sample = VStack(alignment: .leading, spacing: 16) {
            ScheduleWeekHeading(week: week)
            ScheduleDayCard(day: first)
            ScheduleDayCard(day: second)
        }
        for (width, scheme) in [(375.0, ColorScheme.light), (402.0, .dark)] {
            try capture(sample, name: "Week", width: width, scheme: scheme)
            try capture(ScheduleDayCard(day: first), name: "WeekDay", width: width, scheme: scheme,
                        size: .accessibility5)
        }
        for width: CGFloat in [270, 302, 335, 366] {
            let normal = measure(ScheduleDayCard(day: first), width: width, size: .large)
            let expanded = measure(ScheduleDayCard(day: first), width: width, size: .accessibility5)
            XCTAssertGreaterThan(normal.height, 180)
            XCTAssertGreaterThan(expanded.height, normal.height)
            XCTAssertLessThanOrEqual(normal.width, width + 0.5)
            XCTAssertLessThanOrEqual(expanded.width, width + 0.5)
        }
    }

    func testWeekdayPickerFitsFullWidthWithoutShrinkingTouchTargets() throws {
        for (width, scheme) in [(375.0, ColorScheme.light), (402.0, .dark)] {
            let view = ScheduleWeekdays(days: .constant(ScheduleDraftDays.weekdays))
            let standard = try capture(view, name: "Days", width: width, scheme: scheme)
            let large = try capture(view, name: "Days", width: width, scheme: scheme, size: .accessibility5)
            XCTAssertGreaterThan(large.height, standard.height)
            XCTAssertGreaterThan(standard.height, 110)
        }
        let empty = ScheduleWeekdays(days: .constant([]))
        for width: CGFloat in [260, 280, 325, 335, 360] {
            for size: DynamicTypeSize in [.large, .xxxLarge, .accessibility5] {
                let bounds = measure(empty, width: width, size: size)
                XCTAssertLessThanOrEqual(bounds.width, width + 0.5)
            }
        }
    }

    func testRuleControlsKeepAUsableLayoutAndSpokenUnits() {
        let minute = RuleCountControl(title: "Use for", value: .constant(1), range: 1...720)
        let day = RuleCountControl(title: "Block for", value: .constant(1_440), range: 1...1_440)
        let open = RuleCountControl(title: "Opens per day", value: .constant(1), range: 1...20, unit: .opens)
        XCTAssertEqual(minute.spoken, "1 minute")
        XCTAssertEqual(day.spoken, "1440 minutes")
        XCTAssertEqual(open.spoken, "1 open")
        for width: CGFloat in [240, 303, 330] {
            for control in [minute, day, open] {
                let standard = measure(control, width: width, size: .large)
                let large = measure(control, width: width, size: .accessibility5)
                XCTAssertGreaterThanOrEqual(standard.height, 44)
                XCTAssertGreaterThan(large.height, standard.height)
                XCTAssertLessThanOrEqual(large.width, width + 0.5)
                XCTAssertLessThanOrEqual(standard.width, width + 0.5)
            }
        }
    }

    func testQuickChoicesAndDailyAllowanceAdaptToLargeText() throws {
        let choices = CooldownChoices(cycle: .constant(.init(usage: 5, block: 25)))
        let preview = DailyBudgetPreview(minutes: 95, timeZoneID: "America/New_York")
        let input = RuleValueButton(title: "Block for", display: "1440 min", spoken: "1440 minutes", action: {})
        let levels = FlintSegmented(options: [(0, "Easy"), (1, "Harder"), (2, "Hardcore")], selection: .constant(2))
        for (width, scheme) in [(375.0, ColorScheme.light), (402.0, .dark)] {
            let standard = try capture(choices, name: "Cycles", width: width, scheme: scheme)
            let expanded = try capture(choices, name: "Cycles", width: width, scheme: scheme, size: .accessibility5)
            XCTAssertGreaterThan(expanded.height, standard.height)
        }
        for width: CGFloat in [240, 275, 315, 335] {
            for size: DynamicTypeSize in [.large, .xLarge, .xxxLarge, .accessibility5] {
                let buttons = measure(choices, width: width, size: size)
                let number = measure(input, width: width, size: size)
                let daily = measure(preview, width: width, size: size)
                let segments = measure(levels, width: width, size: size)
                for frame in [buttons, number, daily, segments] {
                    XCTAssertGreaterThanOrEqual(frame.height, 44)
                    XCTAssertLessThanOrEqual(frame.width, width + 0.5)
                }
                if size >= .xxLarge { XCTAssertGreaterThanOrEqual(segments.height, 3 * 44) }
            }
        }
    }

    func testRecoveryFitsBothPhoneWidthsAndGrowsAtLargeType() throws {
        for (width, scheme) in [(375.0, ColorScheme.light), (402.0, .dark)] {
            let content = VStack(alignment: .leading, spacing: 20) {
                RuleListHeader(title: "Usage cooldowns", addLabel: "New usage cooldown",
                               isAvailable: false, add: {})
                RuleReadFailureCard(list: .cooldowns, retry: {})
            }
            let standard = try capture(content, name: "Recovery", width: width, scheme: scheme)
            let large = try capture(content, name: "Recovery", width: width, scheme: scheme, size: .accessibility5)
            XCTAssertGreaterThan(large.height, standard.height)
            XCTAssertGreaterThan(standard.height, 200)
        }
    }

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    @discardableResult
    func capture<V: View>(_ content: V, name: String, width: CGFloat, scheme: ColorScheme,
                          size: DynamicTypeSize = .large) throws -> CGSize {
        let view = content
            .padding(width <= 380 ? 16 : 20)
            .frame(width: width, alignment: .topLeading)
            .background(FlintBrand.ground)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(image.size.width, width, accuracy: 0.5)
        let bytes = try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data
        XCTAssertGreaterThan(Set(bytes.prefix(1_000_000)).count, 16)
        let attachment = XCTAttachment(image: image, quality: .original)
        attachment.name = "Flint-\(name)-\(Int(width))-\(scheme)-\(size)"
        attachment.lifetime = .keepAlways
        add(attachment)
        return image.size
    }
}

extension FlintRuleLayoutTests {
    func testLimitRecoveryPauseAndPendingActionsScaleToAccessibilitySizes() throws {
        let states: [RuleRecoveryStatus] = [.paused(Date(timeIntervalSince1970: 1_793_206_800)), .applying]
        for (width, scheme) in [(375.0, ColorScheme.light), (402.0, .dark)] {
            for (index, state) in states.enumerated() {
                let banner = RuleRecoveryBanner(recovery: state, retry: {})
                let regular = try capture(banner, name: "Pass\(index)", width: width, scheme: scheme)
                let largest = try capture(banner, name: "Pass\(index)", width: width, scheme: scheme, size: .accessibility5)
                XCTAssertGreaterThan(largest.height, regular.height)
            }
        }
    }
}
