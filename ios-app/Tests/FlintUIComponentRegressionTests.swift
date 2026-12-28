import SwiftUI
import UIKit
import XCTest
@testable import Flint
@testable import FlintCore

@MainActor
final class FlintUIComponentRegressionTests: XCTestCase {
    func testOnlyUnshownTargetsAndCategoriesContributeToOverflow() {
        let overflow = FlintAppIconStackLayout.overflowCount(targetCount:totalCount:limit:)
        XCTAssertEqual(overflow(9, nil, 5), 4)
        XCTAssertEqual(overflow(9, 12, 5), 7)
        XCTAssertEqual(overflow(3, nil, 3), 0)
        XCTAssertEqual(overflow(2, nil, 3), 0)
        XCTAssertEqual(overflow(2, 5, 3), 3)
        XCTAssertEqual(overflow(0, 4, 3), 4)
        XCTAssertEqual(overflow(0, nil, 3), 0)
        XCTAssertEqual(overflow(3, 1, 3), 0)
        XCTAssertEqual(overflow(3, nil, 0), 3)
    }

    func testFullColorRestingTilesUseDotBelow32AndLockAt32() {
        for size: CGFloat in [20, 22, 28, 31, 32, 36, 44, 52] {
            let resting = FlintAppTileMetrics(size: size, resting: true)
            XCTAssertEqual(resting.iconOpacity, 1)
            XCTAssertEqual(resting.showsLock, size >= 32)
            XCTAssertEqual(resting.badgeSize, size >= 32 ? 16 : 7)
            let active = FlintAppTileMetrics(size: size, resting: false)
            XCTAssertEqual(active.iconOpacity, 1)
            XCTAssertFalse(active.showsLock)
            XCTAssertEqual(active.badgeSize, 0)
        }
    }

    private func measure<V: View>(
        _ view: V,
        width: CGFloat,
        type: DynamicTypeSize,
        colorScheme: ColorScheme = .dark,
        locale: Locale = Locale(identifier: "en_US")
    ) -> CGSize {
        let host = UIHostingController(
            rootView: view
                .environment(\.colorScheme, colorScheme)
                .environment(\.locale, locale)
                .dynamicTypeSize(type)
        )
        host.overrideUserInterfaceStyle = colorScheme == .light ? .light : .dark
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    func testRuleRecoveryAndDailyLimitsFitNarrowAndLargeTextLayouts() {
        for width: CGFloat in [280, 303, 330, 362] {
            for list in SavedRuleList.allCases {
                let card = RuleReadFailureCard(list: list, retry: {})
                let compact = measure(card, width: width, type: .large)
                let expanded = measure(card, width: width, type: .accessibility5)
                XCTAssertGreaterThan(compact.height, 100)
                XCTAssertGreaterThan(expanded.height, compact.height, list.rawValue)
                XCTAssertLessThanOrEqual(expanded.width, width + 0.5, list.rawValue)
                XCTAssertLessThanOrEqual(compact.width, width + 0.5, list.rawValue)
                XCTAssertTrue(list.retryLabel.contains(list.rawValue.lowercased()))
            }
            let heading = DailyLimitHeading(name: "Reading, messages and evening social feeds", budget: "999 min/day", enabled: true)
            let narrow = measure(heading, width: width - 62, type: .large)
            let expanded = measure(heading, width: width, type: .accessibility5)
            XCTAssertLessThanOrEqual(narrow.width, width - 62 + 0.5)
            XCTAssertLessThanOrEqual(expanded.width, width + 0.5)
            XCTAssertGreaterThan(expanded.height, narrow.height)
        }
    }

    func testRemainingTimeOnlyShowsZeroAfterTheDeadline() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        for (seconds, expected) in [(0.0, "0m"), (0.1, "1m"), (12, "1m"), (60, "1m"), (61, "2m"), (3_601, "1h 01m")] {
            XCTAssertEqual(FlintDisplayText.shortDuration(until: now.addingTimeInterval(seconds), from: now), expected)
        }
    }

    func testCategoryOnlyBadgeHasIntrinsicRoomAtSmallAndLargeTileSizes() {
        for side: CGFloat in [20, 44] {
            let badge = FlintAppIconStack(targets: [], size: side, totalCount: 123)
            let size = measure(badge, width: 200, type: .large)
            XCTAssertGreaterThanOrEqual(size.width, side)
            XCTAssertGreaterThanOrEqual(size.height, side)
            XCTAssertLessThan(size.width, 100)
        }
    }

