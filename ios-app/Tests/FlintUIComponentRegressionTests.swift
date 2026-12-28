import SwiftUI
import UIKit
import XCTest
@testable import Flint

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

    private func measure<V: View>(_ view: V, width: CGFloat, type: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(type))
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
}
