import XCTest
#if !INSTAGRAM_HOST
@testable import FlintCore
#endif

final class InstagramCycleTests: XCTestCase {
    private final class Pool {
        var names = Set<String>()
        var stops: [Set<String>] = []
        var attempts = 0
        var denied = Set<String>()
        init(free: Int) { occupy(leaving: free) }
        func occupy(leaving free: Int) {
            names = names.filter { $0.hasPrefix(InstagramCycle.prefix) }
            names.formUnion((0..<(20 - free)).map { "other.\($0)" })
        }
        func ensure(_ item: InstagramRegistration.Monitor) -> Bool {
            attempts += 1
            guard !denied.contains(item.name), names.contains(item.name) || names.count < 20 else { return false }
            names.insert(item.name)
            return true
        }
        func stop(_ retired: Set<String>) {
            XCTAssertTrue(retired.allSatisfy { $0.hasPrefix(InstagramCycle.prefix) })
            XCTAssertFalse(retired.contains(InstagramCycle.prefix + "unowned"))
            stops.append(retired)
            names.subtract(retired)
        }
        func addForeignPrefix() {
            names.remove("other.0")
            names.insert(InstagramCycle.prefix + "unowned")
        }
        var foreign: Set<String> {
            names.filter { $0.hasPrefix("other.") || $0 == InstagramCycle.prefix + "unowned" }
        }
    }

    func testSetupPeakAndCommitRaceDayAndNight() {
        for hour in [12, 23] {
            for free in 5...7 {
                let pool = Pool(free: free)
                pool.addForeignPrefix()
                let foreign = pool.foreign
                let cycle = enabled(instant(3, hour))
                let plan = InstagramRegistration(cycle, calendar: calendar)
                var reserved = false
                let ok = plan.setup(inventory: { pool.names }, reserve: { reserved = true; return true },
                    ensure: pool.ensure, prepare: { true }, finish: { ready in
                        XCTAssertTrue(ready)
                        XCTAssertEqual(pool.names.count, 20)
                        XCTAssertTrue(Set(cycle.reservations).isSubset(of: pool.names))
                        return ready
                    }, stop: pool.stop)
                XCTAssertEqual(ok, free == 7)
                XCTAssertEqual(reserved, free == 7)
                XCTAssertEqual(pool.foreign, foreign)
                if free < 7 {
                    XCTAssertEqual(pool.attempts, 0)
                    XCTAssertTrue(pool.stops.isEmpty)
                    XCTAssertEqual(pool.names, foreign)
                } else {
                    XCTAssertEqual(pool.names.subtracting(foreign), cycle.names)
                    XCTAssertEqual(pool.stops, [Set(cycle.reservations)])
                }
            }
            for race in 0...2 {
                let pool = Pool(free: 7)
                pool.addForeignPrefix()
                let cycle = enabled(instant(3, hour))
                let plan = InstagramRegistration(cycle, calendar: calendar)
                let ok = plan.setup(inventory: { pool.names }, reserve: {
                    if race == 0 { pool.names.insert("other.race") }
                    return true
                }, ensure: pool.ensure, prepare: {
                    if race == 1 {
                        pool.names.remove(cycle.reservations[0])
                        pool.names.insert("other.race")
                    }
                    return true
                }, finish: { ready in
                    XCTAssertEqual(ready, race == 2)
                    return false
                }, stop: pool.stop)
                XCTAssertFalse(ok)
                XCTAssertEqual(pool.names, pool.foreign)
                XCTAssertEqual(pool.foreign.count, race == 2 ? 13 : 14)
            }
        }
    }