    func testToggleKeepsTouchTargetAndStandaloneHasNoLabelSpace() {
        let toggle = Toggle("Allow list for chosen apps", isOn: .constant(false))
        let labeled = toggle.toggleStyle(EmberToggleStyle())
        let standalone = toggle.toggleStyle(EmberToggleStyle(showsLabel: false))
        for type in [DynamicTypeSize.large, .accessibility5] {
            let compact = measure(standalone, width: 240, type: type)
            XCTAssertGreaterThanOrEqual(compact.width, 52)
            XCTAssertLessThanOrEqual(compact.width, 60)
            XCTAssertGreaterThanOrEqual(compact.height, 44)
            let row = measure(labeled, width: 240, type: type)
            XCTAssertGreaterThan(row.width, compact.width)
            XCTAssertLessThanOrEqual(row.width, 240)
            XCTAssertGreaterThanOrEqual(row.height, 44)
        }
        XCTAssertGreaterThan(measure(labeled, width: 240, type: .accessibility5).height,
                             measure(labeled, width: 240, type: .large).height)
    }

    func testToggleExposesNativeSwitchRepresentationWithoutZeroSizeLabelViews() {
        for showsLabel in [true, false] {
            let toggle = Toggle("Quiet hours schedule", isOn: .constant(true))
                .toggleStyle(EmberToggleStyle(showsLabel: showsLabel))
            let host = UIHostingController(rootView: toggle)
            host.view.frame = CGRect(x: 0, y: 0, width: 240, height: 60)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let size = host.sizeThatFits(in: CGSize(width: 240, height: 2_000))
            XCTAssertGreaterThanOrEqual(size.width, 52)
            XCTAssertGreaterThanOrEqual(size.height, 44)
        }
    }

    func testPillsWrapInsteadOfShrinkingAtCompactWidth() {
        let text = "Protection is active for all saved apps and sites"
        checkWrap(FlintStatusPill(text: text), minimum: 26)
        checkWrap(FlintDotPill(text: text), minimum: 34)
    }

    private func checkWrap<V: View>(_ view: V, minimum: CGFloat) {
        for type in [DynamicTypeSize.large, .accessibility5] {
            let wide = measure(view, width: 900, type: type)
            let narrow = measure(view, width: 160, type: type)
            XCTAssertLessThanOrEqual(narrow.width, 160)
            XCTAssertGreaterThanOrEqual(wide.height, minimum)
            XCTAssertGreaterThan(narrow.height, wide.height)
        }
    }

    func testTabSpacerClearsMeasuredBarAndFadeAtBothSizes() {
        for type in [DynamicTypeSize.large, .accessibility5] {
            let ax = type.isAccessibilitySize
            let fallback = FlintTabBarSpacer.height(measured: nil, accessibilitySize: ax)
            XCTAssertEqual(fallback, ax ? 216 : 114)
            XCTAssertEqual(FlintTabBarSpacer.height(measured: 0, accessibilitySize: ax), fallback)
            let bar = FlintTabBar(selection: .constant(.today))
            let height = measure(bar, width: 320, type: type).height
            XCTAssertGreaterThanOrEqual(height, ax ? 138 : 80)
            let clearance = FlintTabBarSpacer.height(measured: height, accessibilitySize: ax)
            XCTAssertGreaterThanOrEqual(clearance, height + 12)
            XCTAssertGreaterThanOrEqual(clearance, fallback)
        }
    }

    func testFlintRowSupportsHidingBottomDividerAndMeetsMinHeight() {
        for showsDivider in [true, false] {
            let row = FlintRow(
                title: "Usage cooldowns",
                subtitle: "Tracking usage for 4 of 5",
                chevron: true,
                minHeight: 54,
                showsDivider: showsDivider
            )
            let regular = measure(row, width: 320, type: .large)
            let ax5 = measure(row, width: 320, type: .accessibility5)
            XCTAssertGreaterThanOrEqual(regular.height, 54)
            XCTAssertGreaterThan(ax5.height, regular.height)
            XCTAssertLessThanOrEqual(ax5.width, 320)
        }
    }

    // MARK: - Everyday UX & Accessibility Repair Batch (G1, G3, G5, G6)

