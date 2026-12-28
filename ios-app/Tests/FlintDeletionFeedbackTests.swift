import XCTest
@testable import Flint
@testable import FlintCore

final class FlintDeletionFeedbackTests: XCTestCase {
    func testUnavailableDeletionRowDoesNotAssumeProtectionIsUnreadable() {
        let row = RuleDeletionGuardPresentation(
            itemName: "Quiet hours", itemType: "schedule", stableID: "schedule", status: .unavailable
        )
        XCTAssertFalse(row.isAllowed)
        XCTAssertEqual(row.inlineSubtitle, "Deletion unavailable. Tap for details.")
        XCTAssertNil(row.nextOpportunityText)
    }

    func testDeletionExplanationSeparatesRecoveryFromFailedAndPendingChecks() {
        let row = RuleDeletionGuardPresentation(
            itemName: "Preset", itemType: "instagram", stableID: "preset", status: .unavailable
        )
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(row.reasonText(during: nil).hasPrefix("Checking Emergency Pass"))
        XCTAssertTrue(row.reasonText(during: .paused(end)).contains("during Emergency Pass recovery"))
        XCTAssertTrue(row.reasonText(during: .applying).contains("recovery needs to finish"))
        XCTAssertEqual(row.reasonText(during: .unavailable), row.reasonText)
        XCTAssertEqual(row.reasonText(during: .enforcing), row.reasonText)
        XCTAssertFalse(row.isAllowed)
        XCTAssertNil(row.nextOpportunityText, "The end of a pass is not permission to delete.")
    }

    func testPassExplanationPreservesCustomLeadAndKnownBlockers() {
        let lead = "Turning this off would remove a window."
        let sleep = RuleDeletionGuardPresentation(
            itemName: "Sleep", itemType: "sleep", stableID: "sleep", status: .unavailable, customLead: lead
        )
        XCTAssertTrue(sleep.reasonText(during: .applying).hasPrefix(lead))
        let blocked = RuleDeletionGuardPresentation(
            itemName: "Quiet hours", itemType: "schedule", stableID: "schedule",
            status: .blocked(blockers: [], nextOpportunity: nil, hasOpenEnded: true)
        )
        XCTAssertEqual(blocked.reasonText(during: .applying), blocked.reasonText)
        XCTAssertFalse(blocked.isAllowed)
    }

    @MainActor
    func testCommitTimeBlockSupersedesEarlierDeletionCheck() async {
        let monitor = RuleDeletionGuardMonitor()
        let earlier = monitor.refresh { .allowed }
        monitor.applyBlocked(blockers: [], nextOpportunity: nil, hasOpenEnded: true)
        await earlier.value
        XCTAssertEqual(monitor.status, .blocked(blockers: [], nextOpportunity: nil, hasOpenEnded: true))

        await monitor.refresh { .allowed }.value
        XCTAssertEqual(monitor.status, .allowed)
    }
}