    func testRepeatedReplacementUnderPressureAndRestart() throws {
        for free in 5...7 {
            let pool = Pool(free: 7)
            var cycle = enabled(instant(3, 11))
            XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(inventory: { pool.names },
                reserve: { true }, ensure: pool.ensure, prepare: { true }, finish: { $0 }, stop: pool.stop))
            pool.occupy(leaving: free)
            pool.addForeignPrefix()
            let foreign = pool.foreign
            let morning = cycle.windows![1].meter
            let protected: Set<String> = [morning, cycle.daytime, cycle.night]
            let distant = cycle.windows![2].meter
            func replace(_ now: FlintLedgerInstant) {
                let plan = InstagramRegistration(cycle, calendar: calendar, now: now.wall)
                var committed = false
                XCTAssertTrue(plan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
                    XCTAssertTrue(result.wake && result.meter)
                    XCTAssertTrue(protected.isSubset(of: pool.names))
                    return true
                }, commit: { result in
                    cycle.cleanup = plan.retirements(result, inventory: pool.names)
                    cycle.displaced = cycle.displaced?.intersection(pool.names)
                    cycle.needsRepair = !result.ready
                    committed = true
                    return true
                }, stop: { names in
                    if !committed { XCTAssertEqual(names, [distant]) }
                    XCTAssertTrue(names.isDisjoint(with: protected))
                    pool.stop(names)
                }))
                XCTAssertFalse(cycle.needsRepair)
                XCTAssertEqual(pool.foreign, foreign)
                XCTAssertTrue(pool.names.isSuperset(of: protected))
                XCTAssertTrue(pool.names.contains(cycle.meter))
                XCTAssertLessThanOrEqual(pool.names.count, 20)
            }
            for i in 0..<12 {
                let spent = cycle.meter
                let threshold = instant(3, 11 + i / 2, i % 2 * 30 + 5)
                cycle.advance(threshold, calendar: calendar, activity: spent, threshold: cycle.event)
                XCTAssertTrue(cycle.cooling)
                let wake = cycle.backup
                replace(threshold)
                XCTAssertTrue(pool.names.contains(wake))
                XCTAssertFalse(pool.names.contains(spent))
                XCTAssertEqual(pool.names.contains(distant), free >= 6)
                cycle = try JSONDecoder().decode(InstagramCycle.self, from: JSONEncoder().encode(cycle))
                replace(threshold)
                let end = instant(3, 11 + (i + 1) / 2, ((i + 1) % 2) * 30)
                cycle.advance(end, calendar: calendar, activity: wake)
                XCTAssertFalse(cycle.cooling)
                replace(end)
                XCTAssertFalse(pool.names.contains(wake))
                XCTAssertTrue(pool.names.contains(distant))
                XCTAssertEqual(pool.names.subtracting(foreign), cycle.names)
            }
            cycle.retired = true
            pool.stop(pool.names.intersection(cycle.owned))
            XCTAssertEqual(pool.names, foreign)
        }
    }

    func testInterruptedLowCapacityReplacement() throws {
        for cut in 0...2 {
            let pool = Pool(free: 5)
            pool.addForeignPrefix()
            let foreign = pool.foreign
            var cycle = enabled(instant(3, 12))
            XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).install(pool.ensure).ready)
            let spent = cycle.meter
            let morning = cycle.windows![1].meter
            cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
            let plan = InstagramRegistration(cycle, calendar: calendar)
            _ = plan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
                XCTAssertTrue(result.wake && result.meter)
                XCTAssertFalse(result.ready)
                return cut > 0
            }, commit: { result in
                if cut == 2 { cycle.cleanup = plan.retirements(result, inventory: pool.names) }
                return cut == 2
            }, stop: { names in
                if !names.contains(spent) { pool.stop(names) } // terminated after acknowledgement
            })
            XCTAssertTrue(pool.names.contains(spent))
            XCTAssertTrue(pool.names.contains(morning))
            cycle = try JSONDecoder().decode(InstagramCycle.self, from: JSONEncoder().encode(cycle))
            let restart = InstagramRegistration(cycle, calendar: calendar)
            XCTAssertTrue(restart.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.wake },
                commit: { _ in true }, stop: pool.stop))
            XCTAssertFalse(pool.names.contains(spent))
            XCTAssertTrue(pool.names.contains(morning))
            XCTAssertTrue(pool.names.contains(cycle.backup))
            XCTAssertEqual(pool.foreign, foreign)
        }
    }

    func testLateCompletionAfterRetirementCannotStopReplacementOrForeignActivity() {
        let old = enabled(instant(3, 12))
        let replacement = enabled(instant(4, 11))
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreign = pool.foreign
        XCTAssertTrue(InstagramRegistration(replacement, calendar: calendar).install(pool.ensure).ready)
        pool.names.insert(old.meter)
        XCTAssertTrue(old.orphaned(in: pool.names, current: old).isEmpty)
        XCTAssertEqual(old.orphaned(in: pool.names, current: nil), [old.meter])
        pool.stop(old.orphaned(in: pool.names, current: replacement))
        XCTAssertEqual(pool.names, foreign.union(replacement.names))
    }

    func testReducedCapacityStillArmsExpiry() {
        let pool = Pool(free: 7)
        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).install(pool.ensure).ready)
        let tomorrow = cycle.windows![1].meter
        let spent = cycle.meter
        pool.occupy(leaving: 5)
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
        let plan = InstagramRegistration(cycle, calendar: calendar)
        for minute in [5, 6] {
            _ = plan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
                XCTAssertTrue(result.wake, "No expiry at 12:0\(minute)")
                return true
            }, commit: { _ in true }, stop: pool.stop)
        }
        XCTAssertTrue(pool.names.contains(cycle.meter))
        XCTAssertTrue(pool.names.contains(cycle.backup))
        XCTAssertTrue(pool.names.contains(tomorrow))
        XCTAssertFalse(pool.names.contains(spent))
    }
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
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

    func testSelection() {
        for apps in 0...2 {
            for categories in 0...1 {
                for sites in 0...1 {
                    XCTAssertEqual(InstagramCycle.validSelection(apps: apps, categories: categories, sites: sites),
                                   apps == 1 && categories == 0 && sites == 0)
                }
            }
        }
    }

    func testRepeatedWindowsAndStaleEvents() throws {
        var cycle = enabled(instant(3, 11))
        var generations = Set<UUID>()
        for i in 0..<20 {
            let start = instant(3, 11 + i / 2, (i % 2) * 30)
            let threshold = instant(3, 11 + i / 2, (i % 2) * 30 + 5)
            let old = cycle
            XCTAssertTrue(generations.insert(old.generation).inserted)
            cycle.advance(start, calendar: calendar)
            cycle.advance(threshold, calendar: calendar, activity: old.meter, threshold: "wrong")
            XCTAssertEqual(cycle, old)
            cycle.advance(threshold, calendar: calendar, activity: old.meter, threshold: old.event)
            XCTAssertTrue(cycle.cooling)
            let rest = cycle
            cycle.advance(threshold, calendar: calendar, activity: old.meter, threshold: old.event)
            XCTAssertEqual(rest, cycle)
            let end = instant(3, 11 + (i + 1) / 2, ((i + 1) % 2) * 30)
            var early = end
            early.wall.addTimeInterval(-1)
            early.monotonic -= 1
            cycle.advance(early, calendar: calendar, activity: rest.meter)
            XCTAssertTrue(cycle.cooling)
            cycle = try JSONDecoder().decode(InstagramCycle.self, from: JSONEncoder().encode(cycle))
            cycle.advance(end, calendar: calendar, activity: rest.meter)
            XCTAssertFalse(cycle.cooling)
            XCTAssertNotEqual(old.event, cycle.event)
            let fresh = cycle
            cycle.advance(end, calendar: calendar, activity: old.meter, threshold: old.event)
            XCTAssertEqual(cycle, fresh)
        }
    }

    func testPrematureAndDelayed() {
        var cycle = enabled(instant(3, 12))
        let old = cycle
        cycle.advance(instant(3, 12, 4), calendar: calendar, activity: old.meter, threshold: old.event)
        XCTAssertFalse(cycle.cooling)
        XCTAssertNotEqual(old.generation, cycle.generation)
        let repaired = cycle
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: old.meter, threshold: old.event)
        XCTAssertEqual(cycle, repaired)
        cycle.advance(instant(4, 11, 5), calendar: calendar, activity: repaired.meter, threshold: repaired.event)
        XCTAssertFalse(cycle.cooling)
        XCTAssertNotEqual(cycle.generation, repaired.generation)
    }

    func testFailedWakeRepairRecoveryAndRetirement() {
        var cycle = enabled(instant(3, 22))
        cycle.advance(instant(3, 22, 20), calendar: calendar, activity: cycle.meter, threshold: cycle.event)
        let deadline = cycle.wake
        func shields(_ owner: InstagramCycle?, _ minute: Int, ready: Bool, enforcing: Bool = true) -> InstagramCycle.Shields {
            InstagramCycle.shields(owner: owner, enforcing: enforcing, at: instant(3, 22, minute),
                                   calendar: calendar, nightReady: true, meterReady: ready)
        }
        XCTAssertEqual(shields(cycle, 21, ready: false), .clear)
        XCTAssertEqual(shields(cycle, 31, ready: false), .init(night: true, cooldown: false))
        XCTAssertEqual(shields(cycle, 31, ready: true), .init(night: true, cooldown: true))
        XCTAssertEqual(shields(cycle, 31, ready: true, enforcing: false), .clear)
        XCTAssertEqual(shields(cycle, 45, ready: true), .init(night: true, cooldown: false))
        XCTAssertEqual(cycle.wake, deadline)
        cycle.retired = true
        XCTAssertEqual(shields(cycle, 31, ready: true), .clear)
        XCTAssertEqual(shields(nil, 31, ready: true), .clear)
    }

    func testOverlappingNightAndDST() {
        var cycle = enabled(instant(7, 22))
        cycle.advance(instant(7, 22, 29), calendar: calendar, activity: cycle.meter, threshold: cycle.event)
        XCTAssertEqual(cycle.shieldEnd(instant(7, 22, 29), calendar: calendar), instant(8, 11).wall)
        XCTAssertEqual(cycle.shieldEnd(instant(7, 22, 30), calendar: calendar), instant(8, 11).wall)
        cycle.advance(instant(7, 22, 54), calendar: calendar)
        let generation = cycle.generation
        cycle.advance(instant(8, 0), calendar: calendar)
        XCTAssertEqual(cycle.generation, generation)
        XCTAssertEqual(cycle.shieldEnd(instant(8, 10, 59), calendar: calendar), instant(8, 11).wall)
        XCTAssertNil(cycle.shieldEnd(instant(8, 11), calendar: calendar))
        XCTAssertEqual(InstagramCycle.occurrence(instant(7, 11).wall, calendar: calendar)?.duration, 23 * 3600)
        XCTAssertEqual(InstagramCycle.occurrence(instant(31, 11, month: 10).wall, calendar: calendar)?.duration, 25 * 3600)
    }

    func testClockRebootAndRemoval() {
        var cycle = enabled(instant(4, 12))
        cycle.advance(instant(4, 12, 5), calendar: calendar, activity: cycle.meter, threshold: cycle.event)
        var jumped = instant(4, 12, 6)
        jumped.wall = instant(4, 10, 55).wall
        cycle.advance(jumped, calendar: calendar)
        XCTAssertEqual(cycle.shieldEnd(jumped, calendar: calendar), instant(4, 11, 19).wall)
        var reboot = instant(4, 12, 15)
        reboot.bootID = "new"
        reboot.monotonic = 10
        cycle.advance(reboot, calendar: calendar)
        XCTAssertEqual(cycle.wake, instant(4, 12, 30).wall)
        reboot.monotonic += 900
        reboot.wall.addTimeInterval(900)
        cycle.advance(reboot, calendar: calendar)
        XCTAssertFalse(cycle.cooling)
        cycle.removeAt = instant(5, 11).wall
        cycle.removalAnchor = reboot
        reboot.wall.addTimeInterval(86400)
        cycle.advance(reboot, calendar: calendar)
        XCTAssertFalse(cycle.retired)
        reboot.monotonic += 86400
        cycle.advance(reboot, calendar: calendar)
        XCTAssertFalse(cycle.retired)
        XCTAssertNil(cycle.removeAt); XCTAssertNil(cycle.removalAnchor)
        XCTAssertFalse(cycle.names.isEmpty)
    }

    func testWakeSurvivesIdleAndSuccessorCountsBeforeCallback() throws {
        var cycle = enabled(instant(3, 12))
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: cycle.meter, threshold: cycle.event)
        let plan = InstagramRegistration(cycle, calendar: calendar)
        let primary = try XCTUnwrap(plan.meters.first)
        for monitor in [primary, try XCTUnwrap(plan.backup)] {
            XCTAssertEqual(monitor.interval?.start, instant(3, 12, 30).wall)
            XCTAssertEqual(monitor.interval?.end, instant(3, 22, 30).wall)
            XCTAssertTrue(monitor.interval!.contains(instant(3, 13, 15).wall))
        }
        let persisted = try JSONEncoder().encode(cycle)
        cycle.advance(instant(3, 13, 15), calendar: calendar, activity: cycle.backup)
        XCTAssertFalse(cycle.cooling)
        XCTAssertEqual(primary.name, cycle.meter)
        cycle = try JSONDecoder().decode(InstagramCycle.self, from: persisted)
        cycle.advance(instant(3, 13, 15), calendar: calendar, activity: primary.name, threshold: primary.event)
        XCTAssertTrue(cycle.cooling)
        XCTAssertEqual(cycle.wake, instant(3, 13, 40).wall)
    }

    func testPrearmedMorningWithAndWithoutBoundaryCallbacks() throws {
        for delivered in [true, false] {
            for skipped in 1...2 {
                var cycle = enabled(instant(7, 12))
                let old = cycle
                let day = 7 + skipped
                let future = InstagramRegistration(cycle, calendar: calendar).meters[skipped]
                XCTAssertEqual(future.interval?.start, instant(day, 11).wall)
                if delivered {
                    cycle.advance(instant(7, 22, 30), calendar: calendar, activity: cycle.night)
                    cycle.advance(instant(day, 11), calendar: calendar, activity: cycle.daytime)
                }
                cycle = try JSONDecoder().decode(InstagramCycle.self, from: JSONEncoder().encode(cycle))
                cycle.advance(instant(day, 11, 6), calendar: calendar, activity: future.name, threshold: future.event)
                XCTAssertEqual(cycle.wake, instant(day, 11, 31).wall)
                let rest = cycle
                cycle.advance(instant(day, 11, 7), calendar: calendar, activity: old.meter, threshold: old.event)
                cycle.advance(instant(day, 11, 7), calendar: calendar, activity: future.name, threshold: future.event)
                XCTAssertEqual(cycle, rest)
            }
        }
        var late = enabled(instant(3, 12))
        late.advance(instant(10, 15), calendar: calendar, activity: late.daytime)
        XCTAssertEqual(late.windows?.first?.day, instant(10, 11).wall)
        XCTAssertEqual(late.windows?.last?.day, instant(12, 11).wall)
    }

    func testFailedRegistrationsRetryOriginalDeadline() throws {
        var cycle = enabled(instant(3, 12))
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: cycle.meter, threshold: cycle.event)
        let plan = InstagramRegistration(cycle, calendar: calendar)
        let old = Set(["spent"])
        var stopped = false
        var installed = Set<String>()
        XCTAssertTrue(plan.replace(inventory: old, ensure: { item in
            if item.name == cycle.meter || item.name == cycle.backup { return false }
            installed.insert(item.name)
            return true
        }, project: { result in
            XCTAssertFalse(result.wake)
            XCTAssertFalse(result.ready)
            XCTAssertTrue(result.night)
            return true
        }, commit: { result in
            cycle.needsRepair = !result.ready
            cycle.wakeUnavailable = !result.wake
            return true
        }, stop: { _ in stopped = true }))
        XCTAssertFalse(stopped)
        let retry = try XCTUnwrap(plan.retry)
        XCTAssertTrue(installed.contains(retry.name))
        XCTAssertEqual(retry.interval?.start, instant(3, 12, 6).wall)
        XCTAssertNotNil(retry.event)
        cycle.advance(instant(3, 12, 11), calendar: calendar, activity: retry.name, threshold: retry.event)
        let repaired = InstagramRegistration(cycle, calendar: calendar)
        XCTAssertTrue(repaired.install { _ in true }.ready)
        XCTAssertEqual(repaired.backup?.interval?.start.timeIntervalSince(instant(3, 12, 11).wall), 19 * 60)
        XCTAssertEqual(cycle.wake, instant(3, 12, 30).wall)
        XCTAssertNotEqual(cycle.retry, retry.name)
    }

    func testInterruptionBeforeShieldOrCommitRetainsPreviousCallback() {
        var cycle = enabled(instant(3, 12))
        let previous = cycle.meter
        let oldMeter = InstagramRegistration(cycle, calendar: calendar).meters[0]
        XCTAssertEqual(oldMeter.eventMinutes, [cycle.event: 5, cycle.event + ".repair": 6])
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: previous, threshold: cycle.event + ".repair")
        XCTAssertFalse(cycle.cooling)
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: previous, threshold: cycle.event)
        let plan = InstagramRegistration(cycle, calendar: calendar)
        for cut in 0...3 {
            var steps: [String] = []
            let committed = plan.replace(inventory: [previous], ensure: { monitor in
                steps.append(monitor.name)
                return cut > 0
            }, project: { result in
                XCTAssertTrue(steps.contains(cycle.backup))
                XCTAssertTrue(steps.contains(cycle.meter))
                steps.append("project")
                return cut > 1 && result.ready
            }, commit: { _ in
                XCTAssertEqual(steps.last, "project")
                steps.append("commit")
                return cut > 2
            }, stop: { names in
                XCTAssertEqual(steps.last, "commit")
                XCTAssertEqual(names, [previous])
                steps.append("stop")
            })
            XCTAssertEqual(committed, cut == 3)
            XCTAssertEqual(steps.contains("stop"), cut == 3)
        }
    }

    func testTouchingNightRemovalAndMinimumDuration() {
        for minute in [4, 5, 29] {
            var cycle = enabled(instant(7, 21))
            let now = instant(7, 22, minute)
            let nextDay = cycle.windows![1]
            cycle.advance(now, calendar: calendar, activity: cycle.meter, threshold: cycle.event)
            let plan = InstagramRegistration(cycle, calendar: calendar)
            XCTAssertGreaterThanOrEqual(plan.backup!.interval!.duration, 900)
            XCTAssertGreaterThanOrEqual(plan.meters[0].interval!.duration, 900)
            XCTAssertEqual(cycle.shieldEnd(now, calendar: calendar),
                           minute == 4 ? instant(7, 22, 29).wall : instant(8, 11).wall)
            let queued = cycle
            cycle.removalAnchor = now
            cycle.removeAt = instant(7, 22, 30).wall
            XCTAssertEqual(cycle.shieldEnd(now, calendar: calendar), queued.shieldEnd(now, calendar: calendar))
            cycle = queued
            cycle.advance(instant(8, 11, 6), calendar: calendar, activity: nextDay.meter, threshold: nextDay.event)
            XCTAssertEqual(cycle.wake, instant(8, 11, 31).wall)
        }
    }

    func testAccessGatesAndRevocation() {
        XCTAssertEqual(InstagramAccess.resolve(checked: false, authorized: false, available: true), .checking)
        XCTAssertEqual(InstagramAccess.resolve(checked: true, authorized: false, available: true), .required)
        XCTAssertEqual(InstagramAccess.resolve(checked: true, authorized: true, available: false), .unavailable)
        for approved in [false, true, false] {
            let access = InstagramAccess.resolve(checked: true, authorized: approved, available: true)
            XCTAssertEqual(access.permitsSetup, approved)
        }
        XCTAssertFalse(InstagramAccess.checking.permitsSetup)
        XCTAssertFalse(InstagramAccess.unavailable.permitsSetup)
    }
}