    func testWebRestrictionsDomainValidationDuplicateCapAndRemoveGuardParity() {
        let existing = ["reddit.com", "news.ycombinator.com"]

        // Empty / whitespace stays silent and keeps Add disabled.
        XCTAssertNil(WebDomainListLogic.addIssue(input: "", existingDomains: existing))
        XCTAssertNil(WebDomainListLogic.addIssue(input: "   \n ", existingDomains: existing))
        XCTAssertFalse(WebDomainListLogic.canAdd(input: "", existingDomains: existing))
        XCTAssertFalse(WebDomainListLogic.canAdd(input: "   ", existingDomains: existing))

        // Invalid domain surfaces an inline reason instead of silently disabling Add.
        for bad in ["not-a-domain", "http://", "127.0.0.1", "a..b.com", "justwords"] {
            XCTAssertEqual(
                WebDomainListLogic.addIssue(input: bad, existingDomains: existing),
                .invalidDomain,
                bad
            )
            XCTAssertFalse(WebDomainListLogic.canAdd(input: bad, existingDomains: existing), bad)
        }
        XCTAssertFalse(WebDomainAddIssue.invalidDomain.message.isEmpty)

        // Duplicates are caught after normalization (scheme, www., path, case).
        for dup in ["reddit.com", "https://www.Reddit.com/r/all?sort=top", "  WWW.REDDIT.COM "] {
            XCTAssertEqual(
                WebDomainListLogic.addIssue(input: dup, existingDomains: existing),
                .duplicate("reddit.com"),
                dup
            )
            XCTAssertFalse(WebDomainListLogic.canAdd(input: dup, existingDomains: existing), dup)
        }
        XCTAssertTrue(WebDomainAddIssue.duplicate("reddit.com").message.contains("reddit.com"))

        // Valid unique entry under cap is accepted.
        XCTAssertNil(WebDomainListLogic.addIssue(input: "https://www.example.com/path", existingDomains: existing))
        XCTAssertTrue(WebDomainListLogic.canAdd(input: "https://www.example.com/path", existingDomains: existing))

        // Cap reached surfaces a clear limit message.
        let fullList = (0..<FlintShieldLimits.tokenCap).map { "site\($0).example.com" }
        XCTAssertEqual(
            WebDomainListLogic.addIssue(input: "one-more.example.com", existingDomains: fullList),
            .limitReached(FlintShieldLimits.tokenCap)
        )
        XCTAssertFalse(WebDomainListLogic.canAdd(input: "one-more.example.com", existingDomains: fullList))
        XCTAssertTrue(
            WebDomainAddIssue.limitReached(FlintShieldLimits.tokenCap).message
                .contains("\(FlintShieldLimits.tokenCap)")
        )

        // Non-swipe Remove button mutates the exact same draft list as swipe `.onDelete`
        // and still triggers `FlintWebRestrictionEditor.removesBlock(from:to:)`.
        var nonSwipe = existing
        var swipe = existing
        XCTAssertTrue(WebDomainListLogic.remove(domain: "reddit.com", from: &nonSwipe))
        WebDomainListLogic.remove(atOffsets: IndexSet(integer: 0), from: &swipe)
        XCTAssertEqual(nonSwipe, swipe)
        XCTAssertEqual(nonSwipe, ["news.ycombinator.com"])
        XCTAssertFalse(WebDomainListLogic.remove(domain: "missing.example.com", from: &nonSwipe))

        let before = FlintWebRestrictions(
            enabled: true,
            filter: .limitAdult,
            blockedDomains: existing
        )
        var afterNonSwipe = before
        _ = WebDomainListLogic.remove(domain: "reddit.com", from: &afterNonSwipe.blockedDomains)
        var afterSwipe = before
        WebDomainListLogic.remove(atOffsets: IndexSet(integer: 0), from: &afterSwipe.blockedDomains)
        XCTAssertEqual(afterNonSwipe, afterSwipe)
        XCTAssertTrue(FlintWebRestrictionEditor.removesBlock(from: before, to: afterNonSwipe))
        XCTAssertTrue(FlintWebRestrictionEditor.removesBlock(from: before, to: afterSwipe))
        XCTAssertEqual(WebDomainListLogic.removeAccessibilityHint, "Removes this website from the list.")
    }

