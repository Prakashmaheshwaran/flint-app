import XCTest
@testable import FlintCore

final class InstagramRetryLifecycleTests: XCTestCase {
    private final class Pool {
        var names = Set<String>()
        var stops: [Set<String>] = []
        var denied = Set<String>()
        var failedStops = Set<String>()

        init(free: Int) {
            occupy(leaving: free)
        }

        func occupy(leaving free: Int) {
            names = names.filter { $0.hasPrefix(InstagramCycle.prefix) }
            names.formUnion((0..<(InstagramRegistration.limit - free)).map { "other.\($0)" })
        }

        func ensure(_ item: InstagramRegistration.Monitor) -> Bool {
            guard !denied.contains(item.name),
                  names.contains(item.name) || names.count < InstagramRegistration.limit else {
                return false
            }
            names.insert(item.name)
            return true
        }

        func stop(_ retired: Set<String>) {
            XCTAssertTrue(retired.allSatisfy { $0.hasPrefix(InstagramCycle.prefix) })
            XCTAssertFalse(retired.contains(InstagramCycle.prefix + "unowned"))
            stops.append(retired)
            names.subtract(retired.subtracting(failedStops))
        }

        func addForeignPrefix() {
            names.remove("other.0")
            names.insert(InstagramCycle.prefix + "unowned")
        }

        var foreign: Set<String> {
            names.filter { $0.hasPrefix("other.") || $0 == InstagramCycle.prefix + "unowned" }
        }
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }

    private func instant(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 3) -> FlintLedgerInstant {
        let date = calendar.date(from: .init(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        return .init(wall: date, monotonic: date.timeIntervalSince1970, bootID: "boot")
    }

    private func enabled(_ now: FlintLedgerInstant) -> InstagramCycle {
        var value = InstagramCycle(token: Data([1]), now: now, calendar: calendar)
        value.installing = false
        return value
    }

    private func assertAdmission(_ cycle: InstagramCycle, activity: String, expected: Bool,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(cycle.admitsCallback(activity), expected, file: file, line: line)
        #if canImport(DeviceActivity) && canImport(FamilyControls) && canImport(ManagedSettings)
        if #available(iOS 17.4, *) {
            XCTAssertEqual(FlintInstagram.admitsCallback(activity, for: cycle), expected, file: file, line: line)
        }
        #endif
    }

    // MARK: - Case 1: Multi-pass replace after failed project/commit & scarce capacity

    func testReplaceAfterFailedProjectOrCommitStopsRetiredSpentAndSecondRetryUnderScarceCapacity() throws {
        for failAtCommit in [false, true] {
            let pool = Pool(free: 7)
            pool.addForeignPrefix()
            let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
            pool.names.remove("other.1")
            pool.names.insert(foreignRetry)

            var cycle = enabled(instant(3, 12))
            XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
                inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
                prepare: { true }, finish: { $0 }, stop: pool.stop
            ))

            // Reduce to 6 Flint slots (14 foreign monitors) and start cooldown.
            pool.occupy(leaving: 6)
            pool.addForeignPrefix()
            pool.names.remove("other.1")
            pool.names.insert(foreignRetry)
            let scarceForeign = pool.foreign.union([foreignRetry])
            XCTAssertEqual(scarceForeign.count, 14)
            // Remove distant window so initial live set is night + day + morning + spent (4 Flint slots, 18/20).
            let initialDistant = cycle.windows![2].meter
            pool.names.remove(initialDistant)
            XCTAssertEqual(pool.names.count, 18)

            let spent = cycle.meter
            cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
            let r0 = try XCTUnwrap(cycle.retry)

            // Install and confirm R0 while primary, backup, and distant window are unavailable (5 Flint slots, 19/20).
            pool.denied = [cycle.meter, cycle.backup, initialDistant]
            let r0Plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
            XCTAssertTrue(r0Plan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
                XCTAssertFalse(result.canRetire)
                return true
            }, commit: { result in
                cycle.commitRegistration(result, plan: r0Plan, observed: pool.names)
                return true
            }, stop: pool.stop))
            XCTAssertEqual(cycle.retryReceipt?.name, r0)
            XCTAssertFalse(pool.names.contains(initialDistant))
            XCTAssertEqual(pool.names.count, 19)

            // R0 fires -> advance plans R1 and displaces R0.
            cycle.advance(instant(3, 12, 11), calendar: calendar, activity: r0, threshold: r0 + ".event")
            let r1 = try XCTUnwrap(cycle.retry)
            XCTAssertNotEqual(r0, r1)
            XCTAssertNil(cycle.retryReceipt)
            XCTAssertEqual(cycle.displaced, [spent, r0])

            // First replace attempt installs R1 into the last free slot (20/20) then fails project or commit.
            pool.denied = [cycle.meter, cycle.backup]
            pool.stops.removeAll()
            let failedPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 11).wall)
            let failedResult = failedPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
                XCTAssertTrue(result.keep.contains(r1))
                return failAtCommit
            }, commit: { _ in
                false
            }, stop: pool.stop)
            XCTAssertFalse(failedResult)
            XCTAssertTrue(pool.stops.isEmpty, "Failed project/commit must never stop R0 or spent")
            XCTAssertTrue(pool.names.contains(r0))
            XCTAssertTrue(pool.names.contains(r1))
            XCTAssertEqual(pool.names.count, InstagramRegistration.limit)
            XCTAssertNil(cycle.retryReceipt)

            // Primary and backup are now healthy, but inventory is full (20/20).
            // Pass 1 retains R1 and stops R0; Pass 2 installs primary and MUST stop spent + R1;
            // Pass 3 uses the released slots for backup and distant window.
            pool.denied = []
            pool.stops.removeAll()
            let recoveryPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 12).wall)
            var commitCount = 0
            XCTAssertTrue(recoveryPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in
                true
            }, commit: { result in
                commitCount += 1
                cycle.commitRegistration(result, plan: recoveryPlan, observed: pool.names)
                return true
            }, stop: pool.stop))
            cycle.pruneAbsent(from: pool.names)

            XCTAssertGreaterThanOrEqual(commitCount, 2)
            XCTAssertTrue(pool.stops.contains([r0]))
            XCTAssertTrue(pool.stops.contains([spent, r1]), "Second restored commit must run stop for spent + R1")
            XCTAssertFalse(pool.names.contains(r0))
            XCTAssertFalse(pool.names.contains(r1))
            XCTAssertFalse(pool.names.contains(spent))
            XCTAssertTrue(pool.names.contains(cycle.meter))
            XCTAssertTrue(pool.names.contains(cycle.backup))
            XCTAssertFalse(cycle.needsRepair)
            XCTAssertFalse(cycle.wakeUnavailable)
            XCTAssertNil(cycle.retryReceipt)
            XCTAssertNil(cycle.displaced)
            XCTAssertNil(cycle.cleanup)
            XCTAssertLessThanOrEqual(pool.names.count, InstagramRegistration.limit)
            XCTAssertTrue(scarceForeign.isSubset(of: pool.names))
            XCTAssertEqual(pool.foreign.union([foreignRetry]), scarceForeign)
        }
    }

    func testReplaceInterruptedWriteOnSecondRestoredCommitNeverStopsSpentOrSecondRetry() throws {
        for failSecondCommit in [false, true] {
            let pool = Pool(free: 6)
            pool.addForeignPrefix()
            let foreign = pool.foreign

            var cycle = enabled(instant(3, 12))
            let distant = cycle.windows![2].meter
            // Seed night, day, morning, spent (4 Flint slots, 18/20).
            pool.names.formUnion([cycle.night, cycle.daytime, cycle.windows![1].meter, cycle.meter])
            XCTAssertEqual(pool.names.count, 18)

            let spent = cycle.meter
            cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
            let r0 = try XCTUnwrap(cycle.retry)
            // Keep distant window absent during R0 installation so R1 fills slot 20/20 without pre-pass reclaim.
            pool.denied = [cycle.meter, cycle.backup, distant]
            let r0Plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
            XCTAssertTrue(r0Plan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
                cycle.commitRegistration(result, plan: r0Plan, observed: pool.names)
                return true
            }, stop: pool.stop))
            XCTAssertFalse(pool.names.contains(distant))
            XCTAssertEqual(pool.names.count, 19)

            cycle.advance(instant(3, 12, 11), calendar: calendar, activity: r0, threshold: r0 + ".event")
            let r1 = try XCTUnwrap(cycle.retry)
            // Freshly install R1 in Pass 1 (not in initial inventory) while primary/backup fail once, then recover on Pass 2.
            var r0Stopped = false
            pool.denied = []
            pool.stops.removeAll()
            let plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 11).wall)
            var commitIndex = 0
            let settled = plan.replace(inventory: pool.names, ensure: { item in
                if !r0Stopped && (item.name == cycle.meter || item.name == cycle.backup) {
                    return false
                }
                return pool.ensure(item)
            }, project: { _ in
                if r0Stopped && !failSecondCommit { return false }
                return true
            }, commit: { result in
                commitIndex += 1
                if commitIndex == 2 && failSecondCommit { return false }
                cycle.commitRegistration(result, plan: plan, observed: pool.names)
                return true
            }, stop: { names in
                if names.contains(r0) { r0Stopped = true }
                pool.stop(names)
            })

            XCTAssertFalse(settled)
            XCTAssertEqual(pool.stops, [[r0]])
            XCTAssertFalse(pool.names.contains(r0))
            XCTAssertTrue(pool.names.contains(spent), "Interrupted second write must not stop spent")
            XCTAssertTrue(pool.names.contains(r1), "Interrupted second write must not stop R1")
            XCTAssertEqual(cycle.retryReceipt?.name, r1)
            XCTAssertEqual(pool.foreign, foreign)

            // Healthy recovery retires both spent and R1 cleanly.
            pool.stops.removeAll()
            let finishPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 12).wall)
            XCTAssertTrue(finishPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.canRetire }, commit: { result in
                cycle.commitRegistration(result, plan: finishPlan, observed: pool.names)
                return true
            }, stop: pool.stop))
            cycle.pruneAbsent(from: pool.names)
            XCTAssertFalse(pool.names.contains(spent))
            XCTAssertFalse(pool.names.contains(r1))
            XCTAssertTrue(pool.names.contains(cycle.meter))
            XCTAssertTrue(pool.names.contains(cycle.backup))
            XCTAssertNil(cycle.retryReceipt)
            XCTAssertNil(cycle.displaced)
            XCTAssertNil(cycle.cleanup)
            XCTAssertEqual(pool.foreign, foreign)
        }
    }

    func testReplaceFreshPassOneRetryRetiredInPassTwoAndInterruptedStopTerminatesCleanly() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreign = pool.foreign

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
        let r0 = try XCTUnwrap(cycle.retry)
        pool.denied = [cycle.meter, cycle.backup]
        let r0Plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(r0Plan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: r0Plan, observed: pool.names)
            return true
        }, stop: pool.stop))

        cycle.advance(instant(3, 12, 11), calendar: calendar, activity: r0, threshold: r0 + ".event")
        let r1 = try XCTUnwrap(cycle.retry)
        // Drop distant window so deficit == 0 and no pre-pass reclaim runs.
        pool.names.remove(cycle.windows![2].meter)

        // R1 is NOT in initial inventory; Pass 1 installs R1 and stops R0, Pass 2 recovers primary+backup
        // and attempts to stop [spent, R1] (which is interrupted/fails without removing from OS).
        pool.denied = []
        pool.failedStops = [spent, r1]
        pool.stops.removeAll()
        let plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 11).wall)
        XCTAssertTrue(plan.replace(inventory: pool.names, ensure: { item in
            if !pool.stops.contains([r0]) && (item.name == cycle.meter || item.name == cycle.backup) {
                return false
            }
            return pool.ensure(item)
        }, project: { _ in
            true
        }, commit: { result in
            cycle.commitRegistration(result, plan: plan, observed: pool.names)
            return true
        }, stop: pool.stop))

        // Must stop R0 in pass 1 and [spent, R1] in pass 2, never looping or duplicating stops.
        XCTAssertEqual(pool.stops, [[r0], [spent, r1]])
        XCTAssertFalse(pool.names.contains(r0))
        XCTAssertTrue(pool.names.contains(spent))
        XCTAssertTrue(pool.names.contains(r1))
        XCTAssertEqual(cycle.displaced, [spent, r1])
        XCTAssertEqual(cycle.cleanup, [spent, r1])
        XCTAssertNil(cycle.retryReceipt)
        XCTAssertEqual(pool.foreign, foreign)

        // Subsequent recovery clears both via priorCleanup once stop works again.
        pool.failedStops = []
        pool.stops.removeAll()
        let nextPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 12).wall)
        XCTAssertTrue(nextPlan.priorCleanup.contains(spent))
        XCTAssertTrue(nextPlan.priorCleanup.contains(r1))
        XCTAssertTrue(nextPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.ready }, commit: { result in
            cycle.commitRegistration(result, plan: nextPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        cycle.pruneAbsent(from: pool.names)
        XCTAssertFalse(pool.names.contains(spent))
        XCTAssertFalse(pool.names.contains(r1))
        XCTAssertNil(cycle.displaced)
        XCTAssertNil(cycle.cleanup)
        XCTAssertEqual(pool.foreign, foreign)
    }

    // MARK: - Case 2: Post-commit pre-stop callback admission

    func testCallbackAdmissionAfterReadyCommitBeforeStopAdmitsLiveCleanupAndRejectsForeignOrTamperedNames() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        pool.names.remove("other.1")
        pool.names.insert(foreignRetry)

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
        let installedRetry = try XCTUnwrap(cycle.retry)

        // Install and confirm retry while primary/backup are denied.
        pool.denied = [cycle.meter, cycle.backup]
        let retryPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(retryPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: retryPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertEqual(cycle.retryReceipt?.name, installedRetry)

        // Corrupt retryAnchor so installedRetry is not in cycle.names, then commit ready recovery with interrupted stop.
        cycle.retryAnchor = Date(timeIntervalSince1970: 1e21)
        pool.denied = []
        pool.failedStops = [spent, installedRetry]
        let recoverPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 10).wall)
        XCTAssertTrue(recoverPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.ready }, commit: { result in
            cycle.commitRegistration(result, plan: recoverPlan, observed: pool.names)
            return true
        }, stop: pool.stop))

        // Post-commit, pre-stop state: ready, pending == false, needsRepair == false, retired == false,
        // retryReceipt == nil, but spent + installedRetry are still live in displaced/cleanup.
        XCTAssertEqual(cycle.pending, false)
        XCTAssertFalse(cycle.needsRepair)
        XCTAssertFalse(cycle.retired)
        XCTAssertNil(cycle.retryReceipt)
        XCTAssertFalse(cycle.names.contains(spent))
        XCTAssertFalse(cycle.names.contains(installedRetry))
        XCTAssertEqual(cycle.displaced, [spent, installedRetry])
        XCTAssertEqual(cycle.cleanup, [spent, installedRetry])

        // Exact live displaced/cleanup callbacks and active monitors MUST be admitted.
        assertAdmission(cycle, activity: spent, expected: true)
        assertAdmission(cycle, activity: installedRetry, expected: true)
        assertAdmission(cycle, activity: cycle.meter, expected: true)
        assertAdmission(cycle, activity: cycle.backup, expected: true)
        assertAdmission(cycle, activity: cycle.night, expected: true)
        assertAdmission(cycle, activity: cycle.daytime, expected: true)

        // Stale, foreign, and unowned names MUST be rejected even while cleanup is pending.
        let sameGenForeign = InstagramCycle.retryName(generation: cycle.generation, suffix: 999)
        assertAdmission(cycle, activity: InstagramCycle.prefix + "unowned", expected: false)
        assertAdmission(cycle, activity: foreignRetry, expected: false)
        assertAdmission(cycle, activity: sameGenForeign, expected: false)
        assertAdmission(cycle, activity: "other.0", expected: false)
        assertAdmission(cycle, activity: "flint.schedule.1", expected: false)

        // Tampered non-Instagram names in displaced/cleanup and tampered retryReceipt MUST be rejected.
        var tampered = cycle
        tampered.displaced?.insert("other.0")
        tampered.cleanup?.insert("flint.schedule.1")
        tampered.retryReceipt = .init(owner: UUID(), generation: cycle.generation, suffix: 77)
        assertAdmission(tampered, activity: "other.0", expected: false)
        assertAdmission(tampered, activity: "flint.schedule.1", expected: false)
        assertAdmission(tampered, activity: try XCTUnwrap(tampered.retryReceipt?.name), expected: false)
        tampered.retryReceipt = .init(owner: cycle.id, generation: cycle.generation, suffix: 0,
                                      name: InstagramCycle.prefix + "unowned")
        assertAdmission(tampered, activity: InstagramCycle.prefix + "unowned", expected: false)

        // Once stops complete and pruneAbsent runs, previously displaced names are rejected while healthy active names stay admitted.
        pool.failedStops = []
        pool.stop([spent, installedRetry])
        cycle.pruneAbsent(from: pool.names)
        XCTAssertNil(cycle.displaced)
        XCTAssertNil(cycle.cleanup)
        assertAdmission(cycle, activity: spent, expected: false)
        assertAdmission(cycle, activity: installedRetry, expected: false)
        assertAdmission(cycle, activity: cycle.meter, expected: true)
        assertAdmission(cycle, activity: cycle.backup, expected: true)
    }

    // MARK: - Case 3: Confirmed receipt re-anchoring when retryAnchor is corrupt or diverged

    func testConfirmedReceiptReanchorsInAdvanceWhenRetryAnchorCorruptOrDiverged() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        pool.names.remove("other.1")
        pool.names.insert(foreignRetry)
        let foreign = pool.foreign.union([foreignRetry])

        var base = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(base, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = base.meter
        base.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: base.event)
        let originalWake = try XCTUnwrap(base.wake)
        let r0 = try XCTUnwrap(base.retry)

        pool.denied = [base.meter, base.backup]
        let plan = InstagramRegistration(base, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(plan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            base.commitRegistration(result, plan: plan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertTrue(base.wakeUnavailable)
        XCTAssertEqual(base.retryReceipt?.name, r0)

        let fireTime = instant(3, 12, 11)
        let divergedAnchors: [Date] = [
            Date(timeIntervalSince1970: 1e21),
            Date(timeIntervalSince1970: -1e21),
            .distantFuture,
            .distantPast,
            Date(timeIntervalSince1970: .nan),
            instant(3, 12, 8).wall,  // finite diverged != fireTime
            fireTime.wall            // finite diverged == fireTime (same bitPattern)
        ]

        for anchor in divergedAnchors {
            var cycle = base
            cycle.retryAnchor = anchor
            assertAdmission(cycle, activity: r0, expected: true)

            // Wrong thresholds must never re-anchor.
            cycle.advance(fireTime, calendar: calendar, activity: r0, threshold: nil)
            XCTAssertEqual(cycle.retryReceipt?.name, r0)
            cycle.advance(fireTime, calendar: calendar, activity: r0, threshold: r0 + ".repair")
            XCTAssertEqual(cycle.retryReceipt?.name, r0)
            cycle.advance(fireTime, calendar: calendar, activity: foreignRetry, threshold: foreignRetry + ".event")
            XCTAssertEqual(cycle.retryReceipt?.name, r0)
            XCTAssertEqual(cycle.wake, originalWake)

            // Confirmed receipt threshold re-anchors retryAnchor to fireTime.wall, displaces R0, clears receipt,
            // and preserves original cooldown deadline.
            cycle.advance(fireTime, calendar: calendar, activity: r0, threshold: r0 + ".event")
            XCTAssertEqual(cycle.retryAnchor, fireTime.wall)
            XCTAssertEqual(cycle.wake, originalWake)
            XCTAssertNil(cycle.retryReceipt)
            XCTAssertTrue(cycle.displaced?.contains(r0) == true)
            let r1 = try XCTUnwrap(cycle.retry)
            XCTAssertNotEqual(r1, r0)

            // Subsequent replacement installs R1 and retires R0 while preserving foreign timers.
            let nextPool = Pool(free: 7)
            nextPool.names = pool.names
            nextPool.denied = [cycle.meter, cycle.backup]
            let nextPlan = InstagramRegistration(cycle, calendar: calendar, now: fireTime.wall)
            XCTAssertEqual(nextPlan.retry?.name, r1)
            XCTAssertTrue(nextPlan.replace(inventory: nextPool.names, ensure: nextPool.ensure, project: { _ in true }, commit: { result in
                cycle.commitRegistration(result, plan: nextPlan, observed: nextPool.names)
                return true
            }, stop: nextPool.stop))
            cycle.pruneAbsent(from: nextPool.names)
            XCTAssertFalse(nextPool.names.contains(r0))
            XCTAssertTrue(nextPool.names.contains(r1))
            XCTAssertEqual(cycle.retryReceipt?.name, r1)
            XCTAssertTrue(foreign.isSubset(of: nextPool.names))
        }

        // Control: no receipt yet (validRetryReceipt == nil) with healthy retryAnchor still re-anchors when wakeUnavailable.
        var unreceipted = base
        unreceipted.retryReceipt = nil
        unreceipted.advance(fireTime, calendar: calendar, activity: r0, threshold: r0 + ".event")
        XCTAssertEqual(unreceipted.retryAnchor, fireTime.wall)
        XCTAssertTrue(unreceipted.displaced?.contains(r0) == true)
        XCTAssertNotEqual(unreceipted.retry, r0)

        // Control: healthy cooldown (wakeUnavailable == false) must NOT re-anchor on retry threshold.
        var healthy = base
        healthy.wakeUnavailable = false
        let beforeHealthy = healthy.retryAnchor
        healthy.advance(fireTime, calendar: calendar, activity: r0, threshold: r0 + ".event")
        XCTAssertEqual(healthy.retryAnchor, beforeHealthy)
        XCTAssertEqual(healthy.retryReceipt?.name, r0)

        // Control: tampered receipt must NOT re-anchor when retryAnchor is corrupt.
        var tampered = base
        tampered.retryAnchor = Date(timeIntervalSince1970: 1e21)
        tampered.retryReceipt = .init(owner: UUID(), generation: tampered.generation, suffix: 0)
        let tamperedName = try XCTUnwrap(tampered.retryReceipt?.name)
        tampered.advance(fireTime, calendar: calendar, activity: tamperedName, threshold: tamperedName + ".event")
        XCTAssertNil(tampered.retry)
        XCTAssertEqual(tampered.wake, originalWake)
    }

    // MARK: - Case 4: Intact retry priorCleanup & unready commit cleanup retention

    func testIntactRetryPriorCleanupAndUnreadyCommitPreserveCleanupWithoutRetiringLastRecovery() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        pool.names.remove("other.1")
        pool.names.insert(foreignRetry)
        let foreign = pool.foreign.union([foreignRetry])

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
        let intactRetry = try XCTUnwrap(cycle.retry)

        // Install and confirm intactRetry while primary/backup are denied.
        pool.denied = [cycle.meter, cycle.backup]
        let retryPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(retryPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: retryPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertEqual(cycle.retryReceipt?.name, intactRetry)

        // Primary + backup recover (canRetire == true), but stop of [spent, intactRetry] is interrupted.
        // Note: retryAnchor is INTACT, so cycle.names STILL contains intactRetry.
        pool.denied = []
        pool.failedStops = [spent, intactRetry]
        let recoverPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 10).wall)
        XCTAssertTrue(recoverPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.canRetire }, commit: { result in
            cycle.commitRegistration(result, plan: recoverPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertTrue(cycle.names.contains(intactRetry))
        XCTAssertFalse(cycle.wakeUnavailable)
        XCTAssertTrue(cycle.usageRegistered)
        XCTAssertNil(cycle.retryReceipt)
        XCTAssertEqual(cycle.cleanup, [spent, intactRetry])
        XCTAssertEqual(cycle.displaced, [spent, intactRetry])

        // 1. Next plan MUST include intactRetry (and spent) in priorCleanup despite cycle.names containing intactRetry.
        let followUpPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 11).wall)
        XCTAssertTrue(followUpPlan.priorCleanup.contains(intactRetry),
                      "Retired intact retry must not be omitted from priorCleanup via subtracting(cycle.names)")
        XCTAssertTrue(followUpPlan.priorCleanup.contains(spent))

        // 2. If stop fails again AND next commit is UNREADY (night transiently fails, primary+backup stay live),
        // cleanup MUST NOT be lost.
        var unreadyCycle = cycle
        let unreadyPool = Pool(free: 7)
        unreadyPool.names = pool.names
        unreadyPool.failedStops = [spent, intactRetry]
        unreadyPool.denied = [unreadyCycle.night]
        let unreadyPlan = InstagramRegistration(unreadyCycle, calendar: calendar, now: instant(3, 12, 11).wall)
        XCTAssertTrue(unreadyPlan.replace(inventory: unreadyPool.names, ensure: unreadyPool.ensure, project: { result in
            XCTAssertFalse(result.canRetire)
            XCTAssertFalse(result.ready)
            XCTAssertTrue(result.meter && result.wake)
            return true
        }, commit: { result in
            unreadyCycle.commitRegistration(result, plan: unreadyPlan, observed: unreadyPool.names)
            return true
        }, stop: unreadyPool.stop))
        XCTAssertEqual(unreadyCycle.cleanup, [spent, intactRetry],
                       "Already-committed cleanup must not be lost on an unready commit while meter+wake stay verified")
        XCTAssertEqual(unreadyCycle.displaced, [spent, intactRetry])

        // Once night and stop recover, priorCleanup stops both spent and intactRetry cleanly.
        unreadyPool.denied = []
        unreadyPool.failedStops = []
        let finalPlan = InstagramRegistration(unreadyCycle, calendar: calendar, now: instant(3, 12, 12).wall)
        XCTAssertTrue(finalPlan.priorCleanup.contains(intactRetry))
        XCTAssertTrue(finalPlan.priorCleanup.contains(spent))
        XCTAssertTrue(finalPlan.replace(inventory: unreadyPool.names, ensure: unreadyPool.ensure, project: { $0.ready }, commit: { result in
            unreadyCycle.commitRegistration(result, plan: finalPlan, observed: unreadyPool.names)
            return true
        }, stop: unreadyPool.stop))
        unreadyCycle.pruneAbsent(from: unreadyPool.names)
        XCTAssertFalse(unreadyPool.names.contains(intactRetry))
        XCTAssertFalse(unreadyPool.names.contains(spent))
        XCTAssertNil(unreadyCycle.cleanup)
        XCTAssertNil(unreadyCycle.displaced)
        XCTAssertTrue(foreign.isSubset(of: unreadyPool.names))

        // 3. If primary+backup disappear and intactRetry is re-adopted into result.keep, it must leave cleanup/displaced
        // and be protected as the active recovery opportunity.
        var readopted = cycle
        let readoptPool = Pool(free: 7)
        readoptPool.names = pool.names
        readoptPool.names.remove(readopted.meter)
        readoptPool.names.remove(readopted.backup)
        readoptPool.failedStops = [spent, intactRetry]
        readoptPool.denied = [readopted.meter, readopted.backup]
        let readoptPlan = InstagramRegistration(readopted, calendar: calendar, now: instant(3, 12, 11).wall)
        XCTAssertTrue(readoptPlan.replace(inventory: readoptPool.names, ensure: readoptPool.ensure, project: { result in
            XCTAssertTrue(result.keep.contains(intactRetry))
            return true
        }, commit: { result in
            readopted.commitRegistration(result, plan: readoptPlan, observed: readoptPool.names)
            return true
        }, stop: readoptPool.stop))
        XCTAssertEqual(readopted.retryReceipt?.name, intactRetry)
        XCTAssertFalse(readopted.cleanup?.contains(intactRetry) == true)
        XCTAssertFalse(readopted.displaced?.contains(intactRetry) == true)
        XCTAssertFalse(InstagramRegistration(readopted, calendar: calendar, now: instant(3, 12, 12).wall)
            .priorCleanup.contains(intactRetry))

        // 4. If primary, backup, AND intactRetry ALL fail ensure, cleanup must NOT retire the last recovery opportunity.
        var allLost = cycle
        let allLostPool = Pool(free: 7)
        allLostPool.names = pool.names
        allLostPool.names.remove(allLost.meter)
        allLostPool.names.remove(allLost.backup)
        allLostPool.failedStops = [spent, intactRetry]
        allLostPool.denied = [allLost.meter, allLost.backup, intactRetry]
        let allLostPlan = InstagramRegistration(allLost, calendar: calendar, now: instant(3, 12, 11).wall)
        XCTAssertTrue(allLostPlan.replace(inventory: allLostPool.names, ensure: allLostPool.ensure, project: { _ in true }, commit: { result in
            allLost.commitRegistration(result, plan: allLostPlan, observed: allLostPool.names)
            return true
        }, stop: allLostPool.stop))
        XCTAssertNil(allLost.cleanup)
        XCTAssertEqual(allLost.displaced, [spent, intactRetry])
        XCTAssertTrue(allLost.wakeUnavailable)
        XCTAssertFalse(InstagramRegistration(allLost, calendar: calendar, now: instant(3, 12, 12).wall)
            .priorCleanup.contains(intactRetry))

        // 5. Tampered cleanup entries (active receipt, unreceipted wakeUnavailable retry, essential monitors,
        // foreign/unowned names) must NEVER enter priorCleanup.
        var tamperedProtected = cycle
        tamperedProtected.wakeUnavailable = true
        tamperedProtected.usageRegistered = false
        tamperedProtected.retryReceipt = nil
        tamperedProtected.cleanup = [
            intactRetry,
            tamperedProtected.night,
            tamperedProtected.daytime,
            tamperedProtected.meter,
            tamperedProtected.backup,
            "other.0",
            InstagramCycle.prefix + "unowned",
            foreignRetry
        ]
        let tamperedPlan = InstagramRegistration(tamperedProtected, calendar: calendar, now: instant(3, 12, 12).wall)
        XCTAssertFalse(tamperedPlan.priorCleanup.contains(intactRetry), "Unreceipted retry while wakeUnavailable must stay protected")
        XCTAssertFalse(tamperedPlan.priorCleanup.contains(tamperedProtected.night))
        XCTAssertFalse(tamperedPlan.priorCleanup.contains(tamperedProtected.daytime))
        XCTAssertFalse(tamperedPlan.priorCleanup.contains(tamperedProtected.meter))
        XCTAssertFalse(tamperedPlan.priorCleanup.contains(tamperedProtected.backup))
        XCTAssertFalse(tamperedPlan.priorCleanup.contains("other.0"))
        XCTAssertFalse(tamperedPlan.priorCleanup.contains(InstagramCycle.prefix + "unowned"))
        XCTAssertFalse(tamperedPlan.priorCleanup.contains(foreignRetry))
    }

    func testUnreceiptedRetryFromFailedCommitIsTrackedAndCleanedUpOnInterruptedStop() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreign = pool.foreign

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
        let unreceiptedRetry = try XCTUnwrap(cycle.retry)

        // Failed commit leaves unreceiptedRetry live in OS with retryReceipt == nil.
        pool.denied = [cycle.meter, cycle.backup]
        let failedPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertFalse(failedPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { _ in
            false
        }, stop: pool.stop))
        XCTAssertTrue(pool.names.contains(unreceiptedRetry))
        XCTAssertNil(cycle.retryReceipt)

        // Recovery succeeds (canRetire == true) with interrupted stop: unreceiptedRetry must enter BOTH cleanup and displaced.
        pool.denied = []
        pool.failedStops = [spent, unreceiptedRetry]
        let recoverPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 6).wall)
        XCTAssertTrue(recoverPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.canRetire }, commit: { result in
            cycle.commitRegistration(result, plan: recoverPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertEqual(cycle.cleanup, [spent, unreceiptedRetry])
        XCTAssertEqual(cycle.displaced, [spent, unreceiptedRetry])
        assertAdmission(cycle, activity: unreceiptedRetry, expected: true)

        // Next recovery cleans up unreceiptedRetry via priorCleanup and preserves foreign monitors.
        pool.failedStops = []
        let cleanupPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 7).wall)
        XCTAssertTrue(cleanupPlan.priorCleanup.contains(unreceiptedRetry))
        XCTAssertTrue(cleanupPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.ready }, commit: { result in
            cycle.commitRegistration(result, plan: cleanupPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        cycle.pruneAbsent(from: pool.names)
        XCTAssertFalse(pool.names.contains(unreceiptedRetry))
        XCTAssertFalse(pool.names.contains(spent))
        XCTAssertNil(cycle.cleanup)
        XCTAssertNil(cycle.displaced)
        XCTAssertEqual(pool.foreign, foreign)
    }

    // MARK: - Cross-cutting invariants: time bounds & Emergency Pass disable

    func testRetryLifecyclePreservesTimeBoundsAndEmergencyPassDisableOwnership() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        pool.names.remove("other.1")
        pool.names.insert(foreignRetry)
        let foreign = pool.foreign.union([foreignRetry])

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
        let originalWake = try XCTUnwrap(cycle.wake)
        let r0 = try XCTUnwrap(cycle.retry)

        pool.denied = [cycle.meter, cycle.backup]
        let p0 = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(p0.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: p0, observed: pool.names)
            return true
        }, stop: pool.stop))

        // Corrupt retryAnchor, re-anchor via confirmed receipt callback, then disable via Emergency Pass before stop.
        cycle.retryAnchor = Date(timeIntervalSince1970: 1e21)
        cycle.advance(instant(3, 12, 11), calendar: calendar, activity: r0, threshold: r0 + ".event")
        XCTAssertEqual(cycle.wake, originalWake)
        XCTAssertEqual(cycle.shieldEnd(instant(3, 12, 11), calendar: calendar), originalWake)

        let r1 = try XCTUnwrap(cycle.retry)
        let p1 = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 11).wall)
        let interval = try XCTUnwrap(p1.retry?.interval)
        XCTAssertEqual(interval.start, instant(3, 12, 12).wall)
        XCTAssertEqual(interval.end, instant(3, 22, 30).wall)

        pool.failedStops = [r0]
        XCTAssertTrue(p1.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: p1, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertTrue(pool.names.contains(r0))
        XCTAssertTrue(pool.names.contains(r1))

        // Disable via Emergency Pass: owned must retain spent, r0, and r1 until teardown completes,
        // and teardown must never touch foreign monitors.
        cycle.disable()
        XCTAssertEqual(cycle.disabled, true)
        XCTAssertEqual(cycle.pending, true)
        XCTAssertTrue(cycle.owned.contains(spent))
        XCTAssertTrue(cycle.owned.contains(r0))
        XCTAssertTrue(cycle.owned.contains(r1))
        XCTAssertTrue(cycle.owned.isDisjoint(with: foreign))

        pool.failedStops = []
        pool.stop(pool.names.intersection(cycle.owned))
        XCTAssertTrue(cycle.owned.isDisjoint(with: pool.names))
        XCTAssertEqual(pool.names, foreign)
    }

    // MARK: - Independent ownership against foreign same-prefix cleanup-only entries

    func testForeignSamePrefixCleanupOnlyNeverCapturedByReplacementOrRetirements() throws {
        let pool = Pool(free: 7)
        let unowned = InstagramCycle.prefix + "unowned"
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        let foreignUsage = InstagramCycle.prefix + "usage." + UUID().uuidString
        let foreignNight = InstagramCycle.prefix + "night." + UUID().uuidString
        let foreignSamePrefix: Set<String> = [unowned, foreignRetry, foreignUsage, foreignNight]
        for (index, name) in foreignSamePrefix.sorted().enumerated() {
            pool.names.remove("other.\(index)")
            pool.names.insert(name)
        }
        let foreign = pool.names

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)

        // Include a legacy negative-suffix retry to confirm legacy whole-second suffixes remain valid in displaced.
        cycle.retryAnchor = Date(timeIntervalSince1970: -102.75)
        let r0 = try XCTUnwrap(cycle.retry)
        pool.denied = [cycle.meter, cycle.backup]
        let p0 = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(p0.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: p0, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertEqual(cycle.retryReceipt?.name, r0)

        // Advance to R1 (displacing legacy negative-suffix R0), then inject foreign same-prefix names into cleanup ONLY.
        cycle.advance(instant(3, 12, 11), calendar: calendar, activity: r0, threshold: r0 + ".event")
        let r1 = try XCTUnwrap(cycle.retry)
        cycle.cleanup = foreignSamePrefix.union([r0])

        // 1. Unready replacement (canRetire == false, R1 kept): retires R0 only, never foreign same-prefix cleanup entries.
        let p1 = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 11).wall)
        XCTAssertTrue(cycle.owned.isDisjoint(with: foreignSamePrefix))
        XCTAssertTrue(p1.priorCleanup.isDisjoint(with: foreignSamePrefix))
        XCTAssertTrue(p1.priorCleanup.contains(r0))
        pool.stops.removeAll()
        XCTAssertTrue(p1.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
            XCTAssertFalse(result.canRetire)
            XCTAssertTrue(result.keep.contains(r1))
            return true
        }, commit: { result in
            XCTAssertTrue(p1.retirements(result, inventory: pool.names).isDisjoint(with: foreignSamePrefix))
            cycle.commitRegistration(result, plan: p1, observed: pool.names)
            return true
        }, stop: { names in
            XCTAssertTrue(names.isDisjoint(with: foreignSamePrefix))
            pool.stop(names)
        }))
        XCTAssertFalse(pool.names.contains(r0), "Legacy negative-suffix displaced retry must still retire")
        XCTAssertTrue(pool.names.contains(r1))
        XCTAssertTrue(foreign.isSubset(of: pool.names))
        XCTAssertTrue((cycle.cleanup ?? []).isDisjoint(with: foreignSamePrefix))

        // 2. Full recovery (canRetire == true) with foreign same-prefix entries injected into cleanup ONLY:
        // retires spent + R1 and never stops or retains any foreign same-prefix entry.
        pool.denied = []
        cycle.cleanup = foreignSamePrefix
        let p2 = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 12).wall)
        XCTAssertTrue(cycle.owned.isDisjoint(with: foreignSamePrefix))
        XCTAssertTrue(p2.priorCleanup.isDisjoint(with: foreignSamePrefix))
        pool.stops.removeAll()
        var allRetired = Set<String>()
        XCTAssertTrue(p2.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.canRetire }, commit: { result in
            let retired = p2.retirements(result, inventory: pool.names)
            XCTAssertTrue(retired.isDisjoint(with: foreignSamePrefix))
            allRetired.formUnion(retired)
            cycle.commitRegistration(result, plan: p2, observed: pool.names)
            return true
        }, stop: { names in
            XCTAssertTrue(names.isDisjoint(with: foreignSamePrefix))
            pool.stop(names)
        }))
        cycle.pruneAbsent(from: pool.names)
        XCTAssertTrue(allRetired.contains(spent))
        XCTAssertTrue(allRetired.contains(r1))
        XCTAssertFalse(pool.names.contains(spent))
        XCTAssertFalse(pool.names.contains(r1))
        XCTAssertNil(cycle.cleanup)
        XCTAssertNil(cycle.displaced)
        XCTAssertTrue(foreign.isSubset(of: pool.names))

        // 3. Legacy cleanup-only intact retry (displaced == nil, wakeUnavailable == false, usageRegistered == true)
        // remains owned via cycle.retry and still enters priorCleanup.
        var legacyIntact = cycle
        legacyIntact.displaced = nil
        legacyIntact.cleanup = foreignSamePrefix.union([r1])
        let legacyPlan = InstagramRegistration(legacyIntact, calendar: calendar, now: instant(3, 12, 13).wall)
        XCTAssertTrue(legacyPlan.priorCleanup.contains(r1))
        XCTAssertTrue(legacyPlan.priorCleanup.isDisjoint(with: foreignSamePrefix))
    }

    func testForeignSamePrefixCleanupOnlyNeverCapturedByTeardownOrOrphaned() throws {
        let pool = Pool(free: 7)
        let unowned = InstagramCycle.prefix + "unowned"
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        let foreignUsage = InstagramCycle.prefix + "usage." + UUID().uuidString
        let foreignNight = InstagramCycle.prefix + "night." + UUID().uuidString
        let foreignSamePrefix: Set<String> = [unowned, foreignRetry, foreignUsage, foreignNight]
        for (index, name) in foreignSamePrefix.sorted().enumerated() {
            pool.names.remove("other.\(index)")
            pool.names.insert(name)
        }
        let foreign = pool.names

        var base = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(base, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = base.meter
        base.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: base.event)
        let r0 = try XCTUnwrap(base.retry)
        pool.denied = [base.meter, base.backup]
        let p0 = InstagramRegistration(base, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(p0.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            base.commitRegistration(result, plan: p0, observed: pool.names)
            return true
        }, stop: pool.stop))

        // Inject all foreign same-prefix names into cleanup ONLY, plus malformed same-prefix names into displaced.
        base.cleanup = foreignSamePrefix
        base.displaced?.formUnion([unowned, foreignNight])

        XCTAssertTrue(base.owned.contains(spent))
        XCTAssertTrue(base.owned.contains(r0))
        XCTAssertTrue(base.owned.isDisjoint(with: foreignSamePrefix))

        let replacement = enabled(instant(4, 11))
        XCTAssertTrue(base.orphaned(in: pool.names, current: nil).isDisjoint(with: foreignSamePrefix))
        XCTAssertTrue(base.orphaned(in: pool.names, current: replacement).isDisjoint(with: foreignSamePrefix))
        XCTAssertTrue(base.orphaned(in: pool.names, current: nil).contains(spent))
        XCTAssertTrue(base.orphaned(in: pool.names, current: nil).contains(r0))

        for isRetired in [false, true] {
            var teardown = base
            if isRetired { teardown.retired = true } else { teardown.disable() }
            let livePool = Pool(free: 7)
            livePool.names = pool.names
            let toStop = livePool.names.intersection(teardown.owned)
            XCTAssertTrue(toStop.contains(spent))
            XCTAssertTrue(toStop.contains(r0))
            XCTAssertTrue(toStop.isDisjoint(with: foreignSamePrefix))
            livePool.stop(toStop)
            XCTAssertTrue(teardown.owned.isDisjoint(with: livePool.names))
            XCTAssertEqual(livePool.names, foreign)
        }
    }

    func testForeignSamePrefixCleanupOnlyRejectedByCallbackAdmissionInReadyState() throws {
        let pool = Pool(free: 7)
        let unowned = InstagramCycle.prefix + "unowned"
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        let foreignUsage = InstagramCycle.prefix + "usage." + UUID().uuidString
        let foreignNight = InstagramCycle.prefix + "night." + UUID().uuidString
        let foreignSamePrefix: Set<String> = [unowned, foreignRetry, foreignUsage, foreignNight]
        for (index, name) in foreignSamePrefix.sorted().enumerated() {
            pool.names.remove("other.\(index)")
            pool.names.insert(name)
        }

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
        let intactRetry = try XCTUnwrap(cycle.retry)

        pool.failedStops = [spent]
        let plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(plan.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.ready }, commit: { result in
            cycle.commitRegistration(result, plan: plan, observed: pool.names)
            return true
        }, stop: pool.stop))

        // Ready state (pending == false, needsRepair == false, retired == false) with live owned spent + foreign cleanup-only entries.
        XCTAssertEqual(cycle.pending, false)
        XCTAssertFalse(cycle.needsRepair)
        XCTAssertFalse(cycle.retired)
        cycle.cleanup = foreignSamePrefix.union([spent, intactRetry])
        cycle.displaced?.formUnion([unowned, foreignNight])

        for foreignName in foreignSamePrefix {
            assertAdmission(cycle, activity: foreignName, expected: false)
        }
        assertAdmission(cycle, activity: spent, expected: true)
        assertAdmission(cycle, activity: intactRetry, expected: true)
        assertAdmission(cycle, activity: cycle.meter, expected: true)
        assertAdmission(cycle, activity: cycle.backup, expected: true)
        assertAdmission(cycle, activity: cycle.night, expected: true)
        assertAdmission(cycle, activity: cycle.daytime, expected: true)
    }

    func testPruneAbsentDropsForeignCleanupOnlyMalformedDisplacedAndTamperedReceiptEvenWhenObserved() throws {
        let pool = Pool(free: 7)
        let unowned = InstagramCycle.prefix + "unowned"
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        let foreignUsage = InstagramCycle.prefix + "usage." + UUID().uuidString
        let foreignNight = InstagramCycle.prefix + "night." + UUID().uuidString
        let foreignSamePrefix: Set<String> = [unowned, foreignRetry, foreignUsage, foreignNight]
        for (index, name) in foreignSamePrefix.sorted().enumerated() {
            pool.names.remove("other.\(index)")
            pool.names.insert(name)
        }

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
        let intactRetry = try XCTUnwrap(cycle.retry)

        pool.failedStops = [spent]
        let plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(plan.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.ready }, commit: { result in
            cycle.commitRegistration(result, plan: plan, observed: pool.names)
            return true
        }, stop: pool.stop))

        // Inject foreign cleanup-only entries, malformed displaced entries, and a tampered receipt whose name IS observed.
        cycle.cleanup = foreignSamePrefix.union([spent, "other.4"])
        cycle.displaced = [spent, unowned, foreignNight, "other.4", InstagramCycle.prefix + "retry.not-a-uuid.0"]
        cycle.retryReceipt = .init(owner: UUID(), generation: cycle.generation, suffix: 0, name: foreignRetry)

        // While foreign/malformed names AND spent remain observed, pruneAbsent strips every foreign/malformed/tampered entry
        // and retains only the live owned entry (spent).
        cycle.pruneAbsent(from: pool.names)
        XCTAssertEqual(cycle.displaced, [spent])
        XCTAssertEqual(cycle.cleanup, [spent])
        XCTAssertNil(cycle.retryReceipt)

        // Once spent leaves observed while foreign same-prefix entries remain live, pruneAbsent clears both sets to nil.
        pool.failedStops = []
        pool.stop([spent])
        cycle.pruneAbsent(from: pool.names)
        XCTAssertNil(cycle.displaced)
        XCTAssertNil(cycle.cleanup)
        XCTAssertTrue(foreignSamePrefix.isSubset(of: pool.names))
        XCTAssertTrue(cycle.names.contains(intactRetry))
    }

    func testAdvancePreservesAlreadyDisplacedIntactRetryAcrossWindowRollover() throws {
        let pool = Pool(free: 7)
        var cycle = enabled(instant(3, 22))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(
            inventory: { pool.names }, reserve: { true }, ensure: pool.ensure,
            prepare: { true }, finish: { $0 }, stop: pool.stop
        ))
        let spent = cycle.meter
        // Start cooldown at 22:20 -> wake at 22:45, spanning the 22:30 window boundary.
        cycle.advance(instant(3, 22, 20), calendar: calendar, activity: spent, threshold: cycle.event)
        let intactRetry = try XCTUnwrap(cycle.retry)

        // Install intactRetry, then recover primary+backup with interrupted stop so intactRetry stays in displaced
        // while still matching cycle.retry (and therefore cycle.names).
        pool.denied = [cycle.meter, cycle.backup]
        let retryPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 22, 20).wall)
        XCTAssertTrue(retryPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: retryPlan, observed: pool.names)
            return true
        }, stop: pool.stop))

        pool.denied = []
        pool.failedStops = [spent, intactRetry]
        let recoverPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 22, 25).wall)
        XCTAssertTrue(recoverPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.canRetire }, commit: { result in
            cycle.commitRegistration(result, plan: recoverPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertTrue(cycle.names.contains(intactRetry))
        XCTAssertEqual(cycle.displaced, [spent, intactRetry])

        // Drop a future window and advance during cooldown so prepareWindows changes cycle.names (previous != names)
        // while intactRetry remains in cycle.names. Existing displaced intactRetry MUST NOT be stripped.
        let beforeNames = cycle.names
        cycle.windows?.removeLast()
        XCTAssertNotEqual(cycle.names, beforeNames)
        cycle.advance(instant(3, 22, 31), calendar: calendar)
        XCTAssertTrue(cycle.cooling)
        XCTAssertTrue(cycle.names.contains(intactRetry))
        XCTAssertTrue(cycle.displaced?.contains(intactRetry) == true)
        XCTAssertTrue(cycle.displaced?.contains(spent) == true)
    }
}
