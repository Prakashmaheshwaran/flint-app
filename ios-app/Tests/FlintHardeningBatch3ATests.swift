import XCTest
import Darwin
import DeviceActivity
import FamilyControls
import ManagedSettings
@testable import FlintCore

/// Regression suite for Recovery, Concurrency & Durability Hardening Batch 3A
/// (Scout `dec28-1312` audit on base `dc7d0487`).
final class FlintHardeningBatch3ATests: XCTestCase {

    private final class IndexedTestDefaults: UserDefaults, FlintRuleIndexFixture {
        let pairDirectory: URL
        init?(suiteName: String, directory: URL) {
            self.pairDirectory = directory
            super.init(suiteName: suiteName)
        }
        func permits(_ step: FlintSleepPair.Step) -> Bool { true }
    }

    @MainActor
    private struct TestReconcilerLayer: FlintProtectionLayer {
        let domain: String
        let run: (FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport
        func reconcile(trigger: FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport {
            try await run(trigger)
        }
    }

    // MARK: - P1-1: iOS 27 boottime NTP drift, malformed bootIDs, cross-domain F5

    func testP1_1_RawAnchorsAcceptIOS27NTPDriftAndRejectMalformedBootIDs() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.boot = "boottime:1700000000"
        var sched = h.schedule(tier: .easy)
        sched.id = "sched-ntp"
        _ = h.install(sched)
        XCTAssertTrue(FlintDesiredRules.save([FlintLimitRule](), key: .limits, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: h.defaults))
        // Unavailable ledger must fail closed (`3B-1` / `3B-B1`).
        h.ledgerAvailable = false
        XCTAssertFalse(FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment))
        h.ledgerAvailable = true
        _ = try h.ledger.read().get()

        // ±1s NTP drift on iOS 27 boottime: fallback with non-decreasing monotonic must pass.
        h.boot = "boottime:1700000001"
        h.advance(5)
        XCTAssertTrue(FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment))