    func testWebRestrictionsViewAndDomainSectionHostCleanlyAt375LightDarkAndAX5() {
        let populated = FlintWebRestrictions(
            enabled: true,
            applyDuringSchedules: true,
            filter: .limitAdult,
            blockedDomains: ["reddit.com", "very-long-distracting-subdomain.example.co.uk"],
            allowedDomains: ["developer.apple.com"]
        )
        let shortValidInput = "example.com"
        let longValidURL = "https://www.another-very-long-distracting-subdomain.example.co.uk/some/path"

        for scheme in [ColorScheme.light, .dark] {
            // Regression check for F1: AnyLayout keeps the add row horizontal at standard sizes
            // regardless of URL length (no mid-typing VStack flip or TextField identity loss).
            let shortRow = measure(
                VStack(alignment: .leading, spacing: 0) {
                    DomainListSection(
                        title: "Also block",
                        footer: "Block these sites on top of the adult-content filter.",
                        addPrompt: "Add a site to block",
                        domains: .constant(populated.blockedDomains),
                        initialInput: shortValidInput
                    )
                },
                width: 339,
                type: .large,
                colorScheme: scheme
            )
            let longRow = measure(
                VStack(alignment: .leading, spacing: 0) {
                    DomainListSection(
                        title: "Also block",
                        footer: "Block these sites on top of the adult-content filter.",
                        addPrompt: "Add a site to block",
                        domains: .constant(populated.blockedDomains),
                        initialInput: longValidURL
                    )
                },
                width: 339,
                type: .large,
                colorScheme: scheme
            )
            let ax5Row = measure(
                VStack(alignment: .leading, spacing: 0) {
                    DomainListSection(
                        title: "Also block",
                        footer: "Block these sites on top of the adult-content filter.",
                        addPrompt: "Add a site to block",
                        domains: .constant(populated.blockedDomains),
                        initialInput: shortValidInput
                    )
                },
                width: 339,
                type: .accessibility5,
                colorScheme: scheme
            )
            XCTAssertLessThanOrEqual(longRow.width, 339.5)
            XCTAssertEqual(longRow.height, shortRow.height, accuracy: 0.5)
            XCTAssertLessThanOrEqual(ax5Row.width, 339.5)
            XCTAssertGreaterThan(ax5Row.height, shortRow.height)

            for type in [DynamicTypeSize.large, .accessibility5] {
                let host = UIHostingController(
                    rootView: NavigationStack { WebRestrictionsView(initialRestrictions: populated) }
                        .environment(\.colorScheme, scheme)
                        .dynamicTypeSize(type)
                )
                host.overrideUserInterfaceStyle = scheme == .light ? .light : .dark
                host.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                let fitted = host.sizeThatFits(in: CGSize(width: 375, height: 2_000))
                XCTAssertLessThanOrEqual(fitted.width, 375.5)
                XCTAssertGreaterThan(fitted.height, 0)

                let sectionHost = UIHostingController(
                    rootView: Form {
                        DomainListSection(
                            title: "Also block",
                            footer: "Block these sites on top of the adult-content filter.",
                            addPrompt: "Add a site to block",
                            domains: .constant(populated.blockedDomains),
                            initialInput: "not a domain"
                        )
                    }
                    .environment(\.colorScheme, scheme)
                    .dynamicTypeSize(type)
                )
                sectionHost.overrideUserInterfaceStyle = scheme == .light ? .light : .dark
                sectionHost.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
                sectionHost.view.setNeedsLayout()
                sectionHost.view.layoutIfNeeded()
                let sectionSize = sectionHost.sizeThatFits(in: CGSize(width: 375, height: 2_000))
                XCTAssertLessThanOrEqual(sectionSize.width, 375.5)
                XCTAssertGreaterThan(sectionSize.height, 0)
            }
        }
    }

