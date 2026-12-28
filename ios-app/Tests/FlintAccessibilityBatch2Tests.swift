import SwiftUI
import UIKit
import XCTest
@testable import FlintCore
@testable import Flint

/// Regression tests for A11y, Dynamic Type (375pt AX5), and Light-Mode Contrast Batch 2.
/// Exercises pure helpers, contrast ratios, copy invariants, and offscreen layout measurements only.
@MainActor
final class FlintAccessibilityBatch2Tests: XCTestCase {

    // MARK: - Sleep (REM-P1-02, REM-P1-04)

    func testSleepMorningAssistStepperClampsBoundsAndDisablesAtEndpoints() {
        let minMinutes = SleepMorningAssistStepper.minimumMinutes
        let maxMinutes = SleepMorningAssistStepper.maximumMinutes
        XCTAssertEqual(minMinutes, FlintSchedule.minimumWindowMinutes)
        XCTAssertEqual(maxMinutes, 180)
        XCTAssertEqual(SleepMorningAssistStepper.stepMinutes, 15)

        XCTAssertFalse(SleepMorningAssistStepper.canDecrease(from: minMinutes))
        XCTAssertFalse(SleepMorningAssistStepper.canDecrease(from: minMinutes - 1))
        XCTAssertTrue(SleepMorningAssistStepper.canIncrease(from: minMinutes))
        XCTAssertEqual(SleepMorningAssistStepper.decreased(from: minMinutes), minMinutes)
        XCTAssertEqual(SleepMorningAssistStepper.increased(from: minMinutes), minMinutes + 15)

        XCTAssertTrue(SleepMorningAssistStepper.canDecrease(from: maxMinutes))
        XCTAssertFalse(SleepMorningAssistStepper.canIncrease(from: maxMinutes))
        XCTAssertFalse(SleepMorningAssistStepper.canIncrease(from: maxMinutes + 15))
        XCTAssertEqual(SleepMorningAssistStepper.increased(from: maxMinutes), maxMinutes)
        XCTAssertEqual(SleepMorningAssistStepper.decreased(from: maxMinutes), maxMinutes - 15)

        XCTAssertEqual(SleepMorningAssistStepper.accessibilityValue(minutes: 45), "45 minutes")
    }

    func testSleepDialKnobStyleMaintainsLightModeContrastAndBorders() {
        let lightTrait = UITraitCollection(userInterfaceStyle: .light)
        let darkTrait = UITraitCollection(userInterfaceStyle: .dark)

        let lightBedtimeFill = UIColor(SleepDialKnobStyle.bedtimeFill(for: .light)).resolvedColor(with: lightTrait)
        let moonGlyph = UIColor(SleepDialKnobStyle.nightArcColor).resolvedColor(with: lightTrait)
        let lightMoonContrast = contrastRatio(lightBedtimeFill, moonGlyph)
        XCTAssertGreaterThanOrEqual(lightMoonContrast, 6.0, "Light mode moon glyph contrast should exceed 6:1")

        let darkBedtimeFill = UIColor(SleepDialKnobStyle.bedtimeFill(for: .dark)).resolvedColor(with: darkTrait)
        let darkMoonGlyph = UIColor(SleepDialKnobStyle.nightArcColor).resolvedColor(with: darkTrait)
        let darkMoonContrast = contrastRatio(darkBedtimeFill, darkMoonGlyph)
        XCTAssertGreaterThanOrEqual(darkMoonContrast, 6.0, "Dark mode moon glyph contrast should exceed 6:1")

        XCTAssertEqual(SleepDialKnobStyle.strokeWidth(for: .light), 1)
        XCTAssertEqual(SleepDialKnobStyle.strokeWidth(for: .dark), 0)

        let lightBedtimeStroke = UIColor(SleepDialKnobStyle.bedtimeStroke(for: .light)).resolvedColor(with: lightTrait)
        let lightWakeStroke = UIColor(SleepDialKnobStyle.wakeStroke(for: .light)).resolvedColor(with: lightTrait)
        XCTAssertGreaterThan(alpha(of: lightBedtimeStroke), 0.9)
        XCTAssertGreaterThan(alpha(of: lightWakeStroke), 0.4)

        let darkBedtimeStroke = UIColor(SleepDialKnobStyle.bedtimeStroke(for: .dark)).resolvedColor(with: darkTrait)
        let darkWakeStroke = UIColor(SleepDialKnobStyle.wakeStroke(for: .dark)).resolvedColor(with: darkTrait)
        XCTAssertEqual(alpha(of: darkBedtimeStroke), 0, accuracy: 0.001)
        XCTAssertEqual(alpha(of: darkWakeStroke), 0, accuracy: 0.001)
    }