extension InstagramCycleTests {
    func testRetryIdentityKeepsLegacyWholeSecondSuffix() throws {
        var cycle = enabled(instant(3, 12))
        let prefix = InstagramCycle.prefix + "retry." + cycle.generation.uuidString + "."
        XCTAssertEqual(cycle.retry, prefix + "0")
        for stamp in [102.75, -102.75, 0.5, -0.5] {
            cycle.retryAnchor = Date(timeIntervalSince1970: stamp)
            XCTAssertEqual(cycle.retry, prefix + String(Int(stamp)))
        }
    }

    func testCorruptedRetryReceiptRetiresOnRecoveryAndPreservesEvidenceAcrossFailures() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        pool.names.remove("other.1")
        pool.names.insert(foreignRetry)
        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(inventory: { pool.names },
            reserve: { true }, ensure: pool.ensure, prepare: { true }, finish: { $0 }, stop: pool.stop))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)
        let sameGenForeignSuffix = InstagramCycle.retryName(generation: cycle.generation, suffix: 999)
        pool.names.remove("other.2")
        pool.names.insert(sameGenForeignSuffix)
        let foreign = pool.foreign.union([foreignRetry, sameGenForeignSuffix])

        let installedRetry = try XCTUnwrap(cycle.retry)
        pool.denied = [cycle.meter, cycle.backup]
        let deniedPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(deniedPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
            XCTAssertFalse(result.wake)
            XCTAssertFalse(result.canRetire)
            return true
        }, commit: { result in
            cycle.commitRegistration(result, plan: deniedPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertTrue(pool.names.contains(installedRetry))
        XCTAssertEqual(cycle.retryReceipt, .init(owner: cycle.id, generation: cycle.generation, suffix: 0))
        XCTAssertFalse(cycle.displaced?.contains(installedRetry) == true)
        XCTAssertFalse(cycle.cleanup?.contains(installedRetry) == true)

        // Corrupt only retryAnchor so computed retry disappears while the monitor stays live.
        cycle.retryAnchor = Date(timeIntervalSince1970: 1e21)
        cycle = try JSONDecoder().decode(InstagramCycle.self, from: JSONEncoder().encode(cycle))
        XCTAssertNil(cycle.retry)
        XCTAssertTrue(cycle.owned.contains(installedRetry))
        XCTAssertTrue(cycle.owned.isDisjoint(with: foreign))

        // Failure 1: primary and backup remain denied; keep positive evidence without premature retirement.
        let stillDeniedPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 10).wall)
        XCTAssertNil(stillDeniedPlan.retry)
        XCTAssertTrue(stillDeniedPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
            XCTAssertFalse(result.canRetire)
            return true
        }, commit: { result in
            cycle.commitRegistration(result, plan: stillDeniedPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertTrue(pool.names.contains(installedRetry))
        XCTAssertEqual(cycle.retryReceipt?.name, installedRetry)
        XCTAssertTrue(cycle.owned.contains(installedRetry))

        // Failure 2: primary and backup recover, but post-commit stop is interrupted.
        pool.denied = []
        var interruptedStop = Set<String>()
        let interruptedPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 15).wall)
        XCTAssertTrue(interruptedPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
            XCTAssertTrue(result.canRetire)
            return true
        }, commit: { result in
            cycle.commitRegistration(result, plan: interruptedPlan, observed: pool.names)
            return true
        }, stop: { names in
            if names.contains(installedRetry) {
                interruptedStop.formUnion(names)
                // Simulate process termination before post-commit stopMonitoring executes.
            } else {
                pool.stop(names)
            }
        }))
        XCTAssertTrue(interruptedStop.contains(installedRetry))
        XCTAssertTrue(pool.names.contains(installedRetry))
        XCTAssertNil(cycle.retryReceipt)
        XCTAssertTrue(cycle.displaced?.contains(installedRetry) == true)
        XCTAssertTrue(cycle.cleanup?.contains(installedRetry) == true)
        XCTAssertTrue(cycle.owned.contains(installedRetry))

        // Recovery after restart retires the exact retry via priorCleanup and prunes bookkeeping.
        cycle = try JSONDecoder().decode(InstagramCycle.self, from: JSONEncoder().encode(cycle))
        let recoveryPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 16).wall)
        XCTAssertTrue(recoveryPlan.priorCleanup.contains(installedRetry))
        XCTAssertTrue(recoveryPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
            XCTAssertTrue(result.ready)
            return true
        }, commit: { result in
            cycle.commitRegistration(result, plan: recoveryPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        cycle.pruneAbsent(from: pool.names)
        XCTAssertFalse(pool.names.contains(installedRetry))
        XCTAssertNil(cycle.retryReceipt)
        XCTAssertNil(cycle.displaced)
        XCTAssertNil(cycle.cleanup)
        XCTAssertTrue(foreign.isSubset(of: pool.names))
    }

    func testRetryReplacementFailureRetentionExpiryAndBoundedGrowth() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        pool.names.remove("other.1")
        pool.names.insert(foreignRetry)
        let foreign = pool.foreign.union([foreignRetry])

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(inventory: { pool.names },
            reserve: { true }, ensure: pool.ensure, prepare: { true }, finish: { $0 }, stop: pool.stop))
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: cycle.meter, threshold: cycle.event)

        let firstRetry = try XCTUnwrap(cycle.retry)
        pool.denied = [cycle.meter, cycle.backup]
        let firstPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(firstPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: firstPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertTrue(pool.names.contains(firstRetry))
        XCTAssertEqual(cycle.retryReceipt?.name, firstRetry)

        // Retry fires -> second retry is installed, but stopping the first retry fails.
        cycle.advance(instant(3, 12, 11), calendar: calendar, activity: firstRetry, threshold: firstRetry + ".event")
        let secondRetry = try XCTUnwrap(cycle.retry)
        XCTAssertNotEqual(firstRetry, secondRetry)
        var failedRetryStop = Set<String>()
        let secondPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 11).wall)
        XCTAssertTrue(secondPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: secondPlan, observed: pool.names)
            return true
        }, stop: { names in
            if names.contains(firstRetry) {
                failedRetryStop.formUnion(names)
                // Simulate stop failure; both retries remain live.
            } else {
                pool.stop(names)
            }
        }))
        XCTAssertEqual(failedRetryStop, [firstRetry])
        XCTAssertTrue(pool.names.contains(firstRetry))
        XCTAssertTrue(pool.names.contains(secondRetry))
        XCTAssertEqual(cycle.retryReceipt?.name, secondRetry)
        XCTAssertTrue(cycle.displaced?.contains(firstRetry) == true)
        XCTAssertTrue(cycle.cleanup?.contains(firstRetry) == true)

        // Corrupt retryAnchor while both retries are live; neither may disappear.
        cycle.retryAnchor = Date(timeIntervalSince1970: 1e21)
        cycle = try JSONDecoder().decode(InstagramCycle.self, from: JSONEncoder().encode(cycle))
        XCTAssertNil(cycle.retry)
        XCTAssertTrue(cycle.owned.contains(firstRetry))
        XCTAssertTrue(cycle.owned.contains(secondRetry))

        // Cooldown deadline is preserved; expiry transfers the active receipt to displaced without growth.
        cycle.advance(instant(3, 12, 29), calendar: calendar)
        XCTAssertTrue(cycle.cooling)
        XCTAssertEqual(cycle.retryReceipt?.name, secondRetry)
        cycle.advance(instant(3, 12, 30), calendar: calendar)
        XCTAssertFalse(cycle.cooling)
        XCTAssertNil(cycle.retryReceipt)
        XCTAssertTrue(cycle.displaced?.contains(firstRetry) == true)
        XCTAssertTrue(cycle.displaced?.contains(secondRetry) == true)
        XCTAssertTrue(cycle.owned.contains(firstRetry))
        XCTAssertTrue(cycle.owned.contains(secondRetry))

        // Post-expiry replacement retires both retries and clears bookkeeping.
        pool.denied = []
        let expiryPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 30).wall)
        XCTAssertTrue(expiryPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { result in
            XCTAssertTrue(result.canRetire)
            return true
        }, commit: { result in
            cycle.commitRegistration(result, plan: expiryPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        cycle.pruneAbsent(from: pool.names)
        XCTAssertFalse(pool.names.contains(firstRetry))
        XCTAssertFalse(pool.names.contains(secondRetry))
        XCTAssertNil(cycle.retryReceipt)
        XCTAssertNil(cycle.displaced)
        XCTAssertNil(cycle.cleanup)
        XCTAssertTrue(foreign.isSubset(of: pool.names))

        // Repeated retry replacements stay bounded to one receipt with no leaked slots.
        let spentAt1235 = cycle.meter
        cycle.advance(instant(3, 12, 35), calendar: calendar, activity: spentAt1235, threshold: cycle.event)
        pool.denied = [cycle.meter, cycle.backup]
        var activeRetry = try XCTUnwrap(cycle.retry)
        let startPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 35).wall)
        XCTAssertTrue(startPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: startPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        for step in 1...10 {
            let tick = instant(3, 12, 35 + step)
            cycle.advance(tick, calendar: calendar, activity: activeRetry, threshold: activeRetry + ".event")
            let nextRetry = try XCTUnwrap(cycle.retry)
            let plan = InstagramRegistration(cycle, calendar: calendar, now: tick.wall)
            XCTAssertTrue(plan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
                cycle.commitRegistration(result, plan: plan, observed: pool.names)
                return true
            }, stop: pool.stop))
            cycle.pruneAbsent(from: pool.names)
            XCTAssertFalse(pool.names.contains(activeRetry))
            XCTAssertTrue(pool.names.contains(nextRetry))
            XCTAssertEqual(cycle.retryReceipt?.name, nextRetry)
            // Only the still-live spent meter remains displaced until primary/backup recover; no retries accumulate.
            XCTAssertEqual(cycle.displaced, [spentAt1235])
            XCTAssertNil(cycle.cleanup)
            XCTAssertLessThanOrEqual(pool.names.count, InstagramRegistration.limit)
            XCTAssertTrue(foreign.isSubset(of: pool.names))
            activeRetry = nextRetry
        }
        pool.denied = []
        let finalRecovery = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 46).wall)
        XCTAssertTrue(finalRecovery.replace(inventory: pool.names, ensure: pool.ensure, project: { $0.canRetire }, commit: { result in
            cycle.commitRegistration(result, plan: finalRecovery, observed: pool.names)
            return true
        }, stop: pool.stop))
        cycle.pruneAbsent(from: pool.names)
        XCTAssertFalse(pool.names.contains(activeRetry))
        XCTAssertFalse(pool.names.contains(spentAt1235))
        XCTAssertNil(cycle.retryReceipt)
        XCTAssertNil(cycle.displaced)
        XCTAssertNil(cycle.cleanup)
    }

    func testRetryAnchorMutatedToDifferentFiniteDateRetiresOriginalReceipt() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(inventory: { pool.names },
            reserve: { true }, ensure: pool.ensure, prepare: { true }, finish: { $0 }, stop: pool.stop))
        let spent = cycle.meter
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: spent, threshold: cycle.event)

        let originalRetry = try XCTUnwrap(cycle.retry)
        pool.denied = [cycle.meter, cycle.backup]
        let firstPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(firstPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: firstPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertEqual(cycle.retryReceipt?.name, originalRetry)

        // Mutate retryAnchor directly to another finite timestamp without calling advance.
        cycle.retryAnchor = instant(3, 12, 11).wall
        let replacementRetry = try XCTUnwrap(cycle.retry)
        XCTAssertNotEqual(originalRetry, replacementRetry)

        // If stopping originalRetry fails, retain it in displaced/cleanup alongside the new receipt.
        var failedStop = Set<String>()
        let failingPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 11).wall)
        XCTAssertTrue(failingPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: failingPlan, observed: pool.names)
            return true
        }, stop: { names in
            if names.contains(originalRetry) { failedStop.formUnion(names) }
            else { pool.stop(names) }
        }))
        XCTAssertEqual(failedStop, [originalRetry])
        XCTAssertTrue(pool.names.contains(originalRetry))
        XCTAssertTrue(pool.names.contains(replacementRetry))
        XCTAssertEqual(cycle.retryReceipt?.name, replacementRetry)
        XCTAssertTrue(cycle.displaced?.contains(originalRetry) == true)
        XCTAssertTrue(cycle.cleanup?.contains(originalRetry) == true)

        // Subsequent successful stop retires originalRetry and leaves only replacementRetry active.
        let cleanupPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 12).wall)
        XCTAssertTrue(cleanupPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: cleanupPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        cycle.pruneAbsent(from: pool.names)
        XCTAssertFalse(pool.names.contains(originalRetry))
        XCTAssertTrue(pool.names.contains(replacementRetry))
        XCTAssertEqual(cycle.retryReceipt?.name, replacementRetry)
        XCTAssertEqual(cycle.displaced, [spent])
        XCTAssertNil(cycle.cleanup)
    }

    func testInvalidOrForeignRetryReceiptNeverProvesOwnership() throws {
        var cycle = enabled(instant(3, 12))
        let other = enabled(instant(3, 12))
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: cycle.meter, threshold: cycle.event)

        // A denied retry must never persist positive evidence.
        let deniedPool = Pool(free: 7)
        let candidateRetry = try XCTUnwrap(cycle.retry)
        deniedPool.denied = [cycle.meter, cycle.backup, candidateRetry]
        let deniedPlan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(deniedPlan.replace(inventory: deniedPool.names, ensure: deniedPool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: deniedPlan, observed: deniedPool.names)
            return true
        }, stop: deniedPool.stop))
        XCTAssertNil(cycle.retryReceipt)

        cycle.retryAnchor = Date(timeIntervalSince1970: 1e21)
        let foreignGen = UUID()
        let tamperedCases: [(InstagramCycle.RetryReceipt, Bool)] = [
            (.init(owner: other.id, generation: cycle.generation, suffix: 0), true),
            (.init(owner: cycle.id, generation: foreignGen, suffix: 0), true),
            (.init(owner: cycle.id, generation: cycle.generation, suffix: 0, name: InstagramCycle.prefix + "unowned"), true),
            (.init(owner: cycle.id, generation: cycle.generation, suffix: 0,
                   name: InstagramCycle.retryName(generation: cycle.generation, suffix: 99)), true),
            (.init(owner: cycle.id, generation: cycle.generation, suffix: 0), false)
        ]

        for (receipt, cooling) in tamperedCases {
            var sample = cooling ? cycle : enabled(instant(3, 12))
            if !cooling {
                sample.retryReceipt = .init(owner: sample.id, generation: sample.generation, suffix: 0)
            } else {
                sample.retryReceipt = receipt
            }
            sample = try JSONDecoder().decode(InstagramCycle.self, from: JSONEncoder().encode(sample))
            let targetName = try XCTUnwrap(sample.retryReceipt?.name)
            XCTAssertNil(sample.validRetryReceipt)
            XCTAssertFalse(sample.owned.contains(targetName))
            XCTAssertTrue(sample.orphaned(in: [targetName], current: nil).isEmpty)

            // Commit clears the invalid receipt without promoting or stopping the foreign timer.
            var committed = sample
            let pool = Pool(free: 7)
            pool.names.remove("other.0")
            pool.names.insert(targetName)
            let plan = InstagramRegistration(committed, calendar: calendar, now: instant(3, 12, 10).wall)
            XCTAssertTrue(plan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
                committed.commitRegistration(result, plan: plan, observed: pool.names)
                return true
            }, stop: { names in
                XCTAssertFalse(names.contains(targetName))
                pool.stop(names)
            }))
            XCTAssertTrue(pool.names.contains(targetName))
            XCTAssertNil(committed.retryReceipt)
            XCTAssertFalse(committed.displaced?.contains(targetName) == true)
            XCTAssertFalse(committed.cleanup?.contains(targetName) == true)

            // Expiry never promotes an invalid receipt into displaced.
            var expiring = sample
            expiring.advance(instant(3, 12, 30), calendar: calendar)
            XCTAssertFalse(expiring.owned.contains(targetName))
            XCTAssertFalse(expiring.displaced?.contains(targetName) == true)
        }
    }

    func testEmergencyPassDisablePreservesRetryReceiptUntilTeardown() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        pool.names.remove("other.1")
        pool.names.insert(foreignRetry)
        let foreign = pool.foreign.union([foreignRetry])

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(inventory: { pool.names },
            reserve: { true }, ensure: pool.ensure, prepare: { true }, finish: { $0 }, stop: pool.stop))
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: cycle.meter, threshold: cycle.event)

        let installedRetry = try XCTUnwrap(cycle.retry)
        pool.denied = [cycle.meter, cycle.backup]
        let plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(plan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: plan, observed: pool.names)
            return true
        }, stop: pool.stop))
        cycle.retryAnchor = Date(timeIntervalSince1970: 1e21)
        cycle.disable()
        XCTAssertEqual(cycle.disabled, true)
        XCTAssertEqual(cycle.pending, true)
        XCTAssertTrue(cycle.names.isEmpty)
        XCTAssertTrue(cycle.owned.contains(installedRetry))
        // Teardown cannot succeed while the exact installed retry remains registered.
        XCTAssertFalse(cycle.owned.isDisjoint(with: pool.names))

        pool.stop(pool.names.intersection(cycle.owned))
        XCTAssertTrue(cycle.owned.isDisjoint(with: pool.names))
        XCTAssertEqual(pool.names, foreign)
    }

    #if !INSTAGRAM_HOST
    func testInvalidPersistedRetryNeverTakesAnotherIdentityOrChangesDeadline() throws {
        var cycle = enabled(instant(3, 12))
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: cycle.meter, threshold: cycle.event)
        let missingRetry = try XCTUnwrap(cycle.retry)
        for stamp in [1e21, -1e21, Double(Int.max), Double(Int.min).nextDown] {
            var state = FlintLedgerState(initializedAt: cycle.anchor.wall)
            cycle.retryAnchor = Date(timeIntervalSince1970: stamp)
            state.instagram = cycle
            let data = try FlintProtectionLedger.makeEncoder().encode(state)
            var saved = try XCTUnwrap(FlintProtectionLedger.makeDecoder().decode(FlintLedgerState.self, from: data).instagram)
            XCTAssertNil(saved.retry)
            XCTAssertFalse(saved.names.contains(missingRetry))
            XCTAssertFalse(saved.owned.contains(missingRetry))
            XCTAssertEqual(saved.orphaned(in: [missingRetry, saved.backup], current: nil), [saved.backup])
            let plan = InstagramRegistration(saved, calendar: calendar)
            XCTAssertNil(plan.retry)
            XCTAssertEqual(plan.backup?.interval?.start, instant(3, 12, 30).wall)
            saved.advance(instant(3, 12, 29), calendar: calendar)
            XCTAssertTrue(saved.cooling)
            saved.advance(instant(3, 12, 30), calendar: calendar)
            XCTAssertFalse(saved.cooling)
            saved.advance(instant(3, 12, 31), calendar: calendar)
            XCTAssertFalse(saved.cooling)
        }
    }

    func testMalformedRetryReceiptDoesNotBlockReadingTheLedger() throws {
        var cycle = enabled(instant(3, 12))
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: cycle.meter, threshold: cycle.event)
        var state = FlintLedgerState(initializedAt: cycle.anchor.wall)
        state.instagram = cycle
        let data = try FlintProtectionLedger.makeEncoder().encode(state)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var preset = try XCTUnwrap(root["instagram"] as? [String: Any])
        for malformed: Any in [["owner": "invalid"], "invalid", ["suffix": 1e21]] {
            preset["retryReceipt"] = malformed
            root["instagram"] = preset
            let damaged = try JSONSerialization.data(withJSONObject: root)
            let recovered = try FlintProtectionLedger.makeDecoder().decode(FlintLedgerState.self, from: damaged)
            XCTAssertEqual(recovered.instagram, cycle)
        }
    }

    func testInstalledRetryReceiptSurvivesRetryAnchorCorruptionAndBlocksIncompleteTeardown() throws {
        let basePool = Pool(free: 7)
        basePool.addForeignPrefix()
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        basePool.names.remove("other.1")
        basePool.names.insert(foreignRetry)
        let foreign = basePool.foreign.union([foreignRetry])

        var cycle = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(cycle, calendar: calendar).setup(inventory: { basePool.names },
            reserve: { true }, ensure: basePool.ensure, prepare: { true }, finish: { $0 }, stop: basePool.stop))
        cycle.advance(instant(3, 12, 5), calendar: calendar, activity: cycle.meter, threshold: cycle.event)
        let installedRetry = try XCTUnwrap(cycle.retry)
        basePool.denied = [cycle.meter, cycle.backup]
        let plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(plan.replace(inventory: basePool.names, ensure: basePool.ensure, project: { _ in true }, commit: { result in
            cycle.commitRegistration(result, plan: plan, observed: basePool.names)
            return true
        }, stop: basePool.stop))
        XCTAssertTrue(basePool.names.contains(installedRetry))
        XCTAssertFalse(cycle.displaced?.contains(installedRetry) == true)
        XCTAssertFalse(cycle.cleanup?.contains(installedRetry) == true)

        let corruptStamps = [1e21, -1e21, Double(Int.max), Double(Int.min).nextDown,
                             Date.distantFuture.timeIntervalSince1970 + 60]
        for stamp in corruptStamps {
            var damaged = cycle
            damaged.retryAnchor = Date(timeIntervalSince1970: stamp)
            var state = FlintLedgerState(initializedAt: cycle.anchor.wall)
            state.instagram = damaged
            let data = try FlintProtectionLedger.makeEncoder().encode(state)
            let saved = try XCTUnwrap(FlintProtectionLedger.makeDecoder().decode(FlintLedgerState.self, from: data).instagram)

            XCTAssertTrue(saved.owned.contains(installedRetry))
            XCTAssertNil(InstagramRegistration(saved, calendar: calendar, now: instant(3, 12, 10).wall).retry)
            let orphaned = saved.orphaned(in: basePool.names, current: nil)
            XCTAssertTrue(orphaned.contains(installedRetry))
            XCTAssertTrue(orphaned.isDisjoint(with: foreign))

            for mode in [true, false] {
                var teardown = saved
                if mode { teardown.retired = true } else { teardown.disable() }
                let livePool = Pool(free: 7)
                livePool.names = basePool.names
                // Stop everything except installedRetry: teardown must still fail the disjoint check.
                let partial = livePool.names.intersection(teardown.owned).subtracting([installedRetry])
                livePool.stop(partial)
                XCTAssertTrue(livePool.names.contains(installedRetry))
                XCTAssertFalse(teardown.owned.isDisjoint(with: livePool.names))

                // Stopping owned monitors removes installedRetry, frees its slot, and preserves foreign timers.
                let countBefore = livePool.names.count
                livePool.stop(livePool.names.intersection(teardown.owned))
                XCTAssertFalse(livePool.names.contains(installedRetry))
                XCTAssertEqual(livePool.names.count, countBefore - 1)
                XCTAssertTrue(teardown.owned.isDisjoint(with: livePool.names))
                XCTAssertEqual(livePool.names, foreign)
            }

            // Cooldown deadline remains unchanged.
            var expiring = saved
            expiring.advance(instant(3, 12, 29), calendar: calendar)
            XCTAssertTrue(expiring.cooling)
            expiring.advance(instant(3, 12, 30), calendar: calendar)
            XCTAssertFalse(expiring.cooling)
            XCTAssertTrue(expiring.owned.contains(installedRetry))
        }
    }
    #endif

    func testRetryEligibilityMatchesRegistrationAcrossOutOfRangeAndSentinelAnchors() throws {
        let pool = Pool(free: 7)
        pool.addForeignPrefix()
        let foreignRetry = InstagramCycle.retryName(generation: UUID(), suffix: 0)
        pool.names.remove("other.1")
        pool.names.insert(foreignRetry)
        let foreign = pool.foreign.union([foreignRetry])

        var base = enabled(instant(3, 12))
        XCTAssertTrue(InstagramRegistration(base, calendar: calendar).setup(inventory: { pool.names },
            reserve: { true }, ensure: pool.ensure, prepare: { true }, finish: { $0 }, stop: pool.stop))
        base.advance(instant(3, 12, 5), calendar: calendar, activity: base.meter, threshold: base.event)
        let installedRetry = try XCTUnwrap(base.retry)
        pool.denied = [base.meter, base.backup]
        let installPlan = InstagramRegistration(base, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertTrue(installPlan.replace(inventory: pool.names, ensure: pool.ensure, project: { _ in true }, commit: { result in
            base.commitRegistration(result, plan: installPlan, observed: pool.names)
            return true
        }, stop: pool.stop))
        XCTAssertEqual(base.retryReceipt?.name, installedRetry)

        let rejectedDates: [Date] = [
            .distantPast,
            Date.distantPast.addingTimeInterval(-60),
            .distantFuture,
            Date.distantFuture.addingTimeInterval(60),
            Date(timeIntervalSince1970: 1e15),
            Date(timeIntervalSince1970: -1e15),
            Date(timeIntervalSince1970: 1e21),
            Date(timeIntervalSince1970: -1e21),
            Date(timeIntervalSince1970: Double(Int.max)),
            Date(timeIntervalSince1970: Double(Int.min).nextDown),
            Date(timeIntervalSince1970: .nan),
            Date(timeIntervalSince1970: .infinity),
            Date(timeIntervalSince1970: -.infinity)
        ]

        for badDate in rejectedDates {
            for targetRetryAnchor in [true, false] {
                var cycle = base
                if targetRetryAnchor {
                    cycle.retryAnchor = badDate
                } else {
                    cycle.retryAnchor = nil
                    cycle.anchor = .init(wall: badDate, monotonic: cycle.anchor.monotonic, bootID: cycle.anchor.bootID)
                }

                XCTAssertNil(cycle.retrySuffix)
                XCTAssertNil(cycle.retry)
                XCTAssertFalse(cycle.names.contains { $0.hasPrefix(InstagramCycle.prefix + "retry.") })

                let plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 10).wall)
                XCTAssertNil(plan.retry)
                XCTAssertNil(plan.retryReceipt)
                XCTAssertEqual(plan.backup?.interval?.start, instant(3, 12, 30).wall)

                // Previously confirmed receipt remains exact-owned for cleanup/recovery; no bogus or foreign names.
                XCTAssertEqual(cycle.validRetryReceipt?.name, installedRetry)
                XCTAssertTrue(cycle.owned.contains(installedRetry))
                XCTAssertTrue(cycle.owned.isDisjoint(with: foreign))

                // Recovery retires only the exact installed retry and leaves foreign timers untouched.
                let recoveryPool = Pool(free: 7)
                recoveryPool.names = pool.names
                var recovering = cycle
                let recoveryPlan = InstagramRegistration(recovering, calendar: calendar, now: instant(3, 12, 12).wall)
                XCTAssertTrue(recoveryPlan.replace(inventory: recoveryPool.names, ensure: recoveryPool.ensure, project: { $0.canRetire }, commit: { result in
                    recovering.commitRegistration(result, plan: recoveryPlan, observed: recoveryPool.names)
                    return true
                }, stop: recoveryPool.stop))
                recovering.pruneAbsent(from: recoveryPool.names)
                XCTAssertFalse(recoveryPool.names.contains(installedRetry))
                XCTAssertNil(recovering.retryReceipt)
                XCTAssertTrue(foreign.isSubset(of: recoveryPool.names))
            }
        }

        #if !INSTAGRAM_HOST
        // Persisted finite out-of-range / sentinel retryAnchors survive ledger round-trip without mismatch or trap.
        for finiteBad in [
            Date.distantPast,
            Date.distantPast.addingTimeInterval(-60),
            Date.distantFuture,
            Date.distantFuture.addingTimeInterval(60),
            Date(timeIntervalSince1970: 1e15),
            Date(timeIntervalSince1970: -1e15)
        ] {
            var damaged = base
            damaged.retryAnchor = finiteBad
            var state = FlintLedgerState(initializedAt: base.anchor.wall)
            state.instagram = damaged
            let data = try FlintProtectionLedger.makeEncoder().encode(state)
            let saved = try XCTUnwrap(FlintProtectionLedger.makeDecoder().decode(FlintLedgerState.self, from: data).instagram)
            XCTAssertNil(saved.retry)
            XCTAssertNil(InstagramRegistration(saved, calendar: calendar, now: instant(3, 12, 10).wall).retry)
            XCTAssertTrue(saved.owned.contains(installedRetry))
            XCTAssertTrue(saved.owned.isDisjoint(with: foreign))
        }
        #endif
    }

    func testRetryIntervalBoundsOldAndFutureFiniteAnchorsAndPreservesHealthyAndShiftedTime() throws {
        var base = enabled(instant(3, 12))
        base.advance(instant(3, 12, 5), calendar: calendar, activity: base.meter, threshold: base.event)
        let period = try XCTUnwrap(InstagramCycle.occurrence(try XCTUnwrap(base.wake), calendar: calendar))
        let expectedStart = instant(3, 12, 30).wall
        let expectedEnd = instant(3, 22, 30).wall
        let maxBoundedDuration = 26 * 3600 + InstagramCycle.cooldown

        // 1. Old finite anchors inside (.distantPast, .distantFuture) align names and clamp start to period.start.
        let oldAnchors: [Date] = [
            Date.distantPast.addingTimeInterval(1),
            Date(timeIntervalSince1970: -102.75),
            Date(timeIntervalSince1970: 102.75),
            try XCTUnwrap(calendar.date(from: .init(year: 2020, month: 1, day: 1))),
            instant(1, 12).wall
        ]
        for anchor in oldAnchors {
            var cycle = base
            cycle.retryAnchor = anchor
            let retryName = try XCTUnwrap(cycle.retry)
            let plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 10).wall)
            let retry = try XCTUnwrap(plan.retry)
            XCTAssertEqual(retry.name, retryName)
            XCTAssertEqual(plan.retryReceipt?.name, retryName)
            let interval = try XCTUnwrap(retry.interval)
            XCTAssertEqual(interval.start, period.start)
            XCTAssertEqual(interval.end, expectedEnd)
            XCTAssertLessThanOrEqual(interval.duration, maxBoundedDuration)
            XCTAssertGreaterThanOrEqual(interval.duration, 900)
        }

        // 2. Future finite anchors inside (.distantPast, .distantFuture) align names and clamp start to wake start.
        let futureAnchors: [Date] = [
            instant(3, 12, 45).wall,
            instant(10, 12).wall,
            try XCTUnwrap(calendar.date(from: .init(year: 3000, month: 1, day: 1))),
            Date.distantFuture.addingTimeInterval(-1)
        ]
        for anchor in futureAnchors {
            var cycle = base
            cycle.retryAnchor = anchor
            let retryName = try XCTUnwrap(cycle.retry)
            let plan = InstagramRegistration(cycle, calendar: calendar, now: instant(3, 12, 10).wall)
            let retry = try XCTUnwrap(plan.retry)
            XCTAssertEqual(retry.name, retryName)
            XCTAssertEqual(plan.retryReceipt?.name, retryName)
            let interval = try XCTUnwrap(retry.interval)
            XCTAssertEqual(interval.start, expectedStart)
            XCTAssertEqual(interval.end, expectedEnd)
            XCTAssertLessThanOrEqual(interval.duration, maxBoundedDuration)
            XCTAssertGreaterThanOrEqual(interval.duration, 900)
        }

        // 3. Healthy daytime retry (including late-evening 22:25 -> 22:50) and 11:00 boundary-crossing
        // cooldown keep exact +60s start.
        let healthyPlan = InstagramRegistration(base, calendar: calendar, now: instant(3, 12, 5).wall)
        XCTAssertEqual(healthyPlan.retry?.name, base.retry)
        XCTAssertEqual(healthyPlan.retry?.interval?.start, instant(3, 12, 6).wall)

        var evening = enabled(instant(3, 22))
        evening.advance(instant(3, 22, 25), calendar: calendar, activity: evening.meter, threshold: evening.event)
        XCTAssertTrue(evening.cooling)
        XCTAssertEqual(evening.wake, instant(3, 22, 50).wall)
        let eveningPlan = InstagramRegistration(evening, calendar: calendar, now: instant(3, 22, 25).wall)
        XCTAssertEqual(eveningPlan.retry?.name, evening.retry)
        XCTAssertEqual(eveningPlan.retry?.interval?.start, instant(3, 22, 26).wall)
        XCTAssertEqual(eveningPlan.retry?.interval?.end, instant(4, 11).wall)

        var crossing = base
        crossing.anchor = instant(3, 10, 50)
        crossing.wake = instant(3, 11, 15).wall
        let crossingPlan = InstagramRegistration(crossing, calendar: calendar, now: instant(3, 10, 50).wall)
        XCTAssertEqual(crossingPlan.retry?.name, crossing.retry)
        XCTAssertEqual(crossingPlan.retry?.interval?.start, instant(3, 10, 51).wall)

        // 4. Shifted-time behavior: backward wall jump clamps cleanly to wake start; multi-day forward wall jump
        // clamps cleanly to period.start without creating a multi-day retry interval.
        var shiftedBack = base
        var backNow = instant(3, 12, 6)
        backNow.wall = instant(3, 10, 55).wall
        shiftedBack.advance(backNow, calendar: calendar)
        XCTAssertTrue(shiftedBack.cooling)
        let backPlan = InstagramRegistration(shiftedBack, calendar: calendar, now: backNow.wall)
        XCTAssertEqual(backPlan.retry?.name, shiftedBack.retry)
        XCTAssertEqual(backPlan.retry?.interval?.start, instant(3, 11, 19).wall)
        XCTAssertLessThanOrEqual(try XCTUnwrap(backPlan.retry?.interval?.duration), maxBoundedDuration)

        var shiftedForward = base
        var forwardNow = instant(3, 12, 6)
        forwardNow.wall = instant(7, 12, 6).wall
        shiftedForward.advance(forwardNow, calendar: calendar)
        XCTAssertTrue(shiftedForward.cooling)
        let forwardPlan = InstagramRegistration(shiftedForward, calendar: calendar, now: forwardNow.wall)
        let forwardInterval = try XCTUnwrap(forwardPlan.retry?.interval)
        XCTAssertEqual(forwardPlan.retry?.name, shiftedForward.retry)
        XCTAssertEqual(forwardInterval.start, instant(7, 11).wall)
        XCTAssertEqual(forwardInterval.end, instant(7, 22, 30).wall)
        XCTAssertLessThanOrEqual(forwardInterval.duration, maxBoundedDuration)
    }
}