    func testStartFocusCustomDurationValidationApplyCancelAndHosting() {
        let initial = 45
        let draft = StartFocusDurationEntry.draft(current: initial)
        XCTAssertEqual(StartFocusDurationEntry.range, 5...240)
        XCTAssertEqual(StartFocusDurationEntry.step, 1)

        // Valid boundaries, non-5-minute custom durations, and localized digits.
        for (input, expected) in [("5", 5), ("12", 12), ("37", 37), ("90", 90), ("150", 150), ("240", 240), ("٤٥", 45), (" ９０\n", 90)] {
            XCTAssertEqual(draft.applying(input, current: initial, enabled: true), expected, input)
            XCTAssertNil(
                RuleNumberEntryCopy.invalidAnnouncement(
                    for: draft, unit: .minutes, text: input, current: initial, enabled: true
                ),
                input
            )
        }

        // Out-of-range and malformed inputs are rejected without altering the draft.
        for invalid in ["", " ", "0", "1", "4", "241", "500", "-15", "+30", "12.5", "30 min", "abc"] {
            XCTAssertNil(draft.applying(invalid, current: initial, enabled: true), invalid)
            if !invalid.isEmpty {
                XCTAssertEqual(
                    RuleNumberEntryCopy.invalidAnnouncement(
                        for: draft, unit: .minutes, text: invalid, current: initial, enabled: true
                    ),
                    RuleNumberEntryCopy.invalidMessage(for: draft, unit: .minutes),
                    invalid
                )
            }
        }

        // Stale or disabled drafts cannot overwrite a changed duration; cancel leaves value untouched.
        XCTAssertNil(draft.applying("90", current: 60, enabled: true))
        XCTAssertNil(draft.applying("90", current: initial, enabled: false))
        XCTAssertEqual(draft.original, initial)

        // Host StartFocusSheet and RuleNumberEntry at 375pt Light/Dark Default & AX5.
        let vm = SessionViewModel(observeLifecycle: false, loadGroups: { [] })
        vm.durationMinutes = 37
        for scheme in [ColorScheme.light, .dark] {
            for type in [DynamicTypeSize.large, .accessibility5] {
                let sheetHost = UIHostingController(
                    rootView: StartFocusSheet(vm: vm, onClose: {})
                        .environment(\.colorScheme, scheme)
                        .dynamicTypeSize(type)
                )
                sheetHost.overrideUserInterfaceStyle = scheme == .light ? .light : .dark
                sheetHost.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
                sheetHost.view.setNeedsLayout()
                sheetHost.view.layoutIfNeeded()
                XCTAssertEqual(sheetHost.view.bounds.width, 375)

                let entryHost = UIHostingController(
                    rootView: RuleNumberEntry(
                        draft: StartFocusDurationEntry.draft(current: vm.durationMinutes),
                        title: "Focus duration",
                        unit: .minutes,
                        editable: true,
                        value: .constant(vm.durationMinutes)
                    )
                    .environment(\.colorScheme, scheme)
                    .dynamicTypeSize(type)
                )
                entryHost.overrideUserInterfaceStyle = scheme == .light ? .light : .dark
                entryHost.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
                entryHost.view.setNeedsLayout()
                entryHost.view.layoutIfNeeded()
                let entrySize = entryHost.sizeThatFits(in: CGSize(width: 375, height: 2_000))
                XCTAssertLessThanOrEqual(entrySize.width, 375.5)
                XCTAssertGreaterThan(entrySize.height, 0)
            }
        }
        // Cancel / hosting never mutates the duration draft.
        XCTAssertEqual(vm.durationMinutes, 37)
    }

    func testScheduleWeekAxisLabelsRespect12HourAnd24HourLocalesAndHideBarAtAX5() throws {
        let us = Locale(identifier: "en_US")
        XCTAssertFalse(ScheduleDayBarMetrics.uses24HourClock(for: us))
        XCTAssertEqual(
            ScheduleDayBarMetrics.axisLabels(for: us),
            ScheduleDayAxisLabels(start: "12 AM", midday: "12 PM", end: "12 AM")
        )

        for id in ["en_GB", "fr_FR"] {
            let locale = Locale(identifier: id)
            XCTAssertTrue(ScheduleDayBarMetrics.uses24HourClock(for: locale), id)
            XCTAssertEqual(
                ScheduleDayBarMetrics.axisLabels(for: locale),
                ScheduleDayAxisLabels(start: "00:00", midday: "12:00", end: "24:00"),
                id
            )
        }

        XCTAssertTrue(ScheduleDayBarMetrics.showsBar(for: .large))
        XCTAssertFalse(ScheduleDayBarMetrics.showsBar(for: .accessibility5))

        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-28T08:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let sampleRules = [
            FlintScheduleRule(
                id: "work",
                name: "Deep work",
                schedule: .init(daysOfWeek: [2], startHour: 9, endHour: 17),
                protection: .init(timeZoneID: "UTC")
            ),
            FlintScheduleRule(
                id: "meeting",
                name: "Focus block",
                schedule: .init(daysOfWeek: [2], startHour: 11, endHour: 13),
                protection: .init(timeZoneID: "UTC")
            ),
        ]
        let timeline = ScheduleTimeline(rules: sampleRules, at: now, calendar: calendar)

        let expectations: [(Locale, String, [String], [String])] = [
            (us, "8:00 AM", ["9:00 AM – 5:00 PM", "11:00 AM – 1:00 PM"], ["11:00 AM – 1:00 PM"]),
            (Locale(identifier: "en_GB"), "08:00", ["09:00 – 17:00", "11:00 – 13:00"], ["11:00 – 13:00"]),
            (Locale(identifier: "fr_FR"), "08:00", ["09:00 – 17:00", "11:00 – 13:00"], ["11:00 – 13:00"]),
        ]

        for (locale, expectedStart, expectedEntries, expectedOverlaps) in expectations {
            let week = ScheduleWeek(rules: sampleRules, timeline: timeline, locale: locale)
            let day = try XCTUnwrap(week.days.first)
            XCTAssertEqual(week.startingAt, expectedStart, locale.identifier)
            XCTAssertEqual(day.entries.map(\.time), expectedEntries, locale.identifier)
            XCTAssertEqual(day.overlapTimes, expectedOverlaps, locale.identifier)

            for scheme in [ColorScheme.light, .dark] {
                let heading = measure(ScheduleWeekHeading(week: week), width: 339, type: .large, colorScheme: scheme, locale: locale)
                let compact = measure(ScheduleDayCard(day: day, now: now), width: 339, type: .large, colorScheme: scheme, locale: locale)
                let expanded = measure(ScheduleDayCard(day: day, now: now), width: 339, type: .accessibility5, colorScheme: scheme, locale: locale)
                XCTAssertLessThanOrEqual(heading.width, 339.5, locale.identifier)
                XCTAssertGreaterThan(heading.height, 40, locale.identifier)
                XCTAssertLessThanOrEqual(compact.width, 339.5, locale.identifier)
                XCTAssertLessThanOrEqual(expanded.width, 339.5, locale.identifier)
                XCTAssertGreaterThan(compact.height, 80, locale.identifier)
                XCTAssertGreaterThan(expanded.height, 80, locale.identifier)
            }
        }
    }