    // MARK: - RuleNumberEntry & RulePairingCard (REM-P1-09, REM-P2-04)

    func testRuleNumberEntryInvalidAnnouncementTriggersOnlyForEditableInvalidNonEmptyInput() {
        let draft = RuleNumberDraft(original: 30, range: 5...480, step: 5)

        XCTAssertNil(RuleNumberEntryCopy.invalidAnnouncement(
            for: draft, unit: .minutes, text: "", current: 30, enabled: true
        ))
        XCTAssertNil(RuleNumberEntryCopy.invalidAnnouncement(
            for: draft, unit: .minutes, text: "45", current: 30, enabled: true
        ))
        XCTAssertEqual(
            RuleNumberEntryCopy.invalidAnnouncement(
                for: draft, unit: .minutes, text: "7", current: 30, enabled: true
            ),
            RuleNumberEntryCopy.invalidMessage(for: draft, unit: .minutes)
        )
        XCTAssertEqual(
            RuleNumberEntryCopy.invalidAnnouncement(
                for: draft, unit: .minutes, text: "999", current: 30, enabled: true
            ),
            RuleNumberEntryCopy.invalidMessage(for: draft, unit: .minutes)
        )
        XCTAssertNil(RuleNumberEntryCopy.invalidAnnouncement(
            for: draft, unit: .minutes, text: "7", current: 30, enabled: false
        ))
        XCTAssertNil(RuleNumberEntryCopy.invalidAnnouncement(
            for: draft, unit: .minutes, text: "7", current: 45, enabled: true
        ))

        let opensDraft = RuleNumberDraft(original: 3, range: 1...20, step: 1)
        XCTAssertEqual(
            RuleNumberEntryCopy.invalidAnnouncement(
                for: opensDraft, unit: .opens, text: "0", current: 3, enabled: true
            ),
            RuleNumberEntryCopy.invalidMessage(for: opensDraft, unit: .opens)
        )
        XCTAssertNil(RuleNumberEntryCopy.invalidAnnouncement(
            for: opensDraft, unit: .opens, text: "5", current: 3, enabled: true
        ))
    }

    // MARK: - OpenLimitEditor (Category-only VO announcement & transition)

    func testOpenLimitEditorSelectionIssueMessageHandlesCategoryOnlyTransition() {
        let emptyMessage = OpenLimitEditor.selectionIssueMessage(
            applications: 0, webDomains: 0, categories: 0
        )
        let categoryOnlyMessage = OpenLimitEditor.selectionIssueMessage(
            applications: 0, webDomains: 0, categories: 2
        )

        XCTAssertEqual(emptyMessage, FlintSelectionIssue.emptySelection.message(for: .openLimit))
        XCTAssertEqual(
            categoryOnlyMessage,
            FlintSelectionIssue.emptySelection.message(for: .openLimit)
                + " Open Limits require specific apps or websites; categories cannot be open-limited."
        )
        XCTAssertNotEqual(
            emptyMessage,
            categoryOnlyMessage,
            "Empty -> category-only must change selectionIssueMessage so VoiceOver announces the transition."
        )

        XCTAssertNil(OpenLimitEditor.selectionIssueMessage(applications: 1, webDomains: 0, categories: 0))
        XCTAssertNil(OpenLimitEditor.selectionIssueMessage(applications: 1, webDomains: 0, categories: 2))
        XCTAssertNil(OpenLimitEditor.selectionIssueMessage(applications: 0, webDomains: 1, categories: 1))

        let overCap = FlintShieldLimits.tokenCap + 1
        XCTAssertEqual(
            OpenLimitEditor.selectionIssueMessage(applications: overCap, webDomains: 0, categories: 1),
            FlintSelectionIssue.tooManyTokens(count: overCap, cap: FlintShieldLimits.tokenCap)
                .message(for: .openLimit)
        )
    }

