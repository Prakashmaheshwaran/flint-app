import Foundation
import XCTest
@testable import FlintCore

private final class FaultInjectingDefaults: UserDefaults {
    var synchronizeSucceeds = true
    var blockedWriteKeys: Set<String> = []
    var blockedRemoveKeys: Set<String> = []

    override func set(_ value: Any?, forKey defaultName: String) {
        if blockedWriteKeys.contains(defaultName) { return }
        super.set(value, forKey: defaultName)
    }

    override func removeObject(forKey defaultName: String) {
        if blockedRemoveKeys.contains(defaultName) { return }
        super.removeObject(forKey: defaultName)
    }

    override func synchronize() -> Bool {
        guard synchronizeSucceeds else { return false }
        return super.synchronize()
    }
}

private final class MutableLockClock {
    var wall: Date
    var monotonic: TimeInterval
    var bootID: String?

    init(
        wall: Date = Date(timeIntervalSince1970: 1_750_000_000),
        monotonic: TimeInterval = 1_000,
        bootID: String? = "boot-session-A"
    ) {
        self.wall = wall
        self.monotonic = monotonic
        self.bootID = bootID
    }

    var clock: FlintClock {
        FlintClock(
            now: { self.wall },
            monotonic: { self.monotonic },
            bootSessionID: { self.bootID },
            calendar: { Calendar(identifier: .gregorian) }
        )
    }

    func advance(seconds: TimeInterval) {
        wall = wall.addingTimeInterval(seconds)
        monotonic += seconds
    }
}

final class FlintAppLockSecurityTests: XCTestCase {
    private func makeIsolatedSuite() throws -> (suite: String, defaults: UserDefaults, store: FlintGroupStore) {
        let suite = "FlintAppLockSecurityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))
        return (suite, defaults, store)
    }

    // MARK: - P1-1 Fail-Closed PIN Storage & Atomic Records

    @MainActor
    func testNilStoreFailsClosedAndRefusesAllOperations() {
        let clock = MutableLockClock()
        let lock = FlintAppLock(store: nil, clock: clock.clock)
        XCTAssertEqual(lock.state.pinStatus, .unavailable)
        XCTAssertTrue(lock.isLocked)
        XCTAssertTrue(lock.state.isProtected)
        XCTAssertFalse(lock.pinIsSet)

        lock.transition(to: .active)
        XCTAssertEqual(lock.state.pinStatus, .unavailable)
        XCTAssertTrue(lock.isLocked)
        XCTAssertTrue(lock.state.isProtected)
        XCTAssertFalse(lock.unlock(with: "2468"))
        XCTAssertFalse(lock.authorizePINChange(currentPIN: "2468"))
        XCTAssertFalse(lock.savePIN("2468"))
        XCTAssertFalse(lock.removePIN(currentPIN: "2468"))
        XCTAssertEqual(lock.state.pinStatus, .unavailable)
        XCTAssertTrue(lock.state.isProtected)
    }

    @MainActor
    func testFreshEmptyStoreIsNotSetAndNotProtected() throws {
        let (_, _, store) = try makeIsolatedSuite()
        let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
        XCTAssertEqual(lock.state.pinStatus, .notSet)
        XCTAssertFalse(lock.pinIsSet)
        XCTAssertFalse(lock.isLocked)
        XCTAssertFalse(lock.state.isProtected)
    }

    @MainActor
    func testPartialOrCorruptLegacyPINKeysFailClosed() throws {
        // Hash without salt
        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            defaults.set(FlintPIN.hash("2468", salt: "s"), forKey: "flint.pin.hash")
            let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertTrue(lock.isLocked)
            XCTAssertTrue(lock.state.isProtected)
            XCTAssertFalse(lock.savePIN("1357"))
        }

