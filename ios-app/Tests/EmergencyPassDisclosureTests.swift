import XCTest
import FlintCore
@testable import Flint

final class EmergencyPassDisclosureTests: XCTestCase {
    func testPINRecoveryDisclosuresNeverIncludePrivateNames() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let session = FlintActiveSession(name: "private session name", startedAt: now,
            endsAt: now.addingTimeInterval(1800), breakLevel: .hardcore, monitorName: "session")
        let rule = FlintPassCommitment(id: "private-id", name: "private rule name", kind: .sleep,
            naturalStart: now, naturalEnd: now.addingTimeInterval(3600),
            storeName: "flint.private-id", activityName: "private-activity", tier: .harder)
        let sessionLine = EmergencyPassDisclosure.session(session, redacted: true)
        let ruleLine = EmergencyPassDisclosure.rule(rule, redacted: true)
        XCTAssertTrue(sessionLine.contains("Hardcore"))
        XCTAssertTrue(ruleLine.contains("Harder"))
        for line in [sessionLine, ruleLine] {
            XCTAssertFalse(line.contains("private"))
            XCTAssertFalse(line.contains("Sleep"))
        }
        XCTAssertEqual(EmergencyPassDisclosure.session(session, redacted: false), session.name)
        XCTAssertTrue(EmergencyPassDisclosure.rule(rule, redacted: false).contains(rule.name))
    }

    func testPINPassDisclosureUsesLogicalEndAfterWallClockJump() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let now = start.addingTimeInterval(86400)
        let session = FlintActiveSession(name: "private session", startedAt: start,
            endsAt: start.addingTimeInterval(1800), breakLevel: .hardcore, monitorName: "session",
            monotonicStart: 100, bootSessionID: "boot")
        let clock = FlintClock(now: { now }, monotonic: { 160 }, bootSessionID: { "boot" }, calendar: { .current })
        let expected = FlintEmergencyPassStatus.dateText(now.addingTimeInterval(1740))
        XCTAssertEqual(EmergencyPassDisclosure.session(session, redacted: true, clock: clock), "Hardcore · \(expected)")
    }

    func testRuleDisclosureAdjustsEndTimeAfterSameBootWallClockShift() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let naturalEnd = start.addingTimeInterval(18 * 60)
        let observedRuleWall = start.addingTimeInterval(4 * 60)
        let checkpoint = FlintLedgerInstant(wall: observedRuleWall, monotonic: 10_240, bootID: "boot-a")
        let rule = FlintPassCommitment(
            id: "delayed-block", name: "Quiet hours", kind: .delayedBlock,
            naturalStart: start, naturalEnd: naturalEnd,
            storeName: "flint.db", activityName: "flint.db.m.1",
            tier: .hardcore, trustedRuleTime: checkpoint
        )

        // +1h same-boot wall shift: 14m remaining projects from shifted wall, never stale pre-shift end.
        let shiftedWall = observedRuleWall.addingTimeInterval(3600)
        let shiftedClock = FlintClock(
            now: { shiftedWall }, monotonic: { 10_240 }, bootSessionID: { "boot-a" }, calendar: { .current }
        )
        let expectedAdjusted = FlintEmergencyPassStatus.dateText(shiftedWall.addingTimeInterval(14 * 60))
        let unredacted = EmergencyPassDisclosure.rule(rule, redacted: false, clock: shiftedClock)
        XCTAssertEqual(unredacted, "Quiet hours · ends about \(expectedAdjusted)")
        XCTAssertFalse(unredacted.contains(FlintEmergencyPassStatus.dateText(naturalEnd)))

        let redacted = EmergencyPassDisclosure.rule(rule, redacted: true, clock: shiftedClock)
        XCTAssertEqual(redacted, "Hardcore · ends about \(expectedAdjusted)")
        XCTAssertFalse(redacted.contains("Quiet hours"))
        XCTAssertFalse(redacted.contains("flint.db"))

        // If elapsed monotonic time passes naturalEnd under a shifted clock, do not claim confirmed end.
        let elapsedClock = FlintClock(
            now: { shiftedWall.addingTimeInterval(15 * 60) },
            monotonic: { 10_240 + 15 * 60 },
            bootSessionID: { "boot-a" },
            calendar: { .current }
        )
        XCTAssertEqual(
            EmergencyPassDisclosure.rule(rule, redacted: false, clock: elapsedClock),
            "Quiet hours · end time passed (refresh to confirm)"
        )

        // Unshifted clock keeps the canonical endpoint wording.
        let normalClock = FlintClock(
            now: { observedRuleWall }, monotonic: { 10_240 }, bootSessionID: { "boot-a" }, calendar: { .current }
        )
        XCTAssertEqual(
            EmergencyPassDisclosure.rule(rule, redacted: false, clock: normalClock),
            "Quiet hours · ends \(FlintEmergencyPassStatus.dateText(naturalEnd))"
        )
    }
}
