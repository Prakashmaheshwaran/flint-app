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
            onOpenRules: {},
            onEmergencyPass: {}
        )

        for width: CGFloat in [300, 335, 375] {
            let regular = measure(view, width: width, size: .large)
            let ax5 = measure(view, width: width, size: .accessibility5)
            XCTAssertGreaterThan(regular.height, 200)
            XCTAssertGreaterThan(ax5.height, regular.height)
            XCTAssertLessThanOrEqual(regular.width, width + 0.5)
            XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
        }

        for (width, scheme) in [(375.0, ColorScheme.light), (402.0, .dark)] {
            let standard = try capture(view, name: "BlockedStatus", width: width, scheme: scheme)
            let large = try capture(view, name: "BlockedStatus", width: width, scheme: scheme, size: .accessibility5)
            XCTAssertGreaterThan(large.height, standard.height)
        }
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
        let content = BlockedStatusContent(presentation: status, onCheckAgain: {}, onOpenRules: {}, onEmergencyPass: {})
        try capture(content, name: "BlockedStatus-Overlap", width: 402, scheme: .dark)
    }

    private func makeSnapshot(
        state: FlintProtectionStatusSnapshot.State,
        causes: [FlintProtectionStatusSnapshot.Cause],
        pass: FlintProtectionStatusSnapshot.Pass = .init(eligibility: .available),
        degradedReasons: [String] = []
    ) -> FlintProtectionStatusSnapshot {
        FlintProtectionStatusSnapshot(
            observedAt: baseNow,
            validUntil: baseNow.addingTimeInterval(3_600),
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
        return host.sizeThatFits(in: CGSize(width: width, height: 4_000))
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