        // Salt without hash
        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            defaults.set("orphan-salt", forKey: "flint.pin.salt")
            let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertTrue(lock.isLocked)
            XCTAssertTrue(lock.state.isProtected)
            XCTAssertFalse(lock.savePIN("1357"))
        }

        // Truncated/invalid legacy hash with salt
        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            defaults.set("not-a-64-hex-hash", forKey: "flint.pin.hash")
            defaults.set("some-salt", forKey: "flint.pin.salt")
            let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertTrue(lock.isLocked)
            XCTAssertTrue(lock.state.isProtected)
        }

        // Wrong value type on legacy keys
        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            defaults.set(12345, forKey: "flint.pin.hash")
            defaults.set("some-salt", forKey: "flint.pin.salt")
            let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertTrue(lock.state.isProtected)
        }
    }

    @MainActor
    func testCorruptAtomicRecordFailsClosedAndCannotBeOverwritten() throws {
        let (_, defaults, store) = try makeIsolatedSuite()
        defaults.set(Data("corrupt-json".utf8), forKey: "flint.pin.record")
        let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
        lock.transition(to: .active)
        XCTAssertEqual(lock.state.pinStatus, .unavailable)
        XCTAssertTrue(lock.isLocked)
        XCTAssertTrue(lock.state.isProtected)
        XCTAssertFalse(lock.savePIN("2468"))
        XCTAssertFalse(lock.unlock(with: "2468"))
        XCTAssertFalse(lock.authorizePINChange(currentPIN: "2468"))
        XCTAssertFalse(lock.removePIN(currentPIN: "2468"))
        XCTAssertEqual(defaults.data(forKey: "flint.pin.record"), Data("corrupt-json".utf8))
    }

    @MainActor
    func testMidSessionCorruptionLocksImmediatelyAndRecoveryStaysLocked() throws {
        let (_, defaults, store) = try makeIsolatedSuite()
        let clock = MutableLockClock()
        XCTAssertTrue(FlintPIN.set("2468", store))
        let savedBlob = try XCTUnwrap(defaults.data(forKey: "flint.pin.record"))

        let lock = FlintAppLock(store: store, clock: clock.clock)
        lock.transition(to: .active)
        XCTAssertTrue(lock.unlock(with: "2468"))
        XCTAssertTrue(lock.authorizePINChange(currentPIN: "2468"))
        XCTAssertFalse(lock.isLocked)

        // Simulate storage fault mid-session
        defaults.set(Data("broken".utf8), forKey: "flint.pin.record")
        lock.refresh()
        XCTAssertEqual(lock.state.pinStatus, .unavailable)
        XCTAssertTrue(lock.isLocked)
        XCTAssertTrue(lock.state.isProtected)
        XCTAssertFalse(lock.savePIN("1357"))

        // Restore valid record: must stay locked and require PIN again (AL-07)
        defaults.set(savedBlob, forKey: "flint.pin.record")
        lock.refresh()
        XCTAssertEqual(lock.state.pinStatus, .set)
        XCTAssertTrue(lock.isLocked)
        XCTAssertTrue(lock.state.isProtected)
        XCTAssertFalse(lock.savePIN("1357"))
        XCTAssertTrue(lock.unlock(with: "2468"))
        XCTAssertFalse(lock.isLocked)
    }

    @MainActor
    func testRecoveryFromUnavailableToNotSetDismissesGate() throws {
        let (_, defaults, store) = try makeIsolatedSuite()
        defaults.set(Data("broken".utf8), forKey: "flint.pin.record")
        let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
        lock.transition(to: .active)
        XCTAssertEqual(lock.state.pinStatus, .unavailable)
        XCTAssertTrue(lock.state.isProtected)

        defaults.removeObject(forKey: "flint.pin.record")
        lock.refresh()
        XCTAssertEqual(lock.state.pinStatus, .notSet)
        XCTAssertFalse(lock.isLocked)
        XCTAssertFalse(lock.state.isProtected)
    }

    func testLegacySplitKeysUpgradeAtomicallyToPBKDF2V2AndCleanLegacyKeys() throws {
        let (_, defaults, store) = try makeIsolatedSuite()
        let legacySalt = "legacy-upgrade-salt"
        defaults.set(FlintPIN.hash("1234567", salt: legacySalt), forKey: "flint.pin.hash")
        defaults.set(legacySalt, forKey: "flint.pin.salt")

        // Reads raw legacy v1 pair
        if case let .set(record) = store.pinStorageState() {
            XCTAssertEqual(record.version, 1)
            XCTAssertEqual(record.algorithm, .sha256Salted)
        } else {
            XCTFail("Expected legacy split keys to load as .set")
        }
        XCTAssertTrue(FlintPIN.verify("1234567", store))
        XCTAssertFalse(FlintPIN.verify("123456", store))

        // Saving a new PIN writes atomic v2 PBKDF2 record and removes legacy split keys
        XCTAssertTrue(FlintPIN.set("2468", store))
        XCTAssertNotNil(defaults.data(forKey: "flint.pin.record"))
        XCTAssertNil(defaults.object(forKey: "flint.pin.hash"))
        XCTAssertNil(defaults.object(forKey: "flint.pin.salt"))
        if case let .set(upgraded) = store.pinStorageState() {
            XCTAssertEqual(upgraded.version, FlintPINRecord.currentVersion)
            XCTAssertEqual(upgraded.algorithm, .pbkdf2SHA256)
            XCTAssertEqual(upgraded.iterations, FlintPINRecord.defaultPBKDF2Iterations)
        } else {
            XCTFail("Expected upgraded v2 atomic record")
        }
        XCTAssertTrue(FlintPIN.verify("2468", store))
        XCTAssertFalse(FlintPIN.verify("1234567", store))
    }

    // MARK: - P1-2 Constant-Time Comparison

    func testConstantTimeEqualityCoversMatchesMismatchesAndLengthDifferences() {
        XCTAssertTrue(FlintPIN.constantTimeEquals("", ""))
        XCTAssertTrue(FlintPIN.constantTimeEquals("abcdef0123456789", "abcdef0123456789"))
        XCTAssertFalse(FlintPIN.constantTimeEquals("abcdef0123456789", "Xbcdef0123456789"))
        XCTAssertFalse(FlintPIN.constantTimeEquals("abcdef0123456789", "abcdef012345678X"))
        XCTAssertFalse(FlintPIN.constantTimeEquals("abcdef", "abcde"))
        XCTAssertFalse(FlintPIN.constantTimeEquals("abcde", "abcdef"))
        XCTAssertFalse(FlintPIN.constantTimeEquals("", "a"))
        XCTAssertFalse(FlintPIN.constantTimeEquals("a", ""))
    }

    // MARK: - P1-2 Monotonic Progressive Lockout

    @MainActor
    func testProgressiveLockoutLadderAndResetOnValidPIN() throws {
        let (_, _, store) = try makeIsolatedSuite()
        let clock = MutableLockClock()
        XCTAssertTrue(FlintPIN.set("2468", store))
        let lock = FlintAppLock(store: store, clock: clock.clock)
        lock.transition(to: .active)

        // Attempts 1–4: no wait
        for attempt in 1...4 {
            XCTAssertFalse(lock.unlock(with: "0000"))
            XCTAssertEqual(lock.state.failedAttempts, attempt)
            XCTAssertEqual(lock.remainingLockout(), 0)
        }
        XCTAssertEqual(lock.state.attemptsBeforeLockout, 1)

        // Expected ladder: 5->30s, 6->60s, 7->300s, 8->900s, 9->1800s, 10->1800s cap
        let ladder: [(attempt: Int, cooldown: TimeInterval)] = [
            (5, 30), (6, 60), (7, 300), (8, 900), (9, 1_800), (10, 1_800)
        ]
        for step in ladder {
            XCTAssertFalse(lock.unlock(with: "0000"))
            XCTAssertEqual(lock.state.failedAttempts, step.attempt)
            XCTAssertEqual(lock.remainingLockout(), step.cooldown, accuracy: 0.001)

            // Even the correct PIN is refused while locked out, and does not increment failedAttempts
            clock.advance(seconds: step.cooldown - 1)
            XCTAssertEqual(lock.remainingLockout(), 1, accuracy: 0.001)
            XCTAssertFalse(lock.unlock(with: "2468"))
            XCTAssertFalse(lock.unlock(with: "0000"))
            XCTAssertEqual(lock.state.failedAttempts, step.attempt)

            // Advance past deadline
            clock.advance(seconds: 1)
            XCTAssertEqual(lock.remainingLockout(), 0, accuracy: 0.001)
        }

        // Valid PIN after expiry unlocks and resets failed attempts & persisted lockout
        XCTAssertTrue(lock.unlock(with: "2468"))
        XCTAssertFalse(lock.isLocked)
        XCTAssertEqual(lock.state.failedAttempts, 0)
        XCTAssertEqual(lock.remainingLockout(), 0)
        XCTAssertEqual(store.pinLockoutStorageState(), .absent)
    }

    @MainActor
    func testSharedCounterAcrossUnlockChangeAndRemoveFlows() throws {
        let (_, _, store) = try makeIsolatedSuite()
        let clock = MutableLockClock()
        XCTAssertTrue(FlintPIN.set("2468", store))
        let lock = FlintAppLock(store: store, clock: clock.clock)
        lock.transition(to: .active)
        XCTAssertTrue(lock.unlock(with: "2468"))

        // 3 failures in authorizePINChange + 2 failures in removePIN = 5 -> 30s lockout
        for _ in 1...3 {
            XCTAssertFalse(lock.authorizePINChange(currentPIN: "9999"))
        }
        XCTAssertEqual(lock.state.failedAttempts, 3)
        XCTAssertEqual(lock.remainingLockout(), 0)

        XCTAssertFalse(lock.removePIN(currentPIN: "9999"))
        XCTAssertEqual(lock.state.failedAttempts, 4)
        XCTAssertEqual(lock.state.attemptsBeforeLockout, 1)
        XCTAssertEqual(lock.remainingLockout(), 0)

        XCTAssertFalse(lock.removePIN(currentPIN: "9999"))
        XCTAssertEqual(lock.state.failedAttempts, 5)
        XCTAssertEqual(lock.remainingLockout(), 30, accuracy: 0.001)

        // All three paths refuse the correct PIN during active lockout
        XCTAssertFalse(lock.authorizePINChange(currentPIN: "2468"))
        XCTAssertFalse(lock.removePIN(currentPIN: "2468"))
        lock.transition(to: .background)
        lock.transition(to: .active)
        XCTAssertTrue(lock.isLocked)
        XCTAssertFalse(lock.unlock(with: "2468"))

        // After 30s monotonic elapsed, unlock succeeds
        clock.advance(seconds: 30)
        XCTAssertTrue(lock.unlock(with: "2468"))
        XCTAssertEqual(lock.state.failedAttempts, 0)
    }

    @MainActor
    func testWallClockJumpsCannotShortenOrBypassLockout() throws {
        let (_, _, store) = try makeIsolatedSuite()
        let clock = MutableLockClock(bootID: "boottime:1700000000")
        XCTAssertTrue(FlintPIN.set("2468", store))
        let lock = FlintAppLock(store: store, clock: clock.clock)
        lock.transition(to: .active)

        // Reach 5-minute (300s) lockout at attempt 7
        for _ in 1...5 { XCTAssertFalse(lock.unlock(with: "0000")) }
        clock.advance(seconds: 30)
        XCTAssertFalse(lock.unlock(with: "0000")) // attempt 6 (60s)
        clock.advance(seconds: 60)
        XCTAssertFalse(lock.unlock(with: "0000")) // attempt 7 (300s)
        XCTAssertEqual(lock.remainingLockout(), 300, accuracy: 0.001)

        // Jump wall clock +1 hour (and shift iOS 27 boottime fallback) with only +10s monotonic
        clock.wall = clock.wall.addingTimeInterval(3_600)
        clock.bootID = "boottime:1700003600"
        clock.monotonic += 10
        XCTAssertEqual(lock.remainingLockout(), 290, accuracy: 0.001)
        XCTAssertFalse(lock.unlock(with: "2468"))
        XCTAssertFalse(lock.state.lockoutReanchoredAfterReboot)

        // Jump wall clock -2 hours with +10s monotonic (total +20s monotonic)
        clock.wall = clock.wall.addingTimeInterval(-7_200)
        clock.bootID = "boottime:1699996400"
        clock.monotonic += 10
        XCTAssertEqual(lock.remainingLockout(), 280, accuracy: 0.001)
        XCTAssertFalse(lock.unlock(with: "2468"))
    }

    @MainActor
    func testRebootConservativelyReanchorsActiveLockoutAndDoesNotResurrectExpiredWait() throws {
        let (_, _, store) = try makeIsolatedSuite()
        let clock = MutableLockClock(bootID: "boot-uuid-A")
        XCTAssertTrue(FlintPIN.set("2468", store))
        let lock = FlintAppLock(store: store, clock: clock.clock)
        lock.transition(to: .active)

        // Trigger 300s lockout (attempt 7)
        for _ in 1...5 { XCTAssertFalse(lock.unlock(with: "0000")) }
        clock.advance(seconds: 30)
        XCTAssertFalse(lock.unlock(with: "0000"))
        clock.advance(seconds: 60)
        XCTAssertFalse(lock.unlock(with: "0000"))
        XCTAssertEqual(lock.remainingLockout(), 300, accuracy: 0.001)

        // Simulate device reboot after 100s into the 300s wait
        clock.monotonic = 15
        clock.wall = clock.wall.addingTimeInterval(100)
        clock.bootID = "boot-uuid-B"

        // Relaunch on new boot: conservatively re-anchors full 300s tier
        let relaunched = FlintAppLock(store: store, clock: clock.clock)
        relaunched.transition(to: .active)
        XCTAssertTrue(relaunched.state.lockoutReanchoredAfterReboot)
        XCTAssertEqual(relaunched.remainingLockout(), 300, accuracy: 0.001)
        XCTAssertFalse(relaunched.unlock(with: "2468"))

        clock.advance(seconds: 299)
        XCTAssertEqual(relaunched.remainingLockout(), 1, accuracy: 0.001)
        XCTAssertFalse(relaunched.unlock(with: "2468"))

        // Once expired and reconciled on boot B, a later reboot does NOT resurrect the wait
        clock.advance(seconds: 1)
        relaunched.reconcileLockout()
        XCTAssertEqual(relaunched.remainingLockout(), 0, accuracy: 0.001)
        XCTAssertEqual(relaunched.state.failedAttempts, 7)

        clock.monotonic = 5
        clock.bootID = "boot-uuid-C"
        let afterSecondReboot = FlintAppLock(store: store, clock: clock.clock)
        afterSecondReboot.transition(to: .active)
        XCTAssertEqual(afterSecondReboot.remainingLockout(), 0, accuracy: 0.001)
        XCTAssertEqual(afterSecondReboot.state.failedAttempts, 7)
        // Another wrong PIN still escalates to attempt 8 (900s)
        XCTAssertFalse(afterSecondReboot.unlock(with: "0000"))
        XCTAssertEqual(afterSecondReboot.state.failedAttempts, 8)
        XCTAssertEqual(afterSecondReboot.remainingLockout(), 900, accuracy: 0.001)
    }

    @MainActor
    func testLockoutPersistsAcrossRelaunchAndCorruptLockoutFailsConservatively() throws {
        let (_, defaults, store) = try makeIsolatedSuite()
        let clock = MutableLockClock()
        XCTAssertTrue(FlintPIN.set("2468", store))

        let first = FlintAppLock(store: store, clock: clock.clock)
        first.transition(to: .active)
        for _ in 1...5 { XCTAssertFalse(first.unlock(with: "0000")) }
        XCTAssertEqual(first.remainingLockout(), 30, accuracy: 0.001)

        // Relaunch 10 seconds later on same boot: 20s must remain
        clock.advance(seconds: 10)
        let relaunched = FlintAppLock(store: store, clock: clock.clock)
        relaunched.transition(to: .active)
        XCTAssertEqual(relaunched.state.failedAttempts, 5)
        XCTAssertEqual(relaunched.remainingLockout(), 20, accuracy: 0.001)
        XCTAssertFalse(relaunched.unlock(with: "2468"))

        // Tampering with persisted lockout blob fails conservatively to 30m cap instead of resetting
        defaults.set(Data("tampered".utf8), forKey: "flint.pin.lockout")
        let tampered = FlintAppLock(store: store, clock: clock.clock)
        tampered.transition(to: .active)
        XCTAssertEqual(tampered.remainingLockout(), 1_800, accuracy: 0.001)
        XCTAssertFalse(tampered.unlock(with: "2468"))
    }

    @MainActor
    func testEmptyPINSubmissionsNeverIncrementAttemptsOrTriggerLockout() throws {
        let (_, _, store) = try makeIsolatedSuite()
        let clock = MutableLockClock()
        XCTAssertTrue(FlintPIN.set("2468", store))
        let lock = FlintAppLock(store: store, clock: clock.clock)
        lock.transition(to: .active)

        for _ in 1...4 { XCTAssertFalse(lock.unlock(with: "0000")) }
        XCTAssertEqual(lock.state.failedAttempts, 4)
        XCTAssertFalse(lock.unlock(with: ""))
        XCTAssertEqual(lock.state.failedAttempts, 4)
        XCTAssertEqual(lock.remainingLockout(), 0)

        XCTAssertTrue(lock.unlock(with: "2468"))
        for _ in 1...4 { XCTAssertFalse(lock.authorizePINChange(currentPIN: "0000")) }
        XCTAssertFalse(lock.authorizePINChange(currentPIN: ""))
        XCTAssertFalse(lock.removePIN(currentPIN: ""))
        XCTAssertEqual(lock.state.failedAttempts, 4)
        XCTAssertEqual(lock.remainingLockout(), 0)
    }

    // MARK: - Formatting & Transition-Only VoiceOver Announcements (PIN-U-05 / AL-11)

    func testLockoutDurationVisualAndSpokenFormatting() {
        XCTAssertEqual(FlintPINLockoutFormatting.visualCountdown(remaining: 0), "")
        XCTAssertEqual(FlintPINLockoutFormatting.spokenCountdown(remaining: 0), "")

        XCTAssertEqual(FlintPINLockoutFormatting.visualCountdown(remaining: 1), "Try again in 1s")
        XCTAssertEqual(FlintPINLockoutFormatting.spokenCountdown(remaining: 1), "Try again in 1 second")

        XCTAssertEqual(FlintPINLockoutFormatting.visualCountdown(remaining: 28), "Try again in 28s")
        XCTAssertEqual(FlintPINLockoutFormatting.spokenCountdown(remaining: 28), "Try again in 28 seconds")

        XCTAssertEqual(FlintPINLockoutFormatting.visualCountdown(remaining: 60), "Try again in 1m 00s")
        XCTAssertEqual(FlintPINLockoutFormatting.spokenCountdown(remaining: 60), "Try again in 1 minute")

        XCTAssertEqual(FlintPINLockoutFormatting.visualCountdown(remaining: 252), "Try again in 4m 12s")
        XCTAssertEqual(FlintPINLockoutFormatting.spokenCountdown(remaining: 252), "Try again in 4 minutes and 12 seconds")

        XCTAssertEqual(FlintPINLockoutFormatting.visualCountdown(remaining: 61), "Try again in 1m 01s")
        XCTAssertEqual(FlintPINLockoutFormatting.spokenCountdown(remaining: 61), "Try again in 1 minute and 1 second")
    }

    func testVoiceOverAnnouncementTrackerEmitsZeroPerSecondSpam() {
        var tracker = FlintPINAnnouncementTracker()

        // Attempts 1–3
        XCTAssertEqual(
            tracker.onFailedAttempt(remaining: 0, attemptsBeforeLockout: 2, includesRecoveryHint: true),
            "Incorrect PIN"
        )
        // Attempt 4 warning
        XCTAssertEqual(
            tracker.onFailedAttempt(remaining: 0, attemptsBeforeLockout: 1, includesRecoveryHint: true),
            "Incorrect PIN. 1 try left before a short wait."
        )
        // Attempt 5 -> 30s lockout
        XCTAssertEqual(
            tracker.onFailedAttempt(remaining: 30, attemptsBeforeLockout: 0, includesRecoveryHint: true),
            "Too many wrong PIN tries. Try again in 30 seconds. Emergency Pass and recovery is still available."
        )
        // Ticks 29..1 produce zero announcements
        for second in stride(from: 29, through: 1, by: -1) {
            XCTAssertNil(tracker.onTick(remaining: TimeInterval(second), includesRecoveryHint: true))
        }
        // Expiry produces one announcement
        XCTAssertEqual(
            tracker.onTick(remaining: 0, includesRecoveryHint: true),
            "You can try your PIN again."
        )
        // Subsequent 0 ticks produce nothing
        XCTAssertNil(tracker.onTick(remaining: 0, includesRecoveryHint: true))

        // Long wait (>= 2m): announces entry, one 60s milestone, and expiry — zero other ticks
        XCTAssertEqual(
            tracker.onFailedAttempt(remaining: 300, attemptsBeforeLockout: 0, includesRecoveryHint: false),
            "Too many wrong PIN tries. Try again in 5 minutes."
        )
        var tickAnnouncements: [Int: String] = [:]
        for second in stride(from: 299, through: 0, by: -1) {
            if let text = tracker.onTick(remaining: TimeInterval(second), includesRecoveryHint: false) {
                tickAnnouncements[second] = text
            }
        }
        XCTAssertEqual(tickAnnouncements.count, 2)
        XCTAssertEqual(tickAnnouncements[60], "1 minute remaining before you can try your PIN again.")
        XCTAssertEqual(tickAnnouncements[0], "You can try your PIN again.")
    }

    // MARK: - V2 Hardening Regressions (B1, B2, B4, Write-Failure Retention, Vectors & Fault Injection)

    private func makeFaultInjectingSuite() throws -> (suite: String, defaults: FaultInjectingDefaults, store: FlintGroupStore) {
        let suite = "FlintAppLockSecurityTests.Fault.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(FaultInjectingDefaults(suiteName: suite))
        addTeardownBlock {
            defaults.synchronizeSucceeds = true
            defaults.blockedWriteKeys = []
            defaults.blockedRemoveKeys = []
            defaults.removePersistentDomain(forName: suite)
        }
        let store = FlintGroupStore(projectionDefaults: defaults)
        return (suite, defaults, store)
    }

    @MainActor
    func testEmptyStringLegacyPINKeysFailClosed() throws {
        // Empty hash with non-empty salt
        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            defaults.set("", forKey: "flint.pin.hash")
            defaults.set("valid-salt", forKey: "flint.pin.salt")
            XCTAssertEqual(store.pinStorageState(), .unavailable)
            let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertTrue(lock.state.isProtected)
            XCTAssertFalse(lock.savePIN("2468"))
        }

        // Valid hash with empty salt
        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            defaults.set(FlintPIN.hash("2468", salt: ""), forKey: "flint.pin.hash")
            defaults.set("", forKey: "flint.pin.salt")
            XCTAssertEqual(store.pinStorageState(), .unavailable)
            let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertTrue(lock.state.isProtected)
            XCTAssertFalse(lock.unlock(with: "2468"))
        }

        // Both empty strings
        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            defaults.set("", forKey: "flint.pin.hash")
            defaults.set("", forKey: "flint.pin.salt")
            XCTAssertEqual(store.pinStorageState(), .unavailable)
            let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertTrue(lock.isLocked)
        }
    }

    @MainActor
    func testSynchronizeFailureFailsClosedAndPreservesLegacyKeysOnRollback() throws {
        let (_, defaults, store) = try makeFaultInjectingSuite()
        let legacySalt = "legacy-rollback-salt"
        let legacyHash = FlintPIN.hash("2468", salt: legacySalt)
        defaults.set(legacyHash, forKey: "flint.pin.hash")
        defaults.set(legacySalt, forKey: "flint.pin.salt")
        XCTAssertTrue(FlintPIN.verify("2468", store))

        // Read fails closed when synchronize() returns false
        defaults.synchronizeSucceeds = false
        XCTAssertEqual(store.pinStorageState(), .unavailable)
        let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
        lock.transition(to: .active)
        XCTAssertEqual(lock.state.pinStatus, .unavailable)
        XCTAssertTrue(lock.state.isProtected)

        // Failed atomic v2 write rolls back flint.pin.record and preserves legacy v1 keys
        XCTAssertFalse(FlintPIN.set("1357", store))
        defaults.synchronizeSucceeds = true
        XCTAssertNil(defaults.object(forKey: "flint.pin.record"))
        XCTAssertEqual(defaults.string(forKey: "flint.pin.hash"), legacyHash)
        XCTAssertEqual(defaults.string(forKey: "flint.pin.salt"), legacySalt)
        XCTAssertTrue(FlintPIN.verify("2468", store))
        XCTAssertFalse(FlintPIN.verify("1357", store))
    }

    func testPBKDF2VectorsSaltEntropyAndRecordValidationBounds() throws {
        // Known PBKDF2-HMAC-SHA256 reference vectors (verified against RFC / OpenSSL / Python hashlib)
        XCTAssertEqual(
            FlintPIN.pbkdf2Hash("password", salt: "salt", iterations: 1),
            "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"
        )
        XCTAssertEqual(
            FlintPIN.pbkdf2Hash("password", salt: "salt", iterations: 2),
            "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43"
        )
        XCTAssertEqual(
            FlintPIN.pbkdf2Hash("password", salt: "salt", iterations: 4_096),
            "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a"
        )
        XCTAssertEqual(
            FlintPIN.pbkdf2Hash("2468", salt: "0123456789abcdef0123456789abcdef", iterations: 100_000),
            "0648f26107b92087df57ea256f0e30e43fa8d06f1fda00b34b4f7d796bfe98e7"
        )
        XCTAssertNil(FlintPIN.pbkdf2Hash("2468", salt: "salt", iterations: 0))

        // 128-bit CSPRNG salt length (32 lowercase hex chars) and uniqueness across saves
        let (_, _, store) = try makeIsolatedSuite()
        var salts: Set<String> = []
        for _ in 0..<4 {
            XCTAssertTrue(FlintPIN.set("2468", store))
            guard case let .set(record) = store.pinStorageState() else {
                XCTFail("Expected saved v2 record")
                return
            }
            XCTAssertEqual(record.salt.utf8.count, 32)
            XCTAssertTrue(record.salt.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) })
            salts.insert(record.salt)
        }
        XCTAssertEqual(salts.count, 4)

        // FlintPINRecord validation bounds
        let validHash = String(repeating: "a", count: 64)
        XCTAssertTrue(FlintPINRecord(version: 2, algorithm: .pbkdf2SHA256, hash: validHash, salt: "s", iterations: 10_000).isValid)
        XCTAssertTrue(FlintPINRecord(version: 2, algorithm: .pbkdf2SHA256, hash: validHash, salt: "s", iterations: 1_000_000).isValid)
        XCTAssertFalse(FlintPINRecord(version: 2, algorithm: .pbkdf2SHA256, hash: validHash, salt: "s", iterations: 9_999).isValid)
        XCTAssertFalse(FlintPINRecord(version: 2, algorithm: .pbkdf2SHA256, hash: validHash, salt: "s", iterations: 1_000_001).isValid)
        XCTAssertFalse(FlintPINRecord(version: 2, algorithm: .pbkdf2SHA256, hash: validHash, salt: "s", iterations: nil).isValid)
        XCTAssertFalse(FlintPINRecord(version: 1, algorithm: .pbkdf2SHA256, hash: validHash, salt: "s", iterations: 100_000).isValid)
        XCTAssertFalse(FlintPINRecord(version: 3, algorithm: .pbkdf2SHA256, hash: validHash, salt: "s", iterations: 100_000).isValid)
        XCTAssertFalse(FlintPINRecord(version: 2, algorithm: .pbkdf2SHA256, hash: "short", salt: "s", iterations: 100_000).isValid)
        XCTAssertFalse(FlintPINRecord(version: 2, algorithm: .pbkdf2SHA256, hash: validHash, salt: "", iterations: 100_000).isValid)
        XCTAssertFalse(FlintPINRecord(version: 1, algorithm: .sha256Salted, hash: validHash, salt: "s", iterations: 100_000).isValid)
    }

    @MainActor
    func testRemovePINInvalidatesChangeAuthorizationAndSavePINRefusesActiveLockout() throws {
        // B1 regression: authorizePINChange -> 5 failed removePIN (30s lockout) -> savePIN must fail
        // and preserve active lockout without changing the PIN.
        let (_, _, store) = try makeIsolatedSuite()
        let clock = MutableLockClock()
        XCTAssertTrue(FlintPIN.set("2468", store))

        let lock = FlintAppLock(store: store, clock: clock.clock)
        lock.transition(to: .active)
        XCTAssertTrue(lock.unlock(with: "2468"))
        XCTAssertTrue(lock.authorizePINChange(currentPIN: "2468"))

        for attempt in 1...5 {
            XCTAssertFalse(lock.removePIN(currentPIN: "0000"))
            XCTAssertEqual(lock.state.failedAttempts, attempt)
        }
        XCTAssertEqual(lock.remainingLockout(), 30, accuracy: 0.001)

        XCTAssertFalse(lock.savePIN("1357"))
        XCTAssertEqual(lock.remainingLockout(), 30, accuracy: 0.001)
        XCTAssertEqual(lock.state.failedAttempts, 5)
        XCTAssertTrue(FlintPIN.verify("2468", store))
        XCTAssertFalse(FlintPIN.verify("1357", store))

        // Even after lockout expires, the earlier changeAuthorization remains invalidated
        clock.advance(seconds: 30)
        XCTAssertEqual(lock.remainingLockout(), 0, accuracy: 0.001)
        XCTAssertFalse(lock.savePIN("1357"))

        // Single failed removePIN before lockout also invalidates changeAuthorization
        XCTAssertTrue(lock.authorizePINChange(currentPIN: "2468"))
        XCTAssertFalse(lock.removePIN(currentPIN: "9999"))
        XCTAssertFalse(lock.savePIN("1357"))

        // Empty removePIN attempt also invalidates changeAuthorization
        XCTAssertTrue(lock.authorizePINChange(currentPIN: "2468"))
        XCTAssertFalse(lock.removePIN(currentPIN: ""))
        XCTAssertFalse(lock.savePIN("1357"))
    }

    @MainActor
    func testLockoutStateValidationRejectsNegativeMonotonicOversizedCooldownAndMalformedAnchors() throws {
        let nowWall = Date(timeIntervalSince1970: 1_750_000_000)

        // Negative monotonic anchor must be invalid and fail conservatively to 30m cap (not instant 0s bypass)
        let negativeMonotonic = FlintPINLockoutState(
            failedAttempts: 9,
            cooldownSeconds: 1_800,
            anchor: FlintLedgerInstant(wall: nowWall, monotonic: -10_000, bootID: "boot-A")
        )
        XCTAssertFalse(negativeMonotonic.isValid)

        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            let clock = MutableLockClock(wall: nowWall, monotonic: 1_000, bootID: "boot-A")
            XCTAssertTrue(FlintPIN.set("2468", store))
            defaults.set(try JSONEncoder().encode(negativeMonotonic), forKey: "flint.pin.lockout")
            XCTAssertEqual(store.pinLockoutStorageState(), .unavailable)

            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.remainingLockout(), FlintPINLockoutPolicy.maxTierCooldown, accuracy: 0.001)
            XCTAssertFalse(lock.unlock(with: "2468"))
        }

        // Oversized cooldownSeconds must be invalid and fail conservatively to 30m cap (not permanent brick)
        let oversizedCooldown = FlintPINLockoutState(
            failedAttempts: 9,
            cooldownSeconds: 1_000_000_000,
            anchor: FlintLedgerInstant(wall: nowWall, monotonic: 1_000, bootID: "boot-A")
        )
        XCTAssertFalse(oversizedCooldown.isValid)

        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            let clock = MutableLockClock(wall: nowWall, monotonic: 1_000, bootID: "boot-A")
            XCTAssertTrue(FlintPIN.set("2468", store))
            defaults.set(try JSONEncoder().encode(oversizedCooldown), forKey: "flint.pin.lockout")
            XCTAssertEqual(store.pinLockoutStorageState(), .unavailable)

            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.remainingLockout(), FlintPINLockoutPolicy.maxTierCooldown, accuracy: 0.001)
            clock.advance(seconds: FlintPINLockoutPolicy.maxTierCooldown)
            XCTAssertEqual(lock.remainingLockout(), 0, accuracy: 0.001)
            XCTAssertTrue(lock.unlock(with: "2468"))
        }

        // Additional boundary checks
        let validAnchor = FlintLedgerInstant(wall: nowWall, monotonic: 0, bootID: nil)
        XCTAssertTrue(FlintPINLockoutState(failedAttempts: 9, cooldownSeconds: 1_800, anchor: validAnchor).isValid)
        XCTAssertFalse(FlintPINLockoutState(failedAttempts: 4, cooldownSeconds: 30, anchor: validAnchor).isValid)
        XCTAssertFalse(FlintPINLockoutState(failedAttempts: 5, cooldownSeconds: 30, anchor: nil).isValid)
        XCTAssertFalse(FlintPINLockoutState(failedAttempts: 5, cooldownSeconds: .nan, anchor: validAnchor).isValid)
        XCTAssertFalse(FlintPINLockoutState(failedAttempts: 5, cooldownSeconds: .infinity, anchor: validAnchor).isValid)
        XCTAssertFalse(FlintPINLockoutState(
            failedAttempts: 5,
            cooldownSeconds: 30,
            anchor: FlintLedgerInstant(wall: nowWall, monotonic: .infinity, bootID: "boot-A")
        ).isValid)
        XCTAssertFalse(FlintPINLockoutState(
            failedAttempts: 5,
            cooldownSeconds: 30,
            anchor: FlintLedgerInstant(wall: nowWall, monotonic: 100, bootID: "")
        ).isValid)
        XCTAssertFalse(FlintPINLockoutState(
            failedAttempts: 5,
            cooldownSeconds: 30,
            anchor: FlintLedgerInstant(wall: nowWall, monotonic: 100, bootID: "boottime:notanumber")
        ).isValid)
        XCTAssertFalse(FlintPINLockoutState(version: 99, failedAttempts: 0, cooldownSeconds: 0, anchor: nil).isValid)
    }

    @MainActor
    func testWriteFailureRetainsInMemoryLockoutWithoutExtendingCorruptOrRebootWait() throws {
        // 1. Corrupt lockout + blocked lockout write must not reset 30m cap on every refresh()
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock(monotonic: 1_000, bootID: "boot-A")
            XCTAssertTrue(FlintPIN.set("2468", store))
            defaults.set(Data("corrupt".utf8), forKey: "flint.pin.lockout")
            defaults.blockedWriteKeys = ["flint.pin.lockout"]

            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.remainingLockout(), 1_800, accuracy: 0.001)

            clock.advance(seconds: 100)
            lock.refresh()
            XCTAssertEqual(lock.remainingLockout(), 1_700, accuracy: 0.001)
            XCTAssertFalse(lock.unlock(with: "2468"))
        }

        // 2. Reboot re-anchor + blocked lockout write must preserve boot-B anchor across refresh()
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock(monotonic: 1_000, bootID: "boot-A")
            XCTAssertTrue(FlintPIN.set("2468", store))

            let first = FlintAppLock(store: store, clock: clock.clock)
            first.transition(to: .active)
            for _ in 1...5 { XCTAssertFalse(first.unlock(with: "0000")) }
            XCTAssertEqual(first.remainingLockout(), 30, accuracy: 0.001)

            // Reboot to boot-B with lockout persistence blocked
            clock.monotonic = 50
            clock.bootID = "boot-B"
            defaults.blockedWriteKeys = ["flint.pin.lockout"]

            let relaunched = FlintAppLock(store: store, clock: clock.clock)
            relaunched.transition(to: .active)
            XCTAssertTrue(relaunched.state.lockoutReanchoredAfterReboot)
            XCTAssertEqual(relaunched.remainingLockout(), 30, accuracy: 0.001)

            clock.advance(seconds: 10)
            relaunched.refresh()
            XCTAssertEqual(relaunched.remainingLockout(), 20, accuracy: 0.001)
            XCTAssertFalse(relaunched.unlock(with: "2468"))
        }

        // 3. Failed attempt write failure retains stricter in-memory lockout on refresh()
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock(monotonic: 1_000, bootID: "boot-A")
            XCTAssertTrue(FlintPIN.set("2468", store))

            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            for _ in 1...4 { XCTAssertFalse(lock.unlock(with: "0000")) }
            defaults.blockedWriteKeys = ["flint.pin.lockout"]

            XCTAssertFalse(lock.unlock(with: "0000"))
            XCTAssertEqual(lock.state.failedAttempts, 5)
            XCTAssertEqual(lock.remainingLockout(), 30, accuracy: 0.001)

            clock.advance(seconds: 10)
            lock.refresh()
            XCTAssertEqual(lock.state.failedAttempts, 5)
            XCTAssertEqual(lock.remainingLockout(), 20, accuracy: 0.001)
            XCTAssertFalse(lock.unlock(with: "2468"))
        }
    }

    @MainActor
    func testAuthOutcomeDistinguishesUnavailableAndClearFailureFromWrongPIN() throws {
        // Mid-session corruption reports .unavailable (never .wrongPIN)
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock()
            XCTAssertTrue(FlintPIN.set("2468", store))
            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)

            defaults.set(Data("broken".utf8), forKey: "flint.pin.record")
            XCTAssertEqual(lock.unlockResult(with: "2468"), .unavailable)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertEqual(lock.state.failedAttempts, 0)
        }

        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock()
            XCTAssertTrue(FlintPIN.set("2468", store))
            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.unlockResult(with: "2468"), .succeeded)

            defaults.set(Data("broken".utf8), forKey: "flint.pin.record")
            XCTAssertEqual(lock.authorizePINChangeResult(currentPIN: "2468"), .unavailable)
            XCTAssertEqual(lock.removePINResult(currentPIN: "2468"), .unavailable)
            XCTAssertEqual(lock.state.failedAttempts, 0)
        }

        // Valid PIN on removePIN with clear failure reports .storageWriteFailed (never .wrongPIN)
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock()
            XCTAssertTrue(FlintPIN.set("2468", store))
            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.unlockResult(with: "2468"), .succeeded)

            defaults.blockedRemoveKeys = ["flint.pin.record"]
            XCTAssertEqual(lock.removePINResult(currentPIN: "2468"), .storageWriteFailed)
            XCTAssertEqual(lock.state.pinStatus, .set)
            XCTAssertEqual(lock.state.failedAttempts, 0)
            XCTAssertTrue(FlintPIN.verify("2468", store))
        }
    }

    @MainActor
    func testReconcileClearsExpiredLockoutOnReopenAndInactiveExpiryEmitsAnnouncement() throws {
        let (_, _, store) = try makeIsolatedSuite()
        let clock = MutableLockClock()
        XCTAssertTrue(FlintPIN.set("2468", store))
        let lock = FlintAppLock(store: store, clock: clock.clock)
        lock.transition(to: .active)
        XCTAssertTrue(lock.unlock(with: "2468"))

        // Trigger 30s lockout while PIN sheet is open, then simulate closing sheet and waiting 35s
        for _ in 1...5 { XCTAssertFalse(lock.authorizePINChange(currentPIN: "0000")) }
        XCTAssertEqual(lock.state.lockoutCooldownSeconds, 30, accuracy: 0.001)
        clock.advance(seconds: 35)
        // Before reconcile, cached lockoutCooldownSeconds is still 30 while remaining is 0
        XCTAssertEqual(lock.state.lockoutCooldownSeconds, 30, accuracy: 0.001)
        XCTAssertEqual(lock.remainingLockout(), 0, accuracy: 0.001)

        // Simulating view .onAppear: reconcileLockout() clears cached cooldown before tracker.sync
        lock.reconcileLockout()
        XCTAssertEqual(lock.state.lockoutCooldownSeconds, 0, accuracy: 0.001)
        var reopenTracker = FlintPINAnnouncementTracker()
        reopenTracker.sync(remaining: lock.remainingLockout())
        XCTAssertFalse(reopenTracker.wasLockedOut)
        XCTAssertNil(reopenTracker.onTick(remaining: 0, includesRecoveryHint: false))

        // Trigger next tier (60s) and expire while scene is .inactive
        XCTAssertFalse(lock.authorizePINChange(currentPIN: "0000"))
        XCTAssertEqual(lock.state.failedAttempts, 6)
        XCTAssertEqual(lock.remainingLockout(), 60, accuracy: 0.001)
        var inactiveTracker = FlintPINAnnouncementTracker()
        _ = inactiveTracker.onFailedAttempt(remaining: 60, attemptsBeforeLockout: 0, includesRecoveryHint: false)
        XCTAssertTrue(inactiveTracker.wasLockedOut)

        lock.transition(to: .inactive)
        clock.advance(seconds: 60)
        lock.transition(to: .active)
        lock.reconcileLockout()
        XCTAssertEqual(lock.state.lockoutCooldownSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(
            inactiveTracker.onTick(remaining: lock.remainingLockout(), includesRecoveryHint: false),
            "You can try your PIN again."
        )
        XCTAssertFalse(inactiveTracker.wasLockedOut)
    }

    @MainActor
    func testFailedAttemptsBoundRejectsTamperedIntMaxAndSaturatesAtMax() throws {
        let nowWall = Date(timeIntervalSince1970: 1_750_000_000)
        let maxAttempts = FlintPINLockoutState.maxFailedAttempts

        // Validation bounds: maxFailedAttempts is valid; maxFailedAttempts + 1 and Int.max are rejected
        XCTAssertTrue(FlintPINLockoutState(failedAttempts: maxAttempts, cooldownSeconds: 0, anchor: nil).isValid)
        XCTAssertFalse(FlintPINLockoutState(failedAttempts: maxAttempts + 1, cooldownSeconds: 0, anchor: nil).isValid)
        XCTAssertFalse(FlintPINLockoutState(failedAttempts: Int.max, cooldownSeconds: 0, anchor: nil).isValid)

        // Tampered App Group JSON with Int.max or > maxFailedAttempts fails closed to 30m cap without trapping
        for tamperedAttempts in [maxAttempts + 1, Int.max] {
            let (_, defaults, store) = try makeIsolatedSuite()
            let clock = MutableLockClock(wall: nowWall, monotonic: 1_000, bootID: "boot-A")
            XCTAssertTrue(FlintPIN.set("2468", store))

            let tamperedJSON = Data(
                """
                {"version":1,"failedAttempts":\(tamperedAttempts),"cooldownSeconds":0,"reanchoredAfterReboot":false}
                """.utf8
            )
            defaults.set(tamperedJSON, forKey: "flint.pin.lockout")
            XCTAssertEqual(store.pinLockoutStorageState(), .unavailable)

            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.remainingLockout(), FlintPINLockoutPolicy.maxTierCooldown, accuracy: 0.001)
            XCTAssertEqual(lock.state.failedAttempts, FlintPINLockoutPolicy.maxTierAttempt)
            XCTAssertEqual(lock.unlockResult(with: "0000"), .lockedOut)

            // After the 30m cap expires, a subsequent wrong PIN re-enters 30m lockout without trapping
            clock.advance(seconds: FlintPINLockoutPolicy.maxTierCooldown)
            XCTAssertEqual(lock.remainingLockout(), 0, accuracy: 0.001)
            XCTAssertEqual(lock.unlockResult(with: "0000"), .lockedOut)
            XCTAssertEqual(lock.remainingLockout(), FlintPINLockoutPolicy.maxTierCooldown, accuracy: 0.001)
        }

        // Valid state at maxFailedAttempts saturates on another failed attempt instead of overflowing
        do {
            let (_, defaults, store) = try makeIsolatedSuite()
            let clock = MutableLockClock(wall: nowWall, monotonic: 1_000, bootID: "boot-A")
            XCTAssertTrue(FlintPIN.set("2468", store))

            let saturated = FlintPINLockoutState(
                failedAttempts: maxAttempts,
                cooldownSeconds: 0,
                anchor: nil,
                reanchoredAfterReboot: false
            )
            defaults.set(try JSONEncoder().encode(saturated), forKey: "flint.pin.lockout")
            XCTAssertEqual(store.pinLockoutStorageState(), .loaded(saturated))

            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.state.failedAttempts, maxAttempts)
            XCTAssertEqual(lock.remainingLockout(), 0, accuracy: 0.001)

            XCTAssertEqual(lock.unlockResult(with: "0000"), .lockedOut)
            XCTAssertEqual(lock.state.failedAttempts, maxAttempts)
            XCTAssertEqual(lock.remainingLockout(), FlintPINLockoutPolicy.maxTierCooldown, accuracy: 0.001)
            if case let .loaded(persisted) = store.pinLockoutStorageState() {
                XCTAssertEqual(persisted.failedAttempts, maxAttempts)
                XCTAssertEqual(persisted.cooldownSeconds, FlintPINLockoutPolicy.maxTierCooldown, accuracy: 0.001)
            } else {
                XCTFail("Expected valid persisted lockout state after saturated increment")
            }
        }
    }

    // MARK: - Batch 2A Hardening Regressions (L1, L3)

    /// L1: When `flint.pin.lockout` is corrupt and unwritable, waiting out the full 30-minute
    /// conservative cap and calling `reconcileLockout()` (as `PINGateView`'s 1 Hz ticker does)
    /// must allow a valid PIN to unlock instead of triggering an infinite 30-minute loop, while
    /// a wrong PIN or reboot still re-arms a fresh 30-minute cap.
    @MainActor
    func testCorruptUnwritableLockoutAllowsValidPINAfterCapAndRearmsOnWrongPINOrRebootL1() throws {
        // 1. Valid PIN unlocks after serving full 30m cap + reconcileLockout(), and refresh stays clear
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock(monotonic: 1_000, bootID: "boot-L1")
            XCTAssertTrue(FlintPIN.set("2468", store))
            defaults.set(Data("corrupt".utf8), forKey: "flint.pin.lockout")
            defaults.blockedWriteKeys = ["flint.pin.lockout"]
            defaults.blockedRemoveKeys = ["flint.pin.lockout"]

            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            XCTAssertEqual(lock.remainingLockout(), FlintPINLockoutPolicy.maxTierCooldown, accuracy: 0.001)

            clock.advance(seconds: FlintPINLockoutPolicy.maxTierCooldown)
            lock.reconcileLockout()
            clock.advance(seconds: 1)
            XCTAssertEqual(lock.remainingLockout(), 0, accuracy: 0.001)
            XCTAssertEqual(lock.unlockResult(with: "2468"), .succeeded)
            XCTAssertFalse(lock.isLocked)
            XCTAssertEqual(lock.state.failedAttempts, 0)

            // Subsequent refresh while still unwritable must not re-arm 30m cap over the valid unlock.
            lock.refresh()
            XCTAssertFalse(lock.isLocked)
            XCTAssertEqual(lock.remainingLockout(), 0, accuracy: 0.001)

            // Once storage becomes writable again, refresh finishes clearing the corrupt blob.
            defaults.blockedWriteKeys = []
            defaults.blockedRemoveKeys = []
            lock.refresh()
            XCTAssertEqual(store.pinLockoutStorageState(), .absent)
        }

        // 2. Wrong PIN after serving 30m cap on corrupt unwritable storage still re-arms 30m cap
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock(monotonic: 1_000, bootID: "boot-L1-wrong")
            XCTAssertTrue(FlintPIN.set("2468", store))
            defaults.set(Data("corrupt".utf8), forKey: "flint.pin.lockout")
            defaults.blockedWriteKeys = ["flint.pin.lockout"]
            defaults.blockedRemoveKeys = ["flint.pin.lockout"]

            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            clock.advance(seconds: FlintPINLockoutPolicy.maxTierCooldown)
            lock.reconcileLockout()
            clock.advance(seconds: 1)
            XCTAssertEqual(lock.unlockResult(with: "0000"), .lockedOut)
            XCTAssertEqual(lock.remainingLockout(), FlintPINLockoutPolicy.maxTierCooldown, accuracy: 0.001)
        }

        // 3. Reboot after serving 30m cap on corrupt unwritable storage still re-arms 30m cap
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock(monotonic: 1_000, bootID: "boot-L1-before")
            XCTAssertTrue(FlintPIN.set("2468", store))
            defaults.set(Data("corrupt".utf8), forKey: "flint.pin.lockout")
            defaults.blockedWriteKeys = ["flint.pin.lockout"]
            defaults.blockedRemoveKeys = ["flint.pin.lockout"]

            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            clock.advance(seconds: FlintPINLockoutPolicy.maxTierCooldown)
            lock.reconcileLockout()
            clock.bootID = "boot-L1-after"
            clock.monotonic = 10
            XCTAssertEqual(lock.unlockResult(with: "2468"), .lockedOut)
            XCTAssertEqual(lock.remainingLockout(), FlintPINLockoutPolicy.maxTierCooldown, accuracy: 0.001)
        }
    }

    /// L3: A failed `clearPINLockoutState()` on valid unlock or PIN rotation (`savePIN`) must
    /// not resurrect stale `failedAttempts` on the next `refresh()`, and must retry clearing
    /// once storage recovers.
    @MainActor
    func testFailedClearLockoutDoesNotResurrectFailedAttemptsAfterUnlockOrPINRotationL3() throws {
        // 1. Valid unlock with remove/write blocked on flint.pin.lockout
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock()
            XCTAssertTrue(FlintPIN.set("2468", store))
            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            for _ in 1...5 { XCTAssertFalse(lock.unlock(with: "0000")) }
            XCTAssertEqual(lock.state.failedAttempts, 5)

            clock.advance(seconds: 30)
            defaults.blockedRemoveKeys = ["flint.pin.lockout"]
            defaults.blockedWriteKeys = ["flint.pin.lockout"]
            XCTAssertEqual(lock.unlockResult(with: "2468"), .succeeded)
            XCTAssertEqual(lock.state.failedAttempts, 0)

            lock.refresh()
            XCTAssertEqual(lock.state.failedAttempts, 0, "L3: stale disk failedAttempts must not resurrect after valid unlock")

            defaults.blockedRemoveKeys = []
            defaults.blockedWriteKeys = []
            lock.refresh()
            XCTAssertEqual(store.pinLockoutStorageState(), .absent)
        }

        // 2. Fallback overwrite with `.empty` succeeds when only removeObject is blocked
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock()
            XCTAssertTrue(FlintPIN.set("2468", store))
            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            for _ in 1...5 { XCTAssertFalse(lock.unlock(with: "0000")) }
            clock.advance(seconds: 30)
            defaults.blockedRemoveKeys = ["flint.pin.lockout"]
            XCTAssertEqual(lock.unlockResult(with: "2468"), .succeeded)
            XCTAssertEqual(store.pinLockoutStorageState(), .loaded(.empty))
            lock.refresh()
            XCTAssertEqual(lock.state.failedAttempts, 0)
        }

        // 3. PIN rotation (`savePIN`) with clear blocked does not resurrect stale failedAttempts
        do {
            let (_, defaults, store) = try makeFaultInjectingSuite()
            let clock = MutableLockClock()
            XCTAssertTrue(FlintPIN.set("2468", store))
            let lock = FlintAppLock(store: store, clock: clock.clock)
            lock.transition(to: .active)
            XCTAssertTrue(lock.unlock(with: "2468"))
            XCTAssertTrue(lock.authorizePINChange(currentPIN: "2468"))
            let stale = FlintPINLockoutState(failedAttempts: 4, cooldownSeconds: 0, anchor: nil)
            XCTAssertTrue(store.savePINLockoutState(stale))
            defaults.blockedRemoveKeys = ["flint.pin.lockout"]
            defaults.blockedWriteKeys = ["flint.pin.lockout"]

            XCTAssertTrue(lock.savePIN("1357"))
            lock.refresh()
            XCTAssertEqual(lock.state.failedAttempts, 0, "L3: stale disk failedAttempts must not resurrect onto rotated PIN")

            defaults.blockedRemoveKeys = []
            defaults.blockedWriteKeys = []
            lock.refresh()
            XCTAssertEqual(store.pinLockoutStorageState(), .absent)
        }
    }

    #if DEBUG
    private final class UnflushedIndexedPINDefaults: UserDefaults, FlintRuleIndexFixture {
        let pairDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintPINIndex.\(UUID().uuidString)", isDirectory: true)
        var blockRemoveKeys: Set<String> = []

        func permits(_ step: FlintSleepPair.Step) -> Bool { true }

        override func synchronize() -> Bool { false }

        override func removeObject(forKey defaultName: String) {
            if blockRemoveKeys.contains(defaultName) { return }
            super.removeObject(forKey: defaultName)
        }
    }

    private func makeIndexedPINFixture() throws -> (defaults: UnflushedIndexedPINDefaults, store: FlintGroupStore) {
        let suite = "FlintAppLockSecurityTests.Indexed.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UnflushedIndexedPINDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: defaults.pairDirectory, withIntermediateDirectories: false)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: defaults.pairDirectory)
        }
        let store = FlintGroupStore(fixture: defaults)
        return (defaults, store)
    }

    @MainActor
    func testIndexedAppGroupPINRoundTripSucceedsEvenWhenSynchronizeReturnsFalse() throws {
        let (defaults, store) = try makeIndexedPINFixture()
        let clock = MutableLockClock()

        // Fresh install: synchronize() returns false (iOS 27.2.1 behavior), yet no PIN is set.
        XCTAssertEqual(store.pinStorageState(), .notSet)
        XCTAssertEqual(store.pinLockoutStorageState(), .absent)

        let lock = FlintAppLock(store: store, clock: clock.clock)
        XCTAssertEqual(lock.state.pinStatus, .notSet)
        XCTAssertFalse(lock.isLocked)
        XCTAssertFalse(lock.state.isProtected)

        // Set PIN, lock, trigger lockout, wait, unlock, and remove PIN — all without synchronize().
        lock.transition(to: .active)
        XCTAssertTrue(lock.savePIN("2468"))
        XCTAssertEqual(lock.state.pinStatus, .set)
        guard case let .set(saved) = store.pinStorageState() else {
            return XCTFail("expected persisted PIN in FlintRuleIndex")
        }
        XCTAssertEqual(saved.version, 2)

        lock.transition(to: .background)
        lock.transition(to: .active)
        XCTAssertTrue(lock.isLocked)

        for _ in 1...5 { XCTAssertFalse(lock.unlock(with: "0000")) }
        XCTAssertGreaterThan(lock.remainingLockout(), 0)
        guard case let .loaded(lockoutState) = store.pinLockoutStorageState() else {
            return XCTFail("expected persisted lockout state in FlintRuleIndex")
        }
        XCTAssertEqual(lockoutState.failedAttempts, 5)

        clock.advance(seconds: 30)
        XCTAssertEqual(lock.unlockResult(with: "2468"), .succeeded)
        XCTAssertEqual(store.pinLockoutStorageState(), .absent)

        XCTAssertTrue(lock.removePIN(currentPIN: "2468"))
        XCTAssertEqual(store.pinStorageState(), .notSet)
        XCTAssertEqual(store.pinLockoutStorageState(), .absent)
        XCTAssertNil(defaults.ruleObject("flint.pin.record"))
    }

    @MainActor
    func testIndexedAppGroupPINInheritsLegacyKeysAndTombstonesClearEvenIfUserDefaultsRemoveFails() throws {
        let (defaults, store) = try makeIndexedPINFixture()
        let clock = MutableLockClock()

        // Seed pre-upgrade legacy v1 PIN in UserDefaults.
        let salt = "legacy-salt-2026"
        let hash = FlintPIN.hash("2468", salt: salt)
        defaults.set(hash, forKey: "flint.pin.hash")
        defaults.set(salt, forKey: "flint.pin.salt")

        guard case let .set(legacy) = store.pinStorageState() else {
            return XCTFail("expected indexed store to inherit legacy UserDefaults PIN")
        }
        XCTAssertEqual(legacy.version, 1)

        // Block UserDefaults removal so only the SHA-256 FlintRuleIndex tombstone can shadow legacy keys.
        defaults.blockRemoveKeys = ["flint.pin.record", "flint.pin.hash", "flint.pin.salt", "flint.pin.lockout"]

        let lock = FlintAppLock(store: store, clock: clock.clock)
        lock.transition(to: .active)
        XCTAssertEqual(lock.unlockResult(with: "2468"), .succeeded)

        // Upgrade/rotate PIN: legacy keys remain in raw UserDefaults, yet indexed record wins.
        XCTAssertTrue(lock.authorizePINChange(currentPIN: "2468"))
        XCTAssertTrue(lock.savePIN("1357"))
        XCTAssertNotNil(defaults.string(forKey: "flint.pin.hash"))
        guard case let .set(upgraded) = store.pinStorageState() else {
            return XCTFail("expected upgraded PIN record")
        }
        XCTAssertTrue(FlintPIN.verify("1357", against: upgraded))
        XCTAssertFalse(FlintPIN.verify("2468", against: upgraded))

        // Remove PIN: indexed tombstones must prevent stale legacy keys from resurrecting.
        XCTAssertTrue(lock.removePIN(currentPIN: "1357"))
        XCTAssertEqual(store.pinStorageState(), .notSet)
        let freshLock = FlintAppLock(store: store, clock: clock.clock)
        XCTAssertEqual(freshLock.state.pinStatus, .notSet)
        XCTAssertFalse(freshLock.isLocked)
    }

    @MainActor
    func testIndexedAppGroupPINFailsClosedOnCorruptIndexOrSpoofedLegacyClearedMarker() throws {
        // 1. Spoofed "cleared-v1" written into raw UserDefaults (outside SHA-256 FlintRuleIndex) fails closed.
        do {
            let (defaults, store) = try makeIndexedPINFixture()
            defaults.set(UserDefaults.clearedRuleMarker, forKey: "flint.pin.record")
            XCTAssertEqual(store.pinStorageState(), .unavailable)
            let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertTrue(lock.state.isProtected)
        }

        // 2. Corrupt FlintRuleIndex file fails closed for both PIN and lockout reads and refuses writes.
        do {
            let (defaults, store) = try makeIndexedPINFixture()
            XCTAssertTrue(FlintPIN.set("2468", store))
            let indexFile = defaults.pairDirectory.appendingPathComponent(FlintRuleIndex.File.rules.rawValue)
            try Data("corrupted-index-bytes".utf8).write(to: indexFile)

            XCTAssertEqual(store.pinStorageState(), .unavailable)
            XCTAssertEqual(store.pinLockoutStorageState(), .unavailable)
            XCTAssertFalse(store.clearPINRecord())
            XCTAssertFalse(store.clearPINLockoutState())
            let lock = FlintAppLock(store: store, clock: MutableLockClock().clock)
            XCTAssertEqual(lock.state.pinStatus, .unavailable)
            XCTAssertTrue(lock.isLocked)
            XCTAssertTrue(lock.state.isProtected)
        }
    }
    #endif
}
