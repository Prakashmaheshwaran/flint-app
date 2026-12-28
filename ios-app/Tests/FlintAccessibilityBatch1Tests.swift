import SwiftUI
import UIKit
import XCTest
@testable import Flint
@testable import FlintCore

@MainActor
final class FlintAccessibilityBatch1Tests: XCTestCase {
    // MARK: - Contrast Invariants (A11Y-P1-02 / A11Y-P1-01 / A11Y-P2-01)

    func testLightAndDarkEmberTextAndCoreTokensMeetWCAGAA() {
        // Light mode surfaces
        for surface in [FlintBrand.cardLightHex, FlintBrand.groundLightHex, FlintBrand.sheetLightHex, FlintBrand.barLightHex] {
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.emberTextLightHex, surface), 4.5,
                "emberText must pass WCAG AA on every light surface")
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.boneLightHex, surface), 4.5)
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.mistLightHex, surface), 4.5)
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.stoneLightHex, surface), 4.5)
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.dangerLightHex, surface), 4.5)
        }
        // Dark mode surfaces
        for surface in [FlintBrand.cardHex, FlintBrand.groundHex, FlintBrand.sheetHex, FlintBrand.barHex] {
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.emberTextHex, surface), 4.5,
                "emberText must pass WCAG AA on every dark surface")
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.boneHex, surface), 4.5)
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.mistHex, surface), 4.5)
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.stoneHex, surface), 4.5)
            XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.dangerHex, surface), 4.5)
        }
        // Button ink on ember fills
        XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.onEmberHex, FlintBrand.emberHex), 4.5)
        XCTAssertGreaterThanOrEqual(Self.contrastRatio(FlintBrand.onEmberHex, FlintBrand.emberTopHex), 4.5)
        // Confirm why raw ember must never be used as a Light-mode Form tint (< 3.0:1 UI contrast).
        XCTAssertLessThan(Self.contrastRatio(FlintBrand.emberHex, FlintBrand.cardLightHex), 3.0)
        XCTAssertLessThan(Self.contrastRatio(FlintBrand.emberHex, FlintBrand.groundLightHex), 3.0)
    }

    // MARK: - BreakWaitView Coarse VoiceOver Buckets (A11Y-P1-04)

    func testBreakWaitVoiceOverUsesCoarseBucketsAndStableDisabledLabel() {
        // Ready
        XCTAssertEqual(BreakWaitVoiceOver.bucketSeconds(for: 0), 0)
        XCTAssertEqual(BreakWaitVoiceOver.bucketSeconds(for: -2), 0)
        XCTAssertEqual(BreakWaitVoiceOver.countdownLabel(remaining: 0, finalAction: "End early"),
                       "End early is ready to confirm")
        XCTAssertEqual(BreakWaitVoiceOver.readyAnnouncement(finalAction: "Take a 5-minute break"),
                       "Take a 5-minute break is ready to confirm")

        // 1...5s collapse to 5s bucket
        for s in [0.2, 1.0, 3.0, 5.0] {
            XCTAssertEqual(BreakWaitVoiceOver.bucketSeconds(for: s), 5)
            XCTAssertEqual(BreakWaitVoiceOver.countdownLabel(remaining: s, finalAction: "End early"),
                           "About 5 seconds until End early")
        }
        // 6...10s collapse to 10s bucket
        for s in [5.1, 7.0, 10.0] {
            XCTAssertEqual(BreakWaitVoiceOver.bucketSeconds(for: s), 10)
        }
        // 11...15s collapse to 15s bucket
        for s in [10.2, 14.0, 15.0] {
            XCTAssertEqual(BreakWaitVoiceOver.bucketSeconds(for: s), 15)
        }
        // >15s collapse to 15-second steps so 1-second timer ticks don't chatter
        for s in [16.0, 22.0, 30.0] {
            XCTAssertEqual(BreakWaitVoiceOver.bucketSeconds(for: s), 30)
        }
        XCTAssertEqual(BreakWaitVoiceOver.bucketSeconds(for: 59), 60)
        XCTAssertEqual(BreakWaitVoiceOver.countdownLabel(remaining: 59, finalAction: "End early"),
                       "About 1 minute until End early")
        XCTAssertEqual(BreakWaitVoiceOver.countdownLabel(remaining: 70, finalAction: "End early"),
                       "About 1 minute 15 seconds until End early")

        // Disabled confirm button accessibility label must not change every second while waiting.
        let waitingA = BreakWaitVoiceOver.confirmButtonAccessibilityLabel(remaining: 42, finalAction: "End early")
        let waitingB = BreakWaitVoiceOver.confirmButtonAccessibilityLabel(remaining: 41, finalAction: "End early")
        XCTAssertEqual(waitingA, waitingB)
        XCTAssertEqual(waitingA, "End early, waiting")
        XCTAssertEqual(BreakWaitVoiceOver.confirmButtonAccessibilityLabel(remaining: 0, finalAction: "End early"),
                       "End early")

        // Ready announcement fires once on 0, does not repeat while 0, and re-arms if remaining > 0
        // (e.g., after a wall-clock jump confirm refusal).
        var announcedReady = false
        XCTAssertFalse(BreakWaitVoiceOver.shouldPostReadyAnnouncement(remaining: 5, alreadyAnnounced: &announcedReady))
        XCTAssertFalse(announcedReady)
        XCTAssertTrue(BreakWaitVoiceOver.shouldPostReadyAnnouncement(remaining: 0, alreadyAnnounced: &announcedReady))
        XCTAssertTrue(announcedReady)
        XCTAssertFalse(BreakWaitVoiceOver.shouldPostReadyAnnouncement(remaining: 0, alreadyAnnounced: &announcedReady))
        XCTAssertTrue(announcedReady)
        XCTAssertFalse(BreakWaitVoiceOver.shouldPostReadyAnnouncement(remaining: 12, alreadyAnnounced: &announcedReady))
        XCTAssertFalse(announcedReady)
        XCTAssertTrue(BreakWaitVoiceOver.shouldPostReadyAnnouncement(remaining: 0, alreadyAnnounced: &announcedReady))
        XCTAssertTrue(announcedReady)
    }

    // MARK: - FlintSegmented Layout Invariants (A11Y-P1-06)

    func testFlintSegmentedEnforces44ptMinHeightAndStacksCompactAtAXSizes() {
        XCTAssertEqual(FlintSegmentedLayout.effectiveMinHeight(32), 44)
        XCTAssertEqual(FlintSegmentedLayout.effectiveMinHeight(40), 44)
        XCTAssertEqual(FlintSegmentedLayout.effectiveMinHeight(44), 44)
        XCTAssertEqual(FlintSegmentedLayout.effectiveMinHeight(52), 52)

        XCTAssertFalse(FlintSegmentedLayout.isStacked(compact: false, optionCount: 2, typeSize: .large))
        XCTAssertFalse(FlintSegmentedLayout.isStacked(compact: true, optionCount: 2, typeSize: .large))
        XCTAssertTrue(FlintSegmentedLayout.isStacked(compact: false, optionCount: 3, typeSize: .xxLarge))
        XCTAssertFalse(FlintSegmentedLayout.isStacked(compact: true, optionCount: 3, typeSize: .xxLarge))
        for ax in [DynamicTypeSize.accessibility1, .accessibility3, .accessibility5] {
            XCTAssertTrue(FlintSegmentedLayout.isStacked(compact: true, optionCount: 2, typeSize: ax),
                "compact segmented controls must stack at \(ax)")
            XCTAssertTrue(FlintSegmentedLayout.isStacked(compact: false, optionCount: 2, typeSize: ax))
        }
    }

    // MARK: - EmergencyPassSheet Layout & Announcements (A11Y-P1-05)

    func testEmergencyPassSheetCapsHeightForShortViewportsAndAdaptsHoldButton() {
        XCTAssertEqual(EmergencyPassSheetLayout.maxSheetHeight(forViewportHeight: 667), 667 * 0.88, accuracy: 0.01)
        XCTAssertLessThan(EmergencyPassSheetLayout.maxSheetHeight(forViewportHeight: 667), 667)
        XCTAssertEqual(EmergencyPassSheetLayout.maxSheetHeight(forViewportHeight: 852), 680)
        XCTAssertEqual(EmergencyPassSheetLayout.holdButtonCornerRadius(accessibilitySize: false), 26)
        XCTAssertEqual(EmergencyPassSheetLayout.holdButtonCornerRadius(accessibilitySize: true), 18)

        let recovering = EmergencyPassSheetLayout.successAnnouncement(isRecovering: true, needsApplication: false)
        let pendingRecovery = EmergencyPassSheetLayout.successAnnouncement(isRecovering: true, needsApplication: true)
        let pendingNonRecovery = EmergencyPassSheetLayout.successAnnouncement(isRecovering: false, needsApplication: true)
        let updated = EmergencyPassSheetLayout.successAnnouncement(isRecovering: false, needsApplication: false)
        XCTAssertEqual(recovering, "Emergency Pass active. Protection paused for recovery.")
        XCTAssertEqual(
            pendingRecovery,
            "Emergency Pass saved. Flint still needs to finish applying recovery; some restrictions may remain."
        )
        XCTAssertFalse(pendingRecovery.lowercased().contains("protection paused"))
        XCTAssertEqual(
            pendingNonRecovery,
            "Emergency Pass saved. Finish its remaining work before starting new protection."
        )
        XCTAssertEqual(updated, "Protection updated.")
        XCTAssertEqual(Set([recovering, pendingRecovery, pendingNonRecovery, updated]).count, 4)
    }

    // MARK: - Today Recheck VoiceOver Announcements (A11Y-P2-04)

    func testTodayUnavailableRecheckAnnouncementsCoverEveryGateAndCoverageState() {
        let now = Date(timeIntervalSinceReferenceDate: 100_000)
        let until = now.addingTimeInterval(1_800)

        let unavailablePresentation = BlockedStatusPresentation.from(coverage: nil, now: now)
        let clearPresentation = BlockedStatusPresentation(.init(
            snapshot: Self.makeSnapshot(now: now, state: .notProtected, causes: []),
            now: now
        ))
        let unauthorizedPresentation = BlockedStatusPresentation(.init(
            snapshot: Self.makeSnapshot(now: now, state: .degraded, causes: [], degradedReasons: ["not_authorized"]),
            now: now
        ))
        let applyingRecoveryPresentation = BlockedStatusPresentation(.init(
            snapshot: Self.makeSnapshot(now: now, state: .degraded, causes: [], degradedReasons: ["recovery_applying"]),
            now: now
        ))
        let recoveryWithDatePresentation = BlockedStatusPresentation(.init(
            snapshot: Self.makeSnapshot(now: now, state: .suspended, causes: [], recoveryUntil: until),
            now: now
        ))
        let recoveryWithoutDatePresentation = BlockedStatusPresentation(.init(
            snapshot: Self.makeSnapshot(now: now, state: .suspended, causes: [], recoveryUntil: nil),
            now: now
        ))
        let degradedPresentation = BlockedStatusPresentation(.init(
            snapshot: Self.makeSnapshot(now: now, state: .degraded, causes: [], degradedReasons: ["monitor_unhealthy"]),
            now: now
        ))
        let activeRulePresentation = BlockedStatusPresentation(.init(
            snapshot: Self.makeSnapshot(
                now: now,
                state: .protected,
                causes: [.init(id: "sched-1", kind: .recurringSchedule, displayName: "Deep work", tier: .harder, end: until, enforcing: true)]
            ),
            now: now
        ))
        let potentialLimitPresentation = BlockedStatusPresentation(.init(
            snapshot: Self.makeSnapshot(
                now: now,
                state: .notProtected,
                causes: [.init(id: "limit-1", kind: .timeLimit, displayName: "Social cap", tier: .easy, end: until, enforcing: false)]
            ),
            now: now
        ))

        // Unavailable liveGate or unavailable coverage while enforcing never claims active blocking.
        let gateUnavailable = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .unavailable,
            hasLoadedCoverage: true,
            blockedPresentation: clearPresentation,
            hasEnforcingActiveBlock: false
        )
        let coverageUnavailableWhileEnforcing = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: unavailablePresentation,
            hasEnforcingActiveBlock: false
        )
        let coverageUnavailableWithActiveLocalBlock = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: unavailablePresentation,
            hasEnforcingActiveBlock: true
        )
        let unloadedCoverageWhileIdle = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: false,
            blockedPresentation: clearPresentation,
            hasEnforcingActiveBlock: false
        )
        XCTAssertEqual(gateUnavailable, "Protection state is still unavailable.")
        XCTAssertEqual(coverageUnavailableWhileEnforcing, "Protection state is still unavailable.")
        XCTAssertEqual(
            coverageUnavailableWithActiveLocalBlock,
            "Protection state checked. Blocking is active, and some rules are unavailable."
        )
        XCTAssertEqual(unloadedCoverageWhileIdle, "Protection state is still unavailable.")

        // Unauthorized gate or unauthorized coverage.
        let gateUnauthorized = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .pausedUnauthorized,
            hasLoadedCoverage: true,
            blockedPresentation: clearPresentation,
            hasEnforcingActiveBlock: false
        )
        let coverageUnauthorized = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: unauthorizedPresentation,
            hasEnforcingActiveBlock: true
        )
        XCTAssertEqual(gateUnauthorized, "Protection state checked. Screen Time access is off.")
        XCTAssertEqual(coverageUnauthorized, "Protection state checked. Screen Time access is off.")

        // Applying recovery must never claim blocking is active.
        let applyingRecovery = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: applyingRecoveryPresentation,
            hasEnforcingActiveBlock: true
        )
        XCTAssertEqual(applyingRecovery, "Protection state checked. Recovery still needs to finish applying.")
        XCTAssertFalse(applyingRecovery.lowercased().contains("blocking is active"))

        // Suspended recovery from liveGate or coverage.
        let expectedRecoveryWithDate = "Protection state checked. Paused for recovery until \(FlintDisplayText.clockTime(until))."
        let gateRecovery = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .suspendedRecovery(until: until),
            hasLoadedCoverage: true,
            blockedPresentation: unavailablePresentation,
            hasEnforcingActiveBlock: false
        )
        let coverageRecoveryWithDate = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: recoveryWithDatePresentation,
            hasEnforcingActiveBlock: false
        )
        let coverageRecoveryWithoutDate = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: recoveryWithoutDatePresentation,
            hasEnforcingActiveBlock: false
        )
        XCTAssertEqual(gateRecovery, expectedRecoveryWithDate)
        XCTAssertEqual(coverageRecoveryWithDate, expectedRecoveryWithDate)
        XCTAssertEqual(coverageRecoveryWithoutDate, "Protection state checked. Paused for recovery.")

        // Enforcing + active blocking (via local enforcing flag or coverage enforcing row).
        let activeViaLocalSource = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: clearPresentation,
            hasEnforcingActiveBlock: true
        )
        let activeViaCoverage = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: activeRulePresentation,
            hasEnforcingActiveBlock: false
        )
        XCTAssertEqual(activeViaLocalSource, "Protection state checked. Blocking is active.")
        XCTAssertEqual(activeViaCoverage, "Protection state checked. Blocking is active.")

        // Enforcing + degraded / needs-repair.
        let degradedIdle = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: degradedPresentation,
            hasEnforcingActiveBlock: false
        )
        let repairIdle = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: clearPresentation,
            hasEnforcingActiveBlock: false,
            hasNeedsRepairIssue: true
        )
        let degradedWhileBlocking = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: degradedPresentation,
            hasEnforcingActiveBlock: true
        )
        XCTAssertEqual(degradedIdle, "Protection state checked. Some rules need a check.")
        XCTAssertEqual(repairIdle, "Protection state checked. Some rules need a check.")
        XCTAssertEqual(degradedWhileBlocking, "Protection state checked. Blocking is active, and some rules need a check.")

        // Enforcing + potential limit (non-enforcing row) neither claims active blocking nor idle.
        let potentialLimit = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: potentialLimitPresentation,
            hasEnforcingActiveBlock: false
        )
        XCTAssertEqual(potentialLimit, "Protection state checked. A limit or rule may be blocking.")

        // Enforcing + idle/clear must never claim blocking is active.
        let idleClear = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: clearPresentation,
            hasEnforcingActiveBlock: false
        )
        XCTAssertEqual(idleClear, "Protection state checked. No active blocks right now.")
        XCTAssertFalse(idleClear.lowercased().contains("blocking is active"))
    }

    func testTodayLocalProtectionSummaryAndRecheckAnnouncementDistinguishDelayedBlockConfirmationStates() {
        let now = Date(timeIntervalSinceReferenceDate: 100_000)
        let blockStart = now.addingTimeInterval(-60)
        let blockEnd = now.addingTimeInterval(1_800)
        let graceEnd = now.addingTimeInterval(180)

        let clearPresentation = BlockedStatusPresentation(.init(
            snapshot: Self.makeSnapshot(now: now, state: .notProtected, causes: []),
            now: now
        ))
        let unavailablePresentation = BlockedStatusPresentation.from(coverage: nil, now: now)

        // 1. Unconfirmed post-grace delayed block (graceMinutes > 0, enteredBlocking == false, !needsRepair):
        // must NOT claim active blocking; must report needing a check.
        let unconfirmedPostGrace = FlintDelayedBlockStatus(
            id: UUID(),
            scopeName: "Social",
            phase: .blocking(until: blockEnd),
            graceMinutes: 3,
            blockMinutes: 30,
            blockStart: blockStart,
            blockEnd: blockEnd,
            needsRepair: false,
            enteredBlocking: false
        )
        XCTAssertFalse(unconfirmedPostGrace.blockingConfirmed)
        let unconfirmedSummary = TodayProtectionRecheckVoiceOver.localProtectionSummary(
            liveGate: .enforcing,
            delayedBlock: unconfirmedPostGrace
        )
        XCTAssertFalse(unconfirmedSummary.hasEnforcingActiveBlock)
        XCTAssertTrue(unconfirmedSummary.hasNeedsRepairIssue)
        let unconfirmedAnnouncement = TodayProtectionRecheckVoiceOver.announcement(
            liveGate: .enforcing,
            hasLoadedCoverage: true,
            blockedPresentation: clearPresentation,
            local: unconfirmedSummary
        )
        XCTAssertEqual(unconfirmedAnnouncement, "Protection state checked. Some rules need a check.")
        XCTAssertFalse(unconfirmedAnnouncement.lowercased().contains("blocking is active"))
        // When coverage is unavailable and delayed block is unconfirmed, stay unavailable rather than claiming active blocking.
        XCTAssertEqual(
            TodayProtectionRecheckVoiceOver.announcement(
                liveGate: .enforcing,
                hasLoadedCoverage: true,
                blockedPresentation: unavailablePresentation,
                local: unconfirmedSummary
            ),
            "Protection state is still unavailable."
        )

        // 2. Confirmed post-grace delayed block (enteredBlocking == true, !needsRepair):
        // claims active blocking without flagging needs-check.
        let confirmedPostGrace = FlintDelayedBlockStatus(
            id: UUID(),
            scopeName: "Social",
            phase: .blocking(until: blockEnd),
            graceMinutes: 3,
            blockMinutes: 30,
            blockStart: blockStart,
            blockEnd: blockEnd,
            needsRepair: false,
            enteredBlocking: true
        )
        XCTAssertTrue(confirmedPostGrace.blockingConfirmed)
        let confirmedSummary = TodayProtectionRecheckVoiceOver.localProtectionSummary(
            liveGate: .enforcing,
            delayedBlock: confirmedPostGrace
        )
        XCTAssertTrue(confirmedSummary.hasEnforcingActiveBlock)
        XCTAssertFalse(confirmedSummary.hasNeedsRepairIssue)
        XCTAssertEqual(
            TodayProtectionRecheckVoiceOver.announcement(
                liveGate: .enforcing,
                hasLoadedCoverage: true,
                blockedPresentation: clearPresentation,
                local: confirmedSummary
            ),
            "Protection state checked. Blocking is active."
        )
        // Confirmed local delayed block while another coverage domain is unavailable.
        XCTAssertEqual(
            TodayProtectionRecheckVoiceOver.announcement(
                liveGate: .enforcing,
                hasLoadedCoverage: true,
                blockedPresentation: unavailablePresentation,
                local: confirmedSummary
            ),
            "Protection state checked. Blocking is active, and some rules are unavailable."
        )

        // 3. Zero-grace immediate delayed block (graceMinutes == 0, !needsRepair) is confirmed.
        let zeroGraceConfirmed = FlintDelayedBlockStatus(
            id: UUID(),
            scopeName: "Social",
            phase: .blocking(until: blockEnd),
            graceMinutes: 0,
            blockMinutes: 30,
            blockStart: blockStart,
            blockEnd: blockEnd,
            needsRepair: false,
            enteredBlocking: false
        )
        XCTAssertTrue(zeroGraceConfirmed.blockingConfirmed)
        let zeroGraceSummary = TodayProtectionRecheckVoiceOver.localProtectionSummary(
            liveGate: .enforcing,
            delayedBlock: zeroGraceConfirmed
        )
        XCTAssertTrue(zeroGraceSummary.hasEnforcingActiveBlock)
        XCTAssertFalse(zeroGraceSummary.hasNeedsRepairIssue)

        // 4. Delayed block with needsRepair == true (blocking or grace) must never claim active blocking.
        let repairBlocking = FlintDelayedBlockStatus(
            id: UUID(),
            scopeName: "Social",
            phase: .blocking(until: blockEnd),
            graceMinutes: 3,
            blockMinutes: 30,
            blockStart: blockStart,
            blockEnd: blockEnd,
            needsRepair: true,
            enteredBlocking: true
        )
        let repairBlockingSummary = TodayProtectionRecheckVoiceOver.localProtectionSummary(
            liveGate: .enforcing,
            delayedBlock: repairBlocking
        )
        XCTAssertFalse(repairBlockingSummary.hasEnforcingActiveBlock)
        XCTAssertTrue(repairBlockingSummary.hasNeedsRepairIssue)
        XCTAssertEqual(
            TodayProtectionRecheckVoiceOver.announcement(
                liveGate: .enforcing,
                hasLoadedCoverage: true,
                blockedPresentation: clearPresentation,
                local: repairBlockingSummary
            ),
            "Protection state checked. Some rules need a check."
        )

        let repairGrace = FlintDelayedBlockStatus(
            id: UUID(),
            scopeName: "Social",
            phase: .grace(until: graceEnd, blockEnd: blockEnd),
            graceMinutes: 3,
            blockMinutes: 30,
            blockStart: graceEnd,
            blockEnd: blockEnd,
            needsRepair: true,
            enteredBlocking: false
        )
        let repairGraceSummary = TodayProtectionRecheckVoiceOver.localProtectionSummary(
            liveGate: .enforcing,
            delayedBlock: repairGrace
        )
        XCTAssertFalse(repairGraceSummary.hasEnforcingActiveBlock)
        XCTAssertTrue(repairGraceSummary.hasNeedsRepairIssue)

        // 5. Healthy grace-phase delayed block is neither blocking nor degraded.
        let healthyGrace = FlintDelayedBlockStatus(
            id: UUID(),
            scopeName: "Social",
            phase: .grace(until: graceEnd, blockEnd: blockEnd),
            graceMinutes: 3,
            blockMinutes: 30,
            blockStart: graceEnd,
            blockEnd: blockEnd,
            needsRepair: false,
            enteredBlocking: false
        )
        let healthyGraceSummary = TodayProtectionRecheckVoiceOver.localProtectionSummary(
            liveGate: .enforcing,
            delayedBlock: healthyGrace
        )
        XCTAssertFalse(healthyGraceSummary.hasEnforcingActiveBlock)
        XCTAssertFalse(healthyGraceSummary.hasNeedsRepairIssue)
        XCTAssertEqual(
            TodayProtectionRecheckVoiceOver.announcement(
                liveGate: .enforcing,
                hasLoadedCoverage: true,
                blockedPresentation: clearPresentation,
                local: healthyGraceSummary
            ),
            "Protection state checked. No active blocks right now."
        )

        // 6. Active session alongside unconfirmed delayed block reports both active blocking and needs-check.
        let sessionWithUnconfirmedDelayed = TodayProtectionRecheckVoiceOver.localProtectionSummary(
            liveGate: .enforcing,
            hasActiveSession: true,
            delayedBlock: unconfirmedPostGrace
        )
        XCTAssertTrue(sessionWithUnconfirmedDelayed.hasEnforcingActiveBlock)
        XCTAssertTrue(sessionWithUnconfirmedDelayed.hasNeedsRepairIssue)
        XCTAssertEqual(
            TodayProtectionRecheckVoiceOver.announcement(
                liveGate: .enforcing,
                hasLoadedCoverage: true,
                blockedPresentation: clearPresentation,
                local: sessionWithUnconfirmedDelayed
            ),
            "Protection state checked. Blocking is active, and some rules need a check."
        )

        // 7. Non-enforcing liveGate suppresses hasEnforcingActiveBlock even with confirmed delayed block.
        let pausedGateSummary = TodayProtectionRecheckVoiceOver.localProtectionSummary(
            liveGate: .suspendedRecovery(until: blockEnd),
            delayedBlock: confirmedPostGrace
        )
        XCTAssertFalse(pausedGateSummary.hasEnforcingActiveBlock)
    }

    // MARK: - Allow List / Safari Embedded WebView Copy (§4)

    func testAllowListCopyExplainsSafariInAppWebPageCoupling() {
        XCTAssertEqual(
            StartFocusSheet.allowListSafariNote,
            "Only the apps you pick stay open. Screen Time blocks other apps and websites—including in-app web pages unless Safari is also on your Allow List. Your Block List stays unchanged."
        )
        XCTAssertEqual(
            ScheduleEditor.allowListSafariNote,
            "Only individual apps on this list stay open; categories don’t allow the apps inside them. Websites and in-app web pages stay blocked unless you also allow Safari."
        )
        XCTAssertEqual(
            BlockedStatusPresentation.allowListCallout,
            "An allow list blocks every app not on its list, even if other rules don’t include it. In-app web pages may also stay blocked unless Safari is allowed."
        )
        for copy in [StartFocusSheet.allowListSafariNote, ScheduleEditor.allowListSafariNote, BlockedStatusPresentation.allowListCallout] {
            XCTAssertTrue(copy.contains("Safari"), "Allow List note must mention Safari: \(copy)")
            XCTAssertTrue(copy.lowercased().contains("in-app web pages"), "Allow List note must mention in-app web pages: \(copy)")
        }
    }

    // MARK: - 375pt AX5 SwiftUI Reflow Measurements

    func testBatch1SharedComponentsFit375ptAX5WithoutHorizontalOverflow() {
        let cardInnerWidth: CGFloat = 303 // 375 - 40 outer - 32 card padding
        let sheetInnerWidth: CGFloat = 335 // 375 - 40 outer

        let toggle = Toggle(isOn: .constant(true)) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Allow list").flintRowTitle()
                Text("Only the chosen apps stay open. Include the ones you need, like Phone and Messages.")
                    .flintSecondary()
            }
        }
        .toggleStyle(EmberToggleStyle())
        let toggleLarge = measure(toggle, width: cardInnerWidth, type: .large)
        let toggleAX5 = measure(toggle, width: cardInnerWidth, type: .accessibility5)
        XCTAssertLessThanOrEqual(toggleAX5.width, cardInnerWidth + 0.5)
        XCTAssertGreaterThan(toggleAX5.height, toggleLarge.height)

        let compactSegmented = FlintSegmented(
            options: [(0, "Focus"), (1, "Pomodoro")],
            selection: .constant(0),
            height: 40,
            compact: true
        )
        let segLarge = measure(compactSegmented, width: sheetInnerWidth, type: .large)
        let segAX5 = measure(compactSegmented, width: sheetInnerWidth, type: .accessibility5)
        XCTAssertGreaterThanOrEqual(segLarge.height, 44)
        XCTAssertGreaterThan(segAX5.height, segLarge.height)
        XCTAssertLessThanOrEqual(segAX5.width, sheetInnerWidth + 0.5)

        let header = FlintEditorHeader(title: "Schedule", canSave: true, onCancel: {}, onSave: {})
        let headerAX5 = measure(header, width: sheetInnerWidth, type: .accessibility5)
        XCTAssertLessThanOrEqual(headerAX5.width, sheetInnerWidth + 0.5)
        XCTAssertGreaterThanOrEqual(headerAX5.height, 88)

        let boneButton = Button("Resume protection now", action: {}).buttonStyle(BoneButtonStyle())
        let emberButton = Button("Begin Pomodoro · 115 min", action: {}).buttonStyle(EmberButtonStyle())
        let chipButton = Button("Deep study 90m", action: {}).buttonStyle(ChipButtonStyle(selected: true))
        for buttonSize in [
            measure(boneButton, width: sheetInnerWidth, type: .accessibility5),
            measure(emberButton, width: sheetInnerWidth, type: .accessibility5),
            measure(chipButton, width: sheetInnerWidth, type: .accessibility5),
        ] {
            XCTAssertLessThanOrEqual(buttonSize.width, sheetInnerWidth + 0.5)
            XCTAssertGreaterThanOrEqual(buttonSize.height, 44)
        }
    }

    // MARK: - Helpers

    private static func makeSnapshot(
        now: Date,
        state: FlintProtectionStatusSnapshot.State,
        causes: [FlintProtectionStatusSnapshot.Cause],
        degradedReasons: [String] = [],
        recoveryUntil: Date? = nil
    ) -> FlintProtectionStatusSnapshot {
        FlintProtectionStatusSnapshot(
            observedAt: now,
            validUntil: now.addingTimeInterval(3_600),
            state: state,
            session: nil,
            headline: causes.first(where: \.enforcing),
            causes: causes,
            nextOccurrence: nil,
            pass: .init(eligibility: recoveryUntil == nil ? .available : .coolingDown, nextAvailableAt: nil, recoveryUntil: recoveryUntil),
            degradedReasons: degradedReasons
        )
    }

    private func measure<V: View>(_ view: V, width: CGFloat, type: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(type))
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    private static func contrastRatio(_ hexA: UInt32, _ hexB: UInt32) -> Double {
        let l1 = relativeLuminance(hexA)
        let l2 = relativeLuminance(hexB)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private static func relativeLuminance(_ hex: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let s = Double(channel) / 255.0
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        let r = linear((hex >> 16) & 0xFF)
        let g = linear((hex >> 8) & 0xFF)
        let b = linear(hex & 0xFF)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}
