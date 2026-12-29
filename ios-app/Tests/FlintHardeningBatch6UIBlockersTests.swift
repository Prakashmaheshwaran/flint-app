import XCTest
import SwiftUI
#if canImport(AppIntents)
import AppIntents
#endif
@testable import FlintCore
@testable import Flint

/// Focused 1.0 launch-blocker regression tests for:
/// - `B6-P3-4` Part 2 (`StartDelayedBlockIntent.authenticationPolicy == .requiresLocalDeviceAuthentication`)
/// - `B6-P1-3` companion copy (`WebRestrictionsView` blocked-website exception refusal)
/// - `VO-S1` (`FlintRemovalGuardSetting` VoiceOver announcement feedback for deferred/unavailable/disclosure outcomes)
@MainActor
final class FlintHardeningBatch6UIBlockersTests: XCTestCase {
    private let referenceDate = Date(timeIntervalSince1970: 1_793_206_800)

    // MARK: - B6-P3-4 Part 2: StartDelayedBlockIntent Lock Screen Authentication

    #if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
    func testB6P34StartDelayedBlockIntentRequiresLocalDeviceAuthentication() {
        XCTAssertEqual(
            StartDelayedBlockIntent.authenticationPolicy,
            .requiresLocalDeviceAuthentication
        )
        XCTAssertFalse(StartDelayedBlockIntent.openAppWhenRun)
    }

    func testB6P34DelayedBlockDialogLeaksZeroCustomScopeNames() {
        let secretName = "PrivateTherapyBlock"
        let start = referenceDate.addingTimeInterval(180)
        let end = start.addingTimeInterval(900)
        let status = FlintDelayedBlockStatus(
            id: UUID(),
            scopeName: secretName,
            phase: .grace(until: start, blockEnd: end),
            graceMinutes: 3,
            blockMinutes: 15,
            blockStart: start,
            blockEnd: end,
            needsRepair: false,
            enteredBlocking: false
        )

        let outputs = [
            FlintDelayedBlockRunner.dialog(.started(status), at: referenceDate),
            FlintDelayedBlockRunner.dialog(.alreadyActive(status), at: referenceDate),
            FlintDelayedBlockRunner.dialog(.started(status), at: start.addingTimeInterval(30), blockingConfirmed: true),
            FlintDelayedBlockRunner.dialog(.alreadyActive(status), at: start.addingTimeInterval(30), blockingConfirmed: false),
            FlintDelayedBlockRunner.dialog(.started(status), at: end.addingTimeInterval(30)),
        ]
        for message in outputs {
            XCTAssertFalse(message.isEmpty)
            XCTAssertFalse(message.contains(secretName), "Dialog leaked custom scope name: \(message)")
        }
    }
    #endif

    // MARK: - B6-P1-3 UI Copy: WebRestrictionsView Deletion & Exception Guard

    func testB6P13WebRestrictionsDeletionBlockedCopyAndSilentAnnouncement() {
        let outcome: FlintWebRestrictionEditor.Outcome = .deletionBlocked(
            blockers: [],
            nextOpportunity: referenceDate.addingTimeInterval(1800),
            hasOpenEnded: false
        )

        XCTAssertEqual(
            WebRestrictionsView.message(for: outcome),
            "Blocked websites can’t be removed or allowed as exceptions while protection is active. Your draft was kept; nothing will change automatically."
        )
        XCTAssertEqual(
            WebRestrictionsView.deletionBlockedActionTitle,
            "Why can’t I change blocked sites?"
        )
        XCTAssertNil(
            WebRestrictionsView.announcement(for: outcome),
            "deletionBlocked opens RuleDeletionGuardSheet and must not double-announce."
        )
        XCTAssertEqual(
            WebRestrictionsView.announcement(for: .saved),
            WebRestrictionsView.message(for: .saved)
        )
        XCTAssertEqual(
            WebRestrictionsView.statusStyle(for: outcome).symbol,
            "exclamationmark.triangle"
        )
    }

    // MARK: - VO-S1: FlintRemovalGuardSetting Feedback Announcements

    func testVOS1RemovalGuardFeedbackCoversAllChangeOutcomes() {
        XCTAssertNil(FlintRemovalGuardSetting.feedbackMessage(for: .saved, scope: .hardcoreOnly))
        XCTAssertNil(FlintRemovalGuardSetting.feedbackMessage(for: .saved, scope: .allFiniteActiveBlocks))

        let hardcoreDeferred = FlintRemovalGuardSetting.feedbackMessage(
            for: .deferred(until: referenceDate),
            scope: .hardcoreOnly
        )
        XCTAssertNotNil(hardcoreDeferred)
        XCTAssertTrue(hardcoreDeferred?.contains("Off requested. Current Hardcore & strict rules keep their accepted guard until ") == true)
        XCTAssertFalse(hardcoreDeferred?.contains("→") == true)

        let timedDeferred = FlintRemovalGuardSetting.feedbackMessage(
            for: .deferred(until: referenceDate),
            scope: .allFiniteActiveBlocks
        )
        XCTAssertNotNil(timedDeferred)
        XCTAssertTrue(timedDeferred?.contains("Off requested. Current timed blocks keep their accepted guard until ") == true)
        XCTAssertFalse(timedDeferred?.contains("→") == true)

        XCTAssertEqual(
            FlintRemovalGuardSetting.feedbackMessage(for: .unavailable, scope: .hardcoreOnly),
            "Protection state is unavailable. Your saved preference was retained. Try again after recovery."
        )
        XCTAssertEqual(
            FlintRemovalGuardSetting.feedbackMessage(for: .disclosureRequired, scope: .allFiniteActiveBlocks),
            "Read and accept the disclosure before enabling."
        )
        _ = FlintRemovalGuardSetting()
    }
}
