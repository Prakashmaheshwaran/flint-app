import XCTest
@testable import FlintCore

/// iOS 27 denies `kern.bootsessionuuid`, so `FlintClock.readBootSessionID()` falls back to the
/// wall-clock-derived `boottime:` identity. A clock change moves that identity, so it must not be
/// read as a reboot that silently resets anchors; the anomaly it produces is still reported
/// (ADR-012 §9 "never silent"), while `elapsed` keeps trusting non-decreasing monotonic time
/// across the shift until monotonic resets.
final class FlintBootIdentityVerdictTests: XCTestCase {
    private let wall = Date(timeIntervalSince1970: 1_800_000_000)
    private let monotonicStart: TimeInterval = 50_000

    private func verdict(secondsElapsed: TimeInterval, wallDelta: TimeInterval,
                         anchoredBoot: String?, currentBoot: String?) -> FlintTimeIntegrity.Verdict {
        FlintTimeIntegrity.verdict(
            wallStart: wall,
            monotonicStart: monotonicStart,
            bootSessionID: anchoredBoot,
            now: wall.addingTimeInterval(wallDelta),
            monotonicNow: monotonicStart + secondsElapsed,
            currentBootSessionID: currentBoot)
    }

    /// Two real boot session ids that differ prove a reboot: nothing is claimed about skew.
    func testChangedRealBootSessionIsUnverifiable() {
        XCTAssertEqual(verdict(secondsElapsed: 600, wallDelta: 600, anchoredBoot: "boot-a", currentBoot: "boot-b"),
            .unverifiable)
        XCTAssertEqual(verdict(secondsElapsed: 20, wallDelta: 3_620, anchoredBoot: "boot-a", currentBoot: "boot-b"),
            .unverifiable, "a forward skew after a real reboot is not relabelled as a clock change")
    }

    /// A matching real boot session keeps reporting both skew directions, as before.
    func testMatchingRealBootSessionReportsSkew() {
        XCTAssertEqual(verdict(secondsElapsed: 20, wallDelta: 3_620, anchoredBoot: "boot-a", currentBoot: "boot-a"),
            .wallAhead(seconds: 3_600))
        XCTAssertEqual(verdict(secondsElapsed: 600, wallDelta: 240, anchoredBoot: "boot-a", currentBoot: "boot-a"),
            .wallBehind(seconds: 360))
    }

    /// A matching fallback identity still anchors monotonic time, so a skew is attributable.
    func testMatchingFallbackIdentityReportsSkew() {
        XCTAssertEqual(verdict(secondsElapsed: 20, wallDelta: 3_620,
            anchoredBoot: "boottime:700", currentBoot: "boottime:700"), .wallAhead(seconds: 3_600))
        XCTAssertEqual(verdict(secondsElapsed: 600, wallDelta: 240,
            anchoredBoot: "boottime:700", currentBoot: "boottime:700"), .wallBehind(seconds: 360))
    }

    /// A moved wall clock changes the fallback identity without rebooting. Wall time can only
    /// move backwards across a clock change, never across a reboot, so that direction is still
    /// reported instead of silently becoming `.unverifiable`.
    func testMovedFallbackIdentityStillReportsABackwardClockChange() {
        XCTAssertEqual(verdict(secondsElapsed: 600, wallDelta: 240,
            anchoredBoot: "boottime:1000", currentBoot: "boottime:640"), .wallBehind(seconds: 360),
            "a wall clock moved back must never be reported as merely unverifiable")
    }

    /// A forward skew under a moved fallback identity is a possible clock change. It is reported
    /// rather than turned into a silent `.unverifiable`; the moved identity alone never resets an
    /// anchor, because `elapsed` keeps trusting non-decreasing monotonic time across the shift.
    func testMovedFallbackIdentityStillReportsAForwardClockChange() {
        XCTAssertEqual(verdict(secondsElapsed: 20, wallDelta: 3_620,
            anchoredBoot: "boottime:1000", currentBoot: "boottime:4600"), .wallAhead(seconds: 3_600),
            "a moved wall clock must be reported, not silently downgraded")
    }

    /// A real id on one side and the fallback on the other leaves the boot genuinely unknown, so
    /// a forward skew could still be an undetected reboot. A backward skew cannot be one.
    func testMixedIdentityOnlyLeavesAForwardSkewUnattributable() {
        XCTAssertEqual(verdict(secondsElapsed: 20, wallDelta: 3_620, anchoredBoot: "boot-a", currentBoot: "boottime:4600"),
            .unverifiable)
        XCTAssertEqual(verdict(secondsElapsed: 600, wallDelta: 240, anchoredBoot: "boot-a", currentBoot: "boottime:240"),
            .wallBehind(seconds: 360), "a reboot can never move the wall clock backward")
    }

    /// With no identity at all, a forward skew may be a reboot, but a backward one is still only
    /// a clock change: monotonic time already proves the process never restarted.
    func testAbsentIdentityOnlyReportsABackwardSkew() {
        XCTAssertEqual(verdict(secondsElapsed: 20, wallDelta: 3_620, anchoredBoot: nil, currentBoot: nil),
            .unverifiable)
        XCTAssertEqual(verdict(secondsElapsed: 600, wallDelta: 240, anchoredBoot: nil, currentBoot: nil),
            .wallBehind(seconds: 360))
    }

