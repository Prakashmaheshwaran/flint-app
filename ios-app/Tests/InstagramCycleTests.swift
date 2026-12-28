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
    #endif
}