extension InstagramCycleTests {
    func testOldRetryAnchorStaysInLocalDayAcrossDSTWithoutMovingConfirmedWake() throws {
        // These evenings precede a 23-hour and a 25-hour local day in New York.
        for (month, day, hours) in [(3, 7, 23), (10, 31, 25)] {
            var cycle = enabled(instant(day, 22, month: month))
            let now = instant(day, 22, 25, month: month)
            cycle.advance(now, calendar: calendar, activity: cycle.meter, threshold: cycle.event)
            let original = InstagramRegistration(cycle, calendar: calendar, now: now.wall)
            let wake = try XCTUnwrap(original.backup?.interval?.start)
            XCTAssertEqual(wake.timeIntervalSince(now.wall), InstagramCycle.cooldown)
            cycle.retryAnchor = Date(timeIntervalSince1970: 0)
            let repaired = InstagramRegistration(cycle, calendar: calendar, now: now.wall)
            let retry = try XCTUnwrap(repaired.retry?.interval)
            XCTAssertEqual(retry.start, instant(day, 11, month: month).wall)
            XCTAssertEqual(retry.duration, TimeInterval(hours * 3600))
            XCTAssertEqual(repaired.backup, original.backup)
            XCTAssertEqual(repaired.meters, original.meters)
        }
    }
}
