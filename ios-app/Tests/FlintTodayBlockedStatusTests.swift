import SwiftUI
import UIKit
import XCTest
@testable import FlintCore
@testable import Flint

/// Dedicated offscreen unit and layout checks for `BlockedStatusPresentation`, `BlockedStatusContent`,
/// and `TodayView` honest quiet-state guards using synthetic inputs only.
/// Offscreen simulator fixtures with no live Screen Time state or store mutations.
@MainActor
final class FlintTodayBlockedStatusTests: XCTestCase {
    private let baseNow = Date(timeIntervalSince1970: 1_800_000_000)

    func testOverlappingSchedulesReportCountOwnEndTimesAndOverlapCallout() {
        let endA = baseNow.addingTimeInterval(3_600)
        let endB = baseNow.addingTimeInterval(7_200)
        let causes: [FlintProtectionStatusSnapshot.Cause] = [
            .init(id: "sched-a", kind: .recurringSchedule, displayName: "Morning reading", tier: .harder, end: endA, enforcing: true),
            .init(id: "sched-b", kind: .recurringSchedule, displayName: "Deep work", tier: .hardcore, end: endB, enforcing: true),
        ]
        let snapshot = makeSnapshot(state: .protected, causes: causes)
        let presentation = BlockedStatusPresentation(.init(
            snapshot: snapshot,
            selectionHints: [
                "sched-a": .chosen(items: 3, includesCategories: false),
                "sched-b": .chosen(items: 5, includesCategories: false),
            ],
            now: baseNow
        ))

        XCTAssertEqual(presentation.state, .overlapping(count: 2))
        XCTAssertTrue(presentation.headline.contains("2 rules"))
        XCTAssertTrue(presentation.showsOverlapCallout)
        XCTAssertFalse(presentation.allowsQuietIdle)
        XCTAssertTrue(presentation.showsEmergencyPass)
        XCTAssertEqual(presentation.rows.count, 2)
        XCTAssertTrue(presentation.honestyNote.lowercased().contains("screen time doesn’t confirm"))
        XCTAssertTrue(presentation.rows.contains { $0.name == "Deep work" && $0.noEarlyStopNote == "No breaks or early stop." })
        XCTAssertTrue(presentation.rows.contains { $0.name == "Morning reading" && $0.noEarlyStopNote == nil })
    }

    func testPotentialDailyLimitOpenLimitAndPresetAreNeverDescribedAsQuiet() {
        let midnight = baseNow.addingTimeInterval(14_400)
        let samples: [FlintProtectionStatusSnapshot.Cause] = [
            .init(id: "limit-1", kind: .timeLimit, displayName: "Social cap", tier: .easy, end: midnight, enforcing: false),
            .init(id: "open-1", kind: .openLimit, displayName: "News opens", tier: .harder, end: midnight, enforcing: false),
            .init(id: InstagramCycle.ruleID, kind: .timeLimit, displayName: "Instagram cycle", tier: .hardcore, end: midnight, enforcing: false),
        ]

        for cause in samples {
            let snapshot = makeSnapshot(state: .notProtected, causes: [cause])
            let presentation = BlockedStatusPresentation(.init(snapshot: snapshot, now: baseNow))
            XCTAssertEqual(presentation.state, .potentialLimit(name: cause.displayName))
            XCTAssertFalse(presentation.allowsQuietIdle, cause.displayName)
            XCTAssertTrue(presentation.showsEmergencyPass, cause.displayName)
            XCTAssertEqual(presentation.secondaryLimitAndPresetRows.count, 1, cause.displayName)
            XCTAssertFalse(
                TodayView.allowsQuietNowCard(
                    authorized: true,
                    liveGate: .enforcing,
                    scheduleReadFailed: false,
                    cooldownReadFailed: false,
                    delayedReadFailed: false,
                    blockedStatus: presentation
                ),
                cause.displayName
            )
        }
    }

    func testAllowListAndCategoryCalloutsAvoidGuessingMembership() {
        let end = baseNow.addingTimeInterval(3_600)
        let causes: [FlintProtectionStatusSnapshot.Cause] = [
            .init(id: "allow-1", kind: .recurringSchedule, displayName: "Essentials only", tier: .harder, end: end, enforcing: true),
            .init(id: "cat-1", kind: .timeLimit, displayName: "Social category", tier: .easy, end: end, enforcing: false),
        ]
        let snapshot = makeSnapshot(state: .protected, causes: causes)
        let presentation = BlockedStatusPresentation(.init(
            snapshot: snapshot,
            selectionHints: [
                "allow-1": .allowList(exceptions: 3),
                "cat-1": .chosen(items: 2, includesCategories: true),
            ],
            now: baseNow
        ))

        XCTAssertTrue(presentation.showsOverlapCallout)
        XCTAssertTrue(presentation.showsAllowListCallout)
        XCTAssertTrue(presentation.showsCategoryCallout)
        XCTAssertTrue(BlockedStatusPresentation.categoryCallout.lowercased().contains("can’t tell which individual apps"))
        XCTAssertTrue(presentation.rows.contains { $0.isAllowList && ($0.scopeSummary?.contains("Allow list") == true) })
        XCTAssertTrue(presentation.rows.contains { $0.includesCategories && ($0.scopeSummary?.contains("category") == true) })
    }