    func testRulePairingCardRetryAnnouncementAndAX5UnavailableLayout() {
        for destination in RulePairingCard.Destination.allCases {
            let unavailable = RulePairingCard(
                destination: destination,
                matches: nil,
                hasCategories: false,
                canCreate: true,
                create: {},
                retry: {}
            )
            XCTAssertTrue(unavailable.retryCompletionAnnouncement.contains("Still unavailable"))
            XCTAssertTrue(unavailable.retryCompletionAnnouncement.contains(unavailable.headingTitle))

            let matched = RulePairingCard(
                destination: destination,
                matches: ["Social"],
                hasCategories: false,
                canCreate: true,
                create: {},
                retry: {}
            )
            XCTAssertEqual(matched.retryCompletionAnnouncement, "Saved \(destination.pluralLabel) updated.")

            let regular = measure(unavailable, width: 335, size: .large)
            let ax5 = measure(unavailable, width: 335, size: .accessibility5)
            XCTAssertGreaterThan(ax5.height, regular.height)
            XCTAssertLessThanOrEqual(ax5.width, 335.5)
        }
    }

    // MARK: - AppDetailView (REM-P2-05)

    func testAppDetailCheckAgainAnnouncementMatchesReloadedState() {
        XCTAssertEqual(
            AppDetailView.checkAgainAnnouncement(for: nil),
            "Protection state is still unavailable."
        )

        let unavailable = AppDetailPresentation(.init(state: .unavailable, causes: [], coverageUncertain: true))
        XCTAssertEqual(
            AppDetailView.checkAgainAnnouncement(for: unavailable),
            "Protection state is still unavailable."
        )

        let degraded = AppDetailPresentation(.init(state: .degraded, causes: [], coverageUncertain: false))
        XCTAssertEqual(
            AppDetailView.checkAgainAnnouncement(for: degraded),
            "Protection state updated. Some rules still need a check."
        )

        let healthy = AppDetailPresentation(.init(state: .notProtected, causes: [], coverageUncertain: false))
        XCTAssertEqual(
            AppDetailView.checkAgainAnnouncement(for: healthy),
            "Protection state updated."
        )
    }

    // MARK: - FocusFilterView (REM-P2-06)

    func testFocusFilterStrictnessFooterAndDurationControlFitAX5() {
        XCTAssertTrue(FocusFilterView.strictnessFooter(for: .easy).contains("turn the Focus off"))
        for level in [BreakLevel.harder, .hardcore] {
            let footer = FocusFilterView.strictnessFooter(for: level)
            XCTAssertTrue(footer.contains("unless you use an available Emergency Pass."))
            XCTAssertFalse(footer.contains("unless you use Emergency Pass."))
        }

        let durationControl = RuleCountControl(
            title: "Block duration",
            value: .constant(60),
            range: 15...1440,
            unit: .minutes,
            step: 15
        )
        let regular = measure(durationControl, width: 335, size: .large)
        let ax5 = measure(durationControl, width: 335, size: .accessibility5)
        XCTAssertGreaterThanOrEqual(regular.height, 44)
        XCTAssertGreaterThan(ax5.height, regular.height)
        XCTAssertLessThanOrEqual(ax5.width, 335.5)
    }

    // MARK: - HelpView & HelpPassStatus (REM-P1-12, REM-P2-07)