    /// Sessions anchored under the iOS 27 `boottime:` fallback keep trusting monotonic elapsed time
    /// when the wall clock jumps (which shifts `boottime:`) and monotonic time has not reset —
    /// preventing a forward jump from terminating an active session early while still never adding
    /// remaining time. A monotonic reset (real reboot) or a real/mixed boot id change still
    /// refuses `elapsed` so the bounded reboot fallback runs.
    func testFallbackIdentityTrustsMonotonicAcrossClockShiftAndFailsClosedOnReboot() throws {
        let clock = FlintClock(now: { self.wall }, monotonic: { self.monotonicStart },
            bootSessionID: { "boottime:700" }, calendar: { Calendar(identifier: .gregorian) })
        let checkpoint = FlintSessionRemainingCheckpoint(remaining: 600, wall: wall,
            monotonic: monotonicStart, bootID: "boottime:700")
        XCTAssertEqual(checkpoint.elapsed(clock: clock), 0)

        let movedSameBoot = FlintClock(now: { self.wall.addingTimeInterval(7_500) },
            monotonic: { self.monotonicStart + 10 },
            bootSessionID: { "boottime:8200" }, calendar: { Calendar(identifier: .gregorian) })
        XCTAssertEqual(checkpoint.elapsed(clock: movedSameBoot), 10,
            "a shifted boottime: with non-decreasing monotonic time keeps monotonic elapsed")

        let rebooted = FlintClock(now: { self.wall.addingTimeInterval(200) },
            monotonic: { 10 },
            bootSessionID: { "boottime:900" }, calendar: { Calendar(identifier: .gregorian) })
        XCTAssertNil(checkpoint.elapsed(clock: rebooted),
            "a monotonic reset proves a reboot and must take the bounded reboot path")

        let mixed = FlintClock(now: { self.wall }, monotonic: { self.monotonicStart + 10 },
            bootSessionID: { "boot-real" }, calendar: { Calendar(identifier: .gregorian) })
        XCTAssertNil(checkpoint.elapsed(clock: mixed),
            "a mixed real/fallback boot id cannot assume the same boot")
    }

    /// Small NTP adjustments (±1s) shift the `boottime:` integer without crossing the
    /// discontinuity threshold, and backward wall jumps shift `boottime:` down; both keep
    /// trusting monotonic elapsed time on the same boot.
    func testFallbackIdentityHandlesNTPJitterAndBackwardWallJump() {
        let checkpoint = FlintSessionRemainingCheckpoint(remaining: 600, wall: wall,
            monotonic: monotonicStart, bootID: "boottime:1000")

        // NTP +1s and -1s jitter stay consistent and trust monotonic elapsed time.
        for jitter in [1.0, -1.0] {
            let boot = "boottime:\(1000 + Int(jitter))"
            XCTAssertEqual(verdict(secondsElapsed: 30, wallDelta: 30 + jitter,
                anchoredBoot: "boottime:1000", currentBoot: boot), .consistent)
            let jitterClock = FlintClock(now: { self.wall.addingTimeInterval(30 + jitter) },
                monotonic: { self.monotonicStart + 30 },
                bootSessionID: { boot }, calendar: { Calendar(identifier: .gregorian) })
            XCTAssertEqual(checkpoint.elapsed(clock: jitterClock), 30)
        }

        // Backward wall jump (-1h) shifts boottime: down, reports .wallBehind, and keeps monotonic elapsed.
        let backCheckpoint = FlintSessionRemainingCheckpoint(remaining: 600, wall: wall,
            monotonic: monotonicStart, bootID: "boottime:5000")
        XCTAssertEqual(verdict(secondsElapsed: 20, wallDelta: -3_580,
            anchoredBoot: "boottime:5000", currentBoot: "boottime:1400"), .wallBehind(seconds: 3_600))
        let backClock = FlintClock(now: { self.wall.addingTimeInterval(-3_580) },
            monotonic: { self.monotonicStart + 20 },
            bootSessionID: { "boottime:1400" }, calendar: { Calendar(identifier: .gregorian) })
        XCTAssertEqual(backCheckpoint.elapsed(clock: backClock), 20)
    }

    func testSameBootCandidateRequiresCanonicalPositiveBoottimeIdentity() {
        XCTAssertTrue(FlintClock.isSameBootCandidate("boottime:1000", "boottime:4600"))
        XCTAssertTrue(FlintClock.isSameBootCandidate("boottime:1", "boottime:9223372036854775807"))
        XCTAssertTrue(FlintClock.isSameBootCandidate("boot-uuid-1", "boot-uuid-1"))
        XCTAssertFalse(FlintClock.isSameBootCandidate("boot-uuid-1", "boot-uuid-2"))
        XCTAssertFalse(FlintClock.isSameBootCandidate("boot-uuid-1", "boottime:1000"))

        for malformed in ["boottime:", "boottime:bad", "boottime:0", "boottime:-5", "boottime:0100", "boottime:10.5", "boottime:+10"] {
            XCTAssertFalse(FlintClock.isSameBootCandidate(malformed, "boottime:1000"), malformed)
            XCTAssertFalse(FlintClock.isSameBootCandidate("boottime:1000", malformed), malformed)
            XCTAssertFalse(FlintClock.isSameBootCandidate(malformed, malformed), malformed)
        }
    }
}