    func testEmergencyPassTileWrapsLongLocalizedDatesAt375AX5WithoutShrinking() {
        XCTAssertEqual(EmergencyPassSheetLayout.passTileValueLineLimit(accessibilitySize: false), 1)
        XCTAssertEqual(EmergencyPassSheetLayout.passTileValueLineLimit(accessibilitySize: true), 2)
        XCTAssertEqual(EmergencyPassSheetLayout.passTileValueMinimumScaleFactor(accessibilitySize: false), 0.6, accuracy: 0.001)
        XCTAssertEqual(EmergencyPassSheetLayout.passTileValueMinimumScaleFactor(accessibilitySize: true), 1.0, accuracy: 0.001)

        // Tile width inside EmergencyPassSheet (375pt viewport minus 20pt horizontal padding on each side = 335pt).
        let tileWidth: CGFloat = 335
        let longLocalizedDates = ["Jan 4, 9:30 AM", "28. Dezember, 21:30", "31 décembre, 23:45"]
        for scheme in [ColorScheme.light, .dark] {
            let shortAX5 = measure(
                EmergencyPassTileView(value: "Ready", label: "next pass", ember: false),
                width: tileWidth,
                type: .accessibility5,
                colorScheme: scheme
            )
            for localizedDate in longLocalizedDates {
                let defaultTile = measure(
                    EmergencyPassTileView(value: localizedDate, label: "next pass", ember: false),
                    width: tileWidth,
                    type: .large,
                    colorScheme: scheme
                )
                let ax5Tile = measure(
                    EmergencyPassTileView(value: localizedDate, label: "next pass", ember: false),
                    width: tileWidth,
                    type: .accessibility5,
                    colorScheme: scheme
                )
                XCTAssertLessThanOrEqual(defaultTile.width, tileWidth + 0.5, localizedDate)
                XCTAssertLessThanOrEqual(ax5Tile.width, tileWidth + 0.5, localizedDate)
                XCTAssertGreaterThan(ax5Tile.height, defaultTile.height, localizedDate)
                XCTAssertGreaterThan(
                    ax5Tile.height,
                    shortAX5.height,
                    "AX5 tile should wrap '\(localizedDate)' onto 2 lines instead of shrinking to 1 line"
                )
            }

            // Host full EmergencyPassSheet at 375pt Light/Dark Default & AX5.
            for type in [DynamicTypeSize.large, .accessibility5] {
                let host = UIHostingController(
                    rootView: EmergencyPassSheet(onKeep: {}, onApplied: {})
                        .environment(\.colorScheme, scheme)
                        .dynamicTypeSize(type)
                )
                host.overrideUserInterfaceStyle = scheme == .light ? .light : .dark
                host.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                XCTAssertEqual(host.view.bounds.width, 375)
            }
        }
    }
}