    func testHelpViewStartsLoadingUsesAccessibleAvailableDotAndUpdatedAppLockCopy() {
        XCTAssertEqual(HelpView.initialPassStatus, .loading)
        XCTAssertNotEqual(HelpView.initialPassStatus, .unknown)
        XCTAssertEqual(HelpPassStatus.loadingMessage, "Checking Emergency Pass status…")

        XCTAssertTrue(HelpView.appLockRecoveryCopy.contains("lets you use an available Emergency Pass"))
        XCTAssertFalse(HelpView.appLockRecoveryCopy.contains("on a Hardcore block"))

        let lightTrait = UITraitCollection(userInterfaceStyle: .light)
        let availableDot = UIColor(HelpStatusLine.dotColor(for: .available)).resolvedColor(with: lightTrait)
        let emberText = UIColor(FlintBrand.emberText).resolvedColor(with: lightTrait)
        let lightCard = UIColor(FlintBrand.card).resolvedColor(with: lightTrait)
        XCTAssertEqual(rgbaDistance(availableDot, emberText), 0, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(contrastRatio(availableDot, lightCard), 3.0)

        let loadingDot = UIColor(HelpStatusLine.dotColor(for: .loading)).resolvedColor(with: lightTrait)
        let stone = UIColor(FlintBrand.stone).resolvedColor(with: lightTrait)
        XCTAssertEqual(rgbaDistance(loadingDot, stone), 0, accuracy: 0.01)

        for status in [HelpPassStatus.loading, .available, .unknown] {
            let line = HelpStatusLine(pass: status)
            let regular = measure(line, width: 327, size: .large)
            let ax5 = measure(line, width: 327, size: .accessibility5)
            XCTAssertGreaterThan(ax5.height, regular.height)
            XCTAssertLessThanOrEqual(ax5.width, 327.5)
        }
    }

    func testHelpPassStatusGuardRejectsStaleAndCancelledReads() async {
        let first = UUID()
        let second = UUID()
        XCTAssertTrue(HelpPassStatus.shouldApply(request: first, current: first, isCancelled: false))
        XCTAssertFalse(HelpPassStatus.shouldApply(request: first, current: second, isCancelled: false))
        XCTAssertFalse(HelpPassStatus.shouldApply(request: first, current: first, isCancelled: true))

        var latestRequest = first
        var observedStatus = HelpView.initialPassStatus
        var firstContinuation: CheckedContinuation<HelpPassStatus, Never>?

        let staleTask = Task { @MainActor in
            await HelpPassStatus.refresh(
                request: first,
                currentRequest: { latestRequest },
                fetch: {
                    await withCheckedContinuation { continuation in
                        firstContinuation = continuation
                    }
                },
                apply: { observedStatus = $0 }
            )
        }

        await Task.yield()
        XCTAssertNotNil(firstContinuation)

        // Newer refresh supersedes the first request and finishes first.
        latestRequest = second
        await HelpPassStatus.refresh(
            request: second,
            currentRequest: { latestRequest },
            fetch: { .available },
            apply: { observedStatus = $0 }
        )
        XCTAssertEqual(observedStatus, .available)

        // Slow earlier read resolves afterward and must not clobber newer state.
        firstContinuation?.resume(returning: .unknown)
        await staleTask.value
        XCTAssertEqual(observedStatus, .available)

        // Cancelled task must not overwrite state even when the request token still matches.
        let third = UUID()
        latestRequest = third
        var cancelledContinuation: CheckedContinuation<HelpPassStatus, Never>?
        let cancelledTask = Task { @MainActor in
            await HelpPassStatus.refresh(
                request: third,
                currentRequest: { latestRequest },
                fetch: {
                    await withCheckedContinuation { continuation in
                        cancelledContinuation = continuation
                    }
                },
                apply: { observedStatus = $0 }
            )
        }

        await Task.yield()
        XCTAssertNotNil(cancelledContinuation)
        cancelledTask.cancel()
        cancelledContinuation?.resume(returning: .unknown)
        await cancelledTask.value
        XCTAssertEqual(observedStatus, .available)
    }

    // MARK: - Helpers

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    private func alpha(of color: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return a
    }

    private func rgbaDistance(_ lhs: UIColor, _ rhs: UIColor) -> CGFloat {
        var lr: CGFloat = 0, lg: CGFloat = 0, lb: CGFloat = 0, la: CGFloat = 0
        var rr: CGFloat = 0, rg: CGFloat = 0, rb: CGFloat = 0, ra: CGFloat = 0
        lhs.getRed(&lr, green: &lg, blue: &lb, alpha: &la)
        rhs.getRed(&rr, green: &rg, blue: &rb, alpha: &ra)
        return abs(lr - rr) + abs(lg - rg) + abs(lb - rb) + abs(la - ra)
    }

    private func contrastRatio(_ lhs: UIColor, _ rhs: UIColor) -> Double {
        let l1 = relativeLuminance(lhs)
        let l2 = relativeLuminance(rhs)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func relativeLuminance(_ color: UIColor) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ channel: CGFloat) -> Double {
            let v = Double(channel)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
}
