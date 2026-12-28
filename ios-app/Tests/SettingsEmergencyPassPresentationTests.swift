import XCTest
@testable import Flint
@testable import FlintCore

/// Regression tests for the You screen and Emergency Pass sheet status presentation.
/// When no rules or sessions are active, pass eligibility is `.nothingToRecover`: the weekly pass
/// is unspent and healthy (`hasAvailablePass == true`), even though it cannot be redeemed right
/// now (`isAvailable == false`).
final class SettingsEmergencyPassPresentationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_206_800)

    private func makeStatus(
        eligibility: FlintPassEligibility,
        recoveryRemaining: TimeInterval = 0,
        nextAvailableAt: Date? = nil,
        recoveryUntil: Date? = nil,
        recovery: FlintPassRecovery? = nil,
        timeUncertain: Bool = false
    ) -> FlintEmergencyPassStatus {
        FlintEmergencyPassStatus(
            pass: FlintPassStatus(eligibility: eligibility, recoveryRemaining: recoveryRemaining),
            nextAvailableAt: nextAvailableAt,
            recoveryUntil: recoveryUntil,
            recovery: recovery,
            timeUncertain: timeUncertain
        )
    }

    private func pendingRecovery() -> FlintPassRecovery {
        let instant = FlintLedgerInstant(wall: now, monotonic: 1000, bootID: "boot-a")
        let scope = FlintPassScope(revision: "rev-1", sessions: [], rules: [
            .init(id: "schedule:test", name: "Work", kind: .schedule,
                  naturalStart: now.addingTimeInterval(-60), naturalEnd: now.addingTimeInterval(3600),
                  storeName: "flint.test", activityName: "flint.rule.test")
        ], stores: ["flint.test"])
        return FlintPassRecovery(operationID: "op-1", at: instant, scope: scope, carrierName: "flint.recovery.1")
    }

    func testNoActiveRulesNothingToRecoverShowsAvailableWithoutWarning() {
        let status = makeStatus(eligibility: .nothingToRecover)
        XCTAssertFalse(status.isAvailable, "redemption availability still requires an active commitment")
        XCTAssertTrue(status.hasAvailablePass)
        XCTAssertEqual(status.label, "Available")

        let you = SettingsEmergencyPassPresentation(status: status)
        XCTAssertEqual(you.shortValue, "Available")
        XCTAssertTrue(you.checkOK, "no-active-rules unspent pass must not render a warning icon")
        XCTAssertEqual(you.checkLabel, "Emergency Pass · Available")
        XCTAssertEqual(you.actionDetail, "Available")
        XCTAssertEqual(you.actionTrailing, "Available")

        let sheet = EmergencyPassSheetTiles(status: status)
        XCTAssertEqual(sheet.countValue, "1")
        XCTAssertEqual(sheet.countLabel, "pass left this week")
        XCTAssertTrue(sheet.isHighlighted)
        XCTAssertEqual(sheet.nextPassValue, "Ready")
    }

    func testActiveCommitmentAvailableShowsAvailableWithoutWarning() {
        let status = makeStatus(eligibility: .available)
        XCTAssertTrue(status.isAvailable)
        XCTAssertTrue(status.hasAvailablePass)

        let you = SettingsEmergencyPassPresentation(status: status)
        XCTAssertEqual(you.shortValue, "Available")
        XCTAssertTrue(you.checkOK)
        XCTAssertEqual(you.checkLabel, "Emergency Pass · Available")
        XCTAssertEqual(you.actionTrailing, "Available")

        let sheet = EmergencyPassSheetTiles(status: status)
        XCTAssertEqual(sheet.countValue, "1")
        XCTAssertEqual(sheet.countLabel, "pass left this week")
        XCTAssertTrue(sheet.isHighlighted)
        XCTAssertEqual(sheet.nextPassValue, "Ready")
    }

    func testNilAndUnavailableShowUnavailableWithWarning() {
        for status in [nil, makeStatus(eligibility: .unavailable)] {
            if let status {
                XCTAssertFalse(status.isAvailable)
                XCTAssertFalse(status.hasAvailablePass)
            }
            let you = SettingsEmergencyPassPresentation(status: status)
            XCTAssertEqual(you.shortValue, "Unavailable")
            XCTAssertFalse(you.checkOK)
            XCTAssertEqual(you.checkLabel, "Emergency Pass · Protection state unavailable")
            XCTAssertEqual(you.actionDetail, "Protection state unavailable")
            XCTAssertEqual(you.actionTrailing, "Details")

            let sheet = EmergencyPassSheetTiles(status: status)
            XCTAssertEqual(sheet.countValue, "0")
            XCTAssertEqual(sheet.countLabel, "passes left this week")
            XCTAssertFalse(sheet.isHighlighted)
            XCTAssertEqual(sheet.nextPassValue, "—")
        }
    }

    func testCoolingDownShowsNextDateAndZeroRemaining() {
        let next = now.addingTimeInterval(6 * 86_400)
        let status = makeStatus(eligibility: .coolingDown(remaining: 6 * 86_400), nextAvailableAt: next)
        XCTAssertFalse(status.isAvailable)
        XCTAssertFalse(status.hasAvailablePass)

        let expectedDay = next.formatted(.dateTime.month(.abbreviated).day())
        let you = SettingsEmergencyPassPresentation(status: status)
        XCTAssertEqual(you.shortValue, "Next \(expectedDay)")
        XCTAssertFalse(you.checkOK)
        XCTAssertTrue(you.checkLabel.hasPrefix("Emergency Pass · Next pass:"))
        XCTAssertEqual(you.actionTrailing, "Details")

        let sheet = EmergencyPassSheetTiles(status: status)
        XCTAssertEqual(sheet.countValue, "0")
        XCTAssertEqual(sheet.countLabel, "passes left this week")
        XCTAssertFalse(sheet.isHighlighted)
        XCTAssertEqual(sheet.nextPassValue, expectedDay)
    }

    func testRecoveringAndPendingApplicationNeverClaimAvailable() {
        let next = now.addingTimeInterval(7 * 86_400)
        let until = now.addingTimeInterval(3600)
        let recovering = makeStatus(
            eligibility: .coolingDown(remaining: 7 * 86_400),
            recoveryRemaining: 3600,
            nextAvailableAt: next,
            recoveryUntil: until
        )
        XCTAssertFalse(recovering.hasAvailablePass)
        let recoveringYou = SettingsEmergencyPassPresentation(status: recovering)
        XCTAssertEqual(recoveringYou.shortValue, "Recovering")
        XCTAssertFalse(recoveringYou.checkOK)
        XCTAssertEqual(recoveringYou.actionTrailing, "Details")

        let pending = makeStatus(
            eligibility: .coolingDown(remaining: 7 * 86_400),
            recoveryRemaining: 3600,
            nextAvailableAt: next,
            recoveryUntil: until,
            recovery: pendingRecovery()
        )
        XCTAssertTrue(pending.needsApplication)
        XCTAssertFalse(pending.hasAvailablePass)
        let pendingYou = SettingsEmergencyPassPresentation(status: pending)
        XCTAssertEqual(pendingYou.shortValue, "Needs attention")
        XCTAssertFalse(pendingYou.checkOK)
        XCTAssertEqual(pendingYou.checkLabel, "Emergency Pass · Saved recovery needs to finish applying")
        XCTAssertEqual(pendingYou.actionTrailing, "Details")
    }

    func testDelayedBlockDomainShowsSuspendedDuringRecoveryAndNeverClaimsArmed() {
        let resumeAt = now.addingTimeInterval(3600)
        let staleArmed = FlintArmingHealth.DomainReport(
            enabled: 1, attempted: 1, armed: 1, failures: [], updatedAt: now,
            observedActivities: ["flint.db.m.1"]
        )
        let suspended = FlintArmingHealth.DomainReport(
            enabled: 1, attempted: 0, armed: 0, failures: [], updatedAt: now,
            suspendedUntil: resumeAt
        )
        let observation = FlintProtectionObservation(
            observedAt: now, trigger: .foreground, domains: ["delayedBlock": staleArmed]
        )
        let merged = SettingsDomainHealthPresentation.mergedHealth(
            observation: observation,
            armingHealth: FlintArmingHealth(domains: ["delayedBlock": suspended])
        )
        let report = merged.domains["delayedBlock"]!
        let row = SettingsDomainHealthPresentation(domain: "delayedBlock", report: report)
        XCTAssertEqual(
            row.text,
            "Delayed Block: suspended for recovery until \(FlintEmergencyPassStatus.dateText(resumeAt))"
        )
        XCTAssertEqual(row.style, .muted)
        XCTAssertFalse(row.text.contains("armed"))
        XCTAssertFalse(row.text.contains("flint.db"))

        let activeRow = SettingsDomainHealthPresentation(domain: "delayedBlock", report: staleArmed)
        XCTAssertEqual(activeRow.style, .check(ok: true))
        XCTAssertTrue(activeRow.text.hasPrefix("Delayed Block: 1 enabled · 1 attempted · 1 armed"))
    }
}