    func testUnavailableAndDegradedStatesNeverClaimQuietAndExposeEmergencyPass() {
        let missingCoverage = BlockedStatusPresentation.from(coverage: nil, now: baseNow)
        XCTAssertEqual(missingCoverage.state, .unavailable)
        XCTAssertFalse(missingCoverage.allowsQuietIdle)
        XCTAssertTrue(missingCoverage.showsCheckAgain)
        XCTAssertTrue(missingCoverage.showsEmergencyPass)
        XCTAssertFalse(TodayView.allowsQuietNowCard(
            authorized: true,
            liveGate: .enforcing,
            scheduleReadFailed: false,
            cooldownReadFailed: false,
            delayedReadFailed: false,
            blockedStatus: missingCoverage
        ))

        let partialUnavailable = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .unavailable, causes: [], degradedReasons: ["record_unreadable"]),
            unavailableSources: [.cooldowns, .timeLimits, .cooldowns],
            now: baseNow
        ))
        XCTAssertEqual(partialUnavailable.state, .unavailable)
        XCTAssertEqual(partialUnavailable.missingDomains, ["Usage cooldowns", "Daily limits"])
        XCTAssertTrue(partialUnavailable.bodyCopy.contains("Usage cooldowns"))
        XCTAssertTrue(partialUnavailable.bodyCopy.contains("Daily limits"))
        XCTAssertFalse(partialUnavailable.allowsQuietIdle)
        XCTAssertTrue(partialUnavailable.showsEmergencyPass)

        let degraded = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .degraded, causes: [], degradedReasons: ["registration_failed"]),
            now: baseNow
        ))
        XCTAssertEqual(degraded.state, .degraded)
        XCTAssertFalse(degraded.allowsQuietIdle)
        XCTAssertTrue(degraded.showsCheckAgain)
        XCTAssertTrue(degraded.showsEmergencyPass)
    }

    func testHardcoreCooldownAndDelayedBlockStateNoBreaksOrEarlyStop() {
        let end = baseNow.addingTimeInterval(1_500)
        let cooldownID = "usageCooldown:cool-1"
        let causes: [FlintProtectionStatusSnapshot.Cause] = [
            .init(id: cooldownID, kind: .timeLimit, displayName: "Reels cooldown", tier: .hardcore, end: end, enforcing: true),
            .init(id: FlintDelayedBlock.commitmentID, kind: .oneShotSchedule, displayName: "Delayed block", tier: .hardcore, end: end, enforcing: true),
        ]
        let presentation = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .protected, causes: causes),
            now: baseNow
        ))

        XCTAssertEqual(presentation.rows.count, 2)
        for row in presentation.rows {
            XCTAssertEqual(row.noEarlyStopNote, "No breaks or early stop.")
        }
        let cooldownRow = presentation.rows.first { $0.causeID == cooldownID }
        XCTAssertEqual(cooldownRow?.tierLabel, "Pro")
        XCTAssertEqual(cooldownRow?.kindLabel, "Usage cooldown")
        XCTAssertTrue(presentation.showsEmergencyPass)
    }

    func testPendingRecoveryDoesNotPromiseProtectionIsPaused() {
        let snapshot = makeSnapshot(state: .suspended, causes: [],
            pass: .init(eligibility: .coolingDown, recoveryUntil: baseNow.addingTimeInterval(400)),
            degradedReasons: ["recovery_applying"])
        let value = BlockedStatusPresentation(.init(snapshot: snapshot, now: baseNow))
        XCTAssertTrue(value.isApplyingRecovery)
        XCTAssertEqual(value.state, .degraded)
        XCTAssertTrue(value.showsEmergencyPass)
        XCTAssertFalse(value.allowsQuietIdle)
    }

    func testRecoveryAndUnauthorizedStatesAreHonestAndNeverQuiet() {
        let until = baseNow.addingTimeInterval(1_800)
        let recovery = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .suspended,
                causes: [],
                pass: .init(eligibility: .coolingDown, nextAvailableAt: nil, recoveryUntil: until)
            ),
            now: baseNow
        ))
        XCTAssertEqual(recovery.state, .recovery(until: until))
        XCTAssertFalse(recovery.allowsQuietIdle)
        XCTAssertTrue(recovery.showsEmergencyPass)
        XCTAssertTrue(recovery.showsCheckAgain)
        XCTAssertFalse(TodayView.allowsQuietNowCard(
            authorized: true,
            liveGate: .suspendedRecovery(until: until),
            scheduleReadFailed: false,
            cooldownReadFailed: false,
            delayedReadFailed: false,
            blockedStatus: recovery
        ))

        let unauthorized = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .degraded, causes: [], degradedReasons: ["not_authorized"]),
            now: baseNow
        ))
        XCTAssertEqual(unauthorized.state, .unauthorized)
        XCTAssertFalse(unauthorized.allowsQuietIdle)
        XCTAssertFalse(unauthorized.showsEmergencyPass)
        XCTAssertTrue(unauthorized.showsCheckAgain)
        XCTAssertFalse(TodayView.allowsQuietNowCard(
            authorized: false,
            liveGate: .pausedUnauthorized,
            scheduleReadFailed: false,
            cooldownReadFailed: false,
            delayedReadFailed: false,
            blockedStatus: unauthorized
        ))
    }

    func testClearStateAllowsQuietOnlyWhenAuthorizedHealthyAndNoRulesExist() {
        let clear = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .notProtected, causes: []),
            now: baseNow
        ))
        XCTAssertEqual(clear.state, .clear)
        XCTAssertTrue(clear.allowsQuietIdle)
        XCTAssertFalse(clear.showsEmergencyPass)
        XCTAssertTrue(TodayView.allowsQuietNowCard(
            authorized: true,
            liveGate: .enforcing,
            scheduleReadFailed: false,
            cooldownReadFailed: false,
            delayedReadFailed: false,
            blockedStatus: clear
        ))
        XCTAssertFalse(TodayView.allowsQuietNowCard(
            authorized: true,
            liveGate: .enforcing,
            scheduleReadFailed: true,
            cooldownReadFailed: false,
            delayedReadFailed: false,
            blockedStatus: clear
        ))
        XCTAssertFalse(TodayView.allowsQuietNowCard(
            authorized: true,
            liveGate: .unavailable,
            scheduleReadFailed: false,
            cooldownReadFailed: false,
            delayedReadFailed: false,
            blockedStatus: clear
        ))
    }

    func testBlockedStatusContentRendersAtSyntheticWidthsAndAccessibility5() throws {
        let end = baseNow.addingTimeInterval(3_600)
        let cooldownID = "usageCooldown:cool-ax"
        let overlapping = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .protected,
                causes: [
                    .init(id: "allow-ax", kind: .recurringSchedule, displayName: "Workday essentials", tier: .harder, end: end, enforcing: true),
                    .init(id: cooldownID, kind: .timeLimit, displayName: "Social cooldown", tier: .hardcore, end: end, enforcing: true),
                    .init(id: "limit-ax", kind: .timeLimit, displayName: "Evening video cap", tier: .easy, end: end, enforcing: false),
                ]
            ),
            selectionHints: [
                "allow-ax": .allowList(exceptions: 4),
                cooldownID: .chosen(items: 2, includesCategories: true),
                "limit-ax": .chosen(items: 3, includesCategories: false),
            ],
            unavailableSources: [.openLimits],
            now: baseNow
        ))

        let view = BlockedStatusContent(
            presentation: overlapping,
            onCheckAgain: {},
            onCheckApp: {},
            onOpenRules: {},
            onEmergencyPass: {}
        )

        for width: CGFloat in [300, 335, 375] {
            let regular = measure(view, width: width, size: .large)
            let ax5 = measure(view, width: width, size: .accessibility5)
            XCTAssertGreaterThan(regular.height, 200)
            XCTAssertGreaterThan(ax5.height, regular.height)
            XCTAssertLessThan(ax5.height, 50_000)
            XCTAssertLessThanOrEqual(regular.width, width + 0.5)
            XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
        }

        for (width, scheme) in [(375.0, ColorScheme.light), (402.0, .dark)] {
            let standard = try capture(view, name: "BlockedStatus", width: width, scheme: scheme)
            let large = try capture(view, name: "BlockedStatus", width: width, scheme: scheme, size: .accessibility5)
            XCTAssertGreaterThan(large.height, standard.height)
        }
    }

    func testSectionHeadingsKeepEyebrowAtNormalAndWrapSentenceCaseSemiboldAtAccessibility5() {
        let headings = ["Rules that may apply", "Needs attention", "What you can do next"]
        let outerInset = BlockedStatusContent.outerHorizontalMargin * 2
        let headingInset = BlockedStatusContent.sectionHeadingInset * 2

        // Normal size keeps the standard eyebrow and fits one line at 375pt.
        let normalContentWidth: CGFloat = 375 - outerInset
        let normalTextWidth: CGFloat = normalContentWidth - headingInset
        for title in headings {
            let intrinsicEyebrow = measureIntrinsic(
                Text(title).flintEyebrow(FlintBrand.mist),
                size: .large
            )
            let multilineEyebrow = measure(
                Text(title)
                    .flintEyebrow(FlintBrand.mist)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true),
                width: normalTextWidth,
                size: .large
            )
            let actualNormal = measure(
                BlockedStatusSectionHeading(title: title),
                width: normalContentWidth,
                size: .large
            )
            XCTAssertLessThan(intrinsicEyebrow.width, normalTextWidth, title)
            XCTAssertLessThanOrEqual(actualNormal.width, normalContentWidth + 0.5, title)
            XCTAssertEqual(actualNormal.height, intrinsicEyebrow.height, accuracy: 1.0, title)
            XCTAssertEqual(actualNormal.height, multilineEyebrow.height, accuracy: 1.0, title)
        }

        // Accessibility 5 uses sentence-case semibold without tracking, subtracting outer margin and
        // heading inset once, and matching unframed multiline text at unconstrained height.
        func unframedAccessibleTitle(_ title: String) -> some View {
            Text(title)
                .font(BlockedStatusContent.accessibleSectionHeadingFont)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }

        for title in headings {
            let intrinsic = measureIntrinsic(
                Text(title).font(BlockedStatusContent.accessibleSectionHeadingFont),
                size: .accessibility5
            )
            for proposedWidth: CGFloat in [300, 335, 375] {
                let contentWidth = proposedWidth - outerInset
                let textWidth = contentWidth - headingInset
                let expectedMultiline = measure(
                    unframedAccessibleTitle(title),
                    width: textWidth,
                    size: .accessibility5
                )
                let actual = measure(
                    BlockedStatusSectionHeading(title: title),
                    width: contentWidth,
                    size: .accessibility5
                )
                XCTAssertLessThanOrEqual(actual.width, contentWidth + 0.5, "\(title) @ \(proposedWidth)")
                XCTAssertEqual(actual.height, expectedMultiline.height, accuracy: 1.0, "\(title) @ \(proposedWidth)")
                if intrinsic.width > textWidth {
                    XCTAssertGreaterThan(actual.height, intrinsic.height * 1.5, "\(title) @ \(proposedWidth)")
                }
            }
        }

        // Guaranteed narrow wrap: force textWidth strictly narrower than intrinsic width.
        let wrappedTitle = "What you can do next"
        let wrappedIntrinsic = measureIntrinsic(
            Text(wrappedTitle).font(BlockedStatusContent.accessibleSectionHeadingFont),
            size: .accessibility5
        )
        let narrowTextWidth = min(300 - outerInset - headingInset, floor(wrappedIntrinsic.width * 0.55))
        let narrowProposedWidth = narrowTextWidth + outerInset + headingInset
        let narrowContentWidth = narrowProposedWidth - outerInset
        XCTAssertGreaterThan(wrappedIntrinsic.width, narrowTextWidth)
        let narrowExpected = measure(
            unframedAccessibleTitle(wrappedTitle),
            width: narrowTextWidth,
            size: .accessibility5
        )
        let narrowActual = measure(
            BlockedStatusSectionHeading(title: wrappedTitle),
            width: narrowContentWidth,
            size: .accessibility5
        )
        XCTAssertGreaterThan(narrowExpected.height, wrappedIntrinsic.height * 1.5)
        XCTAssertGreaterThan(narrowActual.height, wrappedIntrinsic.height * 1.5)
        XCTAssertEqual(narrowActual.height, narrowExpected.height, accuracy: 1.0)
        XCTAssertLessThanOrEqual(narrowActual.width, narrowContentWidth + 0.5)

        // Exact-fit sentence-case/no-tracking guard: if uppercase, +2 tracking, or double inset
        // crept in at AX5, this width (+4pt over sentence-case intrinsic width) would force a wrap.
        let exactFitTextWidth = ceil(wrappedIntrinsic.width) + 4
        let exactFitContentWidth = exactFitTextWidth + headingInset
        let exactFitActual = measure(
            BlockedStatusSectionHeading(title: wrappedTitle),
            width: exactFitContentWidth,
            size: .accessibility5
        )
        XCTAssertEqual(exactFitActual.height, wrappedIntrinsic.height, accuracy: 1.0)

        // One-line control: short heading fits comfortably on one line at AX5 without extra height.
        let controlTitle = "Next"
        let controlIntrinsic = measureIntrinsic(
            Text(controlTitle).font(BlockedStatusContent.accessibleSectionHeadingFont),
            size: .accessibility5
        )
        let controlProposedWidth = max(375, ceil(controlIntrinsic.width) + outerInset + headingInset + 40)
        let controlContentWidth = controlProposedWidth - outerInset
        let controlTextWidth = controlContentWidth - headingInset
        XCTAssertLessThan(controlIntrinsic.width, controlTextWidth)
        let controlExpected = measure(
            unframedAccessibleTitle(controlTitle),
            width: controlTextWidth,
            size: .accessibility5
        )
        let controlActual = measure(
            BlockedStatusSectionHeading(title: controlTitle),
            width: controlContentWidth,
            size: .accessibility5
        )
        XCTAssertEqual(controlExpected.height, controlIntrinsic.height, accuracy: 1.0)
        XCTAssertEqual(controlActual.height, controlIntrinsic.height, accuracy: 1.0)
        XCTAssertEqual(controlActual.height, controlExpected.height, accuracy: 1.0)
    }

    func testSummaryHeadingKeepsLabelAtNormalAndStacksDecorativeSymbolAtAccessibility5() {
        let outerInset = BlockedStatusContent.outerHorizontalMargin * 2
        let cardInset = BlockedStatusContent.summaryCardHorizontalPadding * 2

        // Normal size keeps the standard side-by-side Label.
        let normalHeadline = "No Flint rules are active"
        let normalSymbol = "checkmark.circle"
        let normalTextWidth: CGFloat = 375 - outerInset - cardInset
        let normalIntrinsicTitle = measureIntrinsic(
            Text(normalHeadline).font(BlockedStatusContent.summaryHeadlineFont),
            size: .large
        )
        let normalSymbolSize = measureIntrinsic(
            Image(systemName: normalSymbol).font(BlockedStatusContent.summaryHeadlineFont),
            size: .large
        )
        let standardLabel = measure(
            Label(normalHeadline, systemImage: normalSymbol)
                .font(BlockedStatusContent.summaryHeadlineFont)
                .fixedSize(horizontal: false, vertical: true),
            width: normalTextWidth,
            size: .large
        )
        let actualNormal = measure(
            BlockedStatusSummaryHeading(headline: normalHeadline, symbol: normalSymbol, isIssue: false),
            width: normalTextWidth,
            size: .large
        )
        XCTAssertEqual(actualNormal.height, standardLabel.height, accuracy: 1.0)
        XCTAssertLessThan(
            actualNormal.height,
            normalSymbolSize.height + BlockedStatusSummaryHeading.accessibilitySymbolSpacing + normalIntrinsicTitle.height - 2.0
        )

        // Accessibility 5 places the hidden decorative symbol above full-width wrapping text.
        let wrappedHeadline = "Some rules can’t be read"
        let issueSymbol = "exclamationmark.triangle"
        let axSymbolSize = measureIntrinsic(
            Image(systemName: issueSymbol).font(BlockedStatusContent.summaryHeadlineFont),
            size: .accessibility5
        )
        let axIntrinsicTitle = measureIntrinsic(
            Text(wrappedHeadline).font(BlockedStatusContent.summaryHeadlineFont),
            size: .accessibility5
        )
        let narrowSummaryWidth = min(300 - outerInset - cardInset, floor(axIntrinsicTitle.width * 0.55))
        XCTAssertGreaterThan(axIntrinsicTitle.width, narrowSummaryWidth)
        let axMultilineTitle = measure(
            Text(wrappedHeadline)
                .font(BlockedStatusContent.summaryHeadlineFont)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true),
            width: narrowSummaryWidth,
            size: .accessibility5
        )
        let actualAXWrapped = measure(
            BlockedStatusSummaryHeading(headline: wrappedHeadline, symbol: issueSymbol, isIssue: true),
            width: narrowSummaryWidth,
            size: .accessibility5
        )
        XCTAssertGreaterThan(axMultilineTitle.height, axIntrinsicTitle.height * 1.5)
        XCTAssertLessThanOrEqual(actualAXWrapped.width, narrowSummaryWidth + 0.5)
        XCTAssertEqual(
            actualAXWrapped.height,
            axSymbolSize.height + BlockedStatusSummaryHeading.accessibilitySymbolSpacing + axMultilineTitle.height,
            accuracy: 2.0
        )

        // One-line control at AX5 still stacks the symbol above the single-line title.
        let controlHeadline = "Active"
        let lockSymbol = "lock.fill"
        let controlIntrinsicTitle = measureIntrinsic(
            Text(controlHeadline).font(BlockedStatusContent.summaryHeadlineFont),
            size: .accessibility5
        )
        let lockSymbolSize = measureIntrinsic(
            Image(systemName: lockSymbol).font(BlockedStatusContent.summaryHeadlineFont),
            size: .accessibility5
        )
        let controlSummaryWidth = max(375 - outerInset - cardInset, ceil(controlIntrinsicTitle.width) + 40)
        let controlMultiline = measure(
            Text(controlHeadline)
                .font(BlockedStatusContent.summaryHeadlineFont)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true),
            width: controlSummaryWidth,
            size: .accessibility5
        )
        let actualAXControl = measure(
            BlockedStatusSummaryHeading(headline: controlHeadline, symbol: lockSymbol, isIssue: false),
            width: controlSummaryWidth,
            size: .accessibility5
        )
        XCTAssertEqual(controlMultiline.height, controlIntrinsicTitle.height, accuracy: 1.0)
        XCTAssertEqual(
            actualAXControl.height,
            lockSymbolSize.height + BlockedStatusSummaryHeading.accessibilitySymbolSpacing + controlIntrinsicTitle.height,
            accuracy: 2.0
        )
    }

    func testPartialRuleReadFailureStaysDistinctFromUnknownProtectionWithCaveatsIntact() {
        let unknown = BlockedStatusPresentation.from(coverage: nil, now: baseNow)
        XCTAssertEqual(unknown.state, .unavailable)
        XCTAssertEqual(unknown.headline, "Can’t check blocks")
        XCTAssertTrue(unknown.missingDomains.isEmpty)
        XCTAssertTrue(unknown.rows.isEmpty)
        XCTAssertEqual(unknown.honestyNote, BlockedStatusPresentation.honestySentence)
        XCTAssertFalse(unknown.allowsQuietIdle)
        XCTAssertTrue(unknown.showsEmergencyPass)

        let end = baseNow.addingTimeInterval(3_600)
        let partial = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .protected,
                causes: [
                    .init(id: "sched-1", kind: .recurringSchedule, displayName: "Workday", tier: .harder, end: end, enforcing: true),
                    .init(id: "usageCooldown:c1", kind: .timeLimit, displayName: "Feeds", tier: .hardcore, end: end, enforcing: true),
                ]
            ),
            unavailableSources: [.openLimits],
            now: baseNow
        ))
        XCTAssertEqual(partial.state, .unavailable)
        XCTAssertEqual(partial.headline, "Some rules can’t be read")
        XCTAssertNotEqual(partial.headline, unknown.headline)
        XCTAssertEqual(partial.entrySubtitle, partial.headline)
        XCTAssertEqual(unknown.entrySubtitle, unknown.headline)
        let cardTextWidth = 300 - 2 * (BlockedStatusContent.outerHorizontalMargin
            + BlockedStatusContent.summaryCardHorizontalPadding)
        for title in [partial.headline, unknown.headline] {
            for word in title.split(separator: " ") {
                let width = measureIntrinsic(Text(String(word)).font(BlockedStatusContent.summaryHeadlineFont),
                                             size: .accessibility5).width
                XCTAssertLessThanOrEqual(width, cardTextWidth, title)
            }
        }
        XCTAssertEqual(partial.missingDomains, ["Open limits"])
        XCTAssertEqual(partial.rows.count, 2)
        XCTAssertTrue(partial.bodyCopy.contains("Open limits"))
        XCTAssertTrue(partial.showsOverlapCallout)
        XCTAssertEqual(partial.honestyNote, BlockedStatusPresentation.honestySentence)
        XCTAssertFalse(partial.allowsQuietIdle)
        XCTAssertTrue(partial.showsEmergencyPass)
        XCTAssertTrue(partial.showsCheckAgain)

        let recoveryUntil = baseNow.addingTimeInterval(1_200)
        let activeRecovery = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .suspended,
                causes: [],
                pass: .init(eligibility: .coolingDown, recoveryUntil: recoveryUntil)
            ),
            now: baseNow
        ))
        XCTAssertEqual(activeRecovery.state, .recovery(until: recoveryUntil))
        XCTAssertTrue(activeRecovery.bodyCopy.contains("Apple Screen Time"))
        XCTAssertEqual(activeRecovery.honestyNote, BlockedStatusPresentation.honestySentence)

        let pendingRecovery = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .suspended,
                causes: [],
                pass: .init(eligibility: .coolingDown, recoveryUntil: recoveryUntil),
                degradedReasons: ["recovery_applying"]
            ),
            now: baseNow
        ))
        XCTAssertTrue(pendingRecovery.isApplyingRecovery)
        XCTAssertEqual(pendingRecovery.state, .degraded)
        XCTAssertEqual(pendingRecovery.headline, "Recovery needs to finish")
        XCTAssertEqual(pendingRecovery.honestyNote, BlockedStatusPresentation.honestySentence)
    }

    func testTodayOverlapShowsDifferentDeadlinesAndARecoveryRoute() throws {
        let first = baseNow.addingTimeInterval(900)
        let second = baseNow.addingTimeInterval(3600)
        let snapshot = makeSnapshot(state: .protected, causes: [
            .init(id: "usageCooldown:sample", kind: .timeLimit, displayName: "Social cooldown",
                  tier: .hardcore, end: first, enforcing: true),
            .init(id: "work", kind: .recurringSchedule, displayName: "Morning focus",
                  tier: .easy, end: second, enforcing: true),
        ])
        let status = BlockedStatusPresentation(.init(snapshot: snapshot, selectionHints: [
            "usageCooldown:sample": .chosen(items: 2, includesCategories: false),
            "work": .chosen(items: 4, includesCategories: false),
        ], unavailableSources: [], now: baseNow))
        XCTAssertTrue(status.showsEmergencyPass)
        XCTAssertEqual(Set(status.rows.map(\.timingDetail)).count, 2)
        let content = BlockedStatusContent(presentation: status, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {})
        try capture(content, name: "BlockedStatus-Overlap", width: 402, scheme: .dark)
    }

    func testAX5FirstScreenOrderPrioritizesEmergencyPassAndKeepsHonestyCaveatAlwaysAvailable() {
        let end = baseNow.addingTimeInterval(3_600)
        let cooldownID = "usageCooldown:cool-order"

        let partial = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .protected,
                causes: [
                    .init(id: "allow-order", kind: .recurringSchedule, displayName: "Workday essentials", tier: .harder, end: end, enforcing: true),
                    .init(id: cooldownID, kind: .timeLimit, displayName: "Social cooldown", tier: .hardcore, end: end, enforcing: true),
                ]
            ),
            selectionHints: [
                "allow-order": .allowList(exceptions: 4),
                cooldownID: .chosen(items: 2, includesCategories: true),
            ],
            unavailableSources: [.openLimits],
            now: baseNow
        ))
        let partialContent = BlockedStatusContent(presentation: partial, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {})
        XCTAssertEqual(partialContent.orderedSections, [.summary, .emergencyPass, .attention, .activeRules, .notes, .actions])
        XCTAssertEqual(BlockedStatusRecoveryCard.elementOrder, [.button, .helperText])
        XCTAssertEqual(partialContent.noteTexts.last, BlockedStatusPresentation.honestySentence)
        XCTAssertTrue(partialContent.noteTexts.contains(BlockedStatusPresentation.overlapCallout))
        XCTAssertTrue(partialContent.noteTexts.contains(BlockedStatusPresentation.allowListCallout))
        XCTAssertTrue(partialContent.noteTexts.contains(BlockedStatusPresentation.categoryCallout))

        // Regression wording checks for concise uncertainty, recovery helper, and caveats.
        XCTAssertEqual(partial.headline, "Some rules can’t be read")
        XCTAssertTrue(partial.bodyCopy.contains("Open limits"))
        XCTAssertTrue(partial.bodyCopy.contains("Blocks may still apply"))
        XCTAssertEqual(BlockedStatusPresentation.emergencyPassSubtitle, "One 60-minute pass every 7 days.")
        XCTAssertTrue(BlockedStatusPresentation.honestySentence.contains("Flint checks your saved rules and timers on this iPhone"))
        XCTAssertTrue(BlockedStatusPresentation.honestySentence.contains("Apple Screen Time doesn’t confirm"))

        // Healthy overlap keeps summary -> emergencyPass -> activeRules -> notes -> actions.
        let overlap = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .protected, causes: [
                .init(id: "sched-1", kind: .recurringSchedule, displayName: "Morning focus", tier: .easy, end: end, enforcing: true),
                .init(id: cooldownID, kind: .timeLimit, displayName: "Social cooldown", tier: .hardcore, end: end, enforcing: true),
            ]),
            now: baseNow
        ))
        let overlapContent = BlockedStatusContent(presentation: overlap, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {})
        XCTAssertEqual(overlapContent.orderedSections, [.summary, .emergencyPass, .activeRules, .notes, .actions])
        XCTAssertEqual(overlapContent.noteTexts.last, BlockedStatusPresentation.honestySentence)

        // States without active rows still keep the Screen Time caveat in notesSection and relevant recovery caveats in summary.
        let activeRecovery = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .suspended,
                causes: [],
                pass: .init(eligibility: .coolingDown, recoveryUntil: end)
            ),
            now: baseNow
        ))
        let recoveryContent = BlockedStatusContent(presentation: activeRecovery, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {})
        XCTAssertEqual(recoveryContent.orderedSections, [.summary, .emergencyPass, .refresh, .notes, .actions])
        XCTAssertEqual(recoveryContent.noteTexts, [BlockedStatusPresentation.honestySentence])
        XCTAssertTrue(activeRecovery.bodyCopy.contains("Apple Screen Time"))
        XCTAssertTrue(activeRecovery.bodyCopy.contains("Check again"))

        let pendingRecovery = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .suspended,
                causes: [],
                pass: .init(eligibility: .coolingDown, recoveryUntil: end),
                degradedReasons: ["recovery_applying"]
            ),
            now: baseNow
        ))
        let pendingContent = BlockedStatusContent(presentation: pendingRecovery, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {})
        XCTAssertEqual(pendingContent.orderedSections, [.summary, .emergencyPass, .attention, .notes, .actions])
        XCTAssertEqual(pendingContent.noteTexts, [BlockedStatusPresentation.honestySentence])
        XCTAssertEqual(pendingRecovery.headline, "Recovery needs to finish")
        XCTAssertTrue(pendingRecovery.bodyCopy.contains("hasn’t confirmed all changes yet"))

        let clear = BlockedStatusPresentation(.init(snapshot: makeSnapshot(state: .notProtected, causes: []), now: baseNow))
        let clearContent = BlockedStatusContent(presentation: clear, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {})
        XCTAssertEqual(clearContent.orderedSections, [.summary, .refresh, .notes, .actions])
        XCTAssertEqual(clearContent.noteTexts, [BlockedStatusPresentation.honestySentence])

        let unauthorized = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .degraded, causes: [], degradedReasons: ["not_authorized"]),
            now: baseNow
        ))
        let unauthorizedContent = BlockedStatusContent(presentation: unauthorized, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {})
        XCTAssertEqual(unauthorizedContent.orderedSections, [.summary, .attention, .notes, .actions])
        XCTAssertEqual(unauthorizedContent.noteTexts, [BlockedStatusPresentation.honestySentence])
    }

    func testAX5SummaryHeightAndEmergencyPassButtonReachFirstScreenful() {
        let end = baseNow.addingTimeInterval(3_600)
        let cooldownID = "usageCooldown:cool-ax5"
        let partial = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .protected,
                causes: [
                    .init(id: "allow-ax5", kind: .recurringSchedule, displayName: "Workday essentials", tier: .harder, end: end, enforcing: true),
                    .init(id: cooldownID, kind: .timeLimit, displayName: "Social cooldown", tier: .hardcore, end: end, enforcing: true),
                    .init(id: "limit-ax5", kind: .timeLimit, displayName: "Evening video cap", tier: .easy, end: end, enforcing: false),
                ]
            ),
            selectionHints: [
                "allow-ax5": .allowList(exceptions: 4),
                cooldownID: .chosen(items: 2, includesCategories: true),
                "limit-ax5": .chosen(items: 3, includesCategories: false),
            ],
            unavailableSources: [.openLimits],
            now: baseNow
        ))
        let content = BlockedStatusContent(presentation: partial, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {})

        let allUnavailable = BlockedStatusPresentation(.init(
            snapshot: nil,
            unavailableSources: [.session, .schedules, .timeLimits, .openLimits, .cooldowns, .delayedBlock, .protection],
            now: baseNow
        ))
        XCTAssertEqual(allUnavailable.missingDomains.count, 7)
        XCTAssertTrue(allUnavailable.bodyCopy.contains("Blocks may still apply"))
        let missing = BlockedStatusContent(presentation: allUnavailable, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {})
        XCTAssertEqual(missing.orderedSections, [.summary, .emergencyPass, .attention, .notes, .actions])
        let targets: [(width: CGFloat, maxSummaryHeight: CGFloat, maxButtonTopY: CGFloat)] = [
            (375, 500, 550),
            (402, 500, 550),
        ]

        for target in targets {
            let contentWidth = target.width - 2 * BlockedStatusContent.outerHorizontalMargin
            let summarySize = measure(content.summaryCard, width: contentWidth, size: .accessibility5)
            let recoverySize = measure(content.emergencyPassCard, width: contentWidth, size: .accessibility5)
            let notesSize = measure(content.notesSection, width: contentWidth, size: .accessibility5)
            let honestyOnlySize = measure(
                BlockedStatusNotesSection(notes: [partial.honestyNote]),
                width: contentWidth,
                size: .accessibility5
            )

            let emergencyPassButtonTopY = BlockedStatusContent.topPadding
                + summarySize.height
                + BlockedStatusContent.sectionSpacing
                + BlockedStatusContent.recoveryCardVerticalPadding

            XCTAssertLessThanOrEqual(summarySize.width, contentWidth + 0.5, "width \(target.width)")
            XCTAssertLessThan(summarySize.height, target.maxSummaryHeight, "summary too tall at \(target.width)pt AX5")
            XCTAssertGreaterThan(honestyOnlySize.height, 250, "honesty caveat should be measured cleanly at AX5")
            XCTAssertLessThan(emergencyPassButtonTopY, target.maxButtonTopY, "Emergency Pass button pushed below first screenful at \(target.width)pt AX5")
            let button = BlockedStatusActionButton(title: "Emergency Pass",
                accessibilityIdentifier: "today.blockedStatus.emergencyPass", action: {})
            let buttonHeight = measure(button, width: contentWidth - 2 * BlockedStatusContent.summaryCardHorizontalPadding,
                                       size: .accessibility5).height
            let missingSize = measure(missing.summaryCard, width: contentWidth, size: .accessibility5)
            let buttonBottom = emergencyPassButtonTopY + buttonHeight
            XCTAssertLessThanOrEqual(buttonBottom, 600, "Keep the full recovery button in reach")
            XCTAssertLessThanOrEqual(buttonBottom - summarySize.height + missingSize.height, 600, "Even when every read fails")
            XCTAssertGreaterThan(recoverySize.height, 100, "width \(target.width)")
            XCTAssertGreaterThan(notesSize.height, honestyOnlySize.height, "notes should include callouts and honesty note at \(target.width)pt AX5")
            XCTAssertLessThanOrEqual(notesSize.width, contentWidth + 0.5, "width \(target.width)")
        }

        // Ordinary break caveat remains in the top summary card when active.
        let withBreak = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .protected, causes: [
                .init(id: "sched-break", kind: .recurringSchedule, displayName: "Workday", tier: .easy, end: end, enforcing: true),
            ]),
            ordinaryBreakEnd: baseNow.addingTimeInterval(600),
            now: baseNow
        ))
        let withoutBreak = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .protected, causes: [
                .init(id: "sched-break", kind: .recurringSchedule, displayName: "Workday", tier: .easy, end: end, enforcing: true),
            ]),
            ordinaryBreakEnd: nil,
            now: baseNow
        ))
        let width375 = 375 - 2 * BlockedStatusContent.outerHorizontalMargin
        let summaryWithBreak = measure(
            BlockedStatusContent(presentation: withBreak, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {}).summaryCard,
            width: width375,
            size: .accessibility5
        )
        let summaryWithoutBreak = measure(
            BlockedStatusContent(presentation: withoutBreak, onCheckAgain: {}, onCheckApp: {}, onOpenRules: {}, onEmergencyPass: {}).summaryCard,
            width: width375,
            size: .accessibility5
        )
        XCTAssertGreaterThan(summaryWithBreak.height, summaryWithoutBreak.height + 40)
    }

    func testActionButtonsExpandToFullCardWidthAtAX5AndStayCompactAtLarge() {
        for width: CGFloat in [375, 402] {
            let cardInnerWidth = width - 2 * (BlockedStatusContent.outerHorizontalMargin
                + BlockedStatusContent.summaryCardHorizontalPadding)
            for (title, id) in [
                ("Emergency Pass", "today.blockedStatus.emergencyPass"),
                ("Check again", "today.blockedStatus.checkAgain"),
            ] {
                let button = BlockedStatusActionButton(title: title, accessibilityIdentifier: id, action: {})
                let largeSize = measure(button, width: cardInnerWidth, size: .large)
                let ax5Size = measure(button, width: cardInnerWidth, size: .accessibility5)

                XCTAssertGreaterThanOrEqual(largeSize.height, 44, "\(title) @ large \(width)")
                XCTAssertLessThan(largeSize.width, cardInnerWidth - 20, "\(title) should stay compact at large \(width)")

                XCTAssertGreaterThanOrEqual(ax5Size.height, 44, "\(title) @ AX5 \(width)")
                XCTAssertGreaterThanOrEqual(ax5Size.width, cardInnerWidth - 2.0, "\(title) should expand to full card width at AX5 \(width)")
                XCTAssertLessThanOrEqual(ax5Size.width, cardInnerWidth + 0.5, "\(title) should not overflow card width at AX5 \(width)")
            }
        }
    }

    func testMixedDegradedPresetAndHealthySiblingPreservesEnforcingTimingAndOverlapCallout() throws {
        let workEnd = baseNow.addingTimeInterval(3_600)
        let presetEnd = baseNow.addingTimeInterval(7_200)
        let causes: [FlintProtectionStatusSnapshot.Cause] = [
            .init(id: "schedule", kind: .recurringSchedule, displayName: "Work", tier: .harder, end: workEnd, enforcing: true),
            .init(id: InstagramCycle.ruleID, kind: .timeLimit, displayName: "Instagram preset", tier: .hardcore, end: presetEnd, enforcing: false),
        ]

        let variants: [(label: String, reasons: [String], presetHint: FlintProtectionStatus.CoverageInputs.SelectionHint, expectedScope: String?)] = [
            ("malformed_state_unavailable", ["state_unavailable"], .unknown, nil),
            ("wake_unavailable", ["registration_failed"], .chosen(items: 1, includesCategories: false), "1 item"),
        ]

        for variant in variants {
            let presentation = BlockedStatusPresentation(.init(
                snapshot: makeSnapshot(state: .degraded, causes: causes, degradedReasons: variant.reasons),
                selectionHints: [
                    "schedule": .chosen(items: 1, includesCategories: false),
                    InstagramCycle.ruleID: variant.presetHint,
                ],
                unavailableSources: [],
                ordinaryBreakEnd: baseNow.addingTimeInterval(300),
                now: baseNow
            ))

            XCTAssertEqual(presentation.state, .degraded, variant.label)
            XCTAssertEqual(presentation.headline, "Some rules need a check", variant.label)
            XCTAssertNil(presentation.ordinaryBreakEnd, variant.label)
            XCTAssertTrue(presentation.showsOverlapCallout, variant.label)
            XCTAssertTrue(presentation.showsCheckAgain, variant.label)
            XCTAssertTrue(presentation.showsEmergencyPass, variant.label)
            XCTAssertFalse(presentation.allowsQuietIdle, variant.label)

            let workRow = try XCTUnwrap(presentation.rows.first { $0.causeID == "schedule" }, variant.label)
            XCTAssertEqual(workRow.timingDetail, "Until \(AppDetailPresentation.endText(workEnd, now: baseNow))", variant.label)

            let presetRow = try XCTUnwrap(presentation.rows.first { $0.causeID == InstagramCycle.ruleID }, variant.label)
            XCTAssertEqual(presetRow.kindLabel, "Instagram preset", variant.label)
            XCTAssertEqual(presetRow.tierLabel, "Hardcore", variant.label)
            XCTAssertEqual(presetRow.timingDetail, "Flint can’t confirm this rule right now", variant.label)
            XCTAssertEqual(presetRow.scopeSummary, variant.expectedScope, variant.label)
            XCTAssertEqual(presetRow.noEarlyStopNote, "No breaks or early stop.", variant.label)

            let content = BlockedStatusContent(
                presentation: presentation,
                onCheckAgain: {},
                onCheckApp: {},
                onOpenRules: {},
                onEmergencyPass: {}
            )
            XCTAssertTrue(content.noteTexts.contains(BlockedStatusPresentation.overlapCallout), variant.label)
            XCTAssertEqual(content.noteTexts.last, BlockedStatusPresentation.honestySentence, variant.label)
        }
    }

    func testMalformedPresetAloneRecoveryPriorityAndStaleSnapshotGuard() throws {
        let presetEnd = baseNow.addingTimeInterval(7_200)
        let workEnd = baseNow.addingTimeInterval(3_600)
        let recoveryUntil = baseNow.addingTimeInterval(1_800)
        let presetCause = FlintProtectionStatusSnapshot.Cause(
            id: InstagramCycle.ruleID,
            kind: .timeLimit,
            displayName: "Instagram preset",
            tier: .hardcore,
            end: presetEnd,
            enforcing: false
        )
        let workCause = FlintProtectionStatusSnapshot.Cause(
            id: "schedule",
            kind: .recurringSchedule,
            displayName: "Work",
            tier: .harder,
            end: workEnd,
            enforcing: true
        )

        // 1. Malformed preset alone stays `.degraded` (not `.unavailable`) when no source domain failed.
        let malformedAlone = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .degraded, causes: [presetCause], degradedReasons: ["state_unavailable"]),
            selectionHints: [InstagramCycle.ruleID: .unknown],
            unavailableSources: [],
            now: baseNow
        ))
        XCTAssertEqual(malformedAlone.state, .degraded)
        XCTAssertEqual(malformedAlone.headline, "Some rules need a check")
        XCTAssertTrue(malformedAlone.showsEmergencyPass)
        XCTAssertFalse(malformedAlone.allowsQuietIdle)
        let aloneRow = try XCTUnwrap(malformedAlone.rows.first)
        XCTAssertEqual(aloneRow.kindLabel, "Instagram preset")
        XCTAssertEqual(aloneRow.tierLabel, "Hardcore")
        XCTAssertEqual(aloneRow.timingDetail, "Flint can’t confirm this rule right now")
        XCTAssertNil(aloneRow.scopeSummary)

        // 2. Active Emergency Pass (`.suspended`) takes priority over `state_unavailable`.
        let suspended = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .suspended,
                causes: [workCause, presetCause],
                pass: .init(eligibility: .coolingDown, recoveryUntil: recoveryUntil),
                degradedReasons: ["state_unavailable"]
            ),
            now: baseNow
        ))
        XCTAssertEqual(suspended.state, .recovery(until: recoveryUntil))
        XCTAssertEqual(suspended.headline, "Paused for Emergency Pass")
        XCTAssertTrue(suspended.rows.allSatisfy { $0.timingDetail == "Paused by Emergency Pass" })

        // 3. `recovery_applying` takes priority over `.suspended` and keeps enforcing sibling rows unconfirmed.
        let applying = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(
                state: .suspended,
                causes: [workCause, presetCause],
                pass: .init(eligibility: .coolingDown, recoveryUntil: recoveryUntil),
                degradedReasons: ["recovery_applying", "state_unavailable"]
            ),
            now: baseNow
        ))
        XCTAssertTrue(applying.isApplyingRecovery)
        XCTAssertEqual(applying.state, .degraded)
        XCTAssertEqual(applying.headline, "Recovery needs to finish")
        XCTAssertTrue(applying.rows.allSatisfy { $0.timingDetail == "Flint can’t confirm this rule right now" })

        // 4. Stale snapshots (past `validUntil` or future `observedAt`) always degrade to `.unavailable`.
        let staleSnapshots: [FlintProtectionStatusSnapshot] = [
            makeSnapshot(
                state: .suspended,
                causes: [workCause],
                pass: .init(eligibility: .coolingDown, recoveryUntil: recoveryUntil),
                observedAt: baseNow.addingTimeInterval(-600),
                validUntil: baseNow
            ),
            makeSnapshot(
                state: .suspended,
                causes: [workCause],
                pass: .init(eligibility: .coolingDown, recoveryUntil: recoveryUntil),
                degradedReasons: ["recovery_applying"],
                observedAt: baseNow.addingTimeInterval(-600),
                validUntil: baseNow.addingTimeInterval(-1)
            ),
            makeSnapshot(
                state: .protected,
                causes: [workCause, presetCause],
                observedAt: baseNow.addingTimeInterval(60),
                validUntil: baseNow.addingTimeInterval(3_600)
            ),
        ]
        for staleSnapshot in staleSnapshots {
            let stale = BlockedStatusPresentation(.init(
                snapshot: staleSnapshot,
                selectionHints: ["schedule": .allowList(exceptions: 2)],
                ordinaryBreakEnd: baseNow.addingTimeInterval(300),
                now: baseNow
            ))
            XCTAssertFalse(stale.isApplyingRecovery)
            XCTAssertEqual(stale.state, .unavailable)
            XCTAssertEqual(stale.headline, "Can’t check blocks")
            XCTAssertTrue(stale.rows.isEmpty)
            XCTAssertNil(stale.ordinaryBreakEnd)
            XCTAssertFalse(stale.showsOverlapCallout)
            XCTAssertFalse(stale.showsAllowListCallout)
            XCTAssertFalse(stale.showsCategoryCallout)
            XCTAssertTrue(stale.showsCheckAgain)
            XCTAssertTrue(stale.showsEmergencyPass)
        }

        // 5. Stale snapshot with unreadable source domains keeps missing-domain headline parity.
        let staleWithMissingDomain = BlockedStatusPresentation(.init(
            snapshot: staleSnapshots[0],
            unavailableSources: [.schedules],
            now: baseNow
        ))
        XCTAssertEqual(staleWithMissingDomain.state, .unavailable)
        XCTAssertEqual(staleWithMissingDomain.headline, "Some rules can’t be read")
        XCTAssertEqual(staleWithMissingDomain.missingDomains, ["Schedules"])
        XCTAssertTrue(staleWithMissingDomain.rows.isEmpty)

        // 6. Paid/Pro usage cooldown keeps "Usage cooldown" + "Pro" alongside free Instagram preset "Hardcore".
        let proCooldown = FlintProtectionStatusSnapshot.Cause(
            id: "usageCooldown:social",
            kind: .timeLimit,
            displayName: "Social cooldown",
            tier: .hardcore,
            end: workEnd,
            enforcing: true
        )
        let mixedTiers = BlockedStatusPresentation(.init(
            snapshot: makeSnapshot(state: .protected, causes: [proCooldown, presetCause]),
            now: baseNow
        ))
        let cooldownRow = try XCTUnwrap(mixedTiers.rows.first { $0.causeID == "usageCooldown:social" })
        XCTAssertEqual(cooldownRow.kindLabel, "Usage cooldown")
        XCTAssertEqual(cooldownRow.tierLabel, "Pro")
        let pairedPresetRow = try XCTUnwrap(mixedTiers.rows.first { $0.causeID == InstagramCycle.ruleID })
        XCTAssertEqual(pairedPresetRow.kindLabel, "Instagram preset")
        XCTAssertEqual(pairedPresetRow.tierLabel, "Hardcore")
    }

    func testCheckAppCallbackIsIndependentOfRetryAndRecovery() {
        var didTapCheckApp = false
        let clear = BlockedStatusPresentation(.init(snapshot: makeSnapshot(state: .notProtected, causes: []), now: baseNow))
        let content = BlockedStatusContent(
            presentation: clear,
            onCheckAgain: { XCTFail("Unexpected refresh") },
            onCheckApp: { didTapCheckApp = true },
            onOpenRules: { XCTFail("Unexpected rule route") },
            onEmergencyPass: { XCTFail("Unexpected recovery route") }
        )
        content.onCheckApp()
        XCTAssertTrue(didTapCheckApp)
    }

    private func makeSnapshot(
        state: FlintProtectionStatusSnapshot.State,
        causes: [FlintProtectionStatusSnapshot.Cause],
        pass: FlintProtectionStatusSnapshot.Pass = .init(eligibility: .available),
        degradedReasons: [String] = [],
        observedAt: Date? = nil,
        validUntil: Date? = nil
    ) -> FlintProtectionStatusSnapshot {
        let observed = observedAt ?? baseNow
        return FlintProtectionStatusSnapshot(
            observedAt: observed,
            validUntil: validUntil ?? observed.addingTimeInterval(3_600),
            state: state,
            session: nil,
            headline: causes.first(where: \.enforcing),
            causes: causes,
            nextOccurrence: nil,
            pass: pass,
            degradedReasons: degradedReasons
        )
    }

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
    }

    private func measureIntrinsic<V: View>(_ view: V, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.fixedSize().dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
    }

    @discardableResult
    private func capture<V: View>(
        _ content: V,
        name: String,
        width: CGFloat,
        scheme: ColorScheme,
        size: DynamicTypeSize = .large
    ) throws -> CGSize {
        let view = content
            .frame(width: width, alignment: .topLeading)
            .background(FlintBrand.ground)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = size.isAccessibilitySize ? 1 : 2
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