        // Monotonic rollback under boottime: fallback must fail closed.
        h.monotonic = 10
        XCTAssertFalse(FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment))

        // Malformed bootIDs must fail closed even when anchor.bootID == instant.bootID.
        for bad in ["", "boottime:", "boottime:bad", "boottime:0"] {
            let anchor = FlintRuleTimeAnchor(
                timeline: h.now, wall: h.now, monotonic: 100, bootID: bad, deviceZoneID: "UTC"
            )
            let instant = FlintLedgerInstant(wall: h.now, monotonic: 110, bootID: bad)
            XCTAssertFalse(anchor.isValidOnCurrentBoot(instant), "malformed bootID '\(bad)' must be rejected")
        }
    }

    func testP1_1_CrossDomainF5BlocksLimitHostDeleteWhenScheduleAnchorIsPreReboot() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.boot = "boot-A"
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z"))
        _ = try h.ledger.read().get()
        // Active Hardcore schedule anchored on boot-A.
        var sched = h.schedule(tier: .hardcore)
        sched.id = "sched-hc"
        _ = h.install(sched)
        // Disabled limit carrying a matured Edit Delay .delete.
        var limit = FlintLimitRule(
            id: "lim-del", name: "Social", thresholdMinutes: 15,
            breakLevel: .easy, enabled: false, protection: .init(timeZoneID: "UTC")
        )
        let maturedAnchor = FlintEditDelayAnchor(
            duration: 60,
            remainingSeconds: 0,
            instant: FlintLedgerInstant(wall: h.now, monotonic: h.monotonic, bootID: "boot-A"),
            reanchoredAfterReboot: false
        )
        limit.protection?.revision = 2
        limit.protection?.pendingEditDelay = FlintPendingEditDelay(
            action: .delete,
            baseRevision: 2,
            snapshot: nil,
            fingerprint: "delete:lim-del",
            batchID: UUID(),
            deferredSleepData: nil,
            anchor: maturedAnchor,
            status: .countingDown
        )
        XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: h.defaults))

        // Reboot to boot-B and jump wall clock past schedule end.
        h.boot = "boot-B"
        h.monotonic = 50
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T18:00:00Z"))

        XCTAssertFalse(
            FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: h.environment),
            "pre-reboot Schedule anchor must block host deletes across all rule domains"
        )
        XCTAssertTrue(FlintRuleArbiter(environment: h.environment).applyQueued(FlintLimitRule.self, allowHostDeletes: true))
        let surviving = h.load(FlintLimitRule.self)
        XCTAssertEqual(surviving.map(\.id), ["lim-del"], "matured limit delete must not commit while sibling schedule anchor is pre-reboot")
        XCTAssertEqual(surviving.first?.protection?.pendingEditDelay?.status, .readyForHostDelete)
    }

    // MARK: - P1-2: Read-only publishAfterCommit, atomic threshold updates, hardened hasActiveOwner

    func testP1_2_PublishAfterCommitIsStrictlyReadOnlyForThresholdMarks() throws {
        let suite = "FlintHardeningBatch3ATests.p12.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z")!

        var limit = FlintLimitRule(id: "lim-ro", name: "Social", thresholdMinutes: 15, protection: .init(timeZoneID: "UTC"))
        XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: defaults))
        FlintLimitThresholds.markReached(limit, at: now, in: defaults)
        let rawBefore = defaults.data(forKey: FlintLimitThresholds.observationKey)
        XCTAssertNotNil(rawBefore)

        // Disable the limit on disk without pruning; publishAfterCommit must filter in memory
        // and MUST NOT overwrite the threshold observation blob.
        limit.enabled = false
        XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: defaults))
        let env = FlintProtectionStatus.ObservationEnvironment(
            authorized: { true }, registeredActivities: { [] }, clock: .system,
            loadActiveSession: { nil }, hasActiveSessionRecord: { false },
            loadArmingHealth: { .init() }, loadLedgerState: { nil }
        )
        _ = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: now, defaults: defaults, ledger: { nil },
            environment: env, effects: .silent
        )
        XCTAssertEqual(
            defaults.data(forKey: FlintLimitThresholds.observationKey), rawBefore,
            "publishAfterCommit must be strictly read-only and never mutate threshold marks"
        )
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: now, in: defaults), [:])
    }

    func testP1_2_AtomicRuleIndexThresholdUpdatesPreventConcurrentMarkAndPruneClobber() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("p12-idx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "FlintHardeningBatch3ATests.p12idx.\(UUID().uuidString)"
        let base = try XCTUnwrap(IndexedTestDefaults(suiteName: suite, directory: dir))
        defer { base.removePersistentDomain(forName: suite) }
        let now = ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z")!
        let clock = FlintClock(now: { now }, monotonic: { 1000 }, bootSessionID: { "boot-1" }, calendar: {
            var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c
        })
        let stale = FlintLimitRule(id: "lim-stale", name: "Old", thresholdMinutes: 10, enabled: true, protection: .init(timeZoneID: "UTC"))
        let active = FlintLimitRule(id: "lim-active", name: "Active", thresholdMinutes: 15, enabled: true, protection: .init(timeZoneID: "UTC"))
        XCTAssertTrue(FlintDesiredRules.save([stale, active], key: .limits, to: base))
        FlintLimitThresholds.markReached(stale, at: now, in: base, clock: clock)
        XCTAssertTrue(FlintDesiredRules.save([active], key: .limits, to: base))

        DispatchQueue.concurrentPerform(iterations: 20) { idx in
            guard let local = IndexedTestDefaults(suiteName: suite, directory: dir) else { return }
            if idx.isMultiple(of: 2) {
                FlintLimitThresholds.markReached(active, at: now, in: local, clock: clock)
            } else {
                FlintLimitThresholds.prune(keeping: [active], in: local)
            }
        }
        XCTAssertTrue(FlintLimitThresholds.hasReached(active, at: now, in: base, clock: clock))
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: now, in: base, clock: clock), ["lim-active": true])

        // N1: corrupt threshold observation bytes must surface a diagnostic rather than returning a silent no-op.
        XCTAssertTrue(base.commitRuleValues([FlintLimitThresholds.observationKey: Data("corrupt-marks".utf8)]))
        #if DEBUG
        let captured = FlintStorageDiagnostics.capture {
            FlintLimitThresholds.markReached(active, at: now, in: base, clock: clock)
        }
        XCTAssertTrue(captured.contains("Limit observation unavailable"), "got: \(captured)")
        #endif
    }

    func testP1_2_HasActiveOwnerFailsClosedOnCorruptThresholdStoreOrSameRevisionNativeShield() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var limit = FlintLimitRule(
            id: "lim-hc", name: "Social", thresholdMinutes: 15,
            breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")
        )
        limit = h.install(limit)

        // 1. Corrupt/unreadable threshold observation store -> fail closed (active owner = true).
        h.defaults.set(Data("corrupt-marks".utf8), forKey: FlintLimitThresholds.observationKey)
        XCTAssertTrue(
            FlintRuleCleanup.hasActiveOwner(
                id: limit.id, rules: [limit], environment: h.environment, retiringActivity: "flint.limit.lim-hc.r0"
            ),
            "unavailable threshold store must fail closed and preserve Hardcore Time Limit shield"
        )

        // 2. Readable empty threshold store + same active revision with live native shield -> active owner = true.
        h.defaults.removeObject(forKey: FlintLimitThresholds.observationKey)
        var env = h.environment
        env.timeLimitIsShielded = { _, _ in true }
        XCTAssertTrue(
            FlintRuleCleanup.hasActiveOwner(
                id: limit.id, rules: [limit], environment: env, retiringActivity: limit.activityName
            ),
            "same-revision active native shield must not be cleared when mark/ledger write contended"
        )
    }

    // MARK: - P1-3: SleepPair bounded retry + contention vs corruption + Layer 8 removalGuard

    func testP1_3_SleepPairReadyForReconcilerHandlesContentionAndFailsClosedOnCorruption() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("p13-pair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "FlintHardeningBatch3ATests.p13.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(IndexedTestDefaults(suiteName: suite, directory: dir))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(FlintSleepPair.ready(defaults, recover: true))
        let lockPath = dir.appendingPathComponent("flint-sleep-pair.lock").path
        let fd = open(lockPath, O_RDWR)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(flock(fd, LOCK_EX), 0)
        XCTAssertEqual(FlintSleepPair.readiness(defaults, recover: true, timeout: 0.02), .contended)
        XCTAssertTrue(FlintSleepPair.readyForReconciler(defaults, timeout: 0.02))
        flock(fd, LOCK_UN)
        close(fd)

        try Data("corrupt-sleep-pair".utf8).write(to: dir.appendingPathComponent("flint-sleep-pair.v2"))
        XCTAssertEqual(FlintSleepPair.readiness(defaults, recover: true, timeout: 0.02), .unavailable)
        XCTAssertFalse(FlintSleepPair.readyForReconciler(defaults, timeout: 0.02))
    }

    @MainActor
    func testP1_3_ReconcilerGuaranteesDeferredRemovalGuardRunsWhenStorageFailsMidPass() async {
        var readyChecks = 0
        var sessionRan = false
        var removalGuardRan = false
        let engine = FlintProtectionReconciler(
            layers: [
                TestReconcilerLayer(domain: "session") { _ in
                    sessionRan = true
                    return .init(enabled: 1, attempted: 1, armed: 1, failures: [])
                },
                TestReconcilerLayer(domain: "schedules") { _ in
                    return .init(enabled: 1, attempted: 1, armed: 1, failures: [])
                },
                TestReconcilerLayer(domain: "removalGuard") { _ in
                    removalGuardRan = true
                    return .init(enabled: 1, attempted: 1, armed: 1, failures: [])
                }
            ],
            persist: { _ in },
            storageReady: {
                readyChecks += 1
                return readyChecks != 3
            },
            prepare: {},
            publish: {}
        )
        let obs = await engine.reconcile(trigger: .foreground)
        XCTAssertTrue(sessionRan)
        XCTAssertTrue(removalGuardRan, "deferred Layer 8 removalGuard must always run after Layers 1-7 started")
        XCTAssertNotNil(obs.domains["removalGuard"])

        // B2: if prepare() ran (e.g. Instagram reconcile with reconcileRemovalGuard: false)
        // and storageReady() fails on check #2 before Layer 1, removalGuard must still run.
        var prepChecks = 0
        var prepared = false
        var prepGuardRan = false
        let prepEngine = FlintProtectionReconciler(
            layers: [
                TestReconcilerLayer(domain: "session") { _ in
                    XCTFail("Layer 1 should not run when check #2 fails")
                    return .init(enabled: 0, attempted: 0, armed: 0, failures: [])
                },
                TestReconcilerLayer(domain: "removalGuard") { _ in
                    prepGuardRan = true
                    return .init(enabled: 1, attempted: 1, armed: 1, failures: [])
                }
            ],
            persist: { _ in },
            storageReady: {
                prepChecks += 1
                return prepChecks == 1
            },
            prepare: { prepared = true },
            publish: {}
        )
        let prepObs = await prepEngine.reconcile(trigger: .foreground)
        XCTAssertTrue(prepared)
        XCTAssertTrue(prepGuardRan, "deferred Layer 8 removalGuard must still run when storage fails after prepare()")
        XCTAssertNotNil(prepObs.domains["removalGuard"])
    }

    // MARK: - P1-4: Full calendar date & timeZone fields in FlintActivityDefinition

    func testP1_4_ActivityDefinitionReArmsSameDayOfMonthInDifferentMonthYearOrTimeZone() throws {
        let ny = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let la = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let oct28 = DeviceActivitySchedule(
            intervalStart: DateComponents(timeZone: ny, year: 2026, month: 10, day: 28, hour: 9, minute: 0, second: 0),
            intervalEnd: DateComponents(timeZone: ny, year: 2026, month: 10, day: 28, hour: 17, minute: 0, second: 0),
            repeats: false
        )
        let nov28 = DeviceActivitySchedule(
            intervalStart: DateComponents(timeZone: ny, year: 2026, month: 11, day: 28, hour: 9, minute: 0, second: 0),
            intervalEnd: DateComponents(timeZone: ny, year: 2026, month: 11, day: 28, hour: 17, minute: 0, second: 0),
            repeats: false
        )
        let nextYearOct28 = DeviceActivitySchedule(
            intervalStart: DateComponents(timeZone: ny, year: 2027, month: 10, day: 28, hour: 9, minute: 0, second: 0),
            intervalEnd: DateComponents(timeZone: ny, year: 2027, month: 10, day: 28, hour: 17, minute: 0, second: 0),
            repeats: false
        )
        let oct28LA = DeviceActivitySchedule(
            intervalStart: DateComponents(timeZone: la, year: 2026, month: 10, day: 28, hour: 9, minute: 0, second: 0),
            intervalEnd: DateComponents(timeZone: la, year: 2026, month: 10, day: 28, hour: 17, minute: 0, second: 0),
            repeats: false
        )

        let defOct = FlintActivityDefinition(schedule: oct28, events: [:])
        let defNov = FlintActivityDefinition(schedule: nov28, events: [:])
        let defYear = FlintActivityDefinition(schedule: nextYearOct28, events: [:])
        let defLA = FlintActivityDefinition(schedule: oct28LA, events: [:])

        XCTAssertNotEqual(defOct, defNov)
        XCTAssertNotEqual(defOct, defYear)
        XCTAssertNotEqual(defOct, defLA)
        XCTAssertFalse(defNov.matchesNative(schedule: oct28, events: [:]))
        XCTAssertFalse(defYear.matchesNative(schedule: oct28, events: [:]))
        XCTAssertFalse(defLA.matchesNative(schedule: oct28, events: [:]))

        let center = FakeActivityCenter()
        let name = "flint.rule.carrier"
        center.held[.init(name)] = FlintActivityRegistration(name: name, schedule: oct28)
        let report = FlintActivityRegistration.reconcile(
            [FlintActivityRegistration(name: name, schedule: nov28)],
            prefix: "flint.rule.", enabled: 1, validationFailures: [],
            center: center, defaults: nil
        )
        XCTAssertEqual(center.starts, [name], "carrier shifted to same day in another month must be re-registered")
        XCTAssertEqual(report.attempted, 1)
        XCTAssertEqual(report.observedActivities, [name])
    }

    func testP1_4_RemovalGuardInventoryToleratesOSStrippedTimeZoneAndPairContention() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let ny = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let la = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ny
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z")) // 11:00 EDT
        _ = try h.ledger.read().get()

        let nyClock = FlintClock(
            now: { h.now }, monotonic: { h.monotonic }, bootSessionID: { h.boot }, calendar: { cal }
        )
        var nyEnv = h.environment
        nyEnv.clock = nyClock

        let consentID = UUID()
        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken("sched-tz") as ApplicationToken]
        var sched = FlintScheduleRule(
            id: "sched-tz", name: "Work", schedule: .init(startHour: 9, endHour: 17),
            breakLevel: .hardcore, selection: selection, enabled: true, protection: .init(timeZoneID: ny.identifier)
        )
        sched.protection?.allFiniteGuard = consentID
        sched = h.install(sched)
        // Re-save with NY deviceZoneID on the timeAnchor so zoneShifted is false under nyClock.
        if let old = sched.protection?.timeAnchor {
            sched.protection?.timeAnchor = FlintRuleTimeAnchor(
                timeline: old.timeline, wall: old.wall, monotonic: old.monotonic,
                bootID: old.bootID, deviceZoneID: ny.identifier
            )
        }
        XCTAssertTrue(FlintDesiredRules.save([sched], key: .schedules, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintLimitRule](), key: .limits, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: h.defaults))
        h.defaults.set(h.now, forKey: FlintProtectionLedger.initializedMarkerKey)

        // Simulate iOS stripping timeZone to nil on DeviceActivityCenter.schedule(for:) round-trip.
        let expected = sched.registration(clock: nyClock)
        var strippedStart = expected.schedule.intervalStart
        var strippedEnd = expected.schedule.intervalEnd
        strippedStart.timeZone = nil
        strippedEnd.timeZone = nil
        let osStripped = DeviceActivitySchedule(
            intervalStart: strippedStart, intervalEnd: strippedEnd,
            repeats: expected.schedule.repeats, warningTime: expected.schedule.warningTime
        )
        h.center.held[.init(sched.activityName)] = FlintActivityRegistration(
            name: sched.activityName, schedule: osStripped, events: expected.events
        )

        let store = try XCTUnwrap(FlintGroupStore(suiteName: h.suite))
        let owners = try XCTUnwrap(
            FlintRemovalGuardInventory.load(environment: nyEnv, store: store, clock: nyClock)
        )
        let expectedCauseID = "\(FlintRuleStoreKey.schedules.rawValue):\(sched.id)"
        let owner = try XCTUnwrap(owners.first { $0.cause?.causeID == expectedCauseID })
        XCTAssertTrue(owner.finiteWakeVerified, "OS-stripped nil timeZone must not drop All-Finite Removal Guard")
        XCTAssertEqual(owner.registration, .observed)

        // B2: Read-only inventory load still succeeds when flint-sleep-pair.lock is contended.
        let pairDir = try XCTUnwrap(FlintSleepPair.directory(h.defaults))
        let lockFD = open(pairDir.appendingPathComponent("flint-sleep-pair.lock").path, O_RDWR)
        XCTAssertGreaterThanOrEqual(lockFD, 0)
        XCTAssertEqual(flock(lockFD, LOCK_EX), 0)
        let contendedOwners = FlintRemovalGuardInventory.load(environment: nyEnv, store: store, clock: nyClock)
        flock(lockFD, LOCK_UN)
        close(lockFD)
        XCTAssertEqual(contendedOwners?.first { $0.cause?.causeID == expectedCauseID }?.finiteWakeVerified, true)

        // A genuinely different explicit timezone must still fail wake verification.
        var wrongStart = expected.schedule.intervalStart
        var wrongEnd = expected.schedule.intervalEnd
        wrongStart.timeZone = la
        wrongEnd.timeZone = la
        let mismatchedTZ = DeviceActivitySchedule(
            intervalStart: wrongStart, intervalEnd: wrongEnd,
            repeats: expected.schedule.repeats, warningTime: expected.schedule.warningTime
        )
        h.center.held[.init(sched.activityName)] = FlintActivityRegistration(
            name: sched.activityName, schedule: mismatchedTZ, events: expected.events
        )
        let badOwners = try XCTUnwrap(
            FlintRemovalGuardInventory.load(environment: nyEnv, store: store, clock: nyClock)
        )
        let badOwner = try XCTUnwrap(badOwners.first { $0.cause?.causeID == expectedCauseID })
        XCTAssertFalse(badOwner.finiteWakeVerified, "explicit mismatched timezone must fail wake verification")
    }

    // MARK: - P1-5: Open Credits ULP double-reset, post-reboot midnight recovery, 23:59:50 spoof

    func testP1_5_PreventsIEEE754ULPDoubleResetAtMidnight() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let startWall = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T00:00:00Z"))
        var mono: TimeInterval = 1_000
        var wall = startWall
        var state = FlintLedgerState(initializedAt: startWall)
        state.importLegacyOpenCredits(
            .absent, targetKeys: ["app"], established: false,
            at: .init(wall: wall, monotonic: mono, bootID: "boot-1"), calendar: cal
        )
        let previousPeriod = try XCTUnwrap(state.openCredits.periodStart)
        let step = 10.0 + 3e-8
        for _ in 0..<8639 {
            mono += step
            wall = wall.addingTimeInterval(step)
            XCTAssertTrue(state.reconcileOpenCredits(
                at: .init(wall: wall, monotonic: mono, bootID: "boot-1"), targetKeys: ["app"], reshield: { _ in }
            ))
        }
        let crossDelta = state.openCredits.resetRemaining + 1e-6
        mono += crossDelta
        wall = wall.addingTimeInterval(crossDelta)
        XCTAssertTrue(state.reconcileOpenCredits(
            at: .init(wall: wall, monotonic: mono, bootID: "boot-1"), targetKeys: ["app"], reshield: { _ in }
        ))
        XCTAssertGreaterThan(try XCTUnwrap(state.openCredits.periodStart), previousPeriod)
        XCTAssertGreaterThanOrEqual(state.openCredits.resetRemaining, 86_000)

        state.openCredits.counters["app"]?.used = 1
        state.openCredits.previousAcceptedOperations = ["prior-op"]
        mono += 0.001
        wall = wall.addingTimeInterval(0.001)
        XCTAssertTrue(state.reconcileOpenCredits(
            at: .init(wall: wall, monotonic: mono, bootID: "boot-1"), targetKeys: ["app"], reshield: { _ in }
        ))
        XCTAssertEqual(state.openCredits.counters["app"]?.used, 1)
        XCTAssertEqual(state.openCredits.previousAcceptedOperations, ["prior-op"])
    }

    func testP1_5_OvernightRebootRecoversMidnightAndAdversarial235950SpoofNeverShortensDay() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let iso = ISO8601DateFormatter()

        // 1. Overnight 8h reboot: PC-60 preserved during period, realigned to midnight on next clean day.
        let evening = try XCTUnwrap(iso.date(from: "2026-10-28T22:00:00Z"))
        var state = FlintLedgerState(initializedAt: evening)
        state.importLegacyOpenCredits(
            .absent, targetKeys: ["app"], established: false,
            at: .init(wall: evening, monotonic: 5_000, bootID: "boot-a"), calendar: cal
        )
        state.openCredits.counters["app"]?.used = 3
        let morning = try XCTUnwrap(iso.date(from: "2026-10-29T06:00:00Z"))
        XCTAssertTrue(state.reconcileOpenCredits(
            at: .init(wall: morning, monotonic: 100, bootID: "boot-b"), targetKeys: ["app"], reshield: { _ in }
        ))
        XCTAssertEqual(state.openCredits.resetRemaining, 7_200, "PC-60 must preserve remaining-to-reset on reboot")
        XCTAssertEqual(state.openCredits.counters["app"]?.used, 3)

        let at0800 = try XCTUnwrap(iso.date(from: "2026-10-29T08:00:00Z"))
        XCTAssertTrue(state.reconcileOpenCredits(
            at: .init(wall: at0800, monotonic: 7_300, bootID: "boot-b"), targetKeys: ["app"], reshield: { _ in }
        ))
        XCTAssertGreaterThanOrEqual(state.openCredits.resetRemaining, 86_400)
        let fiveDaysLater = try XCTUnwrap(iso.date(from: "2026-11-03T12:00:00Z"))
        let laterInstant = FlintLedgerInstant(
            wall: fiveDaysLater, monotonic: 7_300 + fiveDaysLater.timeIntervalSince(at0800), bootID: "boot-b"
        )
        XCTAssertTrue(state.reconcileOpenCredits(at: laterInstant, targetKeys: ["app"], reshield: { _ in }))
        let preview = state.openCreditPreview(target: "app", caps: [3], blockedBy: nil, at: laterInstant)
        XCTAssertFalse(preview.timeUncertain)
        XCTAssertEqual(preview.resetAtEstimate.map { cal.component(.hour, from: $0) }, 0)

        // 2. B3 (P1-5h): Same-boot +30d + 12h forward spoof across reset must NOT contaminate
        // trustedWall/periodStart; restoring Automatic Time clears timeUncertain and stays on 00:00 UTC.
        let noon = try XCTUnwrap(iso.date(from: "2026-10-28T12:00:00Z"))
        var sameBootSpoof = FlintLedgerState(initializedAt: noon)
        sameBootSpoof.importLegacyOpenCredits(
            .absent, targetKeys: ["app"], established: false,
            at: .init(wall: noon, monotonic: 1_000, bootID: "boot-a"), calendar: cal
        )
        sameBootSpoof.openCredits.counters["app"]?.used = 3
        let spoofedFuture = try XCTUnwrap(iso.date(from: "2026-11-28T12:00:00Z"))
        XCTAssertTrue(sameBootSpoof.reconcileOpenCredits(
            at: .init(wall: spoofedFuture, monotonic: 1_000 + 43_200, bootID: "boot-a"), targetKeys: ["app"], reshield: { _ in }
        ))
        XCTAssertFalse(sameBootSpoof.openCredits.rebootedInPeriod)
        XCTAssertEqual(sameBootSpoof.openCredits.resetRemaining, 86_400)
        // Restore Automatic Time (+60s real elapsed -> 2026-10-29 00:01Z) and advance 10 honest days.
        let restored = try XCTUnwrap(iso.date(from: "2026-10-29T00:01:00Z"))
        var currentMono: TimeInterval = 1_000 + 43_260
        var currentWall = restored
        for _ in 0...10 {
            let inst = FlintLedgerInstant(wall: currentWall, monotonic: currentMono, bootID: "boot-a")
            XCTAssertTrue(sameBootSpoof.reconcileOpenCredits(at: inst, targetKeys: ["app"], reshield: { _ in }))
            let p = sameBootSpoof.openCreditPreview(target: "app", caps: [3], blockedBy: nil, at: inst)
            XCTAssertFalse(p.timeUncertain, "restored Automatic Time must clear timeUncertain immediately")
            XCTAssertEqual(p.resetAtEstimate.map { cal.component(.hour, from: $0) }, 0, "daily reset must stay on 00:00 UTC")
            currentMono += 86_400
            currentWall = currentWall.addingTimeInterval(86_400)
        }

        // 3. Adversarial 23:59:50 spoof after an actual reboot must realign to following midnight (86_410s), never 10s.
        var rebootSpoof = FlintLedgerState(initializedAt: noon)
        rebootSpoof.importLegacyOpenCredits(
            .absent, targetKeys: ["app"], established: false,
            at: .init(wall: noon, monotonic: 1_000, bootID: "boot-a"), calendar: cal
        )
        rebootSpoof.openCredits.counters["app"]?.used = 3
        let afterReboot = try XCTUnwrap(iso.date(from: "2026-10-29T23:59:45Z"))
        XCTAssertTrue(rebootSpoof.reconcileOpenCredits(
            at: .init(wall: afterReboot, monotonic: 100, bootID: "boot-b"), targetKeys: ["app"], reshield: { _ in }
        ))
        XCTAssertTrue(rebootSpoof.openCredits.rebootedInPeriod)
        XCTAssertEqual(rebootSpoof.openCredits.resetRemaining, 43_200, "PC-60: reboot must preserve remaining-to-reset")
        let atReset = try XCTUnwrap(iso.date(from: "2026-10-29T23:59:50Z"))
        XCTAssertTrue(rebootSpoof.reconcileOpenCredits(
            at: .init(wall: atReset, monotonic: 100 + 43_200, bootID: "boot-b"), targetKeys: ["app"], reshield: { _ in }
        ))
        XCTAssertFalse(rebootSpoof.openCredits.rebootedInPeriod)
        XCTAssertEqual(rebootSpoof.openCredits.resetRemaining, 86_410, "post-reboot 23:59:50 spoof must advance to following midnight, never 10s")
        XCTAssertTrue(rebootSpoof.openCredits.isValid)

        // 4. Codable backward compatibility: older state JSON without rebootedInPeriod decodes cleanly as false.
        let encoded = try JSONEncoder().encode(rebootSpoof.openCredits)
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "rebootedInPeriod")
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(FlintOpenCreditState.self, from: legacyData)
        XCTAssertFalse(decoded.rebootedInPeriod)
    }

    // MARK: - P2-1: currentCoverage populates thresholdReached & openEnforcing

    func testP2_1_CurrentCoveragePopulatesThresholdReachedAndOpenEnforcing() throws {
        let suite = "FlintHardeningBatch3ATests.p21.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let clock = FlintClock(now: { now }, monotonic: { 500 }, bootSessionID: { "boot-1" }, calendar: { cal })

        let app: ApplicationToken = try fictionalRuleToken("p21-app")
        let targetKey = FlintOpenLimit.key(for: app)
        var sel = FamilyActivitySelection()
        sel.applicationTokens = [app]

        let limit = FlintLimitRule(
            id: "lim-1", name: "Daily Social Cap", thresholdMinutes: 15, selection: sel,
            breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")
        )
        let open = FlintOpenLimitRule(
            id: "open-1", name: "Opens", opensAllowed: 3, selection: sel,
            breakLevel: .easy, protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: .schedules, to: defaults))
        XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: defaults))
        XCTAssertTrue(FlintDesiredRules.save([open], key: .openLimits, to: defaults))
        FlintLimitThresholds.markReached(limit, at: now, in: defaults, clock: clock)

        var health = FlintArmingHealth()
        health.domains["limits"] = .init(enabled: 1, attempted: 1, armed: 1, failures: [], updatedAt: now)
        health.domains["openLimits"] = .init(enabled: 1, attempted: 1, armed: 1, failures: [], updatedAt: now)
        store.saveArmingHealth(health)

        var ledgerState = FlintLedgerState(initializedAt: now)
        ledgerState.version = 2; ledgerState.sessionAuthority = nil; ledgerState.sessionAuthorityVersion = nil
        ledgerState.pass.usage = .neverUsed
        ledgerState.importLegacyOpenCredits(
            .absent, targetKeys: [targetKey], established: false,
            at: .init(wall: now, monotonic: 500, bootID: "boot-1"), calendar: cal
        )

        let env = FlintProtectionStatus.ObservationEnvironment(
            authorized: { true },
            registeredActivities: { [limit.activityName, open.activityName] },
            clock: clock,
            loadActiveSession: { nil },
            hasActiveSessionRecord: { false },
            loadArmingHealth: { store.loadArmingHealth() },
            loadLedgerState: { ledgerState }
        )

        let coverage = FlintProtectionStatus.currentCoverage(now: now, defaults: defaults, environment: env) { _ in nil }
        let limitInput = try XCTUnwrap(coverage.protection.rules.first { $0.id == limit.id })
        let openInput = try XCTUnwrap(coverage.protection.rules.first { $0.id == open.id })
        XCTAssertEqual(limitInput.thresholdReached, true)
        XCTAssertTrue(openInput.enforcing)

        let contributors = FlintProtectionStatus.contributors(
            for: targetKey, inputs: coverage.protection,
            coverageByCauseID: FlintProtectionStatus.coverageScopes(for: coverage)
        )
        XCTAssertFalse(contributors.coverageUncertain, "exhausted Daily Time Limit must not force coverageUncertain")
        // LA-U07: distinct app display name vs rule name, assert reset time and nil secondary button.
        let copy = ShieldCopy(
            name: "Instagram", unit: .app, contributors: contributors, now: now,
            locale: Locale(identifier: "en_GB"), timeZone: cal.timeZone
        )
        XCTAssertTrue(copy.subtitle.contains("Daily Social Cap"), "shield copy must name enforcing rule, got: \(copy.subtitle)")
        XCTAssertTrue(copy.subtitle.contains("until 00:00"), "shield copy must include daily reset time, got: \(copy.subtitle)")
        XCTAssertNil(copy.secondaryButtonLabel)
    }

    func testP2_1_LAU06_UnreachedDailyTimeLimitWithActiveFocusSessionNamesFocusSessionAndCorruptStoreFailsClosed() throws {
        let suite = "FlintHardeningBatch3ATests.lau06.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T15:00:00Z"))
        let sessionEnd = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T16:00:00Z"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let clock = FlintClock(now: { now }, monotonic: { 700 }, bootSessionID: { "boot-1" }, calendar: { cal })

        let app: ApplicationToken = try fictionalRuleToken("lau06-app")
        let targetKey = FlintOpenLimit.key(for: app)
        var sel = FamilyActivitySelection()
        sel.applicationTokens = [app]

        let limit = FlintLimitRule(
            id: "lim-unreached", name: "Daily Social Cap", thresholdMinutes: 15, selection: sel,
            breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")
        )
        let session = FlintActiveSession(
            id: "sess-1", name: "Deep Focus", startedAt: now.addingTimeInterval(-600),
            endsAt: sessionEnd, breakLevel: .hardcore, monitorName: "flint.session.sess-1",
            monotonicStart: 100, bootSessionID: "boot-1", plannedDuration: 4200
        )
        XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: .schedules, to: defaults))
        XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: defaults))

        var health = FlintArmingHealth()
        health.domains["limits"] = .init(enabled: 1, attempted: 1, armed: 1, failures: [], updatedAt: now)
        store.saveArmingHealth(health)

        var ledgerState = FlintLedgerState(initializedAt: now)
        ledgerState.version = 2; ledgerState.sessionAuthority = nil; ledgerState.sessionAuthorityVersion = nil
        ledgerState.pass.usage = .neverUsed

        var env = FlintProtectionStatus.ObservationEnvironment(
            authorized: { true },
            registeredActivities: { [limit.activityName, session.monitorName] },
            clock: clock,
            loadActiveSession: { session },
            hasActiveSessionRecord: { true },
            loadArmingHealth: { store.loadArmingHealth() },
            loadLedgerState: { ledgerState }
        )
        env.timeLimitNativeShielded = { _ in false }

        let coverage = FlintProtectionStatus.currentCoverage(now: now, defaults: defaults, environment: env) { _ in sel }
        let limitInput = try XCTUnwrap(coverage.protection.rules.first { $0.id == limit.id })
        XCTAssertEqual(limitInput.thresholdReached, false, "unreached Daily Time Limit must populate thresholdReached == false")

        let contributors = FlintProtectionStatus.contributors(
            for: targetKey, inputs: coverage.protection,
            coverageByCauseID: FlintProtectionStatus.coverageScopes(for: coverage)
        )
        XCTAssertEqual(contributors.state, .protected)
        XCTAssertFalse(contributors.coverageUncertain, "unreached Time Limit overlapping Focus Session must not force coverageUncertain")
        let copy = ShieldCopy(
            name: "Instagram", unit: .app, contributors: contributors, now: now,
            locale: Locale(identifier: "en_GB"), timeZone: cal.timeZone
        )
        XCTAssertTrue(copy.subtitle.contains("Deep Focus"), "subtitle must name Focus Session, got: \(copy.subtitle)")
        XCTAssertTrue(copy.subtitle.contains("16:00"), "subtitle must name Focus Session deadline, got: \(copy.subtitle)")
        XCTAssertFalse(copy.subtitle.contains("Daily Social Cap"), "unreached Time Limit must not be named as cause")
        XCTAssertNil(copy.secondaryButtonLabel)

        // Corrupt threshold store must fail closed to coverageUncertain == true -> neutral fallback.
        defaults.set(Data("corrupt-threshold-store".utf8), forKey: FlintLimitThresholds.observationKey)
        let corruptCoverage = FlintProtectionStatus.currentCoverage(now: now, defaults: defaults, environment: env) { _ in sel }
        let corruptLimitInput = try XCTUnwrap(corruptCoverage.protection.rules.first { $0.id == limit.id })
        XCTAssertNil(corruptLimitInput.thresholdReached)
        let corruptContributors = FlintProtectionStatus.contributors(
            for: targetKey, inputs: corruptCoverage.protection,
            coverageByCauseID: FlintProtectionStatus.coverageScopes(for: corruptCoverage)
        )
        XCTAssertTrue(corruptContributors.coverageUncertain)
        let fallbackCopy = ShieldCopy(
            name: "Instagram", unit: .app, contributors: corruptContributors, now: now,
            locale: Locale(identifier: "en_GB"), timeZone: cal.timeZone
        )
        XCTAssertEqual(fallbackCopy.subtitle, "Notice the reach, then let it pass.")
        XCTAssertNil(fallbackCopy.secondaryButtonLabel)
    }

    // MARK: - P2-2: Validated Open-Limit read fails closed on corrupt storage (LA-U08, LA-U09)

    func testP2_2_CorruptOpenLimitStorageFailsClosedToUnavailableShieldCopy() throws {
        let suite = "FlintHardeningBatch3ATests.p22.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let app: ApplicationToken = try fictionalRuleToken("p22-app")
        let site: WebDomainToken = try fictionalRuleToken("p22-site")
        let appKey = FlintOpenLimit.key(for: app)
        let siteKey = FlintOpenLimit.key(for: site)
        // Corrupt Open-Limit JSON must return .unavailable, never silently [].
        defaults.set(Data("{corrupt-open-limits".utf8), forKey: FlintRuleStoreKey.openLimits.rawValue)

        let appCoverage = FlintOpenLimitRule.coveringTarget(appKey, from: defaults)
        XCTAssertEqual(appCoverage, .unavailable)
        let appCredit = ShieldCopy.OpenCredit.forTarget(
            appCoverage, acceptanceEnabled: true,
            preview: { XCTFail("preview must not run when Open-Limit storage is unavailable"); return .init(remaining: nil, cap: nil, blockedBy: .unavailable) },
            passOnly: { _ in false }
        )
        let appCopy = ShieldCopy(
            name: "Instagram", unit: .app, contributors: nil, now: Date(),
            openCredit: appCredit,
            locale: Locale(identifier: "en_GB"), timeZone: TimeZone(secondsFromGMT: 0)!
        )
        XCTAssertEqual(appCopy.subtitle, "Flint can't confirm your credits right now")
        XCTAssertEqual(appCopy.primaryButtonLabel, "Go back")
        XCTAssertNil(appCopy.secondaryButtonLabel)

        // LA-U08: also verify WebDomainToken (site target).
        let siteCoverage = FlintOpenLimitRule.coveringTarget(siteKey, from: defaults)
        XCTAssertEqual(siteCoverage, .unavailable)
        let siteCredit = ShieldCopy.OpenCredit.forTarget(
            siteCoverage, acceptanceEnabled: true,
            preview: { XCTFail("preview must not run when Open-Limit storage is unavailable"); return .init(remaining: nil, cap: nil, blockedBy: .unavailable) },
            passOnly: { _ in false }
        )
        let siteCopy = ShieldCopy(
            name: "reddit.com", unit: .site, contributors: nil, now: Date(),
            openCredit: siteCredit,
            locale: Locale(identifier: "en_GB"), timeZone: TimeZone(secondsFromGMT: 0)!
        )
        XCTAssertEqual(siteCopy.subtitle, "Flint can't confirm your credits right now")
        XCTAssertEqual(siteCopy.primaryButtonLabel, "Go back")
        XCTAssertNil(siteCopy.secondaryButtonLabel)
    }

    func testP2_2_LAU09_CleanEmptyGateOffStrippedProtectionAndCategoryCorruptFallback() throws {
        let suite = "FlintHardeningBatch3ATests.lau09.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let app: ApplicationToken = try fictionalRuleToken("lau09-app")
        let category: ActivityCategoryToken = try fictionalRuleToken("lau09-cat")
        let appKey = FlintOpenLimit.key(for: app)

        // 1. Clean empty [] returns .available([]) (not .unavailable).
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: defaults))
        XCTAssertEqual(FlintOpenLimitRule.coveringTarget(appKey, from: defaults), .available([]))
        XCTAssertEqual(FlintOpenLimitRule.coveringCategory(category, from: defaults), .available([]))
        XCTAssertNil(ShieldCopy.OpenCredit.forTarget(
            .available([]), acceptanceEnabled: true,
            preview: { XCTFail("preview must not run on empty coverage"); return .init(remaining: nil, cap: nil, blockedBy: .notOpenLimited) },
            passOnly: { _ in false }
        ))

        // 2. Stripped `protection` on an established domain fails closed to .unavailable.
        var sel = FamilyActivitySelection()
        sel.applicationTokens = [app]
        let validRule = FlintOpenLimitRule(
            id: "open-strip", name: "Social", opensAllowed: 3, selection: sel,
            breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")
        )
        XCTAssertTrue(FlintDesiredRules.save([validRule], key: .openLimits, to: defaults))
        var strippedRule = validRule
        strippedRule.protection = nil
        let strippedData = try JSONEncoder().encode([strippedRule])
        defaults.set(strippedData, forKey: FlintRuleStoreKey.openLimits.rawValue)
        XCTAssertEqual(FlintOpenLimitRule.coveringTarget(appKey, from: defaults), .unavailable)

        // 3. Gate-OFF + corrupt/unavailable storage returns nil (falls back to neutral/normal copy, no spend button).
        defaults.set(Data("{corrupt-open-limits".utf8), forKey: FlintRuleStoreKey.openLimits.rawValue)
        let gateOffCredit = ShieldCopy.OpenCredit.forTarget(
            FlintOpenLimitRule.coveringTarget(appKey, from: defaults),
            acceptanceEnabled: false,
            preview: { XCTFail("preview must not run when gate is off"); return .init(remaining: nil, cap: nil, blockedBy: .unavailable) },
            passOnly: { _ in false }
        )
        XCTAssertNil(gateOffCredit)
        let gateOffCopy = ShieldCopy(
            name: "Instagram", unit: .app, contributors: nil, now: Date(),
            openCredit: gateOffCredit,
            locale: Locale(identifier: "en_GB"), timeZone: TimeZone(secondsFromGMT: 0)!
        )
        XCTAssertEqual(gateOffCopy.subtitle, "Notice the reach, then let it pass.")
        XCTAssertNil(gateOffCopy.secondaryButtonLabel)

        // 4. B6 / Luma #1: Category shield + corrupt Open-Limit storage returns nil (no "credits" message, no spend button).
        let catCoverage = FlintOpenLimitRule.coveringCategory(category, from: defaults)
        XCTAssertEqual(catCoverage, .unavailable)
        let catCredit = ShieldCopy.OpenCredit.forCategory(catCoverage, acceptanceEnabled: true)
        XCTAssertNil(catCredit, "category shield on corrupt Open-Limit storage must return nil, never .unavailable")
        XCTAssertNil(ShieldCopy.OpenCredit.forCategory(.unavailable, acceptanceEnabled: false))
        XCTAssertEqual(ShieldCopy.OpenCredit.forCategory(.available([validRule]), acceptanceEnabled: true), .categoryTarget)
        let catCopy = ShieldCopy(
            name: "Instagram", unit: .app, contributors: nil, now: Date(),
            openCredit: catCredit,
            locale: Locale(identifier: "en_GB"), timeZone: TimeZone(secondsFromGMT: 0)!
        )
        XCTAssertEqual(catCopy.subtitle, "Notice the reach, then let it pass.")
        XCTAssertFalse(catCopy.subtitle.lowercased().contains("credits"))
        XCTAssertNil(catCopy.secondaryButtonLabel)
    }

    // MARK: - P2-3: Parent-directory fsync helper & RuleIndex/SleepPair durability

    func testP2_3_ParentDirectorySyncSucceedsForValidStorageAndFailsForMissingDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("p23-fsync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("flint-rule-index.v1")
        XCTAssertEqual(FlintStorageLock.syncParentDirectory(of: file, stage: "Test sync"), 0)

        let missing = dir.appendingPathComponent("missing-dir", isDirectory: true).appendingPathComponent("file")
        XCTAssertNotEqual(FlintStorageLock.syncParentDirectory(of: missing, stage: "Test missing sync"), 0)
    }

    // MARK: - P2-4: Atomic armingHealth domain updates

    func testP2_4_ConcurrentUpdateArmingHealthDomainPreservesSiblingDomains() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("p24-health-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "FlintHardeningBatch3ATests.p24.\(UUID().uuidString)"
        let base = try XCTUnwrap(IndexedTestDefaults(suiteName: suite, directory: dir))
        defer { base.removePersistentDomain(forName: suite) }

        let sampleRule = FlintScheduleRule(
            id: "web-r", name: "Work", schedule: .init(startHour: 9, endHour: 17),
            protection: .init(timeZoneID: "UTC")
        )
        DispatchQueue.concurrentPerform(iterations: 40) { idx in
            guard let local = IndexedTestDefaults(suiteName: suite, directory: dir) else { return }
            let store = FlintGroupStore(fixture: local)
            let report = FlintArmingHealth.DomainReport(enabled: 1, attempted: 1, armed: 1, failures: [])
            switch idx % 4 {
            case 0:
                XCTAssertTrue(store.updateArmingHealthDomain("schedules", with: report))
            case 1:
                XCTAssertTrue(store.updateArmingHealthDomain("limits", with: report))
            case 2:
                FlintArmingHealth.record(domain: "session", enabled: 1, attempted: 1, armed: 1, failures: [], in: store)
            default:
                FlintWebRestrictionRuleAdapter.record(sampleRule, note: "deferred", in: store)
            }
        }
        let final = FlintGroupStore(fixture: base).loadArmingHealth()
        XCTAssertNotNil(final.domains["schedules"])
        XCTAssertNotNil(final.domains["limits"])
        XCTAssertNotNil(final.domains["session"])
        XCTAssertNotNil(final.domains["webRestrictions"])

        // N4: no-op clearHealthFailures must not create or rewrite flint-health.v1.
        let noopDir = FileManager.default.temporaryDirectory.appendingPathComponent("p24-noop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: noopDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: noopDir) }
        let noopSuite = "FlintHardeningBatch3ATests.p24noop.\(UUID().uuidString)"
        let noopDefaults = try XCTUnwrap(IndexedTestDefaults(suiteName: noopSuite, directory: noopDir))
        defer { noopDefaults.removePersistentDomain(forName: noopSuite) }
        let noopStore = FlintGroupStore(fixture: noopDefaults)
        FlintOrdinaryBreaks.clearHealthFailures(activeActivities: [], in: noopStore)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: noopDir.appendingPathComponent("flint-health.v1").path),
            "no-op clearHealthFailures must skip publication and fsync"
        )
    }

    // MARK: - P2-5: Per-edit rollback in reconcilePendingEditDelays

    func testP2_5_FailedMaturedEditRollsBackOnlyItselfWhileSiblingCheckpointAndDeleteProceed() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Outside 09:00-17:00 schedule windows so all three schedules are strictly inactive.
        h.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-28T20:00:00Z"))
        _ = try h.ledger.read().get()
        XCTAssertTrue(FlintDesiredRules.save([FlintLimitRule](), key: .limits, to: h.defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: h.defaults))

        // Rule A: matured .edit whose replacement activity will be refused by FakeActivityCenter.
        var ruleA = h.schedule(tier: .easy)
        ruleA.id = "sched-edit-fail"
        ruleA = h.install(ruleA)
        var futureA = ruleA
        futureA.schedule = .init(startHour: 10, endHour: 16)
        futureA.protection?.revision = ruleA.revision + 1
        futureA.protection?.activityRevision = ruleA.revision + 1
        futureA.protection?.pendingEditDelay = nil
        futureA.protection?.queuedChange = nil
        futureA.protection?.occurrence = nil
        let revA = ruleA.revision
        let failedReplacementActivity = futureA.activityName
        let fpA = try futureA.fingerprint(action: FlintQueuedRuleChange.Action.edit.rawValue)
        ruleA.protection?.pendingEditDelay = FlintPendingEditDelay(
            action: .edit,
            baseRevision: revA,
            snapshot: try JSONEncoder().encode(futureA),
            fingerprint: fpA,
            batchID: UUID(),
            deferredSleepData: nil,
            anchor: FlintEditDelayAnchor(
                duration: 60, remainingSeconds: 0,
                instant: FlintLedgerInstant(wall: h.now, monotonic: h.monotonic, bootID: h.boot),
                reanchoredAfterReboot: false
            ),
            status: .countingDown
        )

        // Rule B: unmatured Edit Delay that needs a monotonic checkpoint persisted.
        var ruleB = h.schedule(tier: .easy)
        ruleB.id = "sched-checkpoint"
        ruleB = h.install(ruleB)
        let revB = ruleB.revision
        let idB = ruleB.id
        ruleB.protection?.pendingEditDelay = FlintPendingEditDelay(
            action: .delete,
            baseRevision: revB,
            snapshot: nil,
            fingerprint: "delete:\(idB)",
            batchID: UUID(),
            deferredSleepData: nil,
            anchor: FlintEditDelayAnchor(
                duration: 3_600, remainingSeconds: 3_600,
                instant: FlintLedgerInstant(wall: h.now.addingTimeInterval(-600), monotonic: h.monotonic - 600, bootID: h.boot),
                reanchoredAfterReboot: false
            ),
            status: .countingDown
        )

        // Rule C: matured .delete that must still execute cleanly.
        var ruleC = h.schedule(tier: .easy)
        ruleC.id = "sched-delete-ok"
        ruleC = h.install(ruleC)
        let revC = ruleC.revision
        let idC = ruleC.id
        ruleC.protection?.pendingEditDelay = FlintPendingEditDelay(
            action: .delete,
            baseRevision: revC,
            snapshot: nil,
            fingerprint: "delete:\(idC)",
            batchID: UUID(),
            deferredSleepData: nil,
            anchor: FlintEditDelayAnchor(
                duration: 60, remainingSeconds: 0,
                instant: FlintLedgerInstant(wall: h.now, monotonic: h.monotonic, bootID: h.boot),
                reanchoredAfterReboot: false
            ),
            status: .countingDown
        )

        XCTAssertTrue(FlintDesiredRules.save([ruleA, ruleB, ruleC], key: .schedules, to: h.defaults))
        h.center.refused = [failedReplacementActivity]

        XCTAssertTrue(FlintRuleArbiter(environment: h.environment).applyQueued(FlintScheduleRule.self, allowHostDeletes: true))

        let after = h.load(FlintScheduleRule.self)
        XCTAssertNil(after.first { $0.id == ruleC.id }, "sibling matured .delete must still execute when another edit fails")
        let afterA = try XCTUnwrap(after.first { $0.id == ruleA.id })
        XCTAssertEqual(afterA.schedule.startHour, 9, "failed edit must be rolled back to pre-edit state")
        XCTAssertNotNil(afterA.protection?.pendingEditDelay, "failed edit must keep its pending delay for retry")
        let afterB = try XCTUnwrap(after.first { $0.id == ruleB.id })
        let remainingB = try XCTUnwrap(afterB.protection?.pendingEditDelay?.anchor.remainingSeconds)
        XCTAssertLessThan(remainingB, 3_600, "sibling monotonic checkpoint must persist even when another edit fails")
    }

    // MARK: - P3-2: FlintProtectionLedger symlink nesting & O_NOFOLLOW

    func testP3_2_ProtectionLedgerCanonicalizesSymlinkNestingAndRejectsLockSymlink() throws {
        // N3: Use a symlink inside FileManager.default.temporaryDirectory instead of hardcoded /tmp.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("p32-root-\(UUID().uuidString)", isDirectory: true)
        let realParent = root.appendingPathComponent("real", isDirectory: true)
        let linkParent = root.appendingPathComponent("alias")
        let realLedgerDir = realParent.appendingPathComponent("ledger", isDirectory: true)
        let aliasLedgerDir = linkParent.appendingPathComponent("ledger", isDirectory: true)
        try FileManager.default.createDirectory(at: realLedgerDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkParent, withDestinationURL: realParent)
        defer { try? FileManager.default.removeItem(at: root) }

        var marker: Date?
        let clock = FlintClock(
            now: Date.init, monotonic: { ProcessInfo.processInfo.systemUptime },
            bootSessionID: { "boot-p32" }, calendar: { .current }
        )
        let outer = FlintProtectionLedger(
            directory: aliasLedgerDir, clock: clock, lockTimeout: 0.2,
            initializedMarker: { marker }, setInitializedMarker: { marker = $0 }
        )
        let inner = FlintProtectionLedger(
            directory: realLedgerDir, clock: clock, lockTimeout: 0.2,
            initializedMarker: { marker }, setInitializedMarker: { marker = $0 }
        )

        var innerError: FlintLedgerError?
        _ = outer.transaction { _ in
            if case let .failure(err) = inner.transaction({ _ in }) {
                innerError = err
            }
        }
        XCTAssertEqual(innerError, .nested)

        let symDir = FileManager.default.temporaryDirectory.appendingPathComponent("p32-sym-\(UUID().uuidString)", isDirectory: true)
        let decoy = FileManager.default.temporaryDirectory.appendingPathComponent("p32-decoy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: decoy.path, contents: Data())
        defer {
            try? FileManager.default.removeItem(at: symDir)
            try? FileManager.default.removeItem(at: decoy)
        }
        try FileManager.default.createSymbolicLink(
            at: symDir.appendingPathComponent("ledger.lock"), withDestinationURL: decoy
        )
        var symMarker: Date?
        let symLedger = FlintProtectionLedger(
            directory: symDir, clock: clock, lockTimeout: 0.05,
            initializedMarker: { symMarker }, setInitializedMarker: { symMarker = $0 }
        )
        if case .failure(.unavailable) = symLedger.read() {
            // Expected: O_NOFOLLOW rejected symlink.
        } else {
            XCTFail("ledger.lock symlink must fail closed with .unavailable")
        }
    }

    // MARK: - P3-3: Cross-process coherence for RetainedProtection & ActivityRegistration state

    func testP3_3_RetainedProtectionAndActivityDefinitionsUseRuleIndexCoherently() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("p33-coh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "FlintHardeningBatch3ATests.p33.\(UUID().uuidString)"
        let writer = try XCTUnwrap(IndexedTestDefaults(suiteName: suite, directory: dir))
        let reader = try XCTUnwrap(IndexedTestDefaults(suiteName: suite, directory: dir))
        defer { writer.removePersistentDomain(forName: suite) }

        let end = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(FlintRetainedProtection.save(
            ["flint.rule.a": .init(endsAt: end, cleared: false)],
            prefix: "flint.rule.", to: writer
        ))
        XCTAssertEqual(
            FlintRetainedProtection.load(from: reader),
            .available(["flint.rule.a": .init(endsAt: end, cleared: false)])
        )

        // B4 (P3-3c): Blocking staging file forces FlintRuleIndex.publish to fail;
        // FlintRetainedProtection.save MUST return false and preserve existing receipts.
        let stageBlocker = dir.appendingPathComponent("flint-rule-index.v1.stage")
        try FileManager.default.createDirectory(at: stageBlocker, withIntermediateDirectories: true)
        XCTAssertFalse(FlintRetainedProtection.save(
            ["flint.rule.b": .init(endsAt: end, cleared: false)],
            prefix: "flint.rule.", to: writer
        ), "FlintRetainedProtection.save must return false when FlintRuleIndex.publish fails")
        try FileManager.default.removeItem(at: stageBlocker)
        XCTAssertEqual(
            FlintRetainedProtection.load(from: reader),
            .available(["flint.rule.a": .init(endsAt: end, cleared: false)])
        )

        let sched = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 9, minute: 0),
            intervalEnd: DateComponents(hour: 17, minute: 0),
            repeats: true
        )
        let def = FlintActivityDefinition(schedule: sched, events: [:])
        FlintActivityDefinition.save(["flint.rule.a": def], to: writer)
        XCTAssertEqual(FlintActivityDefinition.load(from: reader)["flint.rule.a"], def)

        let rule = FlintScheduleRule(
            id: "a", name: "Work", schedule: .init(startHour: 9, endHour: 17),
            protection: .init(timeZoneID: "UTC")
        )
        FlintScheduleRegistrationState.save([rule], observed: [rule.monitorName], to: writer)
        XCTAssertEqual(FlintScheduleRegistrationState.load(from: reader)[rule.monitorName]?.id, "a")
    }
}