extension SettingsEmergencyPassPresentationTests {
    func testPassStatusTakesPriorityOverRegisteredLimitsAndHealthyBackground() {
        let until = now.addingTimeInterval(300)
        let active = makeStatus(eligibility: .coolingDown(remaining: 3600),
                                recoveryRemaining: 300, recoveryUntil: until)
        let paused = RuleRecoveryStatus(active, now: now)
        XCTAssertEqual(paused.deadline, until)
        XCTAssertEqual(paused.background(healthy: true, checked: true, stale: false), "Paused for recovery")
        XCTAssertEqual(paused.caption(.registered), "Paused for recovery")
        XCTAssertTrue(paused.caption(.needsAttention).contains("Needs attention"))
        XCTAssertEqual(paused.caption(.off), "Off")
        XCTAssertTrue(paused.headline(healthy: false).contains("Needs attention"))
        XCTAssertEqual(RuleRecoveryStatus(active, now: until), .unavailable)
        XCTAssertEqual(RuleRecoveryStatus(makeStatus(eligibility: .available)), .enforcing)
        XCTAssertEqual(RuleRecoveryStatus.enforcing.caption(.registered), "Registered with iOS")
    }

    func testPendingReleaseResumeAndMissingEvidenceNeverReportRunning() {
        for remaining in [0.0, 60.0] {
            let pending = makeStatus(eligibility: .coolingDown(remaining: 100),
                                     recoveryRemaining: remaining,
                                     recoveryUntil: now.addingTimeInterval(remaining), recovery: pendingRecovery())
            let status = RuleRecoveryStatus(pending, now: now)
            XCTAssertEqual(status, .applying)
            XCTAssertEqual(status.background(healthy: true, checked: true, stale: false), "Recovery pending")
            XCTAssertFalse(status.caption(.registered).contains("Registered"))
        }
        XCTAssertEqual(RuleRecoveryStatus(nil), .unavailable)
        XCTAssertEqual(RuleRecoveryStatus(makeStatus(eligibility: .unavailable)), .unavailable)
        XCTAssertEqual(RuleRecoveryStatus.unavailable.background(healthy: true, checked: true, stale: false), "Unavailable")
        XCTAssertEqual(RuleRecoveryStatus.enforcing.background(healthy: true, checked: true, stale: false), "Running")
    }

    func testHealthTimestampsCannotClaimFreshnessForCorruptOrFutureDates() {
        for bad in [now.addingTimeInterval(100), Date(timeIntervalSince1970: -1e25),
                    Date(timeIntervalSince1970: .nan), Date(timeIntervalSince1970: -.infinity)] {
            XCTAssertEqual(RuleRecoveryStatus.checkedLine(bad, now: now), "Check time unavailable")
        }
        XCTAssertEqual(RuleRecoveryStatus.checkedLine(now.addingTimeInterval(-65), now: now), "Checked a minute ago")
        XCTAssertEqual(RuleRecoveryStatus.checkedLine(nil, now: now), "Never checked")
    }
}
